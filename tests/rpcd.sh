#!/bin/sh
# shellcheck shell=dash
# Unit tests for the rpcd backend of luci-app-ziti: the router's choice in "status", which
# process counts as running, the job method set_router_identity, the mapping of the guard's
# exit codes to error codes, and the upgrade's restart of the Wi-Fi service.
#
# Run it under POSIX sh or dash:  sh tests/rpcd.sh   dash tests/rpcd.sh
# A copy of the script is run with its paths pointed at a scratch directory; uci, the
# guard, the init script and the tunneler are stubs. jsonfilter is the stand-in from
# tests/bin, as in tests/guard.sh.
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/.." && pwd)
RPCD_SRC="$ROOT/packages/luci-app-ziti/root/usr/libexec/rpcd/ziti"
ACL="$ROOT/packages/luci-app-ziti/root/usr/share/rpcd/acl.d/luci-app-ziti.json"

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

mkdir -p "$T/ident" "$T/bin"
OPT="$T/opt"
RC_FILE="$T/guard.rc"
GUARD_CALLS="$T/guard.calls"

# The copy under test. jshn is not on a laptop: emit_error is replaced by a plain printf.
sed -e "s#/usr/libexec/ziti-boot-guard#$T/guard#" \
	-e "s#/etc/init.d/ziti-edge-tunnel#$T/init#" \
	-e "s#/etc/ziti/identities#$T/ident#" \
	-e "s#/usr/bin/ziti-edge-tunnel#$T/zet#" \
	-e "s#/var/run/ziti-jwt#$T/jwt#" \
	-e "s#/var/run/ziti-job#$T/job#" \
	-e "s#/etc/init.d/ziti-wifi#$T/wifi-init#" \
	-e "s#^PROC_DIR=\"/proc\"#PROC_DIR=\"$T/proc\"#" \
	-e "s#/etc/apk/repositories.d/openwrt-ziti-stack.list#$T/feed.list#" \
	-e 's#^emit_error() {#emit_error_jshn() {#' "$RPCD_SRC" > "$T/rpcd"
# Put the plain emit_error before the dispatch, where the original was.
awk '/^emit_error_jshn\(\) \{/ && !done { print "emit_error() { printf \x27{\"error\":{\"code\":\"%s\",\"message\":\"%s\"}}\\n\x27 \"$1\" \"$2\"; }"; done = 1 } { print }' "$T/rpcd" > "$T/rpcd.2"
mv "$T/rpcd.2" "$T/rpcd"

cat > "$T/bin/uci" <<EOS
#!/bin/sh
[ "\$*" = "-q get ziti.main.identity" ] || exit 1
[ -s "$OPT" ] || exit 1
cat "$OPT"
EOS
cat > "$T/bin/pidof" <<EOS
#!/bin/sh
[ -s "$T/pids" ] || exit 1
cat "$T/pids"
EOS
cat > "$T/guard" <<EOS
#!/bin/sh
echo "\$*" >> "$GUARD_CALLS"
case "\$1" in
	state) echo '{"state":"healthy"}'; exit 0 ;;
	enroll) cat "$T/enroll.out"; exit "\$(cat "$RC_FILE")" ;;
esac
exit "\$(cat "$RC_FILE")"
EOS
# The init scripts log their calls; apk answers what do_upgrade asks.
printf '#!/bin/sh\necho "main $1" >> "%s"\n' "$T/init.calls" > "$T/init"
printf '#!/bin/sh\necho "wifi $1" >> "%s"\n' "$T/init.calls" > "$T/wifi-init"
cat > "$T/bin/apk" <<'EOS'
#!/bin/sh
case "$1" in
	update) echo "OK" ;;
	list) echo "ziti-edge-tunnel-1.0-r1 aarch64 {x} (y) [installed]" ;;
	policy) printf 'ziti-edge-tunnel policy:\n  1.0-r1:\n    lib/apk/db/installed\n  1.1-r2:\n    https://example.org/feed\n' ;;
	version) if [ "$3" = "$4" ]; then echo "="; elif [ "$3" = 1.1-r2 ]; then echo ">"; else echo "<"; fi ;;
	add) ;;
esac
exit 0
EOS
echo "https://example.org/feed" > "$T/feed.list"
printf '#!/bin/sh\necho v1.2.3\n' > "$T/zet"
chmod +x "$T/bin/uci" "$T/bin/pidof" "$T/bin/apk" "$T/guard" "$T/init" "$T/wifi-init" "$T/zet"
PATH="$T/bin:$PATH"

call() { printf '%s' "$2" | sh "$T/rpcd" call "$1"; }
code_of() { printf '%s' "$1" | jsonfilter -e '@.error.code' 2>/dev/null; }
# Waits for the background job and prints job_status.
job_result() {
	local i=0
	while [ "$i" -lt 100 ]; do
		[ -e "$T/job/result" ] && break
		sleep 0.1 2>/dev/null || sleep 1
		i=$((i + 1))
	done
	sh "$T/rpcd" call job_status < /dev/null
}
set_option() { printf '%s' "$1" > "$OPT"; }
set_rc() { echo "$1" > "$RC_FILE"; }
identity_of() { call status "" | jsonfilter -e '@.identity.mode' -e '@.identity.id' -e '@.identity.missing' | tr '\n' ' '; }

# status.running: the Wi-Fi package's tunneler is the same binary and must not count.
echo "rpcd: status.running"
mkdir -p "$T/proc/101" "$T/proc/102"
printf '/usr/bin/ziti-edge-tunnel\0run\0' > "$T/proc/101/cmdline"
printf '/usr/libexec/ziti-wifi/ziti-wifi-tunnel\0run\0' > "$T/proc/102/cmdline"
running_of() { call status "" | jsonfilter -e '@.running'; }
: > "$T/pids"
expect_equal "status, no process" "$(running_of)" false
echo 101 > "$T/pids"
expect_equal "status, the main tunneler" "$(running_of)" true
echo 102 > "$T/pids"
expect_equal "status, only the Wi-Fi's tunneler" "$(running_of)" false
echo "102 101" > "$T/pids"
expect_equal "status, both" "$(running_of)" true
echo 999 > "$T/pids"
expect_equal "status, a pid that is gone" "$(running_of)" false
: > "$T/pids"
expect_equal "the rpcd file calls pidof only in main_zet_pids" "$(grep -v '^[[:space:]]*#' "$RPCD_SRC" | grep -c 'pidof')" 1

# status.identity
echo "rpcd: status.identity"
printf '{}\n' > "$T/ident/alpha.json"
: > "$T/ident/empty.json"
set_rc 0
set_option ""
expect_equal "status, unset: legacy" "$(identity_of)" "legacy  false "
set_option "none"
expect_equal "status, none" "$(identity_of)" "none  false "
set_option "alpha"
printf '%s\n' 'My "phone" \ 1' > "$T/ident/alpha.name"
expect_equal "status, id: the readable name" "$(call status "" | jsonfilter -e '@.identity.name')" 'My "phone" \ 1'
rm -f "$T/ident/alpha.name"
expect_equal "status, an id with a file" "$(identity_of)" "id alpha false "
set_option "gone"
expect_equal "status, an id without a file" "$(identity_of)" "id gone true "
set_option "empty"
expect_equal "status, an empty file is missing" "$(identity_of)" "id empty true "
for bad in .. . config '../x' 'a b'; do
	set_option "$bad"
	expect_equal "status, '$bad' counts as none" "$(identity_of)" "none  false "
done

# set_router_identity
echo "rpcd: set_router_identity"
: > "$GUARD_CALLS"
out=$(call set_router_identity '{"id":"alpha"}')
expect_contains "set_router_identity: a job starts" "$out" '"job":"set_router_identity"'
out=$(job_result)
expect_contains "set_router_identity: ok with the id" "$out" '"ok":true,"id":"alpha"'
expect_equal "set_router_identity: the guard is called" "$(cat "$GUARD_CALLS")" "identity-choose alpha"
: > "$GUARD_CALLS"
call set_router_identity '{"id":"none"}' >/dev/null
job_result >/dev/null
expect_equal "set_router_identity: none goes to the guard" "$(cat "$GUARD_CALLS")" "identity-choose none"
for bad in '' config '../x' '.'; do
	: > "$GUARD_CALLS"
	out=$(call set_router_identity "{\"id\":\"$bad\"}")
	expect_equal "set_router_identity '$bad': invalid_args" "$(code_of "$out")" invalid_args
	expect_equal "set_router_identity '$bad': the guard is not called" "$(cat "$GUARD_CALLS")" ""
done
out=$(call set_router_identity '{"id":"gone"}')
expect_equal "set_router_identity, no file: not_found" "$(code_of "$out")" not_found
# The job lock: a second call while one holds it is busy.
mkdir -p "$T/job/lock"
echo $$ > "$T/job/lock/owner"
out=$(call set_router_identity '{"id":"alpha"}')
expect_equal "set_router_identity, lock held: busy" "$(code_of "$out")" busy
out=$(call remove_identity '{"id":"alpha"}')
expect_equal "remove_identity, lock held: busy" "$(code_of "$out")" busy
out=$(call set_identity '{"id":"alpha","enabled":true}')
expect_equal "set_identity, lock held: busy" "$(code_of "$out")" busy
rm -rf "$T/job"
set_rc 2
call set_router_identity '{"id":"alpha"}' >/dev/null
out=$(job_result)
expect_contains "set_router_identity, guard 2: not_found" "$out" '"code":"not_found"'
rm -rf "$T/job"
set_rc 1
call set_router_identity '{"id":"alpha"}' >/dev/null
expect_contains "set_router_identity, guard 1: choose_failed" "$(job_result)" '"code":"choose_failed"'
rm -rf "$T/job"
set_rc 6
call set_router_identity '{"id":"alpha"}' >/dev/null
out=$(job_result)
expect_contains "set_router_identity, guard 6: choose_partial, the Wi-Fi did not follow" "$out" '"code":"choose_partial","message":"the router identity changed, but the Wi-Fi service did not follow"'
rm -rf "$T/job"
set_rc 0

# exit codes of remove and set
echo "rpcd: guard exit codes"
for pair in "0|" "2|not_found" "4|in_use_router" "5|in_use_wifi" "1|remove_failed" "9|remove_failed"; do
	set_rc "${pair%|*}"
	out=$(call remove_identity '{"id":"alpha"}')
	if [ "${pair%|*}" = 0 ]; then expect_contains "remove, guard 0: ok" "$out" '"ok":true'
	else expect_equal "remove, guard ${pair%|*}" "$(code_of "$out")" "${pair#*|}"; fi
done
for pair in "2|not_found" "3|not_loaded" "1|set_failed"; do
	set_rc "${pair%|*}"
	out=$(call set_identity '{"id":"alpha","enabled":true}')
	expect_equal "set, guard ${pair%|*}" "$(code_of "$out")" "${pair#*|}"
done
set_rc 0
: > "$GUARD_CALLS"
call set_identity '{"id":"alpha","enabled":true}' >/dev/null
call set_identity '{"id":"alpha","enabled":false}' >/dev/null
expect_equal "set: the flag reaches the guard" "$(tr '\n' ' ' < "$GUARD_CALLS")" "identity-set alpha 1 identity-set alpha 0 "
[ ! -e "$T/job/lock" ] && pass || fail "remove and set give the lock back"

# enroll
echo "rpcd: enroll"
set_rc 7
rm -rf "$T/job"
call enroll '{"jwt":"abc"}' >/dev/null
expect_contains "enroll, guard 7: router_choice_needed" "$(job_result)" '"code":"router_choice_needed"'
rm -rf "$T/job"
set_rc 0
printf 'identity-1\nselected\n' > "$T/enroll.out"
call enroll '{"jwt":"abc"}' >/dev/null
expect_contains "enroll, selected" "$(job_result)" '"ok":true,"id":"identity-1","selected":true'
rm -rf "$T/job"
printf 'identity-2\n' > "$T/enroll.out"
: > "$GUARD_CALLS"
call enroll '{"jwt":"abc","name":"office laptop"}' >/dev/null
expect_contains "enroll, not selected" "$(job_result)" '"ok":true,"id":"identity-2","selected":false'
expect_contains "enroll, the name reaches the guard" "$(cat "$GUARD_CALLS")" " office laptop"
rm -rf "$T/job"
set_rc 1
printf 'token-used\n' > "$T/enroll.out"
call enroll '{"jwt":"abc"}' >/dev/null
expect_contains "enroll, failure word" "$(job_result)" '"code":"token-used"'
rm -rf "$T/job"

# upgrade_zet: the Wi-Fi network's tunneler is the same binary, so its service restarts too
echo "rpcd: upgrade_zet"
rm -rf "$T/job"
: > "$T/init.calls"
call upgrade_zet "" >/dev/null
out=$(job_result)
expect_contains "upgrade: ok with the new version" "$out" '"ok":true,"version":"1.0-r1"'
expect_equal "upgrade: the main service restarts, then the Wi-Fi one" "$(tr '\n' ';' < "$T/init.calls")" "main restart;wifi restart;"
rm -rf "$T/job"
rm -f "$T/wifi-init"
: > "$T/init.calls"
call upgrade_zet "" >/dev/null
out=$(job_result)
expect_contains "upgrade, no Wi-Fi package: ok" "$out" '"ok":true'
expect_equal "upgrade, no Wi-Fi package: only the main service" "$(tr '\n' ';' < "$T/init.calls")" "main restart;"
rm -rf "$T/job"

# the method list and the ACL
echo "rpcd: list and ACL"
expect_contains "list: set_router_identity" "$(sh "$T/rpcd" list)" '"set_router_identity"'
expect_contains "acl: set_router_identity is a write method" "$(cat "$ACL")" '"set_identity", "remove_identity", "set_router_identity"'

echo "rpcd.sh: $PASSES passed, $FAILS failed"
[ "$FAILS" = 0 ]
