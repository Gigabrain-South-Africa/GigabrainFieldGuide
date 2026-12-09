# Giga Frost proxy: stock Caddy plus two Apache-2.0 modules.
#  - mholt/caddy-ratelimit        limits console sign-in attempts (the gateway has no attempt limit)
#  - WeidiDeng/caddy-cloudflare-ip trusts CF-Connecting-IP only from Cloudflare's published ranges
# Built from the newest caddy:builder at build time; tag it with the Caddy version it reports.
FROM caddy:builder AS build
RUN xcaddy build --with github.com/mholt/caddy-ratelimit --with github.com/WeidiDeng/caddy-cloudflare-ip
FROM caddy:latest
COPY --from=build /usr/bin/caddy /usr/bin/caddy
COPY site/ /srv/gigafrost/
LABEL org.opencontainers.image.title="Giga Frost proxy" \
      org.opencontainers.image.description="Caddy with sign-in rate limiting and Cloudflare client-IP for the Giga Frost gateway" \
      org.opencontainers.image.licenses="Apache-2.0" \
      org.opencontainers.image.vendor="Gigabrain" \
      org.opencontainers.image.source="https://github.com/Gigabrain-South-Africa/GigabrainFieldGuide"
