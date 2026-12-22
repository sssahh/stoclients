import {createClient} from "https://esm.sh/@supabase/supabase-js@2.57.4";
import {z} from "https://esm.sh/zod@3.24.2";
import {blankLegalTexts,buildStudioLegal,studioLegalIssues,sharedStudioIssues} from "./studio-legal.ts";
const cors={"Access-Control-Allow-Origin":"*","Access-Control-Allow-Headers":"authorization, x-client-info, apikey, content-type","Access-Control-Allow-Methods":"POST, OPTIONS","Cache-Control":"no-store"};
const reply=(body:unknown,status=200)=>Response.json(body,{status,headers:cors});
const settings={auth:{persistSession:false,autoRefreshToken:false,detectSessionInUrl:false}};
const studioTemplate=z.object({
 mode:z.enum(["automatic","manual"]),retentionMode:z.enum(["afterBooking","whileStudioActive"]).optional(),retentionDays:z.string().trim().max(5),storage:z.string().trim().max(1200),
 recipients:z.enum(["unconfirmed","none","other"]),recipientDetails:z.string().trim().max(1500),
 crossBorder:z.enum(["unconfirmed","none","other"]),crossBorderDetails:z.string().trim().max(1200),
 security:z.string().trim().max(1500),bookingRules:z.string().trim().max(2000),
});
const sharedValues=z.object({retentionMode:z.enum(["afterBooking","whileStudioActive"]),retentionDays:z.string().trim().max(5),storage:z.string().trim().max(1200),security:z.string().trim().max(1500)});
const fields=z.object({
 entityType:z.enum(["ip","company","self-employed"]),
 name:z.string().trim().max(250),inn:z.string().trim().max(12),registration:z.string().trim().max(15),
 address:z.string().trim().max(400),email:z.string().trim().max(254),phone:z.string().trim().max(40),
 policy:z.string().trim().max(12000),consent:z.string().trim().max(10000),terms:z.string().trim().max(10000),
 studioTemplate:studioTemplate.optional(),
});
const slugOK=(x:unknown):x is string=>typeof x==="string"&&/^[a-z0-9-]{2,40}$/.test(x);
const digest=async(value:string)=>Array.from(new Uint8Array(await crypto.subtle.digest("SHA-256",new TextEncoder().encode(value))),b=>b.toString(16).padStart(2,"0")).join("");
function incomplete(d:z.infer<typeof fields>,platform:boolean){
 if(platform&&d.entityType!=="ip")return "Поставщик платформы должен быть указан как ИП.";
 if(d.name.length<4||d.address.length<5||!/^\S+@\S+\.\S+$/.test(d.email)||d.phone.length<6)return "Заполните наименование, официальный адрес для связи, почту и телефон.";
 if(d.entityType==="company"? !/^\d{10}$/.test(d.inn)||!/^\d{13}$/.test(d.registration): !/^\d{12}$/.test(d.inn)||(d.entityType==="ip"?!/^\d{15}$/.test(d.registration):!!d.registration&&!/^\d{15}$/.test(d.registration)))return "Проверьте ИНН и регистрационный номер.";
 for(const text of [d.policy,d.consent,d.terms]){
   if(text.length<80||/\[[^\]\n]+\]|\{\{[^}]+\}\}|TODO|ЗАПОЛНИТЬ/iu.test(text))return "Заполните и проверьте все три отдельных документа; в черновиках остались незаполненные поля.";
 }
 return "";
}
// Structured drafting answers remain owner-only. Public endpoints return just the legal text and identity.
const publicDocument=(document:any)=>{const {studioTemplate:_,...visible}=document||{};return visible};
const publicRow=(r:any)=>r?.published&&r.version?{document:publicDocument(r.document),version:r.version,publishedAt:r.updated_at}:null;
Deno.serve(async req=>{
 if(req.method==="OPTIONS")return new Response(null,{status:204,headers:cors});
 if(req.method!=="POST")return reply({error:"Method not allowed"},405);
 try{
 const body=await req.json().catch(()=>null);
 if(!body||typeof body!=="object")return reply({error:"Некорректный запрос."},400);
 const url=Deno.env.get("SUPABASE_URL")!,secret=Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!,anon=Deno.env.get("SUPABASE_ANON_KEY")!;
 const db=createClient(url,secret,settings);
 const {data:platform,error:pe}=await db.from("legal_configurations").select("*").eq("scope","platform").maybeSingle();
 if(pe)return reply({error:"Не удалось загрузить документы."},503);
 let tenant:any=null,studio:any=null;
 if(body.tenantSlug!==undefined){
  if(!slugOK(body.tenantSlug))return reply({error:"Неверная студия."},400);
  const t=await db.from("tenants").select("id,slug,is_active").eq("slug",body.tenantSlug).maybeSingle();
  if(t.error)return reply({error:"Не удалось загрузить студию."},503);
  if(!t.data)return reply({error:"Студия не найдена."},404);
  tenant=t.data;
  const r=await db.from("legal_configurations").select("*").eq("scope",tenant.id).maybeSingle();
  if(r.error)return reply({error:"Не удалось загрузить документы."},503);
  studio=r.data;
 }
 const currentPlatform=publicRow(platform);
 const currentStudio=studio?.published&&studio.platform_version===currentPlatform?.version?publicRow(studio):null;
 if(body.action==="public"){
  // Preserve access to the last published policy even when a new draft disables booking.
  const archived=async(scope:string)=>{
    const {data,error}=await db.from("legal_document_versions").select("version,document,published_at").eq("scope",scope).order("published_at",{ascending:false}).limit(1).maybeSingle();
    if(error)throw Error("legal archive unavailable");
    return data?{version:data.version,document:publicDocument(data.document),publishedAt:data.published_at}:null;
  };
  return reply({platform:currentPlatform||await archived("platform"),studio:tenant?(currentStudio||await archived(tenant.id)):null,platformReady:!!currentPlatform,ready:!!(tenant?.is_active&&currentStudio&&currentPlatform)});
 }
 const bearer=req.headers.get("authorization")?.match(/^Bearer\s+([^\s]+)$/i)?.[1];
 if(!bearer)return reply({error:"Войдите в аккаунт."},401);
 const {data:{user},error:authError}=await createClient(url,anon,settings).auth.getUser(bearer);
 if(authError||!user)return reply({error:"Войдите в аккаунт."},401);
 if(tenant){
  const m=await db.from("tenant_members").select("user_id").eq("tenant_id",tenant.id).eq("user_id",user.id).eq("role","owner").maybeSingle();
  if(m.error||!m.data)return reply({error:"Только владелец этой студии может изменять её документы."},403);
 }else{
  const a=await db.from("superadmins").select("user_id").eq("user_id",user.id).maybeSingle();
  if(a.error||!a.data)return reply({error:"Нет прав суперадминистратора."},403);
 }
 const scope=tenant?.id||"platform",row=tenant?studio:platform;
 const defaults=platform?.studio_defaults;
 if(body.action==="get")return reply({studioDefaults:!tenant?defaults||null:defaults?.platformVersion===currentPlatform?.version&&currentPlatform?defaults:null,configuration:row?{document:row.document,published:!!(tenant?currentStudio:currentPlatform),version:row.version}:null,platform:currentPlatform});
 if(body.action==="save-studio-defaults"){
   if(tenant)return reply({error:"Только суперадминистратор может изменять общие сведения."},403);
   if(!currentPlatform||body.platformVersion!==currentPlatform.version)return reply({error:"Сначала опубликуйте актуальные документы STOCLIENTS и обновите страницу."},409);
   const parsed=sharedValues.safeParse(body.defaults);
   if(!parsed.success||body.reviewed!==true||sharedStudioIssues(parsed.data).length)return reply({error:"Проверьте и подтвердите все общие сведения."},400);
   const value={...parsed.data,platformVersion:currentPlatform.version};
   const {data,error}=await db.from("legal_configurations").update({studio_defaults:value}).eq("scope","platform").eq("version",currentPlatform.version).eq("published",true).select("scope").maybeSingle();
   if(error)return reply({error:"Не удалось сохранить общие сведения."},500);
   if(!data)return reply({error:"Документы STOCLIENTS изменились, обновите страницу."},409);
   return reply({ok:true});
 }
 if(body.action!=="save")return reply({error:"Неизвестное действие."},400);
 const parsed=fields.safeParse(body.document);
 if(!parsed.success||typeof body.publish!=="boolean")return reply({error:"Проверьте заполнение полей и размер документов."},400);
 let document=parsed.data;const publish=body.publish===true;
 if(!tenant&&document.studioTemplate)return reply({error:"Параметры автозаполнения доступны только студиям."},400);
 if(tenant&&document.studioTemplate?.mode==="automatic"){
   const issues=studioLegalIssues(document,document.studioTemplate,currentPlatform?.document);
   const generated=buildStudioLegal(document,document.studioTemplate,currentPlatform?.document);
   if(publish){
    if(issues.length||!generated)return reply({error:"Для автозаполнения не хватает сведений: "+issues.join("; ")},400);
    if(body.templatePlatformVersion!==currentPlatform?.version)return reply({error:"Реквизиты STOCLIENTS обновились. Обновите страницу и заново проверьте документы."},409);
    if(document.policy!==generated.policy||document.consent!==generated.consent||document.terms!==generated.terms)return reply({error:"Тексты изменились. Обновите черновики и подтвердите их ещё раз."},409);
   }
   document={...document,...(generated||blankLegalTexts)};
 }
 let version:string|null=null,platformVersion:string|null=null;
 if(publish){
   const validation=incomplete(document,!tenant);
   if(validation)return reply({error:validation},400);
   if(body.reviewed!==true)return reply({error:"Подтвердите проверку документов и фактических условий обработки."},400);
   if(tenant&&!currentPlatform)return reply({error:"Администратор сначала должен опубликовать документы ИП STOCLIENTS."},409);
   platformVersion=tenant?currentPlatform.version:null;
   version=await digest(JSON.stringify({scope,document,platformVersion}));
   const {error}=await db.from("legal_document_versions").upsert({version,scope,tenant_id:tenant?.id||null,document,platform_version:platformVersion},{onConflict:"version",ignoreDuplicates:true});
   if(error)return reply({error:"Не удалось сохранить версию документов."},500);
 }
 const {error}=await db.from("legal_configurations").upsert({scope,tenant_id:tenant?.id||null,document,published:publish,version,platform_version:platformVersion,updated_by:user.id,updated_at:new Date().toISOString()},{onConflict:"scope"});
 if(error)return reply({error:"Не удалось сохранить документы."},500);
 return reply({ok:true,published:publish,version});
 }catch{return reply({error:"Не удалось обработать запрос."},500)}
});
