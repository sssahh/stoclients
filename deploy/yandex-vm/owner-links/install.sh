#!/usr/bin/env bash
# Install only on the STOCLIENTS test VM. Run from the checked-out web repository.
set -Eeuo pipefail
umask 077
cd "$(dirname "$0")/../../.."
repo="$PWD"
bundle="$repo/deploy/yandex-vm/owner-links"
stack="$HOME/stoclients-supabase"
web=/var/www/stoclients-web-test
api=/etc/nginx/snippets/stoclients-api.conf
routes=/etc/nginx/snippets/stoclients-web.conf
ip=153.51.190.14
[[ -d "$repo/node_modules" && -f "$stack/.env" && -f "$api" && -f "$routes" && -d "$web" ]] || { echo "Test VM layout not found; no changes made."; exit 1; }
key=$(sed -n 's/^ANON_KEY=//p' "$stack/.env" | head -n1)
[[ -n "$key" ]] || { echo "ANON_KEY missing."; exit 1; }
dc(){ (cd "$stack" && sudo docker compose -f docker-compose.yml -f docker-compose.override.yml "$@"); }
sudo -v
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
# Prepare and validate the expected Nginx snippets before modifying any service.
sudo python3 - "$api" "$routes" "$tmp" <<'PY'
from pathlib import Path
import sys
a,r,d=map(Path,sys.argv[1:])
s=a.read_text()
old='get-availability|create-booking|cancel-booking'
new=old+'|superadmin-studios|owner-links'
if new not in s:
    if s.count(old)!=1: raise SystemExit('Unexpected API snippet; stopped.')
    s=s.replace(old,new)
s=s.replace('client_max_body_size 32k;', 'client_max_body_size 256k;')
(d/'api.conf').write_text(s)
s=r.read_text()
old='^/(s|admin)/vm-smoke-test/?$'
new='^(/(s|admin)/[a-z0-9-]{2,40}/?|/superadmin/?|/owner-access/?)$'
if new not in s:
    if s.count(old)!=1: raise SystemExit('Unexpected web snippet; stopped.')
    s=s.replace(old,new)
if 'add_header Referrer-Policy' not in s:
    s='add_header Referrer-Policy "no-referrer" always;\n'+s
(d/'web.conf').write_text(s)
PY
# Build the new frontend before changing the deployed environment.
sudo docker run --rm --memory=1400m --user "$(id -u):$(id -g)" -e HOME=/tmp \
  -e "VITE_SUPABASE_URL=https://$ip" -e "VITE_SUPABASE_ANON_KEY=$key" \
  -v "$repo:/app" -w /app node:22-bookworm-slim sh -c 'npx --yes pnpm@10 build'
[[ -s dist/index.html ]]
# Backup existing edge functions, route snippets and web assets.
backup="$HOME/stoclients-owner-links-backup-$(date +%Y%m%d-%H%M%S)"
mkdir "$backup"
sudo cp -a "$api" "$backup/api.conf"
sudo cp -a "$routes" "$backup/web.conf"
sudo cp -a "$web" "$backup/web"
for f in owner-links superadmin-studios; do
  if sudo test -d "$stack/volumes/functions/$f"; then sudo cp -a "$stack/volumes/functions/$f" "$backup/$f"; fi
done
rollback(){
  echo "Installation failed; restoring previous application files. The additive DB migration may remain."
  sudo cp "$backup/api.conf" "$api" || true
  sudo cp "$backup/web.conf" "$routes" || true
  sudo cp -a "$backup/web/." "$web/" || true
  for f in owner-links superadmin-studios; do
    if sudo test -d "$backup/$f"; then sudo cp -a "$backup/$f/." "$stack/volumes/functions/$f/" || true
    else sudo rm -f "$stack/volumes/functions/$f/index.ts" || true
    fi
  done
  dc restart functions || true
  sudo nginx -t && sudo systemctl reload nginx || true
}
trap 'rollback' ERR
dc exec -T db psql -U postgres -d postgres -v ON_ERROR_STOP=1 < "$bundle/schema.sql"
for f in owner-links superadmin-studios; do
  sudo install -d "$stack/volumes/functions/$f"
  sudo install -m 644 "$bundle/$f.ts" "$stack/volumes/functions/$f/index.ts"
done
dc restart functions
# Ensure API function startup before exposing the new routes.
status(){ curl -sS --max-time 25 -o /dev/null -w '%{http_code}' -H "apikey: $key" -H "Authorization: Bearer $key" -H 'Content-Type: application/json' --data "$2" "$1"; }
for i in {1..15}; do
  code=$(status http://127.0.0.1:8000/functions/v1/owner-links '{"action":"inspect","token":"invalid"}' || true)
  [[ "$code" == 410 ]] && break
  sleep 3
done
[[ "$code" == 410 ]]
[[ $(status http://127.0.0.1:8000/functions/v1/owner-links '{"action":"issue"}') =~ ^(401|403)$ ]]
sudo cp "$tmp/api.conf" "$api"
sudo cp "$tmp/web.conf" "$routes"
sudo nginx -t
sudo cp -a dist/. "$web/"
sudo systemctl reload nginx
https(){ curl --connect-to "$ip:443:127.0.0.1:443" -sS --max-time 25 -o /dev/null -w '%{http_code}' "$@"; }
# Nginx reload is asynchronous; wait briefly for new workers before checking.
sleep 3
failed=0
check_http(){
  local label="$1" expected="$2" actual
  shift 2
  actual=$(https "$@" || true)
  printf '%-32s HTTP %s (expected %s)\n' "$label" "${actual:-connection error}" "$expected"
  if [[ ! "$actual" =~ ^($expected)$ ]]; then failed=1; fi
}
check_http 'Public studio' 200 "https://$ip/s/vm-smoke-test/"
check_http 'Superadmin page' 200 "https://$ip/superadmin"
check_http 'Owner access page' 200 "https://$ip/owner-access"
check_http 'Auth admin API (blocked)' 404 "https://$ip/auth/v1/admin/users"
check_http 'Invalid owner link' 410 -H "apikey: $key" -H "Authorization: Bearer $key" -H 'Content-Type: application/json' --data '{"action":"inspect","token":"invalid"}' "https://$ip/functions/v1/owner-links"
check_http 'Anonymous superadmin (blocked)' '401|403' -H "apikey: $key" -H "Authorization: Bearer $key" -H 'Content-Type: application/json' --data '{"action":"list"}' "https://$ip/functions/v1/superadmin-studios"
[[ "$failed" == 0 ]]
trap - ERR
echo "OWNER LINKS INSTALLED. Anonymous admin access rejected; invalid link rejected."
echo "Control panel: https://$ip/superadmin"
echo "Backup: $backup"
