#!/usr/bin/env bash
# Install multi-service bookings on the existing STOCLIENTS self-hosted test VM.
set -Eeuo pipefail
umask 077
cd "$(dirname "$0")/../../.."
repo="$PWD"
bundle="$repo/deploy/yandex-vm/multi-services"
stack="$HOME/stoclients-supabase"
web=/var/www/stoclients-web-test
ip=153.51.190.14
[[ -d "$repo/node_modules" && -f "$stack/.env" && -d "$web" && -f "$stack/volumes/functions/get-availability/index.ts" && -f "$stack/volumes/functions/create-booking/index.ts" ]] || { echo "Test VM layout not found; no changes made."; exit 1; }
key=$(sed -n 's/^ANON_KEY=//p' "$stack/.env" | head -n1)
[[ -n "$key" ]] || { echo "ANON_KEY missing."; exit 1; }
dc(){ (cd "$stack" && sudo docker compose -f docker-compose.yml -f docker-compose.override.yml "$@"); }
sudo -v
sudo nginx -t
# Compile first. A failed build never touches running services.
sudo docker run --rm --memory=1400m --user "$(id -u):$(id -g)" -e HOME=/tmp \
  -e "VITE_SUPABASE_URL=https://$ip" -e "VITE_SUPABASE_ANON_KEY=$key" \
  -v "$repo:/app" -w /app node:22-bookworm-slim sh -c 'npx --yes pnpm@10 build'
[[ -s dist/index.html ]]
backup="$HOME/stoclients-multi-services-backup-$(date +%Y%m%d-%H%M%S)"
mkdir "$backup"
sudo cp -a "$web" "$backup/web"
for f in get-availability create-booking; do sudo cp -a "$stack/volumes/functions/$f/index.ts" "$backup/$f.ts"; done
published=0
rollback(){
  echo "Installation failed; restoring previous booking functions and frontend. Existing bookings remain unchanged."
  for f in get-availability create-booking; do sudo cp "$backup/$f.ts" "$stack/volumes/functions/$f/index.ts" || true; done
  if [[ "$published" == 1 ]]; then sudo cp -a "$backup/web/." "$web/" || true; fi
  dc restart functions || true
}
trap 'rollback' ERR
dc exec -T db psql -U postgres -d postgres -v ON_ERROR_STOP=1 < "$bundle/schema.sql"
for f in get-availability create-booking; do sudo install -m 644 "$bundle/$f.ts" "$stack/volumes/functions/$f/index.ts"; done
dc restart functions
# Test through the local gateway; dedicated temporary studio, no real bookings or accounts.
python3 "$bundle/smoke.py"
# HTTPS proxy must expose the same function and preserve admin routes; no nginx changes required.
https(){ curl --connect-to "$ip:443:127.0.0.1:443" -sS --max-time 25 -o /dev/null -w '%{http_code}' "$@"; }
code=$(https -H "apikey: $key" -H "Authorization: Bearer $key" -H 'Content-Type: application/json' --data '{}' "https://$ip/functions/v1/get-availability")
echo "HTTPS booking endpoint: HTTP $code (expected 400)"
[[ "$code" == 400 ]]
published=1
sudo cp -a dist/. "$web/"
for route in /s/vm-smoke-test/ /superadmin /owner-access; do
  code=$(https "https://$ip$route")
  echo "$route: HTTP $code (expected 200)"
  [[ "$code" == 200 ]]
done
trap - ERR
echo "MULTI-SERVICE BOOKING INSTALLED"
echo "Backup: $backup"
