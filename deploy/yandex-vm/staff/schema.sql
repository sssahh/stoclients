\set ON_ERROR_STOP on
BEGIN;
DO $$ BEGIN IF EXISTS(SELECT 1 FROM public.tenant_members WHERE role<>'owner') THEN RAISE EXCEPTION 'Legacy non-owner memberships exist; migrate them explicitly before installing staff roles'; END IF; END $$;
-- Employee memberships are separate from privileged owner memberships.
CREATE TABLE IF NOT EXISTS public.studio_staff (
 tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
 user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
 label text NOT NULL CHECK (char_length(label) BETWEEN 1 AND 100),
 permissions text[] NOT NULL CHECK (
   permissions <@ ARRAY['bookings_view','bookings_manage','services','schedule','photos','finance']::text[]
   AND array_position(permissions,NULL) IS NULL
   AND (NOT ('bookings_manage'=ANY(permissions)) OR 'bookings_view'=ANY(permissions))
 ),
 active boolean NOT NULL DEFAULT true,
 created_at timestamptz NOT NULL DEFAULT now(),
 PRIMARY KEY(tenant_id,user_id)
);
CREATE TABLE IF NOT EXISTS public.studio_staff_invites (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 token_hash text NOT NULL UNIQUE CHECK(token_hash ~ '^[0-9a-f]{64}$'),
 tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
 created_by uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
 label text NOT NULL CHECK(char_length(label) BETWEEN 1 AND 100),
 permissions text[] NOT NULL CHECK (
   permissions <@ ARRAY['bookings_view','bookings_manage','services','schedule','photos','finance']::text[]
   AND cardinality(permissions)>0 AND array_position(permissions,NULL) IS NULL
   AND (NOT ('bookings_manage'=ANY(permissions)) OR 'bookings_view'=ANY(permissions))
 ),
 created_at timestamptz NOT NULL DEFAULT now(),
 expires_at timestamptz NOT NULL DEFAULT now()+interval '24 hours',
 used_at timestamptz, revoked_at timestamptz
);
CREATE INDEX IF NOT EXISTS studio_staff_user_idx ON public.studio_staff(user_id);
CREATE INDEX IF NOT EXISTS studio_staff_invites_tenant_idx ON public.studio_staff_invites(tenant_id,created_at);
CREATE TABLE IF NOT EXISTS public.staff_account_consents (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
 tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
 version text NOT NULL REFERENCES public.legal_document_versions(version),
 accepted_at timestamptz NOT NULL DEFAULT now()
);
ALTER TABLE public.studio_staff ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.studio_staff_invites ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.staff_account_consents ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.studio_staff,public.studio_staff_invites,public.staff_account_consents FROM PUBLIC,anon,authenticated;
GRANT SELECT ON public.studio_staff TO authenticated;
GRANT ALL ON public.studio_staff,public.studio_staff_invites,public.staff_account_consents TO service_role;
DROP POLICY IF EXISTS "staff own membership" ON public.studio_staff;
CREATE POLICY "staff own membership" ON public.studio_staff FOR SELECT TO authenticated USING(user_id=(SELECT auth.uid()) AND active);
-- Legacy member permission meant full access. Only owners may retain it.
CREATE OR REPLACE FUNCTION public.is_tenant_member(tid uuid) RETURNS boolean
LANGUAGE sql STABLE SECURITY INVOKER SET search_path=''
AS $$ SELECT EXISTS(SELECT 1 FROM public.tenant_members WHERE tenant_id=tid AND user_id=(SELECT auth.uid()) AND role='owner') $$;
CREATE OR REPLACE FUNCTION public.staff_has_permission(tid uuid, perm text) RETURNS boolean
LANGUAGE sql STABLE SECURITY INVOKER SET search_path=''
AS $$ SELECT EXISTS(SELECT 1 FROM public.studio_staff s WHERE s.tenant_id=tid AND s.user_id=(SELECT auth.uid()) AND s.active AND perm=ANY(s.permissions) AND EXISTS(SELECT 1 FROM public.tenants t WHERE t.id=tid AND t.is_active)) $$;
REVOKE ALL ON FUNCTION public.staff_has_permission(uuid,text) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.staff_has_permission(uuid,text) TO authenticated,service_role;
-- Public reads of public services, schedule and photos already exist. These policies
-- deliberately do not give staff UPDATE of tenants, bookings, memberships or payment rows.
DROP POLICY IF EXISTS "staff read bookings" ON public.bookings;
-- Do not expose cancellation tokens or idempotency keys via direct REST reads.
-- Staff booking reads go through the redacted staff_read_bookings RPC.
DROP POLICY IF EXISTS "staff read finances" ON public.payments;
CREATE POLICY "staff read finances" ON public.payments FOR SELECT TO authenticated USING(public.staff_has_permission(tenant_id,'finance'));
DROP POLICY IF EXISTS "staff manage services" ON public.services;
DROP POLICY IF EXISTS "staff read services" ON public.services;
DROP POLICY IF EXISTS "staff insert services" ON public.services;
DROP POLICY IF EXISTS "staff update services" ON public.services;
CREATE POLICY "staff read services" ON public.services FOR SELECT TO authenticated USING(public.staff_has_permission(tenant_id,'services'));
CREATE POLICY "staff insert services" ON public.services FOR INSERT TO authenticated WITH CHECK(public.staff_has_permission(tenant_id,'services'));
CREATE POLICY "staff update services" ON public.services FOR UPDATE TO authenticated USING(public.staff_has_permission(tenant_id,'services')) WITH CHECK(public.staff_has_permission(tenant_id,'services'));
DROP POLICY IF EXISTS "staff manage bays" ON public.bays;
DROP POLICY IF EXISTS "staff read bays" ON public.bays;
DROP POLICY IF EXISTS "staff insert bays" ON public.bays;
DROP POLICY IF EXISTS "staff update bays" ON public.bays;
CREATE POLICY "staff read bays" ON public.bays FOR SELECT TO authenticated USING(public.staff_has_permission(tenant_id,'schedule'));
CREATE POLICY "staff insert bays" ON public.bays FOR INSERT TO authenticated WITH CHECK(public.staff_has_permission(tenant_id,'schedule'));
CREATE POLICY "staff update bays" ON public.bays FOR UPDATE TO authenticated USING(public.staff_has_permission(tenant_id,'schedule')) WITH CHECK(public.staff_has_permission(tenant_id,'schedule'));
-- Prevent cross-studio reassignment or changing row identity through direct REST writes.
CREATE OR REPLACE FUNCTION public.staff_catalog_identity_guard() RETURNS trigger
LANGUAGE plpgsql SECURITY INVOKER SET search_path='' AS $$ BEGIN
 IF current_user='authenticated' AND (OLD.tenant_id IS DISTINCT FROM NEW.tenant_id OR OLD.id IS DISTINCT FROM NEW.id) THEN RAISE EXCEPTION 'catalog identity is immutable' USING ERRCODE='42501'; END IF;
 RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION public.staff_catalog_identity_guard() FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.staff_catalog_identity_guard() TO authenticated,service_role;
DROP TRIGGER IF EXISTS staff_catalog_identity_guard ON public.services;
CREATE TRIGGER staff_catalog_identity_guard BEFORE UPDATE ON public.services FOR EACH ROW EXECUTE FUNCTION public.staff_catalog_identity_guard();
DROP TRIGGER IF EXISTS staff_catalog_identity_guard ON public.bays;
CREATE TRIGGER staff_catalog_identity_guard BEFORE UPDATE ON public.bays FOR EACH ROW EXECUTE FUNCTION public.staff_catalog_identity_guard();
-- Only read all working-hours rows (public policy already permits reads); update via scoped RPC.
CREATE OR REPLACE FUNCTION public.staff_media_allowed(object_name text) RETURNS boolean
LANGUAGE sql STABLE SECURITY INVOKER SET search_path=''
AS $$ SELECT CASE WHEN split_part(object_name,'/',1) ~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' THEN public.staff_has_permission(split_part(object_name,'/',1)::uuid,'photos') ELSE false END $$;
REVOKE ALL ON FUNCTION public.staff_media_allowed(text) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.staff_media_allowed(text) TO authenticated,service_role;
DROP POLICY IF EXISTS "staff insert photos" ON storage.objects;
CREATE POLICY "staff insert photos" ON storage.objects FOR INSERT TO authenticated WITH CHECK(bucket_id='studio-media' AND public.staff_media_allowed(name));
-- Replacing a picture means uploading a new object; existing objects are not modified/deleted by employees.
-- All RPCs below are invoker functions callable ONLY by service_role. The edge function
-- verifies the JWT and derives p_actor from auth.getUser(), never from request data.
CREATE OR REPLACE FUNCTION public.staff_require_owner(p_tenant uuid,p_actor uuid) RETURNS void
LANGUAGE plpgsql SECURITY INVOKER SET search_path=''
AS $$ BEGIN
 PERFORM 1 FROM public.tenant_members WHERE tenant_id=p_tenant AND user_id=p_actor AND role='owner' FOR SHARE;
 IF NOT FOUND THEN RAISE EXCEPTION 'forbidden' USING ERRCODE='42501'; END IF;
END $$;
CREATE OR REPLACE FUNCTION public.staff_require_permission(p_tenant uuid,p_actor uuid,p_permission text) RETURNS void
LANGUAGE plpgsql SECURITY INVOKER SET search_path=''
AS $$ BEGIN
 PERFORM 1 FROM public.studio_staff WHERE tenant_id=p_tenant AND user_id=p_actor AND active AND p_permission=ANY(permissions) FOR SHARE;
 IF NOT FOUND OR NOT EXISTS(SELECT 1 FROM public.tenants WHERE id=p_tenant AND is_active) THEN RAISE EXCEPTION 'forbidden' USING ERRCODE='42501'; END IF;
END $$;
CREATE OR REPLACE FUNCTION public.staff_issue(p_tenant uuid,p_actor uuid,p_hash text,p_label text,p_permissions text[]) RETURNS timestamptz
LANGUAGE plpgsql SECURITY INVOKER SET search_path=''
AS $$ DECLARE expiry timestamptz; BEGIN
 PERFORM public.staff_require_owner(p_tenant,p_actor);
 PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('studio-staff:'||p_tenant::text,0));
 IF NOT EXISTS(SELECT 1 FROM public.tenants WHERE id=p_tenant AND is_active) THEN RAISE EXCEPTION 'studio disabled'; END IF;
 IF (SELECT count(*) FROM public.studio_staff WHERE tenant_id=p_tenant)>=100 OR
    (SELECT count(*) FROM public.studio_staff_invites WHERE tenant_id=p_tenant AND used_at IS NULL AND revoked_at IS NULL AND expires_at>now())>=30
 THEN RAISE EXCEPTION 'staff limit'; END IF;
 DELETE FROM public.studio_staff_invites WHERE tenant_id=p_tenant AND expires_at<now()-interval '7 days';
 INSERT INTO public.studio_staff_invites(tenant_id,created_by,token_hash,label,permissions)
 VALUES(p_tenant,p_actor,p_hash,p_label,p_permissions) RETURNING expires_at INTO expiry;
 RETURN expiry;
END $$;
CREATE OR REPLACE FUNCTION public.staff_update(p_tenant uuid,p_actor uuid,p_user uuid,p_label text,p_permissions text[],p_active boolean) RETURNS void
LANGUAGE plpgsql SECURITY INVOKER SET search_path=''
AS $$ BEGIN
 PERFORM public.staff_require_owner(p_tenant,p_actor);
 UPDATE public.studio_staff SET label=p_label,permissions=p_permissions,active=p_active WHERE tenant_id=p_tenant AND user_id=p_user;
 IF NOT FOUND THEN RAISE EXCEPTION 'not found'; END IF;
END $$;
CREATE OR REPLACE FUNCTION public.staff_revoke_invite(p_tenant uuid,p_actor uuid,p_id uuid) RETURNS void
LANGUAGE plpgsql SECURITY INVOKER SET search_path=''
AS $$ BEGIN
 PERFORM public.staff_require_owner(p_tenant,p_actor);
 UPDATE public.studio_staff_invites SET revoked_at=now() WHERE id=p_id AND tenant_id=p_tenant AND used_at IS NULL AND revoked_at IS NULL;
 IF NOT FOUND THEN RAISE EXCEPTION 'not found'; END IF;
END $$;
CREATE OR REPLACE FUNCTION public.staff_claim(p_hash text,p_user uuid,p_version text) RETURNS uuid
LANGUAGE plpgsql SECURITY INVOKER SET search_path=''
AS $$ DECLARE l public.studio_staff_invites%ROWTYPE; BEGIN
 SELECT * INTO l FROM public.studio_staff_invites WHERE token_hash=p_hash AND used_at IS NULL AND revoked_at IS NULL AND expires_at>now() FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'invalid invitation'; END IF;
 PERFORM public.staff_require_owner(l.tenant_id,l.created_by);
 IF NOT EXISTS(SELECT 1 FROM public.tenants WHERE id=l.tenant_id AND is_active) OR
    NOT EXISTS(SELECT 1 FROM public.legal_configurations WHERE scope='platform' AND published AND version=p_version)
 OR EXISTS(SELECT 1 FROM public.superadmins WHERE user_id=p_user)
 OR EXISTS(SELECT 1 FROM public.tenant_members WHERE tenant_id=l.tenant_id AND user_id=p_user)
 THEN RAISE EXCEPTION 'invalid invitation or account'; END IF;
 PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('studio-staff:'||l.tenant_id::text,0));
 IF (SELECT count(*) FROM public.studio_staff WHERE tenant_id=l.tenant_id)>=100 THEN RAISE EXCEPTION 'staff limit'; END IF;
 INSERT INTO public.studio_staff(tenant_id,user_id,label,permissions) VALUES(l.tenant_id,p_user,l.label,l.permissions);
 INSERT INTO public.staff_account_consents(tenant_id,user_id,version) VALUES(l.tenant_id,p_user,p_version);
 UPDATE public.studio_staff_invites SET used_at=now() WHERE id=l.id;
 RETURN l.tenant_id;
END $$;
CREATE OR REPLACE FUNCTION public.staff_read_bookings(p_tenant uuid,p_actor uuid,p_from timestamptz,p_to timestamptz) RETURNS jsonb
LANGUAGE plpgsql SECURITY INVOKER SET search_path=''
AS $$ DECLARE result jsonb; BEGIN
 PERFORM public.staff_require_permission(p_tenant,p_actor,'bookings_view');
 IF (p_from IS NULL)<>(p_to IS NULL) OR (p_from IS NOT NULL AND (p_to<=p_from OR p_to-p_from>interval '8 days')) THEN RAISE EXCEPTION 'invalid booking range'; END IF;
 SELECT COALESCE(jsonb_agg(to_jsonb(b)-ARRAY['cancellation_token','idempotency_key']::text[] ORDER BY b.starts_at),'[]'::jsonb) INTO result
 FROM (SELECT * FROM public.bookings WHERE tenant_id=p_tenant AND (p_from IS NULL OR (starts_at>=p_from AND starts_at<p_to)) ORDER BY starts_at DESC LIMIT 500) b;
 RETURN result;
END $$;
CREATE OR REPLACE FUNCTION public.staff_booking_action(p_tenant uuid,p_actor uuid,p_booking uuid,p_action text,p_accepted boolean,p_amount numeric) RETURNS void
LANGUAGE plpgsql SECURITY INVOKER SET search_path=''
AS $$ DECLARE b public.bookings%ROWTYPE; is_from boolean; amount numeric; BEGIN
 IF p_action='complete' THEN
  PERFORM 1 FROM public.tenant_members WHERE tenant_id=p_tenant AND user_id=p_actor AND role='owner' FOR SHARE;
  IF NOT FOUND THEN PERFORM public.staff_require_permission(p_tenant,p_actor,'bookings_manage'); END IF;
 ELSE PERFORM public.staff_require_permission(p_tenant,p_actor,'bookings_manage'); END IF;
 SELECT * INTO b FROM public.bookings WHERE tenant_id=p_tenant AND id=p_booking FOR UPDATE;
 IF NOT FOUND OR b.status NOT IN ('confirmed','arrived','in_progress') THEN RAISE EXCEPTION 'booking not active'; END IF;
 IF p_action='accept' AND p_accepted IS NOT NULL THEN
  UPDATE public.bookings SET accepted=p_accepted,updated_at=now() WHERE id=b.id;
 ELSIF p_action='cancel' THEN
  UPDATE public.bookings SET status='cancelled',cancelled_at=now(),updated_at=now() WHERE id=b.id;
 ELSIF p_action='complete' THEN
  is_from := CASE WHEN jsonb_typeof(b.service_items)='array' AND jsonb_array_length(b.service_items)>0
    THEN EXISTS(SELECT 1 FROM jsonb_array_elements(b.service_items) i WHERE i->>'price_mode' IN ('from','agreement'))
    ELSE COALESCE((SELECT price_mode IN ('from','agreement') FROM public.services WHERE id=b.service_id),false) END;
  amount := CASE WHEN is_from THEN p_amount ELSE b.price END;
  IF amount IS NULL OR amount<0 OR amount>99999999.99 OR amount<>round(amount,2) THEN RAISE EXCEPTION 'invalid amount'; END IF;
  UPDATE public.bookings SET status='completed',updated_at=now() WHERE id=b.id;
  IF amount>0 AND NOT EXISTS(SELECT 1 FROM public.payments WHERE booking_id=b.id AND tenant_id=p_tenant AND kind='payment') THEN
   INSERT INTO public.payments(tenant_id,booking_id,amount,kind,note) VALUES(p_tenant,b.id,amount,'payment','Оплата при завершении записи');
  END IF;
 ELSE RAISE EXCEPTION 'invalid action'; END IF;
END $$;
CREATE OR REPLACE FUNCTION public.staff_save_schedule(p_tenant uuid,p_actor uuid,p_hours jsonb) RETURNS void
LANGUAGE plpgsql SECURITY INVOKER SET search_path=''
AS $$ BEGIN
 PERFORM public.staff_require_permission(p_tenant,p_actor,'schedule');
 IF jsonb_typeof(p_hours) IS DISTINCT FROM 'array' OR jsonb_array_length(p_hours)<>7 THEN RAISE EXCEPTION 'invalid schedule'; END IF;
 IF (SELECT count(DISTINCT weekday) FROM jsonb_to_recordset(p_hours) AS x(weekday int))<>7 OR EXISTS(
 SELECT 1 FROM jsonb_to_recordset(p_hours) AS x(weekday int,"open" text,"close" text,closed boolean)
 WHERE weekday IS NULL OR weekday NOT BETWEEN 0 AND 6 OR closed IS NULL OR (NOT closed AND ("open" IS NULL OR "close" IS NULL OR "open" !~ '^([01][0-9]|2[0-3]):[0-5][0-9]$' OR "close" !~ '^([01][0-9]|2[0-3]):[0-5][0-9]$' OR "open">="close"))
 ) THEN RAISE EXCEPTION 'invalid schedule'; END IF;
 INSERT INTO public.tenant_hours(tenant_id,weekday,opens,closes,is_closed)
 SELECT p_tenant,weekday,CASE WHEN closed THEN NULL ELSE "open"::time END,CASE WHEN closed THEN NULL ELSE "close"::time END,closed
 FROM jsonb_to_recordset(p_hours) AS x(weekday int,"open" text,"close" text,closed boolean)
 ON CONFLICT(tenant_id,weekday) DO UPDATE SET opens=EXCLUDED.opens,closes=EXCLUDED.closes,is_closed=EXCLUDED.is_closed;
 UPDATE public.tenants SET config=jsonb_set(config,'{hours}',p_hours,true) WHERE id=p_tenant;
END $$;
CREATE OR REPLACE FUNCTION public.staff_save_photos(p_tenant uuid,p_actor uuid,p_patch jsonb) RETURNS void
LANGUAGE plpgsql SECURITY INVOKER SET search_path=''
AS $$ BEGIN
 PERFORM public.staff_require_permission(p_tenant,p_actor,'photos');
 IF jsonb_typeof(p_patch) IS DISTINCT FROM 'object' OR length(p_patch::text)>100000 OR (p_patch-ARRAY['logo','heroImage','workPhotos']::text[])<>'{}'::jsonb THEN RAISE EXCEPTION 'invalid photo patch'; END IF;
 UPDATE public.tenants SET config=config||p_patch WHERE id=p_tenant;
END $$;
-- Manual booking authorization is checked again inside the INSERT transaction.
CREATE OR REPLACE FUNCTION public.staff_manual_booking_guard() RETURNS trigger
LANGUAGE plpgsql SECURITY INVOKER SET search_path=''
AS $$ DECLARE actor uuid; BEGIN
 IF NEW.legal_record->>'source'='manual' THEN
  actor := (NEW.legal_record->>'recorded_by')::uuid;
  PERFORM 1 FROM public.tenant_members WHERE tenant_id=NEW.tenant_id AND user_id=actor AND role='owner' FOR SHARE;
  IF NOT FOUND THEN PERFORM public.staff_require_permission(NEW.tenant_id,actor,'bookings_manage'); END IF;
 END IF;
 RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION public.staff_manual_booking_guard() FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.staff_manual_booking_guard() TO service_role;
DROP TRIGGER IF EXISTS staff_manual_booking_guard ON public.bookings;
CREATE TRIGGER staff_manual_booking_guard BEFORE INSERT ON public.bookings FOR EACH ROW EXECUTE FUNCTION public.staff_manual_booking_guard();
DO $$
DECLARE f regprocedure;
BEGIN
 FOR f IN SELECT p.oid::regprocedure FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace WHERE n.nspname='public' AND p.proname IN ('staff_require_owner','staff_require_permission','staff_issue','staff_update','staff_revoke_invite','staff_claim','staff_read_bookings','staff_booking_action','staff_save_schedule','staff_save_photos')
 LOOP
  EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC,anon,authenticated',f);
  EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO service_role',f);
 END LOOP;
END $$;
NOTIFY pgrst,'reload schema';
COMMIT;
