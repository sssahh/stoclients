#!/usr/bin/env bash
# Installs shared studio legal defaults. Additive migration; no publication changes.
set -Eeuo pipefail
umask 077
cd "$(dirname "$0")/../../.."
repo="$PWD"; stack="$HOME/stoclients-supabase"; dest="$stack/volumes/functions/legal-settings"; ip=153.51.190.14
source_file="$repo/deploy/yandex-vm/legal/legal-settings.ts"; generator="$repo/src/StudioLegal.ts"
[[ -f "$stack/docker-compose.yml" && -f "$stack/docker-compose.override.yml" && -f "$stack/.env" && -s "$source_file" && -s "$generator" ]] || { echo 'Expected STOCLIENTS layout not found. No changes made.' >&2; exit 1; }
key=$(sed -n 's/^ANON_KEY=//p' "$stack/.env" | head -n1)
[[ -n "$key" ]] || { echo 'ANON_KEY missing'; exit 1; }
dc(){ (cd "$stack" && sudo docker compose -f docker-compose.yml -f docker-compose.override.yml "$@"); }
sudo -v
old=$(sudo sha256sum "$dest/index.ts" | cut -d' ' -f1)
new=$(sha256sum "$source_file" | cut -d' ' -f1)
[[ "$old" == 5c8f12de9e4844758531b00405638a633d0362c611c7619403ef22e303347667 || "$old" == 877cf0fc544dddb4ed3364fcd38ebbddb52a81c35f604451774f7fbf01315663 || "$old" == "$new" ]] || { echo "Unexpected legal-settings version; no changes made. SHA-256: $old" >&2; exit 1; }
backup=$(mktemp -d "$HOME/stoclients-shared-legal-backup-XXXXXXXX")
sudo cp -a "$dest/index.ts" "$backup/index.ts"
if sudo test -f "$dest/studio-legal.ts"; then sudo cp -a "$dest/studio-legal.ts" "$backup/studio-legal.ts"; fi
rollback(){
 trap - ERR
 echo 'Installation failed. Restoring previous legal function. Existing documents were not modified. The additive column may remain.' >&2
 sudo cp -a "$backup/index.ts" "$dest/index.ts" || true
 if sudo test -f "$backup/studio-legal.ts";then sudo cp -a "$backup/studio-legal.ts" "$dest/studio-legal.ts" || true;else sudo rm -f "$dest/studio-legal.ts" || true;fi
 dc restart functions || true
 exit 1
}
trap rollback ERR
dc exec -T db psql -U postgres -d postgres -v ON_ERROR_STOP=1 < "$repo/deploy/yandex-vm/shared-legal/schema.sql"
sudo install -m 644 "$generator" "$dest/studio-legal.ts"
sudo install -m 644 "$source_file" "$dest/index.ts"
dc restart functions
post(){ curl --connect-to "$ip:443:127.0.0.1:443" -sS --max-time 25 -o /dev/null -w '%{http_code}' -H "apikey: $key" -H "Authorization: Bearer $key" -H 'Content-Type: application/json' --data "$1" "https://$ip/functions/v1/legal-settings"; }
code=''
for attempt in $(seq 1 12); do code=$(post '{"action":"public"}' || true); [[ "$code" == 200 ]] && break; sleep 3; done
echo "Public legal documents: HTTP $code (expected 200)"
[[ "$code" == 200 ]]
code=$(post '{"action":"get"}')
echo "Anonymous document editor: HTTP $code (expected 401/403)"
[[ "$code" =~ ^(401|403)$ ]]
trap - ERR
echo 'STOCLIENTS SHARED LEGAL INSTALLED'
echo 'Publish the new frontend from main via GitHub Actions. Existing published documents were not changed.'
echo "Backup: $backup"
