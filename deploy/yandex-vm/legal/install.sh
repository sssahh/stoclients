#!/usr/bin/env bash
# Deploy strict legal-document readiness gates only to the STOCLIENTS test VM.
set -Eeuo pipefail
umask 077
cd "$(dirname "$0")/../../.."
repo="$PWD"
bundle="$repo/deploy/yandex-vm/legal"
stack="$HOME/stoclients-supabase"
web=/var/www/stoclients-web-test
api=/etc/nginx/snippets/stoclients-api.conf
ip=153.51.190.14
[[ -d "$repo/node_modules" && -f "$stack/.env" && -d "$web" && -f "$api" && -f "$stack/volumes/functions/create-booking/index.ts" && -f "$stack/volumes/functions/owner-links/index.ts" ]] || { echo 'Test VM layout not found; no changes made.'; exit 1; }
key=$(sed -n 's/^ANON_KEY=//p' "$stack/.env" | head -n1)
[[ -n "$key" ]] || { echo 'ANON_KEY missing'; exit 1; }
dc(){ (cd "$stack" && sudo docker compose -f docker-compose.yml -f docker-compose.override.yml "$@"); }
sudo -v
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
sudo python3 - "$api" "$tmp/api.conf" <<'PY'
from pathlib import Path
import sys
a,b=map(Path,sys.argv[1:])
s=a.read_text()
old='get-availability|create-booking|cancel-booking|superadmin-studios|owner-links'
new=old+'|legal-settings'
if new not in s:
    if s.count(old)!=1:raise SystemExit('Unexpected API snippet, stopped without modifying services.')
    s=s.replace(old,new)
b.write_text(s)
PY
echo 'IMPORTANT: new real bookings and new owner registrations are disabled until approved documents are published.'
sudo docker run --rm --memory=1400m --user "$(id -u):$(id -g)" -e HOME=/tmp \
 -e "VITE_SUPABASE_URL=https://$ip" -e "VITE_SUPABASE_ANON_KEY=$key" \
 -v "$repo:/app" -w /app node:22-bookworm-slim sh -c 'npx --yes pnpm@10 build'
[[ -s dist/index.html ]]
backup="$HOME/stoclients-legal-backup-$(date +%Y%m%d-%H%M%S)"
mkdir "$backup"
sudo cp -a "$web" "$backup/web"
sudo cp -a "$api" "$backup/api.conf"
for f in owner-links create-booking legal-settings;do
 if sudo test -f "$stack/volumes/functions/$f/index.ts";then sudo cp -a "$stack/volumes/functions/$f/index.ts" "$backup/$f.ts";fi
done
if sudo test -f "$stack/volumes/functions/legal-settings/studio-legal.ts";then sudo cp -a "$stack/volumes/functions/legal-settings/studio-legal.ts" "$backup/studio-legal.ts";fi
published=0
rollback(){
 echo 'Legal install failed. Restoring previous functions and interface; existing records are unchanged.'
 sudo cp "$backup/api.conf" "$api" || true
 for f in owner-links create-booking legal-settings;do
  if sudo test -f "$backup/$f.ts";then sudo cp "$backup/$f.ts" "$stack/volumes/functions/$f/index.ts" || true
  else sudo rm -f "$stack/volumes/functions/$f/index.ts" || true;fi
 done
 if sudo test -f "$backup/studio-legal.ts";then sudo cp -a "$backup/studio-legal.ts" "$stack/volumes/functions/legal-settings/studio-legal.ts" || true;else sudo rm -f "$stack/volumes/functions/legal-settings/studio-legal.ts" || true;fi
 if [[ "$published" == 1 ]];then sudo cp -a "$backup/web/." "$web/" || true;fi
 dc restart functions || true
 sudo nginx -t && sudo systemctl reload nginx || true
}
trap 'rollback' ERR
dc exec -T db psql -U postgres -d postgres -v ON_ERROR_STOP=1 < "$bundle/schema.sql"
for f in owner-links create-booking legal-settings;do
 sudo install -d "$stack/volumes/functions/$f"
 sudo install -m 644 "$bundle/$f.ts" "$stack/volumes/functions/$f/index.ts"
done
sudo install -m 644 "$repo/src/StudioLegal.ts" "$stack/volumes/functions/legal-settings/studio-legal.ts"
dc restart functions
python3 "$bundle/smoke.py"
sudo cp "$tmp/api.conf" "$api"
sudo nginx -t
sudo systemctl reload nginx
sleep 3
https(){ curl --connect-to "$ip:443:127.0.0.1:443" -sS --max-time 25 -o /dev/null -w '%{http_code}' "$@"; }
code=$(https -H "apikey: $key" -H "Authorization: Bearer $key" -H 'Content-Type: application/json' --data '{"action":"public"}' "https://$ip/functions/v1/legal-settings")
echo "HTTPS legal documents: HTTP $code (expected 200)"
[[ "$code" == 200 ]]
code=$(https -H "apikey: $key" -H "Authorization: Bearer $key" -H 'Content-Type: application/json' --data '{"action":"get"}' "https://$ip/functions/v1/legal-settings")
echo "Anonymous editor: HTTP $code (expected 401/403)"
[[ "$code" =~ ^(401|403)$ ]]
published=1
sudo cp -a dist/. "$web/"
for route in /superadmin /owner-access /s/vm-smoke-test/;do
 code=$(https "https://$ip$route")
 echo "$route: HTTP $code (expected 200)"
 [[ "$code" == 200 ]]
done
trap - ERR
echo 'LEGAL READINESS GATE INSTALLED'
echo 'Configure and review platform and studio documents before accepting personal data.'
echo "Backup: $backup"
