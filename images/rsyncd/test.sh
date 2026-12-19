#!/bin/sh
set -eu

image=${1:-mirror-rsyncd:dev}
work=$(mktemp -d)
network=rsyncd-test-$$
daemon=rsyncd-test-$$
secrets=rsyncd-test-secrets-$$
trap 'docker rm -f "$daemon" >/dev/null 2>&1 || true; docker network rm "$network" >/dev/null 2>&1 || true; docker volume rm "$secrets" >/dev/null 2>&1 || true; rm -rf "$work"' EXIT

mkdir -p "$work/conf" "$work/data/alpine/v3.25"
echo hello > "$work/data/alpine/v3.25/APKINDEX"
echo held > "$work/data/alpine/.mirror-sync.lock"
chmod -R a+rX "$work/data"
docker volume create "$secrets" >/dev/null
docker run --rm -v "$secrets:/secrets" alpine:3.25 sh -c "printf 'freedif:s3cret\\n' > /secrets/users && chown 65534:65534 /secrets/users && chmod 600 /secrets/users"
cat > "$work/conf/rsyncd.conf" <<'EOF'
port = 8873
use chroot = no
lock file = /run/rsyncd/rsyncd.lock
timeout = 300
refuse options = delete
exclude = .mirror-sync.lock

[alpine]
path = /data/alpine
read only = yes
list = yes
max connections = 50

[alpine-partner]
path = /data/alpine
read only = yes
list = no
auth users = freedif
secrets file = /etc/rsyncd/secrets/users
strict modes = no
EOF

docker network create "$network" >/dev/null
docker run -d --name "$daemon" --network "$network" --read-only --tmpfs /run/rsyncd:uid=65534 \
    -v "$work/conf/rsyncd.conf:/etc/rsyncd/rsyncd.conf:ro" \
    -v "$secrets:/etc/rsyncd/secrets:ro" \
    -v "$work/data:/data:ro" \
    "$image" >/dev/null
sleep 2

docker run --rm --network "$network" -e DAEMON="$daemon" alpine:3.25 sh -eu -c '
apk add -q --no-cache rsync >/dev/null
fail() { echo "FAIL: $1"; exit 1; }
base="rsync://$DAEMON:8873"
modules=$(rsync "$base/")
echo "$modules" | grep -q "^alpine" || fail "public module not listed"
echo "$modules" | grep -q "alpine-partner" && fail "private module listed"
tree=$(rsync -r "$base/alpine/")
echo "$tree" | grep -q "v3.25/APKINDEX" || fail "public tree not served"
echo "$tree" | grep -q "mirror-sync.lock" && fail "lock file served"
RSYNC_PASSWORD=s3cret rsync -r "rsync://freedif@$DAEMON:8873/alpine-partner/" | grep -q APKINDEX || fail "partner login refused"
RSYNC_PASSWORD=wrong rsync "rsync://freedif@$DAEMON:8873/alpine-partner/" >/dev/null 2>&1 && fail "wrong password accepted"
mkdir /empty
rsync -r --delete /empty/ "$base/alpine/" >/dev/null 2>&1 && fail "write to read-only module accepted"
echo "rsyncd: all checks passed"
'

user=$(docker inspect "$daemon" --format '{{.Config.User}}')
[ "$user" = "65534:65534" ] || { echo "FAIL: runs as $user"; exit 1; }
docker logs "$daemon" 2>&1 | grep -q "rsyncd version" || { echo "FAIL: no daemon log on stdout"; exit 1; }
