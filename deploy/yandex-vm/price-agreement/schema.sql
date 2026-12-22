\set ON_ERROR_STOP on
BEGIN;
SET LOCAL lock_timeout='10s';
-- A zero stored amount is an internal placeholder only for negotiated prices.
-- Existing exact and minimum prices are not modified.
ALTER TABLE public.services DROP CONSTRAINT IF EXISTS services_price_mode_check;
ALTER TABLE public.services ADD CONSTRAINT services_price_mode_check CHECK (price_mode IN ('fixed','from','agreement') AND (price_mode <> 'agreement' OR price=0));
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
REVOKE EXECUTE ON FUNCTION public.staff_booking_action(uuid,uuid,uuid,text,boolean,numeric) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.staff_booking_action(uuid,uuid,uuid,text,boolean,numeric) TO service_role;
CREATE OR REPLACE FUNCTION public.guard_agreement_completion() RETURNS trigger
LANGUAGE plpgsql SECURITY INVOKER SET search_path=''
AS $$ BEGIN
 IF current_user IN ('authenticated','anon') AND OLD.status<>'completed' AND NEW.status='completed' AND
 ((jsonb_typeof(OLD.service_items)='array' AND jsonb_array_length(OLD.service_items)>0 AND EXISTS(SELECT 1 FROM jsonb_array_elements(OLD.service_items) i WHERE i->>'price_mode'='agreement'))
 OR (jsonb_array_length(OLD.service_items)=0 AND EXISTS(SELECT 1 FROM public.services WHERE id=OLD.service_id AND price_mode='agreement'))) THEN
  RAISE EXCEPTION 'Обновите страницу и укажите фактическую оплату по согласованию.' USING ERRCODE='42501';
 END IF;
 RETURN NEW;
END $$;
REVOKE EXECUTE ON FUNCTION public.guard_agreement_completion() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.guard_agreement_completion() TO authenticated, service_role;
DROP TRIGGER IF EXISTS guard_agreement_completion ON public.bookings;
CREATE TRIGGER guard_agreement_completion BEFORE UPDATE OF status ON public.bookings FOR EACH ROW EXECUTE FUNCTION public.guard_agreement_completion();
NOTIFY pgrst, 'reload schema';
COMMIT;
