#!/usr/bin/env bash
# Add only a presentation studio; no account or bookable service is provisioned.
set -Eeuo pipefail
cd "$(dirname "$0")"
sql="$PWD/seed.sql"
stack="$HOME/stoclients-supabase"
[[ -s "$sql" && -f "$stack/docker-compose.yml" && -f "$stack/docker-compose.override.yml" ]] || {
  echo 'STOCLIENTS VM layout not found. No changes were made.' >&2; exit 1;
}
cd "$stack"
sudo docker compose -f docker-compose.yml -f docker-compose.override.yml exec -T db psql -U postgres -d postgres -v ON_ERROR_STOP=1 < "$sql"
echo 'VAG SERVICE DEMO READY'
echo 'After the frontend containing DemoStudio is deployed to Yandex Object Storage, open:'
echo 'https://stoclients-web.website.yandexcloud.net/s/vag-service-demo/'
echo 'Demo only. No bookings, no passwords, no personal data collected.'
