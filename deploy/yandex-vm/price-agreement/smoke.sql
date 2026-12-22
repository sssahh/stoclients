\set ON_ERROR_STOP on
BEGIN;
-- Synthetic rows are never committed. Test the constraint and actual staff payment.
DO $$
DECLARE
 t uuid:=gen_random_uuid(); u uuid:=gen_random_uuid(); b uuid:=gen_random_uuid(); s uuid:=gen_random_uuid(); a uuid:=gen_random_uuid(); owner_id uuid:=gen_random_uuid(); a2 uuid:=gen_random_uuid();
BEGIN
 INSERT INTO auth.users(id,email) VALUES(u,'agreement-test-'||u||'@example.invalid'),(owner_id,'agreement-owner-test-'||owner_id||'@example.invalid');
 INSERT INTO public.tenants(id,slug,name) VALUES(t,'test-'||replace(t::text,'-',''),'Synthetic agreement test');
 INSERT INTO public.tenant_members(tenant_id,user_id,role) VALUES(t,owner_id,'owner');
 INSERT INTO public.studio_staff(tenant_id,user_id,label,permissions) VALUES(t,u,'Synthetic tester',ARRAY['bookings_view','bookings_manage']);
 INSERT INTO public.services(id,tenant_id,slug,name,price,price_mode,duration_minutes) VALUES(s,t,'agreement-test','Synthetic agreement',0,'agreement',30);
 BEGIN
  UPDATE public.services SET price=10 WHERE id=s;
  RAISE EXCEPTION 'Agreement service accepted a nonzero stored price';
 EXCEPTION WHEN check_violation THEN NULL; END;
 INSERT INTO public.bays(id,tenant_id,name) VALUES(b,t,'Synthetic bay');
 INSERT INTO public.bookings(id,tenant_id,service_id,bay_id,customer_name,phone,vehicle,service_name,price,service_items,starts_at,ends_at,occupied_until,idempotency_key)
 VALUES(a,t,s,b,'Synthetic','000000','Test','Synthetic agreement',0,jsonb_build_array(jsonb_build_object('id',s,'slug','agreement-test','name','Synthetic agreement','price',0,'price_mode','agreement','duration_minutes',30)),now()+interval '1 day',now()+interval '1 day 30 min',now()+interval '1 day 30 min',gen_random_uuid());
 BEGIN
  PERFORM public.staff_booking_action(t,u,a,'complete',NULL,NULL);
  RAISE EXCEPTION 'Agreement booking completed without actual amount';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'invalid amount' THEN RAISE; END IF; END;
 PERFORM public.staff_booking_action(t,u,a,'complete',NULL,2468.50);
 IF (SELECT status FROM public.bookings WHERE id=a)<>'completed' OR NOT EXISTS(SELECT 1 FROM public.payments WHERE booking_id=a AND tenant_id=t AND kind='payment' AND amount=2468.50) THEN RAISE EXCEPTION 'Agreement payment not saved'; END IF;
 INSERT INTO public.bookings(id,tenant_id,service_id,bay_id,customer_name,phone,vehicle,service_name,price,service_items,starts_at,ends_at,occupied_until,idempotency_key)
 SELECT a2,t,s,b,'Synthetic','000000','Test','Synthetic mixed',500,service_items||jsonb_build_array(jsonb_build_object('price_mode','fixed','price',500,'duration_minutes',30)),now()+interval '2 days',now()+interval '2 days 60 min',now()+interval '2 days 60 min',gen_random_uuid() FROM public.bookings WHERE id=a;
 PERFORM public.staff_booking_action(t,owner_id,a2,'complete',NULL,3100);
 IF (SELECT status FROM public.bookings WHERE id=a2)<>'completed' OR NOT EXISTS(SELECT 1 FROM public.payments WHERE booking_id=a2 AND tenant_id=t AND kind='payment' AND amount=3100) THEN RAISE EXCEPTION 'Owner mixed payment not saved'; END IF;

END $$;
ROLLBACK;
\echo PRICE AGREEMENT DATABASE TEST PASSED
