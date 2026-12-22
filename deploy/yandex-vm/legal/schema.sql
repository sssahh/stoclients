\set ON_ERROR_STOP on
BEGIN;
CREATE TABLE IF NOT EXISTS public.legal_document_versions (
 version text PRIMARY KEY CHECK (version ~ '^[0-9a-f]{64}$'),
 scope text NOT NULL,
 tenant_id uuid REFERENCES public.tenants(id) ON DELETE CASCADE,
 document jsonb NOT NULL CHECK (jsonb_typeof(document)='object'),
 platform_version text,
 published_at timestamptz NOT NULL DEFAULT now(),
 CHECK ((scope='platform' AND tenant_id IS NULL) OR (tenant_id IS NOT NULL AND scope=tenant_id::text))
);
CREATE TABLE IF NOT EXISTS public.legal_configurations (
 scope text PRIMARY KEY,
 tenant_id uuid REFERENCES public.tenants(id) ON DELETE CASCADE,
 document jsonb NOT NULL CHECK (jsonb_typeof(document)='object'),
 published boolean NOT NULL DEFAULT false,
 version text REFERENCES public.legal_document_versions(version) ON DELETE CASCADE,
 platform_version text,
 updated_at timestamptz NOT NULL DEFAULT now(),
 updated_by uuid REFERENCES auth.users(id) ON DELETE SET NULL,
 CHECK ((scope='platform' AND tenant_id IS NULL) OR (tenant_id IS NOT NULL AND scope=tenant_id::text)),
 CHECK (NOT published OR version IS NOT NULL)
);
ALTER TABLE public.legal_configurations ADD COLUMN IF NOT EXISTS studio_defaults jsonb;
CREATE TABLE IF NOT EXISTS public.owner_legal_consents (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
 version text NOT NULL REFERENCES public.legal_document_versions(version),
 purpose text NOT NULL CHECK (purpose='owner-account'),
 accepted_at timestamptz NOT NULL DEFAULT now()
);
ALTER TABLE public.bookings ADD COLUMN IF NOT EXISTS legal_record jsonb;
CREATE OR REPLACE FUNCTION public.prevent_booking_legal_record_change() RETURNS trigger
LANGUAGE plpgsql SECURITY INVOKER SET search_path=''
AS $$ BEGIN
 IF NEW.legal_record IS DISTINCT FROM OLD.legal_record THEN RAISE EXCEPTION 'Booking legal evidence is immutable'; END IF;
 RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION public.prevent_booking_legal_record_change() FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.prevent_booking_legal_record_change() TO authenticated,service_role;
DROP TRIGGER IF EXISTS booking_legal_record_guard ON public.bookings;
CREATE TRIGGER booking_legal_record_guard BEFORE UPDATE OF legal_record ON public.bookings
FOR EACH ROW EXECUTE FUNCTION public.prevent_booking_legal_record_change();

ALTER TABLE public.legal_document_versions ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.legal_configurations ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.owner_legal_consents ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.legal_document_versions,public.legal_configurations,public.owner_legal_consents FROM PUBLIC,anon,authenticated;
GRANT SELECT,INSERT,UPDATE,DELETE ON public.legal_document_versions,public.legal_configurations,public.owner_legal_consents TO service_role;
NOTIFY pgrst,'reload schema';
COMMIT;
