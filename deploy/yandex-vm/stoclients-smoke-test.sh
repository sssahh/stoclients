#!/usr/bin/env bash
# Run only against the self-hosted STOCLIENTS synthetic test tenant.
set -euo pipefail
cd "$HOME/stoclients-supabase"
KEY=$(sed -n 's/^ANON_KEY=//p' .env)
[ -n "$KEY" ] || { echo "Missing ANON_KEY"; exit 1; }
URL=http://127.0.0.1:8000/functions/v1
api() {
  curl -sS --max-time 150 "$URL/$1" \
    -H "apikey: $KEY" -H "Authorization: Bearer $KEY" \
    -H "Content-Type: application/json" -d "$2"
}
day=$(TZ=Europe/Moscow date -d tomorrow +%F)
availability_payload=$(jq -nc --arg date "$day" '{tenantSlug:"vm-smoke-test",serviceId:"test-wash",date:$date}')
a=$(api get-availability "$availability_payload")
if ! printf '%s' "$a" | jq -e '.timezone=="Europe/Moscow" and ([.slots[]? | select(.available)]|length)>0' >/dev/null; then
  printf '%s\n' "$a" | jq '{code,error,message,timezone}'; exit 1
fi
printf 'PASS availability: %s available intervals\n' "$(printf '%s' "$a" | jq '[.slots[]|select(.available)]|length')"
start=$(printf '%s' "$a" | jq -er '[.slots[]|select(.available)][0].startsAt')
idempotency=$(cat /proc/sys/kernel/random/uuid)
booking_payload=$(jq -nc --arg start "$start" --arg idem "$idempotency" '{tenantSlug:"vm-smoke-test",serviceId:"test-wash",startsAt:$start,customerName:"TEST CLIENT",phone:"0000000000",vehicle:"TEST VEHICLE",idempotencyKey:$idem}')
b=$(api create-booking "$booking_payload")
if ! printf '%s' "$b" | jq -e '.booking.id and .booking.cancellation_token and .booking.status=="confirmed"' >/dev/null; then
  printf '%s\n' "$b" | jq '{code,error,message}'; exit 1
fi
bid=$(printf '%s' "$b" | jq -er '.booking.id')
token=$(printf '%s' "$b" | jq -er '.booking.cancellation_token')
cancel_payload=$(jq -nc --arg id "$bid" --arg token "$token" '{tenantSlug:"vm-smoke-test",bookingId:$id,cancellationToken:$token}')
trap 'api cancel-booking "$cancel_payload" >/dev/null 2>&1 || true' EXIT
echo "PASS create booking"
retry=$(api create-booking "$booking_payload")
printf '%s' "$retry" | jq -e --arg id "$bid" '.booking.id==$id' >/dev/null
echo "PASS idempotency"
busy=$(api get-availability "$availability_payload")
printf '%s' "$busy" | jq -e --arg start "$start" 'any(.slots[]?; .startsAt==$start and .available==false)' >/dev/null
echo "PASS booked interval is unavailable"
cancel=$(api cancel-booking "$cancel_payload")
printf '%s' "$cancel" | jq -e '.ok==true' >/dev/null
trap - EXIT
echo "PASS cancel booking"
again=$(api get-availability "$availability_payload")
printf '%s' "$again" | jq -e --arg start "$start" 'any(.slots[]?; .startsAt==$start and .available==true)' >/dev/null
echo "PASS cancelled interval is available again"
yesterday=$(TZ=Europe/Moscow date -d yesterday +%F)
past_payload=$(jq -nc --arg date "$yesterday" '{tenantSlug:"vm-smoke-test",serviceId:"test-wash",date:$date}')
past=$(api get-availability "$past_payload")
printf '%s' "$past" | jq -e '.slots|type=="array" and length==0' >/dev/null
echo "PASS past dates excluded"
echo "STOCLIENTS SMOKE TEST PASSED"
