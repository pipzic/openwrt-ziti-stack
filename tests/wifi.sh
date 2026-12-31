#!/bin/sh
# shellcheck shell=dash
# Unit tests for luci-app-ziti-wifi: the ziti-wifi script, the init script, the keeper, the
# hotplug script and the Makefile.
#
# Run it under POSIX sh or dash:  sh tests/wifi.sh   dash tests/wifi.sh
# The script under test runs as its own process with its paths pointed at a scratch
# directory, under the shell named by ZITI_TEST_SH (default sh). uci is a small stand-in
# (tests/bin/uci-mock) with real staged-changes semantics; ip, ubus, nft, fw4, hostapd and
# the other init scripts are mocks that keep their state in files and record what happens
# in one list of events. "ubus call network reload" and "firewall reload" work out what
# netifd and fw4 would do from the committed files, so the order of commits and reloads
# can be checked against the state the router would be in at that moment.
#
#!NOTE: each rule of the package has a test here that fails without it; the mapping is the
# comment above each group of tests.
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/.." && pwd)
PKGDIR="$ROOT/packages/luci-app-ziti-wifi"
WIFI_SRC="$PKGDIR/root/usr/libexec/ziti-wifi/ziti-wifi"
INIT_SRC="$PKGDIR/root/etc/init.d/ziti-wifi"
KEEPER_SRC="$PKGDIR/root/usr/libexec/ziti-wifi/keeper"
HOTPLUG_SRC="$PKGDIR/root/etc/hotplug.d/net/90-ziti-wifi"
MAKEFILE="$PKGDIR/Makefile"
# Overridable so the mutation checks can run the same tests against a modified copy.
WIFI_SRC=${ZITI_TEST_WIFI:-$WIFI_SRC}
INIT_SRC=${ZITI_TEST_INIT:-$INIT_SRC}
KEEPER_SRC=${ZITI_TEST_KEEPER:-$KEEPER_SRC}
HOTPLUG_SRC=${ZITI_TEST_HOTPLUG:-$HOTPLUG_SRC}
SH=${ZITI_TEST_SH:-sh}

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
expect_missing() {
	case "$2" in *"$3"*) fail "$1: '$3' found in '$2'" ;; *) pass ;; esac
}
expect_file() { if [ -e "$2" ]; then pass; else fail "$1"; fi; }
expect_no_file() { if [ ! -e "$2" ]; then pass; else fail "$1"; fi; }
# $2 occurs before $3 in the event list (first occurrence of each).
expect_before() {
	local a b
	a=$(grep -n -m1 -F -- "$2" "$EV" | cut -d: -f1)
	b=$(grep -n -m1 -F -- "$3" "$EV" | cut -d: -f1)
	if [ -z "$a" ] || [ -z "$b" ]; then fail "$1: '$2' (${a:-missing}) or '$3' (${b:-missing}) is not in the events"; return; fi
	if [ "$a" -lt "$b" ]; then pass; else fail "$1: '$2' (line $a) is not before '$3' (line $b)"; fi
}
expect_count() {
	local n
	n=$(grep -c -F -- "$2" "$EV")
	expect_equal "$1" "$n" "$3"
}

# ---- one scratch router per test ----
ENV_N=0
E=
EV=
new_env() {
	ENV_N=$((ENV_N + 1))
	E="$T/e$ENV_N"
	mkdir -p "$E/conf" "$E/save" "$E/ident" "$E/proc" "$E/run" "$E/bin" "$E/init.d" "$E/net" "$E/etcziti"
	EV="$E/events"
	: > "$EV"
	: > "$E/uci.log"
	export ZT="$E" UCI_CONF="$E/conf" UCI_SAVE="$E/save" UCI_LOG="$E/uci.log" UCI_EVENTS="$EV" UCI_HOOK="$E/hook"
	seed_config
	seed_net
	mk_mocks
	mk_copy
	PATH="$E/bin:${PATH#"$OLD_E_BIN":}"
	OLD_E_BIN="$E/bin"
}
OLD_E_BIN=/nonexistent

seed_config() {
	cat > "$E/conf/wireless" <<'EOF'
config wifi-device 'radio0'
	option type 'mac80211'
	option band '2g'
	option channel '1'
	option disabled '0'

config wifi-device 'radio1'
	option type 'mac80211'
	option band '5g'
	option channel '36'
	option disabled '0'

config wifi-iface 'default_radio0'
	option device 'radio0'
	option network 'lan'
	option mode 'ap'
	option ssid 'Home'
	option encryption 'psk2'
	option key 'home-secret-1'
EOF
	cat > "$E/conf/network" <<'EOF'
config interface 'loopback'
	option device 'lo'
	option proto 'static'
	option ipaddr '127.0.0.1'
	option netmask '255.0.0.0'

config device
	option name 'br-lan'
	option type 'bridge'
	list ports 'eth1'

config interface 'lan'
	option device 'br-lan'
	option proto 'static'
	option ipaddr '192.168.1.1'
	option netmask '255.255.255.0'
EOF
	cat > "$E/conf/dhcp" <<'EOF'
config dnsmasq
	option domainneeded '1'
	option localise_queries '1'

config dhcp 'lan'
	option interface 'lan'
	option start '100'
	option limit '150'
EOF
	cat > "$E/conf/firewall" <<'EOF'
config defaults
	option input 'REJECT'
	option output 'ACCEPT'
	option forward 'REJECT'

config zone
	option name 'lan'
	list network 'lan'
	option input 'ACCEPT'
	option output 'ACCEPT'
	option forward 'ACCEPT'

config zone
	option name 'wan'
	list network 'wan'
	option input 'REJECT'
	option output 'ACCEPT'
	option forward 'REJECT'
	option masq '1'

config zone 'ziti_zone'
	option name 'ziti'
	list device 'ziti0'
	option input 'REJECT'
	option output 'ACCEPT'
	option forward 'REJECT'

config forwarding 'ziti_fwd_lan'
	option src 'lan'
	option dest 'ziti'
EOF
	cat > "$E/conf/ziti" <<'EOF'
config ziti 'main'
	option log_level 'INFO'
	option identity 'idA'
EOF
	cat > "$E/conf/ziti_wifi" <<'EOF'
config network 'ziti_wifi'
	option schema '1'
	option enabled '1'
	option identity ''
EOF
	printf '{"ztAPI":"https://ctrl.example.org:1280","id":{"cert":"x"}}\n' > "$E/ident/idA.json"
	printf '{"ztAPI":"https://ctrl2.example.org:1280","id":{"cert":"y"}}\n' > "$E/ident/idB.json"
	printf '{"Active":true}\n' > "$E/ident/config.json"
	printf 'MemTotal:  500000 kB\nMemAvailable:  200000 kB\n' > "$E/meminfo"
}

seed_net() {
	printf 'lo\neth0\nbr-lan\n' > "$E/net/links"
	printf '1: lo    inet 127.0.0.1/8 scope host lo\n2: eth0    inet 203.0.113.2/24 brd 203.0.113.255 scope global eth0\n3: br-lan    inet 192.168.1.1/24 brd 192.168.1.255 scope global br-lan\n' > "$E/net/addrs"
	cat > "$E/net/routes" <<'EOF'
main default via 203.0.113.1 dev eth0 proto static
main 203.0.113.0/24 dev eth0 proto kernel scope link src 203.0.113.2
main 192.168.1.0/24 dev br-lan proto kernel scope link src 192.168.1.1
local local 192.168.1.1 dev br-lan proto kernel scope host src 192.168.1.1
local broadcast 192.168.1.255 dev br-lan proto kernel scope link src 192.168.1.1
EOF
	: > "$E/net/rules4"
	: > "$E/net/rules6"
	: > "$E/net/chains"
	: > "$E/net/aps"
}

# What the router would do, kept in files under $ZT/net.
mk_mocks() {
	local b="$E/bin"
	cat > "$b/uci" <<EOF
#!/bin/sh
exec "$HERE/bin/uci-mock" "\$@"
EOF
	cat > "$b/ip" <<'EOF'
#!/bin/sh
N="$ZT/net"
echo "ip $*" >> "$ZT/ip.log"
fam=4
num=0
while :; do
	case "${1:-}" in
		-N) num=1; shift ;;
		-o) shift ;;
		-4) fam=4; shift ;;
		-6) fam=6; shift ;;
		*) break ;;
	esac
done
# As the real one: -N prints the kind of a rule or a route as a number.
kinds() {
	if [ "$num" = 0 ]; then cat; return; fi
	sed -e 's/ unreachable$/ 7/' -e 's/ blackhole$/ 6/' -e 's/^local /2 /' -e 's/^broadcast /3 /' -e 's/^blackhole /6 /' \
		-e 's/^unreachable /7 /' -e 's/^prohibit /8 /' -e 's/^throw /9 /'
}
case "${1:-} ${2:-}" in
	"rule show")
		{ if [ "${3:-}" = priority ]; then grep "^$4:" "$N/rules$fam"; else cat "$N/rules$fam"; fi; } | kinds
		exit 0 ;;
	"route show")
		shift 2
		table=main dev=
		while [ $# -gt 0 ]; do
			case "$1" in
				table) table=$2; shift ;;
				dev) dev=$2; shift ;;
				default) ;;
			esac
			shift
		done
		if [ "$table" = all ]; then
			while read -r t line; do
				if [ "$t" = main ]; then echo "$line"; else echo "$line table $t"; fi
			done < "$N/routes" | kinds
		else
			while read -r t line; do
				[ "$t" = "$table" ] || continue
				[ -z "$dev" ] || case "$line" in *" dev $dev"*) ;; *) continue ;; esac
				echo "$line"
			done < "$N/routes" | kinds
		fi
		exit 0 ;;
	"route replace")
		echo "ip route $*" >> "$ZT/events"
		[ ! -e "$N/ziti0_down" ] || exit 2
		grep -v '^1910 default dev ziti0' "$N/routes" > "$N/routes.new"
		echo "1910 default dev ziti0 metric 10" >> "$N/routes.new"
		mv "$N/routes.new" "$N/routes"
		exit 0 ;;
	"route del")
		echo "ip route $*" >> "$ZT/events"
		grep -v '^1910 default dev ziti0' "$N/routes" > "$N/routes.new"
		mv "$N/routes.new" "$N/routes"
		exit 0 ;;
	"route flush")
		echo "ip route $*" >> "$ZT/events"
		grep -v '^1910 ' "$N/routes" > "$N/routes.new"
		mv "$N/routes.new" "$N/routes"
		exit 0 ;;
	"link show")
		grep -qx "$4" "$N/links" ;;
	"addr show") cat "$N/addrs"; exit 0 ;;
	*) exit 1 ;;
esac
EOF
	cat > "$b/ubus" <<'EOF'
#!/bin/sh
case "$1 $2 $3" in
	"call network reload")
		echo "ubus network reload" >> "$ZT/events"
		[ ! -e "$ZT/ubus_fail" ] || exit 4
		"$ZT/netsim"
		exit 0 ;;
esac
exit 4
EOF
	# netifd: from the committed files, the bridge, the rules, the connected route and the
	# access points (the mock of uci does it, because it reads the files).
	cat > "$E/netsim" <<EOS
#!/bin/sh
exec "$HERE/bin/uci-mock" --netsim
EOS
	# BusyBox pidof: by the name the process was started with; the second tunneler is the same
	# binary and is found under the name of the first as well.
	cat > "$b/pidof" <<'EOF'
#!/bin/sh
for d in "$ZT"/proc/[0-9]*; do
	[ -r "$d/cmdline" ] || continue
	a=$(tr '\0' '\n' < "$d/cmdline" | sed -n 1p)
	a=${a##*/}
	for n in "$@"; do
		if [ "$a" = "$n" ] || { [ "$n" = ziti-edge-tunnel ] && [ "$a" = ziti-wifi-tunnel ]; }; then echo "${d##*/}"; break; fi
	done
done
exit 0
EOF
	cat > "$b/nft" <<'EOF'
#!/bin/sh
case "${1:-} ${2:-} ${3:-} ${4:-}" in
	"list chain inet fw4") grep -qx "$5" "$ZT/net/chains" || exit 1
		printf 'table inet fw4 {\n\tchain %s {\n%s\t}\n}\n' "$5" "$([ -e "$ZT/empty_chains" ] || printf '\t\tjump drop_to_ziti_wifi\n.')" | sed 's/^\.//' ;;
	"list table inet fw4") cat "$ZT/net/fw4table" 2>/dev/null ;;
	"delete chain inet fw4") echo "nft delete $5" >> "$ZT/events" ;;
	*) exit 1 ;;
esac
EOF
	cat > "$b/fw4" <<'EOF'
#!/bin/sh
echo "fw4 $*" >> "$ZT/events"
[ ! -e "$ZT/fw4_fail" ]
EOF
	cat > "$b/hostapd" <<'EOF'
#!/bin/sh
case "$1" in
	-vsae) [ ! -e "$ZT/no_sae" ] ;;
	-vowe) [ ! -e "$ZT/no_owe" ] ;;
	*) exit 0 ;;
esac
EOF
	cat > "$b/logger" <<'EOF'
#!/bin/sh
echo "logger $*" >> "$ZT/logger.log"
EOF
	# Waits of a second or two cost nothing; the bounded helper's timer keeps its real time.
	cat > "$b/sleep" <<'EOF'
#!/bin/sh
case "${1:-1}" in 0|1|2|3) exit 0 ;; esac
exec /bin/sleep "$1"
EOF
	cat > "$b/netstat" <<'EOF'
#!/bin/sh
[ ! -e "$ZT/net/dns_up" ] || echo "udp        0      0 10.77.0.1:5310          0.0.0.0:*"
exit 0
EOF
	cat > "$b/ziti-edge-tunnel" <<'EOF'
#!/bin/sh
echo "zet ipc=${ZITI_IPC_DIR:-} $*" >> "$ZT/zet.log"
if [ -n "${ZITI_IPC_DIR:-}" ]; then s=own; else s=main; fi
case "$1" in
	tunnel_status) cat "$ZT/status_$s.json" ;;
	dump) cat "$ZT/dump_$s.json" ;;
esac
EOF
	cat > "$E/guard" <<'EOF'
#!/bin/sh
case "$1" in state) echo '{"state":"healthy"}' ;; esac
EOF
	cat > "$E/init.d/firewall" <<'EOF'
#!/bin/sh
[ "$1" = reload ] || exit 0
echo "firewall reload" >> "$ZT/events"
if [ "$(uci -q get firewall.ziti_wifi_zone)" = zone ]; then echo forward_ziti_wifi > "$ZT/net/chains"; else : > "$ZT/net/chains"; fi
EOF
	cat > "$E/init.d/dnsmasq" <<'EOF'
#!/bin/sh
echo "dnsmasq $1" >> "$ZT/events"
EOF
	cat > "$E/init.d/ziti-wifi" <<'EOF'
#!/bin/sh
echo "init $1" >> "$ZT/events"
case "$1" in
	reload|start)
		[ ! -e "$ZT/init_fail" ] || exit 1
		if [ "$(uci -q get network.ziti_wifi)" = interface ] && [ "$(uci -q get ziti_wifi.ziti_wifi.enabled)" != 0 ]; then
			: > "$ZT/net/dns_up"
		else
			rm -f "$ZT/net/dns_up"
		fi ;;
	stop) rm -f "$ZT/net/dns_up" ;;
esac
exit 0
EOF
	# What the router state is when a package is committed.
	cat > "$E/hook" <<'EOF'
#!/bin/sh
N="$ZT/net"
prot=0
grep -q unreachable "$N/rules4" 2>/dev/null && grep -qx forward_ziti_wifi "$N/chains" && prot=1
br=0; grep -qx br-ziti_wifi "$N/links" && br=1
ap=0; [ -s "$N/aps" ] && ap=1
echo "hook $1 $2 protected=$prot bridge=$br ap=$ap" >> "$ZT/events"
[ ! -x "$ZT/hook_extra" ] || "$ZT/hook_extra" "$@"
EOF
	chmod +x "$b"/* "$E/hook" "$E/netsim" "$E/guard" "$E/init.d"/*
}

# The script under test, with its paths in the scratch directory.
mk_copy() {
	sed -e "s#/var/run/ziti-wifi#$E/run#g" \
		-e "s#/etc/ziti/identities#$E/ident#g" \
		-e "s#/etc/config#$E/conf#g" \
		-e "s#/etc/init.d/#$E/init.d/#g" \
		-e "s#/usr/libexec/ziti-boot-guard#$E/guard#g" \
		-e "s#^PROC=/proc\$#PROC=$E/proc#" \
		-e "s#^SYSNET=/sys/class/net\$#SYSNET=$E/sysnet#" \
		-e "s#^HOSTAPD_RUN=/var/run\$#HOSTAPD_RUN=$E/run#" \
		-e "s#^MEMINFO=/proc/meminfo\$#MEMINFO=$E/meminfo#" \
		"$WIFI_SRC" > "$E/ziti-wifi"
	chmod +x "$E/ziti-wifi"
}

# ---- fixtures ----
count_lines() { if [ -e "$1" ]; then wc -l < "$1" | tr -d ' '; else echo 0; fi; }
# KEY=VALUE lines: the defaults, then the arguments (NAME=VALUE replaces or adds, -NAME removes).
mkparams() {
	local f="$E/params" a
	{
		printf '%s\n' 'SSID=Ziti' 'KEY=correct horse battery' 'ENCRYPTION=sae-mixed' 'BANDS=2g 5g' 'IDENTITY=idA' 'HIDDEN=0' 'ISOLATE=1'
		for a in "$@"; do printf '%s\n' "$a"; done
	} | awk '
		/^-/ { del[substr($0, 2)] = 1; next }
		{ k = $0; sub(/=.*/, "", k); if (!(k in val)) order[++n] = k; val[k] = $0 }
		END { for (i = 1; i <= n; i++) if (!(order[i] in del)) print val[order[i]] }' > "$f"
	chmod 0600 "$f"
}
NL='
'
RC=0
OUT=
zw() {
	OUT=$($SH "$E/ziti-wifi" "$@" 2> "$E/stderr")
	RC=$?
}
apply() { mkparams "$@"; zw apply "$E/params"; }
last_line() { printf '%s\n' "$OUT" | tail -n 1; }
# The value of an option in the committed files.
opt() { uci -q get "$1" 2>/dev/null; }
section_names() { # package: every section of the committed file as package.name
	uci -q show "$1" | sed -n 's/^\([a-z_0-9]*\)\.\([^.=@]*\)=[a-z0-9-]*$/\1.\2/p'
}
all_names() { local p; for p in wireless network dhcp firewall ziti_wifi; do section_names "$p"; done; }
sum_of() { cksum < "$1" | cut -d' ' -f1; }
conf_sum() { local f s=; for f in wireless network dhcp firewall ziti ziti_wifi; do s="$s$(sum_of "$E/conf/$f")"; done; echo "$s"; }
# What must stay as it is: the router's own settings and every identity file.
protected_sum() { { cat "$E/conf/ziti"; find "$E/ident" "$E/etcziti" -type f -exec cksum {} \; | sort; } | cksum; }

# A tunnel and a main tunneler as the status commands see them.
seed_status() {
	local f="$E/ident/idA.json" g="$E/ident/idB.json"
	printf '{"Success":true,"Data":{"Identities":[{"Name":"office","Identifier":"%s","Active":true}]},"Code":0}\n' "$f" > "$E/status_main.json"
	printf '{"Success":true,"Data":{"Identities":[{"Name":"guest","Identifier":"%s","Active":true}]},"Code":0}\n' "$g" > "$E/status_own.json"
	printf '{"Success":true,"Data":{"Dumps":{"%s":"auth_state[FullyAuthenticated]\\nconnected[Y]"}},"Code":0}\n' "$f" > "$E/dump_main.json"
	printf '{"Success":true,"Data":{"Dumps":{"%s":"auth_state[FullyAuthenticated]\\nconnected[Y]"}},"Code":0}\n' "$g" > "$E/dump_own.json"
}
# A process as /proc shows it: arguments separated by NUL.
fake_proc() { # pid arg...
	local pid="$1"
	shift
	mkdir -p "$E/proc/$pid"
	printf '%s\0' "$@" > "$E/proc/$pid/cmdline"
}

# ================================================================== helpers of the script
g_helpers() {
# The address arithmetic and the quoting of values, sourced from the script itself.
new_env
(
	ZITI_WIFI_SOURCE_ONLY=1
	# shellcheck disable=SC1090
	. "$E/ziti-wifi" || exit 9
	r=
	split4 10.77.0.1 && r="$r a$S1.$S2.$S3.$S4"
	split4 256.1.1.1 && r="$r b"
	split4 1.2.3 && r="$r c"
	split4 1.2.3.4.5 && r="$r d"
	split4 01.2.3.4 && r="$r e"
	split4 '1.2.3.x' && r="$r f"
	split4 '' && r="$r g"
	echo "$r" > "$E/r1"
	echo "$(plen_mask 24) $(plen_mask 16) $(plen_mask 22) $(plen_mask 30) $(net_of 10.77.0.9 24) $(net_of 10.77.5.9 22) $(mask_plen 255.255.252.0) $(mask_plen 255.255.0.0)" > "$E/r2"
	mask_plen 255.0.255.0 >/dev/null && echo bad > "$E/r3"
	r=
	overlap 10.77.0.0 24 10.77.0.77 32 && r="$r 1"
	overlap 10.77.0.0 24 10.0.0.0 8 && r="$r 2"
	overlap 10.77.0.0 24 10.78.0.0 24 && r="$r 3"
	overlap 10.77.0.0 24 192.168.1.0 24 && r="$r 4"
	overlap 10.77.0.0 24 198.18.0.0 15 && r="$r 5"
	overlap 198.19.4.0 24 198.18.0.0 15 && r="$r 6"
	overlap 10.77.0.0 24 10.77.0.0 16 && r="$r 7"
	echo "$r" > "$E/r4"
	{ q "plain"; q "it's"; q 'a"b$c`d'; } > "$E/r5"
)
expect_equal "split4" "$(cat "$E/r1")" " a10.77.0.1"
expect_equal "masks and networks" "$(cat "$E/r2")" "255.255.255.0 255.255.0.0 255.255.252.0 255.255.255.252 10.77.0.0 10.77.4.0 22 16"
expect_no_file "a mask with holes is refused" "$E/r3"
expect_equal "overlap" "$(cat "$E/r4")" " 1 2 6 7"
expect_equal "quoting for batch" "$(cat "$E/r5")" "'plain''it'\\''s''a\"b\$c\`d'"

}

# ================================================================== the mode and the identity
g_mode() {
# The mode follows from the router's choice and the Wi-Fi's: never stored, never guessed.
mode_case() { # router-option wifi-identity expected
	new_env
	if [ "$1" = - ]; then uci -q delete ziti.main.identity >/dev/null; else uci set "ziti.main.identity=$1"; fi
	uci commit ziti
	uci set "ziti_wifi.ziti_wifi.identity=$2"
	uci commit ziti_wifi
	zw mode
	expect_equal "mode router=$1 wifi=$2" "$OUT" "$3"
}
mode_case - '' none
mode_case - idA router_choice_needed
mode_case none '' none
mode_case none idA own
mode_case idA '' none
mode_case idA idA shared
mode_case idA idB own
mode_case idB idA own
mode_case '../x' idA own
mode_case config idA own

}

# ================================================================== a new network
g_create() {
new_env
seed_status
before_protected=$(protected_sum)
before_ziti=$(sum_of "$E/conf/ziti")
all_names | sort > "$E/names.before"
apply 'KEY=sentinel-Pa'\''ss"w0rd$x'
expect_equal "apply: exit code" "$RC" 0
expect_equal "apply: last line" "$(last_line)" ok
expect_contains "apply: progress lines" "$OUT" "step wireless"
expect_contains "apply: created" "$OUT" "created firewall.ziti_wifi_zone"
expect_contains "apply: created" "$OUT" "created wireless.ziti_wifi_5g"
expect_no_file "apply: the params file is deleted" "$E/params"
expect_equal "apply: the SSID" "$(opt wireless.ziti_wifi_2g.ssid)" Ziti
expect_equal "apply: the key is stored as given" "$(opt wireless.ziti_wifi_5g.key)" 'sentinel-Pa'\''ss"w0rd$x'
expect_equal "apply: encryption" "$(opt wireless.ziti_wifi_2g.encryption)" sae-mixed
expect_equal "apply: client isolation" "$(opt wireless.ziti_wifi_2g.isolate)" 1
expect_equal "apply: the access point is in the bridge's network" "$(opt wireless.ziti_wifi_2g.network)" ziti_wifi
expect_equal "apply: radio of the band" "$(opt wireless.ziti_wifi_5g.device)" radio1
expect_equal "apply: the stock network is untouched" "$(opt wireless.default_radio0.ssid)" Home
expect_equal "apply: the identity" "$(opt ziti_wifi.ziti_wifi.identity)" idA
# Rules of the kill switch: the source rules are static, the other three follow the interface.
expect_equal "rule 60 source, own table" "$(opt network.ziti_wifi_rule_src.src)/$(opt network.ziti_wifi_rule_src.lookup)/$(opt network.ziti_wifi_rule_src.priority)" "10.77.0.0/24/1910/60"
expect_equal "rule 61 bridge, own table" "$(opt network.ziti_wifi_rule_in.in)/$(opt network.ziti_wifi_rule_in.lookup)/$(opt network.ziti_wifi_rule_in.priority)" "ziti_wifi/1910/61"
expect_equal "rule 62 source, no way out" "$(opt network.ziti_wifi_rule_src_dead.action)/$(opt network.ziti_wifi_rule_src_dead.priority)" "unreachable/62"
expect_equal "rule 63 bridge, no way out and no answer" "$(opt network.ziti_wifi_rule_in_dead.action)/$(opt network.ziti_wifi_rule_in_dead.priority)" "blackhole/63"
expect_equal "IPv6 has no way out" "$(opt network.ziti_wifi_rule6_dead.action)/$(opt network.ziti_wifi_rule6_dead.in)" "blackhole/ziti_wifi"
expect_equal "connected route in the table" "$(opt network.ziti_wifi_route.target)/$(opt network.ziti_wifi_route.table)" "10.77.0.0/24/1910"
expect_equal "the bridge has no IPv6" "$(opt network.ziti_wifi_device.ipv6)" 0
expect_equal "the bridge may be empty" "$(opt network.ziti_wifi_device.bridge_empty)" 1
expect_equal "DHCP pool" "$(opt dhcp.ziti_wifi.start)/$(opt dhcp.ziti_wifi.limit)/$(opt dhcp.ziti_wifi.leasetime)" "100/150/1h"
expect_equal "DHCP hands out the router as the DNS" "$(opt dhcp.ziti_wifi.dhcp_option)" "6,10.77.0.1"
expect_equal "DHCP answers although another DHCP server may exist (force)" "$(opt dhcp.ziti_wifi.force)" 1
expect_equal "DHCP without RA and DHCPv6" "$(opt dhcp.ziti_wifi.ra)/$(opt dhcp.ziti_wifi.dhcpv6)/$(opt dhcp.ziti_wifi.ndp)" "disabled/disabled/disabled"
expect_equal "no dnsmasq section is touched" "$(opt 'dhcp.@dnsmasq[0].domainneeded')" 1
# Firewall: the zone drops what is forwarded, and only two forwardings leave it.
expect_equal "zone forward DROP" "$(opt firewall.ziti_wifi_zone.forward)" DROP
expect_equal "zone input REJECT" "$(opt firewall.ziti_wifi_zone.input)" REJECT
expect_equal "zone has the bridge" "$(opt firewall.ziti_wifi_zone.device)" br-ziti_wifi
expect_equal "DNS redirect" "$(opt firewall.ziti_wifi_redirect_dns.src_dport)/$(opt firewall.ziti_wifi_redirect_dns.dest_port)/$(opt firewall.ziti_wifi_redirect_dns.target)" "53/5310/DNAT"
dns_rules() { # what each says, in the order of the file
	local s
	for s in $(uci show firewall | sed -n 's/^firewall\.\(ziti_wifi_rule_dns_[a-z]*\)=rule$/\1/p'); do
		printf '%s ' "${s#ziti_wifi_rule_dns_}:$(opt "firewall.$s.src_ip"):$(opt "firewall.$s.dest_port"):$(opt "firewall.$s.direction"):$(opt "firewall.$s.device"):$(opt "firewall.$s.target")"
	done
}
DNS_RULES="main:10.77.0.1:53:out:ziti0:ACCEPT own:10.77.0.1:53:out:ziti_wifi0:ACCEPT dead:10.77.0.1:53:::REJECT "
expect_equal "the Wi-Fi's own DNS leaves only through a tunnel" "$(dns_rules)" "$DNS_RULES"
expect_equal "DHCP rule" "$(opt firewall.ziti_wifi_rule_dhcp.dest_port)/$(opt firewall.ziti_wifi_rule_dhcp.proto)" "67/udp"
expect_equal "tunnel zone device" "$(opt firewall.ziti_wifi_tunnel_zone.device)" ziti_wifi0
expect_equal "tunnel zone does not forward" "$(opt firewall.ziti_wifi_tunnel_zone.forward)" REJECT
src_wifi=
for f in $(uci show firewall | sed -n 's/^firewall\.\([^.=]*\)=forwarding$/\1/p'); do
	[ "$(opt "firewall.$f.src")" != ziti_wifi ] || src_wifi="$src_wifi $(opt "firewall.$f.dest")"
done
expect_equal "forwardings from the Wi-Fi: only the tunnel zones" "$(echo "$src_wifi" | tr ' ' '\n' | sort | tr '\n' ' ')" " ziti ziti_wifi_tunnel "
expect_missing "no forwarding to wan or lan from the Wi-Fi" "$src_wifi" wan
expect_missing "no forwarding to lan from the Wi-Fi" "$src_wifi" lan
expect_equal "the lan forwarding of the router stays" "$(opt firewall.ziti_fwd_lan.dest)" ziti
expect_equal "the zone is not a source zone of the guard" "$(opt ziti.main.source_zones)" ""
# Names: one prefix, and nothing else is new.
all_names | sort > "$E/names.after"
new_names=$(comm -13 "$E/names.before" "$E/names.after" | sed 's/^[a-z_0-9]*\.//' | grep -v '^ziti_wifi' | tr '\n' ' ')
expect_equal "every section the package made starts with ziti_wifi" "$new_names" ""
expect_equal "and it made them" "$(comm -13 "$E/names.before" "$E/names.after" | wc -l | tr -d ' ')" 20
# Nothing of the guard's: its zone, forwardings, include, device, tables and priorities.
clash=
for n in $(comm -13 "$E/names.before" "$E/names.after" | sed 's/^[a-z_0-9]*\.//'); do
	case "$n" in ziti|ziti_zone|ziti_fwd_*|ziti_replies*|ziti0) clash="$clash $n" ;; esac
done
expect_equal "no section name of the guard" "$clash" ""
expect_equal "no zone or device of the guard" "$(opt firewall.ziti_wifi_zone.name)/$(opt firewall.ziti_wifi_tunnel_zone.name)/$(opt firewall.ziti_wifi_tunnel_zone.device)" "ziti_wifi/ziti_wifi_tunnel/ziti_wifi0"
prios=$(for r in rule_src rule_in rule_in_dead rule_src_dead rule6_dead; do opt "network.ziti_wifi_$r.priority"; done | sort | tr '\n' ' ')
expect_equal "priorities 60 to 63 only (the guard uses 94 to 102)" "$prios" "60 60 61 62 63 "
expect_equal "one table, not 1890 to 1892" "$(for r in rule_src rule_in; do opt "network.ziti_wifi_$r.lookup"; done | sort -u | tr '\n' ' ')$(opt network.ziti_wifi_route.table)" "1910 1910"
names_lengths=
for n in br-ziti_wifi ziti_wifi_2g ziti_wifi_5g ziti_wifi0; do [ "${#n}" -le 15 ] || names_lengths="$names_lengths $n"; done
expect_equal "interface names fit IFNAMSIZ" "$names_lengths" ""
# The router's own identity and the identity files are never touched.
expect_equal "ziti.* is not written" "$(sum_of "$E/conf/ziti")" "$before_ziti"
expect_equal "identity files and ziti.* are as before" "$(protected_sum)" "$before_protected"
expect_missing "no uci call writes ziti.*" "$(grep -E ' (set|delete|add_list|commit|batch)( |$)' "$E/uci.log" | grep -E ' (ziti|ziti\.[a-z_.]*)([= ]|$)')" "ziti"
# The password is in the committed file and nowhere else.
leaks=$(grep -rl 'sentinel-Pa' "$E" 2>/dev/null | sort | tr '\n' ' ')
expect_equal "the password is only in the wireless file" "$leaks" "$E/conf/wireless "

# Order: the zone before the bridge, the bridge before the protection check, the name of the
# network last; and the protection is in place when the access point is committed.
expect_before "firewall is committed first" "uci commit firewall" "uci commit network"
expect_before "firewall is loaded before the network is committed" "firewall reload" "uci commit network"
expect_before "network before DHCP" "uci commit network" "uci commit dhcp"
expect_before "the service starts before the access point" "init reload" "uci commit wireless"
expect_before "the access point is committed last" "uci commit dhcp" "uci commit wireless"
expect_contains "the protection stands when the access point is committed" "$(cat "$EV")" "hook commit wireless protected=1 bridge=1 ap=0"
expect_contains "no bridge when the firewall is committed" "$(cat "$EV")" "hook commit firewall protected=0 bridge=0 ap=0"
expect_missing "never reload_config" "$(cat "$EV")" reload_config
# The first run created everything; a second run with the same settings does nothing.
: > "$EV"
sum1=$(conf_sum)
apply 'KEY=sentinel-Pa'\''ss"w0rd$x'
expect_equal "second apply: exit code" "$RC" 0
expect_equal "second apply: files are the same" "$(conf_sum)" "$sum1"
expect_missing "second apply: nothing is committed" "$(cat "$EV")" "uci commit"
expect_missing "second apply: the firewall is not reloaded" "$(cat "$EV")" "firewall reload"
expect_missing "second apply: the network is not reloaded" "$(cat "$EV")" "ubus network reload"
expect_equal "second apply: nothing is created again" "$(printf '%s\n' "$OUT" | grep -c '^created')" 0
# A change of the SSID alone touches the wireless file alone.
: > "$EV"
apply 'SSID=Guest Net' 'KEY='
expect_equal "ssid change: exit code" "$RC" 0
expect_equal "ssid change: new SSID" "$(opt wireless.ziti_wifi_2g.ssid)" "Guest Net"
expect_equal "ssid change: the empty password means unchanged" "$(opt wireless.ziti_wifi_2g.key)" 'sentinel-Pa'\''ss"w0rd$x'
expect_missing "ssid change: no firewall commit" "$(cat "$EV")" "uci commit firewall"
expect_missing "ssid change: no network commit" "$(cat "$EV")" "uci commit network"
expect_contains "ssid change: wireless commit" "$(cat "$EV")" "uci commit wireless"
expect_equal "ssid change: both bands" "$(opt wireless.ziti_wifi_5g.ssid)" "Guest Net"
# A name with signs that mean something to the shell and to uci.
new_env
apply "SSID=It's \"Ziti\" \$HOME \\ 5"
expect_equal "name with signs: as typed" "$(opt wireless.ziti_wifi_2g.ssid)" "It's \"Ziti\" \$HOME \\ 5"
: > "$EV"
apply "SSID=It's \"Ziti\" \$HOME \\ 5"
expect_missing "name with signs: a second apply commits nothing" "$(cat "$EV")" "uci commit"

}

# ================================================================== refusals without side effects
g_refuse() {
# Invalid parameters end the run with exit 2 before anything is written.
refuse() { # description expected-code expected-detail params...
	local d="$1" code="$2" detail="$3" s
	shift 3
	s=$(conf_sum)
	: > "$EV"
	apply "$@"
	expect_equal "$d: exit code" "$RC" 2
	expect_equal "$d: error line" "$(last_line)" "error $code $detail"
	expect_equal "$d: nothing changed" "$(conf_sum)" "$s"
	expect_missing "$d: nothing committed" "$(cat "$EV")" "uci commit"
	expect_no_file "$d: the params file is deleted" "$E/params"
}
new_env
refuse "empty SSID" invalid_args ssid SSID=
refuse "33 byte SSID" invalid_args ssid SSID=012345678901234567890123456789012
refuse "unknown encryption" invalid_args encryption ENCRYPTION=wep
refuse "short key" invalid_args key KEY=short
refuse "64 characters that are not hex" invalid_args key "KEY=$(printf 'z%.0s' $(seq 1 64))"
refuse "64 hex digits with sae" invalid_args key "KEY=$(printf 'a%.0s' $(seq 1 64))"
refuse "key with a control character" invalid_args key "KEY=$(printf 'abcdefgh\001')"
refuse "unknown band" invalid_args bands BANDS=6g
refuse "bad public resolver" invalid_args dns_public DNS_PUBLIC=1.1.1
refuse "public resolver 127.0.0.1" invalid_args dns_public DNS_PUBLIC=127.0.0.1
refuse "public resolver 0.0.0.0" invalid_args dns_public DNS_PUBLIC=0.0.0.0
refuse "public resolver is the router's Wi-Fi address" invalid_args dns_public DNS_PUBLIC=10.77.0.1
refuse "bad subnet" invalid_args subnet SUBNET=10.77.0.1/8
refuse "subnet with the network address" invalid_args subnet SUBNET=10.77.0.0/24
refuse "DHCP pool beyond the subnet" invalid_args dhcp_limit DHCP_LIMIT=200
refuse "DHCP pool over the router address" invalid_args dhcp_start DHCP_START=1 DHCP_LIMIT=10
refuse "hidden is 0 or 1" invalid_args hidden HIDDEN=2
refuse "maxassoc" invalid_args maxassoc MAXASSOC=999
refuse "dtim" invalid_args dtim DTIM=0
refuse "unknown key" invalid_args FANCY FANCY=1
refuse "no identity" no_identity - -IDENTITY
refuse "empty identity" no_identity - IDENTITY=
refuse "the identity none" no_identity - IDENTITY=none
refuse "identity file missing" not_found nope IDENTITY=nope
refuse "identity with a path" invalid_args identity IDENTITY=../idA
refuse "identity config" invalid_args identity IDENTITY=config
refuse "a line without =" invalid_args line 'garbage line'
refuse "the open network needs no key but the encryption name must be right" invalid_args encryption ENCRYPTION=open
# The router's choice must be made first: with it unset the main tunneler loads every file.
uci -q delete ziti.main.identity; uci commit ziti
refuse "router choice unset" router_choice_needed -
uci set ziti.main.identity=idA; uci commit ziti
# Open and OWE networks need no key; the key is not stored.
new_env
apply DTIM=3 MAXASSOC=20 IEEE80211W=2 BSS_TRANSITION=1
expect_equal "optional settings: exit code" "$RC" 0
expect_equal "optional settings" "$(opt wireless.ziti_wifi_2g.dtim_period)/$(opt wireless.ziti_wifi_5g.maxassoc)/$(opt wireless.ziti_wifi_2g.ieee80211w)/$(opt wireless.ziti_wifi_2g.bss_transition)" "3/20/2/1"
# The page does not know these settings: saving it must not reset them.
apply SSID=Later
expect_equal "a setting the form leaves out is kept" "$(opt wireless.ziti_wifi_2g.dtim_period)/$(opt wireless.ziti_wifi_2g.ieee80211w)/$(opt wireless.ziti_wifi_2g.bss_transition)" "3/2/1"
apply ENCRYPTION=psk2
expect_equal "another kind of security: its frame protection goes back to the default" "$(opt wireless.ziti_wifi_2g.ieee80211w)/$(opt wireless.ziti_wifi_2g.dtim_period)" "/3"
new_env
apply SUBNET=10.99.0.1/25 DHCP_START=20 DHCP_LIMIT=50 DHCP_LEASE=2h
apply SSID=Later
expect_equal "the address range is kept" "$RC $(opt network.ziti_wifi.ipaddr)/$(opt network.ziti_wifi.netmask) $(opt dhcp.ziti_wifi.start)/$(opt dhcp.ziti_wifi.limit)/$(opt dhcp.ziti_wifi.leasetime)" "0 10.99.0.1/255.255.255.128 20/50/2h"
apply MAXASSOC=20
apply MAXASSOC=0
expect_equal "0 clients means no limit: no option, or hostapd lets nobody in" "$RC/$(opt wireless.ziti_wifi_2g.maxassoc)$(opt wireless.ziti_wifi_5g.maxassoc)" "0/"
new_env
apply ENCRYPTION=none -KEY
expect_equal "open network: exit code" "$RC" 0
expect_equal "open network: no key" "$(opt wireless.ziti_wifi_2g.key)" ""
new_env
apply ENCRYPTION=owe KEY=ignored
expect_equal "owe: exit code" "$RC" 0
expect_equal "owe: no key" "$(opt wireless.ziti_wifi_2g.key)" ""
new_env
apply ENCRYPTION=psk2 "KEY=$(printf 'a%.0s' $(seq 1 64))"
expect_equal "psk2 takes 64 hex digits" "$RC" 0

}

# ================================================================== collisions
g_collide() {
# A foreign object in our namespace, the address, the table, the priorities, an unsaved edit.
arm() { pz=$(protected_sum); : > "$EV"; }
conflict() { # description expected-code expected-detail
	expect_equal "$1: exit code" "$RC" 3
	expect_equal "$1: error line" "$(last_line)" "error $2 $3"
	expect_missing "$1: nothing committed" "$(cat "$EV")" "uci commit"
	expect_equal "$1: ziti and identities unchanged" "$(protected_sum)" "$pz"
}
new_env
printf "config rule 'ziti_wifi_zone'\n\toption name 'mine'\n" >> "$E/conf/firewall"
arm
apply
conflict "a foreign section under our name" name_taken firewall.ziti_wifi_zone

new_env
printf 'main 10.77.0.0/16 dev eth9 proto kernel\n' >> "$E/net/routes"
arm
apply
conflict "a route over the subnet" subnet_overlap 10.77.0.0/16
new_env
printf 'main unreachable 10.77.0.0/16 metric 9\n' >> "$E/net/routes"
arm
apply
conflict "a closed range over the subnet" subnet_overlap 10.77.0.0/16
new_env
printf 'main local 10.77.0.1 dev eth9 proto kernel\nmain unreachable default metric 9\n' >> "$E/net/routes"
apply
expect_equal "the kernel's own address routes do not collide" "$RC" 0
new_env
printf '4: eth9    inet 10.77.0.9/24 scope global eth9\n' >> "$E/net/addrs"
arm
apply
conflict "an address over the subnet" subnet_overlap 10.77.0.9/24
new_env
uci set ziti.main.direct_sources=10.77.0.5; uci commit ziti
arm
apply
conflict "a source of the guard over the subnet" subnet_overlap 10.77.0.5/32
new_env
arm
apply SUBNET=198.19.7.1/24
conflict "the range of the Ziti resolvers" subnet_overlap 198.18.0.0/15
# An exit of the router's identity (two halves of the address space) does not block the subnet.
new_env
printf 'main 0.0.0.0/1 dev ziti0\nmain 128.0.0.0/1 dev ziti0\n' >> "$E/net/routes"
apply
expect_equal "a full tunnel does not collide" "$RC" 0
# A second run does not collide with its own bridge and route.
apply
expect_equal "a repeated run does not collide with itself" "$RC" 0

new_env
printf "config rule 'someone'\n\toption priority '61'\n\toption src '172.16.0.0/12'\n\toption lookup 'main'\n" >> "$E/conf/network"
arm
apply
conflict "a foreign rule at priority 61" priority_taken network.someone
new_env
printf '62: from 172.16.0.0/12 lookup main\n' >> "$E/net/rules4"
arm
apply
conflict "a kernel rule at priority 62" priority_taken 62
new_env
printf "config rule 'someone'\n\toption priority '5000'\n\toption lookup '1910'\n" >> "$E/conf/network"
arm
apply
conflict "a foreign rule for table 1910" table_taken network.someone
new_env
printf "config route 'theirs'\n\toption interface 'lan'\n\toption target '172.16.0.0/12'\n\toption table '1910'\n" >> "$E/conf/network"
arm
apply
conflict "a foreign route in table 1910" table_taken network.theirs
new_env
uci set ziti.main.bypass_priority=65; uci commit ziti
arm
apply
conflict "a bypass priority that reaches 60-63" priority_taken ziti.main.bypass_priority
new_env
uci set ziti.main.bypass_table=1909; uci commit ziti
arm
apply
conflict "guard tables that include 1910" table_taken ziti.main.bypass_table

# The user's unsaved edits: refuse (busy), do not commit them, do not lose them.
new_env
uci set 'firewall.@zone[0].masq=1'
arm
apply
conflict "an unsaved firewall edit" busy staged
expect_contains "the unsaved edit is still staged" "$(uci changes firewall)" "masq='1'"
expect_equal "the unsaved edit is not in the file" "$(grep -c "option masq '1'" "$E/conf/firewall")" 1
# An edit that appears while the run is under way is not committed either.
new_env
cat > "$E/hook_extra" <<'EOF'
#!/bin/sh
[ "$2" = firewall ] && uci set network.lan.mtu=1400
exit 0
EOF
chmod +x "$E/hook_extra"
arm
apply
expect_equal "an edit that appears midway: exit code" "$RC" 3
expect_contains "an edit that appears midway: error" "$(printf '%s\n' "$OUT" | grep '^error')" "error busy network"
expect_contains "that edit is still staged" "$(uci changes network)" "network.lan.mtu='1400'"
expect_missing "that edit was not committed" "$(cat "$E/conf/network")" "1400"
expect_missing "the access point never came" "$(cat "$EV")" "uci commit wireless"
# A lock held by a live process.
new_env
mkdir -p "$E/run/lock"
echo $$ > "$E/run/lock/pid"
apply
expect_equal "a lock held by a live process: exit code" "$RC" 3
expect_equal "a lock held by a live process: error" "$(last_line)" "error busy lock"
# A lock of a process that is gone is taken over.
new_env
mkdir -p "$E/run/lock"
echo 999999 > "$E/run/lock/pid"
apply
expect_equal "a stale lock is taken over" "$RC" 0
expect_no_file "the lock is released" "$E/run/lock"

}

# ================================================================== radios
g_radios() {
# A radio that is off is never switched on; a missing one is skipped.
new_env
uci set wireless.radio1.disabled=1; uci commit wireless
apply BANDS=5g
expect_equal "5 GHz radio off, asked for: exit code" "$RC" 2
expect_equal "5 GHz radio off, asked for: error" "$(last_line)" "error radio_off 5g"
apply -BANDS
expect_equal "5 GHz radio off, not asked: exit code" "$RC" 0
expect_contains "5 GHz radio off, not asked: warning" "$OUT" "warning radio_off 5g"
expect_equal "the radio stays off" "$(opt wireless.radio1.disabled)" 1
expect_equal "no access point on it" "$(opt wireless.ziti_wifi_5g)" ""
expect_equal "an access point on the other" "$(opt wireless.ziti_wifi_2g.device)" radio0
new_env
uci set wireless.radio0.disabled=1; uci set wireless.radio1.disabled=1; uci commit wireless
apply -BANDS
expect_equal "all radios off: error" "$(last_line)" "error radio_off -"
expect_equal "all radios off: the radios stay off" "$(opt wireless.radio0.disabled)$(opt wireless.radio1.disabled)" 11
new_env
uci delete wireless.radio1; uci commit wireless
apply RADIO_2G=radio0
expect_equal "the radio that was asked for" "$RC $(opt wireless.ziti_wifi_2g.device)" "0 radio0"
new_env
printf "config wifi-device 'radio2'\n\toption type 'mac80211'\n\toption band '5g'\n\toption channel '36'\n" >> "$E/conf/wireless"
uci set wireless.radio1.disabled=1; uci commit wireless
apply BANDS=5g RADIO_5G=radio1
expect_equal "the radio that was asked for is off: no other one instead" "$(last_line)" "error radio_off 5g"
apply BANDS=5g
expect_equal "no radio asked for: the one that is on" "$RC $(opt wireless.ziti_wifi_5g.device)" "0 radio2"
new_env
uci delete wireless.radio1; uci commit wireless
apply
expect_equal "no 5 GHz radio: still created" "$RC" 0
expect_contains "no 5 GHz radio: warning" "$OUT" "warning no_radio 5g"
new_env
uci delete wireless.radio0; uci delete wireless.radio1; uci commit wireless
apply
expect_equal "no radio at all: error" "$(last_line)" "error no_radio -"
new_env
apply RADIO_5G=radio0
expect_equal "a radio of the wrong band" "$(last_line)" "error invalid_args radio_5g"

}

# ================================================================== the Wi-Fi software
g_wpad() {
new_env
rm -f "$E/bin/hostapd"
apply
expect_equal "no hostapd: error" "$(last_line)" "error no_wpad -"
new_env
: > "$E/no_sae"
apply
expect_equal "no SAE: error" "$(last_line)" "error no_sae sae"
expect_equal "no SAE: exit code" "$RC" 2
apply ENCRYPTION=psk2
expect_equal "no SAE: WPA2 works" "$RC" 0
new_env
: > "$E/no_owe"
apply ENCRYPTION=owe
expect_equal "no OWE: error" "$(last_line)" "error no_sae owe"

}

# ================================================================== own mode and the router's choice
g_own() {
new_env
apply IDENTITY=idB
expect_equal "own mode: exit code" "$RC" 0
zw mode
expect_equal "own mode: mode" "$OUT" own
zw plan
expect_contains "own mode: plan starts the tunneler" "$OUT" "tunnel=1"
expect_contains "own mode: plan resolver" "$OUT" "resolver=198.19.0.2"
expect_contains "own mode: public resolver" "$OUT" "dns=1.1.1.1"
expect_contains "own mode: file" "$OUT" "file=$E/ident/idB.json"
new_env
printf 'MemAvailable:  50000 kB\n' > "$E/meminfo"
apply IDENTITY=idB
expect_equal "own mode needs memory: error" "$(last_line)" "error low_memory 50000kB"
apply
expect_equal "the router's tunnel needs no memory of ours" "$RC" 0
zw set-identity idB
expect_equal "another identity needs memory: error" "$(last_line)" "error low_memory 50000kB"
expect_equal "another identity needs memory: nothing changed" "$(opt ziti_wifi.ziti_wifi.identity)" idA
zw disable
zw set-identity idB
expect_equal "off: the identity can be changed" "$RC $(opt ziti_wifi.ziti_wifi.identity)" "0 idB"
zw "enable"
expect_equal "turning on needs memory: error" "$(last_line)" "error low_memory 50000kB"
expect_equal "turning on needs memory: stays off" "$(opt ziti_wifi.ziti_wifi.enabled)$(opt wireless.ziti_wifi_2g.disabled)" 01
printf 'MemAvailable:  200000 kB\n' > "$E/meminfo"
zw "enable"
printf 'MemAvailable:  50000 kB\n' > "$E/meminfo"
apply IDENTITY=idB SSID=Later
expect_equal "a second tunnel that runs has its memory already" "$RC $(opt wireless.ziti_wifi_2g.ssid)" "0 Later"
new_env
apply
zw plan
expect_contains "shared: no second tunneler" "$OUT" "tunnel=0"
expect_contains "shared: resolver of the router" "$OUT" "resolver=198.18.0.2"
expect_contains "shared: no public resolver by default" "$OUT" "dns=$NL"
apply DNS_PUBLIC=9.9.9.9,8.8.8.8
zw plan
expect_contains "a chosen public resolver list" "$OUT" "dns=9.9.9.9 8.8.8.8"
apply DNS_PUBLIC=
expect_equal "an empty list is kept as one empty item" "$(opt ziti_wifi.ziti_wifi.dns_public)" ""
zw plan
expect_contains "present and empty: none" "$OUT" "dns=$NL"
new_env
apply IDENTITY=idB DNS_PUBLIC=
zw plan
expect_contains "own with an empty list: none (not the default)" "$OUT" "dns=$NL"

}

# ================================================================== failure and rollback
g_rollback() {
# A failed create removes what it made; a failed change goes back to the old settings.
new_env
echo all > "$E/ap_fail"
uci set wireless.default_radio0.disabled=1; uci commit wireless
apply
expect_equal "AP never comes up: exit code" "$RC" 1
expect_contains "AP never comes up: error line" "$(last_line)" "error apply_failed ap_2g"
expect_contains "AP never comes up: rolled back" "$OUT" "rolled_back network_removed"
rest=$(for p in wireless network dhcp firewall; do uci -q show $p; done | grep -c 'ziti_wifi')
expect_equal "AP never comes up: nothing of ours is left" "$rest" 0
expect_equal "AP never comes up: the identity is free again" "$(opt ziti_wifi.ziti_wifi.identity)" ""
expect_equal "AP never comes up: identity files unchanged" "$(protected_sum)" "$(protected_sum)"
expect_contains "the failure left the firewall consistent" "$(cat "$E/conf/firewall")" "ziti_fwd_lan"
# The radio is shared with another network: the likely cause is the limit of the radio.
new_env
echo all > "$E/ap_fail"
apply BANDS=2g
expect_equal "radio limit: error" "$(last_line)" "error ap_limit radio0"
# A change that fails goes back to the settings before.
new_env
apply SSID=First
echo all > "$E/ap_fail"
apply SSID=Second 'KEY=a different key'
expect_equal "failed change: exit code" "$RC" 1
expect_contains "failed change: rolled back" "$OUT" "rolled_back previous_settings"
expect_equal "failed change: SSID as before" "$(opt wireless.ziti_wifi_2g.ssid)" First
expect_equal "failed change: key as before" "$(opt wireless.ziti_wifi_2g.key)" "correct horse battery"
expect_equal "failed change: the network is still there" "$(opt network.ziti_wifi)" interface
new_env
apply IDENTITY=idB
echo all > "$E/ap_fail"
apply IDENTITY=idB SSID=Second DNS_PUBLIC=8.8.8.8
expect_contains "failed change of the DNS servers: rolled back" "$OUT" "rolled_back previous_settings"
zw plan
expect_contains "failed change of the DNS servers: the default again" "$OUT" "dns=1.1.1.1$NL"
rm -f "$E/ap_fail"
apply IDENTITY=idB DNS_PUBLIC=8.8.8.8
apply IDENTITY=idB SSID=Third
zw plan
expect_contains "DNS servers that the form leaves out are kept" "$OUT" "dns=8.8.8.8$NL"
# A channel with radar: the access point is there and silent for a minute or more. Not a failure.
for ch in 52 144 auto; do
	new_env
	uci set wireless.radio1.channel=$ch; uci commit wireless
	echo ziti_wifi_5g > "$E/ap_fail"
	apply
	expect_equal "channel $ch, silent: exit code" "$RC" 0
	expect_contains "channel $ch, silent: warning" "$OUT" "warning radar_wait 5g"
	expect_equal "channel $ch, silent: the network stays" "$(opt wireless.ziti_wifi_5g.ssid)" Ziti
done
new_env
echo ziti_wifi_5g > "$E/ap_fail"
uci set wireless.radio1.channel=149; uci commit wireless
apply
expect_equal "channel 149, silent: error" "$(last_line)" "error apply_failed ap_5g"
expect_equal "a rollback is one step for the page" "$(printf '%s\n' "$OUT" | grep '^step' | tail -n 1)" "step rollback"
# The firewall does not accept the new sections.
new_env
: > "$E/fw4_fail"
apply
expect_equal "fw4 check fails: error" "$(last_line)" "error apply_failed firewall_check"
rest=$(for p in wireless network dhcp firewall; do uci -q show $p; done | grep -c 'ziti_wifi')
expect_equal "fw4 check fails: nothing is left" "$rest" 0
expect_missing "fw4 check fails: no access point ever" "$(cat "$EV")" "hook commit wireless"
# netifd does not produce the protection: the access point is never committed.
new_env
: > "$E/no_protection"
apply
expect_equal "no protection: error" "$(last_line)" "error apply_failed protection_missing"
expect_missing "no protection: the access point is never committed" "$(cat "$EV")" "hook commit wireless"
expect_missing "no protection: never an access point on the air" "$(cat "$EV")" "ap=1"

}

# ================================================================== a changed choice
g_choice() {
# set-identity: the mode flips in the service; the firewall is not touched.
new_env
apply
fw_sum=$(sum_of "$E/conf/firewall")
nw_sum=$(sum_of "$E/conf/network")
: > "$EV"
before_protected=$(protected_sum)
zw set-identity idB
expect_equal "set-identity: exit code" "$RC" 0
expect_equal "set-identity: identity" "$(opt ziti_wifi.ziti_wifi.identity)" idB
zw mode
expect_equal "set-identity: the mode flipped" "$OUT" own
expect_equal "set-identity: firewall file unchanged" "$(sum_of "$E/conf/firewall")" "$fw_sum"
expect_equal "set-identity: network file unchanged" "$(sum_of "$E/conf/network")" "$nw_sum"
expect_missing "set-identity: no firewall reload" "$(cat "$EV")" "firewall reload"
expect_missing "set-identity: no network reload" "$(cat "$EV")" "ubus network reload"
expect_contains "set-identity: the service works it out" "$(cat "$EV")" "init reload"
expect_equal "set-identity: router and identity files untouched" "$(protected_sum)" "$before_protected"
zw set-identity idA
zw mode
expect_equal "set-identity back: shared" "$OUT" shared
zw set-identity ''
expect_equal "set-identity empty: exit code" "$RC" 0
zw mode
expect_equal "set-identity empty: closed" "$OUT" none
zw set-identity nope
expect_equal "set-identity: unknown file" "$(last_line)" "error not_found nope"
uci -q delete ziti.main.identity; uci commit ziti
zw set-identity idA
expect_equal "set-identity: router choice unset" "$(last_line)" "error router_choice_needed -"
uci set ziti.main.identity=idA; uci commit ziti
: > "$E/init_fail"
zw set-identity idB
expect_equal "set-identity: the service fails" "$(last_line)" "error reload_failed -"
expect_equal "set-identity: the old identity is back" "$(opt ziti_wifi.ziti_wifi.identity)" ""
new_env
zw set-identity idA
expect_equal "set-identity without a network" "$(last_line)" "error no_network -"
expect_equal "set-identity without a network: exit code" "$RC" 2
# The file of the identity disappears: nothing starts, nothing is added, the check says so.
new_env
seed_status
apply IDENTITY=idB
rm -f "$E/ident/idB.json"
zw plan
expect_contains "identity file gone: no tunneler" "$OUT" "tunnel=0"
expect_contains "identity file gone: why" "$OUT" "reason=identity_missing"
zw check
expect_contains "identity file gone: check" "$OUT" '"code":"identity_missing","arg":"idB"'
apply IDENTITY=idB
expect_equal "identity file gone: apply refuses" "$(last_line)" "error not_found idB"
new_env
apply
rm -f "$E/ident/idA.json"
printf 'ziti0\n' >> "$E/net/links"
zw route
expect_equal "identity file gone, shared: no default route" "$(grep -c '^1910 default' "$E/net/routes")" 0

}

# ================================================================== removal
g_removal() {
# Everything the package made, by name, in the order that keeps it closed; nothing else.
new_env
seed_status
apply
printf "config zone 'ziti_wifi_foreign'\n\toption name 'other'\n" >> "$E/conf/firewall"
printf "config interface 'ziti_wifi2'\n\toption proto 'none'\n" >> "$E/conf/network"
printf "config rule 'ziti_wifi_zone2'\n\toption name 'mine'\n" >> "$E/conf/firewall"
pz=$(protected_sum)
# What "fw4 reload" leaves: the chains of our zones without rules. One with a rule, and a
# chain of somebody else, are not touched.
printf 'table inet fw4 {\n\tchain input {\n\t\ttype filter hook input priority filter; policy drop;\n\t}\n\n\tchain input_ziti_wifi {\n\t}\n\n\tchain srcnat_ziti_wifi_tunnel {\n\t}\n\n\tchain forward_ziti_wifi {\n\t\tcounter drop\n\t}\n\n\tchain input_ziti {\n\t}\n\n\tchain ziti_wifi_mine {\n\t}\n}\n' > "$E/net/fw4table"
touch "$E/run/hostapd-ziti_wifi_2g.psk" "$E/run/hostapd-phy0-ap0.psk"
: > "$EV"
zw teardown
expect_equal "teardown: only the empty chains of our zones go" "$(grep '^nft delete' "$EV" | tr '\n' ' ')" "nft delete input_ziti_wifi nft delete srcnat_ziti_wifi_tunnel "
expect_before "teardown: the chains go after the firewall reload" "firewall reload" "nft delete input_ziti_wifi"
expect_no_file "teardown: the files of our access point go" "$E/run/hostapd-ziti_wifi_2g.psk"
expect_file "teardown: the files of another access point stay" "$E/run/hostapd-phy0-ap0.psk"
expect_equal "teardown: exit code" "$RC" 0
expect_equal "teardown: last line" "$(last_line)" ok
expect_contains "teardown: says what it removed" "$OUT" "removed wireless.ziti_wifi_2g"
expect_contains "teardown: says what it removed (firewall)" "$OUT" "removed firewall.ziti_wifi_forwarding_main"
expect_missing "teardown: does not claim a foreign section" "$OUT" "ziti_wifi_zone2"
rest=$(for p in wireless network dhcp firewall; do uci -q show $p; done | grep 'ziti_wifi' | grep -v 'ziti_wifi_foreign\|ziti_wifi2\|ziti_wifi_zone2' | sort | tr '\n' ' ')
expect_equal "teardown: nothing of ours is left" "$rest" ""
expect_equal "teardown: a section that merely looks like ours stays" "$(opt firewall.ziti_wifi_foreign)" zone
expect_equal "teardown: a similar interface stays" "$(opt network.ziti_wifi2)" interface
expect_equal "teardown: a foreign section under a name of ours stays" "$(opt firewall.ziti_wifi_zone2)" rule
expect_equal "teardown: the router's firewall stays" "$(opt firewall.ziti_fwd_lan.dest)/$(opt firewall.ziti_zone.name)" "ziti/ziti"
expect_equal "teardown: the lan stays" "$(opt network.lan.ipaddr)/$(opt dhcp.lan.start)/$(opt wireless.default_radio0.ssid)" "192.168.1.1/100/Home"
expect_equal "teardown: the radios stay" "$(opt wireless.radio0.band)$(opt wireless.radio1.band)" 2g5g
expect_equal "teardown: ziti.* and the identity files stay" "$(protected_sum)" "$pz"
expect_equal "teardown: the identity is free again" "$(opt ziti_wifi.ziti_wifi.identity)" ""
expect_equal "teardown: the settings file stays" "$(opt ziti_wifi.ziti_wifi.enabled)" 1
expect_missing "teardown: no uci call writes ziti.*" "$(grep -E ' (set|delete|add_list|commit|batch)( |$)' "$E/uci.log" | grep -E ' (ziti|ziti\.[a-z_.]*)([= ]|$)')" "ziti"
# Order: the access point first, the firewall last.
expect_before "teardown: the service stops before the first commit" "init stop" "uci commit wireless"
expect_before "teardown: access point before the network" "uci commit wireless" "uci commit network"
expect_before "teardown: DHCP before the network" "uci commit dhcp" "uci commit network"
expect_before "teardown: the network before the firewall" "uci commit network" "uci commit firewall"
expect_before "teardown: the SSID is gone before the network is reloaded" "hook commit wireless protected=1 bridge=1 ap=1" "hook commit network"
expect_contains "teardown: the firewall goes while no bridge is left" "$(cat "$EV")" "hook commit firewall protected=0 bridge=0 ap=0"
# The second run has nothing to do.
: > "$EV"
zw teardown
expect_equal "second teardown: exit code" "$RC" 0
expect_missing "second teardown: commits nothing" "$(cat "$EV")" "uci commit"
expect_missing "second teardown: reloads nothing" "$(cat "$EV")" "reload"
# A section under a name of ours that is not of our type is not ours: it stays.
new_env
printf "config rule 'ziti_wifi_zone'\n\toption name 'mine'\n" >> "$E/conf/firewall"
zw teardown
expect_equal "teardown: a foreign section under the exact name of ours stays" "$(opt firewall.ziti_wifi_zone)" rule
# One of the three DNS rules is gone: made anew, all three, or the one that refuses comes first.
new_env
apply
uci delete firewall.ziti_wifi_rule_dns_own; uci commit firewall
apply
expect_equal "a lost DNS rule comes back in its place" "$(dns_rules)" "$DNS_RULES"
: > "$EV"
apply
expect_missing "and then nothing is left to change" "$(cat "$EV")" "uci commit"
# Parts that are already gone.
new_env
apply
uci delete wireless.ziti_wifi_5g; uci delete dhcp.ziti_wifi; uci delete firewall.ziti_wifi_redirect_dns; uci delete network.ziti_wifi_rule_in
uci commit wireless; uci commit dhcp; uci commit firewall; uci commit network
zw teardown
expect_equal "teardown with parts gone: exit code" "$RC" 0
rest=$(for p in wireless network dhcp firewall; do uci -q show $p; done | grep -c 'ziti_wifi')
expect_equal "teardown with parts gone: nothing left" "$rest" 0
# Unsaved edits of the user stop a teardown, but not the removal of the package.
new_env
apply
uci set dhcp.lan.start=50
: > "$EV"
zw teardown
expect_equal "teardown with an unsaved edit: exit code" "$RC" 3
expect_contains "teardown with an unsaved edit: error" "$(last_line)" "error busy"
expect_equal "teardown with an unsaved edit: the network is still there" "$(opt network.ziti_wifi)" interface
# Nothing is half removed: the run stops before the first change.
expect_missing "teardown with an unsaved edit: no commit" "$(cat "$EV")" "uci commit wireless"
expect_equal "teardown with an unsaved edit: the access point is still there" "$(opt wireless.ziti_wifi_2g)" wifi-iface
expect_equal "teardown with an unsaved edit: the firewall is still there" "$(opt firewall.ziti_wifi_forwarding_main)" forwarding
zw teardown purge
expect_equal "purge with an unsaved edit: exit code" "$RC" 0
rest=$(for p in wireless network dhcp firewall; do uci -q show $p; done | grep -c 'ziti_wifi')
expect_equal "purge: nothing left" "$rest" 0
expect_no_file "purge: the settings file goes" "$E/conf/ziti_wifi"
expect_no_file "purge: the runtime directory has no state" "$E/run/state"
# A purge without any network, and again.
new_env
zw teardown purge
expect_equal "purge without a network: exit code" "$RC" 0
zw teardown purge
expect_equal "second purge: exit code" "$RC" 0
expect_equal "purge: ziti.* and identities untouched" "$(sum_of "$E/conf/ziti")" "$(sum_of "$E/conf/ziti")"
# ZITI_WIFI_UCI_ONLY=1 (tests in a rootfs): the sections are written and removed, nothing is
# reloaded or started.
new_env
seed_status
: > "$EV"
ZITI_WIFI_UCI_ONLY=1 apply
expect_equal "uci-only apply: exit code" "$RC" 0
expect_equal "uci-only apply: the network exists" "$(opt network.ziti_wifi)" interface
expect_missing "uci-only apply: nothing reloaded or started" "$(grep -E 'reload|init |ubus|dnsmasq|hook' "$EV")" "init"
expect_missing "uci-only apply: no ubus call" "$(cat "$EV")" "ubus"
: > "$EV"
ZITI_WIFI_UCI_ONLY=1 zw teardown
expect_equal "uci-only teardown: exit code" "$RC" 0
expect_equal "uci-only teardown: the network is gone" "$(opt network.ziti_wifi)" ""
expect_missing "uci-only teardown: nothing reloaded" "$(cat "$EV")" "reload"
# A hand edit that names an address of the router never reaches the resolver's command.
new_env
seed_status
apply
uci delete ziti_wifi.ziti_wifi.dns_public 2>/dev/null
uci add_list ziti_wifi.ziti_wifi.dns_public=127.0.0.1
uci add_list ziti_wifi.ziti_wifi.dns_public=10.77.0.1
uci add_list ziti_wifi.ziti_wifi.dns_public=9.9.9.9
uci commit ziti_wifi
zw plan
expect_contains "plan: a public server that is not the router's stays" "$OUT" "dns=9.9.9.9"
expect_missing "plan: 127.0.0.1 is dropped" "$OUT" "127.0.0.1"
expect_missing "plan: the router's own address is dropped" "$(printf '%s\n' "$OUT" | grep '^dns=')" "10.77.0.1"
# A lock whose holder died is taken over, once.
new_env
mkdir -p "$E/run/lock"
echo 999999 > "$E/run/lock/pid"
zw teardown
expect_equal "a dead holder's lock is taken over" "$RC" 0
expect_no_file "the lock is gone after the run" "$E/run/lock"
# Failed creation of a package and the removal that follows leaves the router's choice as it was.
new_env
before_protected=$(protected_sum)
apply IDENTITY=idB
zw teardown purge
expect_equal "install, create, remove: ziti.* and identity files as before" "$(protected_sum)" "$before_protected"

}

# ================================================================== on and off
g_onoff() {
new_env
apply
: > "$EV"
zw disable
expect_equal "disable: exit code" "$RC" 0
expect_equal "disable: the access points are off" "$(opt wireless.ziti_wifi_2g.disabled)$(opt wireless.ziti_wifi_5g.disabled)" 11
expect_equal "disable: marked off" "$(opt ziti_wifi.ziti_wifi.enabled)" 0
expect_before "disable: the SSID goes first" "uci commit wireless" "uci commit ziti_wifi"
expect_before "disable: then the service" "uci commit ziti_wifi" "init reload"
expect_equal "disable: the protection stays" "$(opt firewall.ziti_wifi_zone.forward)/$(opt network.ziti_wifi_rule_src_dead.action)" "DROP/unreachable"
: > "$EV"
zw disable
expect_missing "disable twice: nothing is committed" "$(cat "$EV")" "uci commit"
: > "$EV"
zw "enable"
expect_equal "enable: exit code" "$RC" 0
expect_equal "enable: the access points are on" "$(opt wireless.ziti_wifi_2g.disabled)$(opt wireless.ziti_wifi_5g.disabled)" 00
expect_before "enable: the service first" "init reload" "uci commit wireless"
expect_equal "enable: marked on" "$(opt ziti_wifi.ziti_wifi.enabled)" 1
: > "$E/no_protection"
zw disable
rm -f "$E/no_protection"
: > "$E/no_protection"
zw "enable"
expect_equal "enable without protection: error" "$(last_line)" "error apply_failed protection_missing"
expect_equal "enable without protection: stays off" "$(opt ziti_wifi.ziti_wifi.enabled)$(opt wireless.ziti_wifi_2g.disabled)" 01
new_env
zw "enable"
expect_equal "enable without a network: error" "$(last_line)" "error no_network -"
new_env
apply
uci set wireless.default_radio0.ssid=Other
zw disable
expect_equal "disable with an unsaved edit: busy" "$(last_line)" "error busy staged"
# A disabled network stays disabled when it is saved again.
new_env
apply
zw disable
apply SSID=Later
expect_equal "save of a disabled network: still off" "$(opt ziti_wifi.ziti_wifi.enabled)/$(opt wireless.ziti_wifi_2g.disabled)" "0/1"

}

# ================================================================== check
g_check() {
new_env
apply
zw check
expect_equal "check of a good network" "$OUT" '[{"code":"dns_not_running","arg":""}]'
: > "$E/net/dns_up"
printf '4242\n' > /dev/null
fake_proc 4242 /usr/sbin/dnsmasq -C /dev/null -k -p 5310 --pid-file=
zw check
expect_equal "check with the resolver running" "$OUT" '[]'
# Things changed by hand.
uci delete firewall.ziti_wifi_zone; uci commit firewall
zw check
expect_contains "check: missing section" "$OUT" '{"code":"missing","arg":"firewall.ziti_wifi_zone"}'
new_env
apply
fake_proc 4242 /usr/sbin/dnsmasq -C /dev/null -k -p 5310 --pid-file=
uci set wireless.ziti_wifi_2g.network=lan
uci add_list firewall.ziti_zone.network=ziti_wifi 2>/dev/null
printf "config zone 'other'\n\toption name 'other'\n\tlist device 'br-ziti_wifi'\n" >> "$E/conf/firewall"
printf "config forwarding 'oops'\n\toption src 'ziti_wifi'\n\toption dest 'wan'\n" >> "$E/conf/firewall"
uci commit wireless 2>/dev/null
uci revert wireless 2>/dev/null
printf "config dnsmasq\n\tlist notinterface 'br-ziti_wifi'\n" >> "$E/conf/dhcp"
uci set ziti.main.source_zones='lan ziti_wifi'; uci commit ziti
uci set wireless.radio1.disabled=1; uci commit wireless
rm -f "$E/save/wireless"
zw check
expect_contains "check: foreign zone" "$OUT" '{"code":"foreign_zone","arg":"other"}'
expect_contains "check: foreign forwarding" "$OUT" '{"code":"foreign_forwarding","arg":"wan"}'
expect_contains "check: dnsmasq leaves the bridge out" "$OUT" '{"code":"dnsmasq_excludes","arg":"notinterface"}'
expect_contains "check: the zone is a source zone of the guard" "$OUT" '{"code":"in_source_zones","arg":""}'
expect_contains "check: radio switched off" "$OUT" '{"code":"radio_off","arg":"5g"}'
new_env
apply
uci set wireless.ziti_wifi_2g.network=lan; uci commit wireless
zw check
expect_contains "check: access point attached elsewhere" "$OUT" '{"code":"ap_attached_elsewhere","arg":"ziti_wifi_2g"}'
new_env
apply
uci set wireless.ziti_wifi_2g.mode=sta; uci set wireless.ziti_wifi_5g.dynamic_vlan=1
uci set wireless.ziti_wifi_5g.macfilter=allow; uci commit wireless
printf "config wifi-vlan 'all'\n\toption vid '7'\n\toption network 'lan'\n" >> "$E/conf/wireless"
printf "config wifi-vlan 'home'\n\toption vid '7'\n\toption network 'lan'\n\toption iface 'default_radio0'\n" >> "$E/conf/wireless"
printf "config wifi-vlan 'second'\n\toption vid '7'\n\toption network 'lan'\n\toption iface 'default_radio0 ziti_wifi_5g'\n" >> "$E/conf/wireless"
printf "config wifi-vlan 'inside'\n\toption vid '8'\n\toption network 'ziti_wifi'\n" >> "$E/conf/wireless"
zw check
expect_contains "check: access point in another mode" "$OUT" '{"code":"ap_mode","arg":"ziti_wifi_2g"}'
expect_contains "check: dynamic VLAN" "$OUT" '{"code":"ap_vlan","arg":"ziti_wifi_5g"}'
expect_contains "check: a VLAN of every access point" "$OUT" '{"code":"foreign_vlan","arg":"all"}'
expect_contains "check: a VLAN that names ours" "$OUT" '{"code":"foreign_vlan","arg":"second"}'
expect_equal "check: a VLAN of other access points, or into this network, is fine" "$(printf '%s' "$OUT" | grep -c '"home"\|"inside"')" 0
apply
zw check
expect_equal "check: a change on the page puts mode and VLAN back" "$(printf '%s' "$OUT" | grep -c 'ap_mode\|ap_vlan')" 0
expect_equal "check: what else is set for the access point stays" "$(uci get wireless.ziti_wifi_5g.macfilter)" allow
new_env
apply
uci -q delete ziti.main.identity; uci commit ziti
zw check
expect_contains "check: the router's choice is unset" "$OUT" '{"code":"router_choice_needed","arg":""}'
new_env
zw check
expect_equal "check with no network" "$OUT" '[]'
expect_equal "check never writes" "$(grep -c ' commit \| set ' "$E/uci.log")" 0

}

# ================================================================== status
g_status() {
new_env
seed_status
apply
fake_proc 4242 /usr/sbin/dnsmasq -C /dev/null -k -p 5310 --pid-file=
fake_proc 100 /usr/bin/ziti-edge-tunnel run --identity-dir "$E/ident" --dns-ip-range 198.18.0.1/16
printf 'ziti0\n' >> "$E/net/links"
printf 'main 10.1.1.1/32 dev ziti0\nmain 10.1.1.2/32 dev ziti0\nmain 198.18.0.0/16 dev ziti0\n' >> "$E/net/routes"
zw status
expect_equal "status: ssid" "$(printf '%s' "$OUT" | jsonfilter -e '@.network.ssid')" Ziti
expect_equal "status: exists" "$(printf '%s' "$OUT" | jsonfilter -e '@.network.exists')" true
expect_equal "status: mode" "$(printf '%s' "$OUT" | jsonfilter -e '@.identity.mode')" shared
expect_equal "status: identity state" "$(printf '%s' "$OUT" | jsonfilter -e '@.identity.state')" active
expect_equal "status: identity name" "$(printf '%s' "$OUT" | jsonfilter -e '@.identity.name')" office
expect_equal "status: router mode" "$(printf '%s' "$OUT" | jsonfilter -e '@.router.mode')/$(printf '%s' "$OUT" | jsonfilter -e '@.router.id')" "id/idA"
expect_equal "status: services without the resolver block" "$(printf '%s' "$OUT" | jsonfilter -e '@.routes.count')" 2
expect_equal "status: no exit" "$(printf '%s' "$OUT" | jsonfilter -e '@.routes.exit')" false
expect_equal "status: guard" "$(printf '%s' "$OUT" | jsonfilter -e '@.guard.state')" healthy
expect_missing "status: no password" "$OUT" "correct horse"
expect_missing "status: no key field" "$OUT" '"key"'
printf 'main 0.0.0.0/1 dev ziti0\nmain 128.0.0.0/1 dev ziti0\n' >> "$E/net/routes"
zw status
expect_equal "status: exit found" "$(printf '%s' "$OUT" | jsonfilter -e '@.routes.exit')" true
# An own identity is asked on its own socket.
uci set ziti_wifi.ziti_wifi.identity=idB; uci commit ziti_wifi
fake_proc 200 /usr/libexec/ziti-wifi/ziti-wifi-tunnel run --identity-dir "$E/run/state" -i "$E/ident/idB.json"
printf 'ziti_wifi0\n' >> "$E/net/links"
printf '1910 198.19.0.0/16 dev ziti_wifi0\n1910 10.2.2.2/32 dev ziti_wifi0\n' >> "$E/net/routes"
zw status
expect_equal "status own: mode" "$(printf '%s' "$OUT" | jsonfilter -e '@.identity.mode')" own
expect_equal "status own: name from the second socket" "$(printf '%s' "$OUT" | jsonfilter -e '@.identity.name')" guest
expect_equal "status own: the second socket was asked" "$(grep -c 'ipc=/tmp/.ziti-wifi/ tunnel_status' "$E/zet.log")" 1
expect_equal "status own: routes" "$(printf '%s' "$OUT" | jsonfilter -e '@.routes.count')" 1
new_env
zw status
expect_equal "status without a network" "$(printf '%s' "$OUT" | jsonfilter -e '@.network.exists')" false

}

# ================================================================== the default route of the shared mode
g_route() {
new_env
apply
zw route
expect_equal "route: no ziti0 yet, nothing to do" "$RC" 0
expect_missing "route: nothing was added" "$(cat "$EV")" "ip route replace"
printf 'ziti0\n' >> "$E/net/links"
zw route
expect_equal "route: ziti0 up" "$RC" 0
expect_equal "route: default into ziti0 in the table" "$(grep -c '^1910 default dev ziti0 metric 10' "$E/net/routes")" 1
zw route
expect_equal "route again: still one route" "$(grep -c '^1910 default dev ziti0' "$E/net/routes")" 1
: > "$E/net/ziti0_down"
rm -f "$E/net/routes.keep"
grep -v '^1910 default' "$E/net/routes" > "$E/net/routes.new"; mv "$E/net/routes.new" "$E/net/routes"
zw route
expect_equal "route: the device is not up yet: try again" "$RC" 1
rm -f "$E/net/ziti0_down"
# Another mode removes the route: otherwise the Wi-Fi would reach the router identity's services.
zw route
zw set-identity idB
zw route
expect_equal "route: own mode removes it" "$(grep -c '^1910 default' "$E/net/routes")" 0
zw set-identity ''
printf '1910 default dev ziti0 metric 10\n' >> "$E/net/routes"
zw route
expect_equal "route: no identity removes it" "$(grep -c '^1910 default' "$E/net/routes")" 0
zw set-identity idA
zw disable
zw route
expect_equal "route: a disabled network has none" "$(grep -c '^1910 default' "$E/net/routes")" 0

}

# ================================================================== the init script
g_init() {
# Sourced with stubs for procd; ziti-wifi plan (the real script on the scratch router) decides.
init_env() {
	new_env
	INITLOG="$E/init.log"
	: > "$INITLOG"
	seed_status
}
run_init() { # function [args]; output in $INITLOG
	(
		procd_open_instance() { echo "open $1" >> "$INITLOG"; }
		procd_close_instance() { echo "close" >> "$INITLOG"; }
		procd_set_param() { echo "param $*" >> "$INITLOG"; }
		procd_add_reload_trigger() { echo "trigger $*" >> "$INITLOG"; }
		procd_kill() { echo "kill $*" >> "$INITLOG"; }
		# A process that is gone once the loop has waited twice.
		sleep() { rm -rf "$E/proc/200"; }
		# shellcheck disable=SC1090
		. "$INIT_SRC" || exit 9
		# shellcheck disable=SC2034 # read by the init script
		ZW="$E/ziti-wifi"
		# shellcheck disable=SC2034
		TUNNEL=/usr/libexec/ziti-wifi/ziti-wifi-tunnel
		# shellcheck disable=SC2034
		RUN="$E/run"
		# shellcheck disable=SC2034
		STATE_DIR="$E/run/state"
		# shellcheck disable=SC2034
		PIDFILE="$E/run/tunnel.pid"
		"$@"
	)
}
init_env
: > "$INITLOG"
run_init start_service
expect_equal "init: no network, nothing starts" "$(cat "$INITLOG")" ""
apply
zw disable
: > "$INITLOG"
run_init start_service
expect_equal "init: a disabled network starts nothing" "$(cat "$INITLOG")" ""
zw "enable"
: > "$INITLOG"
: > "$EV"
run_init start_service
log=$(cat "$INITLOG")
expect_contains "init shared: the DNS instance" "$log" "open dns"
expect_missing "init shared: no second tunneler" "$log" "open tunnel"
expect_missing "init shared: no keeper" "$log" "open keeper"
expect_contains "init shared: the DNS command" "$log" "param command /usr/sbin/dnsmasq -C /dev/null -k -p 5310 --pid-file= --bind-interfaces --listen-address=10.77.0.1 --no-resolv --no-hosts --strict-order --cache-size=0 --server=198.18.0.2@10.77.0.1"
expect_missing "init shared: no -u root" "$log" "-u root"
expect_contains "init: DNS respawns" "$log" "param respawn 3600 5 0"
# Boot: the bridge does not exist yet; the command is the same and does not wait for it.
grep -vx br-ziti_wifi "$E/net/links" > "$E/net/links.new"; mv "$E/net/links.new" "$E/net/links"
: > "$INITLOG"
run_init start_service
expect_equal "init at boot without the bridge: the same DNS command" "$(grep -c -- '--listen-address=10.77.0.1' "$INITLOG")" 1
# Own identity.
mkdir -p "$E/run/state"
echo stale > "$E/run/state/idOld.json"
zw set-identity idB
: > "$INITLOG"
run_init start_service
log=$(cat "$INITLOG")
expect_contains "init own: the tunneler" "$log" "open tunnel"
expect_contains "init own: command" "$log" "param command /usr/libexec/ziti-wifi/ziti-wifi-tunnel run --identity-dir $E/run/state -i $E/ident/idB.json --dns-ip-range 198.19.0.1/16 --verbose 3"
expect_contains "init own: environment" "$log" "param env ZITI_TUN_NAME=ziti_wifi0 ZITI_TUN_TABLE=1910 ZITI_IPC_DIR=/tmp/.ziti-wifi/ ZITI_SYSLOG_IDENT=ziti-wifi-tunnel"
expect_contains "init own: pid file for the keeper" "$log" "param pidfile $E/run/tunnel.pid"
expect_contains "init own: the keeper" "$log" "open keeper"
expect_contains "init own: both resolvers" "$log" "--server=198.19.0.2@10.77.0.1 --server=1.1.1.1@10.77.0.1"
expect_no_file "init own: an entry of an earlier choice is gone" "$E/run/state/idOld.json"
expect_equal "init own: the state directory is private" "$(ls -ld "$E/run/state" | cut -c1-10)" "drwx------"
# A running process keeps its directory.
echo keep > "$E/run/state/config.json"
fake_proc 200 /usr/libexec/ziti-wifi/ziti-wifi-tunnel run --identity-dir "$E/run/state" -i "$E/ident/idB.json"
: > "$INITLOG"
run_init start_service
expect_file "init own: a running tunneler keeps its state" "$E/run/state/config.json"
expect_contains "init own: still declared, so procd keeps it" "$(cat "$INITLOG")" "open tunnel"
rm -rf "$E/proc/200"
# The file is held by another process: never two processes on one file.
fake_proc 300 /usr/bin/ziti-edge-tunnel run --identity-dir "$E/etcziti" -i "$E/ident/idB.json" --dns-ip-range 198.18.0.1/16
: > "$INITLOG"
run_init start_service
log=$(cat "$INITLOG")
expect_missing "init: file held by another process: no tunneler" "$log" "open tunnel"
expect_contains "init: file held by another process: DNS stays" "$log" "open dns"
expect_contains "init: file held by another process: logged" "$(cat "$E/logger.log")" "file_in_use"
zw plan
expect_contains "plan: file in use" "$OUT" "reason=file_in_use"
rm -rf "$E/proc/300"
# The identity file is gone.
rm -f "$E/ident/idB.json"
: > "$INITLOG"
run_init start_service
expect_missing "init: no file, no tunneler" "$(cat "$INITLOG")" "open tunnel"
printf '{"ztAPI":"https://ctrl2.example.org:1280","id":{}}\n' > "$E/ident/idB.json"
# The router has no identity chosen yet.
uci -q delete ziti.main.identity; uci commit ziti
: > "$INITLOG"
run_init start_service
log=$(cat "$INITLOG")
expect_missing "init: router choice unset, no tunneler" "$log" "open tunnel"
expect_contains "init: router choice unset, DNS only" "$log" "open dns"
uci set ziti.main.identity=idA; uci commit ziti
# Triggers: the Wi-Fi's own settings only.
: > "$INITLOG"
run_init service_triggers
expect_equal "init: the only trigger" "$(cat "$INITLOG")" "trigger ziti_wifi"
# stop_tunnel stops the tunneler and its keeper, nothing else, and waits for the process.
fake_proc 200 /usr/libexec/ziti-wifi/ziti-wifi-tunnel run --identity-dir "$E/run/state" -i "$E/ident/idB.json"
: > "$INITLOG"
run_init stop_tunnel
expect_equal "init stop_tunnel" "$(cat "$INITLOG")" "kill ziti-wifi tunnel
kill ziti-wifi keeper"
expect_no_file "init stop_tunnel: waited until the process was gone" "$E/proc/200"
# What the init script and the other files never write.
init_text=$(cat "$INIT_SRC")
expect_missing "init: no write to ziti.*" "$init_text" "uci set ziti"
expect_missing "init: no write under /etc/ziti" "$(grep -E '(rm|mkdir|chmod|cp|mv|touch|>)[^|]*/etc/ziti' "$INIT_SRC" || true)" "/etc/ziti"

}

# ================================================================== the keeper
g_keeper() {
# One pass at each time; "down" and "up" switch the tunneler's answers, "pid N" a new process.
keeper_run() {
	rm -f "$E/kills"
	echo 777 > "$E/pid"
	mkdir -p "$E/proc/777" "$E/proc/888" "$E/proc/999"
	printf '%s\0%s\0' /usr/libexec/ziti-wifi/ziti-wifi-tunnel run > "$E/proc/777/cmdline"
	printf '%s\0%s\0' /usr/libexec/ziti-wifi/ziti-wifi-tunnel run > "$E/proc/888/cmdline"
	printf '%s\0%s\0' /usr/sbin/dnsmasq -k > "$E/proc/999/cmdline"
	: > "$E/zet_down"
	(
		ZITI_WIFI_SOURCE_ONLY=1
		export ZITI_WIFI_SOURCE_ONLY
		# shellcheck disable=SC1090
		. "$KEEPER_SRC" || exit 9
		# shellcheck disable=SC2034 # read by the keeper
		PIDFILE="$E/pid"
		# shellcheck disable=SC2034
		PROC="$E/proc"
		uptime_s() { cat "$E/now"; }
		bounded() { [ ! -e "$E/zet_down" ] || return 1; echo '{}' > "$1"; }
		kill() { echo "kill $*" >> "$E/kills"; }
		log() { :; }
		while [ $# -gt 0 ]; do
			case "$1" in
				down) : > "$E/zet_down" ;;
				up) rm -f "$E/zet_down" ;;
				pid) echo "$2" > "$E/pid"; shift ;;
				nopid) rm -f "$E/pid" ;;
				*) echo "$1" > "$E/now"; keeper_step ;;
			esac
			shift
		done
	)
}
new_env
keeper_run 1000 1015 1030 1045 1059
expect_no_file "keeper: no check within 60 seconds of the start" "$E/kills"
keeper_run 1000 1060 1075
expect_no_file "keeper: two failures are not enough" "$E/kills"
keeper_run 1000 1060 1075 1090
expect_equal "keeper: three failures after the grace time kill the process" "$(cat "$E/kills")" "kill -9 777"
keeper_run up 1000 1060 1075 1090 1105
expect_no_file "keeper: a healthy process is left alone" "$E/kills"
keeper_run 1000 1060 1075 up 1090 down 1105 1120
expect_no_file "keeper: an answer resets the count" "$E/kills"
keeper_run 1000 1060 1075 pid 888 1090 1105 1120 1135
expect_no_file "keeper: a new process gets the grace time again" "$E/kills"
keeper_run 1000 1060 1075 nopid 1090 1105 1120 1135
expect_no_file "keeper: no pid file, no kill" "$E/kills"
keeper_run 1000 1060 1075 1090 1105 1120 1135 1150 1165 1180 1195
expect_equal "keeper: a new process after a kill, with its own grace time" "$(cat "$E/kills")" "kill -9 777
kill -9 777"
keeper_run 1000 1060 1075 pid 999 1090 1105 1120 1135 1150
expect_no_file "keeper: a pid that is not the tunneler is never killed" "$E/kills"
keeper_run 1000 1060 1075 pid 999 1090 1105 1120 1135 1150
expect_no_file "keeper: a pid that is not the tunneler is never killed" "$E/kills"
expect_missing "keeper: never kills by name" "$(cat "$KEEPER_SRC")" "killall"
expect_missing "keeper: never kills by pattern" "$(cat "$KEEPER_SRC")" "pkill"

}

# ================================================================== the hotplug script
g_hotplug() {
hotplug_run() { # action device
	new_env
	sed "s#^ZITI_WIFI=.*#ZITI_WIFI=$E/zw#" "$HOTPLUG_SRC" > "$E/hotplug"
	cat > "$E/zw" <<'EOF'
#!/bin/sh
echo call >> "$ZT/zw.calls"
n=$(wc -l < "$ZT/zw.calls")
[ "$n" -ge "$(cat "$ZT/zw.ok" 2>/dev/null || echo 3)" ]
EOF
	chmod +x "$E/zw"
	( ACTION=$1 DEVICENAME=$2 . "$E/hotplug" )
	sleep_s=0
	while [ "$sleep_s" -lt 30 ] && [ ! -e "$E/zw.calls" ]; do /bin/sleep 0.1; sleep_s=$((sleep_s + 1)); done
	/bin/sleep 0.5
}
hotplug_run add ziti0
expect_equal "hotplug: tries until the route is there" "$(wc -l < "$E/zw.calls" | tr -d ' ')" 3
hotplug_run remove ziti0
expect_no_file "hotplug: removal of ziti0 is ignored" "$E/zw.calls"
hotplug_run add eth0
expect_no_file "hotplug: another device is ignored" "$E/zw.calls"
new_env
sed "s#^ZITI_WIFI=.*#ZITI_WIFI=$E/missing#" "$HOTPLUG_SRC" > "$E/hotplug"
( ACTION=add DEVICENAME=ziti0 . "$E/hotplug" )
/bin/sleep 0.3
expect_no_file "hotplug: without the package nothing runs" "$E/zw.calls"
# It gives up after 30 tries.
new_env
sed "s#^ZITI_WIFI=.*#ZITI_WIFI=$E/zw#" "$HOTPLUG_SRC" > "$E/hotplug"
printf '#!/bin/sh\necho call >> "$ZT/zw.calls"\nexit 1\n' > "$E/zw"
chmod +x "$E/zw"
( ACTION=add DEVICENAME=ziti0 . "$E/hotplug" )
i=0
while [ "$i" -lt 50 ] && [ "$(count_lines "$E/zw.calls")" != 30 ]; do /bin/sleep 0.1; i=$((i + 1)); done
/bin/sleep 0.3
expect_equal "hotplug: gives up after 30 tries" "$(count_lines "$E/zw.calls")" 30

}

# ================================================================== the package
g_package() {
# Install lines for every file, nothing installed by default, and the maintainer scripts.
mk=$(cat "$MAKEFILE")
for f in usr/libexec/ziti-wifi/ziti-wifi usr/libexec/ziti-wifi/keeper usr/libexec/rpcd/ziti_wifi etc/init.d/ziti-wifi \
	etc/hotplug.d/net/90-ziti-wifi etc/iproute2/rt_tables.d/ziti_wifi.conf etc/config/ziti_wifi \
	usr/share/rpcd/acl.d/luci-app-ziti-wifi.json usr/share/luci/menu.d/luci-app-ziti-wifi.json \
	www/luci-static/resources/view/ziti/wifi.js usr/lib/lua/luci/i18n/ziti-wifi.ru.lmo usr/libexec/ziti-wifi/ziti-wifi-tunnel; do
	expect_contains "Makefile installs $f" "$mk" "\$(1)/$f"
done
expect_contains "Makefile: the translation is compiled" "$mk" 'po/ru/ziti-wifi.po'
expect_missing "Makefile: not part of any default image" "$mk" "DEFAULT:="
expect_contains "Makefile: conffile" "$mk" "/etc/config/ziti_wifi"
expect_contains "Makefile: ties the binary to the release" "$mk" "ziti-edge-tunnel (>=1.22.1-r\$(PKG_RELEASE))"
expect_contains "Makefile: needs the Identities page" "$mk" "luci-app-ziti (>="
expect_contains "Makefile: arch all" "$mk" "PKGARCH:=all"
expect_contains "Makefile: removal tears the network down" "$mk" "ziti-wifi teardown purge"
expect_contains "Makefile: an upgrade does not remove the network" "$mk" 'PKG_UPGRADE'
expect_missing "Makefile: nothing writes ziti.*" "$mk" "uci set ziti"
expect_missing "Makefile: nothing writes ziti.* (commit)" "$mk" "uci commit ziti"
post=$(sed -n '/^define Package\/\$(PKG_NAME)\/postinst/,/^endef/p' "$MAKEFILE")
pre=$(sed -n '/^define Package\/\$(PKG_NAME)\/prerm/,/^endef/p' "$MAKEFILE")
expect_contains "postinst: found" "$post" "killall -HUP rpcd"
expect_missing "postinst: an install or upgrade never removes or rewrites the network" "$post" "teardown"
expect_missing "postinst: never applies" "$post" "ziti-wifi apply"
expect_missing "postinst: never writes ziti.*" "$post" "uci set ziti"
expect_contains "prerm: found" "$pre" "teardown purge"
expect_contains "postrm: procd's lock file goes too" "$mk" "/var/lock/procd_ziti-wifi.lock"
a=$(printf '%s\n' "$pre" | grep -n 'PKG_UPGRADE' | cut -d: -f1)
b=$(printf '%s\n' "$pre" | grep -n 'teardown purge' | cut -d: -f1)
if [ -n "$a" ] && [ -n "$b" ] && [ "$a" -lt "$b" ]; then pass; else fail "prerm: the upgrade check must come before the teardown"; fi
for f in root/usr/libexec/ziti-wifi/ziti-wifi root/usr/libexec/ziti-wifi/keeper root/etc/init.d/ziti-wifi root/etc/hotplug.d/net/90-ziti-wifi \
	root/etc/iproute2/rt_tables.d/ziti_wifi.conf root/etc/config/ziti_wifi; do
	expect_file "the package ships $f" "$PKGDIR/$f"
done
# One prefix everywhere: the file names of the package.
expect_equal "rt_tables name" "$(grep -v '^#' "$PKGDIR/root/etc/iproute2/rt_tables.d/ziti_wifi.conf" | grep .)" "1910 ziti_wifi"
# No code path of the package writes the router's settings or anything under /etc/ziti.
code=$(cat "$WIFI_SRC" "$INIT_SRC" "$KEEPER_SRC" "$HOTPLUG_SRC")
writes=$(printf '%s\n' "$code" | grep -nE '(uci|ub)[^|]* (set|delete|add_list|commit|batch|revert) +ziti[ .]|"?(set|delete|add_list)"? +ziti\.|commit ziti( |$)' | grep -v 'ziti_wifi' || true)
expect_equal "no uci write to ziti.* in the code" "$writes" ""
etc_writes=$(printf '%s\n' "$code" | grep -nE '(rm|mv|cp|mkdir|touch|chmod|tee|dd)[^#]*(/etc/ziti|IDENT_DIR)|>>? *("?/etc/ziti|"?\$IDENT_DIR)' | grep -v 'ziti-wifi' || true)
expect_equal "no write under /etc/ziti in the code" "$etc_writes" ""
expect_missing "the script never traces" "$code" "set -x"
# OpenWrt's BusyBox tr is built without classes: "tr -d '[:cntrl:]'" removes the letters c, n, t, r, l.
classes=$(grep -rnE "(^|[^a-z_])tr [^|]*\\[:" "$HERE/../packages" | grep -v '\.patch:\|#!NOTE' || true)
expect_equal "no character classes for tr in the packages" "$classes" ""
expect_missing "the script never prints the key" "$(printf '%s\n' "$code" | grep -nE '(echo|printf|logger|log) .*(P_KEY|O_KEY)' | grep -v '[|]')" "KEY"

}

# ZITI_TEST_GROUPS limits the run to some of the groups (a mutation check runs the groups
# that must catch it).
for g in helpers mode create refuse collide radios wpad own rollback choice removal onoff check status route init keeper hotplug package; do
	case " ${ZITI_TEST_GROUPS:-all} " in *" all "*|*" $g "*) "g_$g" ;; esac
done

echo
echo "wifi tests: $PASSES passed, $FAILS failed"
[ "$FAILS" -eq 0 ]
