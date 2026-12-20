\set ON_ERROR_STOP on
BEGIN;
CREATE TABLE IF NOT EXISTS public.owner_access_links (
  token_hash text PRIMARY KEY CHECK (token_hash ~ '^[0-9a-f]{64}$'),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  target_user_id uuid REFERENCES auth.users(id) ON DELETE CASCADE,
  created_by uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  purpose text NOT NULL CHECK (purpose IN ('invite','password','email')),
  created_at timestamptz NOT NULL DEFAULT now(),
  expires_at timestamptz NOT NULL,
  used_at timestamptz,
  CHECK ((purpose = 'invite' AND target_user_id IS NULL) OR
         (purpose IN ('password','email') AND target_user_id IS NOT NULL))
);
ALTER TABLE public.owner_access_links ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.owner_access_links FROM PUBLIC, anon, authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.owner_access_links TO service_role;
CREATE INDEX IF NOT EXISTS owner_access_links_tenant_idx ON public.owner_access_links (tenant_id);
CREATE INDEX IF NOT EXISTS owner_access_links_target_idx ON public.owner_access_links (target_user_id);
CREATE INDEX IF NOT EXISTS owner_access_links_expiry_idx ON public.owner_access_links (expires_at);

CREATE OR REPLACE FUNCTION public.issue_owner_access_link(
  p_hash text, p_tenant_id uuid, p_target_user_id uuid, p_issuer_id uuid, p_purpose text
) RETURNS timestamptz
LANGUAGE plpgsql SECURITY INVOKER SET search_path = ''
AS $$
DECLARE expiry timestamptz;
BEGIN
  IF p_hash IS NULL OR p_hash !~ '^[0-9a-f]{64}$' OR p_purpose IS NULL OR
     p_purpose NOT IN ('invite','password','email') OR p_tenant_id IS NULL OR p_issuer_id IS NULL
  THEN RAISE EXCEPTION 'invalid link request'; END IF;
  IF NOT EXISTS (SELECT 1 FROM public.superadmins s WHERE s.user_id = p_issuer_id)
  THEN RAISE EXCEPTION 'forbidden'; END IF;
  IF NOT EXISTS (SELECT 1 FROM public.tenants t WHERE t.id = p_tenant_id)
  THEN RAISE EXCEPTION 'studio not found'; END IF;

  IF p_purpose = 'invite' THEN
    IF p_target_user_id IS NOT NULL THEN RAISE EXCEPTION 'invalid invitation'; END IF;
    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('stoclients-invite:' || p_tenant_id::text,0));
    UPDATE public.owner_access_links l SET used_at = now()
      WHERE l.tenant_id = p_tenant_id AND l.purpose = 'invite' AND l.used_at IS NULL;
    expiry := now() + interval '24 hours';
  ELSE
    IF p_target_user_id IS NULL OR
       NOT EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id=p_tenant_id AND m.user_id=p_target_user_id AND m.role='owner') OR
       EXISTS (SELECT 1 FROM public.superadmins s WHERE s.user_id=p_target_user_id)
    THEN RAISE EXCEPTION 'owner not found or protected'; END IF;
    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('stoclients-account:' || p_target_user_id::text,0));
    UPDATE public.owner_access_links l SET used_at = now()
      WHERE l.target_user_id=p_target_user_id AND l.purpose IN ('password','email') AND l.used_at IS NULL;
    expiry := now() + interval '30 minutes';
  END IF;
  DELETE FROM public.owner_access_links l WHERE l.expires_at < now() - interval '7 days';
  INSERT INTO public.owner_access_links(token_hash,tenant_id,target_user_id,created_by,purpose,expires_at)
  VALUES (p_hash,p_tenant_id,p_target_user_id,p_issuer_id,p_purpose,expiry);
  RETURN expiry;
END;
$$;

CREATE OR REPLACE FUNCTION public.claim_owner_access_link(p_hash text, p_purpose text)
RETURNS TABLE(tenant_id uuid,target_user_id uuid,purpose text,slug text)
LANGUAGE sql SECURITY INVOKER SET search_path = ''
AS $$
  UPDATE public.owner_access_links AS l SET used_at=now()
  FROM public.tenants AS t
  WHERE l.token_hash=p_hash AND l.purpose=p_purpose AND l.used_at IS NULL
    AND l.expires_at>now() AND t.id=l.tenant_id
    AND EXISTS (SELECT 1 FROM public.superadmins s WHERE s.user_id=l.created_by)
    AND (l.purpose='invite' OR (
      EXISTS (SELECT 1 FROM public.tenant_members m
        WHERE m.tenant_id=l.tenant_id AND m.user_id=l.target_user_id AND m.role='owner')
      AND NOT EXISTS (SELECT 1 FROM public.superadmins s WHERE s.user_id=l.target_user_id)
    ))
  RETURNING l.tenant_id,l.target_user_id,l.purpose,t.slug;
$$;

REVOKE ALL ON FUNCTION public.issue_owner_access_link(text,uuid,uuid,uuid,text) FROM PUBLIC,anon,authenticated;
REVOKE ALL ON FUNCTION public.claim_owner_access_link(text,text) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.issue_owner_access_link(text,uuid,uuid,uuid,text) TO service_role;
GRANT EXECUTE ON FUNCTION public.claim_owner_access_link(text,text) TO service_role;
NOTIFY pgrst, 'reload schema';
COMMIT;
