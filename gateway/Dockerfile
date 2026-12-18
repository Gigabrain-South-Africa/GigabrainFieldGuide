# Giga Frost gateway image, as published to ghcr.io/gigabrain-south-africa/giga-frost.
# Base: the Giga Frost console build (upstream Bifrost transports/v2.4.0 + licenses/giga-frost-changes.patch,
# built with /opt/gigaforge-bifrost/ui-skin/build.sh). This layer adds the licence files and image labels only.
# Pinned by digest (image ID of the local console build); the published result is pinned in golden.lock (IMG_GATEWAY).
ARG BASE=gigaforge/giga-frost:v2.4.0-skin5@sha256:b902c478400dda0bcbfb2ca46343b39a685a121c2e2f3c4d4bc11ef311aebda8
FROM ${BASE}
COPY licenses/ /licenses/
LABEL org.opencontainers.image.title="Giga Frost" \
      org.opencontainers.image.description="Giga Frost gateway: restyled Bifrost v2.4.0 (Apache-2.0) for the Gigabrain Field Guide" \
      org.opencontainers.image.vendor="Gigabrain SA (RF) (Pty) Ltd" \
      org.opencontainers.image.licenses="Apache-2.0" \
      org.opencontainers.image.version="v2.4.0-skin5" \
      org.opencontainers.image.base.name="docker.io/maximhq/bifrost:v2.4.0" \
      org.opencontainers.image.url="https://www.gigabrain.africa"
