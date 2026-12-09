# Giga Frost gateway image

Published as `ghcr.io/gigabrain-south-africa/giga-frost` (tags `v2.4.0-skin5`, `latest`).

- Base: Giga Frost console build = upstream Bifrost `transports/v2.4.0` + `licenses/giga-frost-changes.patch`
  (built with `/opt/gigaforge-bifrost/ui-skin/build.sh`, image `gigaforge/giga-frost:v2.4.0-skin5`).
- This folder adds only the licence files (`/licenses` in the image) and OCI labels.
- Licence: Apache-2.0 (upstream Bifrost). See `licenses/NOTICE`.
- Secret scan before publishing (2026-12-09): the only added layer is `/app/main`; no keys, tokens,
  internal host names or addresses; the matches for "PRIVATE KEY" and 10.0.0.100 are upstream UI placeholders.

Rebuild and publish:

    docker build -t ghcr.io/gigabrain-south-africa/giga-frost:<tag> gateway/
    docker push ghcr.io/gigabrain-south-africa/giga-frost:<tag>
