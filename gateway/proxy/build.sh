#!/usr/bin/env bash
# Build and (with --push) publish ghcr.io/gigabrain-south-africa/giga-frost-proxy:<caddy version> (and :latest).
# The Dockerfile pins every input. After a push, put the new digest in golden.lock (IMG_PROXY) and let the
# "Golden config check" workflow scan it before the tool uses it.
set -euo pipefail
cd "$(dirname "$0")"
img=ghcr.io/gigabrain-south-africa/giga-frost-proxy
docker build -t "$img:build" .
ver=$(docker run --rm "$img:build" caddy version | awk '{print $1}' | sed 's/^v//')
docker tag "$img:build" "$img:$ver"; docker tag "$img:build" "$img:latest"; docker rmi "$img:build" >/dev/null
echo "built $img:$ver"
if [[ ${1-} == --push ]]; then docker push -q "$img:$ver"; docker push -q "$img:latest"; fi
