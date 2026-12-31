# The official rootfs of one OpenWrt release, checked by its signed sha256sums.
ARG RELEASE
ARG ROOTFS
FROM --platform=linux/amd64 docker.io/library/debian:12-slim AS fetch
ARG RELEASE
ARG ROOTFS
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates curl gawk signify-openbsd
COPY versions.env /src/versions.env
COPY keys /src/keys
COPY scripts/common.sh /src/scripts/common.sh
RUN bash -c 'set -euo pipefail; source /src/scripts/common.sh; \
    file=$(verified_fetch "$RELEASE" "$ROOTFS" "openwrt-[0-9.]+-${ROOTFS/\//-}-rootfs\\.tar\\.gz" /tmp/rootfs); \
    mkdir /rootfs; tar -xzf "$file" -C /rootfs'

FROM scratch
COPY --from=fetch /rootfs/ /
