#!/usr/bin/env bash
# Updates ONE service on the live server. Each service repository starts it after a push to its main branch. By hand:
#
#   bash ~/tweenly-live/deploy.sh bff 1.0.5     any published version, also an older one to go back
#   bash ~/tweenly-live/deploy.sh settings      after a change in .env, compose.yml or Caddyfile
#   bash ~/tweenly-live/deploy.sh versions      what is running
#   bash ~/tweenly-live/deploy.sh backup        saves both databases in backups/
#   bash ~/tweenly-live/deploy.sh restore FILE  puts a database back to one of those files
#
# It downloads the new image while the old version keeps running, waits up to 10 minutes for videos and uploads, restarts
# only that service and opens the real site. If that fails, the old version comes back. The two Java services can change
# database tables, so both databases are saved before they are updated.

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IMAGES="${IMAGES:-ghcr.io/compile-machines}"
export IMAGES
PG_IMAGE="${PG_IMAGE:-postgres:18-alpine}" # must not be older than the database

say() { echo "[deploy] $*"; }
die() { say "FAILED: $*"; exit 1; }
compose() { docker compose --env-file .env --env-file versions.env -f compose.yml "$@"; }
setting() { sed -n "s/^$1=//p" .env | tail -n 1 | tr -d "\"' \r"; }
key() { echo "$1" | tr 'a-z-' 'A-Z_' | sed 's/$/_VERSION/'; } # job-service -> JOB_SERVICE_VERSION
version() { sed -n "s/^$(key "$1")=//p" versions.env | tail -n 1; }
set_version() {
  { grep -v "^$(key "$1")=" versions.env; echo "$(key "$1")=$2"; } >versions.new && mv versions.new versions.env
}

# How many videos and uploads would be cut off? The BFF knows both. When it doesn't answer there is nothing to wait for
busy() {
  local answer number total=0 what='"(running|uploads)":[0-9]+'
  [ "$1" = bff ] && what='"uploads":[0-9]+' # videos continue without it
  answer="$(compose exec -T -e KEY="$(setting POWER_KEY)" bff sh -c 'wget -qO- -T 10 --header "x-power-key: $KEY" http://localhost:5000/api/power/activity' </dev/null 2>/dev/null)"
  for number in $(echo "$answer" | grep -oE "$what" | grep -oE '[0-9]+$'); do total=$((total + number)); done
  [ "$total" -gt 0 ]
}

wait_until_quiet() {
  local i
  for i in $(seq 60); do
    busy "$1" || return 0
    [ "$i" = 1 ] && say "waiting for videos or uploads to finish (10 minutes at most)"
    sleep "${WAIT:-10}"
  done
  say "still busy, updating anyway: what is running now will fail"
}

# The address for pg_dump: not Java's, without its extra options, and not through Neon's connection pool
database() {
  local url part query=""
  url="$(setting "$1" | sed -E 's/^jdbc://; s/-pooler\././')"
  for part in $(echo "${url#*\?}" | tr '&' ' '); do
    case "$part" in user=* | password=* | sslmode=*) query="$query&$part" ;; esac
  done
  echo "${url%%\?*}?${query#&}"
}

# In a container, so nothing is installed on the server. The address is in the environment, not in the list of processes
postgres() { DB="$(database "$1")" docker run --rm -i $DOCKER_RUN_OPTIONS -e DB "$PG_IMAGE" sh -c "$2"; }

backup() {
  local name file
  say "saving the databases"
  for _ in 1 2 3; do docker image inspect "$PG_IMAGE" >/dev/null 2>&1 || docker pull -q "$PG_IMAGE" >/dev/null && break; sleep "${WAIT:-10}"; done
  mkdir -p backups && chmod 700 backups || return 1
  for name in JOBS MEDIA; do
    file="backups/$name-$(date -u +%Y%m%d-%H%M%S).dump"
    # Reading it back shows that it is complete
    (umask 077; postgres "${name}_DB_URL" 'pg_dump -Fc --no-owner --no-privileges -d "$DB"' >"$file.new") &&
      docker run --rm -i "$PG_IMAGE" pg_restore -f /dev/null <"$file.new" && mv "$file.new" "$file" || { rm -f "$file.new"; return 1; }
    ls -1 "backups/$name-"*.dump | head -n -5 | xargs -r rm -f # keep the last 5
  done
}

restore() {
  local file="backups/$(basename "$1")" service
  [ -s "$file" ] || die "$file does not exist. There are: $(ls backups 2>/dev/null | tr '\n' ' ')"
  case "$file" in backups/JOBS-*) service=job-service ;; backups/MEDIA-*) service=media-service ;; *) die "not a backup: $file" ;; esac
  wait_until_quiet all
  cp -p "$file" .restore && backup || die "could not save the database as it is now. Nothing changed"
  compose stop "$service" >/dev/null 2>&1
  # All or nothing
  if postgres "$(echo "$file" | sed -E 's#^backups/([A-Z]+)-.*#\1_DB_URL#')" 'pg_restore --clean --if-exists --no-owner --no-privileges --single-transaction -d "$DB"' <.restore; then
    rm -f .restore
    start "$service" || die "the database is back at $file, but the site does not work. Look at: docker ps"
    say "RESTORED: $file"
  else
    start "$service"
    die "could not restore $file. The database is unchanged"
  fi
}

# Through Caddy, the BFF and both Java services, like a visitor
site_works() {
  local host i
  host="$(setting API_HOST)"
  for i in $(seq "${TRIES:-30}"); do
    curl -fs $CURL_OPTIONS -m 10 -o /dev/null --resolve "$host:443:127.0.0.1" "https://$host/api/health" && return 0
    sleep 4
  done
  say "https://$host/api/health does not work"
  return 1
}

start() { compose up -d --no-deps --wait --wait-timeout 300 "$1" && site_works; }

update() {
  local service="$1" new="$2" old image tag pulled
  image="$IMAGES/tweenly-$service"
  old="$(version "$service")"
  old="${old:-latest}"
  if [ "$new" = "$old" ] && [ -n "$(compose ps -q --status running "$service")" ] && TRIES=1 site_works; then
    say "$service $new is live already"
    return 0
  fi

  for _ in 1 2 3; do docker pull -q "$image:$new" >/dev/null && pulled=yes && break; sleep "${WAIT:-10}"; done
  [ "$pulled" = yes ] || die "could not download $image:$new. The old version is still running"
  wait_until_quiet "$service"
  case "$service" in
    job-service | media-service) [ "$SKIP_BACKUP" = yes ] || backup || die "could not save the databases, so nothing was updated. Without a backup: SKIP_BACKUP=yes bash $HERE/deploy.sh $service $new" ;;
  esac
  say "$service: $old -> $new"
  set_version "$service" "$new" || die "could not write versions.env"
  if start "$service"; then
    # Keep this version and the one before
    for tag in $(docker images "$image" --format '{{.Tag}}'); do
      case "$tag" in "$new" | "$old") ;; *) docker rmi "$image:$tag" >/dev/null 2>&1 ;; esac
    done
    say "LIVE: $service $new"
    return 0
  fi

  # Kept on the server: GitHub's logs are public, and these can contain visitors' emails
  compose logs --tail=200 "$service" >failed.log 2>&1
  say "$service $new does not work. Its logs are on the server: $HERE/failed.log"
  set_version "$service" "$old"
  start "$service" && die "the old version ($old) is back"
  die "the old version ($old) does not work either. Look at the server"
}

settings() {
  compose config -q || die "there is a mistake in the settings. Nothing changed"
  wait_until_quiet all
  compose up -d --wait --wait-timeout 300 && compose restart caddy && site_works || die "the site does not work with these settings. Look at: docker ps"
  say "LIVE: the new settings"
}

main() {
  cd "$HERE" || exit 1
  # From GitHub: "bff 1.0.5". That key can start only this script
  local service version
  read -r service version <<<"${SSH_ORIGINAL_COMMAND:-$*}"
  touch versions.env

  case "$service" in
    versions) cat versions.env; exit 0 ;;
    settings | backup | restore) [ -z "$SSH_ORIGINAL_COMMAND" ] || die "not allowed from here" ;;
    bff | engine | job-service | media-service) [[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "not a version: use a number like 1.0.5" ;;
    *) die "use: deploy.sh bff|engine|job-service|media-service VERSION, or settings, versions, backup, restore FILE" ;;
  esac

  if [ "$RUN" != yes ]; then
    # On its own, so a lost connection can't stop it between the old and the new version
    local log pid
    log="$(mktemp)"
    RUN=yes SSH_ORIGINAL_COMMAND='' setsid bash "$HERE/deploy.sh" "$service" "$version" >"$log" 2>&1 </dev/null &
    pid=$!
    tail -n +1 -f --pid="$pid" "$log"
    wait "$pid"
    local code=$?
    rm -f "$log"
    exit "$code"
  fi
  exec 9>.lock
  flock -w 3600 9 || die "another update is still running"
  case "$service" in
    settings) settings ;;
    backup) backup || die "could not save the databases"; ls -lh backups ;;
    restore) restore "$version" ;;
    *) update "$service" "$version" ;;
  esac
}

# Last line on purpose: bash has read the whole file before somebody replaces it
main "$@"; exit $?
