#!/bin/sh
# shellcheck shell=dash
# Tests of the built ziti-edge-tunnel binary: every patch must be visible in the
# package that is about to be published. BusyBox-compatible (sh, hexdump or od, awk, tr, grep).
#
#   test-binary.sh [--runtime] [--expect-version <x.y.z>] <apk | directory | binary>
#
# The argument is the package file, an unpacked package root (usr/bin/ziti-edge-tunnel
# inside), or the binary itself. Unpacking an .apk needs apk(8), so it works inside
# an OpenWrt rootfs (test-in-rootfs.sh case "binary" does this), not on a plain host.
#
# Static checks (always; read the file only, nothing is run):
#   controller-user-timeout  setsockopt(sock, IPPROTO_TCP=6, TCP_USER_TIMEOUT=18, &15000, 4)
#                            exists exactly once (tlsuv src/http.c, tr_connect_cb).
#   syslog-log-levels        the binary imports openlog and syslog and holds the writer's
#                            format string.
#   exclude-route-main-table the command that finds the route to the controller and the edge
#                            routers (tun_exclude_rt) reads "table main", and the one with
#                            "table all" is not in the binary.
#   exit-on-signal           the binary imports alarm.
#   instance-env             the names of the four environment variables of a second
#                            tunneler (ZITI_TUN_NAME, ZITI_TUN_TABLE, ZITI_IPC_DIR,
#                            ZITI_SYSLOG_IDENT) are in the binary, so are the two route command
#                            formats that take a table, and the old formats without one are
#                            gone (they were replaced, not copied).
#   libuv-before-1.50        no uv_thread_setname in the binary (libuv 1.48 in OpenWrt
#                            25.12 lacks it).
#!NOTE: libuv is linked statically into this binary (no libuv in its NEEDED list), so
# source without the patch does not compile against libuv 1.48 at all and never becomes a
# binary that fails to start. The real protection of that patch is the build itself plus the
# guards in the Makefile (the unpatched call count must be 1, both #if lines must exist).
# The check here only catches a build that would import the symbol dynamically.

# Runtime checks (--runtime; inside a disposable OpenWrt rootfs with the package's
# dependencies installed, as test-in-rootfs.sh prepares it; they start ubusd, logd and
# the tunneler, and add the ziti group to /etc/group):
#   libuv-before-1.50        `ziti-edge-tunnel version` loads and prints the expected version
#                            (sanity check: the binary runs against the rootfs libraries).
#   syslog-log-levels        the tunneler (run-host needs no tun device) runs with an
#                            identity that cannot connect and logs through logd; every
#                            line's syslog priority matches its level word.
#   log demotions            at -v 3 `ziti-edge-tunnel dump` does not log "ziti dump
#                            started/finished"; at -v 4 it logs each once, at DEBUG.
#   instance-env             with ZITI_IPC_DIR and ZITI_SYSLOG_IDENT set, the control socket
#                            is in that directory and not in /tmp/.ziti, a client with the
#                            same variable reaches it, the log lines carry the new name, and
#                            a relative directory stops the tunneler. (The tun name and the
#                            table need a tun device and are checked in the netns test.)
#   controller-keepalive-idle  the tunneler connects to a controller that never answers (a
#                            ucode socket listens on 127.0.0.1 and never accepts: the kernel
#                            completes the connection and acknowledges the TLS hello, nothing
#                            replies; test-in-rootfs.sh installs ucode-mod-socket). In
#                            /proc/net/tcp that connection carries the keepalive timer
#                            (tr 02), due in at most 10 s. Without the patch it is due after
#                            the system default
#                            (7200 s in a container, 120 s on an OpenWrt router). Then an nft
#                            rule drops every packet from that port, and the connection's
#                            count of unanswered probes must reach 2 before it closes: probes
#                            follow each other within a second, not after the system's 75 s.
#                            The container needs NET_ADMIN for the rule (scripts/test.sh).
#
#!NOTE: Not covered at runtime, covered by the build-time guards in
# packages/ziti-edge-tunnel/Makefile (one strict `grep -Fqx` per patched line, so the
# build stops when a hunk is lost; the call site passes the DEBUG level by construction):
#   - "found record" (ziti_dns.c): it is logged on a DNS answer for an intercepted
#     service, which needs an authenticated identity, a controller and a tun device.
#   - "inbound data on closed connection" (connect.c) and "received message ... unknown
#     connection" (channel.c): they need a live edge router that sends data after close.
#
# Why the instruction scan: the binary is stripped and has no symbol names, but the
# patched call has a signature no other code in the tunneler has. aarch64 instructions are
# 4 bytes, little endian. Arguments go in w0..w4, so setsockopt(sock, 6, 18, &v, 4) loads
# level 6 into w1 and TCP_USER_TIMEOUT 18 into w2, and v = 15000 is built with a movz:
#   movz w<n>, #15000  = 0x52800000 | (15000 << 5) | n = 0x528753<00..1f>
#   movz w2,  #18      = 0x52800000 | (18 << 5) | 2    = 0x52800242
#   movz w1,  #6       = 0x52800000 | (6 << 5) | 1     = 0x528000c1
#   bl / blr           = 0x94000000..0x97ffffff / 0xd63f0000 | (n << 5)
# A site is a movz 15000 with both other movz within 16 instructions of it (either side,
# any order), and a call within 6 instructions after the last of the three.
#!NOTE: the keepalive calls of the same patch are not scanned: the compiler builds their
# arguments from registers it already holds (TCP_KEEPIDLE 4 is copied from the length 4,
# the value 10 is stored with another one in a single stp), so no fixed pattern fits. They
# are covered by the build guards and by the runtime check below.
#!NOTE: if this check fails after a toolchain or ZET bump, the compiler most likely changed
# the generated code (order, inlining, LTO); it does not mean the patch is missing. Look at
# the disassembly around setsockopt before touching the Makefile guards.

set -eu

fail() {
	echo "FAIL: $*" >&2
	exit 1
}

RUNTIME=0
EXPECT_VERSION=
while [ "$#" -gt 0 ]; do
	case "$1" in
		--runtime) RUNTIME=1; shift ;;
		--expect-version) [ "$#" -ge 2 ] || fail "--expect-version needs a value"; EXPECT_VERSION="$2"; shift 2 ;;
		-*) fail "unknown option: $1" ;;
		*) break ;;
	esac
done
[ "$#" -eq 1 ] || fail "usage: test-binary.sh [--runtime] [--expect-version <x.y.z>] <apk | directory | binary>"
SUBJECT="$1"

WORK=$(mktemp -d) || fail "no temporary directory"
UBUS_PID=
LOGD_PID=
LISTENER_PID=
cleanup() {
	# shellcheck disable=SC2046
	[ -z "$(pidof ziti-edge-tunnel 2>/dev/null)" ] || kill $(pidof ziti-edge-tunnel) 2>/dev/null || true
	[ -z "$LISTENER_PID" ] || kill "$LISTENER_PID" 2>/dev/null || true
	nft delete table inet ozs_test 2>/dev/null || true
	[ -z "$LOGD_PID" ] || kill "$LOGD_PID" 2>/dev/null || true
	[ -z "$UBUS_PID" ] || kill "$UBUS_PID" 2>/dev/null || true
	rm -rf "$WORK"
}
trap cleanup EXIT INT TERM

# ---- find the binary ----
BIN=
if [ -d "$SUBJECT" ]; then
	for c in "$SUBJECT/usr/bin/ziti-edge-tunnel" "$SUBJECT/ziti-edge-tunnel"; do
		[ -f "$c" ] && { BIN="$c"; break; }
	done
	[ -n "$BIN" ] || fail "no ziti-edge-tunnel under $SUBJECT"
else
	[ -f "$SUBJECT" ] || fail "$SUBJECT is not a file or directory"
	case "$SUBJECT" in
		*.apk)
			command -v apk >/dev/null 2>&1 || fail "unpacking an .apk needs apk; run this in an OpenWrt rootfs"
			mkdir "$WORK/root"
			apk extract --allow-untrusted --destination "$WORK/root" "$SUBJECT" >/dev/null 2>&1 \
				|| fail "apk could not unpack $SUBJECT"
			BIN="$WORK/root/usr/bin/ziti-edge-tunnel"
			[ -f "$BIN" ] || fail "the package holds no usr/bin/ziti-edge-tunnel"
			;;
		*) BIN="$SUBJECT" ;;
	esac
fi
echo "binary: $BIN"

# ---- static checks ----
# The OpenWrt rootfs has hexdump (BusyBox) but no od; a host usually has both.
# Both print 32-bit words in the byte order of the machine, which is little endian
# on aarch64 and on the x86-64 and arm64 hosts that run this.
bytes20() {
	if command -v hexdump >/dev/null 2>&1; then
		hexdump -v -n 20 -e '1/1 "%02x"' "$1"
	else
		od -An -v -tx1 -N20 "$1" | tr -d ' \n'
	fi
}
words() {
	if command -v hexdump >/dev/null 2>&1; then
		hexdump -v -e '1/4 "%08x" "\n"' "$1"
	else
		od -An -v -tx4 "$1" | tr -s ' ' '\n' | grep .
	fi
}

# ELF, 64 bit, little endian, aarch64 (machine 0xb7): the scan below assumes it.
header=$(bytes20 "$BIN")
case "$header" in
	7f454c460201*) ;;
	*) fail "not a 64-bit little-endian ELF file" ;;
esac
case "$header" in
	*b700) ;;
	*) fail "not an aarch64 binary (ELF machine field is not 0xb7)" ;;
esac

# A syscall-like count of the user-timeout call sites, one number on stdout.
count_user_timeout_sites() {
	words "$1" | awk '
		{ for (k = 1; k <= NF; k++) w[n++] = $k }
		function is_call(x) {
			return (x ~ /^9[4-7]/ || x ~ /^d63f0[0-9a-f][0-9a-f][0-9a-f]$/)
		}
		END {
			sites = 0
			for (i = 0; i < n; i++) {
				if (w[i] !~ /^528753[01][0-9a-f]$/) continue
				# Order-independent: all three movz words within 16 words after the
				# 15000 one (or before it), then a call within 6 words of the last of them.
				at18 = -1; at6 = -1
				for (j = i - 16; j <= i + 16 && j < n; j++) {
					if (j < 0) continue
					if (w[j] == "52800242" && at18 < 0) at18 = j
					if (w[j] == "528000c1" && at6 < 0) at6 = j
				}
				if (at18 < 0 || at6 < 0) continue
				last = i
				if (at18 > last) last = at18
				if (at6 > last) last = at6
				for (j = last + 1; j <= last + 6 && j < n; j++) {
					if (is_call(w[j])) { sites++; break }
				}
			}
			print sites
		}'
}

sites=$(count_user_timeout_sites "$BIN")
[ "$sites" = 1 ] || fail "controller-user-timeout: expected exactly one setsockopt(IPPROTO_TCP, TCP_USER_TIMEOUT, 15000) call site, found $sites"
echo "ok: controller-user-timeout (one setsockopt TCP_USER_TIMEOUT 15000 ms call site)"

# Names in the dynamic string table, and the strings of the binary, one per line.
LC_ALL=C tr '\000' '\n' < "$BIN" > "$WORK/strings"
for sym in openlog syslog; do
	grep -qx "$sym" "$WORK/strings" || fail "syslog-log-levels: the binary does not import $sym"
done
grep -qF '%7s %s %.*s' "$WORK/strings" || fail "syslog-log-levels: the syslog writer's format string is missing"
echo "ok: syslog-log-levels (imports openlog and syslog, writer format present)"

# The command is one C string ("ip -o route show match %s table main | awk ..."), so the
# part that the patch changes is looked for inside the strings.
grep -qF 'ip -o route show match %s table main | ' "$WORK/strings" \
	|| fail "exclude-route-main-table: the route lookup of tun_exclude_rt does not use 'table main'"
if grep -qF 'ip -o route show match %s table all' "$WORK/strings"; then
	fail "exclude-route-main-table: the binary still looks the route up in 'table all'"
fi
echo "ok: exclude-route-main-table (route lookup in table main only)"

# One whole string per variable and per command format. The unset case needs no check of its
# own: the formats print the old text when no table is set (the Makefile guards the lines).
for var in ZITI_TUN_NAME ZITI_TUN_TABLE ZITI_IPC_DIR ZITI_SYSLOG_IDENT; do
	grep -qx "$var" "$WORK/strings" || fail "instance-env: the binary does not read $var"
done
for fmt in 'route %s %s dev %s%s' 'ip route add %s dev %s%s'; do
	grep -qxF "$fmt" "$WORK/strings" || fail "instance-env: the format '$fmt' is missing"
done
for fmt in 'route %s %s dev %s' 'ip route add %s dev %s'; do
	if grep -qxF "$fmt" "$WORK/strings"; then
		fail "instance-env: the old format '$fmt' is still in the binary"
	fi
done
echo "ok: instance-env (ZITI_TUN_NAME, ZITI_TUN_TABLE, ZITI_IPC_DIR, ZITI_SYSLOG_IDENT)"

grep -qx alarm "$WORK/strings" || fail "exit-on-signal: the binary does not import alarm"
echo "ok: exit-on-signal (imports alarm)"

# A whole string only; a longer name that contains it does not match.
if grep -qx 'uv_thread_setname' "$WORK/strings"; then
	fail "libuv-before-1.50: the binary refers to uv_thread_setname, which libuv 1.48 does not have"
fi
echo "ok: libuv-before-1.50 (no uv_thread_setname)"

[ "$RUNTIME" = 1 ] || { echo "PASS: static checks"; exit 0; }

# ---- runtime checks ----
chmod +x "$BIN" 2>/dev/null || true
ver=$("$BIN" version 2>&1) || fail "libuv-before-1.50: '$BIN version' does not run: $ver"
echo "version: $ver"
if [ -n "$EXPECT_VERSION" ]; then
	case "$ver" in
		*"v$EXPECT_VERSION"*) ;;
		*) fail "version: expected v$EXPECT_VERSION, got '$ver'" ;;
	esac
fi
echo "ok: libuv-before-1.50 (the binary loads and runs)"

mkdir -p /var/run /var/log /var/lock /var/run/ubus
grep -q '^ziti:' /etc/group || echo 'ziti:x:900:' >> /etc/group
ubusd >/dev/null 2>&1 &
UBUS_PID=$!
sleep 1

# The tunneler may leave its first process behind (the start-up under qemu does), so
# stop whatever runs under its name and wait until nothing does.
stop_tunneler() {
	n=0
	while [ -n "$(pidof ziti-edge-tunnel 2>/dev/null)" ] && [ "$n" -lt 20 ]; do
		# shellcheck disable=SC2046
		kill $(pidof ziti-edge-tunnel) 2>/dev/null || true
		sleep 1
		n=$((n + 1))
	done
	[ -z "$(pidof ziti-edge-tunnel 2>/dev/null)" ] || fail "the tunneler does not stop"
}

# The tunneler exits without an identity, so it gets one that cannot connect: a key and a
# self-signed certificate made by px5g (part of OpenWrt) and a controller address that
# refuses connections. It stays up, retrying, and answers the control socket.
make_identity() {
	px5g selfsigned -newkey ec -pkeyopt ec_paramgen_curve:P-256 -days 2 -subj /CN=test \
		-keyout "$WORK/key.pem" -out "$WORK/cert.pem" >/dev/null 2>&1 \
		|| fail "px5g could not make a test certificate"
	{
		printf '{"ztAPI":"https://127.0.0.1:1","id":{"key":"pem:'
		awk '{ printf "%s\\n", $0 }' "$WORK/key.pem"
		printf '","cert":"pem:'
		awk '{ printf "%s\\n", $0 }' "$WORK/cert.pem"
		printf '","ca":"pem:'
		awk '{ printf "%s\\n", $0 }' "$WORK/cert.pem"
		printf '"}}\n'
	} > "$WORK/fake.json"
}

# run_phase <verbosity> <output file>: the tunneler with that identity, one dump, the log.
run_phase() {
	local_v="$1"
	local_out="$2"
	rm -rf /tmp/.ziti "$WORK/identities"
	mkdir -p "$WORK/identities"
	cp "$WORK/fake.json" "$WORK/identities/fake.json"
	[ -z "$LOGD_PID" ] || { kill "$LOGD_PID" 2>/dev/null || true; wait "$LOGD_PID" 2>/dev/null || true; }
	logd -S 256 >/dev/null 2>&1 &
	LOGD_PID=$!
	sleep 1
	"$BIN" run-host --identity-dir "$WORK/identities" --verbose "$local_v" >"$WORK/zet.out" 2>&1 &
	# qemu makes the start slow: wait for the control socket to answer.
	i=0
	until "$BIN" dump >"$WORK/dump.out" 2>&1; do
		i=$((i + 1))
		[ "$i" -lt 90 ] || fail "the tunneler did not answer 'dump' at -v $local_v: $(cat "$WORK/zet.out" "$WORK/dump.out")"
		sleep 1
	done
	sleep 1
	logread > "$local_out"
	stop_tunneler
	grep -q 'ziti-edge-tunnel\[' "$local_out" || fail "no tunneler line reached the system log at -v $local_v (does it log through syslog?)"
}

# Every line's syslog priority must match the level word the tunneler wrote.
check_priorities() {
	awk '
		/ziti-edge-tunnel\[[0-9]+\]:/ {
			if (!match($0, /daemon\.[a-z]+/)) next
			prio = substr($0, RSTART + 7, RLENGTH - 7)
			if (!match($0, /\]: +[A-Z]+ /)) next
			lvl = substr($0, RSTART, RLENGTH)
			gsub(/[]: ]/, "", lvl)
			want = (lvl == "ERROR") ? "err" : (lvl == "WARN") ? "warn" : (lvl == "INFO") ? "info" : "debug"
			seen[lvl]++
			if (prio != want && !(want == "warn" && prio == "warning")) {
				print "line with level " lvl " has priority " prio ": " $0
				bad = 1
			}
		}
		END {
			if (!seen["WARN"] || !seen["INFO"]) { print "no WARN or INFO line seen"; bad = 1 }
			exit bad
		}' "$1" || fail "syslog-log-levels: a log line's priority does not match its level"
}

make_identity
run_phase 3 "$WORK/log3"
check_priorities "$WORK/log3"
grep -q 'daemon\.info ziti-edge-tunnel\[[0-9]*\]: *INFO ' "$WORK/log3" \
	|| fail "syslog-log-levels: no INFO line with the info priority at -v 3"
if grep -q 'ziti dump started\|ziti dump finished' "$WORK/log3"; then
	fail "log demotions: 'ziti dump started/finished' is logged at -v 3 (INFO)"
fi
echo "ok: -v 3: real priorities, no 'ziti dump started/finished'"

run_phase 4 "$WORK/log4"
check_priorities "$WORK/log4"
for msg in 'ziti dump started' 'ziti dump finished'; do
	n=$(grep -c "daemon\.debug ziti-edge-tunnel\[[0-9]*\]: *DEBUG .*$msg" "$WORK/log4" || true)
	[ "$n" = 1 ] || fail "log demotions: expected '$msg' once at DEBUG at -v 4, found $n"
done
echo "ok: -v 4: 'ziti dump started/finished' logged once each, at DEBUG"

# A second tunneler's variables: the sockets go to ZITI_IPC_DIR, the log name is
# ZITI_SYSLOG_IDENT, and a directory that is not absolute stops the tunneler.
rm -rf /tmp/.ziti "$WORK/identities" "$WORK/ipc"
mkdir -p "$WORK/identities"
cp "$WORK/fake.json" "$WORK/identities/fake.json"
[ -z "$LOGD_PID" ] || { kill "$LOGD_PID" 2>/dev/null || true; wait "$LOGD_PID" 2>/dev/null || true; }
logd -S 256 >/dev/null 2>&1 &
LOGD_PID=$!
sleep 1
ZITI_IPC_DIR="$WORK/ipc" ZITI_SYSLOG_IDENT=ziti-test-instance \
	"$BIN" run-host --identity-dir "$WORK/identities" --verbose 3 >"$WORK/zet-env.out" 2>&1 &
i=0
until ZITI_IPC_DIR="$WORK/ipc" "$BIN" dump >"$WORK/dump.out" 2>&1; do
	i=$((i + 1))
	[ "$i" -lt 90 ] || fail "instance-env: the tunneler did not answer 'dump' through ZITI_IPC_DIR: $(cat "$WORK/zet-env.out" "$WORK/dump.out")"
	sleep 1
done
sleep 1
logread > "$WORK/log-env"
# The socket goes away with the process: look before stopping it.
[ -S "$WORK/ipc/ziti-edge-tunnel.sock" ] || fail "instance-env: no control socket in ZITI_IPC_DIR ($(ls "$WORK/ipc" 2>&1))"
[ ! -e /tmp/.ziti/ziti-edge-tunnel.sock ] || fail "instance-env: a control socket was made in /tmp/.ziti"
stop_tunneler
grep -q 'ziti-test-instance\[[0-9]*\]:' "$WORK/log-env" || fail "instance-env: the log lines do not carry ZITI_SYSLOG_IDENT"
if grep -q 'ziti-edge-tunnel\[[0-9]*\]:' "$WORK/log-env"; then
	fail "instance-env: a log line still carries the default name"
fi
ZITI_IPC_DIR=relative "$BIN" run-host --identity-dir "$WORK/identities" --verbose 3 >"$WORK/zet-bad.out" 2>&1 &
bad_pid=$!
sleep 3
# An exited child that nobody has waited for yet is a zombie: its state is Z.
bad_state=$(sed -n 's/^State:[[:space:]]*\(.\).*/\1/p' "/proc/$bad_pid/status" 2>/dev/null || true)
case "$bad_state" in
	''|Z) ;;
	*) kill "$bad_pid" 2>/dev/null || true; fail "instance-env: a relative ZITI_IPC_DIR does not stop the tunneler" ;;
esac
grep -q 'ZITI_IPC_DIR must be an absolute path' "$WORK/zet-bad.out" || fail "instance-env: no message for a relative ZITI_IPC_DIR: $(cat "$WORK/zet-bad.out")"
echo "ok: instance-env (sockets in ZITI_IPC_DIR, log name from ZITI_SYSLOG_IDENT, a bad directory stops it)"

# A tunneler that waits for ever while it ends: the system log takes no more lines, so the
# line that the SIGTERM handler writes blocks. It must be gone after 3 seconds all the same.
"$BIN" run-host --identity-dir "$WORK/identities" --verbose 3 >"$WORK/zet-exit.out" 2>&1 &
i=0
until "$BIN" dump >"$WORK/dump.out" 2>&1; do
	i=$((i + 1))
	[ "$i" -lt 90 ] || fail "exit-on-signal: the tunneler did not answer 'dump': $(cat "$WORK/zet-exit.out" "$WORK/dump.out")"
	sleep 1
done
kill -STOP "$LOGD_PID"
( while :; do logger fill; done ) &
FILL_PID=$!
sleep 3
# shellcheck disable=SC2046
kill $(pidof ziti-edge-tunnel) 2>/dev/null || true
sleep 1
stuck=$(pidof ziti-edge-tunnel || true)
i=0
while [ -n "$(pidof ziti-edge-tunnel)" ] && [ "$i" -lt 8 ]; do sleep 1; i=$((i + 1)); done
left=$(pidof ziti-edge-tunnel || true)
kill "$FILL_PID" 2>/dev/null || true
kill -CONT "$LOGD_PID"
if [ -n "$left" ]; then
	# shellcheck disable=SC2086
	kill -9 $left
	fail "exit-on-signal: the tunneler hangs in its SIGTERM handler"
fi
if [ -n "$stuck" ]; then
	echo "ok: exit-on-signal (a tunneler that hangs while it ends is gone after 3 seconds)"
else
	echo "note: exit-on-signal: the system log did not block here, so the hang was not provoked"
fi

# A controller that accepts the connection and never answers. /proc/net/tcp shows the
# client side by its remote address (127.0.0.1 is 0100007F there, the port in hex);
# column 2 is the local address, column 4 the state (01 established, 0A listen), column 6
# "<timer>:<due in 1/100 s>", column 9 the count of unanswered keepalive probes.
SILENT_PORT=19711
silent_addr="0100007F:$(printf '%04X' "$SILENT_PORT")"
ucode -l socket -e "let s = socket.listen('127.0.0.1', $SILENT_PORT); if (!s) die(socket.error()); sleep(600000);" \
	>"$WORK/listener.out" 2>&1 &
LISTENER_PID=$!
i=0
until awk -v a="$silent_addr" '$2 == a && $4 == "0A" { found = 1 } END { exit !found }' /proc/net/tcp; do
	i=$((i + 1))
	[ "$i" -lt 20 ] || fail "controller-keepalive-idle: nothing listens on $SILENT_PORT (is ucode-mod-socket installed?): $(cat "$WORK/listener.out")"
	sleep 1
done

rm -rf /tmp/.ziti "$WORK/identities"
mkdir -p "$WORK/identities"
sed "s#\"https://127.0.0.1:1\"#\"https://127.0.0.1:$SILENT_PORT\"#" "$WORK/fake.json" > "$WORK/identities/silent.json"
"$BIN" run-host --identity-dir "$WORK/identities" --verbose 3 >"$WORK/zet-silent.out" 2>&1 &
# The first request waits up to 15 s for the TLS answer, then the tunneler retries: sample
# every second until the keepalive timer shows up due in 10 s or less.
i=0
seen=
client=
while [ "$i" -lt 60 ]; do
	line=$(awk -v a="$silent_addr" '$3 == a && $4 == "01" { print $2, $6; exit }' /proc/net/tcp)
	if [ -n "$line" ]; then
		timer=${line#* }
		seen="$timer"
		if [ "${timer%%:*}" = 02 ] && [ "$((0x${timer#*:}))" -le 1000 ]; then
			client=${line%% *}
			break
		fi
	fi
	sleep 1
	i=$((i + 1))
done
[ -n "$seen" ] || fail "controller-keepalive-idle: the tunneler never connected to 127.0.0.1:$SILENT_PORT: $(cat "$WORK/zet-silent.out")"
[ -n "$client" ] || fail "controller-keepalive-idle: expected the keepalive timer (02) due in at most 10 s on the controller connection, last seen timer:due '$seen'"
echo "ok: controller-keepalive-idle (keepalive probes start after at most 10 s of quiet)"

# Now the answers stop, as on a path that loses the way back: the first probe goes
# unanswered after 10 s, and the next one must follow within a second (the count reaches 2)
# before the connection closes at about 15 s.
nft add table inet ozs_test 2>"$WORK/nft.err" \
	|| fail "controller-keepalive-idle: nft cannot add a table (the container needs NET_ADMIN): $(cat "$WORK/nft.err")"
nft add chain inet ozs_test input '{ type filter hook input priority 0; policy accept; }'
nft add rule inet ozs_test input tcp sport "$SILENT_PORT" drop
i=0
probes=0
while [ "$i" -lt 25 ]; do
	n=$(awk -v l="$client" -v a="$silent_addr" '$2 == l && $3 == a { print $9; exit }' /proc/net/tcp)
	[ -n "$n" ] || break
	[ "$n" -le "$probes" ] || probes="$n"
	[ "$probes" -lt 2 ] || break
	sleep 1
	i=$((i + 1))
done
nft delete table inet ozs_test
stop_tunneler
kill "$LISTENER_PID" 2>/dev/null || true
wait "$LISTENER_PID" 2>/dev/null || true
LISTENER_PID=
[ "$probes" -ge 2 ] || fail "controller-keepalive-idle: expected 2 unanswered keepalive probes a second apart, saw $probes before the connection closed"
echo "ok: controller-keepalive-idle (unanswered probes repeat every second)"

echo "PASS: static and runtime checks"
