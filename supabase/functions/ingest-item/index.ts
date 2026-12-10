// MemeSync Controlled Write-Only Ingest Endpoint for Muse CLI
// Deploy with: supabase functions deploy ingest-item --no-verify-jwt
//
// Security model:
// - Authenticated strictly via `X-MemeSync-Token` personal write-only token
//   (SHA-256 matched against `public.ingest_tokens` with `revoked_at IS NULL`).
// - Cannot read, list, or delete existing user items.
// - Enforces 30 req/min per token, strict GIF87a/89a binary validation (20 MiB,
//   2048px, 500 frames, 100M decoded pixels), SSRF IP blocking for `gif_url`,
//   and idempotency via `Idempotency-Key` + `(user_id, sha256)` deduplication.

import { createClient } from "npm:@supabase/supabase-js@2";

const MAX_BYTES = 20 * 1024 * 1024;
const MAX_DIMENSION = 2048;
const MAX_FRAMES = 500;
const MAX_TOTAL_PIXELS = 100_000_000;
const MAX_KAOMOJI_CHARS = 500;
const RATE_LIMIT_PER_MIN = 30;

interface GifMeta {
  width: number;
  height: number;
  frameCount: number;
  hasTransparency: boolean;
}

function jsonResponse(body: Record<string, unknown>, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json; charset=utf-8" },
  });
}

async function sha256Hex(data: Uint8Array): Promise<string> {
  const hashBuffer = await crypto.subtle.digest("SHA-256", data);
  return Array.from(new Uint8Array(hashBuffer))
    .map((b) => b.toString(16).padStart(2, "0"))
    .join("");
}

function normalizeTitle(raw: unknown): string {
  const str = typeof raw === "string" ? raw : "";
  return str.trim().replace(/\s+/g, " ").slice(0, 100);
}

function normalizeCategory(raw: unknown): string {
  const str = typeof raw === "string" ? raw : "";
  return str.trim().replace(/\s+/g, " ").slice(0, 30);
}

function normalizeTags(raw: unknown): string[] {
  let parts: string[] = [];
  if (Array.isArray(raw)) {
    parts = raw.map((e) => String(e ?? ""));
  } else if (typeof raw === "string" && raw.trim().length > 0) {
    try {
      const parsed = JSON.parse(raw);
      if (Array.isArray(parsed)) {
        parts = parsed.map((e) => String(e ?? ""));
      } else {
        parts = raw.split(/[,，\n]/);
      }
    } catch {
      parts = raw.split(/[,，\n]/);
    }
  }

  const seen = new Set<string>();
  const out: string[] = [];
  for (const p of parts) {
    const clean = p.trim().replace(/\s+/g, " ").slice(0, 30);
    if (!clean) continue;
    const key = clean.toLowerCase();
    if (!seen.has(key)) {
      seen.add(key);
      out.push(clean);
      if (out.length >= 20) break;
    }
  }
  return out;
}

function skipSubBlocks(bytes: Uint8Array, offset: number): number | null {
  let cursor = offset;
  while (cursor < bytes.length) {
    const sz = bytes[cursor++];
    if (sz === 0) return cursor;
    if (cursor + sz > bytes.length) return null;
    cursor += sz;
  }
  return null;
}

function validateGifBinary(bytes: Uint8Array): { ok: true; meta: GifMeta } | { ok: false; error: string } {
  if (bytes.length === 0) return { ok: false, error: "GIF file is empty." };
  if (bytes.length > MAX_BYTES) return { ok: false, error: "GIF exceeds 20 MiB limit." };
  if (bytes.length < 14) return { ok: false, error: "File too short to be a valid GIF." };

  const header = new TextDecoder("ascii").decode(bytes.subarray(0, 6));
  if (header !== "GIF87a" && header !== "GIF89a") {
    return { ok: false, error: "Invalid GIF signature (expected GIF87a or GIF89a)." };
  }

  const width = bytes[6] | (bytes[7] << 8);
  const height = bytes[8] | (bytes[9] << 8);
  const packedLsd = bytes[10];

  if (width <= 0 || height <= 0 || width > MAX_DIMENSION || height > MAX_DIMENSION) {
    return { ok: false, error: `Invalid GIF dimensions (${width}x${height}, max ${MAX_DIMENSION}px).` };
  }

  let offset = 13;
  if ((packedLsd & 0x80) !== 0) {
    const gctSize = 3 * (1 << ((packedLsd & 0x07) + 1));
    if (offset + gctSize > bytes.length) return { ok: false, error: "Truncated Global Color Table." };
    offset += gctSize;
  }

  let frameCount = 0;
  let hasTransparency = false;
  let sawTrailer = false;

  while (offset < bytes.length) {
    const blockId = bytes[offset++];
    if (blockId === 0x3b) {
      sawTrailer = true;
      break;
    }
    if (blockId === 0x21) {
      if (offset >= bytes.length) return { ok: false, error: "Truncated extension block." };
      const label = bytes[offset++];
      if (label === 0xf9) {
        if (offset + 6 > bytes.length || bytes[offset] !== 4 || bytes[offset + 5] !== 0) {
          return { ok: false, error: "Malformed Graphic Control Extension." };
        }
        if ((bytes[offset + 1] & 0x01) !== 0) hasTransparency = true;
        offset += 6;
      } else {
        const next = skipSubBlocks(bytes, offset);
        if (next === null) return { ok: false, error: "Truncated extension sub-blocks." };
        offset = next;
      }
    } else if (blockId === 0x2c) {
      if (offset + 9 > bytes.length) return { ok: false, error: "Truncated Image Descriptor." };
      const fw = bytes[offset + 4] | (bytes[offset + 5] << 8);
      const fh = bytes[offset + 6] | (bytes[offset + 7] << 8);
      const packedImg = bytes[offset + 8];
      offset += 9;
      if (fw <= 0 || fh <= 0 || fw > MAX_DIMENSION || fh > MAX_DIMENSION) {
        return { ok: false, error: `Invalid frame dimensions (${fw}x${fh}).` };
      }
      if ((packedImg & 0x80) !== 0) {
        const lctSize = 3 * (1 << ((packedImg & 0x07) + 1));
        if (offset + lctSize > bytes.length) return { ok: false, error: "Truncated Local Color Table." };
        offset += lctSize;
      }
      if (offset >= bytes.length) return { ok: false, error: "Missing LZW data." };
      const minCodeSize = bytes[offset++];
      if (minCodeSize < 2 || minCodeSize > 8) {
        return { ok: false, error: `Invalid LZW minimum code size (${minCodeSize}).` };
      }
      const next = skipSubBlocks(bytes, offset);
      if (next === null) return { ok: false, error: "Truncated frame LZW sub-blocks." };
      offset = next;

      frameCount++;
      if (frameCount > MAX_FRAMES) {
        return { ok: false, error: `GIF exceeds max frame count (${MAX_FRAMES}).` };
      }
      if (width * height * frameCount > MAX_TOTAL_PIXELS) {
        return { ok: false, error: `GIF exceeds total decoded pixel budget (${MAX_TOTAL_PIXELS}).` };
      }
    } else {
      return { ok: false, error: `Unknown GIF block marker 0x${blockId.toString(16)}.` };
    }
  }

  if (frameCount === 0) return { ok: false, error: "GIF contains zero frames." };
  if (!sawTrailer) return { ok: false, error: "GIF missing trailer byte (truncated)." };

  return { ok: true, meta: { width, height, frameCount, hasTransparency } };
}

function isBlockedIp(ip: string): boolean {
  const lower = ip.toLowerCase();
  // IPv4 private / loopback / link-local / CGNAT / metadata
  const v4 = lower.match(/^(\d+)\.(\d+)\.(\d+)\.(\d+)$/);
  if (v4) {
    const [a, b] = [Number(v4[1]), Number(v4[2])];
    if (a === 0 || a === 10 || a === 127) return true;
    if (a === 169 && b === 254) return true;
    if (a === 172 && b >= 16 && b <= 31) return true;
    if (a === 192 && b === 168) return true;
    if (a === 100 && b >= 64 && b <= 127) return true;
    if (a >= 224) return true;
    return false;
  }
  // IPv6 loopback, link-local, ULA, IPv4-mapped
  if (
    lower === "::1" ||
    lower === "::" ||
    lower.startsWith("fe80:") ||
    lower.startsWith("fc") ||
    lower.startsWith("fd") ||
    lower.startsWith("::ffff:")
  ) {
    return true;
  }
  return false;
}

async function fetchGifWithSsrfGuard(rawUrl: string): Promise<Uint8Array> {
  let parsed: URL;
  try {
    parsed = new URL(rawUrl);
  } catch {
    throw new Error("Invalid URL.");
  }
  if (parsed.protocol !== "https:") {
    throw new Error("Only https:// URLs are allowed for gif_url.");
  }
  const host = parsed.hostname;
  if (!host || host === "localhost" || host.endsWith(".local") || isBlockedIp(host)) {
    throw new Error("Target host is blocked by SSRF policy.");
  }

  const resolved: string[] = [];
  for (const recordType of ["A", "AAAA"] as const) {
    try {
      const ips = await Deno.resolveDns(host, recordType);
      resolved.push(...ips);
    } catch {
      // Ignore missing A/AAAA record type
    }
  }
  if (resolved.length === 0) {
    throw new Error("Failed to resolve target host DNS.");
  }
  for (const ip of resolved) {
    if (isBlockedIp(ip)) {
      throw new Error("Resolved IP is blocked by SSRF policy.");
    }
  }

  const controller = new AbortController();
  const timeout = setTimeout(() => controller.abort(), 15_000);
  try {
    const res = await fetch(parsed.toString(), {
      method: "GET",
      redirect: "error",
      signal: controller.signal,
    });
    if (!res.ok) {
      throw new Error(`Remote server returned HTTP ${res.status}.`);
    }
    const contentLen = Number(res.headers.get("content-length") ?? "0");
    if (contentLen > MAX_BYTES) {
      throw new Error("Remote GIF exceeds 20 MiB limit.");
    }
    if (!res.body) throw new Error("Empty response body.");

    const reader = res.body.getReader();
    const chunks: Uint8Array[] = [];
    let total = 0;
    while (true) {
      const { done, value } = await reader.read();
      if (done) break;
      if (value) {
        total += value.byteLength;
        if (total > MAX_BYTES) {
          await reader.cancel();
          throw new Error("Remote GIF stream exceeded 20 MiB limit.");
        }
        chunks.push(value);
      }
    }

    const out = new Uint8Array(total);
    let pos = 0;
    for (const c of chunks) {
      out.set(c, pos);
      pos += c.byteLength;
    }
    return out;
  } finally {
    clearTimeout(timeout);
  }
}

Deno.serve(async (req: Request): Promise<Response> => {
  if (req.method !== "POST") {
    return jsonResponse({ ok: false, error: "Method not allowed. Use POST." }, 405);
  }

  const supabaseUrl = Deno.env.get("SUPABASE_URL");
  const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!supabaseUrl || !serviceRoleKey) {
    return jsonResponse({ ok: false, error: "Server configuration missing." }, 500);
  }

  const rawToken = req.headers.get("x-memesync-token")?.trim();
  if (!rawToken || !rawToken.startsWith("ms_ingest_")) {
    return jsonResponse({ ok: false, error: "Missing or invalid X-MemeSync-Token header." }, 401);
  }

  const admin = createClient(supabaseUrl, serviceRoleKey, {
    auth: { persistSession: false, autoRefreshToken: false },
  });

  // 1. Validate personal write-only ingest token (SHA-256 hash lookup)
  const tokenHash = await sha256Hex(new TextEncoder().encode(rawToken));
  const { data: tokenRow, error: tokenErr } = await admin
    .from("ingest_tokens")
    .select("id, user_id, revoked_at")
    .eq("token_sha256", tokenHash)
    .maybeSingle();

  if (tokenErr || !tokenRow || tokenRow.revoked_at !== null) {
    return jsonResponse({ ok: false, error: "Unauthorized or revoked ingest token." }, 401);
  }

  // 2. Enforce fixed-window rate limit (30 req/min)
  const { data: allowed, error: rlErr } = await admin.rpc(
    "rpc_consume_ingest_rate_limit",
    { p_token_id: tokenRow.id, p_max_per_minute: RATE_LIMIT_PER_MIN },
  );
  if (rlErr || allowed !== true) {
    return jsonResponse({ ok: false, error: "Rate limit exceeded (30 requests/min)." }, 429);
  }

  await admin
    .from("ingest_tokens")
    .update({ last_used_at: new Date().toISOString() })
    .eq("id", tokenRow.id);

  const userId: string = tokenRow.user_id;
  const idempotencyKey = req.headers.get("idempotency-key")?.trim() || null;

  if (idempotencyKey) {
    const uuidRegex = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
    if (!uuidRegex.test(idempotencyKey)) {
      return jsonResponse({ ok: false, error: "Idempotency-Key must be a valid UUID." }, 400);
    }
    const { data: prevOp } = await admin
      .from("operation_log")
      .select("result_json")
      .eq("user_id", userId)
      .eq("operation_id", idempotencyKey)
      .maybeSingle();
    if (prevOp?.result_json) {
      return jsonResponse({ ok: true, idempotent_replay: true, ...prevOp.result_json });
    }
  }

  // 3. Parse multipart GIF upload OR JSON (kaomoji / gif_url)
  const contentType = req.headers.get("content-type")?.toLowerCase() ?? "";

  let mode: "gif_bytes" | "kaomoji";
  let gifBytes: Uint8Array | null = null;
  let kaomojiText = "";
  let title = "";
  let category = "";
  let tags: string[] = [];
  let isFavorite = false;

  try {
    if (contentType.includes("multipart/form-data")) {
      const form = await req.formData();
      const fileEntry = form.get("file");
      if (!(fileEntry instanceof File)) {
        return jsonResponse({ ok: false, error: "Missing 'file' field in multipart/form-data." }, 400);
      }
      if (fileEntry.size > MAX_BYTES) {
        return jsonResponse({ ok: false, error: "Uploaded GIF exceeds 20 MiB limit." }, 413);
      }
      gifBytes = new Uint8Array(await fileEntry.arrayBuffer());
      const defaultName = fileEntry.name.replace(/\.gif$/i, "");
      title = normalizeTitle(form.get("title") ?? defaultName);
      category = normalizeCategory(form.get("category"));
      tags = normalizeTags(form.get("tags"));
      isFavorite = String(form.get("is_favorite") ?? "").toLowerCase() === "true";
      mode = "gif_bytes";
    } else if (contentType.includes("application/json")) {
      const payload = await req.json();
      const payloadType = String(payload?.type ?? "").toLowerCase();
      title = normalizeTitle(payload?.title);
      category = normalizeCategory(payload?.category);
      tags = normalizeTags(payload?.tags);
      isFavorite = payload?.is_favorite === true;

      if (payloadType === "kaomoji") {
        kaomojiText = String(payload?.text ?? "").trim();
        if (kaomojiText.length === 0 || kaomojiText.length > MAX_KAOMOJI_CHARS) {
          return jsonResponse(
            { ok: false, error: `Kaomoji text must be 1..${MAX_KAOMOJI_CHARS} characters.` },
            400,
          );
        }
        if (!title) title = kaomojiText.slice(0, 100);
        mode = "kaomoji";
      } else if (payloadType === "gif_url") {
        const urlStr = String(payload?.url ?? "").trim();
        gifBytes = await fetchGifWithSsrfGuard(urlStr);
        if (!title) title = "Muse GIF";
        mode = "gif_bytes";
      } else {
        return jsonResponse(
          { ok: false, error: "JSON payload 'type' must be 'kaomoji' or 'gif_url'." },
          400,
        );
      }
    } else {
      return jsonResponse(
        { ok: false, error: "Unsupported Content-Type. Use multipart/form-data or application/json." },
        415,
      );
    }
  } catch (err) {
    return jsonResponse(
      { ok: false, error: err instanceof Error ? err.message : "Failed to parse request." },
      400,
    );
  }

  // 4. Execute validated insert with deduplication
  if (mode === "kaomoji") {
    const hash = await sha256Hex(new TextEncoder().encode(kaomojiText));
    const { data: existing } = await admin
      .from("memes")
      .select("id, item_type, sha256, title, deleted_at")
      .eq("user_id", userId)
      .eq("sha256", hash)
      .maybeSingle();

    if (existing) {
      const body = {
        status: "duplicate",
        id: existing.id,
        item_type: existing.item_type,
        sha256: existing.sha256,
        in_trash: existing.deleted_at !== null,
      };
      if (idempotencyKey) {
        await admin.from("operation_log").upsert({
          user_id: userId,
          operation_id: idempotencyKey,
          op_type: "ingest_kaomoji",
          meme_id: existing.id,
          result_json: body,
        });
      }
      return jsonResponse({ ok: true, ...body });
    }

    const newId = crypto.randomUUID();
    const { error: insErr } = await admin.from("memes").insert({
      id: newId,
      user_id: userId,
      item_type: "kaomoji",
      text_content: kaomojiText,
      sha256: hash,
      title,
      category,
      tags,
      is_favorite: isFavorite,
      revision: 1,
    });
    if (insErr) {
      return jsonResponse({ ok: false, error: `Database insert failed: ${insErr.message}` }, 500);
    }

    const body = { status: "created", id: newId, item_type: "kaomoji", sha256: hash };
    if (idempotencyKey) {
      await admin.from("operation_log").upsert({
        user_id: userId,
        operation_id: idempotencyKey,
        op_type: "ingest_kaomoji",
        meme_id: newId,
        result_json: body,
      });
    }
    return jsonResponse({ ok: true, ...body }, 201);
  }

  // GIF upload path
  const validation = validateGifBinary(gifBytes!);
  if (!validation.ok) {
    return jsonResponse({ ok: false, error: validation.error }, 400);
  }

  const hash = await sha256Hex(gifBytes!);
  const { data: existingGif } = await admin
    .from("memes")
    .select("id, item_type, sha256, title, deleted_at")
    .eq("user_id", userId)
    .eq("sha256", hash)
    .maybeSingle();

  if (existingGif) {
    const body = {
      status: "duplicate",
      id: existingGif.id,
      item_type: existingGif.item_type,
      sha256: existingGif.sha256,
      in_trash: existingGif.deleted_at !== null,
    };
    if (idempotencyKey) {
      await admin.from("operation_log").upsert({
        user_id: userId,
        operation_id: idempotencyKey,
        op_type: "ingest_gif",
        meme_id: existingGif.id,
        result_json: body,
      });
    }
    return jsonResponse({ ok: true, ...body });
  }

  const newId = crypto.randomUUID();
  const objectPath = `${userId}/${newId}/${hash}.gif`;
  const { error: uploadErr } = await admin.storage
    .from("memes")
    .upload(objectPath, gifBytes!, {
      contentType: "image/gif",
      upsert: false,
    });
  if (uploadErr) {
    return jsonResponse({ ok: false, error: `Storage upload failed: ${uploadErr.message}` }, 500);
  }

  const { error: dbErr } = await admin.from("memes").insert({
    id: newId,
    user_id: userId,
    item_type: "gif",
    sha256: hash,
    object_path: objectPath,
    byte_size: gifBytes!.byteLength,
    width: validation.meta.width,
    height: validation.meta.height,
    frame_count: validation.meta.frameCount,
    has_transparency: validation.meta.hasTransparency,
    title: title || "Muse GIF",
    category,
    tags,
    is_favorite: isFavorite,
    revision: 1,
  });

  if (dbErr) {
    // Best-effort cleanup of just-uploaded object on DB error
    await admin.storage.from("memes").remove([objectPath]);
    return jsonResponse({ ok: false, error: `Database insert failed: ${dbErr.message}` }, 500);
  }

  const body = {
    status: "created",
    id: newId,
    item_type: "gif",
    sha256: hash,
    byte_size: gifBytes!.byteLength,
    width: validation.meta.width,
    height: validation.meta.height,
    frame_count: validation.meta.frameCount,
  };
  if (idempotencyKey) {
    await admin.from("operation_log").upsert({
      user_id: userId,
      operation_id: idempotencyKey,
      op_type: "ingest_gif",
      meme_id: newId,
      result_json: body,
    });
  }
  return jsonResponse({ ok: true, ...body }, 201);
});
