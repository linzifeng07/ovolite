// ovolite Controlled AI Organize Bridge for Muse & External Agents (Scheme A)
// Deploy with: supabase functions deploy organize-items --no-verify-jwt
//
// Security boundaries:
// - Authenticated strictly via `X-MemeSync-Organize-Token` (`ms_org_...`, scope='organize').
// - Respects user's server-side toggle `user_ai_settings.organize_api_enabled` (403 if OFF).
// - Rate-limited to 30 req/min per token.
// - GET returns active items needing classification + existing categories + 5-min signed URLs.
// - POST updates ONLY `title`, `category`, `tags` with optimistic locking (`base_revision`).
// - NEVER deletes items, NEVER modifies binary GIFs, NEVER exposes permanent object URLs.

import { createClient } from "npm:@supabase/supabase-js@2";

const RATE_LIMIT_PER_MIN = 30;
const SIGNED_URL_TTL_SECONDS = 300; // 5 minutes
const MAX_GET_LIMIT = 30;
const MAX_POST_BATCH = 30;
const DEFAULT_STARTER_CATEGORIES = ["猫猫", "动漫", "搞笑", "日常"];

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
    parts = raw.split(/[,，\n]/);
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

function looksLikeMessyAutoTitle(title: string): boolean {
  const t = title.trim();
  if (!t) return true;
  // Common camera/download/hash filenames like IMG_1234, image, dropped_170000, a1b2c3d4...
  return /^(img[_-]?\d+|image|gif|dropped[_-]?\d+|photo[_-]?\d+|mmexport\d+|wx_camera_\d+|[0-9a-f]{12,}|\d{6,})$/i.test(t);
}

Deno.serve(async (req: Request): Promise<Response> => {
  if (req.method !== "GET" && req.method !== "POST") {
    return jsonResponse({ ok: false, error: "Method not allowed. Use GET or POST." }, 405);
  }

  const supabaseUrl = Deno.env.get("SUPABASE_URL");
  const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!supabaseUrl || !serviceRoleKey) {
    return jsonResponse({ ok: false, error: "Server configuration missing." }, 500);
  }

  const rawToken = req.headers.get("x-memesync-organize-token")?.trim();
  if (!rawToken || !rawToken.startsWith("ms_org_")) {
    return jsonResponse(
      { ok: false, error: "Missing or invalid X-MemeSync-Organize-Token header." },
      401,
    );
  }

  const admin = createClient(supabaseUrl, serviceRoleKey, {
    auth: { persistSession: false, autoRefreshToken: false },
  });

  // 1. Validate organize-scoped token (SHA-256 hash lookup)
  const tokenHash = await sha256Hex(new TextEncoder().encode(rawToken));
  const { data: tokenRow, error: tokenErr } = await admin
    .from("ingest_tokens")
    .select("id, user_id, scope, revoked_at")
    .eq("token_sha256", tokenHash)
    .maybeSingle();

  if (
    tokenErr ||
    !tokenRow ||
    tokenRow.revoked_at !== null ||
    tokenRow.scope !== "organize"
  ) {
    return jsonResponse({ ok: false, error: "Unauthorized or revoked organize token." }, 401);
  }

  // 2. Enforce rate limit (30 req/min)
  const { data: allowed, error: rlErr } = await admin.rpc(
    "rpc_consume_ingest_rate_limit",
    { p_token_id: tokenRow.id, p_max_per_minute: RATE_LIMIT_PER_MIN },
  );
  if (rlErr || allowed !== true) {
    return jsonResponse({ ok: false, error: "Rate limit exceeded (30 requests/min)." }, 429);
  }

  const userId: string = tokenRow.user_id;

  // 3. Enforce user's Scheme A switch (`user_ai_settings.organize_api_enabled`)
  const { data: aiSettings } = await admin
    .from("user_ai_settings")
    .select("organize_api_enabled, allow_new_categories, priority_primary")
    .eq("user_id", userId)
    .maybeSingle();

  const organizeApiEnabled = aiSettings?.organize_api_enabled ?? true;
  const allowNewCategories = aiSettings?.allow_new_categories ?? false;
  const priorityPrimary = aiSettings?.priority_primary ?? "app_api";

  if (!organizeApiEnabled) {
    return jsonResponse(
      {
        ok: false,
        error: "Scheme A (Muse organize API) is currently switched OFF in ovolite settings.",
      },
      403,
    );
  }

  await admin
    .from("ingest_tokens")
    .update({ last_used_at: new Date().toISOString() })
    .eq("id", tokenRow.id);

  // Gather caller's active categories
  const { data: catRows } = await admin
    .from("memes")
    .select("category")
    .eq("user_id", userId)
    .is("deleted_at", null);

  const categorySet = new Set<string>(DEFAULT_STARTER_CATEGORIES);
  for (const r of catRows ?? []) {
    const c = normalizeCategory(r.category);
    if (c) categorySet.add(c);
  }
  const existingCategories = Array.from(categorySet);

  // ---------------------------------------------------------------------------
  // GET: Fetch items pending classification + 5-min signed preview URLs
  // ---------------------------------------------------------------------------
  if (req.method === "GET") {
    const url = new URL(req.url);
    const filter = (url.searchParams.get("filter") || "unclassified").toLowerCase();
    const limitRaw = Number(url.searchParams.get("limit") || "15");
    const offsetRaw = Number(url.searchParams.get("offset") || "0");
    const includeGifUrl = (url.searchParams.get("include_gif_url") || "true") !== "false";

    const limit = Math.max(1, Math.min(MAX_GET_LIMIT, Number.isFinite(limitRaw) ? Math.floor(limitRaw) : 15));
    const offset = Math.max(0, Number.isFinite(offsetRaw) ? Math.floor(offsetRaw) : 0);

    let query = admin
      .from("memes")
      .select(
        "id, item_type, text_content, title, category, tags, width, height, frame_count, byte_size, object_path, thumb_object_path, revision, created_at, updated_at",
      )
      .eq("user_id", userId)
      .is("deleted_at", null)
      .order("created_at", { ascending: false });

    const { data: allActive, error: listErr } = await query;
    if (listErr) {
      return jsonResponse({ ok: false, error: `Query failed: ${listErr.message}` }, 500);
    }

    const filtered = (allActive ?? []).filter((row) => {
      if (filter === "all") return true;
      const catEmpty = !normalizeCategory(row.category);
      const tagsEmpty = !Array.isArray(row.tags) || row.tags.length === 0;
      const messyTitle = looksLikeMessyAutoTitle(String(row.title ?? ""));
      return catEmpty || tagsEmpty || messyTitle;
    });

    const page = filtered.slice(offset, offset + limit);
    const enriched = [];

    for (const row of page) {
      let thumbSignedUrl: string | null = null;
      let gifSignedUrl: string | null = null;

      if (row.item_type === "gif") {
        if (row.thumb_object_path) {
          const { data: signed } = await admin.storage
            .from("memes")
            .createSignedUrl(row.thumb_object_path, SIGNED_URL_TTL_SECONDS);
          thumbSignedUrl = signed?.signedUrl ?? null;
        }
        if (includeGifUrl && row.object_path) {
          const { data: signed } = await admin.storage
            .from("memes")
            .createSignedUrl(row.object_path, SIGNED_URL_TTL_SECONDS);
          gifSignedUrl = signed?.signedUrl ?? null;
        }
      }

      enriched.push({
        id: row.id,
        revision: row.revision,
        item_type: row.item_type,
        title: row.title,
        category: row.category,
        tags: row.tags ?? [],
        text_content: row.text_content,
        width: row.width,
        height: row.height,
        frame_count: row.frame_count,
        byte_size: row.byte_size,
        thumb_signed_url: thumbSignedUrl,
        gif_signed_url: gifSignedUrl,
        signed_url_expires_in_seconds: SIGNED_URL_TTL_SECONDS,
      });
    }

    return jsonResponse({
      ok: true,
      filter,
      priority_primary: priorityPrimary,
      allow_new_categories: allowNewCategories,
      existing_categories: existingCategories,
      total_matching: filtered.length,
      offset,
      limit,
      items: enriched,
    });
  }

  // ---------------------------------------------------------------------------
  // POST: Apply batch metadata updates (`title`, `category`, `tags` ONLY)
  // ---------------------------------------------------------------------------
  let payload: Record<string, unknown>;
  try {
    payload = (await req.json()) as Record<string, unknown>;
  } catch {
    return jsonResponse({ ok: false, error: "Invalid JSON body." }, 400);
  }

  const rawItems = Array.isArray(payload.items) ? payload.items : [];
  if (rawItems.length === 0) {
    return jsonResponse({ ok: false, error: "Field `items` must be a non-empty array." }, 400);
  }
  if (rawItems.length > MAX_POST_BATCH) {
    return jsonResponse(
      { ok: false, error: `Maximum ${MAX_POST_BATCH} items per POST batch.` },
      400,
    );
  }

  const results: Array<Record<string, unknown>> = [];
  let updatedCount = 0;
  let skippedCount = 0;
  let conflictCount = 0;
  let errorCount = 0;

  for (const entry of rawItems) {
    if (!entry || typeof entry !== "object") {
      errorCount++;
      results.push({ status: "invalid_entry" });
      continue;
    }

    const item = entry as Record<string, unknown>;
    const id = typeof item.id === "string" ? item.id.trim() : "";
    const baseRevision = Number(item.base_revision);
    const onlyIfEmpty = item.only_if_empty !== false; // default true

    if (!id || !Number.isInteger(baseRevision) || baseRevision < 1) {
      errorCount++;
      results.push({ id, status: "invalid_arguments", error: "id and base_revision are required." });
      continue;
    }

    const { data: current, error: fetchErr } = await admin
      .from("memes")
      .select("id, title, category, tags, revision, deleted_at")
      .eq("id", id)
      .eq("user_id", userId)
      .maybeSingle();

    if (fetchErr || !current || current.deleted_at !== null) {
      errorCount++;
      results.push({ id, status: "not_found" });
      continue;
    }

    if (Number(current.revision) !== baseRevision) {
      conflictCount++;
      results.push({
        id,
        status: "revision_conflict",
        current_revision: current.revision,
      });
      continue;
    }

    const curTitle = String(current.title ?? "");
    const curCategory = normalizeCategory(current.category);
    const curTags = Array.isArray(current.tags) ? current.tags.map(String) : [];

    const reqTitle = item.title !== undefined ? normalizeTitle(item.title) : null;
    const reqCategory = item.category !== undefined ? normalizeCategory(item.category) : null;
    const reqTags = item.tags !== undefined ? normalizeTags(item.tags) : null;

    if (
      !allowNewCategories &&
      reqCategory &&
      !existingCategories.includes(reqCategory)
    ) {
      errorCount++;
      results.push({
        id,
        status: "rejected_unknown_category",
        category: reqCategory,
        allowed_categories: existingCategories,
      });
      continue;
    }

    const nextTitle = reqTitle && (!onlyIfEmpty || looksLikeMessyAutoTitle(curTitle))
      ? reqTitle
      : curTitle;
    const nextCategory = reqCategory && (!onlyIfEmpty || !curCategory)
      ? reqCategory
      : curCategory;
    const nextTags = reqTags && reqTags.length > 0
      ? (onlyIfEmpty && curTags.length > 0
        ? normalizeTags([...curTags, ...reqTags])
        : reqTags)
      : curTags;

    const noChange =
      nextTitle === curTitle &&
      nextCategory === curCategory &&
      JSON.stringify(nextTags) === JSON.stringify(curTags);

    if (noChange) {
      skippedCount++;
      results.push({ id, status: "skipped_unchanged", revision: current.revision });
      continue;
    }

    const { data: updated, error: updErr } = await admin
      .from("memes")
      .update({
        title: nextTitle,
        category: nextCategory,
        tags: nextTags,
        revision: baseRevision + 1,
        updated_at: new Date().toISOString(),
      })
      .eq("id", id)
      .eq("user_id", userId)
      .eq("revision", baseRevision)
      .is("deleted_at", null)
      .select("id, title, category, tags, revision")
      .maybeSingle();

    if (updErr || !updated) {
      conflictCount++;
      results.push({ id, status: "revision_conflict" });
      continue;
    }

    updatedCount++;
    results.push({
      id: updated.id,
      status: "updated",
      title: updated.title,
      category: updated.category,
      tags: updated.tags,
      revision: updated.revision,
    });
  }

  return jsonResponse({
    ok: true,
    summary: {
      updated: updatedCount,
      skipped: skippedCount,
      conflicts: conflictCount,
      errors: errorCount,
    },
    results,
  });
});
