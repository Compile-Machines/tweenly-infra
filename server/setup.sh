#!/usr/bin/env bash
# Once: moves the live server from the old version (JianoFreo/tweenly, in ~/tweenly) to ready images. On the server:
#
#   bash ~/tweenly-live/setup.sh
#
# The new version gets its own databases, storage and keys, and starts next to the old one. Then it takes over the address, and
# the old one moves to OLD_HOST. If anything goes wrong, the old one keeps its address or gets it back. Nothing is deleted.

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OLD="${OLD:-$HOME/tweenly}"
API_HOST="${API_HOST:-api.tweenly.jianofreo.com}" SITE_HOST="${SITE_HOST:-tweenly.jianofreo.com}"
OLD_HOST="${OLD_HOST:-infiniteflow.jianofreo.com}"
SERVICES="media-service engine job-service bff"

say() { echo "[setup] $*"; }
die() { say "STOPPED: $*"; exit 1; }
in_old() { (cd "$OLD" && docker compose -f infra/docker-compose.yml -f infra/docker-compose.prod.yml "$@"); }
compose() { docker compose --env-file .env --env-file versions.env -f compose.yml "$@"; }
old_value() { sed -n "s/^$1=//p" "$OLD/infra/.env" | tail -n 1 | tr -d '\r'; }

works() { # address
  local i host
  host="$(echo "$1" | cut -d / -f 3)"
  for i in $(seq "${TRIES:-30}"); do
    curl -fs $CURL_OPTIONS -m 10 -o /dev/null --resolve "$host:443:127.0.0.1" "$1" && return 0
    sleep 4
  done
  say "$1 does not work"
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

# The admin login, alerts and price of the old version, but its own databases and keys
write_settings() {
  local jobs media name
  jobs="$(old_value JOBS_DB_URL)" media="$(old_value MEDIA_DB_URL)"
  case "$jobs" in */jobs_db\?*) ;; *) die "JOBS_DB_URL in the old settings does not end with /jobs_db" ;; esac
  case "$media" in */media_db\?*) ;; *) die "MEDIA_DB_URL in the old settings does not end with /media_db" ;; esac
  say "Pasting works. What you paste for the two keys is not shown."
  ask PAGES_HOST "Cloudflare Pages address (something.pages.dev)"
  ask R2_ENDPOINT "R2: S3 API address (https://....r2.cloudflarestorage.com)"
  ask R2_BUCKET "R2: bucket name"
  ask R2_ACCESS_KEY_ID "R2: Access Key ID" secret
  ask R2_SECRET_ACCESS_KEY "R2: Secret Access Key" secret
  PAGES_HOST="$(echo "$PAGES_HOST" | sed -E 's#^https?://##; s#/.*$##')"
  R2_ENDPOINT="$(echo "$R2_ENDPOINT" | grep -oE '^https?://[^/]+')" || die "the R2 address must start with https://" # without the bucket

  umask 077
  {
    echo "# The live site. Written by setup.sh. After a change: bash ~/tweenly-live/deploy.sh settings"
    echo "API_HOST=$API_HOST"
    echo "SITE_HOST=$SITE_HOST"
    echo "PAGES_HOST=$PAGES_HOST"
    echo "JOBS_DB_URL=${jobs/\/jobs_db\?//tweenly_jobs?}"
    echo "MEDIA_DB_URL=${media/\/media_db\?//tweenly_media?}"
    for name in INTERNAL_KEY AUTH_SECRET POWER_KEY; do echo "$name=$(openssl rand -hex 32)"; done
    echo "ENGINE_MEM_LIMIT=4g"
    echo "STORAGE_LIMIT_GB=9"
    for name in R2_ENDPOINT R2_BUCKET R2_ACCESS_KEY_ID R2_SECRET_ACCESS_KEY; do echo "$name=${!name}"; done
    grep -E '^(ADMIN_|TELEGRAM_|BREVO_|EMAIL_|PRO_PRICE_)' "$OLD/infra/.env" | tr -d '\r'
  } >.env.new && mv .env.new .env || die "could not write the settings"
}

put_back() {
  compose logs --tail=300 >failed.log 2>&1
  compose stop >/dev/null 2>&1
  say "$1. Its logs: $HERE/failed.log"
  if [ "$SWITCHED" = yes ]; then
    say "starting the old version again"
    in_old start caddy >/dev/null 2>&1
    works "https://$SITE_HOST/api/health" || die "the old version did not start either. Look at the server"
  fi
  die "the old version is running. Fix the problem, then run this again"
}

# So that the new Caddy can reach the old website. This stays, also after the server slept
connect_old() {
  local website network
  website="$(in_old ps -q frontend)"
  network="$(docker inspect -f '{{range $name, $_ := .NetworkSettings.Networks}}{{$name}}{{end}}' "$(compose ps -q bff)")"
  [ -n "$website" ] && [ -n "$network" ] || return 1
  docker inspect -f '{{range $name, $_ := .NetworkSettings.Networks}}{{println $name}}{{end}}' "$website" | grep -qxF -- "$network" && return 0
  docker network connect "$network" "$website"
}

# Its links in emails and its CORS rule must use the new address. Its website restarts too: nginx looks up
# the backend only when it starts. Running videos continue
move_old() {
  local settings="$OLD/infra/.env"
  [ -f "$settings.before-move" ] || cp -p "$settings" "$settings.before-move" || return 1
  sed -i '/^FRONTEND_URL=/d' "$settings" && printf '\nFRONTEND_URL=https://%s\n' "$OLD_HOST" >>"$settings" || return 1
  in_old up -d --no-build --no-deps backend >/dev/null 2>&1 && in_old restart frontend >/dev/null 2>&1 || return 1
  works "https://$OLD_HOST/api/health"
}

old_is_busy() {
  local count
  count="$(in_old exec -T job-service curl -fs -m 10 http://localhost:8081/admin/overview </dev/null 2>/dev/null | grep -o '"processing":[0-9]*' | cut -d : -f 2)"
  [ "${count:-0}" -gt 0 ]
}

main() {
  cd "$HERE" || exit 1
  exec 9>.lock # the same lock as deploy.sh
  flock -n 9 || die "an update is running. Try again later"
  SWITCHED=no
  touch versions.env
  mkdir -p payment-qr

  [ -f "$OLD/infra/.env" ] || die "$OLD/infra/.env is missing"
  [ -n "$(in_old ps -q --status running caddy 2>/dev/null)" ] || die "the old version is not running. Either this was done already, or it needs repair first"
  local memory free ip pulled works_pages
  free="$(df --output=avail -m "$HOME" | tail -n 1 | tr -d ' ')"
  [ "$free" -gt 5000 ] || die "only $free MB of disk space is free, and this needs about 5000. Try: docker builder prune -f"
  memory="$(free -m | awk '/^Mem:/ { print $7 }')"
  [ "$memory" -gt 2500 ] || die "only $memory MB of memory is free, and both versions together need about 2500 more"
  ip="${SERVER_IP:-$(curl -fs -m 10 https://checkip.amazonaws.com | tr -d ' \n')}"
  [ -n "$ip" ] && [ "$(getent ahostsv4 "$API_HOST" | awk 'NR==1 { print $1 }')" = "$ip" ] || die "$API_HOST does not point to this server (${ip:-unknown address}) yet. Add it at Hostinger and wait some minutes"

  [ -s .env ] || write_settings
  cp -n "$OLD"/infra/payment-qr/*.* payment-qr/ 2>/dev/null
  compose config -q || die "the settings are wrong: $HERE/.env. Nothing changed"
  works_pages="$(sed -n 's/^PAGES_HOST=//p' .env)"
  curl -fsL $CURL_OPTIONS -m 20 -o /dev/null "https://$works_pages/docs" || die "https://$works_pages/docs does not open. Deploy the website on Cloudflare Pages first, or correct PAGES_HOST in $HERE/.env"
  say "downloading"
  for _ in 1 2 3; do
    # Caddy is on this server already, from the old version
    compose pull -q $SERVICES && compose pull -q --policy missing caddy && pulled=yes && break
    sleep 10
  done
  [ "$pulled" = yes ] || die "could not download every image. Are all four packages public on GitHub? Nothing changed"

  # Everything except Caddy: the old one has the public ports
  say "starting the new version next to the old one"
  compose up -d --wait --wait-timeout 300 $SERVICES || put_back "the new version did not start"
  connect_old || put_back "the old website could not be connected"

  say "waiting for videos in progress (10 minutes at most)"
  for _ in $(seq 60); do old_is_busy || break; sleep 10; done

  say "switching"
  SWITCHED=yes
  in_old stop caddy >/dev/null 2>&1 || put_back "the old version did not give up its address"
  compose up -d --wait --wait-timeout 300 || put_back "the new version did not take over"
  works "https://$API_HOST/api/health" || put_back "the new version does not work"
  works "https://$SITE_HOST/docs" || put_back "the website does not work"
  move_old || say "WARNING: the new version works, but https://$OLD_HOST does not yet. Nothing of it is lost: see its containers with docker ps"
  say "DONE: https://$SITE_HOST runs the new version, and https://$OLD_HOST the old one"
}

main "$@"; exit $?
