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
# docs/development.md, section Tests.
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
IDENT_MARK="$T/identity-mark"

# ---- mocks (after sourcing, so they replace the guard's own functions) ----
IDENT_DIR="$T/identities"
STATE_ROOT="$T/state"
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

# ---- r36: the init script follows ziti.main.identity ----
echo "r36: init script, the router's identity"
# The real have_identity again (the loop above replaced it), and the constants the
# sourcing resets.
# shellcheck disable=SC1090
. "$T/init-copy.sh" || { echo "cannot source the init script" >&2; exit 2; }
IDENTITY_DIR="$T/init-identities"
STATE_ROOT="$T/init-state"
# shellcheck disable=SC2034
STOP_MARK="$T/ziti-stopped"
# shellcheck disable=SC2034
START_MARK="$T/ziti-started"
# shellcheck disable=SC2034
RESOLV_DIR="$T/resolv"
PROG="$T/prog-stub"
TEST_LEVEL=INFO
INIT_OPT="$T/init-opt"
# The option as uci prints it; an unset option is an empty file and a failure.
uci() {
	[ -s "$INIT_OPT" ] || return 1
	cat "$INIT_OPT"
}
mkdir -p "$IDENTITY_DIR"
printf '{}\n' > "$IDENTITY_DIR/alpha.json"
printf '{}\n' > "$IDENTITY_DIR/beta.json"
printf '{}\n' > "$IDENTITY_DIR/config.json"
CMD_TAIL="--dns-ip-range 198.18.0.1/16 --verbose 3"

init_command() {
	: > "$LOGGER_OUT"; : > "$PROCD_OUT"
	start_service
	grep '^command' "$PROCD_OUT"
}

: > "$INIT_OPT"
expect_equal "init: option unset loads the directory" "$(init_command)" \
	"command $PROG run --identity-dir $IDENTITY_DIR $CMD_TAIL"
expect_no_file "init: option unset creates no state directory" "$STATE_ROOT"

echo alpha > "$INIT_OPT"
expect_equal "init: an id loads only that file" "$(init_command)" \
	"command $PROG run --identity-dir $STATE_ROOT/alpha -i $IDENTITY_DIR/alpha.json $CMD_TAIL"
expect_file "init: the state directory of the id is made" "$STATE_ROOT/alpha"
expect_equal "init: state directory mode" "$(ls -ld "$STATE_ROOT/alpha" | cut -c1-10)" "drwx------"
expect_equal "init: state root mode" "$(ls -ld "$STATE_ROOT" | cut -c1-10)" "drwx------"

echo beta > "$INIT_OPT"
expect_equal "init: another id has its own state directory" "$(init_command)" \
	"command $PROG run --identity-dir $STATE_ROOT/beta -i $IDENTITY_DIR/beta.json $CMD_TAIL"

echo none > "$INIT_OPT"
expect_equal "init: none starts nothing" "$(init_command)" ""
expect_contains "init: none is logged" "$(cat "$LOGGER_OUT")" "no identity chosen for the router; not starting"

echo gone > "$INIT_OPT"
expect_equal "init: a missing file starts nothing (no fallback to the directory)" "$(init_command)" ""
expect_contains "init: a missing file is logged" "$(cat "$LOGGER_OUT")" "chosen identity gone not found under $IDENTITY_DIR; not starting"

: > "$IDENTITY_DIR/empty.json"
echo empty > "$INIT_OPT"
expect_equal "init: an empty file starts nothing" "$(init_command)" ""

for bad in '../alpha' 'config' 'a b' '..' 'a/b'; do
	echo "$bad" > "$INIT_OPT"
	expect_equal "init: invalid value '$bad' starts nothing" "$(init_command)" ""
	expect_contains "init: invalid value '$bad' is logged" "$(cat "$LOGGER_OUT")" "bad identity option; not starting"
done

# A directory without a choice keeps working as before when it holds only config.json.
rm -f "$IDENTITY_DIR"/alpha.json "$IDENTITY_DIR"/beta.json "$IDENTITY_DIR"/empty.json
: > "$INIT_OPT"
expect_equal "init: unset and no identity starts nothing" "$(init_command)" ""
expect_contains "init: unset and no identity is logged" "$(cat "$LOGGER_OUT")" "no enrolled identities under $IDENTITY_DIR; not starting"
unset -f uci

# ---- fixes of r35: the guard's own functions again, the mocks above are dropped ----
# The guard is sourced once more, so every function is the real one; each block below
# mocks only what it needs. Variables that point into /var/run or /etc go to $T.
echo "r35 fixes"
# shellcheck disable=SC1090
. "$GUARD" || { echo "cannot source the guard" >&2; exit 2; }
IDENT_MARK="$T/identity-mark"
IDENT_DIR="$T/r35-identities"
mkdir -p "$IDENT_DIR"
STOP_MARK="$T/r35.stop"
START_MARK="$T/r35.start"
STATE_FILE="$T/r35.state"
BYPASS_FILE="$T/r35.bypass"
ALLOCATION="$T/r35.alloc"
SERVICE_PREFIXES="$T/r35.prefixes"
SERVICE_NAMES="$T/r35.names"
SERVICE_NAMES_NOW="$T/r35.names.now"
WARNINGS="$T/r35.warnings"
DNS_SAVED="$T/r35.dns.saved"
DNS_RETRY="$T/r35.dns.retry"
FABRIC_NAMES="$T/r35.fabric-names"
logger() { echo "$*" >> "$LOGGER_OUT"; }

# G1: the cache of service names is merged, and cut down only by replace.
echo "G1, G19: remember_service_names"
cat > "$T/r35-status.json" <<'JSON'
{"Data":{"Identities":[
 {"Name":"a","Identifier":"a.json","Active":true,"Services":[{"Name":"s","Permissions":{"Dial":true},
  "Addresses":[{"IsHost":true,"HostName":"a.example.org"},{"IsHost":true,"HostName":"*.wild.example.org"},
   {"IsHost":true,"HostName":"evil.example.org/192.0.2.1"},{"IsHost":true,"HostName":"a b"}]}]},
 {"Name":"b","Identifier":"b.json","Active":true,"Services":[]}]}}
JSON
printf 'b.example.org\n' > "$SERVICE_NAMES"
remember_service_names "$T/r35-status.json"
expect_equal "names: merge keeps the name of the identity that has no services yet, drops bad names" \
	"$(cat "$SERVICE_NAMES")" "a.example.org
b.example.org
wild.example.org"
printf 'old.example.org\nbad name\nq"x.example.org\n' > "$SERVICE_NAMES"
remember_service_names "$T/r35-status.json"
expect_equal "names: merge drops bad names of an older cache" "$(cat "$SERVICE_NAMES")" "a.example.org
old.example.org
wild.example.org"
printf 'b.example.org\n' > "$SERVICE_NAMES"
remember_service_names "$T/r35-status.json"
remember_service_names replace
expect_equal "names: replace cuts the cache down to the last check" "$(cat "$SERVICE_NAMES")" "a.example.org
wild.example.org"
rm -f "$SERVICE_NAMES_NOW"
printf 'keep.example.org\n' > "$SERVICE_NAMES"
remember_service_names replace
expect_equal "names: replace with no check made keeps the cache" "$(cat "$SERVICE_NAMES")" "keep.example.org"

# G19: fabric names the same way.
printf '%s\n' 'https://good.example.org:443' 'https://bad name.example.org/x' 'https://evil;x.example.org' > "$FABRIC_NAMES"
expect_equal "fabric names: only plain host names" "$(fabric_names)" "good.example.org"

# G2: Stop during a check must not be undone by the watchdog's restart.
echo "G2: restart_tunnel"
INIT="$T/r35-init"
printf '#!/bin/sh\necho "$*" >> "%s"\n' "$T/r35-init.calls" > "$INIT"
chmod +x "$INIT"
: > "$T/r35-init.calls"
touch "$STOP_MARK"
restart_tunnel hung
expect_equal "restart_tunnel with the stop mark" "$(cat "$T/r35-init.calls")" ""
rm -f "$STOP_MARK"
restart_tunnel hung
expect_equal "restart_tunnel without the stop mark" "$(cat "$T/r35-init.calls")" "restart"

# G5: the early blocking rules follow a pending allocation.
echo "G5: block_rules_want"
UCI_PRIO=50
uci() {
	case "$*" in
		"-q get ziti.main.bypass_priority") echo "$UCI_PRIO" ;;
		"-q get ziti.main.block_on_failure") echo 1 ;;
	esac
	return 0
}
tunnel_wanted() { return 0; }
source_devices() { echo br-lan; }
echo "-4 192.0.2.0/24" > "$SERVICE_PREFIXES"
rm -f "$ALLOCATION" "$ALLOCATION.new" "$BYPASS_FILE"
echo "100 1890 1891 1892 0x20000000" > "$ALLOCATION.new"
out=$(block_rules_want)
expect_contains "pending allocation: first rule" "$out" "-4 101 to 192.0.2.0/24 iif br-lan lookup main suppress_prefixlength 23"
expect_contains "pending allocation: second rule" "$out" "-4 102 to 192.0.2.0/24 iif br-lan unreachable"
rm -f "$ALLOCATION.new"
expect_contains "no allocation: the setting" "$(block_rules_want)" "-4 51 to 192.0.2.0/24"
UCI_PRIO=5
expect_contains "no allocation, invalid setting: the default" "$(block_rules_want)" "-4 101 to 192.0.2.0/24"
echo "70 1890 1891 1892 0x20000000" > "$ALLOCATION"
expect_contains "saved allocation" "$(block_rules_want)" "-4 71 to 192.0.2.0/24"
rm -f "$ALLOCATION"

# G12: a clock set back must not hold the grace period.
echo "G12: in_grace"
now=$(date +%s)
echo $((now + 3600)) > "$START_MARK"
rc=0; in_grace || rc=$?
expect_equal "grace, mark in the future" "$rc" 1
echo $((now - 5)) > "$START_MARK"
rc=0; in_grace || rc=$?
expect_equal "grace, mark 5 s old" "$rc" 0
echo $((now - 100)) > "$START_MARK"
rc=0; in_grace || rc=$?
expect_equal "grace, mark 100 s old" "$rc" 1

# G13: after a respawn the grace period starts again.
echo "G13: cmd_watchdog after a respawn"
uci() { return 0; }
rm -f "$STOP_MARK" "$STATE_FILE"
echo 1000 > "$START_MARK"
out=$(
	PASS=0 HEALTH_CALLS=0 BYPASS_CALLS=0
	tunnel_running() { [ "$PASS" -ge 2 ]; }
	list_identities() { echo "$IDENT_DIR/x.json"; }
	sync_pass() { return 0; }
	sync_key() { echo k; }
	cut() { echo 5000; }
	# STOP is the watchdog loop's own flag.
	# shellcheck disable=SC2034
	sleep() { PASS=$((PASS + 1)); [ "$PASS" -lt 3 ] || STOP=1; }
	bypass_on() { BYPASS_CALLS=$((BYPASS_CALLS + 1)); }
	bypass_off() { :; }
	bypass_active() { return 1; }
	dns_sync() { :; }
	fabric_stop() { :; }
	resolver_answers() { return 0; }
	tunnel_health() { HEALTH_CALLS=$((HEALTH_CALLS + 1)); echo healthy; }
	cmd_watchdog
	echo "$HEALTH_CALLS $BYPASS_CALLS $(cat "$STATE_FILE")"
)
expect_equal "respawned tunnel: no check, no bypass, state starting" "$out" "0 0 starting"

# G15: a dnsmasq change that does not stick must not restart dnsmasq over and over.
echo "G15: dns_set_servers, dns_sync"
# The status of uci batch is not used: a stock config has no server list to delete, and the
# batch can report that. The committed list decides.
DNS_LIST=""
uci() {
	case "$*" in
		*batch*) cat > /dev/null; return 1 ;;
		"-q get dhcp.@dnsmasq[0].server") echo "$DNS_LIST" ;;
	esac
	return 0
}
rc=0; dns_set_servers 1 || rc=$?
expect_equal "dns_set_servers: the list did not change" "$rc" 1
DNS_LIST="198.18.0.2 192.0.2.53"
rc=0; dns_set_servers 1 || rc=$?
expect_equal "dns_set_servers: the list is right although uci batch reported an error" "$rc" 0
rc=0; dns_set_servers 0 || rc=$?
expect_equal "dns_set_servers: the resolver is still listed" "$rc" 1
rm -f "$DNS_SAVED" "$DNS_RETRY"
NOW=1000
SET_CALLS=0
cut() { echo "$NOW"; }
dns_set_servers() { SET_CALLS=$((SET_CALLS + 1)); return 1; }
dns_sync 1; NOW=1005; dns_sync 1; NOW=1010; dns_sync 1
expect_equal "dns_sync: three checks, one attempt" "$SET_CALLS" 1
NOW=1070; dns_sync 1
expect_equal "dns_sync: tried again after a minute" "$SET_CALLS" 2
dns_set_servers() { SET_CALLS=$((SET_CALLS + 1)); return 0; }
NOW=1140; dns_sync 1
expect_equal "dns_sync: a change that sticks" "$SET_CALLS" 3
expect_no_file "dns_sync: the retry stamp is dropped after success" "$DNS_RETRY"
dns_set_servers() { SET_CALLS=$((SET_CALLS + 1)); return 1; }
NOW=2000; dns_sync 1
expect_equal "dns_sync: the failed change is stamped" "$SET_CALLS" 4
NOW=2005; dns_sync 0
expect_equal "dns_sync: a change in the other direction is not held back" "$SET_CALLS" 5
echo "2005 1" > "$DNS_RETRY"
DNS_LIST="198.18.0.2"
uci() {
	case "$*" in
		"-q get dhcp.@dnsmasq[0].strictorder") echo 1 ;;
		"-q get dhcp.@dnsmasq[0].server") echo "$DNS_LIST" ;;
	esac
	return 0
}
dns_sync 1
expect_no_file "dns_sync: the stamp goes when the state is right" "$DNS_RETRY"
unset -f cut

# G15b: the package runs setup on every upgrade, with the tunnel still running.
echo "G15b: cmd_setup and the DNS"
setup_dns() (
	DNS_LIST="$1"
	zone_exists() { return 0; }
	firewall_sync() { :; }
	fabric_dns_sync() { :; }
	dns_sync() { echo "dns_sync $1"; }
	resolver_answers() { return "$ANSWERS"; }
	cmd_setup
)
ANSWERS=0
expect_equal "setup: the resolver is in use and answers" "$(setup_dns '198.18.0.2 192.0.2.53')" "dns_sync 1"
expect_equal "setup: a new installation" "$(setup_dns '192.0.2.53')" "dns_sync 0"
expect_equal "setup: the resolver is not the first server" "$(setup_dns '192.0.2.53 198.18.0.2')" "dns_sync 0"
ANSWERS=1
expect_equal "setup: the resolver does not answer" "$(setup_dns '198.18.0.2 192.0.2.53')" "dns_sync 0"

# G17: a leading zero in an octet is not accepted.
echo "G17: valid_source"
rc=0; valid_source 192.168.001.010/24 > /dev/null || rc=$?
expect_equal "valid_source leading zeros" "$rc" 1
rc=0; valid_source 010.0.0.1 > /dev/null || rc=$?
expect_equal "valid_source leading zero in the first octet" "$rc" 1
expect_equal "valid_source subnet" "$(valid_source 192.168.1.10/24)" "192.168.1.10/24"
expect_equal "valid_source zero octets" "$(valid_source 10.0.0.1)" "10.0.0.1"

# G21: a zero where a zero makes no sense counts as unset.
echo "G21: cfg_num"
UCI_VAL=0
uci() { case "$*" in "-q get ziti.main.watchdog_interval") echo "$UCI_VAL" ;; esac; return 0; }
expect_equal "cfg_num 0 with minimum 1" "$(cfg_num watchdog_interval 5 1)" 5
UCI_VAL=000
expect_equal "cfg_num 000 with minimum 1" "$(cfg_num watchdog_interval 5 1)" 5
UCI_VAL=7
expect_equal "cfg_num 7 with minimum 1" "$(cfg_num watchdog_interval 5 1)" 7
UCI_VAL=0
expect_equal "cfg_num 0 without minimum" "$(cfg_num watchdog_interval 5)" 0
uci() { case "$*" in "-q get ziti.main.watchdog_status_timeout") echo 0 ;; esac; return 0; }
expect_equal "status timeout 0" "$(cfg_status_timeout)" 4
guard_src=$(cat "$GUARD")
for key in watchdog_interval watchdog_timeout watchdog_status_timeout watchdog_wan_timeout watchdog_dns_timeout; do
	case "$guard_src" in
		*"cfg_num $key "*" 1"*) pass ;;
		*) fail "cfg_num $key has no minimum" ;;
	esac
done

# G22: no bypass rule when main has a default route that the copy cannot have.
echo "G22: bypass_on with a multipath default"
IPLOG="$T/r35.ip"
remember_service_prefixes() { :; }
block_names() { :; }
uci() { return 1; }
ip() {
	echo "$*" >> "$IPLOG"
	case "$*" in
		"-o -4 route show table main default") [ -z "$MAIN_DEF" ] || echo "$MAIN_DEF" ;;
		"-o -4 route show table main") [ -z "$MAIN_DEF" ] || echo "$MAIN_DEF"; echo "192.0.2.0/24 dev eth0 scope link" ;;
		*"route show table 1890") echo "unreachable default metric 4294967295"; [ -z "$COPY_DEF" ] || echo "$COPY_DEF" ;;
		"link show"*) return 1 ;;
	esac
	return 0
}
for case_ in multipath single; do
	rm -f "$IPLOG" "$BYPASS_FILE" "$BYPASS_FILE.sum" "$WARNINGS" "$WARNINGS.new"
	: > "$LOGGER_OUT"
	if [ "$case_" = multipath ]; then
		MAIN_DEF="default nhid 5 via 192.0.2.1 dev eth0" COPY_DEF=""
	else
		MAIN_DEF="default via 192.0.2.1 dev eth0" COPY_DEF="default via 192.0.2.1 dev eth0"
	fi
	bypass_on hung
	if [ "$case_" = multipath ]; then
		expect_missing "multipath default: no IPv4 bypass rule" "$(cat "$IPLOG")" "-4 rule add priority 100 lookup 1890"
		expect_contains "multipath default: a warning" "$(cat "$WARNINGS.new")" "bypass_no_default -4"
		expect_contains "multipath default: logged" "$(cat "$LOGGER_OUT")" "no bypass for it"
		expect_contains "multipath default: a rule from before is removed" "$(cat "$IPLOG")" "-4 rule del priority 100 lookup 1890"
		expect_missing "multipath default: no bypass on in the log" "$(cat "$LOGGER_OUT")" "bypass on"
	else
		expect_contains "single default: the IPv4 bypass rule" "$(cat "$IPLOG")" "-4 rule add priority 100 lookup 1890"
	fi
done

# G23: a rule or redirect named ziti is not the zone.
echo "G23: zone_exists"
uci() {
	case "$*" in "-q show firewall") cat "$T/r35.fw" ;; esac
	return 0
}
printf '%s\n' "firewall.@rule[0]=rule" "firewall.@rule[0].name='ziti'" > "$T/r35.fw"
rc=0; zone_exists || rc=$?
expect_equal "a rule named ziti is not a zone" "$rc" 1
printf '%s\n' "firewall.@rule[0]=rule" "firewall.@rule[0].name='ziti'" "firewall.ziti_zone=zone" "firewall.ziti_zone.name='ziti'" > "$T/r35.fw"
rc=0; zone_exists || rc=$?
expect_equal "a zone named ziti" "$rc" 0

# G6, G7: identity changes are bounded; a delete that fails restarts the tunnel.
echo "G6, G7: cmd_identity_set, cmd_identity_remove"
cfg_status_timeout() { echo 1; }
tunnel_running() { return 0; }
ZET="$T/r35-zet"
cat > "$ZET" <<ZETEND
#!/bin/sh
echo "\$*" >> "$T/r35-zet.calls"
case "\$(cat "$T/r35-zet.mode")" in
	hang) echo \$\$ > "$T/r35-zet.pid"; exec sleep 60 ;;
	fail) exit 1 ;;
esac
exit 0
ZETEND
chmod +x "$ZET"
printf '{}\n' > "$IDENT_DIR/dev.json"
echo hang > "$T/r35-zet.mode"
t0=$(date +%s)
rc=0; cmd_identity_set dev 1 || rc=$?
t1=$(date +%s)
if [ "$rc" != 0 ]; then pass; else fail "identity-set: a hung tunneler must give a failure"; fi
if [ $((t1 - t0)) -le 4 ]; then pass; else fail "identity-set: took $((t1 - t0)) s"; fi
if kill -0 "$(cat "$T/r35-zet.pid")" 2>/dev/null; then fail "identity-set: the hung call is still running"; else pass; fi
: > "$T/r35-init.calls"
touch "$IDENT_DIR/dev.json.bak"
t0=$(date +%s)
rc=0; cmd_identity_remove dev || rc=$?
t1=$(date +%s)
expect_equal "identity-remove, hung tunneler: status" "$rc" 0
if [ $((t1 - t0)) -le 4 ]; then pass; else fail "identity-remove: took $((t1 - t0)) s"; fi
expect_no_file "identity-remove, hung tunneler: file" "$IDENT_DIR/dev.json"
expect_no_file "identity-remove, hung tunneler: backup" "$IDENT_DIR/dev.json.bak"
expect_equal "identity-remove, hung tunneler: restart" "$(cat "$T/r35-init.calls")" "restart"
echo fail > "$T/r35-zet.mode"
printf '{}\n' > "$IDENT_DIR/dev.json"
: > "$T/r35-init.calls"
rc=0; cmd_identity_remove dev || rc=$?
expect_equal "identity-remove, delete failed: status" "$rc" 0
expect_no_file "identity-remove, delete failed: file" "$IDENT_DIR/dev.json"
expect_equal "identity-remove, delete failed (unknown identity): no restart" "$(cat "$T/r35-init.calls")" ""
echo ok > "$T/r35-zet.mode"
printf '{}\n' > "$IDENT_DIR/dev.json"
: > "$T/r35-init.calls"
rc=0; cmd_identity_remove dev || rc=$?
expect_equal "identity-remove, delete ok: status" "$rc" 0
expect_no_file "identity-remove, delete ok: file" "$IDENT_DIR/dev.json"
expect_equal "identity-remove, delete ok: no restart" "$(cat "$T/r35-init.calls")" ""

# ---- r36: one identity for the router ----
# The guard once more with its own functions; each block mocks what it needs.
echo "r36: router_choice, list_identities, list_controllers"
# shellcheck disable=SC1090
. "$GUARD" || { echo "cannot source the guard" >&2; exit 2; }
IDENT_MARK="$T/identity-mark"
IDENT_DIR="$T/r36-identities"
STATE_ROOT="$T/r36-state"
STOP_MARK="$T/r36.stop"
START_MARK="$T/r36.start"
STATE_FILE="$T/r36.state"
SERVICE_NAMES="$T/r36.names"
SERVICE_PREFIXES="$T/r36.prefixes"
PROBE_POOL="$T/r36.pool"
FABRIC_NAMES="$T/r36.fabric-names"
FABRIC_HOSTS="$T/r36.fabric-hosts"
FABRIC_RESULT="$T/r36.fabric-result"
AUTH_ALL="$T/r36.auth-all"
ZET="$T/r36-zet"
INIT="$T/r36-init"
mkdir -p "$IDENT_DIR"
logger() { :; }
log() { :; }

# uci keeps the one option in a file; every call is logged, with the commit.
OPT="$T/r36.opt"
UCI_CALLS="$T/r36.uci"
uci() {
	echo "$*" >> "$UCI_CALLS"
	case "$*" in
		"-q get ziti.main.identity") [ -s "$OPT" ] && cat "$OPT"; return ;;
		"set ziti.main.identity="*) [ -z "${UCI_FAIL:-}" ] || return 1; echo "${2#ziti.main.identity=}" > "$OPT" ;;
		"-q delete ziti.main.identity") : > "$OPT" ;;
	esac
	return 0
}
set_option() { printf '%s' "$1" > "$OPT"; : > "$UCI_CALLS"; }
reset_list() {
	rm -rf "$IDENT_DIR" "$STATE_ROOT"
	mkdir -p "$IDENT_DIR"
}
add_ctrl_identity() {
	printf '{"ztAPI":"https://%s.example:1280","id":{}}\n' "$1" > "$IDENT_DIR/$1.json"
}

reset_list
add_ctrl_identity alpha
add_ctrl_identity beta
printf '{"Identities":[]}\n' > "$IDENT_DIR/config.json"
A="$IDENT_DIR/alpha.json"
B="$IDENT_DIR/beta.json"

for pair in "|unset" "none|none" "alpha|alpha" "../x|none" "config|none" "a b|none" "..|none"; do
	set_option "${pair%|*}"
	expect_equal "router_choice '${pair%|*}'" "$(router_choice)" "${pair#*|}"
done

set_option ""
expect_equal "list_identities, unset: every file but config.json" "$(list_identities | tr '\n' ' ')" "$A $B "
expect_equal "list_controllers, unset" "$(list_controllers | tr '\n' ' ')" "https://alpha.example:1280 https://beta.example:1280 "
expect_equal "runtime_file, unset" "$(runtime_file)" "$IDENT_DIR/config.json"
set_option "beta"
expect_equal "list_identities, an id: that file only" "$(list_identities)" "$B"
expect_equal "list_controllers, an id: its controller only" "$(list_controllers)" "https://beta.example:1280"
expect_equal "runtime_file, an id" "$(runtime_file)" "$STATE_ROOT/beta/config.json"
set_option "gone"
expect_equal "list_identities, an id without a file" "$(list_identities)" ""
set_option "none"
expect_equal "list_identities, none" "$(list_identities)" ""
expect_equal "list_controllers, none" "$(list_controllers)" ""

# The guard state: a router that uses no identity idles in no-identities with files present.
echo "r36: watchdog state with none"
watchdog_state() {
	rm -f "$STOP_MARK" "$STATE_FILE"
	echo 1000 > "$START_MARK"
	(
		tunnel_running() { return 1; }
		sync_pass() { return 0; }
		sync_key() { echo k; }
		# STOP is the watchdog loop's own flag.
		# shellcheck disable=SC2034
		sleep() { STOP=1; }
		bypass_on() { :; }
		bypass_off() { :; }
		dns_sync() { :; }
		fabric_stop() { :; }
		cmd_watchdog
		cat "$STATE_FILE"
	)
}
set_option "none"
expect_equal "none with identity files: state no-identities" "$(watchdog_state)" "no-identities"
set_option ""
# The tunnel is wanted and gone: the files count as identities.
expect_equal "unset with identity files: state crashed" "$(watchdog_state)" "crashed"

# valid_id
echo "r36: valid_id"
for bad in none config . .. '' '../x' 'a b' 'a/b'; do
	rc=0; valid_id "$bad" || rc=$?
	expect_equal "valid_id rejects '$bad'" "$rc" 1
done
for good in alpha a.b-c_1 identity-1700000000-42; do
	rc=0; valid_id "$good" || rc=$?
	expect_equal "valid_id accepts '$good'" "$rc" 0
done

# identities_json
echo "r36: identities_json, router and unused"
tunnel_running() { return 1; }
cfg_status_timeout() { echo 1; }
set_option ""
out=$(identities_json)
expect_contains "legacy: first file is the router's" "$out" '"id":"alpha","name":"alpha","file":"'"$A"'","enabled":true,"controller":"https://alpha.example:1280","status":"stopped","router":true'
expect_contains "legacy: second file is the router's" "$out" '"id":"beta","name":"beta","file":"'"$B"'","enabled":true,"controller":"https://beta.example:1280","status":"stopped","router":true'
set_option "beta"
mkdir -p "$STATE_ROOT/beta"
printf '{"Identities":[{"Identifier":"%s","Name":"Beta Net","Active":true}]}\n' "$B" > "$STATE_ROOT/beta/config.json"
# The legacy runtime file must not leak into a chosen identity: alpha is off there.
printf '{"Identities":[{"Identifier":"%s","Name":"Old","Active":false}]}\n' "$A" > "$IDENT_DIR/config.json"
out=$(identities_json)
expect_contains "chosen: the other file is unused" "$out" '"id":"alpha","name":"alpha","file":"'"$A"'","enabled":false,"controller":"https://alpha.example:1280","status":"unused","router":false'
expect_contains "chosen: the chosen file is loaded, name from its state" "$out" '"id":"beta","name":"Beta Net","file":"'"$B"'","enabled":true,"controller":"https://beta.example:1280","status":"stopped","router":true'
printf '{"Identities":[{"Identifier":"%s","Name":"%s","Active":false}]}\n' "$B" "$B" > "$STATE_ROOT/beta/config.json"
rm -f "$IDENT_DIR/beta.name"
out=$(identities_json)
expect_contains "a name that is a path is replaced by the id; Active comes from the state dir" "$out" '"id":"beta","name":"beta","file":"'"$B"'","enabled":false,"controller":"https://beta.example:1280","status":"disabled","router":true'
set_option "none"
out=$(identities_json)
expect_equal "none: every file is unused" "$(echo "$out" | grep -o '"status":"unused","router":false' | wc -l | tr -d ' ')" 2
expect_missing "none: config.json is not listed" "$out" 'config'

# The name of an identity the router does not load comes from the file next to it.
set_option "beta"
printf '{"Identities":[{"Identifier":"%s","Name":"Beta Net","Active":true}]}\n' "$B" > "$STATE_ROOT/beta/config.json"
out=$(identities_json)
expect_equal "names: a loaded name is kept" "$(cat "$IDENT_DIR/beta.name")" "Beta Net"
set_option "none"
out=$(identities_json)
expect_contains "names: shown while unused" "$out" '"id":"beta","name":"Beta Net"'
expect_contains "names: without a file the id is shown" "$out" '"id":"alpha","name":"alpha"'
expect_no_file "names: an id is not kept as a name" "$IDENT_DIR/alpha.name"
ident_name_save alpha "$(printf 'My \\ "phone"\n\tx')"
out=$(identities_json)
expect_contains "names: quotes stay valid JSON, control characters are dropped" "$out" '"name":"My \\ \"phone\"x"'
ident_name_save alpha ""
expect_equal "names: an empty name does not replace one" "$(cat "$IDENT_DIR/alpha.name")" 'My \ "phone"x'
rm -f "$IDENT_DIR/alpha.name" "$IDENT_DIR/beta.name"

# The router's choice: identity-choose writes it, the watchdog applies it.
echo "r38: identity_follow and cmd_identity_choose"
IDENT_MARK="$T/r38.identity"
cat > "$INIT" <<INITEND
#!/bin/sh
echo "\$1 cache=\$([ -e "$SERVICE_NAMES" ] && echo yes || echo no) auth=\$([ -e "$AUTH_ALL" ] && echo yes || echo no) mark=\$(cat "$IDENT_MARK")" >> "$T/r36-init.calls"
[ "\$1" != stop ] || touch "$STOP_MARK"
[ "\$1" != start ] || rm -f "$STOP_MARK"
INITEND
chmod +x "$INIT"
fill_caches() {
	local f
	for f in "$SERVICE_NAMES" "$SERVICE_PREFIXES" "$PROBE_POOL" "$PROBE_POOL.sum" "$FABRIC_NAMES" "$FABRIC_HOSTS" "$FABRIC_RESULT" "$AUTH_ALL"; do
		echo x > "$f"
	done
}
caches_left() {
	ls "$SERVICE_NAMES" "$SERVICE_PREFIXES" "$PROBE_POOL" "$PROBE_POOL.sum" "$FABRIC_NAMES" "$FABRIC_HOSTS" "$FABRIC_RESULT" "$AUTH_ALL" 2>/dev/null | wc -l | tr -d ' '
}
init_calls() { sed 's/ .*//' "$T/r36-init.calls" | tr '\n' ' '; }
# follow_start <option>: the services run with this choice.
follow_start() {
	set_option "$1"
	rm -f "$IDENT_MARK" "$STOP_MARK"
	echo 1000 > "$START_MARK"
	identity_follow
	: > "$T/r36-init.calls"
}

fill_caches
for pair in "alpha|alpha" "none|none" "|unset" "../x|none"; do
	follow_start "${pair%|*}"
	expect_equal "follow, the first pass with '${pair%|*}': only noted" "$(cat "$IDENT_MARK")$(init_calls)$(caches_left)" "${pair#*|}8"
	identity_follow
	expect_equal "follow, nothing changed with '${pair%|*}': nothing happens" "$(cat "$IDENT_MARK")$(init_calls)$(caches_left)" "${pair#*|}8"
done

follow_start alpha
set_option beta
identity_follow
# The caches go between the stop and the start, and the mark is written last: a watchdog
# that was killed in between does the change again.
expect_equal "follow, a new id: stop with the caches, start without them" "$(cat "$T/r36-init.calls")" \
	"stop cache=yes auth=yes mark=alpha
start cache=no auth=no mark=alpha"
expect_equal "follow, a new id: noted, every cache file removed" "$(cat "$IDENT_MARK")$(caches_left)" beta0
set_option ""
identity_follow
expect_equal "follow, the option taken away: the tunnel restarts" "$(cat "$IDENT_MARK")" unset

# a tunnel the user stopped, or that never ran, is not started
fill_caches
follow_start alpha
touch "$STOP_MARK"
set_option beta
identity_follow
expect_equal "follow, stopped by the user: not started, caches removed" "$(init_calls)$(cat "$IDENT_MARK")$(caches_left)" "stop beta0"
follow_start alpha
rm -f "$START_MARK"
set_option beta
identity_follow
expect_equal "follow, never started: not started" "$(init_calls)$(cat "$IDENT_MARK")" "stop beta"
follow_start alpha
set_option beta
( cache_reset() { exit 1; }; identity_follow )
expect_equal "follow, killed after the stop: the change is still open" "$(init_calls)$(cat "$IDENT_MARK")" "stop alpha"
identity_follow
expect_equal "follow, the next pass finishes it and starts the tunnel" "$(init_calls)$(cat "$IDENT_MARK")" "stop stop start beta"
touch "$STOP_MARK"
set_option alpha
: > "$T/r36-init.calls"
identity_follow
expect_equal "follow, stopped by the user after that: not started" "$(init_calls)$(cat "$IDENT_MARK")" "stop alpha"

# the state while the watchdog has not applied the change yet
follow_start alpha
echo healthy > "$STATE_FILE"
expect_equal "state, the choice is applied" "$(in_grace() { return 1; }; current_state)" healthy
set_option beta
expect_equal "state, the choice waits for the watchdog" "$(in_grace() { return 1; }; current_state)" starting
rm -f "$IDENT_MARK"
expect_equal "state, no mark yet" "$(in_grace() { return 1; }; current_state)" healthy

# identity-choose: writes, then waits for the watchdog, which here runs inside the wait
sleep() { identity_follow; }
follow_start alpha
rc=0; cmd_identity_choose beta || rc=$?
expect_equal "choose: status, option, mark" "$rc$(cat "$OPT")$(cat "$IDENT_MARK")" "0betabeta"
expect_contains "choose: the option is committed" "$(cat "$UCI_CALLS")" "commit ziti"
expect_equal "choose: the watchdog restarts the tunnel" "$(init_calls)" "stop start "
: > "$T/r36-init.calls"; : > "$UCI_CALLS"
rc=0; cmd_identity_choose beta || rc=$?
expect_equal "choose the same id: nothing is written or restarted" "$rc$(init_calls)$(grep -c 'set ' "$UCI_CALLS")" 00
rc=0; cmd_identity_choose none || rc=$?
expect_equal "choose none" "$rc$(cat "$OPT")$(cat "$IDENT_MARK")" "0nonenone"
: > "$T/r36-init.calls"
for bad in gone ../x config '' 'a b'; do
	rc=0; cmd_identity_choose "$bad" || rc=$?
	expect_equal "choose '$bad': refused, nothing touched" "$rc$(cat "$OPT")$(init_calls)" "2none"
done
follow_start alpha
UCI_FAIL=1
rc=0; cmd_identity_choose beta || rc=$?
unset UCI_FAIL
expect_equal "choose, uci fails: 1, nothing touched" "$rc$(cat "$OPT")$(init_calls)" "1alpha"
sleep() { :; }
rc=0; cmd_identity_choose beta || rc=$?
expect_equal "choose, the watchdog does not run: 6, the option is written" "$rc$(cat "$OPT")$(init_calls)" "6beta"
sleep() { identity_follow; }

# an empty chosen file is not loaded, as in the init script
: > "$IDENT_DIR/beta.json"
set_option "beta"
expect_equal "list_identities, chosen file is empty" "$(list_identities)" ""
rc=0; cmd_identity_choose beta || rc=$?
expect_equal "choose, empty file: refused" "$rc" 2
add_ctrl_identity beta

# a file name with a space or a glob still gives its controller
set_option ""
printf '{"ztAPI":"https://spaced.example:1280","id":{}}\n' > "$IDENT_DIR/my office.json"
expect_contains "list_controllers, a file name with a space" "$(list_controllers)" "https://spaced.example:1280"
rm -f "$IDENT_DIR/my office.json"
set_option "none"

# enroll
echo "r36: cmd_enroll"
cat > "$ZET" <<ZETEND
#!/bin/sh
echo "\$*" >> "$T/r36-zet.calls"
echo "opt=\$(cat "$OPT")" >> "$T/r36-zet.opt"
while [ "\$#" -gt 0 ]; do
	[ "\$1" != --identity ] || { echo '{"ztAPI":"https://new.example:1280"}' > "\$2"; break; }
	shift
done
exit 0
ZETEND
chmod +x "$ZET"
printf '#!/bin/sh\necho "$1" >> "%s"\n' "$T/r36-init.calls" > "$INIT"
tunnel_running() { return 0; }

enroll_case() {
	rm -f "$IDENT_MARK" "$STOP_MARK"
	echo 1000 > "$START_MARK"
	identity_follow
	: > "$T/r36-init.calls"; : > "$T/r36-zet.calls"
	rc=0; out=$(cmd_enroll /tmp/x.jwt ${ENROLL_NAME:+"$ENROLL_NAME"}) || rc=$?
	files=$(find "$IDENT_DIR" -name '*identity-*' | grep -c .)
}

# unset, empty list: the first identity becomes the router's and the tunnel starts
reset_list
set_option ""
enroll_case
newid=$(echo "$out" | sed -n 1p)
expect_equal "enroll, unset and empty: status" "$rc" 0
expect_equal "enroll, unset and empty: second line" "$(echo "$out" | sed -n 2p)" selected
expect_equal "enroll, unset and empty: the option is the new id" "$(cat "$OPT")" "$newid"
expect_equal "enroll, unset and empty: the watchdog starts the tunnel" "$(tr '\n' ' ' < "$T/r36-init.calls")" "stop start "
expect_file "enroll, unset and empty: the file" "$IDENT_DIR/$newid.json"

expect_no_file "enroll, no name given: no name file" "$IDENT_DIR/$newid.name"
reset_list
set_option none
ENROLL_NAME="office laptop"
enroll_case
ENROLL_NAME=
newid=$(echo "$out" | sed -n 1p)
expect_equal "enroll, a name: kept next to the file" "$(cat "$IDENT_DIR/$newid.name")" "office laptop"
rc=0; cmd_identity_remove "$newid" || rc=$?
expect_equal "enroll, a name: removal succeeds" "$rc" 0
expect_no_file "enroll, a name: removed with the identity" "$IDENT_DIR/$newid.name"

# a choice (id or none): written only
for choice in alpha none; do
	reset_list
	add_ctrl_identity alpha
	set_option "$choice"
	enroll_case
	expect_equal "enroll, choice $choice: status" "$rc" 0
	expect_equal "enroll, choice $choice: only the id is printed" "$(echo "$out" | wc -l | tr -d ' ')" 1
	expect_equal "enroll, choice $choice: the option is kept" "$(cat "$OPT")" "$choice"
	expect_equal "enroll, choice $choice: no restart, no uci write" "$(cat "$T/r36-init.calls")$(grep -c 'set ' "$UCI_CALLS")" 0
	expect_equal "enroll, choice $choice: one new file" "$files" 1
done

# unset, one enabled identity: it is pinned, the new file is not loaded
reset_list
add_ctrl_identity alpha
add_ctrl_identity beta
printf '{"Identities":[{"Identifier":"%s","Active":false}]}\n' "$IDENT_DIR/beta.json" > "$IDENT_DIR/config.json"
set_option ""
enroll_case
expect_equal "enroll, unset and one enabled: status" "$rc" 0
expect_equal "enroll, unset and one enabled: not selected" "$(echo "$out" | wc -l | tr -d ' ')" 1
expect_equal "enroll, unset and one enabled: the enabled one is pinned" "$(cat "$OPT")" alpha
expect_equal "enroll, unset and one enabled: the running tunneler restarts with the pinned command line" "$(tr '\n' ' ' < "$T/r36-init.calls")" "stop start "
expect_equal "enroll, unset and one enabled: one new file" "$files" 1

# the pinned tunneler runs before the new file is in the list
reset_list
add_ctrl_identity alpha
set_option ""
printf '#!/bin/sh\necho "$1 $(ls "%s" | tr "\\n" " ")" >> "%s"\n' "$IDENT_DIR" "$T/r36-init.calls" > "$INIT"
enroll_case
printf '#!/bin/sh\necho "$1" >> "%s"\n' "$T/r36-init.calls" > "$INIT"
expect_equal "enroll, pin: the list has no new file while the tunnel restarts" "$(cat "$T/r36-init.calls")" "stop alpha.json 
start alpha.json "
expect_equal "enroll, pin: then it is there" "$files" 1

# a stopped tunnel is not started by the pin
reset_list
add_ctrl_identity alpha
set_option ""
enroll_case_stopped() {
	rm -f "$IDENT_MARK"; identity_follow; touch "$STOP_MARK"
	: > "$T/r36-init.calls"
	cmd_enroll /tmp/x.jwt >/dev/null
	rm -f "$STOP_MARK"
}
enroll_case_stopped
expect_equal "enroll, pin, stopped by the user: not started" "$(tr '\n' ' ' < "$T/r36-init.calls")" "stop "

# the one enabled file has a name the router cannot be pinned to: refused before anything is written
for odd in none 'my office' 'john@example.org'; do
	reset_list
	printf '{"ztAPI":"https://odd.example:1280","id":{}}\n' > "$IDENT_DIR/$odd.json"
	set_option ""
	enroll_case
	expect_equal "enroll, unset and the only file is named '$odd': refused with 7" "$rc" 7
	expect_equal "enroll, unset and the only file is named '$odd': nothing written" "$files$(cat "$OPT")$(cat "$T/r36-zet.calls")$(grep -c 'set ' "$UCI_CALLS")" 00
done

# unset, several enabled (or none): refused before anything is written
for n in 2 0; do
	reset_list
	add_ctrl_identity alpha
	add_ctrl_identity beta
	if [ "$n" = 0 ]; then
		printf '{"Identities":[{"Identifier":"%s","Active":false},{"Identifier":"%s","Active":false}]}\n' "$IDENT_DIR/alpha.json" "$IDENT_DIR/beta.json" > "$IDENT_DIR/config.json"
	fi
	set_option ""
	enroll_case
	expect_equal "enroll, unset and $n enabled: refused with 7" "$rc" 7
	expect_equal "enroll, unset and $n enabled: no new file" "$files" 0
	expect_equal "enroll, unset and $n enabled: the tunneler is not called" "$(cat "$T/r36-zet.calls")" ""
	expect_equal "enroll, unset and $n enabled: option and tunnel untouched" "$(cat "$OPT")$(cat "$T/r36-init.calls")$(grep -c 'set ' "$UCI_CALLS")" 0
done

# a failed enrollment pins and selects nothing
reset_list
add_ctrl_identity alpha
set_option ""
printf '#!/bin/sh\nexit 1\n' > "$ZET"
rc=0; out=$(cmd_enroll /tmp/x.jwt) || rc=$?
expect_equal "enroll, failure: status" "$rc" 1
expect_equal "enroll, failure: the option was never written" "$(cat "$OPT")$(grep -c 'set ' "$UCI_CALLS")" 0
unset -f sleep

# identity-set
echo "r36: cmd_identity_set"
cat > "$ZET" <<ZETEND
#!/bin/sh
echo "\$*" >> "$T/r36-zet.calls"
exit 0
ZETEND
reset_list
add_ctrl_identity alpha
add_ctrl_identity beta
: > "$T/r36-zet.calls"
set_option "alpha"
rc=0; cmd_identity_set beta 0 || rc=$?
expect_equal "identity-set, not the router's file: 3" "$rc" 3
rc=0; cmd_identity_set alpha 0 || rc=$?
expect_equal "identity-set, the router's file: ok" "$rc" 0
expect_equal "identity-set, the router's file: the tunneler is called for it only" "$(cat "$T/r36-zet.calls")" "on_off_identity -i $IDENT_DIR/alpha.json -o f"
set_option "none"
rc=0; cmd_identity_set alpha 1 || rc=$?
expect_equal "identity-set, choice none: 3" "$rc" 3
set_option ""
rc=0; cmd_identity_set beta 1 || rc=$?
expect_equal "identity-set, legacy: ok" "$rc" 0
rc=0; cmd_identity_set gone 1 || rc=$?
expect_equal "identity-set, no such file: 2" "$rc" 2

# identity-remove
echo "r36: cmd_identity_remove"
prepare_remove() {
	reset_list
	add_ctrl_identity alpha
	add_ctrl_identity beta
	touch "$IDENT_DIR/beta.json.bak" "$IDENT_DIR/beta.json.tmp"
	mkdir -p "$STATE_ROOT/beta" "$STATE_ROOT/alpha"
	echo '{}' > "$STATE_ROOT/beta/config.json"
	: > "$T/r36-init.calls"; : > "$T/r36-zet.calls"
}
prepare_remove
set_option "beta"
rc=0; cmd_identity_remove beta || rc=$?
expect_equal "remove the router's identity: 4" "$rc" 4
expect_file "remove the router's identity: the file stays" "$IDENT_DIR/beta.json"
expect_file "remove the router's identity: the state stays" "$STATE_ROOT/beta/config.json"
for choice in alpha none; do
	prepare_remove
	set_option "$choice"
	rc=0; cmd_identity_remove beta || rc=$?
	expect_equal "remove, choice $choice: status" "$rc" 0
	expect_no_file "remove, choice $choice: file" "$IDENT_DIR/beta.json"
	expect_no_file "remove, choice $choice: .bak" "$IDENT_DIR/beta.json.bak"
	expect_no_file "remove, choice $choice: .tmp" "$IDENT_DIR/beta.json.tmp"
	expect_no_file "remove, choice $choice: state directory" "$STATE_ROOT/beta"
	expect_file "remove, choice $choice: another identity's state stays" "$STATE_ROOT/alpha"
	expect_equal "remove, choice $choice: no tunneler call, no restart" "$(cat "$T/r36-zet.calls")$(cat "$T/r36-init.calls")" ""
done
prepare_remove
set_option ""
rc=0; cmd_identity_remove beta || rc=$?
expect_equal "remove, legacy: status" "$rc" 0
expect_no_file "remove, legacy: .tmp" "$IDENT_DIR/beta.json.tmp"
expect_no_file "remove, legacy: file" "$IDENT_DIR/beta.json"
expect_equal "remove, legacy: the tunneler deletes it" "$(cat "$T/r36-zet.calls")" "delete -i $IDENT_DIR/beta.json"
rc=0; cmd_identity_remove beta || rc=$?
expect_equal "remove, no such file: 2" "$rc" 2

# ---- r37: the Wi-Fi package beside the router ----
# The real guard functions again (the blocks above replaced some of them).
# shellcheck disable=SC1090
. "$GUARD" || { echo "cannot source the guard" >&2; exit 2; }
IDENT_MARK="$T/identity-mark"
IDENT_DIR="$T/r37-identities"
STATE_ROOT="$T/r37-state"
STOP_MARK="$T/r37.stop"
START_MARK="$T/r37.start"
STATE_FILE="$T/r37.state"
SERVICE_NAMES="$T/r37.names"
SERVICE_PREFIXES="$T/r37.prefixes"
PROBE_POOL="$T/r37.pool"
FABRIC_NAMES="$T/r37.fabric-names"
FABRIC_HOSTS="$T/r37.fabric-hosts"
FABRIC_RESULT="$T/r37.fabric-result"
AUTH_ALL="$T/r37.auth-all"
INIT="$T/r37-init"
WIFI_INIT="$T/r37-wifi-init"
WIFI_SCRIPT="$T/r37-wifi-script"
PROC_DIR="$T/r37-proc"
CALLS="$T/r37.calls"
WIFI_OPT="$T/r37.wifi-opt"
logger() { :; }
log() { :; }
cfg_status_timeout() { echo 1; }
# The router's option as before, and the Wi-Fi package's option from its own file.
uci() {
	echo "$*" >> "$UCI_CALLS"
	case "$*" in
		"-q get ziti.main.identity") [ -s "$OPT" ] && cat "$OPT"; return ;;
		"-q get network.ziti_wifi") [ -e "$T/r37.no-network" ] || echo interface; return ;;
		"-q get ziti_wifi.ziti_wifi.identity") [ -s "$WIFI_OPT" ] && cat "$WIFI_OPT"; return ;;
		"set ziti.main.identity="*) [ -z "${UCI_FAIL:-}" ] || return 1; echo "${2#ziti.main.identity=}" > "$OPT" ;;
	esac
	return 0
}
wifi_installed() { printf '#!/bin/sh\nexit 0\n' > "$WIFI_SCRIPT"; chmod +x "$WIFI_SCRIPT"; }
wifi_removed() { rm -f "$WIFI_SCRIPT"; }
set_wifi() { printf '%s' "$1" > "$WIFI_OPT"; }

# A leftover option without the network (a creation that was cut short) blocks nothing.
set_wifi leftover
wifi_installed
: > "$T/r37.no-network"
expect_equal "wifi_identity: no network, no identity" "$(wifi_identity)" ""
rm -f "$T/r37.no-network"
expect_equal "wifi_identity: with the network" "$(wifi_identity)" "leftover"
set_wifi ''
wifi_removed

# main_zet_pids: the second tunneler is the same binary under another name.
echo "r37: main_zet_pids, tunnel_running"
mkdir -p "$PROC_DIR/101" "$PROC_DIR/102" "$PROC_DIR/103"
printf '/usr/bin/ziti-edge-tunnel\0run\0--identity-dir\0/etc/ziti/identities\0' > "$PROC_DIR/101/cmdline"
printf '/usr/libexec/ziti-wifi/ziti-wifi-tunnel\0run\0--identity-dir\0/var/run/ziti-wifi/state\0' > "$PROC_DIR/102/cmdline"
printf '/usr/bin/ziti-edge-tunnel\0run\0' > "$PROC_DIR/103/cmdline"
PIDS=""
pidof() { echo "$PIDS"; [ -n "$PIDS" ]; }
PIDS="101"
expect_equal "main_zet_pids, the main one" "$(main_zet_pids)" 101
rc=0; tunnel_running || rc=$?
expect_equal "tunnel_running, the main one" "$rc" 0
PIDS="102"
expect_equal "main_zet_pids, only the Wi-Fi one" "$(main_zet_pids)" ""
rc=0; tunnel_running || rc=$?
expect_equal "tunnel_running, only the Wi-Fi one is not the main tunneler" "$rc" 1
PIDS="102 101"
expect_equal "main_zet_pids, both, in either order" "$(main_zet_pids)" 101
PIDS="101 103 102"
expect_equal "main_zet_pids, two main pids" "$(main_zet_pids | tr '\n' ' ')" "101 103 "
PIDS="104"
expect_equal "main_zet_pids, a pid that is gone" "$(main_zet_pids)" ""
PIDS=""
rc=0; tunnel_running || rc=$?
expect_equal "tunnel_running, no process" "$rc" 1
# Nothing else in the guard may look a process up by name.
expect_equal "the guard calls pidof only in main_zet_pids" "$(grep -v '^[[:space:]]*#' "$GUARD" | grep -c 'pidof')" 1
unset -f pidof

# identities_json: the wifi field
echo "r37: identities_json, wifi"
reset_list
add_ctrl_identity alpha
add_ctrl_identity beta
set_option "alpha"
tunnel_running() { return 1; }
wifi_installed
set_wifi "beta"
out=$(identities_json)
expect_contains "wifi: the Wi-Fi's identity" "$out" '"id":"beta","name":"beta","file":"'"$IDENT_DIR/beta.json"'","enabled":false,"controller":"https://beta.example:1280","status":"unused","router":false,"wifi":true}'
expect_contains "wifi: the router's identity is not the Wi-Fi's" "$out" '"id":"alpha","name":"alpha","file":"'"$IDENT_DIR/alpha.json"'","enabled":true,"controller":"https://alpha.example:1280","status":"stopped","router":true,"wifi":false}'
set_wifi "alpha"
out=$(identities_json)
expect_equal "wifi: both choices on one identity" "$(echo "$out" | grep -o '"wifi":true' | wc -l | tr -d ' ')" 1
expect_contains "wifi: the shared identity" "$out" '"router":true,"wifi":true}'
set_wifi ""
expect_equal "wifi: empty option, no identity" "$(identities_json | grep -c '"wifi":true')" 0
wifi_removed
set_wifi "beta"
expect_equal "wifi: package removed, the left-over config does not count" "$(identities_json | grep -c '"wifi":true')" 0
expect_equal "wifi: every entry has the field" "$(identities_json | grep -o '"wifi":false' | wc -l | tr -d ' ')" 2

# identity-remove and the Wi-Fi
echo "r37: cmd_identity_remove, the Wi-Fi network's identity"
printf '#!/bin/sh\necho "$*" >> "%s"\n' "$CALLS" > "$INIT"
chmod +x "$INIT"
ZET="$T/r37-zet"
printf '#!/bin/sh\necho "zet $*" >> "%s"\nexit 0\n' "$CALLS" > "$ZET"
chmod +x "$ZET"
prepare_r37() {
	reset_list
	add_ctrl_identity alpha
	add_ctrl_identity beta
	mkdir -p "$STATE_ROOT/beta"
	echo '{}' > "$STATE_ROOT/beta/config.json"
	: > "$CALLS"
}
for choice in alpha none ""; do
	prepare_r37
	set_option "$choice"
	wifi_installed
	set_wifi beta
	rc=0; cmd_identity_remove beta || rc=$?
	expect_equal "remove the Wi-Fi's identity (router choice '$choice'): 5" "$rc" 5
	expect_file "remove the Wi-Fi's identity (router choice '$choice'): the file stays" "$IDENT_DIR/beta.json"
	expect_file "remove the Wi-Fi's identity (router choice '$choice'): its state stays" "$STATE_ROOT/beta/config.json"
	expect_equal "remove the Wi-Fi's identity (router choice '$choice'): nothing is called" "$(cat "$CALLS")" ""
done
prepare_r37
set_option "beta"
set_wifi beta
rc=0; cmd_identity_remove beta || rc=$?
expect_equal "remove an identity used by the router and the Wi-Fi: the router's refusal, 4" "$rc" 4
prepare_r37
set_option "alpha"
set_wifi alpha
rc=0; cmd_identity_remove beta || rc=$?
expect_equal "remove another identity while the Wi-Fi uses a different one: ok" "$rc" 0
expect_no_file "remove another identity: the file is gone" "$IDENT_DIR/beta.json"
prepare_r37
set_option "alpha"
wifi_removed
set_wifi beta
rc=0; cmd_identity_remove beta || rc=$?
expect_equal "remove with the Wi-Fi package gone and its config left: ok" "$rc" 0
prepare_r37
set_option "alpha"
wifi_installed
set_wifi ""
rc=0; cmd_identity_remove beta || rc=$?
expect_equal "remove, the Wi-Fi has no identity: ok" "$rc" 0

# the router's choice and the Wi-Fi service
echo "r38: identity_follow and the Wi-Fi service"
# Every call is logged with the mark as it is at that moment.
IDENT_MARK="$T/r38.wifi-mark"
printf '#!/bin/sh\necho "router $1 mark=$(cat "%s")" >> "%s"\n' "$IDENT_MARK" "$CALLS" > "$INIT"
cat > "$WIFI_INIT" <<WEND
#!/bin/sh
echo "wifi \$1 mark=\$(cat "$IDENT_MARK")" >> "$CALLS"
[ "\$1" != reload ] || exit "\$(cat "$T/r37.reload-rc" 2>/dev/null || echo 0)"
exit 0
WEND
chmod +x "$INIT" "$WIFI_INIT"
wifi_installed
follow_case() {
	: > "$CALLS"
	set_option "$1"
	identity_follow
	calls=$(tr '\n' ';' < "$CALLS")
}
prepare_r37
echo 1000 > "$START_MARK"
rm -f "$STOP_MARK"
echo alpha > "$IDENT_MARK"
follow_case beta
expect_equal "follow: the Wi-Fi's tunneler stops first, the service reloads last, then the mark" "$calls$(cat "$IDENT_MARK")" \
	"wifi stop_tunnel mark=alpha;router stop mark=alpha;router start mark=alpha;wifi reload mark=alpha;beta"
follow_case beta
expect_equal "follow, nothing changed: the Wi-Fi is not touched" "$calls" ""
touch "$STOP_MARK"
follow_case none
rm -f "$STOP_MARK"
expect_equal "follow, stopped by the user: no router start, the Wi-Fi follows" "$calls" \
	"wifi stop_tunnel mark=beta;router stop mark=beta;wifi reload mark=beta;"
# a Wi-Fi service that fails is logged, not repeated on every pass
echo 1 > "$T/r37.reload-rc"
( log() { echo "$*" > "$T/r38.log"; }; follow_case alpha )
expect_contains "follow, the Wi-Fi reload fails: logged" "$(cat "$T/r38.log")" "did not follow"
expect_equal "follow, the Wi-Fi reload fails: the change is done" "$(cat "$IDENT_MARK")" alpha
rm -f "$T/r37.reload-rc"
# without the package nothing of it is called
rm -f "$WIFI_INIT"
follow_case beta
expect_equal "follow, no Wi-Fi service: only the router's calls" "$calls" "router stop mark=alpha;router start mark=alpha;"
# a hand-written identity option and the file list stay untouched by the hook: no write to ziti_wifi
expect_equal "no code path of the guard writes the Wi-Fi's config" "$(grep -c 'uci .*\(set\|delete\|commit\|add\) ziti_wifi' "$GUARD")" 0

# Names of the routing tables, comments on the nft chains.
echo "routing table names, nft chain comments"
RT_FILE="$ROOT/packages/ziti-edge-tunnel/files/etc/iproute2/rt_tables.d/ziti-edge-tunnel.conf"
rt=$(grep -v -e '^#' -e '^$' "$RT_FILE")
expect_equal "rt_tables.d names" "$rt" "1890 ziti_bypass
1891 ziti_direct
1892 ziti_services"
# With names for the tables, ip prints them unless -N is given: a rule listing that is
# compared or parsed needs -N. The lines without it only test for an empty answer.
bare=$(grep 'rule show' "$GUARD" | grep -v -e ' -N ' -e 'priority')
expect_equal "ip rule show without -N" "$bare" ""
text=$(replies_text 0x20000000 '"wan", "wan6"')
comments=$(echo "$text" | grep 'comment ')
expect_equal "both chains have a comment" "$(echo "$comments" | wc -l | tr -d ' ')" 2
expect_missing "chain comments: no ct state new" "$comments" "ct state new"
expect_equal "chain comments: quotes only around the text" "$(echo "$comments" | tr -cd '"' | wc -c | tr -d ' ')" 4
LIVE_IN=$(echo "$text" | awk '/chain ziti_replies_in/,/^}/')
LIVE_OUT=$(echo "$text" | awk '/chain ziti_replies_out/,/^}/')
nft() {
	case "$*" in
		"list chain inet fw4 ziti_replies_in") echo "$LIVE_IN" ;;
		"list chain inet fw4 ziti_replies_out") echo "$LIVE_OUT" ;;
		*) return 1 ;;
	esac
}
rc=0; replies_live 0x20000000 "wan wan6" || rc=$?
expect_equal "replies_live with the chain comments" "$rc" 0
rc=0; replies_live 0x20000000 "wan" || rc=$?
expect_equal "replies_live, other devices" "$rc" 1

echo "guard.sh: $PASSES passed, $FAILS failed"
[ "$FAILS" = 0 ]
