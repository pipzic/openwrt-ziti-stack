#!/usr/bin/env bash
# Run every test case against a signed feed in a fresh ARM64 OpenWrt container.
# Needs an arm64 host and the openwrt-ziti-stack-builder image built for it.
#   test.sh <release> <feed-dir>
set -euo pipefail

release="${1:?usage: test.sh <release> <feed-dir>}"
feed="$(cd "${2:?usage: test.sh <release> <feed-dir>}" && pwd)"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
IMAGE="openwrt-ziti-stack-test:$release"

# The version the feed's package must report; EXPECT_ZET_VERSION overrides it to test an older feed.
expect_version="${EXPECT_ZET_VERSION:-$(. "$ROOT/versions.env" && echo "$ZET_VERSION")}"

# Official rootfs archive, verified through its signed sha256sums. OpenWrt's
# Docker Hub images carry a non-standard platform label that docker run rejects.
work="$(mktemp -d)"
cache="openwrt-ziti-stack-apk-$$"
trap 'rm -rf "$work"; docker volume rm -f "$cache" >/dev/null 2>&1' EXIT
docker volume create "$cache" >/dev/null
docker run --rm --user "$(id -u):$(id -g)" --env HOME=/tmp --volume "$work:/out" \
  --entrypoint /bin/bash openwrt-ziti-stack-builder -c \
  'source /opt/openwrt-ziti-stack/scripts/common.sh; verified_fetch "$1" armsr/armv8 "openwrt-[0-9.]+-armsr-armv8-rootfs\\.tar\\.gz" /out' \
  _ "$release"
docker import --platform linux/arm64 "$work"/openwrt-*-rootfs.tar.gz "$IMAGE" >/dev/null

for test_case in fetch install wrong-key tampered binary guard-unit lifecycle identity killswitch; do
  printf '=== %s: %s\n' "$release" "$test_case"
  # The binary case adds an nft rule in the container's own network namespace, and the
  # lifecycle case a routing rule, a route and a veth device. The killswitch case builds
  # network namespaces (NET_ADMIN and SYS_ADMIN; Docker's AppArmor profile forbids the mount
  # that "ip netns add" needs), forwards between them (the sysctls) and needs IPv6 on.
  caps=()
  case "$test_case" in
    binary|lifecycle) caps=(--cap-add NET_ADMIN) ;;
    killswitch)
      caps=(--cap-add NET_ADMIN --cap-add SYS_ADMIN --security-opt apparmor=unconfined
        --sysctl net.ipv4.ip_forward=1 --sysctl net.ipv6.conf.all.forwarding=1
        --sysctl net.ipv6.conf.all.disable_ipv6=0 --sysctl net.ipv6.conf.default.disable_ipv6=0) ;;
  esac
  docker run --rm --platform linux/arm64 "${caps[@]}" \
    --env "ZET_VERSION=$expect_version" \
    --volume "$cache:/apk-cache" --volume "$feed:/feed:ro" --volume "$ROOT/scripts:/test:ro" --volume "$ROOT:/repo:ro" \
    "$IMAGE" /bin/sh /test/test-in-rootfs.sh "$test_case" "$release"
done
docker rmi "$IMAGE" >/dev/null
printf 'all tests passed for %s\n' "$release"
