#!/usr/bin/env python3
"""Check actual gateway and DB fail closed, using only a temporary synthetic studio."""
import datetime as dt, json, pathlib, secrets, subprocess, time, urllib.request, urllib.error, uuid
from zoneinfo import ZoneInfo
stack=pathlib.Path.home()/'stoclients-supabase'
env=dict(line.split('=',1) for line in (stack/'.env').read_text().splitlines() if '=' in line and not line.startswith('#'))
key=env['ANON_KEY']
slug='legal-smoke-'+secrets.token_hex(6)
def sql(q,read=False):
    r=subprocess.run(['sudo','docker','compose','-f','docker-compose.yml','-f','docker-compose.override.yml','exec','-T','db','psql','-U','postgres','-d','postgres','-v','ON_ERROR_STOP=1','-v','slug='+slug]+(['-At'] if read else []),cwd=stack,input=q,text=True,check=True,capture_output=read)
    return r.stdout.strip() if read else None
def api(path,body=None):
    req=urllib.request.Request('http://127.0.0.1:8000/'+path,data=None if body is None else json.dumps(body).encode(),headers={'apikey':key,'Authorization':'Bearer '+key,'Content-Type':'application/json'})
    try:
        with urllib.request.urlopen(req,timeout=30) as res:return res.status,json.load(res)
    except urllib.error.HTTPError as error:
        try:return error.code,json.load(error)
        except Exception:return error.code,{}
def check(label,good):
    if not good:raise RuntimeError('FAIL '+label)
    print('PASS '+label,flush=True)
try:
    sql("""
BEGIN;
INSERT INTO public.tenants(slug,name,config,is_active) VALUES (:'slug','SYNTHETIC LEGAL TEST','{"timezone":"Europe/Moscow"}',true);
INSERT INTO public.bays(tenant_id,name,active) SELECT id,'Test bay',true FROM public.tenants WHERE slug=:'slug';
INSERT INTO public.services(tenant_id,slug,name,price,duration_minutes) SELECT id,'test-wash','Test wash',1000,60 FROM public.tenants WHERE slug=:'slug';
INSERT INTO public.tenant_hours(tenant_id,weekday,opens,closes,is_closed) SELECT t.id,d,'09:00','18:00',false FROM public.tenants t CROSS JOIN generate_series(0,6) d WHERE t.slug=:'slug';
COMMIT;
""")
    for _ in range(12):
        try:
            status,data=api('functions/v1/legal-settings',{'action':'public','tenantSlug':slug})
            if status==200 and 'ready' in data:break
        except Exception:pass
        time.sleep(3)
    else:raise RuntimeError('FAIL legal API did not become ready')
    check('unpublished studio not ready',data['ready'] is False and data['studio'] is None)
    status,_=api('functions/v1/legal-settings',{'action':'get','tenantSlug':slug})
    check('anonymous private legal read denied',status in (401,403))
    status,_=api('functions/v1/legal-settings',{'action':'save','tenantSlug':slug,'publish':True})
    check('anonymous publication denied',status in (401,403))
    status,_=api('rest/v1/legal_configurations?select=*')
    check('direct anonymous legal table blocked',status in (401,403,404))
    local=(dt.datetime.now(ZoneInfo('Europe/Moscow'))+dt.timedelta(days=2)).replace(hour=10,minute=0,second=0,microsecond=0)
    payload={'tenantSlug':slug,'serviceIds':['test-wash'],'startsAt':local.astimezone(dt.timezone.utc).isoformat().replace('+00:00','Z'),'customerName':'SYNTHETIC TEST','phone':'0000000000','vehicle':'TEST CAR','idempotencyKey':str(uuid.uuid4())}
    status,data=api('functions/v1/create-booking',payload)
    check('unpublished booking rejected',bool(data.get('error')) and not data.get('booking'))
    status,data=api('functions/v1/create-booking',{**payload,'legal':{'source':'online','version':'0'*64,'accepted':True}})
    check('fabricated consent rejected',bool(data.get('error')) and not data.get('booking'))
    check('no personal data persisted',sql("SELECT count(*) FROM public.bookings WHERE tenant_id IN (SELECT id FROM public.tenants WHERE slug=:'slug');",True)=='0')
    print('LEGAL GATE SMOKE TEST PASSED',flush=True)
finally:
    sql("""
BEGIN;
DELETE FROM public.payments WHERE tenant_id IN (SELECT id FROM public.tenants WHERE slug=:'slug');
DELETE FROM public.bookings WHERE tenant_id IN (SELECT id FROM public.tenants WHERE slug=:'slug');
DELETE FROM public.tenants WHERE slug=:'slug';
COMMIT;
""")
