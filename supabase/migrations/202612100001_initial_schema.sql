-- MemeSync Stage 2 Initial Schema, RLS, Controlled RPCs, and Private Storage
-- Target: Supabase PostgreSQL 15+

CREATE EXTENSION IF NOT EXISTS pgcrypto WITH SCHEMA extensions;

-- ---------------------------------------------------------------------------
-- 1. Helper: Normalize tags array (trim, dedup case-insensitively, cap 20x30)
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public._memesync_normalize_tags(p_tags text[])
RETURNS text[]
LANGUAGE plpgsql
IMMUTABLE
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_raw text;
  v_clean text;
  v_lower text;
  v_seen text[] := '{}';
  v_out text[] := '{}';
BEGIN
  IF p_tags IS NULL THEN
    RETURN '{}';
  END IF;

  FOREACH v_raw IN ARRAY p_tags LOOP
    v_clean := left(regexp_replace(btrim(coalesce(v_raw, '')), '\s+', ' ', 'g'), 30);
    IF v_clean = '' THEN
      CONTINUE;
    END IF;
    v_lower := lower(v_clean);
    IF NOT (v_lower = ANY(v_seen)) THEN
      v_seen := array_append(v_seen, v_lower);
      v_out := array_append(v_out, v_clean);
      IF cardinality(v_out) >= 20 THEN
        EXIT;
      END IF;
    END IF;
  END LOOP;

  RETURN v_out;
END;
$$;

-- ---------------------------------------------------------------------------
-- 2. Tables
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.memes (
  id uuid PRIMARY KEY,
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  item_type text NOT NULL DEFAULT 'gif' CHECK (item_type IN ('gif', 'kaomoji')),
  text_content text,
  sha256 text NOT NULL CHECK (sha256 ~ '^[0-9a-f]{64}$'),
  object_path text,
  thumb_object_path text,
  byte_size integer,
  width integer,
  height integer,
  frame_count integer,
  has_transparency boolean NOT NULL DEFAULT false,
  title text NOT NULL DEFAULT '' CHECK (char_length(title) <= 100),
  category text NOT NULL DEFAULT '' CHECK (char_length(category) <= 30),
  tags text[] NOT NULL DEFAULT '{}' CHECK (cardinality(tags) <= 20),
  is_favorite boolean NOT NULL DEFAULT false,
  revision bigint NOT NULL DEFAULT 1 CHECK (revision >= 1),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  deleted_at timestamptz,
  CONSTRAINT memes_user_sha256_unique UNIQUE (user_id, sha256),
  CONSTRAINT memes_type_fields_check CHECK (
    (
      item_type = 'gif'
      AND text_content IS NULL
      AND byte_size BETWEEN 1 AND 20971520
      AND width BETWEEN 1 AND 2048
      AND height BETWEEN 1 AND 2048
      AND frame_count BETWEEN 1 AND 500
      AND (width::bigint * height::bigint * frame_count::bigint) <= 100000000
      AND object_path = (user_id::text || '/' || id::text || '/' || sha256 || '.gif')
      AND (
        thumb_object_path IS NULL
        OR thumb_object_path = (user_id::text || '/' || id::text || '/thumb.png')
      )
    )
    OR
    (
      item_type = 'kaomoji'
      AND text_content IS NOT NULL
      AND char_length(btrim(text_content)) BETWEEN 1 AND 500
      AND object_path IS NULL
      AND thumb_object_path IS NULL
      AND byte_size IS NULL
      AND width IS NULL
      AND height IS NULL
      AND frame_count IS NULL
    )
  )
);

CREATE INDEX IF NOT EXISTS idx_memes_user_updated
  ON public.memes (user_id, updated_at DESC);

CREATE INDEX IF NOT EXISTS idx_memes_user_deleted
  ON public.memes (user_id, deleted_at);

CREATE TABLE IF NOT EXISTS public.operation_log (
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  operation_id uuid NOT NULL,
  op_type text NOT NULL,
  meme_id uuid,
  result_json jsonb NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (user_id, operation_id)
);

CREATE TABLE IF NOT EXISTS public.ingest_tokens (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  label text NOT NULL CHECK (char_length(btrim(label)) BETWEEN 1 AND 60),
  token_sha256 text NOT NULL UNIQUE CHECK (token_sha256 ~ '^[0-9a-f]{64}$'),
  created_at timestamptz NOT NULL DEFAULT now(),
  last_used_at timestamptz,
  revoked_at timestamptz
);

CREATE INDEX IF NOT EXISTS idx_ingest_tokens_user
  ON public.ingest_tokens (user_id, created_at DESC);

CREATE TABLE IF NOT EXISTS public.ingest_rate_limits (
  token_id uuid NOT NULL REFERENCES public.ingest_tokens(id) ON DELETE CASCADE,
  window_minute timestamptz NOT NULL,
  request_count integer NOT NULL DEFAULT 1,
  PRIMARY KEY (token_id, window_minute)
);

-- ---------------------------------------------------------------------------
-- 3. Strict RLS + Revoke Direct Table Writes
-- ---------------------------------------------------------------------------
ALTER TABLE public.memes ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.memes FORCE ROW LEVEL SECURITY;

ALTER TABLE public.operation_log ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.operation_log FORCE ROW LEVEL SECURITY;

ALTER TABLE public.ingest_tokens ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.ingest_tokens FORCE ROW LEVEL SECURITY;

ALTER TABLE public.ingest_rate_limits ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.ingest_rate_limits FORCE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE public.memes, public.operation_log, public.ingest_tokens, public.ingest_rate_limits
  FROM PUBLIC, anon, authenticated;

-- Authenticated clients can only SELECT their own rows; all writes MUST go through RPCs.
GRANT SELECT ON TABLE public.memes TO authenticated;
GRANT SELECT (id, user_id, label, created_at, last_used_at, revoked_at)
  ON TABLE public.ingest_tokens TO authenticated;

DROP POLICY IF EXISTS memes_select_own ON public.memes;
CREATE POLICY memes_select_own ON public.memes
  FOR SELECT TO authenticated
  USING (auth.uid() = user_id);

DROP POLICY IF EXISTS ingest_tokens_select_own ON public.ingest_tokens;
CREATE POLICY ingest_tokens_select_own ON public.ingest_tokens
  FOR SELECT TO authenticated
  USING (auth.uid() = user_id);

-- ---------------------------------------------------------------------------
-- 4. Controlled SECURITY DEFINER RPCs
-- ---------------------------------------------------------------------------

-- 4.1 Full metadata snapshot (including tombstones) in one consistent read
CREATE OR REPLACE FUNCTION public.rpc_fetch_snapshot()
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_items jsonb;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'unauthenticated' USING ERRCODE = '28000';
  END IF;

  SELECT coalesce(
    jsonb_agg(to_jsonb(m) ORDER BY m.updated_at DESC, m.created_at DESC),
    '[]'::jsonb
  )
  INTO v_items
  FROM public.memes m
  WHERE m.user_id = v_uid;

  RETURN jsonb_build_object(
    'server_time', now(),
    'items', v_items
  );
END;
$$;

-- 4.2 Create meme (GIF or kaomoji) with idempotency, storage verification & dedup
CREATE OR REPLACE FUNCTION public.rpc_create_meme(
  p_operation_id uuid,
  p_id uuid,
  p_item_type text,
  p_text_content text,
  p_sha256 text,
  p_object_path text,
  p_thumb_object_path text,
  p_byte_size integer,
  p_width integer,
  p_height integer,
  p_frame_count integer,
  p_has_transparency boolean,
  p_title text,
  p_category text,
  p_tags text[],
  p_is_favorite boolean
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, extensions
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_prev jsonb;
  v_type text := lower(coalesce(p_item_type, 'gif'));
  v_sha text := lower(btrim(coalesce(p_sha256, '')));
  v_text text;
  v_title text := left(regexp_replace(btrim(coalesce(p_title, '')), '\s+', ' ', 'g'), 100);
  v_category text := left(regexp_replace(btrim(coalesce(p_category, '')), '\s+', ' ', 'g'), 30);
  v_tags text[] := public._memesync_normalize_tags(p_tags);
  v_expected_path text;
  v_thumb_path text := NULLIF(btrim(coalesce(p_thumb_object_path, '')), '');
  v_existing public.memes%ROWTYPE;
  v_inserted public.memes%ROWTYPE;
  v_result jsonb;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'unauthenticated' USING ERRCODE = '28000';
  END IF;

  -- Idempotency check
  SELECT result_json INTO v_prev
  FROM public.operation_log
  WHERE user_id = v_uid AND operation_id = p_operation_id;
  IF FOUND THEN
    RETURN v_prev;
  END IF;

  IF v_type NOT IN ('gif', 'kaomoji') THEN
    RAISE EXCEPTION 'invalid_item_type';
  END IF;

  IF v_type = 'kaomoji' THEN
    v_text := btrim(coalesce(p_text_content, ''));
    IF char_length(v_text) < 1 OR char_length(v_text) > 500 THEN
      RAISE EXCEPTION 'invalid_kaomoji_length';
    END IF;
    v_sha := encode(extensions.digest(convert_to(v_text, 'UTF8'), 'sha256'), 'hex');
    IF v_title = '' THEN
      v_title := left(v_text, 100);
    END IF;
    v_expected_path := NULL;
    v_thumb_path := NULL;
  ELSE
    IF v_sha !~ '^[0-9a-f]{64}$' THEN
      RAISE EXCEPTION 'invalid_sha256';
    END IF;
    v_expected_path := v_uid::text || '/' || p_id::text || '/' || v_sha || '.gif';
    IF p_object_path IS DISTINCT FROM v_expected_path THEN
      RAISE EXCEPTION 'invalid_object_path';
    END IF;

    -- Verify original GIF object actually exists in private Storage bucket
    IF NOT EXISTS (
      SELECT 1 FROM storage.objects
      WHERE bucket_id = 'memes' AND name = v_expected_path
    ) THEN
      RAISE EXCEPTION 'storage_object_not_found';
    END IF;

    IF v_thumb_path IS NOT NULL THEN
      IF v_thumb_path <> (v_uid::text || '/' || p_id::text || '/thumb.png') THEN
        RAISE EXCEPTION 'invalid_thumb_object_path';
      END IF;
      IF NOT EXISTS (
        SELECT 1 FROM storage.objects
        WHERE bucket_id = 'memes' AND name = v_thumb_path
      ) THEN
        v_thumb_path := NULL;
      END IF;
    END IF;
  END IF;

  -- Same-account deduplication (including tombstoned entries)
  SELECT * INTO v_existing
  FROM public.memes
  WHERE user_id = v_uid AND sha256 = v_sha
  FOR UPDATE;

  IF FOUND THEN
    v_result := jsonb_build_object(
      'status', 'duplicate',
      'item', to_jsonb(v_existing)
    );
    INSERT INTO public.operation_log (user_id, operation_id, op_type, meme_id, result_json)
    VALUES (v_uid, p_operation_id, 'create', v_existing.id, v_result)
    ON CONFLICT (user_id, operation_id) DO NOTHING;
    RETURN v_result;
  END IF;

  INSERT INTO public.memes (
    id, user_id, item_type, text_content, sha256,
    object_path, thumb_object_path,
    byte_size, width, height, frame_count, has_transparency,
    title, category, tags, is_favorite, revision
  )
  VALUES (
    p_id, v_uid, v_type,
    CASE WHEN v_type = 'kaomoji' THEN v_text ELSE NULL END,
    v_sha,
    v_expected_path,
    v_thumb_path,
    CASE WHEN v_type = 'gif' THEN p_byte_size ELSE NULL END,
    CASE WHEN v_type = 'gif' THEN p_width ELSE NULL END,
    CASE WHEN v_type = 'gif' THEN p_height ELSE NULL END,
    CASE WHEN v_type = 'gif' THEN p_frame_count ELSE NULL END,
    coalesce(p_has_transparency, false),
    v_title, v_category, v_tags, coalesce(p_is_favorite, false), 1
  )
  RETURNING * INTO v_inserted;

  v_result := jsonb_build_object(
    'status', 'created',
    'item', to_jsonb(v_inserted)
  );

  INSERT INTO public.operation_log (user_id, operation_id, op_type, meme_id, result_json)
  VALUES (v_uid, p_operation_id, 'create', v_inserted.id, v_result)
  ON CONFLICT (user_id, operation_id) DO NOTHING;

  RETURN v_result;
END;
$$;

-- 4.3 Optimistic-concurrency metadata update (tombstone wins over stale edit)
CREATE OR REPLACE FUNCTION public.rpc_update_meme(
  p_operation_id uuid,
  p_id uuid,
  p_base_revision bigint,
  p_title text,
  p_category text,
  p_tags text[],
  p_is_favorite boolean
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_prev jsonb;
  v_current public.memes%ROWTYPE;
  v_updated public.memes%ROWTYPE;
  v_title text := left(regexp_replace(btrim(coalesce(p_title, '')), '\s+', ' ', 'g'), 100);
  v_category text := left(regexp_replace(btrim(coalesce(p_category, '')), '\s+', ' ', 'g'), 30);
  v_tags text[] := public._memesync_normalize_tags(p_tags);
  v_result jsonb;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'unauthenticated' USING ERRCODE = '28000';
  END IF;

  SELECT result_json INTO v_prev
  FROM public.operation_log
  WHERE user_id = v_uid AND operation_id = p_operation_id;
  IF FOUND THEN
    RETURN v_prev;
  END IF;

  SELECT * INTO v_current
  FROM public.memes
  WHERE id = p_id AND user_id = v_uid
  FOR UPDATE;

  IF NOT FOUND THEN
    RETURN jsonb_build_object('status', 'not_found');
  END IF;

  IF v_current.deleted_at IS NOT NULL THEN
    RETURN jsonb_build_object(
      'status', 'deleted_conflict',
      'item', to_jsonb(v_current)
    );
  END IF;

  IF v_current.revision <> p_base_revision THEN
    RETURN jsonb_build_object(
      'status', 'revision_conflict',
      'item', to_jsonb(v_current)
    );
  END IF;

  UPDATE public.memes
  SET title = v_title,
      category = v_category,
      tags = v_tags,
      is_favorite = coalesce(p_is_favorite, is_favorite),
      revision = revision + 1,
      updated_at = now()
  WHERE id = p_id AND user_id = v_uid
  RETURNING * INTO v_updated;

  v_result := jsonb_build_object(
    'status', 'updated',
    'item', to_jsonb(v_updated)
  );

  INSERT INTO public.operation_log (user_id, operation_id, op_type, meme_id, result_json)
  VALUES (v_uid, p_operation_id, 'update', p_id, v_result)
  ON CONFLICT (user_id, operation_id) DO NOTHING;

  RETURN v_result;
END;
$$;

-- 4.4 Soft delete with version check (tombstone)
CREATE OR REPLACE FUNCTION public.rpc_delete_meme(
  p_operation_id uuid,
  p_id uuid,
  p_base_revision bigint
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_prev jsonb;
  v_current public.memes%ROWTYPE;
  v_updated public.memes%ROWTYPE;
  v_result jsonb;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'unauthenticated' USING ERRCODE = '28000';
  END IF;

  SELECT result_json INTO v_prev
  FROM public.operation_log
  WHERE user_id = v_uid AND operation_id = p_operation_id;
  IF FOUND THEN
    RETURN v_prev;
  END IF;

  SELECT * INTO v_current
  FROM public.memes
  WHERE id = p_id AND user_id = v_uid
  FOR UPDATE;

  IF NOT FOUND THEN
    RETURN jsonb_build_object('status', 'not_found');
  END IF;

  IF v_current.deleted_at IS NOT NULL THEN
    v_result := jsonb_build_object(
      'status', 'already_deleted',
      'item', to_jsonb(v_current)
    );
    INSERT INTO public.operation_log (user_id, operation_id, op_type, meme_id, result_json)
    VALUES (v_uid, p_operation_id, 'delete', p_id, v_result)
    ON CONFLICT (user_id, operation_id) DO NOTHING;
    RETURN v_result;
  END IF;

  IF v_current.revision <> p_base_revision THEN
    RETURN jsonb_build_object(
      'status', 'revision_conflict',
      'item', to_jsonb(v_current)
    );
  END IF;

  UPDATE public.memes
  SET deleted_at = now(),
      updated_at = now(),
      revision = revision + 1
  WHERE id = p_id AND user_id = v_uid
  RETURNING * INTO v_updated;

  v_result := jsonb_build_object(
    'status', 'deleted',
    'item', to_jsonb(v_updated)
  );

  INSERT INTO public.operation_log (user_id, operation_id, op_type, meme_id, result_json)
  VALUES (v_uid, p_operation_id, 'delete', p_id, v_result)
  ON CONFLICT (user_id, operation_id) DO NOTHING;

  RETURN v_result;
END;
$$;

-- 4.5 Explicit restore within 30-day retention & existing original object
CREATE OR REPLACE FUNCTION public.rpc_restore_meme(
  p_operation_id uuid,
  p_id uuid,
  p_base_revision bigint
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_prev jsonb;
  v_current public.memes%ROWTYPE;
  v_updated public.memes%ROWTYPE;
  v_result jsonb;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'unauthenticated' USING ERRCODE = '28000';
  END IF;

  SELECT result_json INTO v_prev
  FROM public.operation_log
  WHERE user_id = v_uid AND operation_id = p_operation_id;
  IF FOUND THEN
    RETURN v_prev;
  END IF;

  SELECT * INTO v_current
  FROM public.memes
  WHERE id = p_id AND user_id = v_uid
  FOR UPDATE;

  IF NOT FOUND THEN
    RETURN jsonb_build_object('status', 'not_found');
  END IF;

  IF v_current.deleted_at IS NULL THEN
    RETURN jsonb_build_object('status', 'already_active', 'item', to_jsonb(v_current));
  END IF;

  IF now() - v_current.deleted_at > interval '30 days' THEN
    RETURN jsonb_build_object('status', 'retention_expired', 'item', to_jsonb(v_current));
  END IF;

  IF v_current.item_type = 'gif' AND NOT EXISTS (
    SELECT 1 FROM storage.objects
    WHERE bucket_id = 'memes' AND name = v_current.object_path
  ) THEN
    RETURN jsonb_build_object('status', 'storage_object_missing', 'item', to_jsonb(v_current));
  END IF;

  IF v_current.revision <> p_base_revision THEN
    RETURN jsonb_build_object('status', 'revision_conflict', 'item', to_jsonb(v_current));
  END IF;

  UPDATE public.memes
  SET deleted_at = NULL,
      updated_at = now(),
      revision = revision + 1
  WHERE id = p_id AND user_id = v_uid
  RETURNING * INTO v_updated;

  v_result := jsonb_build_object(
    'status', 'restored',
    'item', to_jsonb(v_updated)
  );

  INSERT INTO public.operation_log (user_id, operation_id, op_type, meme_id, result_json)
  VALUES (v_uid, p_operation_id, 'restore', p_id, v_result)
  ON CONFLICT (user_id, operation_id) DO NOTHING;

  RETURN v_result;
END;
$$;

-- 4.6 Attach rebuildable static thumbnail path (e.g. after first client previews Muse-ingested GIF)
CREATE OR REPLACE FUNCTION public.rpc_attach_thumbnail(
  p_id uuid,
  p_thumb_object_path text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_expected text := v_uid::text || '/' || p_id::text || '/thumb.png';
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'unauthenticated' USING ERRCODE = '28000';
  END IF;

  IF p_thumb_object_path IS DISTINCT FROM v_expected THEN
    RAISE EXCEPTION 'invalid_thumb_object_path';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM storage.objects
    WHERE bucket_id = 'memes' AND name = v_expected
  ) THEN
    RAISE EXCEPTION 'thumb_object_not_found';
  END IF;

  UPDATE public.memes
  SET thumb_object_path = v_expected
  WHERE id = p_id AND user_id = v_uid AND item_type = 'gif';

  RETURN jsonb_build_object('ok', true, 'thumb_object_path', v_expected);
END;
$$;

-- 4.7 Manage Personal Write-Only Ingest Tokens (for Muse CLI)
CREATE OR REPLACE FUNCTION public.rpc_create_ingest_token(p_label text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, extensions
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_label text := left(btrim(coalesce(p_label, '')), 60);
  v_plain text;
  v_hash text;
  v_row public.ingest_tokens%ROWTYPE;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'unauthenticated' USING ERRCODE = '28000';
  END IF;

  IF v_label = '' THEN
    v_label := 'Muse CLI';
  END IF;

  v_plain := 'ms_ingest_' || encode(extensions.gen_random_bytes(32), 'hex');
  v_hash := encode(extensions.digest(convert_to(v_plain, 'UTF8'), 'sha256'), 'hex');

  INSERT INTO public.ingest_tokens (user_id, label, token_sha256)
  VALUES (v_uid, v_label, v_hash)
  RETURNING * INTO v_row;

  -- Plaintext token is returned ONCE and never stored.
  RETURN jsonb_build_object(
    'id', v_row.id,
    'label', v_row.label,
    'token', v_plain,
    'created_at', v_row.created_at
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.rpc_revoke_ingest_token(p_token_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_uid uuid := auth.uid();
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'unauthenticated' USING ERRCODE = '28000';
  END IF;

  UPDATE public.ingest_tokens
  SET revoked_at = now()
  WHERE id = p_token_id AND user_id = v_uid AND revoked_at IS NULL;

  RETURN jsonb_build_object('ok', true);
END;
$$;

-- 4.8 Fixed-window rate limiter helper for Edge Function (service_role ONLY)
CREATE OR REPLACE FUNCTION public.rpc_consume_ingest_rate_limit(
  p_token_id uuid,
  p_max_per_minute integer DEFAULT 30
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_window timestamptz := date_trunc('minute', now());
  v_count integer;
BEGIN
  INSERT INTO public.ingest_rate_limits (token_id, window_minute, request_count)
  VALUES (p_token_id, v_window, 1)
  ON CONFLICT (token_id, window_minute)
  DO UPDATE SET request_count = public.ingest_rate_limits.request_count + 1
  RETURNING request_count INTO v_count;

  -- Opportunistic cleanup of old windows
  DELETE FROM public.ingest_rate_limits
  WHERE window_minute < v_window - interval '10 minutes';

  RETURN v_count <= p_max_per_minute;
END;
$$;

-- Lock down EXECUTE permissions explicitly
REVOKE ALL ON FUNCTION public.rpc_fetch_snapshot() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.rpc_create_meme(uuid, uuid, text, text, text, text, text, integer, integer, integer, integer, boolean, text, text, text[], boolean) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.rpc_update_meme(uuid, uuid, bigint, text, text, text[], boolean) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.rpc_delete_meme(uuid, uuid, bigint) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.rpc_restore_meme(uuid, uuid, bigint) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.rpc_attach_thumbnail(uuid, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.rpc_create_ingest_token(text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.rpc_revoke_ingest_token(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.rpc_consume_ingest_rate_limit(uuid, integer) FROM PUBLIC, anon, authenticated;

GRANT EXECUTE ON FUNCTION public.rpc_fetch_snapshot() TO authenticated;
GRANT EXECUTE ON FUNCTION public.rpc_create_meme(uuid, uuid, text, text, text, text, text, integer, integer, integer, integer, boolean, text, text, text[], boolean) TO authenticated;
GRANT EXECUTE ON FUNCTION public.rpc_update_meme(uuid, uuid, bigint, text, text, text[], boolean) TO authenticated;
GRANT EXECUTE ON FUNCTION public.rpc_delete_meme(uuid, uuid, bigint) TO authenticated;
GRANT EXECUTE ON FUNCTION public.rpc_restore_meme(uuid, uuid, bigint) TO authenticated;
GRANT EXECUTE ON FUNCTION public.rpc_attach_thumbnail(uuid, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.rpc_create_ingest_token(text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.rpc_revoke_ingest_token(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.rpc_consume_ingest_rate_limit(uuid, integer) TO service_role;

-- ---------------------------------------------------------------------------
-- 5. Private Storage Bucket & Least-Privilege Object Policies
-- ---------------------------------------------------------------------------
INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
VALUES ('memes', 'memes', false, 20971520, ARRAY['image/gif', 'image/png'])
ON CONFLICT (id) DO UPDATE
SET public = false,
    file_size_limit = 20971520,
    allowed_mime_types = ARRAY['image/gif', 'image/png'];

DROP POLICY IF EXISTS memes_storage_select_own ON storage.objects;
CREATE POLICY memes_storage_select_own ON storage.objects
  FOR SELECT TO authenticated
  USING (
    bucket_id = 'memes'
    AND (storage.foldername(name))[1] = auth.uid()::text
  );

DROP POLICY IF EXISTS memes_storage_insert_own ON storage.objects;
CREATE POLICY memes_storage_insert_own ON storage.objects
  FOR INSERT TO authenticated
  WITH CHECK (
    bucket_id = 'memes'
    AND (storage.foldername(name))[1] = auth.uid()::text
  );

-- Explicitly NO UPDATE or DELETE policies for clients:
-- Objects are immutable and deleted ONLY by trusted admin maintenance jobs.

-- Optional Realtime hint publication (client still pulls full snapshot reliably)
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_publication_tables
    WHERE pubname = 'supabase_realtime' AND schemaname = 'public' AND tablename = 'memes'
  ) THEN
    ALTER PUBLICATION supabase_realtime ADD TABLE public.memes;
  END IF;
END;
$$;
