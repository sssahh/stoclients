import { createClient } from "https://esm.sh/@supabase/supabase-js@2.57.4";
import { z } from "https://esm.sh/zod@3.24.2";
import { fromZonedTime } from "https://esm.sh/date-fns-tz@3.2.0";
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
const schema=z.object({tenantSlug:z.string().regex(/^[a-z0-9-]{2,40}$/),...selection,date:z.string().regex(/^\d{4}-\d{2}-\d{2}$/)}).refine(validSelection);
Deno.serve(async req=>{
 if(req.method==="OPTIONS")return new Response(null,{status:204,headers:cors});
 if(req.method!=="POST")return reply({error:"Method not allowed"},405);
 const parsed=schema.safeParse(await req.json().catch(()=>null));
 if(!parsed.success)return reply({error:"Выберите от 1 до 20 разных услуг."},400);
 const input=parsed.data,slugs=selectedSlugs(input);
 const db=createClient(Deno.env.get("SUPABASE_URL")!,Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);
 if(!await rate(db,req,"availability",input.tenantSlug,90))return reply({error:"Слишком много запросов. Попробуйте позже."},429);
 const {data:tenant,error:te}=await db.from("tenants").select("id,config").eq("slug",input.tenantSlug).eq("is_active",true).maybeSingle();
 if(te)return reply({error:"Не удалось загрузить студию."},500);
 if(!tenant)return reply({error:"Студия не найдена."},404);
 const {data:rows,error:se}=await db.from("services").select("id,slug,name,price,price_mode,duration_minutes").eq("tenant_id",tenant.id).eq("active",true).in("slug",slugs);
 if(se)return reply({error:"Не удалось загрузить услуги."},500);
 const total=summarize(rows||[],slugs);
 if(!total)return reply({error:"Одна из услуг недоступна или набор услуг слишком большой."},404);
 const timezone=tenant.config?.timezone||"Europe/Moscow";
 if(!zones.includes(timezone))return reply({error:"Часовой пояс студии должен быть выбран из часовых поясов России."},400);
 const day=new Date(input.date+"T12:00:00Z");
 if(!Number.isFinite(day.getTime())||day.toISOString().slice(0,10)!==input.date)return reply({error:"Некорректная дата."},400);
 const today=new Intl.DateTimeFormat("en-CA",{timeZone:timezone,year:"numeric",month:"2-digit",day:"2-digit"}).format(new Date());
 const empty=()=>reply({slots:[],timezone,durationMinutes:total.duration,totalPrice:total.price,priceMode:total.priceMode});
 if(input.date<today)return empty();
 const [{data:hours,error:he},{data:bays,error:be}]=await Promise.all([
  db.from("tenant_hours").select("opens,closes,is_closed").eq("tenant_id",tenant.id).eq("weekday",day.getUTCDay()).maybeSingle(),
  db.from("bays").select("id").eq("tenant_id",tenant.id).eq("active",true)
 ]);
 if(he||be)return reply({error:"Не удалось загрузить расписание."},500);
 if(!hours||hours.is_closed||!hours.opens||!hours.closes||!bays?.length)return empty();
 const startOfDay=fromZonedTime(input.date+"T00:00:00",timezone);
 const endOfDay=fromZonedTime(input.date+"T23:59:59",timezone);
 const horizon=new Date(endOfDay.getTime()+total.duration*60000);
 const {data:bookings,error:bookError}=await db.from("bookings").select("bay_id,starts_at,occupied_until").eq("tenant_id",tenant.id).in("status",["confirmed","arrived","in_progress"]).lt("starts_at",horizon.toISOString()).gt("occupied_until",startOfDay.toISOString());
 if(bookError)return reply({error:"Не удалось проверить занятость боксов."},500);
 const [oh,om]=hours.opens.slice(0,5).split(":").map(Number),[ch,cm]=hours.closes.slice(0,5).split(":").map(Number);
 const open=oh*60+om,close=ch*60+cm,now=Date.now();
 const slots:{time:string;startsAt:string;endsAt:string;available:boolean}[]=[];
 for(let minute=open;minute<close;minute+=30){
  // Existing long-job policy: only a selection containing an inherently long service may cross closing time.
  if(!total.longService&&minute+total.duration>close)continue;
  const clock=String(Math.floor(minute/60)).padStart(2,"0")+":"+String(minute%60).padStart(2,"0");
  const startsAt=fromZonedTime(input.date+"T"+clock+":00",timezone);
  if(startsAt.getTime()<=now)continue;
  const endsAt=new Date(startsAt.getTime()+total.duration*60000);
  const available=bays.some(bay=>!(bookings||[]).some(b=>b.bay_id===bay.id&&new Date(b.starts_at).getTime()<endsAt.getTime()&&new Date(b.occupied_until).getTime()>startsAt.getTime()));
  slots.push({time:clock,startsAt:startsAt.toISOString(),endsAt:endsAt.toISOString(),available});
 }
 return reply({slots,timezone,durationMinutes:total.duration,totalPrice:total.price,priceMode:total.priceMode});
});
