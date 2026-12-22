#!/usr/bin/env bash
set -Eeuo pipefail
cd "$(dirname "$0")"
sql="$PWD/convert.sql"
stack="$HOME/stoclients-supabase"
[[ -s "$sql" && -f "$stack/docker-compose.yml" && -f "$stack/docker-compose.override.yml" ]] || { echo 'STOCLIENTS VM layout not found; no changes made.' >&2; exit 1; }
cd "$stack"
sudo docker compose -f docker-compose.yml -f docker-compose.override.yml exec -T db psql -U postgres -d postgres -v ON_ERROR_STOP=1 < "$sql"
echo 'VAG SERVICE STANDARD READY'
echo 'Open https://stoclients-web.website.yandexcloud.net/s/vag-service-demo/ after deploying the updated frontend.'
