import { createClient } from "https://esm.sh/@supabase/supabase-js@2.57.4";
const cors={"Access-Control-Allow-Origin":"*","Access-Control-Allow-Headers":"authorization, x-client-info, apikey, content-type","Access-Control-Allow-Methods":"POST, OPTIONS"};
const reply=(body:unknown,status=200)=>new Response(JSON.stringify(body),{status,headers:{...cors,"Content-Type":"application/json","Cache-Control":"no-store"}});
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
   const ownerRows=await Promise.all((owners||[]).map(async(m:any)=>{const {data,error}=await admin.auth.admin.getUserById(m.user_id);return {id:m.user_id,email:error?null:data.user?.email||null}}));
   return {...t,bookings_count:bookings||0,services_count:services||0,owners_count:ownerRows.length,owners:ownerRows,owner_emails:ownerRows.map(x=>x.email).filter(Boolean),owner_email_error:!!ownersError||ownerRows.some(x=>x.email===null)};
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
 if(body.action==="create"){
  const c=body.config||{};
  const slug=String(c.slug||"").trim(),name=String(c.name||"").trim(); const timezone=String(c.timezone||"Europe/Moscow"); if(!["Europe/Kaliningrad","Europe/Moscow","Europe/Samara","Asia/Yekaterinburg","Asia/Omsk","Asia/Novosibirsk","Asia/Krasnoyarsk","Asia/Irkutsk","Asia/Chita","Asia/Yakutsk","Asia/Vladivostok","Asia/Magadan","Asia/Sakhalin","Asia/Srednekolymsk","Asia/Kamchatka","Asia/Anadyr"].includes(timezone))return reply({error:"Выберите российский часовой пояс."},400);
  if(!/^[a-z0-9-]{2,40}$/.test(slug))return reply({error:"Адрес должен содержать 2–40 символов a-z, 0-9 и дефис"},400);
  if(!name)return reply({error:"Укажите название студии"},400);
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
  return reply({ok:true,studio:tenant,publicPath:"/s/"+slug+"/",ownerPath:"/admin/"+slug});
 }
 return reply({error:"Неизвестное действие"},400);
});
