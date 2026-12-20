#!/usr/bin/env python3
"""Real integration smoke test on the STOCLIENTS test VM. Only synthetic data."""
import getpass, json, pathlib, secrets, urllib.request, urllib.error, sys
env=dict(x.split('=',1) for x in (pathlib.Path.home()/'stoclients-supabase/.env').read_text().splitlines() if '=' in x and not x.startswith('#'))
key=env['ANON_KEY']
base='http://127.0.0.1:8000'
def request(path,body=None,jwt=None):
    req=urllib.request.Request(base+path,data=None if body is None else json.dumps(body).encode(),headers={'apikey':key,'Authorization':'Bearer '+(jwt or key),'Content-Type':'application/json'})
    try:
        with urllib.request.urlopen(req,timeout=45) as res:
            return res.status,json.load(res)
    except urllib.error.HTTPError as e:
        try: return e.code,json.load(e)
        except Exception: return e.code,{}
def check(label,result,allowed=(200,)):
    status,data=result
    if status not in allowed: raise RuntimeError(f'{label}: unexpected HTTP {status}')
    print('PASS',label,flush=True)
    return data
def auth(email,password):
    return request('/auth/v1/token?grant_type=password',{'email':email,'password':password})
admin_email=input('Superadministrator email: ').strip()
admin_pass=getpass.getpass('Superadministrator password: ')
admin=check('superadmin login',auth(admin_email,admin_pass))['access_token']
del admin_pass
def sa(body,jwt=admin): return request('/functions/v1/superadmin-studios',body,jwt)
def link(body,jwt=None): return request('/functions/v1/owner-links',body,jwt)
suffix=secrets.token_hex(5)
slug='owner-link-smoke-'+suffix
email=f'owner-{suffix}@example.com'
newemail=f'owner-new-{suffix}@example.com'
first=secrets.token_urlsafe(24)
second=secrets.token_urlsafe(24)
studio=None
try:
    check('admin access',sa({'action':'list'}))
    check('anonymous issue forbidden',link({'action':'issue'}),(401,403))
    check('anonymous token table forbidden',request('/rest/v1/owner_access_links?select=token_hash'),(401,403,404))
    config={'name':'Owner link smoke '+suffix,'slug':slug,'timezone':'Europe/Moscow','currency':'RUB','hours':[{'weekday':i,'open':'09:00','close':'18:00','closed':False} for i in range(7)],'services':[{'slug':'wash','name':'Test wash','price':100,'duration_minutes':60,'active':True}],'bays':[{'name':'Test bay','active':True}]}
    studio=check('create without owner credentials',sa({'action':'create','config':config}))['studio']
    def issue(purpose,uid=None):
        data={'action':'issue','tenantId':studio['id'],'purpose':purpose}
        if uid: data['ownerId']=uid
        return check('issue '+purpose,link(data,admin))['path'].split('#')[1]
    stale=issue('invite')
    invite=issue('invite')
    check('old invitation invalidated',link({'action':'inspect','token':stale}),(410,))
    check('inspect invitation',link({'action':'inspect','token':invite}))
    check('redeem invitation',link({'action':'redeem','token':invite,'email':email,'password':first,'existing':False}))
    check('replay rejected',link({'action':'redeem','token':invite,'email':email,'password':first}),(410,))
    login=check('new owner login',auth(email,first))
    uid=login['user']['id']
    owner=login['access_token']
    check('owner cannot issue links',link({'action':'issue','tenantId':studio['id'],'purpose':'invite'},owner),(403,))
    rows=check('owner listed',sa({'action':'list'}))['studios']
    assert any(t['id']==studio['id'] and any(o['id']==uid and o['email']==email for o in t.get('owners',[])) for t in rows), 'owner not linked'
    reset=issue('password',uid)
    check('password changed',link({'action':'redeem','token':reset,'password':second}))
    check('old password rejected',auth(email,first),(400,401))
    check('new password works',auth(email,second))
    change=issue('email',uid)
    check('wrong current password rejected',link({'action':'redeem','token':change,'email':newemail,'password':first}),(400,))
    check('email changed',link({'action':'redeem','token':change,'email':newemail,'password':second}))
    check('old email rejected',auth(email,second),(400,401))
    check('new email works',auth(newemail,second))
    print('OWNER LINKS SMOKE TEST PASSED')
finally:
    if studio:
        check('remove synthetic test studio',sa({'action':'delete','tenantId':studio['id'],'confirmSlug':slug}))
