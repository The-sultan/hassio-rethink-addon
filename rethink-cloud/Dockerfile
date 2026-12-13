# REPRODUCIBLE BUILD
# Every input below is pinned, so a given add-on version always produces the same
# image regardless of when (or how many times) the Supervisor rebuilds it:
#   - base image: exact docker-base release (Alpine 3.24, release 2026.11.1), not
#     `latest`. The Alpine release also fixes the nodejs/npm versions apk installs.
#   - rethink source: an exact commit SHA, not a branch head.
#   - npm dependencies: `npm ci` installs exactly what package-lock.json lists.
# To move any of them, change the value here AND bump `version` in config.yaml.
#
# Supervisor 2026.04+ no longer injects BUILD_FROM automatically, so the base
# image is set explicitly here. bashio + jq + tempio ship in this image.
FROM ghcr.io/home-assistant/base:3.24-2026.11.1

# Build dependencies: node + npm to build, git to fetch, openssl for the CA the
# server generates at runtime (rethink-cloud.ts shells out to `openssl`).
RUN apk add --no-cache nodejs npm git openssl

# rethink source: the fork that carries the F_V7 washer driver
# (The-sultan/rethink, branch f7-remote-start-config). The build fetches exactly
# RETHINK_COMMIT (full 40-char SHA), never the branch head, so pushing to the fork
# does not change what an existing add-on version builds. Because the SHA is part
# of the RUN command, changing it also invalidates Docker's cached layer.
# The final check fails the build if the checked-out commit is not the pinned one.
ARG RETHINK_REPO=https://github.com/The-sultan/rethink.git
ARG RETHINK_COMMIT=d3cb0fa24a5d887cc675ae76b7de3c810b59a877
RUN git init -q /opt/rethink \
 && git -C /opt/rethink remote add origin "${RETHINK_REPO}" \
 && git -C /opt/rethink fetch -q --depth 1 origin "${RETHINK_COMMIT}" \
 && git -C /opt/rethink checkout -q FETCH_HEAD \
 && test "$(git -C /opt/rethink rev-parse HEAD)" = "${RETHINK_COMMIT}" \
 && echo "rethink commit: ${RETHINK_COMMIT}"

# Upstream removed the nested rethink/ directory on 2026-06-04 (commit 10271b2);
# the Node project is at the repo root. run.sh's APP_DIR must match (/opt/rethink).
WORKDIR /opt/rethink
RUN npm ci --ignore-scripts \
    && npm run build \
    && npm prune --omit=dev \
    && npm cache clean --force

# Add-on entrypoint: reads options from /data/options.json, writes
# /data/config.json, then execs the server.
COPY run.sh /run.sh
RUN chmod a+x /run.sh

# Standard Home Assistant add-on labels.
ARG BUILD_ARCH=amd64
ARG BUILD_VERSION=0.1.0
LABEL \
  io.hass.name="rethink-cloud — local LG ThinQ server" \
  io.hass.description="Local LG ThinQ cloud emulator (rethink, built from The-sultan/rethink fork) packaged as a HA add-on" \
  io.hass.type="addon" \
  io.hass.version="${BUILD_VERSION}" \
  io.hass.arch="${BUILD_ARCH}" \
  io.hass.rethink.commit="${RETHINK_COMMIT}" \
  maintainer="The-sultan <farid.elias@gmail.com>"

CMD [ "/run.sh" ]
