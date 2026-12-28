#!/bin/sh
# Add OpenWrt releases to RELEASES in versions.env: sorted by version, without duplicates.
# Nothing else in the file changes. Fails, leaving the file untouched, on a bad argument or
# when the file has no single RELEASES line.
#   add-releases.sh 25.12.8 [25.12.9 ...]
set -eu

ROOT=$(cd "$(dirname "$0")/.." && pwd)
FILE=${VERSIONS_FILE:-$ROOT/versions.env}

die() {
	printf 'add-releases: %s\n' "$*" >&2
	exit 1
}

[ $# -gt 0 ] || die "usage: add-releases.sh <release>..."
for release in "$@"; do
	printf '%s\n' "$release" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+$' || die "not a release number: $release"
done
[ "$(grep -c '^RELEASES="[0-9. ]*"$' "$FILE")" = 1 ] || die "$FILE needs exactly one RELEASES=\"...\" line"

# shellcheck source=/dev/null
current=$(. "$FILE" && printf '%s' "$RELEASES")
# shellcheck disable=SC2086 # word splitting of the release list is intended
merged=$(printf '%s\n' $current "$@" | sort -u -t. -k1,1n -k2,2n -k3,3n | tr '\n' ' ' | sed 's/ $//')

tmp=$(mktemp "$FILE.XXXXXX")
trap 'rm -f "$tmp"' EXIT INT TERM
sed "s/^RELEASES=\".*\"\$/RELEASES=\"$merged\"/" "$FILE" > "$tmp"
chmod 0644 "$tmp"
# shellcheck source=/dev/null
[ "$(. "$tmp" && printf '%s' "$RELEASES")" = "$merged" ] || die "could not update RELEASES"
mv "$tmp" "$FILE"
trap - EXIT INT TERM
