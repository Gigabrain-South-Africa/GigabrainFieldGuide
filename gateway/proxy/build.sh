#!/usr/bin/env bash
# Build and (with --push) publish ghcr.io/gigabrain-south-africa/giga-frost-proxy:<caddy version> and :latest.
set -euo pipefail
cd "$(dirname "$0")"
img=ghcr.io/gigabrain-south-africa/giga-frost-proxy
docker build --pull -t "$img:build" .
ver=$(docker run --rm "$img:build" caddy version | awk '{print $1}' | sed 's/^v//')
docker tag "$img:build" "$img:$ver"; docker tag "$img:build" "$img:latest"; docker rmi "$img:build" >/dev/null
echo "built $img:$ver"
if [[ ${1-} == --push ]]; then docker push -q "$img:$ver"; docker push -q "$img:latest"; fi
