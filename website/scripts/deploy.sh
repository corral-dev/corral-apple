#!/usr/bin/env bash
# Publish a committed Corral site artifact to the existing static gateway.
set -euo pipefail
cd "$(dirname "$0")/.."

if [ -n "$(git status --porcelain -- .)" ]; then
  echo 'Commit website source before publishing.' >&2
  exit 1
fi
origin=${CORRAL_SITE_SSH_HOST:-tokyo}
revision=$(git rev-parse --short=12 HEAD)
root=/root/stacks/openresty/html/corral
staging=$(ssh -o BatchMode=yes "$origin" "mkdir -p '$root/releases' '$root/assets' && mktemp -d '$root/releases/.stage.XXXXXX'")
trap 'ssh -o BatchMode=yes "$origin" "rm -rf -- \"$staging\""' EXIT

npm ci --no-audit --no-fund
npm run build
rsync -az --timeout=45 dist/ "$origin:$staging/"
rsync -az --timeout=45 scripts/openresty.conf "$origin:$staging/.openresty.conf"

ssh -o BatchMode=yes "$origin" bash -s -- "$staging" "$revision" <<'REMOTE'
set -euo pipefail
root=/root/stacks/openresty/html/corral
conf=/root/stacks/openresty/conf.d/sites/16-corral.conf
stage=$1
revision=$2
[[ $stage == "$root/releases/.stage."* ]]
[[ $revision =~ ^[a-f0-9]{12}$ ]]
exec 9>"$root/.publish.lock"
flock -n 9
test -s "$stage/index.html"
test -s "$stage/privacy/index.html"
test -s "$stage/terms/index.html"
chmod 755 "$stage"
cp -a "$stage/assets/." "$root/assets/"
dest="$root/releases/$revision"
if [[ -d $dest ]]; then
  diff -qr "$stage" "$dest"
else
  mv "$stage" "$dest"
fi

previous=$(readlink "$root/current" || true)
tmp_link="$root/.current-$revision"
if [[ -f $conf ]]; then
  cp -p "$conf" "$root/.openresty-before-$revision"
fi

activate() {
  ln -s "$1" "$tmp_link"
  mv -Tf "$tmp_link" "$root/current"
}
rollback() {
  if [[ -n $previous ]]; then
    activate "$previous"
  else
    rm -f "$root/current"
  fi
  if [[ -f $root/.openresty-before-$revision ]]; then
    mv -f "$root/.openresty-before-$revision" "$conf"
  else
    rm -f "$conf"
  fi
  docker exec openresty nginx -t && docker exec openresty nginx -s reload
}

check_origin() {
  local attempt
  for attempt in 1 2 3 4 5; do
    if curl --noproxy '*' --max-time 4 --fail --silent --resolve corral.caozc.com:443:127.0.0.1 "https://corral.caozc.com$1" | grep -Fq "$2"; then
      return 0
    fi
    sleep 1
  done
  curl --noproxy '*' --max-time 4 --fail --silent --show-error --resolve corral.caozc.com:443:127.0.0.1 "https://corral.caozc.com$1" | grep -Fq "$2"
}

check_voice() {
  local reply attempt
  for attempt in 1 2 3 4 5; do
    if reply=$(curl --noproxy '*' --max-time 6 --silent --show-error --http1.1 \
        --resolve corral.caozc.com:443:127.0.0.1 \
        -H 'Connection: Upgrade' -H 'Upgrade: websocket' -H 'Sec-WebSocket-Version: 13' \
        -H 'Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==' \
        -w ':%{http_code}' https://corral.caozc.com/v1/voice/ws) &&
        [[ $reply == *'"error":"unauthorized"'*:401 ]]; then
      return 0
    fi
    sleep 1
  done
  echo 'Voice relay did not return its authentication challenge.' >&2
  return 1
}

activate "releases/$revision"
cp "$dest/.openresty.conf" "$conf"
if ! { docker exec openresty nginx -t &&
       docker exec openresty nginx -s reload &&
       check_origin / '<title>Corral — Coding agents on your Mac</title>' &&
       check_origin /terms/ '<title>Terms of Use — Corral</title>' &&
       check_origin /privacy/ '<title>Privacy — Corral</title>' &&
       check_voice; }; then
  rollback
  exit 1
fi
printf 'Corral website revision %s verified on origin.\n' "$revision"
REMOTE
