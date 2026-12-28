#!/bin/sh
# Print the stable OpenWrt releases of one series (default 25.12) that are newer than every release
# of RELEASES in versions.env and fully published on downloads.openwrt.org, one per line, oldest
# first. A release that is not complete ends the list: the releases after it wait, because the
# newest release of RELEASES must stay the newest of the series (and an old release that was
# dropped from RELEASES on purpose is never added again).
# Prints nothing when there is no such release. Exits non-zero, and prints nothing to stdout,
# when the answer is unknown (network error, unexpected HTTP status, unreadable index), so a
# broken check can never look like "no new release".
#
# A release counts as published only when everything this repository's build and tests read
# for it is there:
#   - the signed sha256sums of the build target and of the test rootfs target, the SDK and the
#     rootfs file they list (exactly one of each, as scripts/build.sh and scripts/test.sh need);
#   - the kmods directory (exactly one) with its packages.adb, the target packages.adb and the
#     base, luci and packages indexes of the architecture, which build.sh reads for its
#     dependency check;
#   - what "apk update" in the test rootfs (armsr/armv8) reads, from its distfeeds.list: the target
#     packages, the kmods directory (exactly one) and the base, luci, packages, routing, telephony
#     and video indexes of aarch64_generic.
# Release candidates (25.12.0-rc1) and snapshots do not match the stable name and are ignored.
#
# Overridable for tests: VERSIONS_FILE, DOWNLOADS (also file:// trees, where a directory listing
# is read from LISTING_SUFFIX, e.g. index.html), INDEX_URL, SERIES, MAX_TIME.
set -eu

ROOT=$(cd "$(dirname "$0")/.." && pwd)
VERSIONS_FILE=${VERSIONS_FILE:-$ROOT/versions.env}
DOWNLOADS=${DOWNLOADS:-https://downloads.openwrt.org/releases}
INDEX_URL=${INDEX_URL:-$DOWNLOADS/}
SERIES=${SERIES:-25.12}
# The rootfs scripts/test.sh runs the packages in.
TEST_TARGET=${TEST_TARGET:-armsr/armv8}
TEST_ARCH=${TEST_ARCH:-aarch64_generic}
LISTING_SUFFIX=${LISTING_SUFFIX:-}
# Seconds one request may take (the tests lower it).
MAX_TIME=${MAX_TIME:-120}

# shellcheck source=/dev/null
. "$VERSIONS_FILE"

die() {
	printf 'detect-releases: %s\n' "$*" >&2
	exit 1
}

TMP=$(mktemp -d) || exit 1
trap 'rm -rf "$TMP"' EXIT INT TERM

# try <url> <output>
# Returns 0 when the file is there and 1 when it is definitely absent (HTTP 404, or no such file
# for a file:// tree). Any other outcome (no connection, timeout, 5xx after retries, 403, ...)
# means "unknown" and ends the script.
try() {
	rc=0
	code=$(curl --silent --show-error --location --http1.1 --retry 3 --retry-delay 5 \
		--connect-timeout 20 --max-time "$MAX_TIME" \
		--write-out '%{http_code}' --output "$2" "$1") || rc=$?
	case "$rc:$code" in
	# 000 is what curl reports for a successful file:// transfer.
	0:200 | 0:000) return 0 ;;
	0:404 | 37:*) return 1 ;;
	esac
	die "cannot tell whether $1 exists (curl exit $rc, HTTP $code)"
}

# exists <url>: a HEAD request, so that a multi-hundred-MB SDK is never downloaded, also by a server
# that ignores a Range header.
exists() {
	rc=0
	code=$(curl --silent --show-error --location --http1.1 --head --retry 3 --retry-delay 5 \
		--connect-timeout 20 --max-time "$MAX_TIME" \
		--write-out '%{http_code}' --output /dev/null "$1") || rc=$?
	case "$rc:$code" in
	0:200 | 0:000) return 0 ;;
	0:404 | 37:*) return 1 ;;
	esac
	die "cannot tell whether $1 exists (curl exit $rc, HTTP $code)"
}

# one_listed <sha256sums> <name-regex>: print the single file name matching the regex, else fail.
one_listed() {
	found=$(sed -n 's/^[0-9a-f]\{64\} \*\(.*\)$/\1/p' "$1" | grep -E "^$2\$" || true)
	[ -n "$found" ] || return 1
	[ "$(printf '%s\n' "$found" | wc -l | tr -d ' ')" = 1 ] || return 1
	printf '%s\n' "$found"
}

# signed_sums <base-url> <name-regex>: the signed sums exist and list one matching file that exists.
signed_sums() {
	exists "$1/sha256sums.sig" || { echo "no sha256sums.sig in $1" >&2; return 1; }
	try "$1/sha256sums" "$TMP/sums" || { echo "no sha256sums in $1" >&2; return 1; }
	name=$(one_listed "$TMP/sums" "$2") || { echo "no single file like $2 in $1/sha256sums" >&2; return 1; }
	exists "$1/$name" || { echo "$name is listed but not published in $1" >&2; return 1; }
}

# kmods_dir <target-url>: set $kmods to the one kernel directory of <target-url>/kmods/ (the
# listing page is read from $LISTING_SUFFIX in file:// trees).
kmods_dir() {
	try "$1/kmods/$LISTING_SUFFIX" "$TMP/kmods" || { echo "no kmods listing in $1" >&2; return 1; }
	kmods=$(grep -oE 'href="[0-9][^"/]+/"' "$TMP/kmods" | sed -E 's/href="([^"]+)\/"/\1/' || true)
	[ -n "$kmods" ] && [ "$(printf '%s\n' "$kmods" | wc -l | tr -d ' ')" = 1 ] \
		|| { echo "expected one kmods directory in $1, got: ${kmods:-none}" >&2; return 1; }
}

release_complete() {
	base="$DOWNLOADS/$1"
	build="$base/targets/$TARGET"
	test_base="$base/targets/$TEST_TARGET"
	signed_sums "$build" 'openwrt-sdk-[^ ]*\.Linux-x86_64\.tar\.zst' || return 1
	signed_sums "$test_base" 'openwrt-[0-9.]+-armsr-armv8-rootfs\.tar\.gz' || return 1

	kmods_dir "$build" || return 1
	build_kmods=$kmods
	kmods_dir "$test_base" || return 1
	test_kmods=$kmods

	for index in "$build/kmods/$build_kmods/packages.adb" "$build/packages/packages.adb" \
		"$base/packages/$ARCH/base/packages.adb" "$base/packages/$ARCH/luci/packages.adb" \
		"$base/packages/$ARCH/packages/packages.adb" \
		"$test_base/kmods/$test_kmods/packages.adb" "$test_base/packages/packages.adb" \
		"$base/packages/$TEST_ARCH/base/packages.adb" "$base/packages/$TEST_ARCH/luci/packages.adb" \
		"$base/packages/$TEST_ARCH/packages/packages.adb" "$base/packages/$TEST_ARCH/routing/packages.adb" \
		"$base/packages/$TEST_ARCH/telephony/packages.adb" "$base/packages/$TEST_ARCH/video/packages.adb"; do
		exists "$index" || { echo "missing $index" >&2; return 1; }
	done
}

try "$INDEX_URL" "$TMP/index" || die "release index $INDEX_URL not found"
series_re=$(printf '%s' "$SERIES" | sed 's/\./\\./g')
# Only a plain "<series>.<n>/" link is a stable release: -rc1 and the like do not match.
listed=$(grep -oE "href=\"$series_re\.[0-9]+/\"" "$TMP/index" | sed -E 's/href="([^"]+)\/"/\1/' || true)
[ -n "$listed" ] || die "no $SERIES.x release in $INDEX_URL: the listing format may have changed"

# The newest release of the series that RELEASES already has: only newer ones are new.
newest=$(printf '%s\n' "$RELEASES" | tr ' ' '\n' | sed -n "s/^$series_re\\.\([0-9][0-9]*\)\$/\1/p" | sort -n | tail -n 1)
[ -n "$newest" ] || die "RELEASES has no release of the series $SERIES"

candidates=$(printf '%s\n' "$listed" | sort -u -t. -k1,1n -k2,2n -k3,3n)
for release in $candidates; do
	[ "${release##*.}" -gt "$newest" ] || continue
	if release_complete "$release"; then
		printf '%s\n' "$release"
	else
		echo "detect-releases: $release is listed but not fully published yet, it and the releases after it wait" >&2
		break
	fi
done
