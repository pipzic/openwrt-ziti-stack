#!/bin/sh
# shellcheck shell=dash
# Stop the build unless every dependency that the upstream configure step fetched is at the
# pinned commit. Upstream fetches them with FetchContent by tag, and subcommands.c by the
# moving branch "main"; a tag can be moved too, and this build runs that source as is.
#   check-deps.sh <_deps directory> <name>=<commit>...
# <name> is the FetchContent name, so the checkout is <_deps>/<name>-src. A pinned dependency
# that is missing or is not a git checkout fails, and so does a checkout nobody pinned (a
# dependency that a new upstream version started to fetch).
set -eu

fail() {
	echo "FAIL: $*" >&2
	exit 1
}

[ "$#" -ge 2 ] || fail "usage: check-deps.sh <_deps directory> <name>=<commit>..."
deps="$1"
shift
[ -d "$deps" ] || fail "$deps does not exist (the upstream configure step did not run)"

for pin in "$@"; do
	name="${pin%%=*}"
	want="${pin#*=}"
	echo "$want" | grep -Eqx '[0-9a-f]{40}' || fail "$name: '$want' is not a full commit id (see versions.env)"
	dir="$deps/$name-src"
	[ -e "$dir/.git" ] || fail "$name: $dir is not a git checkout"
	got="$(git -C "$dir" rev-parse HEAD)" || fail "$name: git cannot read $dir"
	[ "$got" = "$want" ] || fail "$name: checked out $got, pinned $want (update versions.env after reviewing the change)"
	echo "ok: $name at $want"
done

for dir in "$deps"/*-src; do
	[ -e "$dir" ] || continue
	base="${dir##*/}"
	name="${base%-src}"
	for pin in "$@"; do
		[ "${pin%%=*}" = "$name" ] && continue 2
	done
	fail "$name: upstream fetched a dependency that is not pinned ($dir)"
done
