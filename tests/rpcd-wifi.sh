#!/bin/sh
# shellcheck shell=dash
# Unit tests for the rpcd backend of luci-app-ziti-wifi: the checks of the form, the private
# parameters file, the mapping of the script's answers, the jobs, the ACL and the menu file.
# The password must never appear in an answer, in an argument or in a log line.
#
# Run it under POSIX sh or dash:  sh tests/rpcd-wifi.sh   dash tests/rpcd-wifi.sh
# A copy of the backend is run with its paths pointed at a scratch directory; uci, the
# ziti-wifi script and hostapd are stubs. jsonfilter is the stand-in from tests/bin, as in
# tests/rpcd.sh; ZITI_TEST_PYTHON names the Python that runs it and checks the JSON.
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/.." && pwd)
PKG="$ROOT/packages/luci-app-ziti-wifi"
RPCD_SRC="$PKG/root/usr/libexec/rpcd/ziti_wifi"
ACL="$PKG/root/usr/share/rpcd/acl.d/luci-app-ziti-wifi.json"
MENU="$PKG/root/usr/share/luci/menu.d/luci-app-ziti-wifi.json"
PY="${ZITI_TEST_PYTHON:-python3}"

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
expect_lacks() {
	case "$2" in *"$3"*) fail "$1: '$3' found in '$2'" ;; *) pass ;; esac
}

SECRET='s3cret-Pass word!9'
ANSWERS="$T/answers"
: > "$ANSWERS"

mkdir -p "$T/ident" "$T/bin" "$T/uci"
CALLS="$T/wifi.calls"

# The copy under test. jshn is not on a laptop: emit_error is replaced by a plain printf.
sed -e "s#/usr/libexec/ziti-wifi/ziti-wifi#$T/wifi#" \
	-e "s#/etc/ziti/identities#$T/ident#" \
	-e "s#/var/run/ziti-wifi-job#$T/job#" \
	-e "s#/usr/sbin/hostapd#$T/hostapd#" \
	-e 's#^emit_error() {#emit_error_jshn() {#' "$RPCD_SRC" > "$T/rpcd"
awk '/^emit_error_jshn\(\) \{/ && !done { print "emit_error() { printf \x27{\"error\":{\"code\":\"%s\",\"message\":\"%s\"}}\\n\x27 \"$1\" \"$2\"; }"; done = 1 } { print }' "$T/rpcd" > "$T/rpcd.2"
mv "$T/rpcd.2" "$T/rpcd"

# uci: a value is a file named after its key; "show wireless" prints a prepared file.
cat > "$T/bin/uci" <<EOS
#!/bin/sh
[ "\$1" = "-q" ] && shift
case "\$1" in
	get) [ -e "$T/uci/\$2" ] || exit 1; cat "$T/uci/\$2" ;;
	show) cat "$T/uci/show.\$2" 2>/dev/null ;;
	*) exit 1 ;;
esac
EOS
# The script stub: logs its arguments, keeps what the parameters file looked like, answers
# from files. "slow" makes apply print a progress line and wait.
cat > "$T/wifi" <<EOS
#!/bin/sh
echo "\$*" >> "$CALLS"
case "\$1" in
	apply)
		cp "\$2" "$T/params.seen"
		ls -l "\$2" | cut -c1-10 > "$T/params.mode"
		rm -f "\$2"
		[ -e "$T/slow" ] && { echo "step wireless"; sleep 2; }
		;;
	status) cat "$T/status.json"; exit 0 ;;
	check) cat "$T/check.json"; exit 0 ;;
esac
cat "$T/wifi.out" 2>/dev/null
exit "\$(cat "$T/wifi.rc")"
EOS
cat > "$T/hostapd" <<'EOS'
#!/bin/sh
case "$1" in -vsae) exit 0 ;; -vowe) exit 1 ;; esac
exit 1
EOS
chmod +x "$T/bin/uci" "$T/wifi" "$T/hostapd"
PATH="$T/bin:$PATH"

call() { printf '%s' "$2" | sh "$T/rpcd" call "$1" | tee -a "$ANSWERS"; }
code_of() { printf '%s' "$1" | jsonfilter -e '@.error.code' 2>/dev/null; }
valid_json() { printf '%s' "$1" | "$PY" -c 'import json,sys; json.load(sys.stdin)' 2>/dev/null; }
set_rc() { echo "$1" > "$T/wifi.rc"; }
set_out() { printf '%s' "$1" > "$T/wifi.out"; }
reset_job() { rm -rf "$T/job"; : > "$CALLS"; }
# Waits for the background job and prints job_status.
job_result() {
	local i=0
	while [ "$i" -lt 100 ]; do
		[ -e "$T/job/result" ] && break
		sleep 0.1 2>/dev/null || sleep 1
		i=$((i + 1))
	done
	sh "$T/rpcd" call job_status < /dev/null | tee -a "$ANSWERS"
}

printf '{}\n' > "$T/ident/alpha.json"
set_rc 0
set_out ""

# A request body for apply; the arguments override single fields by name.
body() {
	local ssid='Ziti' key="$SECRET" enc='sae-mixed' bands='2g,5g' ident='alpha' extra=''
	while [ $# -gt 0 ]; do
		case $1 in
			ssid=*) ssid=${1#ssid=} ;; key=*) key=${1#key=} ;; enc=*) enc=${1#enc=} ;;
			bands=*) bands=${1#bands=} ;; ident=*) ident=${1#ident=} ;; extra=*) extra=${1#extra=} ;;
		esac
		shift
	done
	printf '{"ssid":"%s","key":"%s","encryption":"%s","bands":"%s","identity":"%s"%s}' \
		"$ssid" "$key" "$enc" "$bands" "$ident" "$extra"
}

# ---------- apply: the form is checked first and the script is not called ----------
echo "rpcd-wifi: apply, invalid input"
refused() {
	local name="$1" want="$2" out
	shift 2
	reset_job
	out=$(call apply "$(body "$@")")
	expect_equal "apply, $name: code" "$(code_of "$out")" "$want"
	expect_equal "apply, $name: the script is not called" "$(cat "$CALLS")" ""
	[ ! -d "$T/job/lock" ] && pass || fail "apply, $name: the lock is free"
}
refused "empty name" invalid_args ssid=
refused "name of 33 bytes" invalid_args ssid=123456789012345678901234567890123
refused "bad encryption" invalid_args enc=wep
refused "password of 7" invalid_args key=1234567
refused "password of 64 characters" invalid_args key=0123456789012345678901234567890123456789012345678901234567890123x
refused "64 hex digits with WPA3" invalid_args key=0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef enc=sae
refused "64 hex digits with sae-mixed" invalid_args key=0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef
refused "no band" invalid_args bands=
refused "band 6g" invalid_args bands=6g
refused "no identity" no_identity ident=
refused "bad identity id" invalid_args ident=../x
refused "reserved id none" invalid_args ident=none
refused "identity without a file" not_found ident=gone
refused "open network without the tick" open_not_confirmed enc=none key=
refused "bad client limit" invalid_args extra=',"maxassoc":999'
refused "bad DNS server" invalid_args extra=',"dns_public":"1.1.1.300"'
refused "DNS server 127.0.0.1" invalid_args extra=',"dns_public":"127.0.0.1"'
refused "DNS server 0.0.0.0" invalid_args extra=',"dns_public":"0.0.0.0"'
refused "DNS name" invalid_args extra=',"dns_public":"example.org"'
refused "new network without a password" invalid_args key=
reset_job
out=$(printf '{"ssid":"a\\nb","key":"%s","encryption":"psk2","bands":"2g","identity":"alpha"}' "$SECRET" | sh "$T/rpcd" call apply)
expect_equal "apply, newline in the name" "$(code_of "$out")" invalid_args
out=$(printf '{"ssid":"Ziti","key":"abc\\ndefghij","encryption":"psk2","bands":"2g","identity":"alpha"}' | sh "$T/rpcd" call apply)
expect_equal "apply, newline in the password" "$(code_of "$out")" invalid_args
expect_equal "apply, nothing was called" "$(cat "$CALLS")" ""

# ---------- apply: the parameters file ----------
echo "rpcd-wifi: apply, parameters file"
reset_job
set_rc 0
set_out "step firewall
created ziti_wifi_2g
created ziti_wifi_5g
warning no_radio 6g
"
out=$(call apply "$(body)")
expect_contains "apply: a job starts" "$out" '"job":"apply"'
res=$(job_result)
valid_json "$res" && pass || fail "apply: job_status is JSON: $res"
expect_contains "apply: ok" "$res" '"ok":true'
expect_contains "apply: created" "$res" '"created":["ziti_wifi_2g","ziti_wifi_5g"]'
expect_contains "apply: warnings" "$res" '"warnings":[{"code":"no_radio","arg":"6g"}]'
expect_equal "apply: one call, with a file" "$(sed 's#/[^ ]*/params\.[A-Za-z0-9]*#FILE#' "$CALLS")" "apply FILE"
expect_equal "apply: the file is private" "$(cat "$T/params.mode")" "-rw-------"
expect_equal "apply: the file content" "$(cat "$T/params.seen")" "SSID=Ziti
KEY=$SECRET
ENCRYPTION=sae-mixed
BANDS=2g,5g
IDENTITY=alpha
HIDDEN=0
ISOLATE=1
MAXASSOC=0"
left=0
for f in "$T"/job/params.*; do [ -e "$f" ] && left=1; done
expect_equal "apply: no file is left" "$left" "0"
[ ! -d "$T/job/lock" ] && pass || fail "apply: the job gives the lock back"
expect_lacks "apply: the password is not an argument" "$(cat "$CALLS")" "s3cret"

# The optional fields.
reset_job
call apply "$(body extra=',"hidden":true,"isolate":false,"maxassoc":20,"dns_public":"1.1.1.1, 9.9.9.9"')" >/dev/null
job_result >/dev/null
expect_equal "apply: the optional fields" "$(sed -n '6,$p' "$T/params.seen")" "HIDDEN=1
ISOLATE=0
MAXASSOC=20
DNS_PUBLIC=1.1.1.1 9.9.9.9"
reset_job
call apply "$(body extra=',"dns_public":""')" >/dev/null
job_result >/dev/null
expect_contains "apply: an empty DNS list is sent as empty" "$(cat "$T/params.seen")" "
DNS_PUBLIC="
reset_job
call apply "$(body)" >/dev/null
job_result >/dev/null
expect_lacks "apply: no DNS field means the default" "$(cat "$T/params.seen")" "DNS_PUBLIC"
# An open network: no key goes on, even if one was sent.
reset_job
call apply "$(body enc=none extra=',"confirm_open":true')" >/dev/null
job_result >/dev/null
expect_lacks "apply: an open network has no KEY" "$(cat "$T/params.seen")" "KEY="
expect_contains "apply: an open network" "$(cat "$T/params.seen")" "ENCRYPTION=none"
reset_job
call apply "$(body enc=owe key= )" >/dev/null
job_result >/dev/null
expect_contains "apply: owe needs no key" "$(cat "$T/params.seen")" "ENCRYPTION=owe"
# An existing network keeps its password when none is sent.
reset_job
echo ziti_wifi > "$T/uci/network.ziti_wifi"
echo psk2 > "$T/uci/wireless.ziti_wifi_2g.encryption"
call apply "$(body key=)" >/dev/null
job_result >/dev/null
expect_lacks "apply: an existing network, no KEY" "$(cat "$T/params.seen")" "KEY="
# An open or missing old encryption has no password to keep.
echo none > "$T/uci/wireless.ziti_wifi_2g.encryption"
refused "no password when the old network was open" invalid_args key=
rm -f "$T/uci/wireless.ziti_wifi_2g.encryption"
refused "no password when the old encryption is unknown" invalid_args key=
rm -f "$T/uci/network.ziti_wifi"

# ---------- apply: the script's failures ----------
echo "rpcd-wifi: apply, failures"
fails() {
	local name="$1" rc="$2" want="$3"
	reset_job
	set_rc "$rc"
	call apply "$(body)" >/dev/null
	expect_contains "apply failure, $name: code" "$(job_result)" "\"code\":\"$want\""
}
set_out "error name_taken ziti_wifi_2g
"
fails "conflict with a code" 3 name_taken
set_out "error radio_off radio1
"
fails "radio off" 2 radio_off
set_out ""
fails "no code, rc 1" 1 apply_failed
fails "no code, rc 2" 2 invalid_args
fails "no code, rc 3" 3 conflict
set_out "error BAD<code> x
"
fails "a foreign code" 1 apply_failed
set_out "rolled_back incomplete
error apply_failed commit_wireless
"
fails "a rollback that did not finish" 1 rollback_incomplete
set_out "rolled_back previous_settings
error apply_failed commit_wireless
"
fails "a rollback that finished" 1 apply_failed
# The password in the script's text: the line is dropped, the answer says nothing of it.
set_out "error apply_failed bad key $SECRET
"
reset_job
set_rc 1
call apply "$(body)" >/dev/null
res=$(job_result)
expect_lacks "apply failure: no password in the answer" "$res" "s3cret"
expect_contains "apply failure: still an error" "$res" '"code":"apply_failed"'
set_rc 0
set_out ""

# ---------- job_status: progress and the lock ----------
echo "rpcd-wifi: jobs"
reset_job
touch "$T/slow"
call apply "$(body)" >/dev/null
sleep 1
expect_contains "job_status: running, with the step" "$(sh "$T/rpcd" call job_status < /dev/null)" '"running":true,"job":"apply","step":"wireless"'
out=$(call apply "$(body)")
expect_equal "apply while one runs: busy" "$(code_of "$out")" busy
out=$(call delete '{}')
rm -f "$T/slow"
job_result >/dev/null
reset_job
# Without the interface section: nothing to switch on, but leftovers can still be removed.
set_out "removed firewall.ziti_wifi_zone
ok"
out=$(call delete '{}')
expect_contains "delete without a network: removes what is left" "$(job_result)" '"removed":["firewall.ziti_wifi_zone"]'
reset_job
out=$(call set_enabled '{"enabled":true}')
expect_equal "set_enabled without a network: no_network" "$(code_of "$out")" no_network
echo ziti_wifi > "$T/uci/network.ziti_wifi"
set_out "removed ziti_wifi_2g
removed network.ziti_wifi
"
call delete '{}' >/dev/null
res=$(job_result)
expect_equal "delete: teardown is called" "$(cat "$CALLS")" "teardown"
expect_contains "delete: removed" "$res" '"removed":["ziti_wifi_2g","network.ziti_wifi"]'
reset_job
set_out ""
call set_enabled '{"enabled":false}' >/dev/null
job_result >/dev/null
call set_enabled '{"enabled":true}' >/dev/null
job_result >/dev/null
expect_equal "set_enabled: disable, enable" "$(tr '\n' ' ' < "$CALLS")" "disable enable "
reset_job
set_rc 1
call set_enabled '{"enabled":true}' >/dev/null
expect_contains "set_enabled, script 1" "$(job_result)" '"code":"apply_failed"'
set_rc 0
rm -f "$T/uci/network.ziti_wifi"

# ---------- set_identity ----------
echo "rpcd-wifi: set_identity"
reset_job
out=$(call set_identity '{"id":"../x"}')
expect_equal "set_identity: bad id" "$(code_of "$out")" invalid_args
out=$(call set_identity '{"id":"gone"}')
expect_equal "set_identity: no file" "$(code_of "$out")" not_found
expect_equal "set_identity: the script is not called" "$(cat "$CALLS")" ""
out=$(call set_identity '{"id":"alpha"}')
expect_contains "set_identity: ok" "$out" '"ok":true'
expect_equal "set_identity: the id goes to the script" "$(cat "$CALLS")" "set-identity alpha"
set_rc 3
set_out "error router_choice_needed
"
out=$(call set_identity '{"id":"alpha"}')
expect_equal "set_identity: router_choice_needed" "$(code_of "$out")" router_choice_needed
set_rc 1
set_out ""
out=$(call set_identity '{"id":"alpha"}')
expect_equal "set_identity: reload_failed" "$(code_of "$out")" reload_failed
[ ! -d "$T/job/lock" ] && pass || fail "set_identity gives the lock back"
set_rc 0

# ---------- status, check, config, radios ----------
echo "rpcd-wifi: status, check, config, radios"
printf '{"installed":true,"network":{"exists":true,"enabled":true,"ssid":"Ziti"}}' > "$T/status.json"
out=$(call status '')
expect_equal "status: the script's answer" "$out" '{"installed":true,"network":{"exists":true,"enabled":true,"ssid":"Ziti"}}'
printf 'garbage' > "$T/status.json"
expect_equal "status: not JSON" "$(code_of "$(call status '')")" status_failed
mv "$T/wifi" "$T/wifi.gone"
expect_equal "status: package files missing" "$(call status '')" '{"installed":false}'
mv "$T/wifi.gone" "$T/wifi"
printf '[{"code":"no_default_route","arg":""}]' > "$T/check.json"
expect_equal "check" "$(call check '')" '{"checks":[{"code":"no_default_route","arg":""}]}'
printf 'oops' > "$T/check.json"
expect_equal "check: not JSON" "$(code_of "$(call check '')")" check_failed

out=$(call config '')
valid_json "$out" && pass || fail "config: JSON: $out"
expect_contains "config, nothing set: defaults" "$out" '"encryption":"sae-mixed","hidden":false,"isolate":true,"maxassoc":0,"dns_public":[],"dns_default":true'
echo wifi-iface > "$T/uci/wireless.ziti_wifi_2g"
echo psk2 > "$T/uci/wireless.ziti_wifi_2g.encryption"
echo 1 > "$T/uci/wireless.ziti_wifi_2g.hidden"
echo 0 > "$T/uci/wireless.ziti_wifi_2g.isolate"
echo 30 > "$T/uci/wireless.ziti_wifi_2g.maxassoc"
echo "$SECRET" > "$T/uci/wireless.ziti_wifi_2g.key"
echo "1.1.1.1 9.9.9.9" > "$T/uci/ziti_wifi.ziti_wifi.dns_public"
out=$(call config '')
valid_json "$out" && pass || fail "config: JSON: $out"
expect_contains "config, set" "$out" '"encryption":"psk2","hidden":true,"isolate":false,"maxassoc":30,"dns_public":["1.1.1.1","9.9.9.9"],"dns_default":false'
expect_lacks "config: no password" "$out" "s3cret"
rm -f "$T"/uci/wireless.* "$T"/uci/ziti_wifi.*

cat > "$T/uci/show.wireless" <<'EOS'
wireless.radio0=wifi-device
wireless.radio0.type='mac80211'
wireless.radio1=wifi-device
wireless.radio1.disabled='1'
wireless.default_radio0=wifi-iface
wireless.default_radio0.device='radio0'
EOS
echo 2g > "$T/uci/wireless.radio0.band"
echo 5g > "$T/uci/wireless.radio1.band"
echo 1 > "$T/uci/wireless.radio1.disabled"
out=$(call radios '')
valid_json "$out" && pass || fail "radios: JSON: $out"
expect_equal "radios" "$out" '{"radios":[{"name":"radio0","band":"2g","disabled":false},{"name":"radio1","band":"5g","disabled":true}],"sae":true,"owe":false}'

# ---------- list, ACL, menu ----------
echo "rpcd-wifi: list, ACL, menu"
lst=$(sh "$T/rpcd" list)
valid_json "$lst" && pass || fail "list is JSON"
for m in status config radios check apply set_identity set_enabled delete job_status; do
	expect_contains "list: $m" "$lst" "\"$m\""
done
"$PY" - "$ACL" "$MENU" "$T/rpcd" <<'EOS' > "$T/py.out" 2>&1
import json, re, sys
acl = json.load(open(sys.argv[1]))["luci-app-ziti-wifi"]
menu = json.load(open(sys.argv[2]))
src = open(sys.argv[3]).read()
r, w = acl["read"]["ubus"], acl["write"]["ubus"]
for obj in set(r) | set(w):
    both = set(r.get(obj, [])) & set(w.get(obj, []))
    assert not both, "read and write overlap: %s %s" % (obj, both)
assert set(r) | set(w) == {"ziti_wifi", "ziti"}, "other objects"
# Every ziti_wifi method is either read or write, and every listed one exists.
methods = set(re.findall(r'^\t\t\t(\w+)\)\s+method_', src, re.M))
listed = set(r["ziti_wifi"]) | set(w["ziti_wifi"])
assert methods == listed, "methods %s vs acl %s" % (sorted(methods), sorted(listed))
assert set(r["ziti"]) == {"list_identities", "job_status"}, r["ziti"]
assert set(w["ziti"]) == {"enroll", "set_router_identity"}, w["ziti"]
assert not (set(r["ziti_wifi"]) & {"apply", "set_identity", "set_enabled", "delete"}), "write method in read"
assert "uci" not in acl["read"] and "uci" not in acl["write"], "uci access is not needed"
# The menu declares the child only.
assert list(menu) == ["admin/services/ziti/wifi"], list(menu)
assert menu["admin/services/ziti/wifi"]["depends"]["acl"] == ["luci-app-ziti-wifi"]
print("ok")
EOS
expect_equal "ACL and menu" "$(cat "$T/py.out")" "ok"

# ---------- the page knows every code the script and the backend emit ----------
echo "rpcd-wifi: codes shown by the page"
JS="$PKG/htdocs/luci-static/resources/view/ziti/wifi.js"
WSCRIPT="$PKG/root/usr/libexec/ziti-wifi/ziti-wifi"
for code in $(sed -n 's/^[[:space:]]*chk \([a-z_]*\).*/\1/p' "$WSCRIPT" | sort -u); do
	grep -q "case '$code':" "$JS" && pass || fail "wifi.js has no text for the check code $code"
done
for code in $(sed -n 's/.*warning \([a-z_]*\) .*/\1/p' "$WSCRIPT" | sort -u); do
	grep -q "case '$code':" "$JS" && pass || fail "wifi.js has no text for the warning code $code"
done
for code in $(sed -n 's/.*\(fail\|err\) \([a-z_]*\) .*/\2/p' "$WSCRIPT" | sort -u) rollback_incomplete choose_failed choose_partial status_failed check_failed; do
	grep -q "case '$code':" "$JS" && pass || fail "wifi.js has no text for the error code $code"
done

for code in $(sed -n 's/^[[:space:]]*\(if .*then \)\{0,1\}step \([a-z_]*\).*/\2/p' "$WSCRIPT" | sort -u); do
	sed -n '/^function stepText/,/^}/p' "$JS" | grep -q "case '$code':" && pass || fail "wifi.js has no text for the step $code"
done

# ---------- the password is in no answer ----------
echo "rpcd-wifi: the password"
if grep -q "s3cret" "$ANSWERS"; then fail "the password is in an answer"; else pass; fi
if grep -rq "s3cret" "$T/job" 2>/dev/null; then fail "the password is left under the job directory"; else pass; fi
if grep -q "s3cret" "$CALLS"; then fail "the password is in a call"; else pass; fi

echo "rpcd-wifi.sh: $PASSES passed, $FAILS failed"
[ "$FAILS" = 0 ]
