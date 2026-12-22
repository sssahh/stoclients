\set ON_ERROR_STOP on
BEGIN;
-- All fixtures are synthetic and are rolled back; never change existing accounts or appointments.
SELECT set_config('stafftest.t1',gen_random_uuid()::text,true),set_config('stafftest.t2',gen_random_uuid()::text,true),
 set_config('stafftest.owner',gen_random_uuid()::text,true),set_config('stafftest.reader',gen_random_uuid()::text,true),
 set_config('stafftest.worker',gen_random_uuid()::text,true),set_config('stafftest.finance',gen_random_uuid()::text,true),
 set_config('stafftest.booking',gen_random_uuid()::text,true),set_config('stafftest.otherbooking',gen_random_uuid()::text,true);
INSERT INTO auth.users(id,email) SELECT current_setting('stafftest.'||r)::uuid,'staff-test-'||current_setting('stafftest.'||r)||'@example.invalid' FROM unnest(ARRAY['owner','reader','worker','finance']) r;
INSERT INTO public.tenants(id,slug,name) SELECT current_setting('stafftest.'||t)::uuid,'smoke-'||replace(current_setting('stafftest.'||t),'-',''),'Synthetic studio' FROM unnest(ARRAY['t1','t2']) t;
INSERT INTO public.tenant_members(tenant_id,user_id,role) VALUES(current_setting('stafftest.t1')::uuid,current_setting('stafftest.owner')::uuid,'owner');
INSERT INTO public.studio_staff(tenant_id,user_id,label,permissions) VALUES
 (current_setting('stafftest.t1')::uuid,current_setting('stafftest.reader')::uuid,'Reader',ARRAY['bookings_view']),
 (current_setting('stafftest.t1')::uuid,current_setting('stafftest.worker')::uuid,'Worker',ARRAY['bookings_view','bookings_manage','services','schedule','photos']),
 (current_setting('stafftest.t1')::uuid,current_setting('stafftest.finance')::uuid,'Finance',ARRAY['finance']);
INSERT INTO public.services(tenant_id,slug,name,price,duration_minutes) SELECT current_setting('stafftest.'||t)::uuid,'test-service','Synthetic service',500,30 FROM unnest(ARRAY['t1','t2']) t;
INSERT INTO public.bays(tenant_id,name) SELECT current_setting('stafftest.'||t)::uuid,'Synthetic bay' FROM unnest(ARRAY['t1','t2']) t;
INSERT INTO public.bookings(id,tenant_id,service_id,bay_id,customer_name,phone,vehicle,service_name,price,starts_at,ends_at,occupied_until,idempotency_key)
SELECT current_setting('stafftest.'||x.bid)::uuid,s.tenant_id,s.id,b.id,'Synthetic','000000','Test','Synthetic service',500,now()+interval '1 day',now()+interval '1 day 30 minutes',now()+interval '1 day 30 minutes',gen_random_uuid()
FROM (VALUES ('t1','booking'),('t2','otherbooking')) x(t,bid)
JOIN public.services s ON s.tenant_id=current_setting('stafftest.'||x.t)::uuid JOIN public.bays b ON b.tenant_id=s.tenant_id;
SET LOCAL ROLE service_role;
DO $$ DECLARE tid uuid:=current_setting('stafftest.t1')::uuid; own uuid:=current_setting('stafftest.owner')::uuid;
 reader uuid:=current_setting('stafftest.reader')::uuid; worker uuid:=current_setting('stafftest.worker')::uuid;
 redacted jsonb; bid uuid:=current_setting('stafftest.booking')::uuid; otherbid uuid:=current_setting('stafftest.otherbooking')::uuid; h text:=replace(gen_random_uuid()::text||gen_random_uuid()::text,'-','');
BEGIN
 redacted:=public.staff_read_bookings(tid,reader,NULL,NULL);
 IF jsonb_array_length(redacted)<>1 OR redacted->0 ? 'cancellation_token' OR redacted->0 ? 'idempotency_key' THEN RAISE EXCEPTION 'redaction/tenant scope failed'; END IF;
 BEGIN PERFORM public.staff_read_bookings(tid,current_setting('stafftest.finance')::uuid,NULL,NULL); RAISE EXCEPTION 'finance can read appointments'; EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 PERFORM public.staff_issue(tid,own,h,'New employee',ARRAY['finance']);
 BEGIN PERFORM public.staff_issue(tid,reader,h,'Not allowed',ARRAY['finance']); RAISE EXCEPTION 'reader could invite'; EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 PERFORM public.staff_revoke_invite(tid,own,(SELECT id FROM public.studio_staff_invites WHERE token_hash=h));
 BEGIN PERFORM public.staff_claim(h,reader,repeat('0',64)); RAISE EXCEPTION 'revoked token accepted'; EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'invalid invitation' THEN RAISE; END IF; END;
 BEGIN PERFORM public.staff_booking_action(tid,reader,bid,'complete',NULL,100); RAISE EXCEPTION 'reader could complete'; EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 BEGIN PERFORM public.staff_booking_action(tid,worker,otherbid,'complete',NULL,100); RAISE EXCEPTION 'other booking accepted'; EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'booking not active' THEN RAISE; END IF; END;
 PERFORM public.staff_booking_action(tid,worker,bid,'accept',true,NULL);
 PERFORM public.staff_booking_action(tid,worker,bid,'complete',NULL,100);
 IF NOT EXISTS(SELECT 1 FROM public.bookings WHERE id=bid AND status='completed' AND accepted) OR NOT EXISTS(SELECT 1 FROM public.payments WHERE booking_id=bid AND amount=500) THEN RAISE EXCEPTION 'atomic completion failed'; END IF;
 BEGIN PERFORM public.staff_booking_action(tid,worker,bid,'complete',NULL,100); RAISE EXCEPTION 'repeated completion accepted'; EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'booking not active' THEN RAISE; END IF; END;
 IF (SELECT count(*) FROM public.payments WHERE booking_id=bid)<>1 THEN RAISE EXCEPTION 'duplicate payment'; END IF;
 PERFORM public.staff_save_schedule(tid,worker,(SELECT jsonb_agg(jsonb_build_object('weekday',d,'open','09:00','close','18:00','closed',false)) FROM generate_series(0,6) d));
 IF (SELECT count(*) FROM public.tenant_hours WHERE tenant_id=tid)<>7 THEN RAISE EXCEPTION 'schedule not saved'; END IF;
 PERFORM public.staff_save_photos(tid,worker,'{"logo":null}'::jsonb);
 BEGIN PERFORM public.staff_save_photos(tid,worker,'{"name":"injected"}'::jsonb); RAISE EXCEPTION 'invalid patch accepted'; EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'invalid photo patch' THEN RAISE; END IF; END;
END $$;
RESET ROLE;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub',current_setting('stafftest.reader'),true),set_config('request.jwt.claims',jsonb_build_object('sub',current_setting('stafftest.reader'),'role','authenticated')::text,true);
DO $$ DECLARE tid uuid:=current_setting('stafftest.t1')::uuid; other uuid:=current_setting('stafftest.t2')::uuid; n int;
BEGIN
 IF public.is_tenant_member(tid) OR NOT public.staff_has_permission(tid,'bookings_view') THEN RAISE EXCEPTION 'reader role incorrect'; END IF;
 IF EXISTS(SELECT 1 FROM public.bookings WHERE tenant_id IN (tid,other)) THEN RAISE EXCEPTION 'reader isolation failed'; END IF;
 IF EXISTS(SELECT 1 FROM public.payments WHERE tenant_id=tid) THEN RAISE EXCEPTION 'reader sees payments'; END IF;
 UPDATE public.bookings SET accepted=false WHERE tenant_id=tid; GET DIAGNOSTICS n=ROW_COUNT; IF n<>0 THEN RAISE EXCEPTION 'reader can update bookings'; END IF;
 UPDATE public.tenants SET name='changed' WHERE id=tid; GET DIAGNOSTICS n=ROW_COUNT; IF n<>0 THEN RAISE EXCEPTION 'reader can change studio'; END IF;
 BEGIN UPDATE public.studio_staff SET permissions=ARRAY['finance']; RAISE EXCEPTION 'reader can grant own permissions'; EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 BEGIN PERFORM public.staff_issue(tid,current_setting('stafftest.owner')::uuid,repeat('0',64),'x',ARRAY['finance']); RAISE EXCEPTION 'RPC exposed to reader'; EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END $$;
SELECT set_config('request.jwt.claim.sub',current_setting('stafftest.finance'),true),set_config('request.jwt.claims',jsonb_build_object('sub',current_setting('stafftest.finance'),'role','authenticated')::text,true);
DO $$ BEGIN
 IF EXISTS(SELECT 1 FROM public.bookings WHERE tenant_id=current_setting('stafftest.t1')::uuid) OR (SELECT count(*) FROM public.payments WHERE tenant_id=current_setting('stafftest.t1')::uuid)<>1 THEN RAISE EXCEPTION 'finance isolation failed'; END IF;
END $$;
SELECT set_config('request.jwt.claim.sub',current_setting('stafftest.worker'),true),set_config('request.jwt.claims',jsonb_build_object('sub',current_setting('stafftest.worker'),'role','authenticated')::text,true);
DO $$ DECLARE tid uuid:=current_setting('stafftest.t1')::uuid; n int; BEGIN
 UPDATE public.services SET price=600 WHERE tenant_id=tid; GET DIAGNOSTICS n=ROW_COUNT; IF n<>1 THEN RAISE EXCEPTION 'service access failed'; END IF;
 UPDATE public.bays SET name='Changed synthetic bay' WHERE tenant_id=tid; GET DIAGNOSTICS n=ROW_COUNT; IF n<>1 THEN RAISE EXCEPTION 'bay access failed'; END IF;
 UPDATE public.services SET price=600 WHERE tenant_id=current_setting('stafftest.t2')::uuid; GET DIAGNOSTICS n=ROW_COUNT; IF n<>0 THEN RAISE EXCEPTION 'other studio service changed'; END IF;
 IF EXISTS(SELECT 1 FROM public.payments WHERE tenant_id=tid) THEN RAISE EXCEPTION 'worker sees finances'; END IF;
END $$;
RESET ROLE;
SET LOCAL ROLE service_role;
SELECT public.staff_update(current_setting('stafftest.t1')::uuid,current_setting('stafftest.owner')::uuid,current_setting('stafftest.worker')::uuid,'Worker',ARRAY['bookings_view','bookings_manage'],false);
RESET ROLE;
SET LOCAL ROLE authenticated;
DO $$ BEGIN
 IF EXISTS(SELECT 1 FROM public.bookings WHERE tenant_id=current_setting('stafftest.t1')::uuid) OR public.staff_has_permission(current_setting('stafftest.t1')::uuid,'bookings_view') THEN RAISE EXCEPTION 'disabled account retains access'; END IF;
END $$;
RESET ROLE;
ROLLBACK;
\echo STAFF DATABASE PERMISSIONS PASSED
