#!/usr/bin/env bash
# status-key-check.sh — is the Status API key in ~/.plaiiin/status-server/env alive?
#
# Read-only. Calls GET /api/user/profile, then GET /api/status/summary, and prints exactly
# one verdict line with the fix. Never prints the key.
#
#   bash "${CLAUDE_PLUGIN_ROOT}/scripts/status-key-check.sh"
#
# Variables already set in the environment win over the file; the file fills in the rest.
# STATUS_ENV_FILE overrides the file's location.
#
# Exit codes:
#   0  OK — key works, account holds a Status role, the board answers
#   2  no env file and no STATUS_URL / STATUS_API_KEY
#   3  401 Invalid API key — revoked or never existed
#   4  401 User not found — the key's owner no longer resolves
#   5  403 — the account has no Status role
#   6  302 to login, or a 200 that is not JSON — wrong path, wrong STATUS_URL or a missing parameter
#   7  network failure — DNS, TLS, refused, timeout
#   8  anything else — an unexpected status or an error body

set -u

ENV_FILE="${STATUS_ENV_FILE:-$HOME/.plaiiin/status-server/env}"

verdict() { # code, text
  printf '%s\n' "$2"
  exit "$1"
}

# Load the env file without letting it override variables the caller already set.
pre_url="${STATUS_URL-}"
pre_key="${STATUS_API_KEY-}"
if [ -f "$ENV_FILE" ]; then
  set -a
  # shellcheck disable=SC1090
  . "$ENV_FILE" >/dev/null 2>&1
  set +a
fi
[ -n "$pre_url" ] && STATUS_URL="$pre_url"
[ -n "$pre_key" ] && STATUS_API_KEY="$pre_key"
STATUS_URL="${STATUS_URL%/}"
MINT="sign in at ${STATUS_URL:-your Status server} → your name, bottom left → Account → API Keys card → Create; paste the key into $ENV_FILE as STATUS_API_KEY="

if [ -z "${STATUS_URL-}" ] || [ -z "${STATUS_API_KEY-}" ]; then
  missing=""
  [ -z "${STATUS_URL-}" ] && missing="STATUS_URL"
  [ -z "${STATUS_API_KEY-}" ] && missing="${missing:+$missing and }STATUS_API_KEY"
  if [ -f "$ENV_FILE" ]; then
    verdict 2 "NO KEY: $ENV_FILE exists but sets no $missing. Fix: add it there (for a key: $MINT)."
  fi
  verdict 2 "NO KEY: no $ENV_FILE and no $missing in the environment. Fix: create the file with STATUS_URL=… and STATUS_API_KEY=… (chmod 600); for a key: $MINT."
fi

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# get <path> → sets CODE, BODY, WHERE (redirect target), CURL_RC, CURL_ERR
get() {
  local out
  out="$(curl -sS -o "$TMP/body" -w '%{http_code} %{redirect_url}' --max-time 20 \
    -H "X-API-Key: $STATUS_API_KEY" -H 'Accept: application/json' \
    "$STATUS_URL$1" 2>"$TMP/err")"
  CURL_RC=$?
  CODE="${out%% *}"
  WHERE="${out#* }"
  BODY="$(cat "$TMP/body" 2>/dev/null)"
  CURL_ERR="$(head -1 "$TMP/err" 2>/dev/null)"
}

# The error string of a body such as {"error":"Invalid API key"} or {"error":{"message":…}}.
error_of() {
  printf '%s' "$1" | python3 -c '
import json, sys
try:
    d = json.load(sys.stdin)
except Exception:
    sys.exit(0)
if isinstance(d, dict) and "error" in d:
    e = d["error"]
    if isinstance(e, dict):
        e = e.get("message") or e.get("code") or json.dumps(e)
    print(e if e not in (None, "") else "(error with no message)")
' 2>/dev/null
}

# A short body excerpt for the unexpected cases, never longer than one line.
excerpt() { printf '%s' "$1" | tr '\n' ' ' | cut -c1-160; }

classify() { # path — exits on any failure
  local path="$1" err
  if [ "$CURL_RC" -ne 0 ] || [ "$CODE" = "000" ]; then
    verdict 7 "NETWORK: GET $STATUS_URL$path failed before any HTTP answer (curl $CURL_RC: ${CURL_ERR:-no detail}). Fix: check STATUS_URL, DNS, VPN and that the server is up; the key was never tested."
  fi
  err="$(error_of "$BODY")"
  case "$CODE" in
    401)
      case "$err" in
        *"Invalid API key"*)
          verdict 3 "401 Invalid API key on $path: the key in $ENV_FILE is revoked or never existed. Fix: mint a new one — $MINT" ;;
        *"User not found"*)
          verdict 4 "401 User not found on $path: the key is valid but its owner no longer resolves (identity directory re-imported). Fix: mint a new key while signed in as a current user — $MINT" ;;
        *)
          verdict 8 "401 on $path with ${err:+error \"$err\"}${err:-no error body}: the X-API-Key header did not arrive or was not accepted. Fix: check a proxy is not stripping it; otherwise mint a new key — $MINT" ;;
      esac ;;
    403)
      verdict 5 "403 on $path: the key works but its account holds no Status role. Fix: ask a Status admin to grant one (Settings ▸ Users); a new key will not help." ;;
    301|302|303|307|308)
      verdict 6 "$CODE → ${WHERE:-?} on $path: not a key problem. The request fell outside /api/** (wrong STATUS_URL — e.g. a trailing path — or a proxy rewrite) or a required query parameter is missing/misspelled. Fix: check STATUS_URL and the path first, per the status-server-api skill." ;;
  esac
  if [ "$CODE" != "200" ]; then
    verdict 8 "HTTP $CODE on $path${err:+: error \"$err\"}${err:-: $(excerpt "$BODY")}. Fix: not an auth failure this script recognises — read the server's logs or status before blaming the key."
  fi
  if ! printf '%s' "$BODY" | python3 -c 'import json,sys; json.load(sys.stdin)' >/dev/null 2>&1; then
    verdict 6 "200 but not JSON on $path ($(excerpt "$BODY" | cut -c1-40)…): the web app answered, not the API — STATUS_URL carries a path (e.g. /app) or a proxy rewrites /api. Fix: set STATUS_URL to the bare origin, e.g. https://status.example.com."
  fi
  if [ -n "$err" ]; then
    verdict 8 "ERROR BODY on $path (HTTP 200): \"$err\". A body with \"error\" is a failure, never an empty result. Fix: report it; do not read it as an empty board."
  fi
}

get /api/user/profile
classify /api/user/profile
WHO="$(printf '%s' "$BODY" | python3 -c '
import json, sys
try:
    d = json.load(sys.stdin)
except Exception:
    print("?|?|"); sys.exit(0)
name = d.get("name") or "?"
email = d.get("email") or "?"
roles = ",".join(d.get("roles") or [])
print(f"{name}|{email}|{roles}")
' 2>/dev/null)"
WHO="${WHO:-?|?|}"
NAME="${WHO%%|*}"; REST="${WHO#*|}"; EMAIL="${REST%%|*}"; ROLES="${REST#*|}"

get /api/status/summary
classify /api/status/summary

verdict 0 "OK: key works as $NAME <$EMAIL>, roles ${ROLES:-none listed}; /api/status/summary answered 200 at $STATUS_URL."
