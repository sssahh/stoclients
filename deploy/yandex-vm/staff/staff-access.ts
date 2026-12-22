import {createClient} from "https://esm.sh/@supabase/supabase-js@2.57.4";
import {z} from "https://esm.sh/zod@3.24.2";

const settings={auth:{persistSession:false,autoRefreshToken:false,detectSessionInUrl:false}};
const cors={"Access-Control-Allow-Origin":"*","Access-Control-Allow-Headers":"authorization, x-client-info, apikey, content-type","Access-Control-Allow-Methods":"POST, OPTIONS","Cache-Control":"no-store","Referrer-Policy":"no-referrer"};
const reply=(body:unknown,status=200)=>Response.json(body,{status,headers:cors});
const badInvite=()=>reply({error:"Приглашение недействительно, отозвано, использовано или просрочено. Попросите владельца создать новое."},410);
const uuid=z.string().uuid();
const permission=z.enum(["bookings_view","bookings_manage","services","schedule","photos","finance"]);
const perms=z.array(permission).max(6).transform(p=>Array.from(new Set(p.includes("bookings_manage")?[...p,"bookings_view" as const]:p)));
const label=z.string().trim().min(1).max(100);
const token=z.string().regex(/^[a-f0-9]{64}$/);
const hex=(bytes:Uint8Array)=>Array.from(bytes,b=>b.toString(16).padStart(2,"0")).join("");
const hash=async(s:string)=>hex(new Uint8Array(await crypto.subtle.digest("SHA-256",new TextEncoder().encode(s))));
const base=z.object({tenantId:uuid});
const time=z.string().regex(/^([01][0-9]|2[0-3]):[0-5][0-9]$/);
const day=z.object({weekday:z.number().int().min(0).max(6),open:z.union([time,z.literal(""),z.null()]),close:z.union([time,z.literal(""),z.null()]),closed:z.boolean()}).strict();
const imageValue=z.string().max(2048).nullable();
const photoPatch=z.object({logo:imageValue.optional(),heroImage:imageValue.optional(),workPhotos:z.array(z.object({id:z.string().min(1).max(120),src:z.string().max(2048),caption:z.string().max(300)}).strict()).max(50).optional()}).strict();
const actions=z.discriminatedUnion("action",[
 base.extend({action:z.literal("list")}),
 base.extend({action:z.literal("issue"),label,permissions:perms,reviewed:z.literal(true)}),
 base.extend({action:z.literal("update"),userId:uuid,label,permissions:perms,active:z.boolean()}),
 base.extend({action:z.literal("revoke"),inviteId:uuid}),
 base.extend({action:z.literal("bookings"),from:z.string().datetime().optional(),to:z.string().datetime().optional()}),
 base.extend({action:z.literal("booking"),bookingId:uuid,operation:z.enum(["accept","cancel","complete"]),accepted:z.boolean().optional(),amount:z.number().finite().min(0).max(99999999.99).optional()}),
 base.extend({action:z.literal("schedule"),hours:z.array(day).length(7)}),
 base.extend({action:z.literal("photos"),patch:photoPatch}),
]);
const enroll=z.object({token,email:z.string().trim().email().max(254),password:z.string().min(1).max(256),existing:z.boolean(),legalConsent:z.object({version:token,accepted:z.literal(true)})});
const priv=(e:any)=>e?.code==="42501";
Deno.serve(async req=>{
 if(req.method==="OPTIONS")return new Response(null,{status:204,headers:cors});
 if(req.method!=="POST")return reply({error:"Method not allowed"},405);
 try{
  const supabaseUrl=Deno.env.get("SUPABASE_URL")!,secret=Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!,anon=Deno.env.get("SUPABASE_ANON_KEY")!;
  const admin=createClient(supabaseUrl,secret,settings),fresh=()=>createClient(supabaseUrl,anon,settings);
  const input=await req.json().catch(()=>null);
  if(!input||typeof input!=="object"||Array.isArray(input))return reply({error:"Некорректный запрос."},400);
  const rate=async(scope:string,key:string,limit:number)=>{
   const {data,error}=await admin.rpc("consume_booking_rate_limit",{p_key_hash:await hash("staff-access:"+scope+":"+key),p_limit:limit,p_window_seconds:60});
   return !error&&data===true;
  };
  const requireOwner=async(tid:string,uid:string)=>{
   const result=await admin.from("tenant_members").select("user_id").eq("tenant_id",tid).eq("user_id",uid).eq("role","owner").maybeSingle();
   if(result.error)throw Error("membership unavailable");return !!result.data;
  };
  const platform=async()=>{
   const r=await admin.from("legal_configurations").select("published,version").eq("scope","platform").maybeSingle();
   if(r.error)throw Error("legal unavailable");return r.data?.published?r.data.version:null;
  };
  if(input.action==="inspect"||input.action==="redeem"){
   if(!token.safeParse(input.token).success)return badInvite();
   const ip=req.headers.get("x-forwarded-for")?.split(",")[0]?.trim()||"unknown";
   if(!await rate(input.action,ip,input.action==="inspect"?60:15))return reply({error:"Слишком много запросов. Повторите позже."},429);
   const digest=await hash(input.token);
   const r=await admin.from("studio_staff_invites").select("tenant_id,created_by,label,permissions,expires_at").eq("token_hash",digest).is("used_at",null).is("revoked_at",null).gt("expires_at",new Date().toISOString()).maybeSingle();
   if(r.error)return reply({error:"Не удалось проверить приглашение."},503);
   if(!r.data||!await requireOwner(r.data.tenant_id,r.data.created_by))return badInvite();
   const link=r.data;
   const t=await admin.from("tenants").select("id,slug,name").eq("id",link.tenant_id).eq("is_active",true).maybeSingle();
   if(t.error)return reply({error:"Не удалось проверить студию."},503);
   if(!t.data)return badInvite();
   if(input.action==="inspect")return reply({studio:t.data.name,slug:t.data.slug,label:link.label,permissions:link.permissions,expiresAt:link.expires_at});
   const parsed=enroll.safeParse(input);
   if(!parsed.success)return reply({error:"Проверьте почту, пароль и согласие."},400);
   const v=parsed.data;
   if(!v.existing&&(v.password.length<8||new TextEncoder().encode(v.password).length>72))return reply({error:"Пароль должен содержать не менее 8 символов и не более 72 байт."},400);
   const version=await platform();
   if(!version||version!==v.legalConsent.version)return reply({error:"Ознакомьтесь с актуальным согласием на обработку данных. Если документы не опубликованы, обратитесь к владельцу."},409);
   let userId:string,created=false;
   const email=v.email.toLowerCase();
   if(v.existing){
    const login=await fresh().auth.signInWithPassword({email,password:v.password});
    if(login.error||!login.data.user||!login.data.session)return reply({error:"Не удалось войти в существующий аккаунт."},400);
    userId=login.data.user.id;
    await admin.auth.admin.signOut(login.data.session.access_token,"local").catch(()=>null);
   }else{
    const registration=await admin.auth.admin.createUser({email,password:v.password,email_confirm:true});
    if(registration.error||!registration.data.user)return reply({error:"Не удалось создать аккаунт. Если почта уже зарегистрирована, выберите существующий аккаунт."},400);
    userId=registration.data.user.id;created=true;
   }
   const claimed=await admin.rpc("staff_claim",{p_hash:digest,p_user:userId,p_version:version});
   if(claimed.error||!claimed.data){
    if(created)await admin.auth.admin.deleteUser(userId).catch(()=>null);
    return reply({error:"Не удалось принять приглашение. Возможно, аккаунт уже привязан к этой студии или ссылка недействительна."},409);
   }
   return reply({ok:true,path:"/admin/"+t.data.slug});
  }
  const parsed=actions.safeParse(input);
  if(!parsed.success)return reply({error:"Проверьте параметры запроса."},400);
  const action=parsed.data;
  const bearer=req.headers.get("authorization")?.match(/^Bearer\s+([^\s]+)$/i)?.[1];
  if(!bearer)return reply({error:"Войдите в кабинет."},401);
  const {data:{user},error:ae}=await fresh().auth.getUser(bearer);
  if(ae||!user)return reply({error:"Войдите в кабинет."},401);
  if(!await rate(action.action,user.id,["list","bookings"].includes(action.action)?60:30))return reply({error:"Слишком много запросов. Повторите позже."},429);
  const ctx={p_tenant:action.tenantId,p_actor:user.id};
  const ownerActions=["list","issue","update","revoke"];
  if(ownerActions.includes(action.action)&&!await requireOwner(action.tenantId,user.id))return reply({error:"Только владелец студии может управлять сотрудниками."},403);
  if(action.action==="list"){
   const [members,invites]=await Promise.all([
    admin.from("studio_staff").select("user_id,label,permissions,active,created_at").eq("tenant_id",action.tenantId).order("created_at"),
    admin.from("studio_staff_invites").select("id,label,permissions,created_at,expires_at").eq("tenant_id",action.tenantId).is("used_at",null).is("revoked_at",null).gt("expires_at",new Date().toISOString()).order("created_at",{ascending:false})
   ]);
   if(members.error||invites.error)return reply({error:"Не удалось загрузить сотрудников."},503);
   const out:any[]=[];
   for(let i=0;i<(members.data||[]).length;i+=10){
    await Promise.all((members.data||[]).slice(i,i+10).map(async m=>{
     const lookup=await admin.auth.admin.getUserById(m.user_id);
     out.push({...m,email:lookup.error?null:lookup.data.user?.email||null});
    }));
   }
   return reply({members:out.sort((a,b)=>a.created_at.localeCompare(b.created_at)),invites:invites.data||[],platformReady:!!await platform()});
  }
  if(action.action==="issue"){
   if(!action.permissions.length)return reply({error:"Выберите хотя бы одно право."},400);
   if(!await platform())return reply({error:"Сначала администратор должен опубликовать документы STOCLIENTS."},409);
   const raw=hex(crypto.getRandomValues(new Uint8Array(32)));
   const r=await admin.rpc("staff_issue",{...ctx,p_hash:await hash(raw),p_label:action.label,p_permissions:action.permissions});
   if(r.error||!r.data)return reply({error:priv(r.error)?"Нет доступа.":"Не удалось создать ссылку. Проверьте состояние студии и количество приглашений."},priv(r.error)?403:400);
   return reply({ok:true,path:"/staff-access#"+raw,expiresAt:r.data});
  }
  if(action.action==="bookings"){
   const r=await admin.rpc("staff_read_bookings",{...ctx,p_from:action.from??null,p_to:action.to??null});
   if(r.error)return reply({error:priv(r.error)?"Нет прав для просмотра записей.":"Не удалось загрузить записи."},priv(r.error)?403:400);
   return reply({bookings:r.data||[]});
  }
  let result:any;
  switch(action.action){
   case "update":
    result=await admin.rpc("staff_update",{...ctx,p_user:action.userId,p_label:action.label,p_permissions:action.permissions,p_active:action.active});break;
   case "revoke":
    result=await admin.rpc("staff_revoke_invite",{...ctx,p_id:action.inviteId});break;
   case "booking":
    result=await admin.rpc("staff_booking_action",{...ctx,p_booking:action.bookingId,p_action:action.operation,p_accepted:action.accepted??null,p_amount:action.amount??null});break;
   case "schedule":
    result=await admin.rpc("staff_save_schedule",{...ctx,p_hours:action.hours});break;
   case "photos":{
    // Only selected photo fields are mutable; accept upload URLs from the own tenant path,
    // or an unchanged existing image (e.g. migrated through an earlier release).
    const {data:t,error:te}=await admin.from("tenants").select("config").eq("id",action.tenantId).maybeSingle();
    if(te||!t)return reply({error:"Не удалось загрузить студию."},400);
    const old=t.config||{};
    const oldWork=Array.isArray(old.workPhotos)?old.workPhotos:[];
    const current=new Set([old.logo,old.heroImage,...oldWork.map((x:any)=>x.src)].filter(Boolean));
    const validMedia=(v:unknown)=>{
     if(v===null||v===""||current.has(v))return true;
     if(typeof v!=="string")return false;
     try{
      const u=new URL(v,"https://invalid.local"),prefix="/storage/v1/object/public/studio-media/"+action.tenantId+"/";
      // Persist only same-origin path for new files, not user-supplied external origins.
      return v.startsWith(prefix)&&u.pathname.startsWith(prefix)&&!u.search&&!u.hash&&/^[a-zA-Z0-9._-]+$/.test(u.pathname.slice(prefix.length));
     }catch{return false;}
    };
    const patch=action.patch;
    if((patch.logo!==undefined&&!validMedia(patch.logo))||(patch.heroImage!==undefined&&!validMedia(patch.heroImage))||(patch.workPhotos?.some(x=>!validMedia(x.src))))return reply({error:"Выберите фотографии из хранилища этой студии."},400);
    result=await admin.rpc("staff_save_photos",{...ctx,p_patch:patch});break;
   }
   default:return reply({error:"Неизвестное действие."},400);
  }
  if(result?.error)return reply({error:priv(result.error)?"Нет прав для этого действия.":"Не удалось сохранить изменения. Обновите страницу и проверьте данные."},priv(result.error)?403:400);
  return reply({ok:true});
 }catch{return reply({error:"Не удалось обработать запрос. Попробуйте позже."},500);}
});
