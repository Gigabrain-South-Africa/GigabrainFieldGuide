# Giga Frost proxy: stock Caddy plus two Apache-2.0 modules.
#  - mholt/caddy-ratelimit        limits console sign-in attempts (the gateway has no attempt limit)
#  - WeidiDeng/caddy-cloudflare-ip trusts CF-Connecting-IP only from Cloudflare's published ranges
# Golden build: Caddy, its builder and both modules are pinned (same versions as the published 2.11.9 image).
# Change these only as part of a golden config update (docs/golden-config.md), then update IMG_PROXY in golden.lock.
FROM caddy:2.11.9-builder@sha256:409a9e515de42fb07fda78ac23b0c37f75d6a039858c399cad3de5c1c97eeeeb AS build
RUN xcaddy build v2.11.9 \
      --with github.com/mholt/caddy-ratelimit@v0.1.0 \
      --with github.com/WeidiDeng/caddy-cloudflare-ip@v0.0.0-20231130002422-f53b62aa13cb
FROM caddy:2.11.9@sha256:ba5419d52b77fc3e52d78418342ed27f009d9d36dbae790d12a5dfbbde1b4ab7
COPY --from=build /usr/bin/caddy /usr/bin/caddy
COPY site/ /srv/gigafrost/
LABEL org.opencontainers.image.title="Giga Frost proxy" \
      org.opencontainers.image.description="Caddy with sign-in rate limiting and Cloudflare client-IP for the Giga Frost gateway" \
      org.opencontainers.image.licenses="Apache-2.0" \
      org.opencontainers.image.vendor="Gigabrain" \
      org.opencontainers.image.source="https://github.com/Gigabrain-South-Africa/GigabrainFieldGuide"
