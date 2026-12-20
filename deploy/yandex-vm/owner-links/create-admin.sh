#!/usr/bin/env bash
# Optional: create a NEW test superadministrator, never promote an existing user.
set -Eeuo pipefail
cd "$HOME/stoclients-supabase"
dc(){ sudo docker compose -f docker-compose.yml -f docker-compose.override.yml "$@"; }
count=$(dc exec -T db psql -U postgres -d postgres -Atc 'select count(*) from public.superadmins')
if [[ "$count" != 0 ]]; then
  echo "A superadministrator already exists. Use that account; no new account created."
  exit 0
fi
# The service key and password remain on the VM. Password entry is hidden.
uid=$(python3 - <<'PY'
import getpass,json,urllib.request,urllib.error,sys,re
from pathlib import Path
env=dict(x.split('=',1) for x in Path('.env').read_text().splitlines() if '=' in x and not x.startswith('#'))
key=env['SERVICE_ROLE_KEY']
with open('/dev/tty','r') as tty:
    print('New superadministrator email: ',end='',file=sys.stderr,flush=True)
    email=tty.readline().strip()
password=getpass.getpass('New password (at least 12 characters): ')
again=getpass.getpass('Repeat password: ')
if not re.fullmatch(r'[^\s@]+@[^\s@]+\.[^\s@]+',email) or password!=again or len(password)<12 or len(password.encode())>72:
    raise SystemExit('Invalid email or password; no account created.')
req=urllib.request.Request('http://127.0.0.1:8000/auth/v1/admin/users',data=json.dumps({'email':email,'password':password,'email_confirm':True}).encode(),headers={'apikey':key,'Authorization':'Bearer '+key,'Content-Type':'application/json'},method='POST')
try:
    with urllib.request.urlopen(req,timeout=20) as res: user=json.load(res)
except urllib.error.HTTPError as e:
    raise SystemExit('Auth refused to create a new account (HTTP %s). Existing accounts are not promoted.' % e.code)
uid=user.get('id')
if not uid or not re.fullmatch('[0-9a-f-]{36}',uid): raise SystemExit('Unexpected Auth response.')
print(uid)
PY
)
dc exec -T db psql -U postgres -d postgres -v ON_ERROR_STOP=1 -v uid="$uid" <<'SQL'
INSERT INTO public.superadmins(user_id) VALUES (:'uid'::uuid);
SQL
echo "Superadministrator created. Sign in at https://153.51.190.14/superadmin"
