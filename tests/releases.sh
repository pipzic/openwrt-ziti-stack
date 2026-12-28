#!/bin/sh
# shellcheck shell=dash
# Unit tests for the automatic release handling:
#   - scripts/detect-releases.sh finds new, fully published stable releases;
#   - scripts/add-releases.sh adds them to versions.env.
#
# The "download server" is a directory tree read through file:// URLs; the script is
# started with DOWNLOADS pointing at it. No network is used, except the one case that
# needs a refused connection (127.0.0.1, port 1).
#
# Run it under POSIX sh and dash:  sh tests/releases.sh   dash tests/releases.sh
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/.." && pwd)
DETECT="$ROOT/scripts/detect-releases.sh"
ADD="$ROOT/scripts/add-releases.sh"

T=$(mktemp -d) || exit 2
trap 'rm -rf "$T"' EXIT INT TERM

FAILS=0
PASSES=0
pass() { PASSES=$((PASSES + 1)); }
fail() { FAILS=$((FAILS + 1)); echo "FAIL: $*" >&2; }
expect_equal() {
	if [ "$2" = "$3" ]; then pass; else fail "$1: expected '$3', got '$2'"; fi
}

TARGET_DIR=targets/mediatek/filogic
TEST_DIR=targets/armsr/armv8
TEST_ARCH=aarch64_generic

# mkrel <server-root> <release>: a completely published release.
mkrel() {
	b="$1/releases/$2"
	mkdir -p "$b/$TARGET_DIR/kmods/6.12.99-1-abc" "$b/$TARGET_DIR/packages" \
		"$b/$TEST_DIR/kmods/6.12.99-1-def" "$b/$TEST_DIR/packages" \
		"$b/packages/aarch64_cortex-a53/base" "$b/packages/aarch64_cortex-a53/luci" \
		"$b/packages/aarch64_cortex-a53/packages"
	for f in base luci packages routing telephony video; do mkdir -p "$b/packages/$TEST_ARCH/$f"; done
	sdk="openwrt-sdk-$2-mediatek-filogic_gcc-14.3.0_musl.Linux-x86_64.tar.zst"
	rootfs="openwrt-$2-armsr-armv8-rootfs.tar.gz"
	echo sdk > "$b/$TARGET_DIR/$sdk"
	echo rootfs > "$b/$TEST_DIR/$rootfs"
	zero=0000000000000000000000000000000000000000000000000000000000000000
	{
		echo "$zero *openwrt-$2-mediatek-filogic-cudy_wr3000p-v1-squashfs-sysupgrade.itb"
		echo "$zero *$sdk"
	} > "$b/$TARGET_DIR/sha256sums"
	echo "$zero *$rootfs" > "$b/$TEST_DIR/sha256sums"
	echo sig > "$b/$TARGET_DIR/sha256sums.sig"
	echo sig > "$b/$TEST_DIR/sha256sums.sig"
	{
		echo '<tr><td class="n"><a href="../">Parent</a></td></tr>'
		echo '<tr><td class="n"><a href="6.12.99-1-abc/">6.12.99-1-abc/</a></td></tr>'
	} > "$b/$TARGET_DIR/kmods/index.html"
	{
		echo '<tr><td class="n"><a href="../">Parent</a></td></tr>'
		echo '<tr><td class="n"><a href="6.12.99-1-def/">6.12.99-1-def/</a></td></tr>'
	} > "$b/$TEST_DIR/kmods/index.html"
	for f in "$TARGET_DIR/kmods/6.12.99-1-abc" "$TARGET_DIR/packages" \
		"$TEST_DIR/kmods/6.12.99-1-def" "$TEST_DIR/packages" \
		packages/aarch64_cortex-a53/base packages/aarch64_cortex-a53/luci \
		packages/aarch64_cortex-a53/packages packages/$TEST_ARCH/base packages/$TEST_ARCH/luci \
		packages/$TEST_ARCH/packages packages/$TEST_ARCH/routing packages/$TEST_ARCH/telephony \
		packages/$TEST_ARCH/video; do
		echo adb > "$b/$f/packages.adb"
	done
}

# mkserver <dir> <release>...: a server with these releases plus the index page listing them
# and whatever extra entries the test adds through EXTRA_INDEX.
mkserver() {
	srv="$1"
	shift
	mkdir -p "$srv/releases"
	{
		echo '<html><body><table>'
		echo '<tr><td class="n"><a href="../">Parent Directory</a></td></tr>'
		echo '<tr><td class="n"><a href="23.05.5/">23.05.5/</a></td></tr>'
		echo '<tr><td class="n"><a href="faillogs-25.12/">faillogs-25.12/</a></td></tr>'
		echo '<tr><td class="n"><a href="packages-25.12/">packages-25.12/</a></td></tr>'
		for r in "$@"; do
			echo "<tr><td class=\"n\"><a href=\"$r/\">$r/</a></td></tr>"
		done
		printf '%s' "${EXTRA_INDEX:-}"
		echo '</table></body></html>'
	} > "$srv/releases/index.html"
	for r in "$@"; do
		case "$r" in
		*-rc*) ;;
		*) mkrel "$srv" "$r" ;;
		esac
	done
}

VERSIONS="$T/versions.env"
cat > "$VERSIONS" <<'EOF'
RELEASES="25.12.0 25.12.7"
TARGET=mediatek/filogic
ARCH=aarch64_cortex-a53
EOF

# detect <server-dir>: run the script against the tree; sets OUT, ERR and RC.
detect() {
	export LISTING_SUFFIX=index.html
	OUT=$(DOWNLOADS="file://$1/releases" INDEX_URL="file://$1/releases/index.html" \
		VERSIONS_FILE="$VERSIONS" sh "$DETECT" 2> "$T/err")
	RC=$?
	ERR=$(cat "$T/err")
}

# A fresh server for a case: sets S to its directory.
newsrv() {
	S="$T/srv-$1"
	rm -rf "$S"
}

# --- detect-releases.sh -------------------------------------------------------------------

newsrv new
mkserver "$S" 25.12.0 25.12.7 25.12.8
detect "$S"
expect_equal "new release: output" "$OUT" "25.12.8"
expect_equal "new release: exit" "$RC" 0

newsrv known
mkserver "$S" 25.12.0 25.12.7
detect "$S"
expect_equal "only known releases: output" "$OUT" ""
expect_equal "only known releases: exit" "$RC" 0

newsrv rc
export EXTRA_INDEX='<tr><td class="n"><a href="25.12.8-rc1/">25.12.8-rc1/</a></td></tr>
<tr><td class="n"><a href="25.12.8-rc2/">25.12.8-rc2/</a></td></tr>
<tr><td class="n"><a href="25.12-SNAPSHOT/">25.12-SNAPSHOT/</a></td></tr>
'
mkserver "$S" 25.12.0 25.12.7
mkrel "$S" 25.12.8-rc1
detect "$S"
expect_equal "rc and snapshot ignored: output" "$OUT" ""
expect_equal "rc and snapshot ignored: exit" "$RC" 0
unset EXTRA_INDEX

newsrv other-series
export EXTRA_INDEX='<tr><td class="n"><a href="25.11.9/">25.11.9/</a></td></tr>
<tr><td class="n"><a href="26.12.0/">26.12.0/</a></td></tr>
'
mkserver "$S" 25.12.0 25.12.7
mkrel "$S" 25.11.9
mkrel "$S" 26.12.0
detect "$S"
expect_equal "other series ignored: output" "$OUT" ""
unset EXTRA_INDEX

newsrv several
mkserver "$S" 25.12.0 25.12.7 25.12.10 25.12.8 25.12.9
detect "$S"
expect_equal "several new: numeric order" "$OUT" "25.12.8
25.12.9
25.12.10"

# A release with one missing piece is skipped, whichever piece it is.
for piece in \
	"$TARGET_DIR/sha256sums" "$TARGET_DIR/sha256sums.sig" \
	"$TEST_DIR/sha256sums" "$TEST_DIR/sha256sums.sig" \
	"$TARGET_DIR/openwrt-sdk-25.12.8-mediatek-filogic_gcc-14.3.0_musl.Linux-x86_64.tar.zst" \
	"$TEST_DIR/openwrt-25.12.8-armsr-armv8-rootfs.tar.gz" \
	"$TARGET_DIR/kmods/index.html" "$TARGET_DIR/kmods/6.12.99-1-abc/packages.adb" \
	"$TARGET_DIR/packages/packages.adb" \
	packages/aarch64_cortex-a53/base/packages.adb packages/aarch64_cortex-a53/luci/packages.adb \
	packages/aarch64_cortex-a53/packages/packages.adb \
	"$TEST_DIR/kmods/index.html" "$TEST_DIR/kmods/6.12.99-1-def/packages.adb" "$TEST_DIR/packages/packages.adb" \
	packages/aarch64_generic/base/packages.adb packages/aarch64_generic/luci/packages.adb \
	packages/aarch64_generic/packages/packages.adb packages/aarch64_generic/routing/packages.adb \
	packages/aarch64_generic/telephony/packages.adb packages/aarch64_generic/video/packages.adb; do
	newsrv partial
	mkserver "$S" 25.12.0 25.12.7 25.12.8
	rm "$S/releases/25.12.8/$piece"
	detect "$S"
	expect_equal "partial release without $piece: output" "$OUT" ""
	expect_equal "partial release without $piece: exit" "$RC" 0
	case "$ERR" in
	*"25.12.8 is listed but not fully published"*) pass ;;
	*) fail "partial release without $piece: no skip message in '$ERR'" ;;
	esac
done

# An unfinished release ends the list: the newest release of RELEASES must stay the newest.
newsrv partial-mixed
mkserver "$S" 25.12.0 25.12.7 25.12.8 25.12.9
rm "$S/releases/25.12.8/packages/aarch64_cortex-a53/luci/packages.adb"
detect "$S"
expect_equal "unfinished first, complete second: nothing" "$OUT" ""
newsrv partial-last
mkserver "$S" 25.12.0 25.12.7 25.12.8 25.12.9
rm "$S/releases/25.12.9/packages/aarch64_cortex-a53/luci/packages.adb"
detect "$S"
expect_equal "complete first, unfinished second: the first" "$OUT" "25.12.8"

# A release older than the newest of RELEASES is never added (the owner may have dropped it).
newsrv older
mkserver "$S" 25.12.0 25.12.1 25.12.5 25.12.6 25.12.7 25.12.8
detect "$S"
expect_equal "older releases that are not in RELEASES: only the newer one" "$OUT" "25.12.8"
printf 'RELEASES="25.12.5"\nTARGET=mediatek/filogic\nARCH=aarch64_cortex-a53\n' > "$T/v5.env"
VERSIONS_SAVE=$VERSIONS
VERSIONS="$T/v5.env"
mkserver "$S" 25.12.0 25.12.4 25.12.5 25.12.6 25.12.7
detect "$S"
expect_equal "RELEASES=25.12.5: 25.12.0-4 are not added" "$OUT" "25.12.6
25.12.7"
VERSIONS=$VERSIONS_SAVE

newsrv two-kmods
mkserver "$S" 25.12.0 25.12.7 25.12.8
echo '<a href="6.12.100-1-def/">6.12.100-1-def/</a>' >> "$S/releases/25.12.8/$TARGET_DIR/kmods/index.html"
detect "$S"
expect_equal "two kmods directories: output" "$OUT" ""

newsrv two-sdk
mkserver "$S" 25.12.0 25.12.7 25.12.8
zero=0000000000000000000000000000000000000000000000000000000000000000
echo "$zero *openwrt-sdk-25.12.8-other.Linux-x86_64.tar.zst" >> "$S/releases/25.12.8/$TARGET_DIR/sha256sums"
detect "$S"
expect_equal "two SDK files listed: output" "$OUT" ""

# "Unknown" must fail, never look like "nothing new".
newsrv no-index
mkserver "$S" 25.12.0 25.12.7 25.12.8
rm "$S/releases/index.html"
detect "$S"
expect_equal "missing index: output" "$OUT" ""
[ "$RC" -ne 0 ] && pass || fail "missing index: exit code is 0"

newsrv bad-index
mkserver "$S" 25.12.0 25.12.7 25.12.8
echo '<html><body>Service temporarily unavailable</body></html>' > "$S/releases/index.html"
detect "$S"
expect_equal "unparsable index: output" "$OUT" ""
[ "$RC" -ne 0 ] && pass || fail "unparsable index: exit code is 0"

OUT=$(DOWNLOADS="http://127.0.0.1:1/releases" VERSIONS_FILE="$VERSIONS" sh "$DETECT" 2> "$T/err")
RC=$?
expect_equal "refused connection: output" "$OUT" ""
[ "$RC" -ne 0 ] && pass || fail "refused connection: exit code is 0"

# --- real HTTP: status codes and a server that ignores Range ----------------------------------

PYTHON=${ZITI_TEST_PYTHON:-python3}
if command -v "$PYTHON" > /dev/null 2>&1; then
	newsrv http
	mkserver "$S" 25.12.0 25.12.7 25.12.8
	rm -f "$T/port"
	"$PYTHON" "$HERE/bin/httpd.py" "$S" "$T/port" &
	HTTPD=$!
	trap 'kill $HTTPD 2> /dev/null; rm -rf "$T"' EXIT INT TERM
	n=0
	while [ ! -s "$T/port" ] && [ "$n" -lt 100 ]; do sleep 0.1; n=$((n + 1)); done
	PORT=$(cat "$T/port" 2> /dev/null || echo 0)

	# detect_http: the script against the server; a request that does not end is cut after 10 s.
	detect_http() {
		export LISTING_SUFFIX=
		OUT=$(DOWNLOADS="http://127.0.0.1:$PORT/releases" VERSIONS_FILE="$VERSIONS" MAX_TIME=10 sh "$DETECT" 2> "$T/err")
		RC=$?
		ERR=$(cat "$T/err")
	}
	detect_http
	expect_equal "http: new release" "$OUT" "25.12.8"
	expect_equal "http: exit" "$RC" 0

	for status in 403 500 503; do
		echo "$status" > "$S/releases/25.12.8/packages/aarch64_cortex-a53/base/packages.adb.code"
		detect_http
		expect_equal "http $status on an index: output" "$OUT" ""
		[ "$RC" -ne 0 ] && pass || fail "http $status on an index: exit code is 0"
		case "$ERR" in
		*"HTTP $status"*) pass ;;
		*) fail "http $status on an index: no explanation in '$ERR'" ;;
		esac
	done
	rm -f "$S/releases/25.12.8/packages/aarch64_cortex-a53/base/packages.adb.code"
	echo 403 > "$S/releases/.code"
	detect_http
	[ "$RC" -ne 0 ] && pass || fail "http 403 on the release index: exit code is 0"
	rm -f "$S/releases/.code"

	# 404 on a part of the release is "not finished yet", not an error.
	rm "$S/releases/25.12.8/packages/aarch64_cortex-a53/base/packages.adb"
	detect_http
	expect_equal "http 404 on an index: output" "$OUT" ""
	expect_equal "http 404 on an index: exit" "$RC" 0
	echo adb > "$S/releases/25.12.8/packages/aarch64_cortex-a53/base/packages.adb"

	# A server that ignores Range and streams the SDK forever: the probe must not read the body.
	: > "$S/releases/25.12.8/$TARGET_DIR/openwrt-sdk-25.12.8-mediatek-filogic_gcc-14.3.0_musl.Linux-x86_64.tar.zst.endless"
	start=$(date +%s)
	detect_http
	elapsed=$(($(date +%s) - start))
	expect_equal "endless SDK body: output" "$OUT" "25.12.8"
	[ "$elapsed" -lt 30 ] && pass || fail "endless SDK body: the probe read the body ($elapsed s)"
	kill $HTTPD 2> /dev/null
	trap 'rm -rf "$T"' EXIT INT TERM
else
	echo "releases: $PYTHON not found, the HTTP cases are skipped" >&2
fi

# --- add-releases.sh ----------------------------------------------------------------------

addfile() {
	printf '%s\n' "# comment" 'RELEASES="25.12.0 25.12.2 25.12.9"' 'TARGET=mediatek/filogic' 'ARCH=aarch64_cortex-a53' \
		'PACKAGE_RELEASE=33' > "$T/add.env"
}

addfile
VERSIONS_FILE="$T/add.env" sh "$ADD" 25.12.10 25.12.3 2> "$T/err"
expect_equal "add: exit" "$?" 0
expect_equal "add: RELEASES line" "$(grep '^RELEASES=' "$T/add.env")" 'RELEASES="25.12.0 25.12.2 25.12.3 25.12.9 25.12.10"'
expect_equal "add: other lines kept" "$(grep -v '^RELEASES=' "$T/add.env" | tr '\n' '|')" '# comment|TARGET=mediatek/filogic|ARCH=aarch64_cortex-a53|PACKAGE_RELEASE=33|'

VERSIONS_FILE="$T/add.env" sh "$ADD" 25.12.9 25.12.3 2> "$T/err"
expect_equal "add known: unchanged" "$(grep '^RELEASES=' "$T/add.env")" 'RELEASES="25.12.0 25.12.2 25.12.3 25.12.9 25.12.10"'

addfile
cp "$T/add.env" "$T/add.orig"
for bad in "25.12" "25.12.8-rc1" "25.12.8; rm -rf /" '$(id)' ""; do
	VERSIONS_FILE="$T/add.env" sh "$ADD" "$bad" 2> "$T/err"
	[ "$?" -ne 0 ] && pass || fail "add bad argument '$bad': exit code is 0"
	cmp -s "$T/add.env" "$T/add.orig" && pass || fail "add bad argument '$bad': file changed"
done
VERSIONS_FILE="$T/add.env" sh "$ADD" 2> "$T/err"
[ "$?" -ne 0 ] && pass || fail "add without arguments: exit code is 0"

printf '%s\n' 'TARGET=x' > "$T/add.env"
VERSIONS_FILE="$T/add.env" sh "$ADD" 25.12.8 2> "$T/err"
[ "$?" -ne 0 ] && pass || fail "add without a RELEASES line: exit code is 0"

# The real versions.env must stay in the shape the script edits.
cp "$ROOT/versions.env" "$T/real.env"
VERSIONS_FILE="$T/real.env" sh "$ADD" 25.12.99 2> "$T/err"
expect_equal "real versions.env: add" "$?" 0
case "$(grep '^RELEASES=' "$T/real.env")" in
*' 25.12.99"') pass ;;
*) fail "real versions.env: 25.12.99 is not last" ;;
esac

# --- the new release reaches every job that reads versions.env --------------------------------
# build.yml adds the new releases to versions.env in each job (build, sign, test, config). The
# signing job takes the newest SDK from RELEASES and compares the feed directories with it: with
# the new release added, the new directory is expected, and without it the feed layout is refused.

LAYOUT="$T/layout"
rm -rf "$LAYOUT"
mkdir -p "$LAYOUT/feed"
cp "$ROOT/versions.env" "$LAYOUT/versions.env"
layout() { VERSIONS_FILE="$LAYOUT/versions.env" ROOT_UNDER_TEST=$ROOT bash -c 'source "$ROOT_UNDER_TEST/scripts/common.sh"; "$@"' _ "$@" 2> "$T/err"; }
for r in $(. "$ROOT/versions.env"; echo $RELEASES); do mkdir -p "$LAYOUT/feed/$r"; done
layout check_feed_layout "$LAYOUT/feed"
expect_equal "layout: the feed of the released versions.env" "$?" 0
mkdir -p "$LAYOUT/feed/25.12.88"
layout check_feed_layout "$LAYOUT/feed"
[ "$?" -ne 0 ] && pass || fail "layout: a release directory that versions.env lacks is accepted"
VERSIONS_FILE="$LAYOUT/versions.env" sh "$ADD" 25.12.88 2> "$T/err"
layout check_feed_layout "$LAYOUT/feed"
expect_equal "layout: the new release added to versions.env" "$?" 0
expect_equal "layout: the new release is the newest (its SDK is the one signing uses)" \
	"$(VERSIONS_FILE="$LAYOUT/versions.env" ROOT_UNDER_TEST=$ROOT bash -c 'source "$ROOT_UNDER_TEST/scripts/common.sh"; echo "${RELEASES##* }"')" 25.12.88
rmdir "$LAYOUT/feed/25.12.88"
layout check_feed_layout "$LAYOUT/feed"
[ "$?" -ne 0 ] && pass || fail "layout: a missing release directory is accepted"

# Every job of build.yml that reads versions.env adds the new releases first.
for job in config build sign test; do
	if awk -v job="$job" '
		$0 ~ "^  " job ":$" { in_job = 1; next }
		in_job && /^  [a-z]+:$/ { in_job = 0 }
		in_job && /scripts\/add-releases.sh/ { found = 1 }
		END { exit !found }' "$ROOT/.github/workflows/build.yml"; then pass; else fail "build.yml: job $job does not add the new releases"; fi
done

echo "releases: $PASSES passed, $FAILS failed"
[ "$FAILS" -eq 0 ]
