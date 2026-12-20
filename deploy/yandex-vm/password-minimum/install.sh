#!/usr/bin/env bash
# Update only password minimums; no database migrations or user modifications.
set -Eeuo pipefail
umask 077
cd "$(dirname "$0")/../../.."
repo="$PWD"
bundle="$repo/deploy/yandex-vm/password-minimum"
stack="$HOME/stoclients-supabase"
web=/var/www/stoclients-web-test
fn="$stack/volumes/functions/owner-links/index.ts"
[[ -d "$repo/node_modules" && -f "$stack/.env" && -f "$stack/docker-compose.override.yml" && -d "$web" && -f "$fn" ]] || { echo 'Existing VM layout not found; no changes made.'; exit 1; }
key=$(sed -n 's/^ANON_KEY=//p' "$stack/.env" | head -n1)
[[ -n "$key" ]]
sudo -v
dc(){ (cd "$stack" && sudo docker compose -f docker-compose.yml -f docker-compose.override.yml "$@"); }
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
python3 "$bundle/configure.py" "$stack/docker-compose.yml" "$stack/docker-compose.override.yml" "$tmp"
# Preserve the deployed function's legal checks and other customizations.
sudo python3 - "$fn" "$tmp/owner-links.ts" <<'PY'
from pathlib import Path
import sys
s=Path(sys.argv[1]).read_text()
if 'legal_document_versions' not in s and 'legal_settings' not in s and 'platformReady' not in s:
    # The legal implementation references legal data through its own SQL helpers.
    if 'legal' not in s: raise SystemExit('Expected the deployed legal owner-links implementation.')
if s.count('x.length >= 12') == 1:
    s=s.replace('x.length >= 12','x.length >= 8').replace('от 12 символов','от 8 символов')
elif s.count('x.length >= 8') != 1:
    raise SystemExit('Unexpected owner-links password rule; no changes made.')
Path(sys.argv[2]).write_text(s)
PY
# Prepare the IP fallback UI before modifying live services.
sudo docker run --rm --memory=1400m --user "$(id -u):$(id -g)" -e HOME=/tmp \
 -e VITE_SUPABASE_URL=https://153.51.190.14 -e "VITE_SUPABASE_ANON_KEY=$key" \
 -v "$repo:/app" -w /app node:22-bookworm-slim sh -c 'npx --yes pnpm@10 build'
[[ -s dist/index.html ]]
backup=$(mktemp -d "$HOME/stoclients-password-backup.XXXXXX")
sudo cp -a "$stack/docker-compose.yml" "$stack/docker-compose.override.yml" "$fn" "$backup/"
sudo cp -a "$web" "$backup/web"
changed=0
published=0
rollback(){
  echo 'Password policy update failed; restoring previous files and service settings.'
  if [[ "$changed" == 1 ]]; then
    sudo cp -a "$backup/docker-compose.yml" "$backup/docker-compose.override.yml" "$stack/" || true
    sudo cp -a "$backup/index.ts" "$fn" || true
    dc up -d --no-deps auth || true
    dc restart functions || true
  fi
  if [[ "$published" == 1 ]]; then sudo cp -a "$backup/web/." "$web/" || true; fi
}
trap rollback ERR
changed=1
sudo cp "$tmp/docker-compose.yml" "$tmp/docker-compose.override.yml" "$stack/"
# Inspect only the expected setting, never print the full config (contains secrets).
dc config --format json | python3 -c 'import json,sys; v=json.load(sys.stdin)["services"]["auth"]["environment"].get("GOTRUE_PASSWORD_MIN_LENGTH"); assert str(v)=="8"; print("Compose password minimum: 8")'
sudo install -m 644 "$tmp/owner-links.ts" "$fn"
dc up -d --no-deps --wait --wait-timeout 120 auth
dc restart functions
[[ "$(dc exec -T auth printenv GOTRUE_PASSWORD_MIN_LENGTH | tr -d '\r\n')" == 8 ]]
for i in {1..20}; do
 status=$(curl -sS --max-time 10 -o /dev/null -w '%{http_code}' -X OPTIONS -H 'Origin: https://stoclients-web.website.yandexcloud.net' -H 'Access-Control-Request-Method: POST' http://127.0.0.1:8000/functions/v1/owner-links || true)
 [[ "$status" =~ ^(200|204)$ ]] && break
 sleep 2
done
[[ "$status" =~ ^(200|204)$ ]]
published=1
sudo cp -a dist/. "$web/"
trap - ERR
echo 'PASSWORD MINIMUM 8 INSTALLED'
echo "Backup: $backup"
echo 'Run GitHub Actions to publish the updated interface to Object Storage.'
