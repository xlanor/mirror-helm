#!/bin/sh
set -eu

image=${1:-mirror-sync:dev}
upstream_image=${2:-mirror-rsyncd:dev}
work=$(mktemp -d)
id=$$
network=sync-test-$id
upstream=sync-upstream-$id
primary=sync-primary-$id
second=sync-second-$id
trap 'docker rm -f "$upstream" "$upstream-holder" >/dev/null 2>&1 || true; docker volume rm "$primary" "$second" >/dev/null 2>&1 || true; docker network rm "$network" >/dev/null 2>&1 || true; rm -rf "$work"' EXIT

fail() { echo "FAIL: $1"; exit 1; }
inside() { volume=$1; shift; docker run --rm -v "$volume:/data" alpine:3.25 sh -c "$*"; }

mkdir -p "$work/up/fresh/pool/a" "$work/up/fresh/dists/stable" "$work/up/stale" "$work/up/debian/pool/main/h/hello" "$work/up/debian/dists/stable" "$work/up/debian/project/trace"
echo 200 > "$work/up/fresh/lastupdate"
echo package > "$work/up/fresh/pool/a/hello.deb"
echo index > "$work/up/fresh/dists/stable/Packages"
echo 100 > "$work/up/stale/lastupdate"
echo deb > "$work/up/debian/pool/main/h/hello/hello_1.0_amd64.deb"
echo release > "$work/up/debian/dists/stable/Release"
date -u > "$work/up/debian/project/trace/master"
chmod -R a+rX "$work/up"
cat > "$work/rsyncd.conf" <<'EOF'
port = 8873
use chroot = no
lock file = /run/rsyncd/rsyncd.lock
[fresh]
path = /up/fresh
[stale]
path = /up/stale
[debian]
path = /up/debian
EOF

docker network create "$network" >/dev/null
for volume in "$primary" "$second"; do
    docker volume create "$volume" >/dev/null
    inside "$volume" chown 1000:1000 /data
done
docker run -d --name "$upstream" --network "$network" --read-only --tmpfs /run/rsyncd:uid=65534 \
    -v "$work/rsyncd.conf:/etc/rsyncd/rsyncd.conf:ro" -v "$work/up:/up:ro" "$upstream_image" >/dev/null
sleep 2

base="rsync://$upstream:8873"
run() {
    volume=$1
    shift
    docker run --rm --network "$network" -v "$volume:/data" -e TERMINATION_LOG=/tmp/result "$@" "$image" >"$work/out" 2>&1
}
result() { tail -n 1 "$work/out" | jq -r "$1"; }

run "$primary" -e MIRROR=fresh -e "UPSTREAMS=$base/fresh" -e CHECK_FILE=lastupdate -e PROGRESS_EVERY=0 || fail "first sync: $(cat "$work/out")"
grep -Eq "^[0-9T:-]+Z fresh progress: [0-9.]+ (B|KiB) transferred \(100%\) at .*, [0-9]+ files, 0 of [0-9]+ files left to check" "$work/out" || fail "no progress line: $(cat "$work/out")"
grep -qx "pool/a/hello.deb" "$work/out" || fail "changed file not listed: $(cat "$work/out")"
[ "$(result .result)" = synced ] || fail "first sync result $(tail -n 1 "$work/out")"
[ "$(result .bytes)" -gt 0 ] || fail "first sync reported no bytes"
perm=$(inside "$primary" stat -c "'%u %a'" /data/pool/a/hello.deb)
[ "$perm" = "1000 644" ] || fail "synced file is $perm, not 1000 644"
echo "ok: first sync"

run "$primary" -e MIRROR=fresh -e "UPSTREAMS=$base/fresh" -e CHECK_FILE=lastupdate || fail "second sync failed"
[ "$(result .result)" = unchanged ] || fail "unchanged upstream was synced again"
echo "ok: unchanged upstream skipped"

echo 300 > "$work/up/fresh/lastupdate"
rm "$work/up/fresh/pool/a/hello.deb"
run "$primary" -e MIRROR=fresh -e "UPSTREAMS=$base/missing $base/stale $base/fresh" -e CHECK_FILE=lastupdate || fail "fallback failed: $(cat "$work/out")"
[ "$(result .result)" = synced ] || fail "fallback result $(tail -n 1 "$work/out")"
[ "$(result .upstream)" = "$base/fresh" ] || fail "fallback used $(result .upstream)"
grep -q "older than our copy" "$work/out" || fail "stale upstream not detected"
inside "$primary" test ! -e /data/pool/a/hello.deb || fail "deleted upstream file kept"
grep -qx "deleting pool/a/hello.deb" "$work/out" || fail "deletion not listed: $(cat "$work/out")"
inside "$primary" test -e /data/.mirror-sync.lock || fail "lock file removed by --delete"
echo "ok: unreachable and stale upstreams skipped, deletions applied, lock kept"

docker run -d --name "$upstream-holder" -v "$primary:/data" --entrypoint sh "$image" -c 'exec 9>/data/.mirror-sync.lock; flock 9; sleep 30' >/dev/null
sleep 2
set +e
run "$primary" -e MIRROR=fresh -e "UPSTREAMS=$base/fresh"
status=$?
set -e
docker rm -f "$upstream-holder" >/dev/null
[ "$status" = 75 ] || fail "held lock exit $status"
[ "$(result .result)" = lock_held ] || fail "held lock result $(tail -n 1 "$work/out")"
echo "ok: held lock exits 75"

run "$second" -e MIRROR=fresh -e METHOD=two-stage -e "UPSTREAMS=$base/fresh" || fail "two-stage: $(cat "$work/out")"
grep -q "stage 1" "$work/out" && grep -q "stage 2" "$work/out" || fail "two-stage did not run both stages"
inside "$second" test -f /data/dists/stable/Packages || fail "two-stage indexes missing"
echo "ok: two-stage"

mkdir -p "$work/up/fresh/big"
for n in 1 2 3 4 5 6 7 8; do head -c 1000000 /dev/urandom > "$work/up/fresh/big/$n.bin"; done
chmod -R a+rX "$work/up"
inside "$second" "mkdir -p '/data/big/.~tmp~' && head -c 1000 /dev/zero > '/data/big/.~tmp~/1.bin' && chown -R 1000:1000 /data/big && chmod 700 '/data/big/.~tmp~'"
( inside "$second" "timeout 60 sh -c 'until test -e /data/big/2.bin; do sleep 0.2; done'" && docker restart -t 0 "$upstream" >/dev/null ) &
run "$second" -e MIRROR=fresh -e UPDATES=direct -e DROP_WAIT=3 -e BWLIMIT=1000 -e "UPSTREAMS=$base/fresh" || fail "direct updates did not survive a drop: $(cat "$work/out")"
wait $!
grep -q "connection dropped with exit" "$work/out" || fail "the connection never dropped: $(cat "$work/out")"
[ "$(grep -cx "big/1.bin" "$work/out")" = 1 ] || fail "a finished file was fetched again after the drop"
sums=$(cd "$work/up/fresh/big" && cat ./*.bin | shasum -a 256 | cut -d' ' -f1)
[ "$(inside "$second" "cat /data/big/*.bin | sha256sum | cut -d' ' -f1")" = "$sums" ] || fail "files differ after the drop"
inside "$second" "test ! -e '/data/big/.~tmp~'" || fail "held files left behind"
echo "ok: direct updates keep finished files across a dropped connection"

set +e
run "$primary" -e MIRROR=fresh -e "UPSTREAMS=$base/missing"
status=$?
set -e
[ "$status" = 1 ] && [ "$(result .result)" = failed ] || fail "all upstreams down exit $status"
echo "ok: all upstreams down fails"

inside "$second" "rm -rf /data/* /data/.[!.]*"
run "$second" -e MIRROR=debian -e METHOD=ftpsync -e MIRROR_HOSTNAME=mirror.test -e "UPSTREAMS=$base/debian" -e INFO_MAINTAINER=test -e INFO_COUNTRY=SG || fail "ftpsync: $(tail -n 40 "$work/out")"
inside "$second" test -f /data/pool/main/h/hello/hello_1.0_amd64.deb || fail "ftpsync did not sync packages"
inside "$second" ls /data/project/trace/ | grep -q mirror.test || fail "ftpsync wrote no trace file"
inside "$second" test -e /data/.mirror-sync.lock || fail "ftpsync deleted the lock file"
echo "ok: ftpsync"

echo "sync: all checks passed"
