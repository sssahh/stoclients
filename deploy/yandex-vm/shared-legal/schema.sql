\set ON_ERROR_STOP on
BEGIN;
ALTER TABLE public.legal_configurations ADD COLUMN IF NOT EXISTS studio_defaults jsonb;
NOTIFY pgrst,'reload schema';
COMMIT;
