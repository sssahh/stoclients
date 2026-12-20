\set ON_ERROR_STOP on
BEGIN;
-- Add an immutable-in-practice historical snapshot for each new booking.
-- Existing appointments retain their original service_id, service_name and price.
ALTER TABLE public.bookings ADD COLUMN IF NOT EXISTS service_items jsonb NOT NULL DEFAULT '[]'::jsonb;
DO $$
BEGIN
 IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conrelid='public.bookings'::regclass AND conname='bookings_service_items_array') THEN
   ALTER TABLE public.bookings ADD CONSTRAINT bookings_service_items_array CHECK (jsonb_typeof(service_items)='array' AND jsonb_array_length(service_items)<=20);
 END IF;
END $$;
COMMENT ON COLUMN public.bookings.service_items IS 'Historical snapshot of all services in this single contiguous booking; [] denotes a legacy single-service booking.';
NOTIFY pgrst, 'reload schema';
COMMIT;
