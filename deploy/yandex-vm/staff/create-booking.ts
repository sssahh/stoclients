import { createClient } from "https://esm.sh/@supabase/supabase-js@2.57.4";
import { z } from "https://esm.sh/zod@3.24.2";
import { toZonedTime } from "https://esm.sh/date-fns-tz@3.2.0";
const serviceSlug=z.string().regex(/^[a-z0-9-]{1,60}$/);
const selection={serviceId:serviceSlug.optional(),serviceIds:z.array(serviceSlug).min(1).max(20).optional()};
const validSelection=(v:{serviceId?:string;serviceIds?:string[]})=>((v.serviceId!==undefined)!==(v.serviceIds!==undefined))&&(!v.serviceIds||new Set(v.serviceIds).size===v.serviceIds.length);
const selectedSlugs=(v:{serviceId?:string;serviceIds?:string[]})=>[...(v.serviceIds||[v.serviceId!])].sort();
type ServiceItem={id:string;slug:string;name:string;price:number;price_mode:"fixed"|"from"|"agreement";duration_minutes:number};
function summarize(rows:any[],slugs:string[]){
  if(rows.length!==slugs.length)return null;
  const items:ServiceItem[]=[];
  let duration=0,cents=0;
  for(const slug of slugs){
    const row=rows.find(r=>r.slug===slug);
    if(!row)return null;
    const minutes=Number(row.duration_minutes),price=Number(row.price);
    if(!Number.isSafeInteger(minutes)||minutes<=0||!Number.isFinite(price)||price<0||(row.price_mode==="agreement"&&price!==0))return null;
    duration+=minutes;cents+=Math.round(price*100);
    items.push({id:row.id,slug,name:row.name,price:Math.round(price*100)/100,price_mode:row.price_mode==="agreement"?"agreement":row.price_mode==="from"?"from":"fixed",duration_minutes:minutes});
  }
  // numeric(10,2) and reasonable JavaScript Date limits; preserve multi-day detailing jobs.
  if(!Number.isSafeInteger(duration)||duration>525600||!Number.isSafeInteger(cents)||cents>9999999999)return null;
  return {items,duration,price:cents/100,priceMode:items.some(s=>s.price_mode==="agreement")?"agreement":items.some(s=>s.price_mode==="from")?"from":"fixed",longService:items.some(s=>s.duration_minutes>=720)};
}
const zones=["Europe/Kaliningrad","Europe/Moscow","Europe/Samara","Asia/Yekaterinburg","Asia/Omsk","Asia/Novosibirsk","Asia/Krasnoyarsk","Asia/Irkutsk","Asia/Chita","Asia/Yakutsk","Asia/Vladivostok","Asia/Magadan","Asia/Sakhalin","Asia/Srednekolymsk","Asia/Kamchatka","Asia/Anadyr"];
const cors={"Access-Control-Allow-Origin":"*","Access-Control-Allow-Headers":"authorization, x-client-info, apikey, content-type","Access-Control-Allow-Methods":"POST, OPTIONS","Cache-Control":"no-store"};
const reply=(body:unknown,status=200)=>Response.json(body,{status,headers:cors});
async function rate(db:any,req:Request,kind:string,tenant:string,limit:number){
 const ip=req.headers.get("x-forwarded-for")?.split(",")[0]?.trim()||"unknown";
 const digest=await crypto.subtle.digest("SHA-256",new TextEncoder().encode(kind+":"+tenant+":"+ip));
 const keyHash=Array.from(new Uint8Array(digest),x=>x.toString(16).padStart(2,"0")).join("");
 const {data,error}=await db.rpc("consume_booking_rate_limit",{p_key_hash:keyHash,p_limit:limit,p_window_seconds:60});
 return !error&&data===true;
}
// Preserve existing domain-error response format for older deployed frontends.
const domain=(error:string)=>reply({error});
const schema=z.object({tenantSlug:z.string().regex(/^[a-z0-9-]{2,40}$/),...selection,startsAt:z.string().datetime(),customerName:z.string().trim().min(2).max(100),phone:z.string().trim().min(6).max(30),vehicle:z.string().trim().min(2).max(100),idempotencyKey:z.string().uuid(),quote:z.object({durationMinutes:z.number().int().positive(),totalPrice:z.number().nonnegative(),priceMode:z.enum(["fixed","from","agreement"]),agreementShown:z.literal(true).optional()}).optional(),legal:z.discriminatedUnion("source",[z.object({source:z.literal("online"),version:z.string().regex(/^[0-9a-f]{64}$/),accepted:z.literal(true)}),z.object({source:z.literal("manual"),version:z.string().regex(/^[0-9a-f]{64}$/),basis:z.enum(["client-request","documented-consent"])})]).optional()}).refine(validSelection);
const fields="id,starts_at,ends_at,status,customer_name,phone,vehicle,service_name,price,cancellation_token,service_id,service_items";
Deno.serve(async req=>{
 if(req.method==="OPTIONS")return new Response(null,{status:204,headers:cors});
 if(req.method!=="POST")return reply({error:"Method not allowed"},405);
 const parsed=schema.safeParse(await req.json().catch(()=>null));
 if(!parsed.success)return domain("Проверьте данные и выберите от 1 до 20 разных услуг.");
 const input=parsed.data,slugs=selectedSlugs(input),start=new Date(input.startsAt);
 const db=createClient(Deno.env.get("SUPABASE_URL")!,Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);
 if(!await rate(db,req,"booking",input.tenantSlug,8))return domain("Слишком много запросов. Попробуйте позже.");
 const {data:tenant,error:te}=await db.from("tenants").select("id,config").eq("slug",input.tenantSlug).eq("is_active",true).maybeSingle();
 if(te)return reply({error:"Не удалось загрузить студию."},500);
 if(!tenant)return domain("Студия не найдена.");
 let actorId:string|undefined;
 if(input.legal?.source==="manual"){
   const bearer=req.headers.get("authorization")?.match(/^Bearer\s+([^\s]+)$/i)?.[1];
   if(!bearer)return reply({error:"Необходим вход в кабинет студии."},401);
   const authClient=createClient(Deno.env.get("SUPABASE_URL")!,Deno.env.get("SUPABASE_ANON_KEY")!,{auth:{persistSession:false,autoRefreshToken:false}});
   const {data:{user},error:ae}=await authClient.auth.getUser(bearer);
   if(ae||!user)return reply({error:"Необходим вход в кабинет студии."},401);
   const m=await db.from("tenant_members").select("user_id").eq("tenant_id",tenant.id).eq("user_id",user.id).eq("role","owner").maybeSingle();
   if(m.error)return reply({error:"Не удалось проверить доступ."},503);
   if(!m.data){
     const {data:staff,error:staffError}=await db.from("studio_staff").select("permissions").eq("tenant_id",tenant.id).eq("user_id",user.id).eq("active",true).maybeSingle();
     if(staffError)return reply({error:"Не удалось проверить доступ."},503);
     if(!staff?.permissions.includes("bookings_manage"))return reply({error:"Нет прав управления записями."},403);
   }
   actorId=user.id;
 }
 const existing=async()=>await db.from("bookings").select(fields).eq("tenant_id",tenant.id).eq("idempotency_key",input.idempotencyKey).maybeSingle();
 const matches=async(row:any)=>{
   if(new Date(row.starts_at).getTime()!==start.getTime()||row.customer_name!==input.customerName||row.phone!==input.phone||row.vehicle!==input.vehicle)return false;
   if(Array.isArray(row.service_items)&&row.service_items.length){
     return JSON.stringify(row.service_items.map((s:any)=>s.slug).sort())===JSON.stringify(slugs);
   }
   if(slugs.length!==1)return false;
   const {data:legacy,error}=await db.from("services").select("slug").eq("tenant_id",tenant.id).eq("id",row.service_id).maybeSingle();
   return !error&&legacy?.slug===slugs[0];
 };
 const duplicate=await existing();
 if(duplicate.error)return reply({error:"Не удалось проверить запись."},500);
 if(duplicate.data)return await matches(duplicate.data)?reply({booking:duplicate.data}):domain("Этот ключ записи уже использован.");
 if(!Number.isFinite(start.getTime())||start.getTime()<=Date.now())return domain("Выберите время в будущем.");
 // Only currently approved documents permit accepting a new appointment.
 const [{data:platform,error:pe},{data:legal,error:le}]=await Promise.all([
   db.from("legal_configurations").select("published,version").eq("scope","platform").maybeSingle(),
   db.from("legal_configurations").select("published,version,platform_version").eq("scope",tenant.id).maybeSingle()
 ]);
 if(pe||le)return reply({error:"Не удалось проверить юридические документы."},503);
 if(!platform?.published||!platform.version||!legal?.published||!legal.version||legal.platform_version!==platform.version)return domain("Онлайн-запись временно недоступна: студия ещё оформляет документы.");
 if(!input.legal||input.legal.version!==legal.version)return domain("Документы обновились. Ознакомьтесь с актуальным согласием и подтвердите его.");
 let legalRecord:any;
 if(input.legal.source==="online"){
   legalRecord={source:"online",document_version:legal.version,platform_version:platform.version,accepted:true,accepted_at:new Date().toISOString()};
 }else{
   legalRecord={source:"manual",document_version:legal.version,platform_version:platform.version,basis:input.legal.basis,recorded_by:actorId,recorded_at:new Date().toISOString()};
 }

 const {data:rows,error:se}=await db.from("services").select("id,slug,name,price,price_mode,duration_minutes").eq("tenant_id",tenant.id).eq("active",true).in("slug",slugs);
 if(se)return reply({error:"Не удалось загрузить услуги."},500);
 const total=summarize(rows||[],slugs);
 if(!total)return domain("Одна из услуг недоступна или набор услуг слишком большой.");
 if(total.priceMode==="agreement"&&input.quote?.agreementShown!==true)return domain("Обновите страницу для записи на услугу с ценой по согласованию.");
 if(input.quote&&(input.quote.durationMinutes!==total.duration||Math.round(input.quote.totalPrice*100)!==Math.round(total.price*100)||input.quote.priceMode!==total.priceMode))return domain("Стоимость или длительность услуг изменились. Проверьте обновлённый итог и выберите время снова.");
 const timezone=tenant.config?.timezone||"Europe/Moscow";
 if(!zones.includes(timezone))return domain("Часовой пояс студии должен быть выбран из часовых поясов России.");
 const local=toZonedTime(start,timezone),weekday=local.getDay(),clock=local.getHours()*60+local.getMinutes();
 const {data:hours,error:he}=await db.from("tenant_hours").select("opens,closes,is_closed").eq("tenant_id",tenant.id).eq("weekday",weekday).maybeSingle();
 if(he)return reply({error:"Не удалось загрузить расписание."},500);
 if(!hours||hours.is_closed||!hours.opens||!hours.closes)return domain("В этот день студия не работает.");
 const [oh,om]=hours.opens.slice(0,5).split(":").map(Number),[ch,cm]=hours.closes.slice(0,5).split(":").map(Number);
 const open=oh*60+om,close=ch*60+cm;
 if(clock<open||clock>=close||local.getSeconds()!==0||local.getMilliseconds()!==0||(clock-open)%30!==0||(!total.longService&&clock+total.duration>close))return domain("Выбранное время вне расписания.");
 const end=new Date(start.getTime()+total.duration*60000);
 const {data:bays,error:be}=await db.from("bays").select("id").eq("tenant_id",tenant.id).eq("active",true);
 if(be)return reply({error:"Не удалось загрузить рабочие боксы."},500);
 if(!bays?.length)return domain("У студии пока не настроены рабочие боксы.");
 // One INSERT reserves the full interval via the existing PostgreSQL exclusion constraint.
 const row={tenant_id:tenant.id,legal_record:legalRecord,service_id:total.items[0].id,service_items:total.items,customer_name:input.customerName,phone:input.phone,vehicle:input.vehicle,service_name:total.items.map(s=>s.name).join(" + "),price:total.price,starts_at:start.toISOString(),ends_at:end.toISOString(),occupied_until:end.toISOString(),idempotency_key:input.idempotencyKey};
 for(const bay of bays){
   const {data,error}=await db.from("bookings").insert({...row,bay_id:bay.id}).select(fields).single();
   if(!error)return reply({booking:data});
   if(error.code==="23505"||error.code==="23P01"){
     const retry=await existing();
     if(retry.error)return reply({error:"Не удалось проверить запись."},500);
     if(retry.data)return await matches(retry.data)?reply({booking:retry.data}):domain("Этот ключ записи уже использован.");
   }else return reply({error:"Не удалось сохранить запись. Попробуйте позже."},500);
 }
 return domain("Это время только что заняли. Выберите другой интервал.");
});
