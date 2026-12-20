#!/usr/bin/env bash
# Change the existing sole superadministrator using the private VM Auth API.
set -Eeuo pipefail
cd "$HOME/stoclients-supabase"
sudo -v
python3 - <<'PY'
import getpass, json, re, subprocess, sys, urllib.request, urllib.error, uuid
from pathlib import Path
env=dict(x.split('=',1) for x in Path('.env').read_text().splitlines() if '=' in x and not x.startswith('#'))
ids=subprocess.check_output(['sudo','docker','compose','-f','docker-compose.yml','-f','docker-compose.override.yml','exec','-T','db','psql','-U','postgres','-d','postgres','-Atc','SELECT user_id FROM public.superadmins'],text=True).split()
if len(ids)!=1:
    sys.exit('Stopped: expected exactly one superadmin.')
uid=str(uuid.UUID(ids[0]))
with open('/dev/tty','r') as tty:
    print('New email: ',end='',flush=True)
    email=tty.readline().strip()
password=getpass.getpass('New password (at least 8 characters): ')
again=getpass.getpass('Repeat password: ')
if not re.fullmatch(r'[^\s@]+@[^\s@]+\.[^\s@]+',email) or len(email)>254: sys.exit('Invalid email; nothing changed.')
if password!=again: sys.exit('Passwords differ; nothing changed.')
if len(password)<8: sys.exit('Password is shorter than 8 characters; nothing changed.')
if len(password.encode())>72: sys.exit('Password exceeds 72 bytes; nothing changed.')
admin=env['SERVICE_ROLE_KEY']
anon=env['ANON_KEY']
opener=urllib.request.build_opener(urllib.request.ProxyHandler({}))
def request(method,path,key,bearer,data=None):
    req=urllib.request.Request('http://127.0.0.1:8000/auth/v1'+path,method=method,headers={'apikey':key,'Authorization':'Bearer '+bearer,'Content-Type':'application/json'},data=json.dumps(data).encode() if data is not None else None)
    with opener.open(req,timeout=20) as res:
        raw=res.read()
        return json.loads(raw) if raw else {}
try:
    updated=request('PUT','/admin/users/'+uid,admin,admin,{'email':email,'password':password,'email_confirm':True})
except urllib.error.HTTPError as e:
    sys.exit(f'Auth update rejected (HTTP {e.code}); check email availability and password policy.')
if updated.get('id')!=uid:sys.exit('Auth returned unexpected identity; verify the account before retrying.')
print('SUPERADMIN UPDATED')
try:
    login=request('POST','/token?grant_type=password',anon,anon,{'email':email,'password':password})
    if login.get('user',{}).get('id')!=uid or not login.get('access_token'):sys.exit('Credentials updated but login verification failed. Check sign-in before retrying.')
    print('LOGIN VERIFIED')
except (OSError,ValueError):
    sys.exit('Credentials updated but login verification failed; check sign-in before retrying.')
try:
    request('POST','/logout?scope=global',admin,login['access_token'])
    print('REFRESH SESSIONS REVOKED (prior access JWTs can last until expiry)')
except (OSError,ValueError):
    print('WARNING: old refresh sessions could not be revoked; sign out on other devices.')
PY
