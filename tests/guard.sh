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

# ---- fixes of r35: the guard's own functions again, the mocks above are dropped ----
# The guard is sourced once more, so every function is the real one; each block below
# mocks only what it needs. Variables that point into /var/run or /etc go to $T.
echo "r35 fixes"
# shellcheck disable=SC1090
. "$GUARD" || { echo "cannot source the guard" >&2; exit 2; }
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
