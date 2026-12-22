import { useState } from 'react';
import { ArrowDown, ArrowRight, CalendarBlank, CarProfile, CheckCircle, Clock, Engine, Gear, MapPin, Phone, Plus, Snowflake, Wrench, Lightning, Info } from '@phosphor-icons/react';
import './demo-studio.css';

type DemoService={name:string;description:string;icon:string};
type DemoConfig={
  name:string;tagline:string;description:string;address:string;phone:string;
  socials?:{vk?:string};mapUrl?:string;demoAsset?:string;
  demoServices?:DemoService[];hours?:{weekday:number;open:string;close:string;closed:boolean}[];
};
const icons={diagnostic:Lightning,maintenance:Wrench,engine:Engine,chassis:CarProfile,transmission:Gear,climate:Snowflake} as const;
const days=['Вс','Пн','Вт','Ср','Чт','Пт','Сб'];
function safeLink(value?:string,host?:string){
  try{const u=new URL(value||'');return u.protocol==='https:'&&(!host||u.hostname===host)?u.href:undefined}catch{return undefined}
}

export default function DemoStudio({name,config}:{name:string;config:DemoConfig}){
  const [picked,setPicked]=useState<number[]>([]);
  const [example,setExample]=useState(false);
  const items=Array.isArray(config.demoServices)?config.demoServices:[];
  const hero=config.demoAsset==='vag-service'?'/demo/vag-service.webp':undefined;
  const vk=safeLink(config.socials?.vk,'vk.ru'),map=safeLink(config.mapUrl,'go.2gis.com');
  const toggle=(i:number)=>{setExample(false);setPicked(p=>p.includes(i)?p.filter(x=>x!==i):[...p,i])};
  return <div className="demo-studio">
    <div className="demo-topbar">
      <a className="demo-brand" href="#top"><span className="demo-brand-mark"><Wrench size={20} weight="bold"/></span><span>{name}</span></a>
      <nav className="demo-nav" aria-label="Навигация по демо"><a href="#services">Услуги</a><a href="#contacts">Контакты</a></nav>
      <a className="demo-tel" href={'tel:'+String(config.phone).replace(/[^+\d]/g,'')}><Phone size={19}/><span>{config.phone}</span></a>
    </div>
    <main className="demo-main" id="top">
      <div className="demo-banner"><Info size={20} weight="fill"/><span><b>Демонстрационная страница STOCLIENTS.</b> Не официальный сайт техцентра. Онлайн-запись отключена; адрес, график и услуги требуют подтверждения.</span></div>
      <section className="demo-hero" style={hero?{backgroundImage:'linear-gradient(90deg,rgba(13,15,20,.96) 0%,rgba(13,15,20,.82) 42%,rgba(13,15,20,.12) 100%),url('+hero+')'}:undefined}>
        <div className="demo-hero-content"><div className="demo-location"><MapPin size={16}/> Вологда · Автосервис</div>
          <h1>{name}<span>Диагностика и<br/>ремонт автомобилей</span></h1>
          <p>{config.description}</p>
          <div className="demo-actions"><a className="demo-primary" href="#services">Посмотреть услуги <ArrowRight size={20}/></a><a href="#contacts" className="demo-secondary">Контакты <ArrowDown size={18}/></a></div>
          <div className="demo-makes"><span>Volkswagen</span><span>Audi</span><span>Škoda</span><span>SEAT</span></div>
        </div>
        {hero&&<span className="demo-image-caption">Иллюстрация · не фото техцентра</span>}
      </section>
      <div className="demo-details-strip">
        <div><MapPin size={24}/><div><small>Адрес</small><strong>{config.address}</strong></div></div>
        <div><Clock size={24}/><div><small>Предварительный график</small><strong>Пн–Пт 09:00–19:00</strong></div></div>
        <div><Phone size={24}/><div><small>Телефон из справочника</small><strong>{config.phone}</strong></div></div>
      </div>
      <section className="demo-section" id="services">
        <div className="demo-section-head"><div><h2>Услуги техцентра</h2><p>Выберите одну или несколько услуг, чтобы посмотреть, как будет работать запись.</p></div><span className="demo-muted">Стоимость и длительность уточняются</span></div>
        <div className="demo-service-grid">{items.map((s,i)=>{const Icon=icons[s.icon as keyof typeof icons]||Wrench;const on=picked.includes(i);return <button key={i} type="button" className={'demo-service'+(on?' is-picked':'')} aria-pressed={on} onClick={()=>toggle(i)}><span className="demo-service-icon"><Icon size={28}/></span><span className="demo-select-icon">{on?<CheckCircle size={25} weight="fill"/>:<Plus size={22}/>}</span><h3>{s.name}</h3><p>{s.description}</p><small>По согласованию</small></button>})}</div>
      </section>
      <section className="demo-booking" id="booking">
        <div><div className="demo-booking-label"><CalendarBlank size={18}/> Мультизапись STOCLIENTS</div><h2>Запись в техцентр</h2><p>После подтверждения услуг, цен и графика владельцем здесь будет доступен выбор свободного времени.</p></div>
        <div className="demo-booking-summary"><div className="demo-summary-title"><strong>Ваши услуги</strong><span>{picked.length} выбрано</span></div>
        {picked.length?<ul>{picked.map(i=><li key={i}><CheckCircle size={18}/>{items[i]?.name}</li>)}</ul>:<p className="demo-empty">Отметьте нужные услуги выше.</p>}
        <button type="button" className="demo-primary" disabled={!picked.length} onClick={()=>setExample(true)}>Показать пример записи <ArrowRight size={18}/></button>
        {example&&<p role="status" className="demo-success"><CheckCircle size={20}/> Демонстрация выбора завершена. Реальная запись не создана; персональные данные не собираются.</p>}
        <small>Демо-режим. Отправка записи невозможна.</small></div>
      </section>
      <section className="demo-section demo-contacts" id="contacts">
        <div className="demo-contact-card"><h2>Как нас найти</h2>
          <div className="demo-contact-line"><MapPin size={24}/><div><small>Адрес из справочников</small><strong>{config.address}</strong></div></div>
          <div className="demo-contact-line"><Phone size={24}/><div><small>Телефон техцентра</small><a href={'tel:'+String(config.phone).replace(/[^+\d]/g,'')}>{config.phone}</a></div></div>
          <div className="demo-actions">{map&&<a href={map} target="_blank" rel="noopener noreferrer" className="demo-secondary">Открыть 2ГИС <ArrowRight size={18}/></a>}{vk&&<a className="demo-secondary" href={vk} target="_blank" rel="noopener noreferrer">ВКонтакте <ArrowRight size={18}/></a>}</div>
          <small className="demo-muted">Проверьте адрес и условия непосредственно у техцентра.</small>
        </div>
        <div className="demo-contact-card"><h2>График работы</h2><div className="demo-hours">{(config.hours||[]).slice().sort((a,b)=>(a.weekday+6)%7-(b.weekday+6)%7).map(d=><div key={d.weekday}><span>{days[d.weekday]}</span><b>{d.closed?'Выходной':d.open+' – '+d.close}</b></div>)}</div><small className="demo-muted">Предварительные сведения, требуют подтверждения.</small></div>
      </section>
    </main>
    <footer className="demo-footer"><span>STOCLIENTS · демонстрационный проект</span><span>Данные из открытых справочников. Реальные записи не принимаются.</span></footer>
  </div>
}
