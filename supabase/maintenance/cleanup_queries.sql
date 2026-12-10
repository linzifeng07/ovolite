-- MemeSync Trusted Maintenance Queries (Admin / SQL Editor ONLY)
-- Never expose these operations to client apps.
--
-- Rule 1: Orphan storage objects are ONLY eligible after 24 hours with zero references in public.memes.
-- Rule 2: Expired tombstones (> 30 days) have their Storage binaries purged while
--         keeping the public.memes tombstone & (user_id, sha256) dedup row intact.

-- ===========================================================================
-- A. DRY RUN: Preview orphan storage objects older than 24 hours
-- ===========================================================================
SELECT
  o.id,
  o.name,
  o.created_at,
  (o.metadata->>'size')::bigint AS byte_size
FROM storage.objects o
WHERE o.bucket_id = 'memes'
  AND o.created_at < now() - interval '24 hours'
  AND NOT EXISTS (
    SELECT 1
    FROM public.memes m
    WHERE m.object_path = o.name OR m.thumb_object_path = o.name
  )
ORDER BY o.created_at ASC;

-- ===========================================================================
-- B. DRY RUN: Preview storage objects belonging to >30-day expired tombstones
-- ===========================================================================
SELECT
  m.id AS meme_id,
  m.user_id,
  m.deleted_at,
  o.name AS storage_object_path
FROM public.memes m
JOIN storage.objects o
  ON o.bucket_id = 'memes'
  AND (o.name = m.object_path OR o.name = m.thumb_object_path)
WHERE m.deleted_at IS NOT NULL
  AND m.deleted_at < now() - interval '30 days'
ORDER BY m.deleted_at ASC;

-- Note: To actually delete listed paths cleanly via Supabase Storage API
-- (recommended over direct SQL DELETE on storage.objects so underlying S3/R2
-- blobs are purged cleanly), run `supabase/maintenance/run_cleanup.ts` with
-- SUPABASE_URL + SUPABASE_SERVICE_ROLE_KEY from a trusted admin shell.
