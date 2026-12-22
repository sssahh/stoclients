#!/usr/bin/env bash
# Installs negotiated prices without changing studios, accounts, existing appointments or nginx.
set -Eeuo pipefail
umask 077
cd "$(dirname "$0")/../../.."
repo="$PWD"; bundle="$repo/deploy/yandex-vm/price-agreement"; stack="$HOME/stoclients-supabase"
ip=153.51.190.14
[[ -f "$stack/docker-compose.yml" && -f "$stack/docker-compose.override.yml" && -f "$stack/.env" ]] || { echo 'STOCLIENTS stack not found; no changes made.' >&2; exit 1; }
new_create="$repo/deploy/yandex-vm/staff/create-booking.ts"
new_availability="$repo/deploy/yandex-vm/multi-services/get-availability.ts"
for f in "$new_create" "$new_availability" "$bundle/schema.sql" "$bundle/smoke.sql"; do [[ -s "$f" ]] || { echo 'Update files missing; no changes made.' >&2; exit 1; }; done
key=$(sed -n 's/^ANON_KEY=//p' "$stack/.env" | head -n1)
[[ -n "$key" ]] || { echo 'ANON_KEY missing'; exit 1; }
dc(){ (cd "$stack" && sudo docker compose -f docker-compose.yml -f docker-compose.override.yml "$@"); }
sudo -v
# Refuse to overwrite unknown server-side customizations.
check_function(){
 local name="$1" original="$2" next="$3" deployed hash
 deployed="$stack/volumes/functions/$name/index.ts"
 hash=$(sudo sha256sum "$deployed" | cut -d' ' -f1)
 [[ "$hash" == "$original" || "$hash" == "$(sha256sum "$next" | cut -d' ' -f1)" ]] || { echo "Unexpected deployed $name version. No changes made. Share its SHA-256: $hash" >&2; exit 1; }
}
check_function create-booking 7d42ece50a3fa2a363a19db0909554bc0f9d8e76e6376a5114b758bad6202019 "$new_create"
check_function get-availability 4ad6a61c01e62bad2ea618cf5a8b1849f018e67fda803b39efd3fc27d6c2baf7 "$new_availability"
backup=$(mktemp -d "$HOME/stoclients-price-agreement-backup-XXXXXXXX")
for f in create-booking get-availability; do sudo cp -a "$stack/volumes/functions/$f/index.ts" "$backup/$f.ts"; done
changed=0
rollback(){
 trap - ERR
 if [[ "$changed" == 1 ]]; then
  echo 'Installation failed. Restoring previous functions; compatible database migration may remain.' >&2
  for f in create-booking get-availability; do sudo cp -a "$backup/$f.ts" "$stack/volumes/functions/$f/index.ts" || true; done
  dc restart functions || true
 else echo 'Migration or test failed; booking functions were not changed.' >&2
 fi
 exit 1
}
trap rollback ERR
dc exec -T db psql -U postgres -d postgres -v ON_ERROR_STOP=1 < "$bundle/schema.sql"
dc exec -T db psql -U postgres -d postgres -v ON_ERROR_STOP=1 < "$bundle/smoke.sql"
changed=1
sudo install -m 644 "$new_create" "$stack/volumes/functions/create-booking/index.ts"
sudo install -m 644 "$new_availability" "$stack/volumes/functions/get-availability/index.ts"
dc restart functions
post(){ curl --connect-to "$ip:443:127.0.0.1:443" -sS --max-time 25 -o "$backup/$1-check.json" -w '%{http_code}' -H "apikey: $key" -H "Authorization: Bearer $key" -H 'Content-Type: application/json' --data '{}' "https://$ip/functions/v1/$1"; }
for f in create-booking get-availability; do
 code=''; expected=400
 [[ "$f" == create-booking ]] && expected=200
 for attempt in $(seq 1 12); do code=$(post "$f" || true); [[ "$code" == "$expected" ]] && break; sleep 3; done
 echo "$f endpoint: HTTP $code (expected $expected)"
 [[ "$code" == "$expected" ]]
 python3 -c 'import json,sys; assert isinstance(json.load(open(sys.argv[1])).get("error"),str)' "$backup/$f-check.json"
done
trap - ERR
echo 'STOCLIENTS PRICE AGREEMENT INSTALLED'
echo 'Deploy the updated frontend from main via GitHub Actions.'
echo "Backup: $backup"
