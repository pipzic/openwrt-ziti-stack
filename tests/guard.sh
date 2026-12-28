#!/bin/sh
# shellcheck shell=dash
# Unit tests for the shell code this project changed in 1.22.1-r33:
#   - ziti-boot-guard: identities_json reads the tunneler's dump in the 1.22 layout
#     (Data.Dumps) and in the 1.18 layout (Data[identity]); tunnel_health counts the
#     authenticated identities in a pretty-printed dump.
#   - the init script: checked_log_level and verbosity_for.
#
# Run it under POSIX sh, dash and BusyBox ash:  sh tests/guard.sh   dash tests/guard.sh
# The guard file is sourced with ZITI_GUARD_SOURCE_ONLY set, so none of its commands run;
# everything that touches the router (uci, ip, the tunneler) is replaced by a mock below.
#
# jsonfilter: OpenWrt's tool is used when USE_REAL_JSONFILTER=1 (inside an OpenWrt
# rootfs); otherwise tests/bin/jsonfilter, a small stand-in, is put first in PATH.
#
#!NOTE: a function that loses its change must make a test here fail; the mapping is in
# README.md, section Tests.
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/.." && pwd)
GUARD="$ROOT/packages/ziti-edge-tunnel/files/usr/libexec/ziti-boot-guard"
INIT_FILE="$ROOT/packages/ziti-edge-tunnel/files/etc/init.d/ziti-edge-tunnel"
# Overridable so the mutation checks can run the same tests against a modified copy.
GUARD=${ZITI_TEST_GUARD:-$GUARD}
INIT_FILE=${ZITI_TEST_INIT:-$INIT_FILE}

[ -n "${USE_REAL_JSONFILTER:-}" ] || PATH="$HERE/bin:$PATH"
command -v jsonfilter >/dev/null 2>&1 || { echo "jsonfilter is not available" >&2; exit 2; }

T=$(mktemp -d) || exit 2
trap 'rm -rf "$T"' EXIT INT TERM

FAILS=0
PASSES=0
pass() { PASSES=$((PASSES + 1)); }
fail() { FAILS=$((FAILS + 1)); echo "FAIL: $*" >&2; }
expect_equal() {
	if [ "$2" = "$3" ]; then pass; else fail "$1: expected '$3', got '$2'"; fi
}
expect_contains() {
	case "$2" in *"$3"*) pass ;; *) fail "$1: '$3' not found in '$2'" ;; esac
}
expect_file() {
	if [ -e "$2" ]; then pass; else fail "$1"; fi
}
expect_no_file() {
	if [ ! -e "$2" ]; then pass; else fail "$1"; fi
}
expect_missing() {
	case "$2" in *"$3"*) fail "$1: '$3' found in '$2'" ;; *) pass ;; esac
}

ZITI_GUARD_SOURCE_ONLY=1
export ZITI_GUARD_SOURCE_ONLY
# shellcheck disable=SC1090
. "$GUARD" || { echo "cannot source the guard" >&2; exit 2; }

# ---- mocks (after sourcing, so they replace the guard's own functions) ----
IDENT_DIR="$T/identities"
# shellcheck disable=SC2034  # read by the sourced guard
RUNTIME="$IDENT_DIR/config.json"
AUTH_ALL="$T/auth-all"
mkdir -p "$IDENT_DIR"

RUNNING=1
# The tunneler's answers: bounded <out> <limit> ziti-edge-tunnel <command> copies a fixture.
bounded() {
	case "$4" in
		tunnel_status) cat "$T/status.json" > "$1" ;;
		dump) cat "$T/dump.json" > "$1" ;;
		*) return 1 ;;
	esac
}
tunnel_running() { [ "$RUNNING" = 1 ]; }
cfg_status_timeout() { echo 4; }
log() { :; }
wan_up() { return 0; }
remember_fabric_names() { :; }
remember_service_names() { :; }
remember_service_prefixes() { :; }
refresh_probe_pool() { :; }
explicit_targets() { :; }
probe_targets() { :; }

# ---- fixtures ----
# A dump as the tunneler prints it: pretty-printed JSON, one identity text per line
# (the text is a JSON string, so its line breaks are \n escapes). $1 is the identity
# file's full path, $2 the authentication state, $3 the router connection flag.
dump_text() {
	printf '======= Application Info ==========\\nziti-sdk: 1.22.1\\n\\tauth_state[%s]\\nch[1] edge-router\\n\\tconnected[%s] version[1.0] build[x] address[tls://r:3022]\\n' "$2" "$3"
}
# 1.22 layout: the identities sit under Data.Dumps.
write_dump_122() {
	{
		printf '{\n  "Success":true,\n  "Data":{\n    "Dumps":{\n'
		sep=
		while [ "$#" -ge 3 ]; do
			printf '%s      "%s":"%s"' "$sep" "$1" "$(dump_text "$1" "$2" "$3")"
			sep=',
'
			shift 3
		done
		printf '\n    }\n  },\n  "Code":0\n}\n'
	} > "$T/dump.json"
}
# 1.18 layout: one key per identity directly under Data.
write_dump_118() {
	{
		printf '{\n  "Success":true,\n  "Data":{\n'
		printf '    "%s":"%s"\n' "$1" "$(dump_text "$1" "$2" "$3")"
		printf '  },\n  "Code":0\n}\n'
	} > "$T/dump.json"
}
# Tunnel status with the given identities, all active: write_status <file>...
write_status() {
	{
		printf '{"Success":true,"Data":{"Active":true,"Identities":['
		sep=
		for f in "$@"; do
			printf '%s{"Name":"%s","Identifier":"%s","Active":true,"Services":[{"Name":"svc"}]}' \
				"$sep" "$(basename "$f" .json)" "$f"
			sep=,
		done
		printf ']},"Code":0}\n'
	} > "$T/status.json"
}
add_identity() {
	printf '{"ztAPI":"https://ctrl.example:1280","id":{}}\n' > "$IDENT_DIR/$1.json"
}
clear_identities() { rm -f "$IDENT_DIR"/*.json; }

# ---- identities_json ----
echo "identities_json"

clear_identities
add_identity alpha
A="$IDENT_DIR/alpha.json"
write_status "$A"

write_dump_122 "$A" FullyAuthenticated Y
out=$(identities_json)
expect_contains "1.22 dump, authenticated and connected" "$out" '"id":"alpha"'
expect_contains "1.22 dump, authenticated and connected" "$out" '"status":"active"'
expect_contains "1.22 dump: the controller is read" "$out" '"controller":"https://ctrl.example:1280"'

write_dump_122 "$A" FullyAuthenticated N
out=$(identities_json)
expect_contains "1.22 dump, router not connected" "$out" '"status":"no-connection"'

write_dump_122 "$A" Unauthenticated Y
out=$(identities_json)
expect_contains "1.22 dump, not authenticated" "$out" '"status":"no-connection"'

# Another identity's block must not be taken for this one.
write_dump_122 "$IDENT_DIR/other.json" FullyAuthenticated Y
out=$(identities_json)
expect_contains "1.22 dump holds only another identity" "$out" '"status":"no-connection"'

# A running process from before the upgrade answers in the old layout.
write_dump_118 "$A" FullyAuthenticated Y
out=$(identities_json)
expect_contains "1.18 dump (Data[identity] fallback)" "$out" '"status":"active"'

write_dump_118 "$A" FullyAuthenticated N
out=$(identities_json)
expect_contains "1.18 dump, router not connected" "$out" '"status":"no-connection"'

# Two identities: each one reads its own block.
add_identity beta
B="$IDENT_DIR/beta.json"
write_status "$A" "$B"
write_dump_122 "$A" FullyAuthenticated Y "$B" Unauthenticated N
out=$(identities_json)
expect_contains "two identities, first" "$out" '"id":"alpha","name":"alpha","file":"'"$A"'","enabled":true,"controller":"https://ctrl.example:1280","status":"active"'
expect_contains "two identities, second" "$out" '"id":"beta","name":"beta","file":"'"$B"'","enabled":true,"controller":"https://ctrl.example:1280","status":"no-connection"'

# The tunnel is not running: nothing is asked of it.
RUNNING=0
out=$(identities_json)
expect_contains "tunnel stopped" "$out" '"status":"stopped"'
expect_missing "tunnel stopped" "$out" '"status":"active"'
RUNNING=1

# No identity at all.
clear_identities
write_status
write_dump_122
out=$(identities_json)
expect_equal "no identity" "$out" '[]'

# ---- the count of authenticated identities (tunnel_health) ----
echo "tunnel_health: authenticated identities"

add_identity alpha
add_identity beta
write_status "$A" "$B"

write_dump_122 "$A" FullyAuthenticated Y "$B" FullyAuthenticated Y
rm -f "$AUTH_ALL"
out=$(tunnel_health)
expect_equal "both authenticated: state" "$out" healthy
expect_file "both authenticated: the all-authenticated mark is missing" "$AUTH_ALL"

write_dump_122 "$A" FullyAuthenticated Y "$B" Unauthenticated Y
touch "$AUTH_ALL"
out=$(tunnel_health)
expect_equal "one of two authenticated: state" "$out" healthy
expect_no_file "one of two authenticated: the all-authenticated mark must be removed" "$AUTH_ALL"

write_dump_122 "$A" Unauthenticated Y "$B" Unauthenticated Y
out=$(tunnel_health)
expect_equal "none authenticated" "$out" no-connection

write_dump_122 "$A" FullyAuthenticated N "$B" FullyAuthenticated N
out=$(tunnel_health)
expect_equal "authenticated, no router connection" "$out" no-connection

# One active identity of two: the inactive one does not count.
write_status "$A"
write_dump_122 "$A" FullyAuthenticated Y
out=$(tunnel_health)
expect_equal "one active identity: state" "$out" healthy
expect_file "one active identity: the all-authenticated mark is missing" "$AUTH_ALL"

# ---- the init script ----
echo "init script: checked_log_level, verbosity_for"

LOGGER_OUT="$T/logger.out"
logger() { echo "$*" >> "$LOGGER_OUT"; }
# The init script runs /etc/init.d/ziti-guard by absolute path; a copy points it at a stub
# so that nothing on the host (or in the container) is started.
printf '#!/bin/sh\nexit 0\n' > "$T/init-guard"
chmod +x "$T/init-guard"
sed "s#/etc/init.d/ziti-guard#$T/init-guard#g" "$INIT_FILE" > "$T/init-copy.sh"
# shellcheck disable=SC1090
. "$T/init-copy.sh" || { echo "cannot source the init script" >&2; exit 2; }

for lvl in NONE ERROR WARN INFO DEBUG VERBOSE TRACE; do
	: > "$LOGGER_OUT"
	expect_equal "checked_log_level $lvl" "$(checked_log_level "$lvl")" "$lvl"
	expect_equal "checked_log_level $lvl logs nothing" "$(cat "$LOGGER_OUT")" ""
done
for pair in none:NONE error:ERROR warn:WARN info:INFO debug:DEBUG verbose:VERBOSE trace:TRACE Debug:DEBUG dEbUg:DEBUG; do
	expect_equal "checked_log_level ${pair%%:*} (letter case)" "$(checked_log_level "${pair%%:*}")" "${pair##*:}"
done
: > "$LOGGER_OUT"
expect_equal "checked_log_level, unknown value" "$(checked_log_level bogus)" INFO
checked_log_level bogus >/dev/null
expect_contains "unknown value is logged" "$(cat "$LOGGER_OUT")" "unknown log_level 'bogus'"
: > "$LOGGER_OUT"
checked_log_level '' >/dev/null
expect_equal "checked_log_level, empty" "$(checked_log_level '' 2>/dev/null)" INFO
expect_contains "empty value is logged" "$(cat "$LOGGER_OUT")" "unknown log_level ''"
expect_equal "checked_log_level, a value with a space" "$(checked_log_level 'de bug' 2>/dev/null)" INFO

expect_equal "verbosity_for TRACE" "$(verbosity_for TRACE)" 6
expect_equal "verbosity_for VERBOSE" "$(verbosity_for VERBOSE)" 5
expect_equal "verbosity_for DEBUG" "$(verbosity_for DEBUG)" 4
expect_equal "verbosity_for INFO" "$(verbosity_for INFO)" 3
expect_equal "verbosity_for WARN" "$(verbosity_for WARN)" 2
expect_equal "verbosity_for ERROR" "$(verbosity_for ERROR)" 1
expect_equal "verbosity_for NONE" "$(verbosity_for NONE)" 0
expect_equal "verbosity_for unknown falls back to INFO" "$(verbosity_for whatever)" 3
# The two functions are used together: a typo ends up at INFO verbosity.
expect_equal "typo end to end" "$(verbosity_for "$(checked_log_level dbug 2>/dev/null)")" 3
expect_equal "lower case end to end" "$(verbosity_for "$(checked_log_level none)")" 0

# ---- the init script: start_service and reload_service use the checked level ----
echo "init script: start_service, reload_service"

# The sourced init script reads these three; shellcheck cannot see that use.
# shellcheck disable=SC2034
STOP_MARK="$T/ziti-stopped"
# shellcheck disable=SC2034
START_MARK="$T/ziti-started"
# shellcheck disable=SC2034
RESOLV_DIR="$T/resolv"
PROG="$T/prog-stub"
PROG_OUT="$T/prog.out"
PROCD_OUT="$T/procd.out"
printf '#!/bin/sh\necho "$*" >> "%s"\n' "$PROG_OUT" > "$PROG"
chmod +x "$PROG"
TEST_LEVEL=
config_load() { :; }
config_get() { eval "$1=\$TEST_LEVEL"; }
have_identity() { return 0; }
procd_open_instance() { :; }
procd_close_instance() { :; }
procd_set_param() { echo "$*" >> "$PROCD_OUT"; }

for pair in debug:DEBUG:4 DEBUG:DEBUG:4 bogus:INFO:3 none:NONE:0; do
	TEST_LEVEL=${pair%%:*}
	rest=${pair#*:}
	want_level=${rest%%:*}
	want_verbose=${rest##*:}

	: > "$LOGGER_OUT"; : > "$PROG_OUT"
	reload_service
	expect_contains "reload_service $TEST_LEVEL: set_log_level" "$(cat "$PROG_OUT")" "set_log_level -l $want_level"
	if [ "$want_level" = INFO ] && [ "$TEST_LEVEL" = bogus ]; then
		expect_contains "reload_service $TEST_LEVEL: unknown value is logged" "$(cat "$LOGGER_OUT")" "unknown log_level 'bogus'"
	else
		expect_equal "reload_service $TEST_LEVEL: nothing logged" "$(cat "$LOGGER_OUT")" ""
	fi

	: > "$LOGGER_OUT"; : > "$PROCD_OUT"
	start_service
	expect_contains "start_service $TEST_LEVEL: --verbose" "$(cat "$PROCD_OUT")" "--verbose $want_verbose"
	if [ "$TEST_LEVEL" = bogus ]; then
		expect_contains "start_service $TEST_LEVEL: unknown value is logged" "$(cat "$LOGGER_OUT")" "unknown log_level 'bogus'"
	fi
done

echo "guard.sh: $PASSES passed, $FAILS failed"
[ "$FAILS" = 0 ]
