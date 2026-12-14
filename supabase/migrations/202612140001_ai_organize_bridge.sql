-- ovolite AI Organize Bridge Migration (Scheme A: Muse Controlled Classify API)
-- Target: Supabase PostgreSQL 15+
-- Fully backward-compatible with existing ingest tokens (`scope = 'ingest'`).

-- 1. Add token scope column to `public.ingest_tokens`
ALTER TABLE public.ingest_tokens
  ADD COLUMN IF NOT EXISTS scope text NOT NULL DEFAULT 'ingest'
  CHECK (scope IN ('ingest', 'organize'));

GRANT SELECT (id, user_id, label, scope, created_at, last_used_at, revoked_at)
  ON TABLE public.ingest_tokens TO authenticated;

-- 2. User-controlled server-side switch & preferences for Scheme A (Muse Organize API)
CREATE TABLE IF NOT EXISTS public.user_ai_settings (
  user_id uuid PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
  organize_api_enabled boolean NOT NULL DEFAULT true,
  allow_new_categories boolean NOT NULL DEFAULT false,
  priority_primary text NOT NULL DEFAULT 'app_api'
    CHECK (priority_primary IN ('app_api', 'muse_bridge')),
  updated_at timestamptz NOT NULL DEFAULT now()
);

ALTER TABLE public.user_ai_settings ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.user_ai_settings FORCE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE public.user_ai_settings FROM PUBLIC, anon, authenticated;
GRANT SELECT ON TABLE public.user_ai_settings TO authenticated;

DROP POLICY IF EXISTS user_ai_settings_select_own ON public.user_ai_settings;
CREATE POLICY user_ai_settings_select_own ON public.user_ai_settings
  FOR SELECT TO authenticated
  USING (auth.uid() = user_id);

-- 3. Controlled RPCs for Organize Tokens (`ms_org_...`, NO delete or upload capability)
CREATE OR REPLACE FUNCTION public.rpc_create_organize_token(p_label text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, extensions
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_label text := left(regexp_replace(btrim(coalesce(p_label, '')), '\s+', ' ', 'g'), 60);
  v_plain text;
  v_hash text;
  v_row public.ingest_tokens%ROWTYPE;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'unauthenticated' USING ERRCODE = '28000';
  END IF;
  IF v_label = '' THEN
    v_label := 'Muse 分类整理';
  END IF;

  v_plain := 'ms_org_' || encode(gen_random_bytes(32), 'hex');
  v_hash := encode(digest(v_plain, 'sha256'), 'hex');

  INSERT INTO public.ingest_tokens (user_id, label, scope, token_sha256)
  VALUES (v_uid, v_label, 'organize', v_hash)
  RETURNING * INTO v_row;

  RETURN jsonb_build_object(
    'id', v_row.id,
    'label', v_row.label,
    'scope', v_row.scope,
    'token', v_plain,
    'created_at', v_row.created_at
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.rpc_list_organize_tokens()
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
    jsonb_agg(
      jsonb_build_object(
        'id', t.id,
        'label', t.label,
        'scope', t.scope,
        'created_at', t.created_at,
        'last_used_at', t.last_used_at,
        'revoked_at', t.revoked_at
      ) ORDER BY t.created_at DESC
    ),
    '[]'::jsonb
  )
  INTO v_items
  FROM public.ingest_tokens t
  WHERE t.user_id = v_uid AND t.scope = 'organize';

  RETURN v_items;
END;
$$;

CREATE OR REPLACE FUNCTION public.rpc_revoke_organize_token(p_token_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_updated integer;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'unauthenticated' USING ERRCODE = '28000';
  END IF;

  UPDATE public.ingest_tokens
  SET revoked_at = coalesce(revoked_at, now())
  WHERE id = p_token_id AND user_id = v_uid AND scope = 'organize';

  GET DIAGNOSTICS v_updated = ROW_COUNT;
  RETURN jsonb_build_object('revoked', v_updated > 0);
END;
$$;

-- Keep rpc_list_ingest_tokens returning strictly ingest-scoped tokens
CREATE OR REPLACE FUNCTION public.rpc_list_ingest_tokens()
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
    jsonb_agg(
      jsonb_build_object(
        'id', t.id,
        'label', t.label,
        'created_at', t.created_at,
        'last_used_at', t.last_used_at,
        'revoked_at', t.revoked_at
      ) ORDER BY t.created_at DESC
    ),
    '[]'::jsonb
  )
  INTO v_items
  FROM public.ingest_tokens t
  WHERE t.user_id = v_uid AND t.scope = 'ingest';

  RETURN v_items;
END;
$$;

-- 4. Controlled RPCs for reading/writing user AI organize settings
CREATE OR REPLACE FUNCTION public.rpc_get_ai_organize_settings()
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_row public.user_ai_settings%ROWTYPE;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'unauthenticated' USING ERRCODE = '28000';
  END IF;

  SELECT * INTO v_row
  FROM public.user_ai_settings
  WHERE user_id = v_uid;

  IF NOT FOUND THEN
    RETURN jsonb_build_object(
      'organize_api_enabled', true,
      'allow_new_categories', false,
      'priority_primary', 'app_api',
      'updated_at', null
    );
  END IF;

  RETURN jsonb_build_object(
    'organize_api_enabled', v_row.organize_api_enabled,
    'allow_new_categories', v_row.allow_new_categories,
    'priority_primary', v_row.priority_primary,
    'updated_at', v_row.updated_at
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.rpc_set_ai_organize_settings(
  p_organize_api_enabled boolean,
  p_allow_new_categories boolean,
  p_priority_primary text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_priority text := CASE
    WHEN p_priority_primary = 'muse_bridge' THEN 'muse_bridge'
    ELSE 'app_api'
  END;
  v_row public.user_ai_settings%ROWTYPE;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'unauthenticated' USING ERRCODE = '28000';
  END IF;

  INSERT INTO public.user_ai_settings (
    user_id,
    organize_api_enabled,
    allow_new_categories,
    priority_primary,
    updated_at
  )
  VALUES (
    v_uid,
    coalesce(p_organize_api_enabled, true),
    coalesce(p_allow_new_categories, false),
    v_priority,
    now()
  )
  ON CONFLICT (user_id) DO UPDATE
    SET organize_api_enabled = excluded.organize_api_enabled,
        allow_new_categories = excluded.allow_new_categories,
        priority_primary = excluded.priority_primary,
        updated_at = now()
  RETURNING * INTO v_row;

  RETURN jsonb_build_object(
    'organize_api_enabled', v_row.organize_api_enabled,
    'allow_new_categories', v_row.allow_new_categories,
    'priority_primary', v_row.priority_primary,
    'updated_at', v_row.updated_at
  );
END;
$$;

-- 5. Restrict RPC execute permissions to authenticated users only
REVOKE ALL ON FUNCTION public.rpc_create_organize_token(text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.rpc_list_organize_tokens() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.rpc_revoke_organize_token(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.rpc_get_ai_organize_settings() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.rpc_set_ai_organize_settings(boolean, boolean, text) FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.rpc_create_organize_token(text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.rpc_list_organize_tokens() TO authenticated;
GRANT EXECUTE ON FUNCTION public.rpc_revoke_organize_token(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.rpc_get_ai_organize_settings() TO authenticated;
GRANT EXECUTE ON FUNCTION public.rpc_set_ai_organize_settings(boolean, boolean, text) TO authenticated;
