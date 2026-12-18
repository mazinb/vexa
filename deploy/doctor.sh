#!/usr/bin/env bash
# doctor — health check for a running self-host Vexa stack (fork turnkey companion).
#
# Checks, in order:
#   1. every compose service's container state (running / healthy)
#   2. the API gateway's /health endpoint
#   3. transcription (STT / whisper) reachability from this host
#   4. token auth: an authenticated GET /bots against the gateway
#
# Exits non-zero if infra or auth fails; transcription problems WARN (the stack runs,
# bots just produce no transcript). Set VEXA_TOKEN to check a specific key; otherwise
# one check token is minted via deploy/compose/bin/provision-token (idempotent user,
# additive token — see that script).
#
# Usage:  make doctor         (from the repo root)
#         VEXA_TOKEN=vxa_... ./deploy/doctor.sh
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
envdir="$root/deploy/compose"
envfile="$envdir/.env"

envv() { sed -n "s/^$1=//p" "$envfile" 2>/dev/null | head -1 | sed -E 's/[[:space:]]+#.*//; s/[[:space:]]+$//'; }

fail=0; warn=0
ok()   { echo "  ✓ $*"; }
bad()  { echo "  ✗ $*"; fail=1; }
meh()  { echo "  ⚠ $*"; warn=1; }

if [ ! -f "$envfile" ]; then
  echo "✗ no $envfile — the stack has never been seeded. Run: make up"
  exit 1
fi

project="$(envv COMPOSE_PROJECT_NAME)"; project="${project:-vexa-v012}"
gw="$(envv API_GATEWAY_HOST_PORT)";     gw="${gw:-18056}"
aport="$(envv ADMIN_API_PORT)";         aport="${aport:-18057}"
stt_url="$(envv TRANSCRIPTION_SERVICE_URL)"
stt_token="$(envv TRANSCRIPTION_SERVICE_TOKEN)"
admin_token="$(envv ADMIN_TOKEN)"

echo "== containers (project: $project) =="
ps_out="$(docker compose -p "$project" -f "$envdir/docker-compose.yml" ps --format '{{.Name}}\t{{.Status}}' 2>/dev/null || true)"
if [ -z "$ps_out" ]; then
  bad "no containers found for project '$project' — is the stack up? (make up)"
else
  while IFS=$'\t' read -r name status; do
    case "$status" in
      *healthy*)  ok "$name: $status" ;;
      *unhealthy*|*Restarting*|*Exited*|*Dead*) bad "$name: $status" ;;
      *)          meh "$name: $status (no healthcheck defined)" ;;
    esac
  done <<<"$ps_out"
fi

echo "== gateway =="
if curl -fsS -m 5 "http://127.0.0.1:${gw}/health" >/dev/null 2>&1; then
  ok "GET http://127.0.0.1:${gw}/health → 200"
else
  bad "gateway /health not reachable on :${gw}"
fi

echo "== transcription (STT) =="
if [ -z "$stt_url" ]; then
  meh "TRANSCRIPTION_SERVICE_URL empty in .env — bots join + record but produce NO transcript"
  meh "  set it (hosted or self-hosted whisper) in deploy/compose/.env, then: make -C deploy/compose up"
elif curl -fsS -m 5 -o /dev/null "${stt_url%/}/v1/models" 2>/dev/null \
  || curl -fsS -m 5 -o /dev/null "${stt_url%/}/" 2>/dev/null; then
  ok "reachable: $stt_url${stt_token:+ (token set)}"
else
  meh "no response from ${stt_url} — bots will transcribe nothing until it is up"
fi

echo "== token auth =="
token="${VEXA_TOKEN:-}"
if [ -z "$token" ]; then
  if [ -z "$admin_token" ]; then
    meh "no ADMIN_TOKEN in .env and VEXA_TOKEN unset — cannot exercise the auth path"
  else
    token="$(ADMIN_TOKEN="$admin_token" ADMIN_API_URL="http://127.0.0.1:${aport}" \
      "$envdir/bin/provision-token" 2>/dev/null || true)"
    [ -n "$token" ] && ok "minted a check token via admin-api :${aport}" \
                    || meh "could not mint a check token (admin-api on :${aport}?)"
  fi
fi
if [ -n "$token" ]; then
  code="$(curl -s -o /dev/null -w '%{http_code}' -m 5 \
    -H "X-API-Key: ${token}" "http://127.0.0.1:${gw}/bots" || true)"
  case "$code" in
    200) ok "GET /bots with X-API-Key → 200" ;;
    *)   bad "GET /bots with X-API-Key → HTTP ${code:-none}" ;;
  esac
fi

echo
if [ "$fail" -eq 1 ]; then echo "doctor: FAIL — see ✗ items above"; exit 1; fi
echo "doctor: OK${warn:+ (with warnings — see ⚠ items above)}"
