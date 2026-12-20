#!/usr/bin/env python3
"""Read-only deployment gate: use the VM's anonymous, not privileged, JWT."""
import base64
import json
import os
import sys
import urllib.error
import urllib.request

API = os.environ.get("VITE_SUPABASE_URL", "")
ORIGIN = os.environ.get("STOCLIENTS_WEB_ORIGIN", "")
KEY = os.environ.get("VITE_SUPABASE_ANON_KEY", "")

def fail(message):
    sys.exit(message)

if API != "https://153.51.190.14" or ORIGIN != "https://stoclients-web.website.yandexcloud.net":
    fail("Unexpected production endpoints.")
try:
    payload = KEY.split(".")[1]
    claims = json.loads(base64.urlsafe_b64decode(payload + "=" * (-len(payload) % 4)))
    if claims.get("role") != "anon":
        fail("STOCLIENTS_VM_ANON_KEY must be the VM's ANON_KEY (never SERVICE_ROLE_KEY).")
except (IndexError, ValueError, UnicodeError):
    fail("Add the current VM's ANON_KEY as STOCLIENTS_VM_ANON_KEY in GitHub Actions secrets.")

class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None

opener = urllib.request.build_opener(NoRedirect)
def request(path, method, headers, data=None, allowed=(200,)):
    req = urllib.request.Request(API + path, headers=headers, data=data, method=method)
    try:
        with opener.open(req, timeout=30) as resp:
            status, received, body = resp.status, resp.headers, resp.read(100000)
    except urllib.error.HTTPError as error:
        status, received, body = error.code, error.headers, b""
    except (OSError, urllib.error.URLError):
        fail(f"{method} {path}: connection or TLS failure")
    if status not in allowed:
        fail(f"{method} {path}: unexpected HTTP {status}")
    if received.get("Access-Control-Allow-Origin") not in ("*", ORIGIN):
        fail(f"{method} {path}: missing/mismatched CORS origin")
    return received, body

def preflight(path, method, requested):
    response, _ = request(path, "OPTIONS", {
        "Origin": ORIGIN,
        "Access-Control-Request-Method": method,
        "Access-Control-Request-Headers": ", ".join(requested),
    }, allowed=(200, 204))
    methods = {v.strip().upper() for v in response.get("Access-Control-Allow-Methods", "").split(",")}
    headers = {v.strip().lower() for v in response.get("Access-Control-Allow-Headers", "").split(",")}
    if method not in methods and "*" not in methods:
        fail(f"OPTIONS {path}: CORS does not allow {method}")
    missing = [v for v in requested if v.lower() not in headers and (v.lower() == "authorization" or "*" not in headers)]
    if missing:
        fail(f"OPTIONS {path}: CORS missing headers {', '.join(missing)}")
    print(f"PASS CORS {method} {path}")

common = ["apikey", "authorization", "x-client-info", "content-type"]
preflight("/auth/v1/token?grant_type=password", "POST", common + ["x-supabase-api-version"])
preflight("/auth/v1/user", "GET", common + ["x-supabase-api-version"])
preflight("/rest/v1/tenants", "GET", ["apikey", "authorization", "x-client-info", "accept-profile"])
preflight("/rest/v1/tenants", "PATCH", common + ["content-profile", "prefer"])
preflight("/storage/v1/object/studio-media/cors-probe", "POST", common + ["x-upsert", "cache-control"])
for fn in ("get-availability", "create-booking", "cancel-booking", "superadmin-studios", "owner-links", "legal-settings"):
    preflight("/functions/v1/" + fn, "POST", common)

auth_headers = {"Origin": ORIGIN, "apikey": KEY, "Authorization": "Bearer " + KEY, "Content-Type": "application/json"}
request("/rest/v1/tenants?select=id&limit=0", "GET", auth_headers)
_, body = request("/functions/v1/legal-settings", "POST", auth_headers, b'{"action":"public"}')
try:
    result = json.loads(body)
    assert "platformReady" in result and "ready" in result
except (ValueError, AssertionError, TypeError):
    fail("VM legal-settings response does not match the current release.")
print("PASS: verified the VM API and legal endpoint; no records were created.")
