#!/usr/bin/env bash
# Install four STOCLIENTS Edge Functions on the self-hosted test VM.
# No production credentials or real personal data are included.
(
set -e
cd "$HOME/stoclients-supabase"
dc() { sudo docker compose -f docker-compose.yml -f docker-compose.override.yml "$@"; }
dc exec -T db psql -U postgres -d postgres -v ON_ERROR_STOP=1 <<'STOCLIENTS_TEST_SQL'
DO $guard$
BEGIN
 IF (SELECT count(*) FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace WHERE n.nspname='public' AND c.relname IN ('assistant_rate_limits','bays','bookings','payments','services','superadmins','tenant_hours','tenant_members','tenants') AND c.relkind='r' AND c.relrowsecurity) <> 9 THEN RAISE EXCEPTION 'Install the STOCLIENTS schema before installing functions'; END IF;
END;
$guard$;
BEGIN;
INSERT INTO public.tenants(slug,name,config,is_active)
VALUES ('vm-smoke-test','STOCLIENTS VM TEST','{"name":"STOCLIENTS VM TEST","slug":"vm-smoke-test","timezone":"Europe/Moscow","cancellationNoticeHours":0}',true)
ON CONFLICT(slug) DO NOTHING;
INSERT INTO public.services(tenant_id,slug,name,price,duration_minutes)
SELECT id,'test-wash','Test wash',1000,60 FROM public.tenants WHERE slug='vm-smoke-test'
ON CONFLICT(tenant_id,slug) DO NOTHING;
INSERT INTO public.bays(tenant_id,name)
SELECT id,'Test bay' FROM public.tenants WHERE slug='vm-smoke-test'
ON CONFLICT(tenant_id,name) DO NOTHING;
INSERT INTO public.tenant_hours(tenant_id,weekday,opens,closes,is_closed)
SELECT t.id,d,'09:00','18:00',false FROM public.tenants t CROSS JOIN generate_series(0,6) d WHERE t.slug='vm-smoke-test'
ON CONFLICT(tenant_id,weekday) DO NOTHING;
COMMIT;
STOCLIENTS_TEST_SQL
umask 022
mkdir -p volumes/functions/get-availability
cat > volumes/functions/get-availability/index.ts <<'STOCLIENTS_TS_get_availability'
import { createClient } from "https://esm.sh/@supabase/supabase-js@2.57.4";
import { z } from "https://esm.sh/zod@3.24.2";
import { fromZonedTime } from "https://esm.sh/date-fns-tz@3.2.0";
const schema = z.object({ tenantSlug: z.string().regex(/^[a-z0-9-]{2,40}$/), serviceId: z.string().regex(/^[a-z0-9-]{1,60}$/), date: z.string().regex(/^\d{4}-\d{2}-\d{2}$/) });
const json = (body: unknown, status = 200) => Response.json(body, { status, headers: { "Access-Control-Allow-Origin": "*", "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type", "Access-Control-Allow-Methods": "POST, OPTIONS" } });
Deno.serve(async req => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: { "Access-Control-Allow-Origin": "*", "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type", "Access-Control-Allow-Methods": "POST, OPTIONS" } });
  if (req.method !== "POST") return json({ error: "Method not allowed" }, 405);
  const parsed = schema.safeParse(await req.json().catch(() => null)); if (!parsed.success) return json({ error: "Invalid request" }, 400);
  const db = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);
  const ip = req.headers.get("x-forwarded-for")?.split(",")[0]?.trim() || "unknown";
  const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(`availability:${parsed.data.tenantSlug}:${ip}`));
  const keyHash = [...new Uint8Array(digest)].map(x => x.toString(16).padStart(2, "0")).join("");
  const { data: allowed, error: rateError } = await db.rpc("consume_booking_rate_limit", { p_key_hash: keyHash, p_limit: 90, p_window_seconds: 60 });
  if (rateError || allowed !== true) return json({ error: "Слишком много запросов. Попробуйте позже." }, 429);
  const { data: tenant } = await db.from("tenants").select("id,config").eq("slug", parsed.data.tenantSlug).eq("is_active", true).single();
  if (!tenant) return json({ error: "Studio not found" }, 404);
  const { data: service } = await db.from("services").select("id,duration_minutes,prep_minutes,active").eq("tenant_id", tenant.id).eq("slug", parsed.data.serviceId).eq("active", true).single();
  if (!service) return json({ error: "Service unavailable" }, 404);
  const { data: hours, error: hoursError } = await db.from("tenant_hours").select("weekday,opens,closes,is_closed").eq("tenant_id", tenant.id);
  const { data: bays, error: baysError } = await db.from("bays").select("id").eq("tenant_id", tenant.id).eq("active", true);
  if (hoursError || baysError) return json({error:"Не удалось загрузить расписание."},500); if (!bays?.length) return json({ slots: [] });
  const timezone = tenant.config?.timezone || "Europe/Moscow";
  const allowedZones = ["Europe/Kaliningrad","Europe/Moscow","Europe/Samara","Asia/Yekaterinburg","Asia/Omsk","Asia/Novosibirsk","Asia/Krasnoyarsk","Asia/Irkutsk","Asia/Chita","Asia/Yakutsk","Asia/Vladivostok","Asia/Magadan","Asia/Sakhalin","Asia/Srednekolymsk","Asia/Kamchatka","Asia/Anadyr"];
  if (!allowedZones.includes(timezone)) return json({ error: "Часовой пояс студии должен быть выбран из часовых поясов России." }, 400);
  const todayInZone = new Intl.DateTimeFormat("en-CA", { timeZone: timezone, year: "numeric", month: "2-digit", day: "2-digit" }).format(new Date());
  if (parsed.data.date < todayInZone) return json({ slots: [], timezone });
  const day = new Date(`${parsed.data.date}T12:00:00Z`); if (!Number.isFinite(day.getTime()) || day.toISOString().slice(0,10) !== parsed.data.date) return json({error:"Некорректная дата."},400); const weekday = day.getUTCDay();
  const schedule = hours?.find(h => h.weekday === weekday);
  if (!schedule || schedule.is_closed || !schedule.opens || !schedule.closes) return json({ slots: [] });
  const startOfDay = fromZonedTime(`${parsed.data.date}T00:00:00`, timezone);
  const endOfDay = fromZonedTime(`${parsed.data.date}T23:59:59`, timezone);
  const bookingHorizon = new Date(endOfDay.getTime() + service.duration_minutes * 60000);
  const { data: bookings, error: bookingsError } = await db.from("bookings").select("bay_id,starts_at,occupied_until,status").eq("tenant_id", tenant.id).in("status", ["confirmed", "arrived", "in_progress"]).lt("starts_at", bookingHorizon.toISOString()).gt("occupied_until", startOfDay.toISOString()); if (bookingsError) return json({ error: "Не удалось проверить занятость боксов." }, 500);
  const [openH, openM] = schedule.opens.slice(0,5).split(":").map(Number); const [closeH, closeM] = schedule.closes.slice(0,5).split(":").map(Number);
  const openMinutes = openH*60+openM; const closeMinutes = closeH*60+closeM;
  const slots: {time:string;startsAt:string;endsAt:string;available:boolean}[] = []; const now = Date.now();
  for (let minute=openMinutes; minute<closeMinutes; minute+=30) {
    const hh=String(Math.floor(minute/60)).padStart(2,"0"); const mm=String(minute%60).padStart(2,"0");
    if (service.duration_minutes < 12*60 && minute+service.duration_minutes > closeMinutes) continue;
    const startsAt=fromZonedTime(`${parsed.data.date}T${hh}:${mm}:00`,timezone); const endsAt=new Date(startsAt.getTime()+service.duration_minutes*60000); const occupiedUntil=new Date(endsAt.getTime());
    if (startsAt.getTime()<=now) continue;
    const availableBay=bays.some(bay=>!(bookings||[]).some(b=>b.bay_id===bay.id&&new Date(b.starts_at).getTime()<occupiedUntil.getTime()&&new Date(b.occupied_until).getTime()>startsAt.getTime()));
    slots.push({time:`${hh}:${mm}`,startsAt:startsAt.toISOString(),endsAt:endsAt.toISOString(),available:availableBay});
  }
  return json({slots,timezone});
});
STOCLIENTS_TS_get_availability
mkdir -p volumes/functions/create-booking
cat > volumes/functions/create-booking/index.ts <<'STOCLIENTS_TS_create_booking'
import { createClient } from "https://esm.sh/@supabase/supabase-js@2.57.4";
import { z } from "https://esm.sh/zod@3.24.2";
import { toZonedTime } from "https://esm.sh/date-fns-tz@3.2.0";
const schema = z.object({ tenantSlug:z.string().regex(/^[a-z0-9-]{2,40}$/),serviceId:z.string().regex(/^[a-z0-9-]{1,60}$/),startsAt:z.string().datetime(),customerName:z.string().trim().min(2).max(100),phone:z.string().trim().min(6).max(30),vehicle:z.string().trim().min(2).max(100),idempotencyKey:z.string().uuid() });
const reply=(body:unknown,status=200)=>Response.json(body,{status:[400,404,409,429].includes(status)?200:status,headers:{"Access-Control-Allow-Origin":"*","Access-Control-Allow-Headers":"authorization, x-client-info, apikey, content-type","Access-Control-Allow-Methods":"POST, OPTIONS"}});
Deno.serve(async req=>{
 if(req.method==="OPTIONS")return new Response("ok",{headers:{"Access-Control-Allow-Origin":"*","Access-Control-Allow-Headers":"authorization, x-client-info, apikey, content-type","Access-Control-Allow-Methods":"POST, OPTIONS"}});
 if(req.method!=="POST")return reply({error:"Method not allowed"},405);
 const parsed=schema.safeParse(await req.json().catch(()=>null));if(!parsed.success)return reply({error:"Проверьте введённые данные."},400);
 const db=createClient(Deno.env.get("SUPABASE_URL")!,Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);
 const ip=req.headers.get("x-forwarded-for")?.split(",")[0]?.trim()||"unknown";const digest=await crypto.subtle.digest("SHA-256",new TextEncoder().encode(`booking:${parsed.data.tenantSlug}:${ip}`));const keyHash=[...new Uint8Array(digest)].map(x=>x.toString(16).padStart(2,"0")).join("");
 const {data:allowed,error:rateError}=await db.rpc("consume_booking_rate_limit",{p_key_hash:keyHash,p_limit:8,p_window_seconds:60});if(rateError||allowed!==true)return reply({error:"Слишком много запросов. Попробуйте позже."},429);
 const input=parsed.data;const {data:tenant}=await db.from("tenants").select("id,config").eq("slug",input.tenantSlug).eq("is_active",true).single();if(!tenant)return reply({error:"Студия не найдена."},404);

 const {data:service}=await db.from("services").select("*").eq("tenant_id",tenant.id).eq("slug",input.serviceId).eq("active",true).single();if(!service)return reply({error:"Услуга больше недоступна."},404);
 const start=new Date(input.startsAt);if(!Number.isFinite(start.getTime())||start.getTime()<=Date.now())return reply({error:"Выберите время в будущем."},400); const resultFields="id,starts_at,ends_at,status,customer_name,phone,vehicle,service_name,price,cancellation_token,service_id"; const matches=(row:any)=>row.service_id===service.id&&new Date(row.starts_at).getTime()===start.getTime()&&row.customer_name===input.customerName&&row.phone===input.phone&&row.vehicle===input.vehicle; const {data:duplicate,error:duplicateError}=await db.from("bookings").select(resultFields).eq("tenant_id",tenant.id).eq("idempotency_key",input.idempotencyKey).maybeSingle();if(duplicateError)return reply({error:"Не удалось проверить запись."},500); if(duplicate)return matches(duplicate)?reply({booking:duplicate}):reply({error:"Этот ключ записи уже использован."},409);
 const timezone=tenant.config?.timezone||"Europe/Moscow";const allowedZones=["Europe/Kaliningrad","Europe/Moscow","Europe/Samara","Asia/Yekaterinburg","Asia/Omsk","Asia/Novosibirsk","Asia/Krasnoyarsk","Asia/Irkutsk","Asia/Chita","Asia/Yakutsk","Asia/Vladivostok","Asia/Magadan","Asia/Sakhalin","Asia/Srednekolymsk","Asia/Kamchatka","Asia/Anadyr"];if(!allowedZones.includes(timezone))return reply({error:"Часовой пояс студии должен быть выбран из часовых поясов России."},400);const localStart=toZonedTime(start,timezone);const weekday=localStart.getDay();const localClock=localStart.getHours()*60+localStart.getMinutes();
 const {data:hours}=await db.from("tenant_hours").select("opens,closes,is_closed").eq("tenant_id",tenant.id).eq("weekday",weekday).maybeSingle();if(!hours||hours.is_closed||!hours.opens||!hours.closes)return reply({error:"В этот день студия не работает."},409);
 const [oh,om]=hours.opens.slice(0,5).split(":").map(Number);const [ch,cm]=hours.closes.slice(0,5).split(":").map(Number);
 if(localClock<oh*60+om||localClock>=ch*60+cm||localStart.getSeconds()!==0||(localClock-(oh*60+om))%30!==0||localStart.getMilliseconds()!==0||(service.duration_minutes<12*60&&localClock+service.duration_minutes>ch*60+cm))return reply({error:"Выбранное время вне расписания."},409);
 const end=new Date(start.getTime()+service.duration_minutes*60000);const occupiedUntil=new Date(end.getTime());const {data:bays}=await db.from("bays").select("id").eq("tenant_id",tenant.id).eq("active",true);if(!bays?.length)return reply({error:"У студии пока не настроены рабочие боксы."},409);
 for(const bay of bays){const {data:booking,error}=await db.from("bookings").insert({tenant_id:tenant.id,service_id:service.id,bay_id:bay.id,customer_name:input.customerName,phone:input.phone,vehicle:input.vehicle,service_name:service.name,price:service.price,starts_at:start.toISOString(),ends_at:end.toISOString(),occupied_until:occupiedUntil.toISOString(),idempotency_key:input.idempotencyKey}).select("id,starts_at,ends_at,status,customer_name,phone,vehicle,service_name,price,cancellation_token").single();if(!error)return reply({booking});if(error.code==="23505"){const {data:retry}=await db.from("bookings").select(resultFields).eq("tenant_id",tenant.id).eq("idempotency_key",input.idempotencyKey).maybeSingle();if(retry)return matches(retry)?reply({booking:retry}):reply({error:"Этот ключ записи уже использован."},409);}if(error.code!=="23P01"&&error.code!=="23505")return reply({error:"Не удалось сохранить запись. Попробуйте позже."},500);}
 return reply({error:"Это время только что заняли. Выберите другой интервал."},409);
});
STOCLIENTS_TS_create_booking
mkdir -p volumes/functions/cancel-booking
cat > volumes/functions/cancel-booking/index.ts <<'STOCLIENTS_TS_cancel_booking'
import { createClient } from "https://esm.sh/@supabase/supabase-js@2.57.4";
import { z } from "https://esm.sh/zod@3.24.2";
const schema=z.object({tenantSlug:z.string().regex(/^[a-z0-9-]{2,40}$/),bookingId:z.string().uuid(),cancellationToken:z.string().uuid()});
const reply=(body:unknown,status=200)=>Response.json(body,{status,headers:{"Access-Control-Allow-Origin":"*","Access-Control-Allow-Headers":"authorization, x-client-info, apikey, content-type","Access-Control-Allow-Methods":"POST, OPTIONS"}});
Deno.serve(async req=>{
 if(req.method==="OPTIONS")return new Response("ok",{headers:{"Access-Control-Allow-Origin":"*","Access-Control-Allow-Headers":"authorization, x-client-info, apikey, content-type","Access-Control-Allow-Methods":"POST, OPTIONS"}});
 if(req.method!=="POST")return reply({error:"Method not allowed"},405);
 const parsed=schema.safeParse(await req.json().catch(()=>null));if(!parsed.success)return reply({error:"Invalid request"},400);
 const db=createClient(Deno.env.get("SUPABASE_URL")!,Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);
 const {data:tenant}=await db.from("tenants").select("id,config").eq("slug",parsed.data.tenantSlug).single();if(!tenant)return reply({error:"Studio not found"},404);
 const {data:booking}=await db.from("bookings").select("id,starts_at,status,cancellation_token").eq("tenant_id",tenant.id).eq("id",parsed.data.bookingId).eq("cancellation_token",parsed.data.cancellationToken).maybeSingle();
 if(!booking)return reply({error:"Запись не найдена или ссылка отмены недействительна."},404);if(booking.status==="cancelled")return reply({ok:true,alreadyCancelled:true});if(booking.status!=="confirmed")return reply({error:"Эту запись уже нельзя отменить онлайн."},409);
 const requestedNotice=Number(tenant.config?.cancellationNoticeHours??24); const noticeHours=Number.isFinite(requestedNotice)?Math.max(0,requestedNotice):24;if(new Date(booking.starts_at).getTime()-Date.now()<noticeHours*3600000)return reply({error:`Отменить запись онлайн можно не позднее чем за ${noticeHours} ч. Свяжитесь со студией по телефону.`},409);
 const {data:updated,error}=await db.from("bookings").update({status:"cancelled",cancelled_at:new Date().toISOString(),updated_at:new Date().toISOString()}).eq("id",booking.id).eq("tenant_id",tenant.id).eq("status","confirmed").select("id,status").maybeSingle();if(error)return reply({error:"Не удалось отменить запись."},500);if(!updated){const {data:latest}=await db.from("bookings").select("status").eq("id",booking.id).eq("tenant_id",tenant.id).maybeSingle();return latest?.status==="cancelled"?reply({ok:true,alreadyCancelled:true}):reply({error:"Статус записи изменился."},409);} return reply({ok:true});
});
STOCLIENTS_TS_cancel_booking
mkdir -p volumes/functions/superadmin-studios
cat > volumes/functions/superadmin-studios/index.ts <<'STOCLIENTS_TS_superadmin_studios'
import { createClient } from "https://esm.sh/@supabase/supabase-js@2.57.4";
const cors={"Access-Control-Allow-Origin":"*","Access-Control-Allow-Headers":"authorization, x-client-info, apikey, content-type","Access-Control-Allow-Methods":"POST, OPTIONS"};
const reply=(body:unknown,status=200)=>new Response(JSON.stringify(body),{status,headers:{...cors,"Content-Type":"application/json"}});
Deno.serve(async(req)=>{
 if(req.method==="OPTIONS")return new Response("ok",{headers:cors});
 if(req.method!=="POST")return reply({error:"Method not allowed"},405);
 const url=Deno.env.get("SUPABASE_URL")!, anon=Deno.env.get("SUPABASE_ANON_KEY")!, secret=Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
 const auth=req.headers.get("Authorization")||"";
 const userClient=createClient(url,anon,{global:{headers:{Authorization:auth}},auth:{persistSession:false,autoRefreshToken:false}});
 const {data:{user},error:authError}=await userClient.auth.getUser();
 if(authError||!user){console.error("superadmin auth verification failed",authError?.message);return reply({error:"Не удалось проверить сессию. Обновите страницу и войдите снова."},401)}
 const admin=createClient(url,secret,{auth:{persistSession:false,autoRefreshToken:false}});
 const {data:allowed}=await admin.from("superadmins").select("user_id").eq("user_id",user.id).maybeSingle();
 if(!allowed)return reply({error:"Нет прав суперадминистратора"},403);
 let body:any;try{body=await req.json()}catch{return reply({error:"Некорректный JSON"},400)}
 if(body.action==="list"){
  const {data,error}=await admin.from("tenants").select("id,slug,name,is_active,created_at,config").order("created_at",{ascending:false});
  if(error)return reply({error:error.message},400);
  const rows=await Promise.all((data||[]).map(async(t:any)=>{
   const [{count:bookings},{count:services},{count:members}]=await Promise.all([
    admin.from("bookings").select("*",{count:"exact",head:true}).eq("tenant_id",t.id),
    admin.from("services").select("*",{count:"exact",head:true}).eq("tenant_id",t.id),
    admin.from("tenant_members").select("*",{count:"exact",head:true}).eq("tenant_id",t.id)
   ]);
   const {data:owners,error:ownersError}=await admin.from("tenant_members").select("user_id").eq("tenant_id",t.id).eq("role","owner");
   const ownerEmails=await Promise.all((owners||[]).map(async(m:any)=>{const {data,error}=await admin.auth.admin.getUserById(m.user_id);return error?null:data.user?.email||null}));
   return {...t,bookings_count:bookings||0,services_count:services||0,owners_count:members||0,owner_emails:ownerEmails.filter(Boolean),owner_email_error:!!ownersError||ownerEmails.some(x=>x===null)};
  }));
  return reply({studios:rows});
 }
 if(body.action==="delete"){
  const tenantId=String(body.tenantId||"");
  const confirmSlug=String(body.confirmSlug||"");
  if(!tenantId||!confirmSlug)return reply({error:"Не хватает подтверждения удаления"},400);
  const {data:tenant,error:tenantError}=await admin.from("tenants").select("id,slug,name").eq("id",tenantId).maybeSingle();
  if(tenantError||!tenant)return reply({error:tenantError?.message||"Студия не найдена"},404);
  if(confirmSlug!==tenant.slug)return reply({error:"Подтверждение не совпадает с адресом студии"},400);
  const {data:members,error:membersError}=await admin.from("tenant_members").select("user_id").eq("tenant_id",tenantId);
  if(membersError)return reply({error:membersError.message},400);
  const userIds=[...new Set((members||[]).map((m:any)=>m.user_id))];
  const {data:media,error:mediaError}=await admin.storage.from("studio-media").list(tenantId,{limit:1000});
  if(mediaError)return reply({error:"Не удалось проверить фотографии студии: "+mediaError.message},400);
  const paths=(media||[]).filter((x:any)=>x.name).map((x:any)=>tenantId+"/"+x.name);
  if(paths.length){const {error}=await admin.storage.from("studio-media").remove(paths);if(error)return reply({error:"Не удалось удалить фотографии: "+error.message},400)}
  const {error:paymentsError}=await admin.from("payments").delete().eq("tenant_id",tenantId);
  if(paymentsError)return reply({error:"Не удалось удалить оплаты: "+paymentsError.message},400);
  const {error:bookingsError}=await admin.from("bookings").delete().eq("tenant_id",tenantId);
  if(bookingsError)return reply({error:"Не удалось удалить записи: "+bookingsError.message},400);
  const {error:servicesError}=await admin.from("services").delete().eq("tenant_id",tenantId);
  if(servicesError)return reply({error:"Не удалось удалить услуги: "+servicesError.message},400);
  const {error:baysError}=await admin.from("bays").delete().eq("tenant_id",tenantId);
  if(baysError)return reply({error:"Не удалось удалить боксы: "+baysError.message},400);
  const {error:tenantDeleteError}=await admin.from("tenants").delete().eq("id",tenantId);
  if(tenantDeleteError)return reply({error:"Не удалось удалить студию: "+tenantDeleteError.message},400);
  const deletedUsers=[];
  for(const uid of userIds){
   const {count,error:countError}=await admin.from("tenant_members").select("*",{count:"exact",head:true}).eq("user_id",uid);
   if(!countError&&count===0){const {data:privileged,error:privilegedError}=await admin.from("superadmins").select("user_id").eq("user_id",uid).maybeSingle();if(!privilegedError&&!privileged){const {error}=await admin.auth.admin.deleteUser(uid);if(!error)deletedUsers.push(uid)}}
  }
  return reply({ok:true,deleted:{studio:tenant.slug,owners:userIds.length,orphanedAuthUsers:deletedUsers.length},message:"Студия, записи, оплаты, услуги, боксы, график, связи владельцев и фотографии удалены."});
 }
 if(body.action==="set-active"){
  if(typeof body.tenantId!=="string"||typeof body.active!=="boolean")return reply({error:"Не хватает параметров"},400);
  const {error}=await admin.from("tenants").update({is_active:body.active}).eq("id",body.tenantId);
  return error?reply({error:error.message},400):reply({ok:true});
 }
 if(body.action==="add-owner"){
  const tenantId=String(body.tenantId||"");
  const ownerEmail=String(body.ownerEmail||"").trim().toLowerCase();
  const ownerPassword=String(body.ownerPassword||"");
  if(!tenantId||!ownerEmail||ownerPassword.length<8)return reply({error:"Укажите студию, email и пароль минимум из 8 символов"},400);
  const {data:tenant,error:tenantError}=await admin.from("tenants").select("id,slug,name").eq("id",tenantId).maybeSingle();
  if(tenantError||!tenant)return reply({error:tenantError?.message||"Студия не найдена"},404);
  let found:any; for(let page=1; ; page++){const {data:existing,error:listError}=await admin.auth.admin.listUsers({page,perPage:200});if(listError)return reply({error:"Не удалось найти владельца."},500);const users=existing?.users||[];found=users.find((u:any)=>u.email?.toLowerCase()===ownerEmail);if(found||users.length<200)break;}
  let ownerId=found?.id;
  if(!ownerId){
   const created=await admin.auth.admin.createUser({email:ownerEmail,password:ownerPassword,email_confirm:true,user_metadata:{invited_for_tenant:tenantId,role:"owner"}});
   if(created.error||!created.data.user)return reply({error:"Не удалось создать аккаунт владельца: "+(created.error?.message||"ошибка")},400);
   ownerId=created.data.user.id;
  } // Existing accounts retain their password; ownership is linked without a credential reset.
  const {error:memberError}=await admin.from("tenant_members").upsert({tenant_id:tenantId,user_id:ownerId,role:"owner"},{onConflict:"tenant_id,user_id"});
  if(memberError)return reply({error:"Не удалось назначить владельца: "+memberError.message},400);
  return reply({ok:true,ownerEmail,studio:tenant.name,message:found?"Аккаунт владельца привязан к студии. Существующий пароль не изменён.":"Аккаунт владельца привязан к студии."});
 }
 if(body.action==="create"){
  const c=body.config||{}, ownerEmail=String(body.ownerEmail||"").trim().toLowerCase(), ownerPassword=String(body.ownerPassword||"");
  const slug=String(c.slug||"").trim(),name=String(c.name||"").trim(); const timezone=String(c.timezone||"Europe/Moscow"); if(!["Europe/Kaliningrad","Europe/Moscow","Europe/Samara","Asia/Yekaterinburg","Asia/Omsk","Asia/Novosibirsk","Asia/Krasnoyarsk","Asia/Irkutsk","Asia/Chita","Asia/Yakutsk","Asia/Vladivostok","Asia/Magadan","Asia/Sakhalin","Asia/Srednekolymsk","Asia/Kamchatka","Asia/Anadyr"].includes(timezone))return reply({error:"Выберите российский часовой пояс."},400);
  if(!/^[a-z0-9-]{2,40}$/.test(slug))return reply({error:"Адрес должен содержать 2–40 символов a-z, 0-9 и дефис"},400);
  if(!name)return reply({error:"Укажите название студии"},400);
  if(!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(ownerEmail))return reply({error:"Укажите email владельца"},400);
  if(ownerPassword.length<8)return reply({error:"Пароль должен содержать минимум 8 символов"},400);
  if(!Array.isArray(c.services)||!c.services.length||!Array.isArray(c.bays)||!c.bays.length||!Array.isArray(c.hours)||c.hours.length!==7)return reply({error:"Добавьте услуги, хотя бы один бокс и график на 7 дней"},400);
  const {data:exists}=await admin.from("tenants").select("id").eq("slug",slug).maybeSingle();
  if(exists)return reply({error:"Студия с таким адресом уже существует"},409);
  const {data:tenant,error:te}=await admin.from("tenants").insert({slug,name,config:{...c,slug,name,timezone},is_active:true}).select("id,slug,name").single();
  if(te||!tenant)return reply({error:te?.message||"Не удалось создать студию"},400);
  const cleanup=async()=>{await admin.from("tenants").delete().eq("id",tenant.id)};
  const services=c.services.map((s:any)=>({tenant_id:tenant.id,slug:s.slug,name:s.name,price:Number(s.price),price_mode:s.price_mode==="from"?"from":"fixed",duration_minutes:Number(s.duration_minutes),prep_minutes:0,description:s.description||"",active:s.active!==false}));
  const bays=c.bays.map((b:any)=>({tenant_id:tenant.id,name:b.name,active:b.active!==false}));
  const hours=c.hours.map((h:any)=>({tenant_id:tenant.id,weekday:Number(h.weekday),opens:h.closed?null:h.open,closes:h.closed?null:h.close,is_closed:!!h.closed}));
  for(const [label,result] of [["услуги",await admin.from("services").insert(services)],["боксы",await admin.from("bays").insert(bays)],["график",await admin.from("tenant_hours").insert(hours)]] as any){
   if(result.error){await cleanup();return reply({error:"Не удалось сохранить "+label+": "+result.error.message},400)}
  }
  const created=await admin.auth.admin.createUser({email:ownerEmail,password:ownerPassword,email_confirm:true,user_metadata:{invited_for_tenant:tenant.id,role:"owner"}});
  if(created.error||!created.data.user)return reply({error:"Не удалось создать аккаунт владельца: "+(created.error?.message||"ошибка")},400);
  const {error:memberError}=await admin.from("tenant_members").upsert({tenant_id:tenant.id,user_id:created.data.user.id,role:"owner"},{onConflict:"tenant_id,user_id"});
  if(memberError)return reply({error:"Аккаунт создан, но не удалось назначить владельца: "+memberError.message},400);
  return reply({ok:true,studio:tenant,ownerEmail,publicPath:"/s/"+slug+"/",ownerPath:"/admin/"+slug,ownerCreated:true});
 }
 return reply({error:"Неизвестное действие"},400);
});
STOCLIENTS_TS_superadmin_studios

sha256sum -c <<'STOCLIENTS_FUNCTION_CHECKSUMS'
a2033e4c29771ff75ad67893ee809b714ba1ea699ac1a2596f7f3a2bdf1bf72c  volumes/functions/get-availability/index.ts
727e2db426885b1f3ae4eef343a71df94a685c0563310a9f274c322eaf310c98  volumes/functions/create-booking/index.ts
82462c1bd322e10f7da2dd75fd4a0e7c495a2e8910881ec87268a5d22fae6889  volumes/functions/cancel-booking/index.ts
b5057acd77c635837a8dbad14e417af68d5734b483a2c0170eeababec087702c  volumes/functions/superadmin-studios/index.ts
STOCLIENTS_FUNCTION_CHECKSUMS
dc restart functions
echo "FUNCTIONS FILES INSTALLED"
dc ps --format 'table {{.Service}}\t{{.Status}}' functions
)
