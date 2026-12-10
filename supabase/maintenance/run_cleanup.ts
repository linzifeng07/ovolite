// Trusted Admin Maintenance Runner (DO NOT deploy to client devices)
// Usage:
//   DRY_RUN=true  SUPABASE_URL=... SUPABASE_SERVICE_ROLE_KEY=... deno run --allow-env --allow-net supabase/maintenance/run_cleanup.ts
//   DRY_RUN=false SUPABASE_URL=... SUPABASE_SERVICE_ROLE_KEY=... deno run --allow-env --allow-net supabase/maintenance/run_cleanup.ts

import { createClient } from "npm:@supabase/supabase-js@2";

const url = Deno.env.get("SUPABASE_URL");
const key = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
const dryRun = (Deno.env.get("DRY_RUN") ?? "true").toLowerCase() !== "false";

if (!url || !key) {
  console.error("Missing SUPABASE_URL or SUPABASE_SERVICE_ROLE_KEY.");
  Deno.exit(1);
}

const admin = createClient(url, key, {
  auth: { persistSession: false, autoRefreshToken: false },
});

const cutoffExpired = new Date(Date.now() - 30 * 24 * 60 * 60 * 1000).toISOString();
const cutoffOrphan = Date.now() - 24 * 60 * 60 * 1000;

const { data: memes, error: memesErr } = await admin
  .from("memes")
  .select("id, object_path, thumb_object_path, deleted_at");
if (memesErr) throw memesErr;

const activeRefs = new Set<string>();
const expiredPaths = new Set<string>();

for (const m of memes ?? []) {
  const isExpired = m.deleted_at !== null && m.deleted_at < cutoffExpired;
  for (const p of [m.object_path, m.thumb_object_path]) {
    if (!p) continue;
    if (isExpired) {
      expiredPaths.add(p);
    } else {
      activeRefs.add(p);
    }
  }
}

// List top-level user folders in private bucket `memes`
const toDelete: { path: string; reason: string }[] = [];
const { data: userFolders, error: listErr } = await admin.storage.from("memes").list("", { limit: 1000 });
if (listErr) throw listErr;

for (const uf of userFolders ?? []) {
  if (!uf.name) continue;
  const { data: memeFolders } = await admin.storage.from("memes").list(uf.name, { limit: 1000 });
  for (const mf of memeFolders ?? []) {
    if (!mf.name) continue;
    const prefix = `${uf.name}/${mf.name}`;
    const { data: files } = await admin.storage.from("memes").list(prefix, { limit: 100 });
    for (const f of files ?? []) {
      const fullPath = `${prefix}/${f.name}`;
      if (expiredPaths.has(fullPath) && !activeRefs.has(fullPath)) {
        toDelete.push({ path: fullPath, reason: "tombstone_expired_gt_30d" });
      } else if (!activeRefs.has(fullPath)) {
        const createdMs = f.created_at ? Date.parse(f.created_at) : Date.now();
        if (createdMs < cutoffOrphan) {
          toDelete.push({ path: fullPath, reason: "orphan_unreferenced_gt_24h" });
        }
      }
    }
  }
}

console.log(`Maintenance scan complete (DRY_RUN=${dryRun}). Eligible objects: ${toDelete.length}`);
for (const item of toDelete) {
  console.log(`  [${item.reason}] ${item.path}`);
}

if (!dryRun && toDelete.length > 0) {
  const paths = toDelete.map((i) => i.path);
  const { error: rmErr } = await admin.storage.from("memes").remove(paths);
  if (rmErr) {
    console.error("Cleanup failed:", rmErr.message);
    Deno.exit(1);
  }
  console.log(`Successfully deleted ${paths.length} objects. Tombstone DB rows preserved.`);
}
