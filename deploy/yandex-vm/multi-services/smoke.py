#!/usr/bin/env python3
"""Exercise the actual self-hosted booking functions on an isolated synthetic studio."""
import concurrent.futures, datetime as dt, json, pathlib, secrets, subprocess, time, urllib.error, urllib.request, uuid
from zoneinfo import ZoneInfo
stack=pathlib.Path.home()/'stoclients-supabase'
env=dict(line.split('=',1) for line in (stack/'.env').read_text().splitlines() if '=' in line and not line.startswith('#'))
key=env['ANON_KEY']
slug='multi-smoke-'+secrets.token_hex(6)
day=(dt.datetime.now(ZoneInfo('Europe/Moscow')).date()+dt.timedelta(days=2)).isoformat()
def sql(query):
    subprocess.run(['sudo','docker','compose','-f','docker-compose.yml','-f','docker-compose.override.yml','exec','-T','db','psql','-U','postgres','-d','postgres','-v','ON_ERROR_STOP=1','-v','slug='+slug],cwd=stack,input=query,text=True,check=True)
def api(fn,body):
    request=urllib.request.Request('http://127.0.0.1:8000/functions/v1/'+fn,data=json.dumps(body).encode(),headers={'apikey':key,'Authorization':'Bearer '+key,'Content-Type':'application/json'})
    try:
        with urllib.request.urlopen(request,timeout=35) as res: return res.status,json.load(res)
    except urllib.error.HTTPError as error:
        try: return error.code,json.load(error)
        except Exception: return error.code,{}
def check(label,condition):
    if not condition: raise RuntimeError('FAIL '+label)
    print('PASS '+label,flush=True)
def avail(ids=None,legacy=False):
    data={'tenantSlug':slug,'date':day}
    if legacy: data['serviceId']='wash'
    else: data['serviceIds']=ids
    return api('get-availability',data)
def create(start,ids=None,idem=None,quote=None,legacy=False):
    data={'tenantSlug':slug,'startsAt':start,'customerName':'SYNTHETIC TEST','phone':'0000000000','vehicle':'TEST CAR','idempotencyKey':idem or str(uuid.uuid4())}
    if legacy: data['serviceId']='wash'
    else: data['serviceIds']=ids
    if quote is not None: data['quote']=quote
    return api('create-booking',data)
def cancel(booking):
    status,data=api('cancel-booking',{'tenantSlug':slug,'bookingId':booking['id'],'cancellationToken':booking['cancellation_token']})
    check('cancel frees whole booking', status==200 and data.get('ok') is True)
def timestamp(v): return dt.datetime.fromisoformat(v.replace('Z','+00:00'))
def iso(v): return v.isoformat().replace('+00:00','Z')
try:
    sql("""
BEGIN;
INSERT INTO public.tenants(slug,name,config,is_active) VALUES (:'slug','SYNTHETIC MULTI TEST','{"timezone":"Europe/Moscow","cancellationNoticeHours":0}',true);
INSERT INTO public.bays(tenant_id,name,active) SELECT id,'Test bay',true FROM public.tenants WHERE slug=:'slug';
INSERT INTO public.services(tenant_id,slug,name,price,price_mode,duration_minutes,active)
SELECT t.id,s.slug,s.name,s.price,s.mode,s.minutes,s.active FROM public.tenants t CROSS JOIN (VALUES
 ('wash','Test wash',1000.25,'fixed',60,true),
 ('interior','Test interior',500.75,'from',30,true),
 ('short-a','Test long-ish A',10,'fixed',420,true),
 ('short-b','Test long-ish B',10,'fixed',420,true),
 ('inactive','Inactive',10,'fixed',10,false)
) AS s(slug,name,price,mode,minutes,active) WHERE t.slug=:'slug';
INSERT INTO public.tenant_hours(tenant_id,weekday,opens,closes,is_closed)
SELECT t.id,d,'09:00','18:00',false FROM public.tenants t CROSS JOIN generate_series(0,6) d WHERE t.slug=:'slug';
COMMIT;
""")
    # Only this studio's synthetic rows are touched. Wait for edge runtime and REST schema cache.
    for _ in range(12):
        try:
            status,data=avail(['wash','interior'])
            if status==200 and data.get('durationMinutes')==90: break
            print('Waiting for booking API, HTTP',status,flush=True)
        except Exception: pass
        time.sleep(3)
    else: raise RuntimeError('FAIL booking API did not become ready')
    selected=['wash','interior']
    quote={'durationMinutes':90,'totalPrice':1501,'priceMode':'from'}
    check('combined duration and exact price',data['durationMinutes']==90 and data['totalPrice']==1501 and data['priceMode']=='from')
    check('last valid start before closing',data['slots'][-1]['time']=='16:30')
    first=data['slots'][0]['startsAt']
    check('first slot available',data['slots'][0]['available'] is True)
    check('duplicate service rejected',avail(['wash','wash'])[0]==400)
    check('inactive service rejected',avail(['wash','inactive'])[0]==404)
    check('unknown service rejected',avail(['wash','not-found'])[0]==404)
    check('ordinary combination cannot cross closing',avail(['short-a','short-b'])[1].get('slots')==[])
    idem=str(uuid.uuid4())
    status,res=create(first,selected,idem,quote)
    b=res.get('booking',{})
    check('one booking, two saved services',status==200 and len(b.get('service_items',[]))==2 and float(b['price'])==1501 and (timestamp(b['ends_at'])-timestamp(b['starts_at'])).total_seconds()==5400)
    _,retry=create(first,list(reversed(selected)),idem,quote)
    check('idempotent retry with reordered selections',retry.get('booking',{}).get('id')==b['id'])
    _,wrong=create(iso(timestamp(first)+dt.timedelta(hours=3)),selected,quote={'durationMinutes':60,'totalPrice':1,'priceMode':'fixed'})
    check('changed quote rejected',bool(wrong.get('error')) and not wrong.get('booking'))
    _,overlap=create(iso(timestamp(first)+dt.timedelta(minutes=30)),['wash'])
    check('database blocks overlapping booking',bool(overlap.get('error')) and not overlap.get('booking'))
    _,closed=create(iso(timestamp(first)+dt.timedelta(hours=8)),selected)
    check('booking after closing rejected',bool(closed.get('error')) and not closed.get('booking'))
    _,after=avail(selected)
    map_slots={s['time']:s['available'] for s in after['slots']}
    check('entire 90 minute interval reserved',all(map_slots[t] is False for t in ('09:00','09:30','10:00')) and map_slots['10:30'] is True)
    cancel(b)
    _,after=avail(selected)
    check('availability restored',after['slots'][0]['available'] is True)
    status,legacy=avail(legacy=True)
    check('old single-service availability API',status==200 and legacy.get('durationMinutes')==60)
    _,single=create(first,legacy=True)
    check('old single-service booking API',len(single.get('booking',{}).get('service_items',[]))==1)
    cancel(single['booking'])
    # Two distinct booking requests compete for one bay, actual DB exclusion constraint decides.
    with concurrent.futures.ThreadPoolExecutor(max_workers=2) as pool:
        results=list(pool.map(lambda _:create(first,selected),range(2)))
    wins=[r[1]['booking'] for r in results if r[1].get('booking')]
    check('concurrent requests: exactly one succeeds',len(wins)==1 and sum(bool(r[1].get('error')) for r in results)==1)
    cancel(wins[0])
    print('MULTI-SERVICE BOOKING SMOKE TEST PASSED',flush=True)
finally:
    sql("""
BEGIN;
DELETE FROM public.payments WHERE tenant_id IN (SELECT id FROM public.tenants WHERE slug=:'slug');
DELETE FROM public.bookings WHERE tenant_id IN (SELECT id FROM public.tenants WHERE slug=:'slug');
DELETE FROM public.tenants WHERE slug=:'slug';
COMMIT;
""")
