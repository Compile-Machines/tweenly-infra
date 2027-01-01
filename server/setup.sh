#!/usr/bin/env bash
# Once, on an empty server with Docker: asks for the settings and starts Tweenly from the published images.
#
#   bash ~/tweenly-live/setup.sh
#
# Moving to another server? Copy .env from the old one into this folder first, then it asks nothing.

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
API_HOST="${API_HOST:-api.tweenly.jianofreo.com}" SITE_HOST="${SITE_HOST:-tweenly.jianofreo.com}"

say() { echo "[setup] $*"; }
die() { say "STOPPED: $*"; exit 1; }
compose() { docker compose --env-file .env --env-file versions.env -f compose.yml "$@"; }

works() { # address
  local i host
  host="$(echo "$1" | cut -d / -f 3)"
  for i in $(seq "${TRIES:-30}"); do
    curl -fs $CURL_OPTIONS -m 10 -o /dev/null --resolve "$host:443:127.0.0.1" "$1" && return 0
    sleep 4
  done
  return 1
}

ask() { # variable, question, secret?
  local value
  [ -z "${!1}" ] || return 0
  if [ "$3" = secret ]; then read -r -s -p "$2: " value && echo; else read -r -p "$2: " value; fi
  value="$(echo "$value" | tr -d "\"' \r")"
  [ -n "$value" ] || die "that was empty. Run this again"
  printf -v "$1" '%s' "$value"
}

write_settings() {
  local name neon='^postgres(ql)?://([^:/@?]+):([^:/@?]+)@([^/@?]+)/[^?]*(\?.*)?$' ssl=require
  say "Pasting works. Passwords and keys are not shown."
  ask NEON_URL "Neon: connection string (postgresql://...)" secret
  [[ "$NEON_URL" =~ $neon ]] || die "the connection string must look like postgresql://USER:PASSWORD@HOST/DATABASE"
  local user="${BASH_REMATCH[2]}" password="${BASH_REMATCH[3]}" host="${BASH_REMATCH[4]}"
  [[ "$NEON_URL" == *sslmode=disable* ]] && ssl=disable # only for tests
  ask ADMIN_EMAIL "Admin login for /admin: email"
  ask ADMIN_PASSWORD "Admin login for /admin: password (at least 12 characters)" secret
  [ "${#ADMIN_PASSWORD}" -ge 12 ] || die "the admin password needs at least 12 characters"
  ask R2_ENDPOINT "R2: S3 API address (https://....r2.cloudflarestorage.com)"
  ask R2_BUCKET "R2: bucket name"
  ask R2_ACCESS_KEY_ID "R2: Access Key ID" secret
  ask R2_SECRET_ACCESS_KEY "R2: Secret Access Key" secret
  R2_ENDPOINT="$(echo "$R2_ENDPOINT" | grep -oE '^https?://[^/]+')" || die "the R2 address must start with https://" # without the bucket

  umask 077
  {
    echo "# The live site. Written by setup.sh. After a change: bash ~/tweenly-live/deploy.sh settings"
    echo "API_HOST=$API_HOST"
    echo "SITE_HOST=$SITE_HOST"
    echo "JOBS_DB_URL=jdbc:postgresql://$host/tweenly_jobs?user=$user&password=$password&sslmode=$ssl"
    echo "MEDIA_DB_URL=jdbc:postgresql://$host/tweenly_media?user=$user&password=$password&sslmode=$ssl"
    for name in INTERNAL_KEY AUTH_SECRET POWER_KEY; do echo "$name=$(openssl rand -hex 32)"; done
    echo "ENGINE_MEM_LIMIT=4g"
    echo "STORAGE_LIMIT_GB=9"
    for name in ADMIN_EMAIL ADMIN_PASSWORD R2_ENDPOINT R2_BUCKET R2_ACCESS_KEY_ID R2_SECRET_ACCESS_KEY; do echo "$name=${!name}"; done
  } >.env.new && mv .env.new .env || die "could not write the settings"
}

main() {
  cd "$HERE" || exit 1
  exec 9>.lock # the same lock as deploy.sh
  flock -n 9 || die "an update is running. Try again later"
  docker compose version >/dev/null 2>&1 || die "Docker is not installed, or this user may not use it"
  touch versions.env
  mkdir -p payment-qr
  [ -z "$(docker ps -q --filter name=^tweenly-)" ] || die "Tweenly runs here already. For changes use deploy.sh"

  local memory free ip pulled
  free="$(df --output=avail -m "$HOME" | tail -n 1 | tr -d ' ')"
  [ "$free" -gt 5000 ] || die "only $free MB of disk space is free, and this needs about 5000"
  memory="$(free -m | awk '/^Mem:/ { print $7 }')"
  [ "$memory" -gt 2500 ] || die "only $memory MB of memory is free, and this needs about 2500"
  ip="${SERVER_IP:-$(curl -fs -m 10 https://checkip.amazonaws.com | tr -d ' \n')}"
  [ -n "$ip" ] && [ "$(getent ahostsv4 "$API_HOST" | awk 'NR==1 { print $1 }')" = "$ip" ] || die "$API_HOST does not point to this server (${ip:-unknown address}) yet. Change it at Hostinger and wait some minutes"

  [ -s .env ] || write_settings
  compose config -q || die "the settings are wrong: $HERE/.env"
  say "downloading"
  for _ in 1 2 3; do compose pull -q && pulled=yes && break; sleep 10; done
  [ "$pulled" = yes ] || die "could not download every image. Are all four packages public on GitHub?"

  say "starting"
  if ! compose up -d --wait --wait-timeout 300 || ! works "https://$API_HOST/api/health"; then
    compose logs --tail=300 >failed.log 2>&1
    compose down >/dev/null 2>&1 # the videos and the certificate stay
    die "it did not start. Its logs: $HERE/failed.log. Fix the problem, then run this again"
  fi
  say "DONE: https://$API_HOST works"
}

main "$@"; exit $?
