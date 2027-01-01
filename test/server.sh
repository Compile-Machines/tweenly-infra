#!/usr/bin/env bash
# The real setup.sh and deploy.sh, with a local registry, a local Postgres, small stand-ins for the services and a pretend old
# version. Takes about 4 minutes, and uses ports 80, 443, 5555 and 8443.
#
#   bash test/server.sh

SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")/../server" && pwd)"
[ -z "$(docker ps -aq --filter name=^tweenly- --filter name=^twt-)" ] || { echo "There are containers called tweenly-... here already. Never run this on the live server"; exit 1; }
T="$(mktemp -d -p "$HOME" tweenly-test-XXXXXX)"
R=localhost:5555; N=twt
ok() { echo "ok    $*"; }; bad() { echo "FAIL  $*"; FAILED=1; }
clean() {
  docker ps -aq --filter name=^tweenly- --filter name=^twt- | xargs -r docker rm -fv >/dev/null 2>&1
  docker volume rm tweenly_data tweenly_caddy-data >/dev/null 2>&1
  docker network rm $N twt-old_default >/dev/null 2>&1
  docker images --format '{{.Repository}}:{{.Tag}}' | grep "^$R/" | xargs -r docker rmi >/dev/null 2>&1
  cd / && rm -rf "$T"
}
trap clean EXIT
mkdir -p $T/live $T/old/infra/payment-qr $T/bin $T/stub; cd $T
docker network create $N >/dev/null 2>&1; docker rm -fv twt-reg twt-pages >/dev/null 2>&1
docker run -d --name twt-reg --tmpfs /var/lib/registry -p 127.0.0.1:5555:5000 registry:2 >/dev/null
printf 'pages.test {\n tls internal\n respond /docs "website" 200\n respond 404\n}\n' > pages.caddy
docker run -d --name twt-pages --network $N --network-alias pages.test -p 127.0.0.1:8443:443 -v $T/pages.caddy:/etc/caddy/Caddyfile:ro caddy:2-alpine >/dev/null
cat > stub/Caddyfile <<'C'
{
  auto_https off
}
:5000 {
  route {
    respond /api/health ok 200
    root * /state
    rewrite /api/power/activity /activity
    file_server
  }
}
:8081, :8082 {
  respond ok 200
}
C
cat > stub/Dockerfile <<'C'
FROM caddy:2-alpine
COPY Caddyfile /etc/caddy/Caddyfile
RUN mkdir /state && echo '{"running":0,"uploads":0,"idleSeconds":1}' > /state/activity && printf '#!/bin/sh\nfor u; do :; done\nexec wget -qO- "$u"\n' > /usr/bin/curl && chmod +x /usr/bin/curl
ARG V
RUN echo $V > /version
C
build() { docker build -q --build-arg V=$1-$2 -t $R/tweenly-$1:$2 ${3:-stub} >/dev/null && docker push -q $R/tweenly-$1:$2 >/dev/null; }
mkdir -p broken; printf 'FROM caddy:2-alpine\nARG V\nRUN echo $V > /version\nCMD ["sh","-c","exit 1"]\n' > broken/Dockerfile
printf 'FROM caddy:2-alpine\nARG V\nRUN echo $V > /version\nCMD ["sleep","1000"]\n' > broken/Silent
docker run -d --name twt-pg --network $N --tmpfs /var/lib/postgresql/data -e POSTGRES_PASSWORD=test postgres:17 >/dev/null
until /usr/bin/curl -fs localhost:5555/v2/ >/dev/null; do sleep 1; done
for p in bff job-service media-service engine; do for v in latest 1.0.0 1.0.1; do build $p $v; done; done
build job-service latest broken; build job-service 9.9.9 broken
docker build -q -t $R/tweenly-bff:9.9.9 -f broken/Silent broken >/dev/null && docker push -q $R/tweenly-bff:9.9.9 >/dev/null
docker rmi $(docker images --format '{{.Repository}}:{{.Tag}}' | grep "^$R/") >/dev/null
until docker exec twt-pg pg_isready -qh localhost; do sleep 1; done
for d in jobs media; do docker exec twt-pg psql -qU postgres -c "CREATE DATABASE tweenly_$d"; done
sql() { docker exec twt-pg psql -qAtU postgres tweenly_jobs -c "$1"; }
sql "CREATE TABLE users(id int primary key, email text); INSERT INTO users VALUES (1,'first')"
export PG_IMAGE=postgres:17 DOCKER_RUN_OPTIONS="--network $N"
echo "prepared"
# The old version: a Caddy on the public ports
printf 'site.test:443 {\n tls internal\n reverse_proxy frontend:80\n}\n' > old/infra/Caddyfile
printf ':80 {\n handle /api/* {\n  reverse_proxy backend:5000\n }\n handle {\n  respond "old"\n }\n}\n' > old/infra/website.caddy
printf ':5000 {\n respond /api/health ok 200\n respond /api/url {$APP_URL}\n}\n' > old/infra/backend.caddy
cat > old/infra/docker-compose.yml <<'Y'
name: twt-old
services:
  job-service: { image: caddy:2-alpine, command: ["sleep","infinity"], restart: unless-stopped }
  frontend: { image: caddy:2-alpine, volumes: ["./website.caddy:/etc/caddy/Caddyfile:ro"], restart: unless-stopped }
  backend:
    image: caddy:2-alpine
    environment: { APP_URL: "${FRONTEND_URL:-https://site.test}" }
    volumes: ["./backend.caddy:/etc/caddy/Caddyfile:ro"]
    restart: unless-stopped
Y
cat > old/infra/docker-compose.prod.yml <<'Y'
services:
  caddy: { image: caddy:2-alpine, ports: ["80:80","443:443"], volumes: ["./Caddyfile:/etc/caddy/Caddyfile:ro"], restart: unless-stopped }
Y
printf "JOBS_DB_URL='jdbc:postgresql://twt-pg:5432/jobs_db?user=postgres&password=test'\r\nMEDIA_DB_URL='jdbc:postgresql://twt-pg:5432/media_db?user=postgres&password=test'\nADMIN_EMAIL=a@b.co\nADMIN_PASSWORD=long-admin-password\nINTERNAL_KEY=old\n" > old/infra/.env
(cd old && docker compose -f infra/docker-compose.yml -f infra/docker-compose.prod.yml up -d >/dev/null 2>&1)

cp $SRC/{compose.yml,Caddyfile,deploy.sh,setup.sh} live/
# Only for this test: own certificates, the test network
sed -i -E 's/^(\{\$(API|SITE|OLD)_HOST\} \{)/\1\n\ttls internal/; s/(header_up Host.*)/\1\n\t\ttransport http {\n\t\t\ttls_insecure_skip_verify\n\t\t}/' live/Caddyfile
printf '\nnetworks: { default: { name: twt, external: true } }\n' >> live/compose.yml
printf '#!/bin/sh\necho "10.0.0.1 STREAM $2"\n' > bin/getent; chmod +x bin/getent
printf '#!/bin/bash\nif [[ "$*" == *pages.test/docs* ]]; then exec /usr/bin/curl --connect-to pages.test:443:127.0.0.1:8443 "$@"; fi\nexec /usr/bin/curl "$@"\n' > bin/curl; chmod +x bin/curl
export PATH=$T/bin:$PATH OLD=$T/old API_HOST=api.test SITE_HOST=site.test OLD_HOST=old.test OLD_UPSTREAM=twt-old-frontend-1:80 SERVER_IP=10.0.0.1 CURL_OPTIONS=-k IMAGES=$R TRIES=5 WAIT=1
export PAGES_HOST=https://pages.test/ R2_ENDPOINT=http://twt-r2:9000/tweenly R2_BUCKET=tweenly R2_ACCESS_KEY_ID=test-key R2_SECRET_ACCESS_KEY=test-secret
get() { /usr/bin/curl -ks -m 10 -o /dev/null -w '%{http_code} %{redirect_url}' --resolve $1:443:127.0.0.1 https://$1$2; }
page() { /usr/bin/curl -ks -m 10 --resolve $1:443:127.0.0.1 https://$1$2; }
old_up() { [ "$(page site.test /x)" = old ] && [ "$(page site.test /api/url)" = https://site.test ]; }
old_moved() { [ "$(page old.test /x)" = old ] && [ "$(page old.test /api/url)" = https://old.test ]; }
old_id() { docker inspect -f '{{.Id}}' twt-old-$1-1; }
D="bash $T/live/deploy.sh"

echo "--- a service that does not start must leave the old site alone"
sed -i 's/300/20/' live/setup.sh
bash live/setup.sh > s1.log 2>&1; [ $? = 1 ] && grep -q "old version is running" s1.log && old_up && ok "failed start: old site untouched" || { bad "failed start"; tail -5 s1.log; }
build job-service latest
unset PAGES_HOST R2_ENDPOINT R2_BUCKET R2_ACCESS_KEY_ID R2_SECRET_ACCESS_KEY # only for the questions of the first run
echo "--- new version breaks after the switch"
cp live/Caddyfile good.caddy; echo 'broken {{{' > live/Caddyfile
bash live/setup.sh > s2.log 2>&1; [ $? = 1 ] && grep -q "starting the old version again" s2.log && old_up && ok "broken after the switch: old site is back" || { bad "put back"; tail -5 s2.log; }
cat good.caddy > live/Caddyfile
w=$(old_id frontend)$(old_id job-service)
bash live/setup.sh > s3.log 2>&1; grep -q "DONE" s3.log && ! grep -q "WARNING\|POWER_KEY" s3.log && ok "setup: DONE" || { bad setup; tail -8 s3.log; }
old_moved && [ "$(old_id frontend)$(old_id job-service)" = "$w" ] && ok "the old version has its own address, and its job-service kept running" || bad "old address: $(page old.test /x) $(page old.test /api/url)"
grep -q "^ADMIN_PASSWORD=long-admin-password$" old/infra/.env && ! grep -q FRONTEND_URL old/infra/.env.before-move && ok "old settings: complete, with a copy" || bad "old settings"
[ "$(stat -c %a live/.env)" = 600 ] && grep -q "tweenly_jobs?user" live/.env && ! grep -q "INTERNAL_KEY=old" live/.env && grep -q "R2_ENDPOINT=http://twt-r2:9000$" live/.env && ok "settings: private, own databases and keys" || bad settings
[ "$(get api.test /api/health)" = "200 " ] && [ "$(get site.test /docs)" = "200 " ] && [ "$(get api.test /x)" = "302 https://site.test/developers" ] && ok "addresses" || bad "addresses $(get api.test /x)"
[ "$(get api.test /internal/job-events)" = "302 https://site.test/developers" ] && ok "/internal is closed" || bad internal
bash live/setup.sh > s4.log 2>&1; grep -q "done already" s4.log && ok "setup twice is refused" || bad "twice"

echo "--- updates"
id() { docker inspect -f '{{.Id}}' tweenly-$1-1; }
j=$(id job-service); m=$(id media-service); b=$(id bff)
$D bff 1.0.1 > d1.log 2>&1; [ $? = 0 ] && grep -q "LIVE: bff 1.0.1" d1.log && [ "$(id bff)" != "$b" ] && [ "$(id job-service)$(id media-service)" = "$j$m" ] && ok "bff updates only itself" || { bad "bff"; tail -5 d1.log; }
$D bff 1.0.1 2>&1 | grep -q "live already" && ok "same version: nothing to do" || bad same
SSH_ORIGINAL_COMMAND="job-service 1.0.1" bash live/deploy.sh > d2.log 2>&1; [ $? = 0 ] && grep -q "LIVE: job-service" d2.log && ok "started like GitHub does" || { bad gh; tail -5 d2.log; }
for c in "bff 1.0.1; id" "bff latest" "caddy 1.0.0" "settings" '$(id) 1.0.0'; do SSH_ORIGINAL_COMMAND="$c" bash live/deploy.sh >/dev/null 2>&1 && bad "accepted: $c" || ok "refused: $c"; done
$D bff 1.0.7 > d3.log 2>&1; [ $? = 1 ] && [ "$(get api.test /api/health)" = "200 " ] && ok "unknown version: nothing changed" || bad unknown
TRIES=3 $D bff 9.9.9 > d4.log 2>&1; [ $? = 1 ] && grep -q "old version (1.0.1) is back" d4.log && [ "$(get api.test /api/health)" = "200 " ] && ok "broken bff: rolled back" || { bad "rollback bff"; tail -5 d4.log; }
sed -i 's/300/20/' live/deploy.sh
$D job-service 9.9.9 > d5.log 2>&1; [ $? = 1 ] && grep -q "is back" d5.log && [ "$(get api.test /api/health)" = "200 " ] && ok "broken job-service: rolled back" || { bad "rollback job"; tail -5 d5.log; }
$D versions
echo "--- backups"
[ "$(ls live/backups/JOBS-*.dump | wc -l)" -ge 2 ] && [ "$(ls live/backups/MEDIA-*.dump | wc -l)" -ge 2 ] && [ "$(stat -c %a live/backups $(ls live/backups/*.dump | head -1 | sed 's/^/ /') | tr '\n' ' ')" = "700 600 " ] && ok "saved before each job-service update, private" || { bad "backup"; ls -la live/backups; }
first=$(basename $(ls live/backups/JOBS-*.dump | head -1)); sql "INSERT INTO users VALUES (2,'later')"
$D restore $first > b1.log 2>&1; [ "$(sql 'SELECT count(*) FROM users')" = 1 ] && grep -q RESTORED b1.log && ok "restore works" || { bad restore; tail -5 b1.log; }
sql "INSERT INTO users VALUES (3,'keep')"; head -c 300 live/backups/$first > live/backups/JOBS-20200101-000000.dump
$D restore JOBS-20200101-000000.dump > b2.log 2>&1; [ "$(sql 'SELECT count(*) FROM users')" = 2 ] && grep -q "database is unchanged" b2.log && [ "$(get api.test /api/health)" = "200 " ] && ok "damaged backup: nothing changed" || { bad damaged; tail -5 b2.log; }
for n in 1 2 3; do $D backup >/dev/null 2>&1; done; [ "$(ls live/backups/JOBS-*.dump | wc -l)" = 5 ] && [ -z "$(ls live/backups/*.new 2>/dev/null)" ] && ok "keeps the last 5" || { bad keep; ls live/backups; }
docker stop -t 1 twt-pg >/dev/null; j=$(id job-service)
$D job-service 1.0.0 > b3.log 2>&1; [ $? = 1 ] && grep -q "nothing was updated" b3.log && [ "$(id job-service)" = "$j" ] && ok "no backup: no update" || { bad nobackup; tail -5 b3.log; }
$D bff 1.0.1 >/dev/null 2>&1 && ok "bff needs no backup" || bad "bff without backup"
for c in "restore x" "backup"; do SSH_ORIGINAL_COMMAND="$c" bash live/deploy.sh >/dev/null 2>&1 && bad "accepted: $c" || ok "refused from GitHub: $c"; done
docker start twt-pg >/dev/null
echo "--- an upload in progress"
act() { docker exec tweenly-bff-1 sh -c "echo '{\"running\":$1,\"uploads\":$2,\"idleSeconds\":1}' > /state/activity"; }
act 0 1; (sleep 5; act 0 0) & $D bff 1.0.0 > d6.log 2>&1; grep -q "waiting for" d6.log && grep -q LIVE d6.log && ok "waits for an upload" || { bad "wait"; cat d6.log; }
act 2 0; (sleep 5; act 0 0) & $D engine 1.0.1 > d8.log 2>&1; grep -q "waiting for" d8.log && grep -q "LIVE: engine" d8.log && ok "engine waits for running videos" || { bad "wait engine"; cat d8.log; }
act 2 0; $D bff 1.0.1 2>&1 | grep -q "waiting for" && bad "bff waits for nothing" || ok "bff doesn't wait for videos, they continue without it"
docker images --format '{{.Tag}}' $R/tweenly-bff | tr '\n' ' '; echo "<- kept bff versions"
echo "--- after a night asleep"
x=$(docker ps -q --filter name=^tweenly- --filter name=^twt-old- | shuf); docker stop -t 2 $x >/dev/null; for i in $x; do docker start $i >/dev/null; done; sleep 4
[ "$(get api.test /api/health)" = "200 " ] && old_moved && ok "starts by itself in any order" || bad boot
echo "ADMIN_EMAIL=new@b.co" >> live/.env; $D settings > d7.log 2>&1; grep -q "LIVE: the new settings" d7.log && docker exec tweenly-bff-1 printenv ADMIN_EMAIL | grep -q new@ && ok "new settings" || { bad settings2; tail -5 d7.log; }
echo "--- the old version is removed one day"
(cd old && docker compose -f infra/docker-compose.yml -f infra/docker-compose.prod.yml down >/dev/null 2>&1); docker restart -t 2 tweenly-caddy-1 >/dev/null; sleep 3
[ "$(get api.test /api/health)" = "200 " ] && ok "the new one doesn't need it" || bad "needs the old one"
[ -z "$FAILED" ] && echo "ALL GOOD" || { echo "THERE ARE FAILURES"; exit 1; }
