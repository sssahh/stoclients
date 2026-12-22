import {useEffect,useState} from 'react';
import {useQuery,useQueryClient} from '@tanstack/react-query';
import type {SupabaseClient} from '@supabase/supabase-js';
import {Plus, X, Link as LinkIcon, UserCircle, ShieldCheck} from '@phosphor-icons/react';

export const staffPermissions=[
 ['bookings_view','Просмотр записей','Все записи и контактные данные клиентов своей студии.'],
 ['bookings_manage','Управление записями','Создание, принятие, завершение и отмена записей; фиксация оплаты при завершении.'],
 ['services','Услуги','Добавление, редактирование и отключение услуг, включая стоимость и длительность.'],
 ['schedule','График и боксы','Рабочие часы, добавление и включение/отключение боксов.'],
 ['photos','Фотографии','Логотип, главное фото и фотографии работ.'],
 ['finance','Финансы','Просмотр истории поступлений и возвратов, финансовых итогов.']
] as const;
export type StaffPermission=typeof staffPermissions[number][0];
export const staffPermissionName=(key:string)=>staffPermissions.find(x=>x[0]===key)?.[1]||key;
export async function staffRequest(client:SupabaseClient,body:Record<string,unknown>){
 const {data,error}=await client.functions.invoke('staff-access',{body});
 if(error||data?.error){
  let message=typeof data?.error==='string'?data.error:'Не удалось выполнить действие.';
  try{const response=await error?.context?.clone().json();if(typeof response?.error==='string')message=response.error}catch{}
  throw Error(message);
 }
 return data;
}
type Member={user_id:string;label:string;email:string|null;permissions:StaffPermission[];active:boolean;created_at:string};
type Invitation={id:string;label:string;permissions:StaffPermission[];expires_at:string;created_at:string};
type Listing={members:Member[];invites:Invitation[];platformReady:boolean};
type Draft={userId?:string;label:string;permissions:StaffPermission[];active:boolean};
const emptyDraft=():Draft=>({label:'',permissions:['bookings_view'],active:true});
function toggle(values:StaffPermission[],key:StaffPermission):StaffPermission[]{
 if(values.includes(key))return values.filter(p=>p!==key&&(key!=='bookings_view'||p!=='bookings_manage'));
 return Array.from(new Set<StaffPermission>(key==='bookings_manage'?[...values,key,'bookings_view']:[...values,key]));
}
function Permissions({values,onChange,disabled=false}:{values:StaffPermission[];onChange:(v:StaffPermission[])=>void;disabled?:boolean}){
 return <div className="staff-permissions">{staffPermissions.map(([key,title,description])=><label key={key} className="staff-permission"><input type="checkbox" checked={values.includes(key)} disabled={disabled} onChange={()=>onChange(toggle(values,key))}/><span><b>{title}</b><small>{description}</small></span></label>)}</div>
}
function PermissionTags({values}:{values:StaffPermission[]}){
 return <div className="staff-tags">{values.length?values.map(p=><span key={p}>{staffPermissionName(p)}</span>):<span>Без прав</span>}</div>
}
export function StaffManager({client,tenantId,actorId}:{client:SupabaseClient;tenantId:string;actorId:string}){
 const qc=useQueryClient();
 const queryKey=['studio-staff-list',tenantId,actorId];
 const query=useQuery<Listing>({queryKey,queryFn:()=>staffRequest(client,{action:'list',tenantId}),retry:false,refetchInterval:15000});
 const [draft,setDraft]=useState<Draft|null>(null),[reviewed,setReviewed]=useState(false),[busy,setBusy]=useState(false),[notice,setNotice]=useState(''),[link,setLink]=useState<{url:string;expiresAt:string}|null>(null);
 useEffect(()=>{setDraft(null);setLink(null);setReviewed(false)},[tenantId,actorId]);
 const refresh=async()=>{await qc.invalidateQueries({queryKey})};
 const begin=()=>{setDraft(emptyDraft());setReviewed(false);setLink(null);setNotice('')};
 async function save(e:React.FormEvent){
  e.preventDefault();if(!draft||busy)return;
  if(!draft.label.trim()||(!draft.userId&&(!draft.permissions.length||!reviewed)))return;
  setBusy(true);setNotice('');
  try{
   if(draft.userId){
    await staffRequest(client,{action:'update',tenantId,userId:draft.userId,label:draft.label,permissions:draft.permissions,active:draft.active});
    setNotice('Права сотрудника сохранены.');
   }else{
    const r=await staffRequest(client,{action:'issue',tenantId,label:draft.label,permissions:draft.permissions,reviewed});
    if(typeof r.path!=='string'||!/^\/staff-access#[a-f0-9]{64}$/.test(r.path))throw Error('Не удалось получить ссылку. Создайте новое приглашение.');
    setLink({url:location.origin+r.path,expiresAt:r.expiresAt});
    setNotice('Приглашение создано.');
   }
   setDraft(null);await refresh();
  }catch(e){setNotice(e instanceof Error?e.message:'Не удалось сохранить.')}finally{setBusy(false)}
 }
 async function changeStatus(m:Member){
  if(busy||!confirm(m.active?'Отключить доступ сотрудника к этой студии?':'Восстановить доступ сотрудника?'))return;
  setBusy(true);setNotice('');
  try{await staffRequest(client,{action:'update',tenantId,userId:m.user_id,label:m.label,permissions:m.permissions,active:!m.active});setNotice(m.active?'Доступ отключён.':'Доступ восстановлен.');await refresh()}catch(e){setNotice(String((e as Error).message))}finally{setBusy(false)}
 }
 async function revoke(i:Invitation){
  if(busy||!confirm('Отозвать это приглашение?'))return;
  setBusy(true);setNotice('');
  try{await staffRequest(client,{action:'revoke',tenantId,inviteId:i.id});setLink(null);setNotice('Приглашение отозвано.');await refresh()}catch(e){setNotice(String((e as Error).message))}finally{setBusy(false)}
 }
 return <div className="staff-section">
  <div className="panel staff-intro"><div><h2>Команда студии</h2><p className="muted">Пригласите сотрудника по ссылке. Он зарегистрирует свой аккаунт сам; пароль не передаётся владельцу.</p></div><button className="primary compact" disabled={busy||query.isLoading||query.isError||!query.data?.platformReady} onClick={begin}><Plus/> Пригласить сотрудника</button></div>
  {!query.isLoading&&!query.isError&&!query.data?.platformReady&&<div className="notice">Регистрация доступна после публикации документов STOCLIENTS.</div>}
  {notice&&<div className="notice" role="status">{notice}</div>}
  {link&&<section className="panel stack staff-link-result"><div className="panel-head"><h2><LinkIcon/> Ссылка приглашения</h2><button className="icon-button" aria-label="Закрыть" onClick={()=>setLink(null)}><X/></button></div><input readOnly value={link.url} aria-label="Одноразовая ссылка" onFocus={e=>e.target.select()}/><button className="primary compact" onClick={async()=>{try{await navigator.clipboard.writeText(link.url);setNotice('Ссылка скопирована.')}catch{setNotice('Выделите ссылку и скопируйте вручную.')}}}>Скопировать ссылку</button><small>Действует до {new Date(link.expiresAt).toLocaleString('ru-RU')}, один раз. Передайте только нужному сотруднику. После закрытия ссылка не показывается повторно.</small></section>}
  {query.isLoading?<p>Загружаем сотрудников…</p>:query.isError?<div className="panel stack"><p className="error">{(query.error as Error).message}</p><button className="secondary" onClick={()=>query.refetch()}>Повторить</button></div>:<>
   <section className="panel stack"><div className="panel-head"><h2>Сотрудники</h2><span className="muted">{query.data?.members.length||0}</span></div>
    {!query.data?.members.length&&<p className="muted">Пока нет сотрудников. Создайте первое приглашение.</p>}
    {query.data?.members.map(m=><article className="staff-card" key={m.user_id}><div className="staff-card-main"><UserCircle size={30}/><div><b>{m.label}</b><small>{m.email||'Почта недоступна'}</small></div><span className={'status '+(m.active?'completed':'cancelled')}>{m.active?'Активен':'Отключён'}</span></div><PermissionTags values={m.permissions}/><div className="row-actions"><button className="secondary compact" disabled={busy} onClick={()=>{setReviewed(false);setDraft({userId:m.user_id,label:m.label,permissions:m.permissions,active:m.active})}}>Изменить права</button><button className={'text-button '+(m.active?'danger-text':'')} disabled={busy} onClick={()=>changeStatus(m)}>{m.active?'Отключить':'Включить'}</button></div></article>)}
   </section>
   {!!query.data?.invites.length&&<section className="panel stack"><h2>Ожидают регистрации</h2>{query.data.invites.map(i=><article className="staff-card" key={i.id}><div className="staff-card-main"><ShieldCheck size={26}/><div><b>{i.label}</b><small>До {new Date(i.expires_at).toLocaleString('ru-RU')}</small></div><span className="status confirmed">Приглашение</span></div><PermissionTags values={i.permissions}/><button className="text-button danger-text" disabled={busy} onClick={()=>revoke(i)}>Отозвать ссылку</button></article>)}</section>}
  </>}
  {draft&&<div className="modal-backdrop"><form className="modal stack staff-modal" onSubmit={save}><button type="button" className="modal-close" aria-label="Закрыть" disabled={busy} onClick={()=>setDraft(null)}><X/></button><h2>{draft.userId?'Права сотрудника':'Новое приглашение'}</h2><label>Имя или подпись сотрудника<input required maxLength={100} value={draft.label} onChange={e=>setDraft({...draft,label:e.target.value})} placeholder="Например, Мастер Алексей"/></label><h3>Разрешённые действия</h3><Permissions values={draft.permissions} onChange={permissions=>setDraft({...draft,permissions})} disabled={busy}/>
   {!draft.userId&&<label className="legal-check"><input type="checkbox" checked={reviewed} onChange={e=>setReviewed(e.target.checked)}/><span>Проверено, что документы STOCLIENTS охватывают учётные записи сотрудников; сотрудник уполномочен работать с указанными данными.</span></label>}
   {draft.userId&&<label className="check-label"><input type="checkbox" checked={draft.active} onChange={e=>setDraft({...draft,active:e.target.checked})}/> Доступ активен</label>}
   {notice&&<p className="error" role="alert">{notice}</p>}
   <button className="primary" disabled={busy||!draft.label.trim()||(!draft.userId&&(!reviewed||!draft.permissions.length))}>{busy?'Сохраняем…':draft.userId?'Сохранить права':'Создать ссылку'}</button>
  </form></div>}
 </div>
}
