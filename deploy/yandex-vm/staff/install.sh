#!/usr/bin/env bash
# Deploy employee accounts to the existing STOCLIENTS self-hosted VM.
set -Eeuo pipefail
umask 077
cd "$(dirname "$0")/../../.."
repo="$PWD"
bundle="$repo/deploy/yandex-vm/staff"
stack="$HOME/stoclients-supabase"
web=/var/www/stoclients-web-test
api=/etc/nginx/snippets/stoclients-api.conf
rest=/etc/nginx/snippets/stoclients-app-api.conf
routes=/etc/nginx/snippets/stoclients-web.conf
ip=153.51.190.14
[[ -d "$repo/node_modules" && -f "$stack/.env" && -d "$web" && -f "$api" && -f "$rest" && -f "$routes" && -f "$stack/volumes/functions/create-booking/index.ts" && -f "$stack/volumes/functions/legal-settings/index.ts" ]] || { echo 'Expected STOCLIENTS VM with legal update not found; no changes made.'; exit 1; }
key=$(sed -n 's/^ANON_KEY=//p' "$stack/.env" | head -n1)
[[ -n "$key" ]] || { echo 'ANON_KEY missing'; exit 1; }
dc(){ (cd "$stack" && sudo docker compose -f docker-compose.yml -f docker-compose.override.yml "$@"); }
sudo -v
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
sudo python3 - "$api" "$rest" "$routes" "$tmp" <<'PY'
from pathlib import Path
import sys
a,b,r,tmp=map(Path,sys.argv[1:])
def add(src,dest,anchor,new):
 s=src.read_text()
 if new not in s:
  if s.count(anchor)!=1: raise SystemExit('Unexpected '+str(src)+'; no changes made.')
  s=s.replace(anchor,new)
 dest.write_text(s)
add(a,tmp/'api.conf','|legal-settings','|legal-settings|staff-access')
add(b,tmp/'rest.conf','|tenant_members','|tenant_members|studio_staff')
add(r,tmp/'web.conf','|/owner-access/?)$','|/owner-access/?|/staff-access/?)$')
PY
echo 'Building frontend before touching services...'
sudo docker run --rm --memory=1400m --user "$(id -u):$(id -g)" -e HOME=/tmp \
 -e "VITE_SUPABASE_URL=https://$ip" -e "VITE_SUPABASE_ANON_KEY=$key" \
 -v "$repo:/app" -w /app node:22-bookworm-slim sh -c 'npx --yes pnpm@10 build'
[[ -s dist/index.html ]]
backup="$HOME/stoclients-staff-backup-$(date +%Y%m%d-%H%M%S)"
mkdir "$backup"
sudo cp -a "$web" "$backup/web"
sudo cp -a "$api" "$backup/api.conf"
sudo cp -a "$rest" "$backup/rest.conf"
sudo cp -a "$routes" "$backup/web.conf"
for f in staff-access create-booking; do
 if sudo test -f "$stack/volumes/functions/$f/index.ts";then sudo cp -a "$stack/volumes/functions/$f/index.ts" "$backup/$f.ts";fi
done
# Separate role migration, with a preflight: legacy non-owner memberships are never silently removed.
dc exec -T db psql -U postgres -d postgres -v ON_ERROR_STOP=1 < "$bundle/schema.sql"
dc exec -T db psql -U postgres -d postgres -v ON_ERROR_STOP=1 < "$bundle/smoke.sql"
published=0
rollback(){
 echo 'Staff install failed. Restoring previous functions, proxy and interface. Additive database migration may remain.'
 sudo cp "$backup/api.conf" "$api" || true
 sudo cp "$backup/rest.conf" "$rest" || true
 sudo cp "$backup/web.conf" "$routes" || true
 for f in staff-access create-booking;do
  if sudo test -f "$backup/$f.ts";then sudo cp -a "$backup/$f.ts" "$stack/volumes/functions/$f/index.ts" || true
  else sudo rm -f "$stack/volumes/functions/$f/index.ts" || true;fi
 done
 if [[ "$published" == 1 ]];then sudo cp -a "$backup/web/." "$web/" || true;fi
 dc restart functions || true
 sudo nginx -t && sudo systemctl reload nginx || true
}
trap 'rollback' ERR
for f in staff-access create-booking; do
 sudo install -d "$stack/volumes/functions/$f"
 sudo install -m 644 "$bundle/$f.ts" "$stack/volumes/functions/$f/index.ts"
done
dc restart functions
sudo cp "$tmp/api.conf" "$api"
sudo cp "$tmp/rest.conf" "$rest"
sudo cp "$tmp/web.conf" "$routes"
sudo nginx -t
sudo systemctl reload nginx
https(){ curl --connect-to "$ip:443:127.0.0.1:443" -sS --max-time 40 -o /dev/null -w '%{http_code}' "$@"; }
post(){ https -H "apikey: $key" -H "Authorization: Bearer $key" -H 'Content-Type: application/json' --data "$1" "https://$ip/functions/v1/$2"; }
code=''
for attempt in $(seq 1 12); do
 code=$(post '{"action":"inspect","token":"invalid"}' staff-access || true)
 [[ "$code" == 410 ]] && break
 sleep 3
done
echo "Invalid invitation: HTTP $code (expected 410)"
[[ "$code" == 410 ]]
code=$(post '{"action":"list","tenantId":"00000000-0000-4000-8000-000000000001"}' staff-access)
echo "Anonymous staff list: HTTP $code (expected 401/403)"
[[ "$code" =~ ^(401|403)$ ]]
code=$(https -H "apikey: $key" -H "Authorization: Bearer $key" "https://$ip/rest/v1/studio_staff?select=user_id&limit=1")
echo "Anonymous staff membership: HTTP $code (expected 401/403)"
[[ "$code" =~ ^(401|403)$ ]]
code=$(post '{"action":"public"}' legal-settings)
echo "Legal documents endpoint: HTTP $code (expected 200)"
[[ "$code" == 200 ]]
published=1
sudo cp -a dist/. "$web/"
for route in /superadmin /owner-access /staff-access /staff-access/; do
 code=$(https "https://$ip$route")
 echo "$route: HTTP $code (expected 200)"
 [[ "$code" == 200 ]]
done
trap - ERR
echo 'STOCLIENTS STAFF INSTALLED'
echo 'The Yandex Object Storage website must now be deployed from this same commit via the existing GitHub Actions workflow.'
echo "Backup: $backup"
