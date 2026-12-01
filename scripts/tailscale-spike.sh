#!/usr/bin/env bash
# Records real api.tailscale.com responses for PorttyKit's fixtures and the Phase 2 spike findings.
#
#   scripts/tailscale-spike.sh capture
#   scripts/tailscale-spike.sh check-rejected
#   scripts/tailscale-spike.sh verify-redaction FILE...
#
# Secrets live only in this Mac's login keychain (service app.portty.mobile.spike). They are read into
# shell variables and handed to curl on stdin, so none appears in a process argument list, a file in the
# repo or this script's output. Raw responses go only to build/tailscale-raw/ (gitignored); committed
# fixtures are written after field-level redaction. Never run this with `set -x`.
set -euo pipefail
umask 077

ROOT=$(cd "$(dirname "$0")/.." && pwd)
RAW="$ROOT/build/tailscale-raw"
FIXTURES="$ROOT/PorttyKit/Tests/PorttyKitTests/Fixtures/tailscale"
SERVICE=app.portty.mobile.spike
API=https://api.tailscale.com/api/v2

keychain() { security find-generic-password -s "$SERVICE" -a "$1" -w; }

# Redacts one raw response into a fixture. Personal strings become synthetic values of the same JSON type;
# any string under a key this program does not know is replaced too, so an unexpected field fails closed.
read -r -d '' REDACT_PY <<'PY' || true
import json, sys

src, dst = sys.argv[1:3]
SYNTHETIC_KEYS = {"machineKey", "nodeKey", "tailnetLockKey", "description", "access_token", "userId"}
KEEP_STRINGS = {"os", "expires", "created", "lastSeen", "token_type", "scope", "clientVersion", "keyType", "scopes"}

def route_list(v):
    return ["redacted"] * len(v) if isinstance(v, list) else "redacted"

def device(d, i):
    out = {}
    for k, v in d.items():
        if k == "name" and isinstance(v, str):
            out[k] = f"mac-{i}.tailnet.invalid" + ("." if v.endswith(".") else "")
        elif k == "hostname" and isinstance(v, str):
            out[k] = f"mac-{i}"
        elif k in ("id", "nodeId"):
            out[k] = i if isinstance(v, int) else f"redacted-{i}"
        elif k == "user" and isinstance(v, str):
            out[k] = "user@example.invalid"
        elif k == "addresses" and isinstance(v, list):
            out[k] = [f"100.64.0.{(i * 8 + j) % 250 + 1}" for j in range(len(v))]
        elif k in ("advertisedRoutes", "enabledRoutes"):
            out[k] = route_list(v)
        elif k == "tags" and isinstance(v, list):
            out[k] = [f"tag:redacted-{j + 1}" for j in range(len(v))]
        else:
            out[k] = walk(v, k)
    return out

def walk(v, key=None):
    if isinstance(v, dict):
        if key == "capabilities":
            return {k: ([f"tag:redacted-{j + 1}" for j in range(len(x))] if k == "tags" and isinstance(x, list) else walk(x, k)) for k, x in v.items()}
        if key == "clientConnectivity":
            return {k: (route_list(x) if k == "endpoints" else walk(x, k)) for k, x in v.items()}
        return {k: walk(x, k) for k, x in v.items()}
    if isinstance(v, list):
        return [walk(x, key) for x in v]
    if isinstance(v, str):
        return v if key in KEEP_STRINGS or v == "" else "redacted"
    return v

data = json.load(open(src))
if key_names := SYNTHETIC_KEYS & set(data):
    for k in key_names:
        data[k] = "redacted"
if isinstance(data.get("devices"), list):
    data["devices"] = [device(d, i + 1) for i, d in enumerate(data["devices"])]
    rest = {k: walk(v, k) for k, v in data.items() if k != "devices"}
    data = {"devices": data["devices"], **rest}
else:
    data = walk(data)
with open(dst, "w") as f:
    json.dump(data, f, indent=2, sort_keys=True)
    f.write("\n")
PY

read -r -d '' STATS_PY <<'PY' || true
import json, sys
devices = json.load(open(sys.argv[1])).get("devices", [])
oses = sorted({d.get("os", "<missing>") for d in devices})
has_ctrl = any("connectedToControl" in d for d in devices)
has_seen = any("lastSeen" in d for d in devices)
online = "both" if has_ctrl and has_seen else "connectedToControl" if has_ctrl else "lastSeen" if has_seen else "neither"
macs = sum(1 for d in devices if str(d.get("os", "")).lower() == "macos" and not d.get("tags") and d.get("isExternal") is not True)
print("A3 os " + ",".join(oses))
print("A5 online " + online)
print(f"MACS {macs} of {len(devices)} devices")
PY

# Prints the top-level keys of a body and any error value (messages carry no secret).
read -r -d '' ERRKEYS_PY <<'PY' || true
import json, sys
try:
    body = json.load(open(sys.argv[1]))
except Exception:
    print("  body not JSON")
    sys.exit(0)
if isinstance(body, dict):
    print("  keys " + ",".join(sorted(body)))
    for k in ("error", "message", "error_description"):
        if k in body:
            print(f"  {k} {body[k]}")
else:
    print(f"  body is {type(body).__name__}")
PY

# curl STATUS: the HTTP code, or 000 when curl itself failed. Headers and bodies arrive on stdin.
status_of() { # out-file, then curl args
    local out=$1; shift
    curl -sS --max-time 30 -o "$out" -w '%{http_code}' "$@" 2>/dev/null || true
}

mint_token() { # prints the status; writes $RAW/oauth-token.json
    local id secret body
    id=$(keychain tailscale-oauth-id); secret=$(keychain tailscale-oauth-secret)
    body=$(printf '%s\n%s\n' "$id" "$secret" | python3 -I -c '
import sys, urllib.parse
i, s = sys.stdin.read().split("\n")[:2]
print(urllib.parse.urlencode({"client_id": i, "client_secret": s, "grant_type": "client_credentials", "scope": "devices:core:read"}))')
    printf '%s' "$body" | status_of "$RAW/oauth-token.json" -X POST --data @- "$API/oauth/token"
}

bearer_get() { # token, url, out-file
    printf 'Authorization: Bearer %s\n' "$1" | status_of "$3" -H @- "$2"
}

access_token() {
    python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1])).get("access_token",""))' "$RAW/oauth-token.json"
}

verify_redaction() {
    [ $# -ge 1 ] || { echo "usage: $0 verify-redaction FILE..." >&2; exit 2; }
    local host=${PORTTY_TEST_HOST:-}
    [ -n "$host" ] || host=$(tailscale status --json | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["Self"]["DNSName"].rstrip("."))')
    local oauth_id; oauth_id=$(keychain tailscale-oauth-id)
    HOST=$host OAUTH_ID=$oauth_id USERNAME_=$(id -un) FULLNAME=$(id -F) python3 -I -c '
import os, re, sys
labels = os.environ["HOST"].split(".")
needles = {  # rule -> (regex, flags)
    "ts.net name": r"\.ts\.net",
    "tailnet label": r"(?<![A-Za-z0-9])" + re.escape(labels[1]) + r"(?![A-Za-z0-9])" if len(labels) > 1 else None,
    "host label": re.escape(labels[0]),
    "login name": r"(?<![A-Za-z0-9])" + re.escape(os.environ["USERNAME_"]) + r"(?![A-Za-z0-9])",
    "tskey prefix": r"tskey-",
    "oauth client id": re.escape(os.environ["OAUTH_ID"]),
}
for w in os.environ["FULLNAME"].split():
    if len(w) > 2:
        needles["full-name word"] = r"(?<![A-Za-z0-9])" + re.escape(w) + r"(?![A-Za-z0-9])"
bad = False
for path in sys.argv[1:]:
    text = open(path, encoding="utf-8").read()
    for rule, rx in needles.items():
        if rx and re.search(rx, text, re.I):
            print(f"FAIL {path}: {rule}"); bad = True
    for m in re.finditer(r"(?<![0-9.])(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})(?![0-9.])", text):
        if m.groups()[:3] != ("100", "64", "0"):
            print(f"FAIL {path}: IPv4 outside 100.64.0.0/24 at line {text[:m.start()].count(chr(10)) + 1}"); bad = True
sys.exit(1 if bad else 0)
' "$@" && echo "REDACTION OK"
}

capture() {
    mkdir -p "$RAW" "$FIXTURES"; chmod 700 "$RAW"
    local s1 s2 s3 s4 tok apikey keyid
    s1=$(mint_token); echo "STATUS oauth-token $s1"
    s2=000; s3=000; s4=skipped
    if [ "$s1" = 200 ]; then
        tok=$(access_token)
        s2=$(bearer_get "$tok" "$API/tailnet/-/devices" "$RAW/devices-oauth.json")
    fi
    echo "STATUS devices-oauth $s2"
    apikey=$(keychain tailscale-apikey)
    s3=$(bearer_get "$apikey" "$API/tailnet/-/devices" "$RAW/devices-apikey.json"); echo "STATUS devices-apikey $s3"
    # A1: tskey-api-<id>-<secret>; the id is the only part sent anywhere other than the Authorization header.
    if keyid=$(printf '%s' "$apikey" | sed -nE 's/^tskey-api-([^-]+)-.+$/\1/p') && [ -n "$keyid" ]; then
        echo "A1 parse yes"
        s4=$(bearer_get "$apikey" "$API/tailnet/-/keys/$keyid" "$RAW/key.json")
    else
        echo "A1 parse no"
    fi
    echo "STATUS key-lookup $s4"
    [ "$s2" = 200 ] && python3 -I -c "$STATS_PY" "$RAW/devices-oauth.json"
    [ "$s3" = 200 ] && { echo "api-key list:"; python3 -I -c "$STATS_PY" "$RAW/devices-apikey.json"; }

    # Fixtures are written per call, only after redaction and verify-redaction succeed.
    local pairs=("$s1 oauth-token.json oauth-token.json" "$s2 devices-oauth.json devices.json" "$s4 key.json key.json")
    local p st raw name tmp
    for p in "${pairs[@]}"; do
        read -r st raw name <<<"$p"
        if [ "$st" != 200 ]; then echo "NOT WRITTEN $name (call returned $st)"; continue; fi
        tmp="$RAW/$name.redacted"
        python3 -I -c "$REDACT_PY" "$RAW/$raw" "$tmp"
        if verify_redaction "$tmp" >/dev/null; then mv "$tmp" "$FIXTURES/$name"; echo "WROTE $name"
        else rm -f "$tmp"; echo "NOT WRITTEN $name (verify-redaction failed)"; fi
    done
}

check_rejected() {
    mkdir -p "$RAW"; chmod 700 "$RAW"
    local s tok
    s=$(mint_token); echo "STATUS oauth-token $s"; python3 -I -c "$ERRKEYS_PY" "$RAW/oauth-token.json"
    if [ "$s" = 200 ]; then
        tok=$(access_token)
        s=$(bearer_get "$tok" "$API/tailnet/-/devices" "$RAW/devices-oauth.json")
    else
        s=skipped
    fi
    echo "STATUS devices-oauth $s"; [ "$s" = skipped ] || python3 -I -c "$ERRKEYS_PY" "$RAW/devices-oauth.json"
    s=$(bearer_get "$(keychain tailscale-apikey)" "$API/tailnet/-/devices" "$RAW/devices-apikey.json")
    echo "STATUS devices-apikey $s"; python3 -I -c "$ERRKEYS_PY" "$RAW/devices-apikey.json"
}

case "${1:-}" in
    capture) capture ;;
    check-rejected) check_rejected ;;
    verify-redaction) shift; verify_redaction "$@" ;;
    *) echo "usage: $0 capture | check-rejected | verify-redaction FILE..." >&2; exit 2 ;;
esac
