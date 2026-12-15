#!/bin/sh
# Starts the container in the ways people run it and checks each one works.
# Usage: tests/container.sh [image]   (builds library-cover-maker:test first if no image is given)
set -u
IMAGE=${1:-}
HERE=$(cd "$(dirname "$0")" && pwd)
NET=lcm-test-net
PORT=18197
fails=0

if [ -z "$IMAGE" ]; then
    IMAGE=library-cover-maker:test
    docker build -q -t "$IMAGE" "$HERE/.." >/dev/null || exit 1
fi

pass() { echo "ok   $1"; }
fail() { echo "FAIL $1"; fails=$((fails + 1)); }
# expect <name> <wanted> <got>
expect() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (wanted $2, got $3)"; fi; }
code() { curl -s -o /dev/null -w '%{http_code}' "$@"; }

cleanup() { docker rm -f lcm-test lcm-stub >/dev/null 2>&1; docker network rm "$NET" >/dev/null 2>&1; }
trap cleanup EXIT
cleanup
docker network create "$NET" >/dev/null

# start <extra docker run options...>: starts the image and waits until it answers, or gives up
start() {
    docker rm -f lcm-test >/dev/null 2>&1
    docker run -d --name lcm-test --network "$NET" -p "$PORT:8097" "$@" "$IMAGE" >/dev/null || return 1
    i=0
    while [ $i -lt 30 ]; do
        [ "$(code "http://localhost:$PORT/health")" = 200 ] && return 0
        [ "$(docker inspect -f '{{.State.Running}}' lcm-test 2>/dev/null)" = true ] || return 1
        sleep 0.5; i=$((i + 1))
    done
    return 1
}

echo "-- Default settings"
if start; then
    pass "starts"
    expect "page" 200 "$(code "http://localhost:$PORT/")"
    expect "fonts" 200 "$(code "http://localhost:$PORT/fonts.css")"
    expect "a font file" 200 "$(code "http://localhost:$PORT/fonts/BodoniModa-latin.woff2")"
    expect "encoder helper" 200 "$(code "http://localhost:$PORT/encode-worker.js")"
    expect "GIF maker" 200 "$(code "http://localhost:$PORT/gifenc.js")"
    expect "Jellyfin not set up" 503 "$(code "http://localhost:$PORT/jellyfin/System/Info/Public")"
    if grep -q 'fonts.googleapis\|fonts.gstatic' "$HERE/../web/index.html"; then fail "page loads nothing from Google"; else pass "page loads nothing from Google"; fi
else
    fail "starts"; docker logs lcm-test 2>&1 | tail -5
fi

echo "-- Host without IPv6"
if start --security-opt "seccomp=$HERE/no-ipv6-seccomp.json"; then pass "starts"; expect "page" 200 "$(code "http://localhost:$PORT/")"
else fail "starts"; docker logs lcm-test 2>&1 | tail -5; fi
# Proves the test host really has no IPv6: forcing it on must stop nginx starting.
if start --security-opt "seccomp=$HERE/no-ipv6-seccomp.json" -e LISTEN_IPV6=yes; then fail "LISTEN_IPV6=yes fails without IPv6 (so the check above means something)"
else pass "LISTEN_IPV6=yes fails without IPv6 (so the check above means something)"; fi

echo "-- Sign-in"
if start -e AUTH_USER=admin -e 'AUTH_PASSWORD=p@ss w$rd"x'; then
    pass "starts"
    expect "page without sign-in" 401 "$(code "http://localhost:$PORT/")"
    expect "page with the wrong password" 401 "$(code -u admin:nope "http://localhost:$PORT/")"
    expect "page with sign-in" 200 "$(code -u 'admin:p@ss w$rd"x' "http://localhost:$PORT/")"
    expect "media without sign-in" 401 "$(code "http://localhost:$PORT/media/")"
    expect "writing to /data without sign-in" 401 "$(code -X PUT --data x "http://localhost:$PORT/data/x")"
    expect "health check" 200 "$(code "http://localhost:$PORT/health")"
else fail "starts"; docker logs lcm-test 2>&1 | tail -5; fi

echo "-- /data and the server proxy"
DATA=$(mktemp -d); chmod 777 "$DATA"
# A stand-in server that answers with the Authorization header it was sent.
docker pull -q nginx:1.27-alpine >/dev/null
docker run -d --name lcm-stub --network "$NET" nginx:1.27-alpine sh -c \
    'printf "server { listen 80; location / { default_type text/plain; return 200 \"\$http_authorization|\$http_x_server_authorization\"; } }" > /etc/nginx/conf.d/default.conf && nginx -g "daemon off;"' >/dev/null
sleep 1
if start -v "$DATA:/data" -e JELLYFIN_URL=http://lcm-stub/ -e AUTH_USER=admin -e AUTH_PASSWORD=pw; then
    pass "starts"
    expect "save to /data" 201 "$(code -u admin:pw -X PUT --data hello "http://localhost:$PORT/data/test.txt")"
    expect "read from /data" hello "$(curl -s -u admin:pw "http://localhost:$PORT/data/test.txt")"
    expect "delete from /data" 204 "$(code -u admin:pw -X DELETE "http://localhost:$PORT/data/test.txt")"
    expect "Jellyfin gets the key, not the sign-in" 'MediaBrowser Token="k"|' \
        "$(curl -s -u admin:pw -H 'X-Server-Authorization: MediaBrowser Token="k"' "http://localhost:$PORT/jellyfin/System/Info")"
else fail "starts"; docker logs lcm-test 2>&1 | tail -5; fi
# nginx made files in there as its own user, so clear them out from inside a container.
docker run --rm -v "$DATA:/d" nginx:1.27-alpine sh -c 'rm -rf /d/* /d/.[!.]*' >/dev/null 2>&1; rm -rf "$DATA"

echo
if [ $fails -eq 0 ]; then echo "All passed."; else echo "$fails failed."; exit 1; fi
