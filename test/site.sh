#!/usr/bin/env bash
# Makes a real video with the services as they run on the server: upload, progress, moving to R2, watching, deleting, and
# starting again in a random order like after a night asleep. It uses the published images:
#
#   bash test/site.sh
#   IMAGES=my-images bash test/site.sh      my-images/tweenly-bff and so on, for example built on this PC
#
# KEEP=yes leaves it running on http://localhost:18080

cd "$(dirname "${BASH_SOURCE[0]}")/.." || exit 1
SITE=http://localhost:18080
GUEST="X-Guest-Id: test-guest-$RANDOM-$RANDOM-$RANDOM"
WORK="$(mktemp -d)"
SERVICES="postgres r2 media-service engine job-service bff" # everything except Caddy
# Not real, and no .env is read: this must never reach the real databases
export JOBS_DB_URL=x MEDIA_DB_URL=x INTERNAL_KEY=test-internal AUTH_SECRET=test-auth-secret POWER_KEY=test-power-key
export API_HOST=api.test SITE_HOST=site.test PAGES_HOST=pages.test
compose() { docker compose --env-file /dev/null -p twsite -f server/compose.yml -f test/site.compose.yml "$@"; }

say() { echo "[test] $*"; }
finish() {
  local code=$?
  [ "$code" = 0 ] || compose logs --tail=60
  [ "$KEEP" = yes ] || compose down -v --remove-orphans >/dev/null 2>&1
  rm -rf "$WORK"
  exit "$code"
}
trap finish EXIT
die() { say "FAILED: $*"; exit 1; }

# The links point to http://r2:9000, a name only Docker knows
call() { curl -sS -m 60 --connect-to r2:9000:127.0.0.1:19000 -H "$GUEST" "$@"; }
status() { call -o /dev/null -w '%{http_code}' "$@"; }
until_ok() { # what, seconds, command
  local what="$1" i
  for i in $(seq "$2"); do "${@:3}" && return 0; sleep 1; done
  die "$what"
}
field() { python3 -c 'import json,sys; value=json.load(sys.stdin)
for key in sys.argv[1].split("."): value=value[key]
print(value)' "$1"; }

make_video() {
  ID="$(call -F "file=@$WORK/clip.mp4;type=video/mp4" "$SITE/api/jobs?factor=2&mode=flow" | tee "$WORK/answer" | field job.id)" || die "upload: $(cat "$WORK/answer")"
  finished() {
    local state
    state="$(call "$SITE/api/jobs/$ID" | field job.status)"
    [ "$state" != failed ] || die "the video failed"
    [ "$state" = completed ]
  }
  until_ok "the video was not ready in 4 minutes" 240 finished
  call -L -f -o "$WORK/result.mp4" "$SITE/api/jobs/$ID/download" || die "download"
  compose cp "$WORK/result.mp4" engine:/tmp/result.mp4 >/dev/null 2>&1 || die "copy"
  local frames
  frames="$(compose exec -T engine ffprobe -v error -count_frames -select_streams v -show_entries stream=nb_read_frames -of csv=p=0 /tmp/result.mp4 </dev/null | tr -d '\r,')"
  [ "$frames" -ge 95 ] || die "only $frames frames, and it should be twice the 48 that went in"
  say "made video $ID: 48 frames became $frames"
}

in_r2() { [ "$(status "$SITE/api/jobs/$ID/download")" = 302 ] && [ "$(status "$SITE/api/jobs/$ID/source")" = 302 ]; }
site_up() { [ "$(status "$SITE/api/health")" = 200 ]; }

compose down -v --remove-orphans >/dev/null 2>&1
compose up -d --wait --wait-timeout 300 $SERVICES || die "it did not start"
until_ok "the BFF does not answer" 60 site_up
make_bucket() { curl -s -m 10 -f -o /dev/null -X PUT --aws-sigv4 aws:amz:auto:s3 --user test-key:test-secret http://127.0.0.1:19000/tweenly; }
until_ok "the storage did not start" 60 make_bucket
# It has a bucket long before it can keep files
keeps_files() { echo test | curl -s -m 10 -f -o /dev/null -T - -H 'x-amz-content-sha256: UNSIGNED-PAYLOAD' --aws-sigv4 aws:amz:auto:s3 --user test-key:test-secret http://127.0.0.1:19000/tweenly/test; }
until_ok "the storage takes no files" 120 keeps_files

compose exec -T engine ffmpeg -v error -y -f lavfi -i testsrc2=size=320x180:rate=24:duration=2 -f lavfi -i sine=duration=2 -pix_fmt yuv420p -shortest /tmp/clip.mp4 </dev/null || die "clip"
compose cp engine:/tmp/clip.mp4 "$WORK/clip.mp4" >/dev/null 2>&1 || die "clip"

make_video
until_ok "the files did not move to R2" 60 in_r2
[ -z "$(compose exec -T media-service find /data -name '*.mp4' </dev/null)" ] || die "there are still videos on the disk"
[ "$(status -L -r 100-199 "$SITE/api/jobs/$ID/download")" = 206 ] || die "seeking"
LINK="$(call -o /dev/null -w '%{redirect_url}' "$SITE/api/jobs/$ID/download?attachment=1")"
# (SeaweedFS ignores the name in the link, R2 doesn't)
[[ "$LINK" == *"response-content-disposition=attachment%3B%20filename%3D%22clip_2x.mp4%22"* ]] || die "the name of the download: $LINK"
call -D "$WORK/headers" -o /dev/null "$LINK"
grep -qi '^content-type: video/mp4' "$WORK/headers" && ! grep -qi '^content-encoding' "$WORK/headers" || die "a browser can't play this: $(cat "$WORK/headers")"
[ "$(status -H 'X-Guest-Id: somebody-else-000001' "$SITE/api/jobs/$ID/download")" != 302 ] || die "somebody else can open it"
say "watching, seeking and downloading from R2 work"

ACTIVITY="$(compose exec -T bff wget -qO- --header 'x-power-key: test-power-key' http://localhost:5000/api/power/activity </dev/null)"
[ "$(echo "$ACTIVITY" | field running)" = 0 ] || die "activity: $ACTIVITY"
[ "$(status "$SITE/api/power/activity")" = 401 ] || die "the activity needs a key"

[ "$(status -X DELETE "$SITE/api/jobs/$ID")" = 200 ] || die "delete"
gone() { [ "$(status "$LINK")" = 404 ]; }
until_ok "the deleted file is still in R2" 15 gone
say "deleting works"

# R2 is away for a while: everything works from the disk, and moves later
compose stop r2 >/dev/null 2>&1
make_video
[ "$(status "$SITE/api/jobs/$ID/download")" = 200 ] || die "without R2 the video must come from the disk"
compose start r2 >/dev/null 2>&1
until_ok "the files did not move after R2 came back" 240 in_r2
say "a break of R2 loses nothing"

# Like a server that starts: every container by itself, in any order, without Docker Compose watching
ORDER="$(compose ps -q | shuf)"
docker stop -t 10 $ORDER >/dev/null
for id in $ORDER; do docker start "$id" >/dev/null; done
until_ok "it does not come back after a restart" 180 site_up
old_video() { [ "$(status -L "$SITE/api/jobs/$ID/download")" = 200 ]; }
until_ok "the old video is gone after a restart" 120 old_video
until_ok "the engine is not back" 60 compose exec -T engine true
make_video
say "ALL GOOD"
