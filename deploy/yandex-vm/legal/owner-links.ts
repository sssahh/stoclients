import { createClient } from "https://esm.sh/@supabase/supabase-js@2.57.4";

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
  "Cache-Control": "no-store",
  "Referrer-Policy": "no-referrer",
};
const reply = (data: unknown, status = 200) =>
  new Response(JSON.stringify(data), {status, headers: {...cors, "Content-Type": "application/json"}});
const badLink = () => reply({error: "Ссылка недействительна, уже использована или просрочена. Попросите администратора создать новую."}, 410);
const uuid = (x: unknown): x is string => typeof x === "string" && /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(x);
const purposes = ["invite", "password", "email"];
const isPurpose = (x: unknown) => typeof x === "string" && purposes.includes(x);
const normalEmail = (x: unknown) => typeof x === "string" ? x.trim().toLowerCase() : "";
const emailOK = (x: string) => x.length <= 254 && /^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(x);
const passwordOK = (x: unknown): x is string => typeof x === "string" && x.length >= 12 && new TextEncoder().encode(x).length <= 72;
const hex = (x: Uint8Array) => Array.from(x, b => b.toString(16).padStart(2, "0")).join("");
const hash = async (value: string) => hex(new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(value))));
const settings = {auth:{persistSession:false,autoRefreshToken:false,detectSessionInUrl:false}};

Deno.serve(async req => {
  if(req.method === "OPTIONS") return new Response(null,{status:204,headers:cors});
  if(req.method !== "POST") return reply({error:"Method not allowed"},405);
  try {
    const url = Deno.env.get("SUPABASE_URL")!, anon = Deno.env.get("SUPABASE_ANON_KEY")!, secret = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
    const admin = createClient(url, secret, settings);
    const freshClient = () => createClient(url, anon, settings);
    const body = await req.json().catch(() => null);
    if(!body || typeof body !== "object" || Array.isArray(body)) return reply({error:"Некорректный запрос"},400);
    const isSuper = async (id:string) => {
      const {data,error} = await admin.from("superadmins").select("user_id").eq("user_id",id).maybeSingle();
      if(error) throw Error("authorization check failed");
      return !!data;
    };
    const rate = async (scope:string, key:string, limit:number) => {
      const {data,error} = await admin.rpc("consume_booking_rate_limit",{p_key_hash:await hash("owner-links:"+scope+":"+key),p_limit:limit,p_window_seconds:60});
      return !error && data === true;
    };
    if(body.action === "issue"){
      const bearer = req.headers.get("authorization")?.match(/^Bearer\s+([^\s]+)$/i)?.[1];
      if(!bearer) return reply({error:"Необходим вход суперадминистратора"},401);
      const {data:{user},error} = await freshClient().auth.getUser(bearer);
      if(error || !user) return reply({error:"Необходим вход суперадминистратора"},401);
      if(!await isSuper(user.id)) return reply({error:"Нет прав суперадминистратора"},403);
      if(!await rate("issue",user.id,30)) return reply({error:"Слишком много запросов. Повторите позже."},429);
      if(!uuid(body.tenantId) || !isPurpose(body.purpose) ||
         (body.purpose !== "invite" && !uuid(body.ownerId)) ||
         (body.purpose === "invite" && body.ownerId != null)) return reply({error:"Неверные параметры ссылки"},400);
      const token = hex(crypto.getRandomValues(new Uint8Array(32)));
      const {data:expiresAt,error:issueError} = await admin.rpc("issue_owner_access_link",{
        p_hash:await hash(token),p_tenant_id:body.tenantId,p_target_user_id:body.purpose==="invite"?null:body.ownerId,p_issuer_id:user.id,p_purpose:body.purpose
      });
      if(issueError||!expiresAt) return reply({error:"Не удалось создать ссылку. Проверьте владельца и права доступа."},400);
      return reply({ok:true,path:"/owner-access#"+token,expiresAt,purpose:body.purpose});
    }
    if(body.action !== "inspect" && body.action !== "redeem") return reply({error:"Неизвестное действие"},400);
    if(typeof body.token !== "string" || !/^[0-9a-f]{64}$/.test(body.token)) return badLink();
    const ip = req.headers.get("x-forwarded-for")?.split(",")[0]?.trim() || "unknown";
    if(!await rate(body.action,ip,body.action==="inspect"?60:20)) return reply({error:"Слишком много запросов. Повторите позже."},429);
    const tokenHash = await hash(body.token);
    const {data:link,error:readError} = await admin.from("owner_access_links")
      .select("tenant_id,target_user_id,created_by,purpose,expires_at,used_at")
      .eq("token_hash",tokenHash).is("used_at",null).gt("expires_at",new Date().toISOString()).maybeSingle();
    if(readError) return reply({error:"Не удалось проверить ссылку."},503);
    if(!link || !await isSuper(link.created_by)) return badLink();
    const {data:tenant,error:tenantError} = await admin.from("tenants").select("id,slug,name").eq("id",link.tenant_id).maybeSingle();
    if(tenantError || !tenant) return badLink();
    if(link.purpose !== "invite"){
      const {data:member,error:memberError} = await admin.from("tenant_members").select("user_id").eq("tenant_id",link.tenant_id).eq("user_id",link.target_user_id).eq("role","owner").maybeSingle();
      if(memberError || !member || await isSuper(link.target_user_id)) return badLink();
    }
    if(body.action === "inspect") return reply({purpose:link.purpose,studio:tenant.name,slug:tenant.slug,expiresAt:link.expires_at});
    // Validate fields and, for existing-account or email-change flows, prove the current password BEFORE consuming the link.
    let platformVersion:string|undefined;
    if(link.purpose==="invite"){
      const p=await admin.from("legal_configurations").select("published,version").eq("scope","platform").maybeSingle();
      if(p.error)return reply({error:"Не удалось проверить документы платформы."},503);
      if(!p.data?.published||!p.data.version)return reply({error:"Регистрация временно недоступна: документы платформы ещё не опубликованы."},409);
      if(body.legalConsent?.accepted!==true||body.legalConsent?.version!==p.data.version)return reply({error:"Ознакомьтесь с актуальным отдельным согласием на обработку данных."},400);
      platformVersion=p.data.version;
    }
    const email = normalEmail(body.email);
    const password = body.password;
    let ownerId: string|undefined;
    let accountEmail = "";
    let priorSession: string|undefined;
    const existing = body.existing === true;
    if(link.purpose === "invite"){
      if(!emailOK(email) || (!existing && !passwordOK(password)) || (existing && (typeof password!=="string" || !password || password.length>256))) return reply({error:"Введите корректную почту и пароль. Новый пароль — от 12 символов, максимум 72 байта."},400);
      if(existing){
        const login = await freshClient().auth.signInWithPassword({email,password});
        if(login.error || !login.data.user || !login.data.session) return reply({error:"Не удалось войти в существующий аккаунт."},400);
        ownerId = login.data.user.id;
        await admin.auth.admin.signOut(login.data.session.access_token,"local").catch(()=>null);
        if(await isSuper(ownerId)) return reply({error:"Аккаунт суперадминистратора нельзя назначить владельцем через ссылку."},403);
      }
    }else{
      const current = await admin.auth.admin.getUserById(link.target_user_id);
      if(current.error || !current.data.user?.email) return badLink();
      accountEmail=current.data.user.email;
      if(link.purpose==="password"){
        if(!passwordOK(password)) return reply({error:"Новый пароль — от 12 символов, максимум 72 байта."},400);
      }else if(link.purpose==="email"){
        if(!emailOK(email) || email===normalEmail(accountEmail) || typeof password!=="string" || !password || password.length>256) return reply({error:"Введите новую почту и текущий пароль."},400);
        const login = await freshClient().auth.signInWithPassword({email:accountEmail,password});
        if(login.error || login.data.user?.id!==link.target_user_id || !login.data.session) return reply({error:"Неверный текущий пароль."},400);
        priorSession=login.data.session.access_token;
      }else return badLink();
    }
    const {data:claimed,error:claimError}=await admin.rpc("claim_owner_access_link",{p_hash:tokenHash,p_purpose:link.purpose});
    if(claimError || !Array.isArray(claimed) || claimed.length!==1){
      if(priorSession) await admin.auth.admin.signOut(priorSession,"local").catch(()=>null);
      return claimError?reply({error:"Не удалось использовать ссылку. Повторите позже."},503):badLink();
    }
    // Claimed before any privileged mutation. A failed operation requires a freshly issued link.
    if(link.purpose==="invite"){
      let newlyCreated=false;
      if(!ownerId){
        const created=await admin.auth.admin.createUser({email,password,email_confirm:true});
        if(created.error || !created.data.user) return reply({error:"Не удалось зарегистрировать аккаунт. Возможно, почта уже занята. Попросите новую ссылку и выберите вход в существующий аккаунт."},400);
        ownerId=created.data.user.id;
        newlyCreated=true;
      }
      const {error:consentError}=await admin.from("owner_legal_consents").insert({user_id:ownerId,version:platformVersion,purpose:"owner-account"});
      if(consentError){
        if(newlyCreated) await admin.auth.admin.deleteUser(ownerId).catch(()=>null);
        return reply({error:"Не удалось сохранить факт согласия. Попросите администратора создать новую ссылку."},500);
      }
      const {error:memberError}=await admin.from("tenant_members").upsert({tenant_id:tenant.id,user_id:ownerId,role:"owner"},{onConflict:"tenant_id,user_id"});
      if(memberError){
        if(newlyCreated) await admin.auth.admin.deleteUser(ownerId).catch(()=>null);
        return reply({error:"Не удалось привязать владельца. Попросите администратора создать новую ссылку."},500);
      }
      return reply({ok:true,ownerPath:"/admin/"+tenant.slug});
    }
    const attrs = link.purpose==="password"?{password}:{email,email_confirm:true};
    const updated=await admin.auth.admin.updateUserById(link.target_user_id,attrs);
    if(updated.error || !updated.data.user){
      if(priorSession) await admin.auth.admin.signOut(priorSession,"local").catch(()=>null);
      return reply({error:"Не удалось изменить данные аккаунта. Попросите администратора создать новую ссылку."},400);
    }
    // Revoke refresh sessions through the supported Auth API. Previously issued access JWTs can last until expiry.
    let sessionsRevoked=false;
    try {
    if(priorSession){
      const out=await admin.auth.admin.signOut(priorSession,"global");
      sessionsRevoked=!out.error;
    }
    if(!sessionsRevoked){
      const login=await freshClient().auth.signInWithPassword({email:link.purpose==="email"?email:accountEmail,password});
      if(!login.error && login.data.session && login.data.user?.id===link.target_user_id){
        const out=await admin.auth.admin.signOut(login.data.session.access_token,"global");
        sessionsRevoked=!out.error;
      }
    }
    }catch{sessionsRevoked=false;}
    return reply({ok:true,ownerPath:"/admin/"+tenant.slug,sessionsRevoked});
  }catch{
    return reply({error:"Не удалось обработать запрос. Попробуйте позже."},500);
  }
});
