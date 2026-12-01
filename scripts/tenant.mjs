import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { createClient } from '@supabase/supabase-js';
const root=path.resolve(path.dirname(fileURLToPath(import.meta.url)),'..');
const args=process.argv.slice(2);
const command=args[0],slug=args[1],displayName=args.slice(2).join(' ');
const fail=(m)=>{console.error('✖ '+m);process.exit(1)};
function env(){const out={...process.env};const file=path.join(root,'.env.local');if(fs.existsSync(file)){for(const line of fs.readFileSync(file,'utf8').split(/\r?\n/)){const m=line.match(/^\s*([A-Z0-9_]+)\s*=\s*(.*)\s*$/);if(m&&!out[m[1]])out[m[1]]=m[2].replace(/^['"]|['"]$/g,'')}}return out}
function readConfig(s){const file=path.join(root,'tenants',s,'config.json');if(!fs.existsSync(file))fail('Не найден '+file);return JSON.parse(fs.readFileSync(file,'utf8'))}
function validate(c){if(!/^[a-z0-9-]{2,40}$/.test(c.slug||''))fail('slug: только a-z, 0-9 и дефис, длина 2–40');if(!c.name?.trim())fail('Укажите name');if(!/^[A-Za-z_]+\/[A-Za-z_]+$/.test(c.timezone||''))fail('Укажите часовой пояс IANA, например Europe/Berlin');if(!Array.isArray(c.hours)||c.hours.length!==7)fail('Нужно ровно 7 дней графика');if(!Array.isArray(c.services)||!c.services.length)fail('Добавьте хотя бы одну услугу');for(const s of c.services){if(!/^[a-z0-9-]{2,40}$/.test(s.slug))fail('Некорректный slug услуги: '+s.slug);if(!(Number(s.price)>=0&&Number(s.duration_minutes)>0&&Number(s.prep_minutes)>=0))fail('Проверьте цену, длительность и подготовку: '+s.name)}if(!Array.isArray(c.bays)||!c.bays.length)fail('Добавьте хотя бы один бокс');console.log('✓ Настройки корректны: '+c.name+' ('+c.slug+')')}
async function publish(c){const e=env(),url=e.SUPABASE_URL||e.VITE_SUPABASE_URL,secret=e.SUPABASE_SERVICE_ROLE_KEY||e.SUPABASE_SECRET_KEY;if(!url||!secret)fail('Для публикации задай SUPABASE_URL и SUPABASE_SERVICE_ROLE_KEY в .env.local. Никогда не добавляй этот ключ в VITE_ переменные.');const supabase=createClient(url,secret,{auth:{persistSession:false}});const {data:tenant,error}=await supabase.from('tenants').upsert({slug:c.slug,name:c.name,config:c},{onConflict:'slug'}).select('id').single();if(error)fail(error.message);const tenantId=tenant.id;
const services=c.services.map(s=>({tenant_id:tenantId,slug:s.slug,name:s.name,price:Number(s.price),duration_minutes:Number(s.duration_minutes),prep_minutes:Number(s.prep_minutes),active:s.active!==false,description:s.description||''}));
const sr=await supabase.from('services').upsert(services,{onConflict:'tenant_id,slug'});if(sr.error)fail(sr.error.message);
const bays=c.bays.map(b=>({tenant_id:tenantId,name:b.name,active:b.active!==false}));const br=await supabase.from('bays').upsert(bays,{onConflict:'tenant_id,name'});if(br.error)fail(br.error.message);
const hours=c.hours.map(h=>({tenant_id:tenantId,weekday:Number(h.weekday),opens:h.closed?null:h.open,closes:h.closed?null:h.close,is_closed:!!h.closed}));const hr=await supabase.from('tenant_hours').upsert(hours,{onConflict:'tenant_id,weekday'});if(hr.error)fail(hr.error.message);
console.log('✓ Студия опубликована в Supabase: /s/'+c.slug+'/');}
async function main(){if(command==='create'){if(!slug||!/^[a-z0-9-]{2,40}$/.test(slug))fail('Использование: pnpm tenant:create <slug> "Название студии"');const dir=path.join(root,'tenants',slug);if(fs.existsSync(dir))fail('Папка уже существует: '+dir);fs.mkdirSync(dir,{recursive:true});const c=JSON.parse(fs.readFileSync(path.join(root,'tenants','_template','config.json'),'utf8'));c.slug=slug;c.name=displayName||slug;c.heroImage='';fs.writeFileSync(path.join(dir,'config.json'),JSON.stringify(c,null,2)+'\n');console.log('✓ Создан tenants/'+slug+'/config.json. Заполни его и запусти tenant:validate.');return}
if(command==='validate'){const c=readConfig(slug);validate(c);return}
if(command==='publish'){const c=readConfig(slug);validate(c);await publish(c);return}
if(command==='check-link'){const target=slug;if(!target)fail('Использование: pnpm tenant:check-link <url>');const res=await fetch(target,{redirect:'follow'});console.log(res.status+' '+res.statusText+' — '+res.url);if(!res.ok)process.exit(1);return}
fail('Команды: create, validate, publish, check-link')}
main().catch(e=>fail(e?.message||String(e)));