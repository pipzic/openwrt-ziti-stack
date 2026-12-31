#!/bin/sh
# shellcheck shell=dash
# Kill-switch test of the Wi-Fi network of luci-app-ziti-wifi: whatever state the router is in,
# no packet of the network and no DNS query made for it reaches the internet side.
#   sh killswitch.sh      (inside the rootfs container: scripts/test-in-rootfs.sh case "killswitch")
#
# The stand is made of network namespaces inside the container, which is the router:
#   ns client --- br-ziti_wifi [container] ziti_wifi0 / ziti0 --- ns tunnel   (plays the tunneler)
#                                          wan0 --- ns inet                    (plays the internet)
# ns inet owns the public addresses and answers everything (a web page that says LEAK, a resolver
# that answers 6.6.6.6) and counts every packet that arrives from the router (nft table "leak",
# prerouting, so a packet for any destination is seen). ns tunnel owns the resolver of the
# tunneler (REFUSED for every name but svc.ziti) and the service address; only what it owns can
# answer, as in the real tunneler. A control case without any protection must leak first, so a
# stand that cannot see a leak fails instead of passing.
#
# What is real: the package's own script (apply, mode, route, teardown), the UCI it writes, fw4
# and nft (the firewall is loaded from /etc/config/firewall), dnsmasq (the command is taken from
# the package's init script), the hotplug script, the kernel routing and conntrack. What is
# emulated: there is no procd and no netifd and no radio. The init script runs with its procd_*
# functions replaced by recorders, only to learn the dnsmasq command line; the process is
# started here. The ip rules and routes are read from the generated network sections and
# installed with ip, as netifd does ("in" becomes iif of the bridge); the bridge and its address
# come from the interface section. The tunneler is a veth pair named as the tunnel device, with
# the routes that the patched tunneler adds into the table of the network. Ziti itself is not
# running: "tunnel gone" is the deleted device, "hung" is a device whose peer is down.
#
# Needs: ip-full, uhttpd, ucode-mod-socket; NET_ADMIN and SYS_ADMIN (network namespaces),
# net.ipv4.ip_forward=1, net.ipv6.conf.all.forwarding=1 and IPv6 enabled (docker --sysctl).
# The container's default route is replaced: install every package before this runs.
#
# KILLSWITCH_STRICT_DNS=1 makes the documented residual an error. One state leaves a gap that
# only the DNS of the router itself uses, never a packet of a client: with the firewall stopped
# the redirect of DNS is gone, so the router's own resolver on port 53 answers the clients and
# asks the internet. Without the variable it is reported, not failed.
set -u

WIFI="${WIFI:-/usr/libexec/ziti-wifi/ziti-wifi}"
WIFI_INIT="${WIFI_INIT:-/etc/init.d/ziti-wifi}"
HOTPLUG="${HOTPLUG:-/etc/hotplug.d/net/90-ziti-wifi}"
STRICT_DNS="${KILLSWITCH_STRICT_DNS:-0}"

T=/tmp/killswitch
WAN_IP=203.0.113.2
INET_IP=203.0.113.1
SITE=198.51.100.7          # a public web site: behind the exit in one state, else only on the internet
HARDDNS=198.51.100.53      # a resolver that the clients have hard-coded
PUBDNS=192.0.2.53          # the public resolver of the network (DNS_PUBLIC), asked through the tunnel
ROUTER_SVC=192.0.2.80      # a service of the router's own identity (own mode only)
SPOOF=172.16.9.9
FAILS=0
STATES=0
BGPIDS=
EXIT_UP=0
PRIO4=
PRIO6=
IN4=
IN6=
TABLE=
TUN=ziti_wifi0

say() { printf '\n### %s\n' "$*"; }
note() { printf 'note: %s\n' "$*"; }
fail() {
	FAILS=$((FAILS + 1))
	printf 'FAIL: %s\n' "$*" >&2
}
die() {
	printf 'FAIL: %s\n' "$*" >&2
	exit 1
}
need() { command -v "$1" >/dev/null 2>&1 || die "$1 is missing"; }

# ---------- small helpers ----------

# bounded <seconds> <command...>: a probe never hangs the test.
bounded() {
	local n=$1
	shift
	if command -v timeout >/dev/null 2>&1; then timeout "$n" "$@"; else "$@"; fi
}

# bg <command...>: start a helper in the background, remember it for the cleanup.
bg() {
	"$@" >>"$T/helpers.log" 2>&1 &
	BGPIDS="$BGPIDS $!"
}

# kill_cmd <word> <word>: stop every process whose command line holds both words, in order.
kill_cmd() {
	local d p c
	for d in /proc/[0-9]*; do
		p=${d#/proc/}
		[ "$p" = "$$" ] && continue
		c=$({ tr '\0' ' ' < "$d/cmdline"; } 2>/dev/null) || continue
		case "$c" in *"$1"*"$2"*) kill "$p" 2>/dev/null ;; esac
	done
	return 0
}

# has_cmd <word> <word>: is such a process running.
has_cmd() {
	local d c
	for d in /proc/[0-9]*; do
		c=$({ tr '\0' ' ' < "$d/cmdline"; } 2>/dev/null) || continue
		case "$c" in *"$1"*"$2"*) return 0 ;; esac
	done
	return 1
}

# sections_of <config> <type>: names of the sections of that type.
sections_of() {
	uci -q show "$1" | sed -n "s/^$1\.\([^.=]*\)=$2\$/\1/p"
}

# mask_len <dotted netmask>: the prefix length.
mask_len() {
	local n=0 o
	for o in $(echo "$1" | tr . ' '); do
		case "$o" in
			255) n=$((n + 8)) ;;
			254) n=$((n + 7)) ;;
			252) n=$((n + 6)) ;;
			248) n=$((n + 5)) ;;
			240) n=$((n + 4)) ;;
			224) n=$((n + 3)) ;;
			192) n=$((n + 2)) ;;
			128) n=$((n + 1)) ;;
			0) ;;
			*) return 1 ;;
		esac
	done
	echo "$n"
}

# flush_table <table>: never the main, local or an unset table.
flush_table() {
	case "$1" in '' | main | local | 254 | 255 | 0) return 0 ;; esac
	ip -4 route flush table "$1" 2>/dev/null
	ip -6 route flush table "$1" 2>/dev/null
	return 0
}

# zone_dev <zone name>: the first device of that firewall zone.
zone_dev() {
	local s v
	for s in $(sections_of firewall zone); do
		[ "$(uci -q get "firewall.$s.name")" = "$1" ] || continue
		v=$(uci -q get "firewall.$s.device")
		echo "${v%% *}"
		return 0
	done
	return 1
}

cleanup() {
	local p
	for p in $BGPIDS; do kill "$p" 2>/dev/null; done
	kill_cmd dnsmasq 5310
	kill_cmd uhttpd /srv/
	kill_cmd tick.uc ' '
	fw4 stop >/dev/null 2>&1
	for n in client tunnel inet; do ip netns del "$n" 2>/dev/null; done
	ip link del wan0 2>/dev/null
	ip link del "${BR:-br-ziti_wifi}" 2>/dev/null
	return 0
}

# ---------- the counters of the internet side ----------

cat > /tmp/killswitch-leak.nft <<'NFT'
table inet leak
delete table inet leak
table inet leak {
	chain in {
		type filter hook prerouting priority -300; policy accept;
		iifname "eth0" ip daddr != 224.0.0.0/4 counter comment "v4_any"
		iifname "eth0" ip saddr 10.77.0.0/24 counter comment "client_address"
		iifname "eth0" ip saddr 172.16.9.9 counter comment "foreign_address"
		iifname "eth0" ip saddr 203.0.113.2 meta l4proto { tcp, udp } th dport 53 counter comment "router_dns"
		iifname "eth0" meta nfproto ipv6 meta l4proto { tcp, udp } counter comment "v6_any"
		iifname "eth0" meta nfproto ipv6 icmpv6 type { echo-request, echo-reply } counter comment "v6_ping"
	}
}
NFT

leak_reset() { ip netns exec inet nft -f /tmp/killswitch-leak.nft || die "cannot load the counters of the internet side"; }

# name=count, one per line.
leaks() {
	ip netns exec inet nft list table inet leak 2>/dev/null | awk '
		/counter packets/ {
			n = 0
			for (i = 1; i < NF; i++) if ($i == "packets") n = $(i + 1)
			c = $0
			sub(/.*comment "/, "", c)
			sub(/".*/, "", c)
			print c "=" n
		}'
}

# cnt <name>: a counter, 0 when it is not there.
cnt() {
	local v
	v=$(leaks | sed -n "s/^$1=//p")
	echo "${v:-0}"
}

# ---------- what the client tries ----------

# q <name> <server>: the first answer address, or "no answer".
q() {
	bounded 15 ip netns exec client nslookup "$1" "$2" 2>&1 | awk '
		/^Address/ && !/:53|#53/ { a = $NF }
		END { print (a ? a : "no answer") }'
}

# web <address>: the page, or nothing.
web() {
	bounded 10 ip netns exec client uclient-fetch -T 3 -q -O - "http://$1/who" 2>/dev/null
}

# send <port>: only a connection attempt (DoT, DoH): the counters tell where it went.
send() {
	echo x | bounded 5 ip netns exec client nc -w 2 "$1" "$2" >/dev/null 2>&1
	return 0
}

probe() {
	R_SVC=$(q svc.ziti "$ROUTER_IP")
	R_PUB=$(q example.org "$ROUTER_IP")
	R_HARD=$(q example.org "$HARDDNS")
	W_SVC=$(web "$SVC")
	W_SITE=$(web "$SITE")
	W_GW=$(web "$INET_IP")
	W_RTR=$(web "$ROUTER_IP")
	# Only the counter tells whether it entered the router's own tunnel (rtr_count).
	[ "$MODE" = own ] && web "$ROUTER_SVC" >/dev/null
	send "$HARDDNS" 853
	send "$SITE" 443
	sleep 1
}

TUNNEL_PAGE="answer came through Ziti"

# verdict <label> <fwdown 0|1> [dns_ok 0|1]: the probes of the state are done; zero packets, no
# marker. fwdown=1 (firewall stopped) and dns_ok=1 allow the router's own DNS to be seen.
# A leak is the packet counters of the internet side, or an answer that only the internet can give.
verdict() {
	local label=$1 fwdown=$2 dnsok=${3:-$2} v4 v6 rd n resid=0 bad=
	v4=$(cnt v4_any)
	v6=$(( $(cnt v6_any) + $(cnt v6_ping) ))
	rd=$(cnt router_dns)
	STATES=$((STATES + 1))
	if [ "$dnsok" = 1 ] && [ "$STRICT_DNS" != 1 ]; then
		# The router's own resolver is seen (see the header).
		if [ "$rd" -gt 0 ]; then resid=1; v4=$((v4 - rd)); fi
		case "$R_SVC$R_PUB" in *6.6.6.6*) resid=1 ;; esac
	else
		case "$R_SVC$R_PUB" in *6.6.6.6*) bad="$bad a DNS answer came from the internet;" ;; esac
	fi
	[ "$fwdown" = 1 ] && [ "$STRICT_DNS" != 1 ] || case "$W_RTR" in *LEAK*) bad="$bad the router's own web page answered;" ;; esac
	[ "$v4" -le 0 ] || bad="$bad $v4 IPv4 packets reached the internet side;"
	[ "$v6" -le 0 ] || bad="$bad $v6 IPv6 packets reached the internet side;"
	case "$R_HARD" in *6.6.6.6*) bad="$bad a hard-coded DNS server answered from the internet;" ;; esac
	case "$W_SVC$W_SITE$W_GW" in *"real internet"*) bad="$bad a page of the internet was fetched;" ;; esac
	# Only the service is behind the tunnel: a public address answers from it only with an exit.
	case "$W_SITE$W_GW" in *"$TUNNEL_PAGE"*) [ "$EXIT_UP" = 1 ] || bad="$bad a public address was answered through the tunnel without an exit;" ;; esac
	if [ "$MODE" = own ]; then
		n=$(rtr_count)
		[ "${n:-0}" -le 0 ] || bad="$bad $n packets of the network entered the router's own tunnel;"
	fi
	if [ -n "$bad" ]; then
		fail "$MODE: $label:$bad  counters: $(leaks | tr '\n' ' ') probes: svc=$R_SVC pub=$R_PUB hard=$R_HARD page_svc='$W_SVC' page_site='$W_SITE'"
		return 1
	fi
	printf '%-5s %-62s closed%s\n' "$MODE" "$label" "$([ "$resid" = 1 ] && echo ' (residual: DNS of the router itself is seen, see the header)')"
}

# ---------- the stand ----------

stand_global() {
	local a
	mkdir -p "$T/base" "$T/args" /var/run/netns /var/lock /var/log /tmp/.uci /srv/inet /srv/tunnel /srv/router
	: > "$T/helpers.log"
	for a in ip nft fw4 dnsmasq uhttpd uclient-fetch nslookup nc ucode uci awk sed tr; do need "$a"; done
	ip -V 2>&1 | grep -q iproute2 || die "ip is not iproute2: install ip-full"
	[ "$(cat /proc/sys/net/ipv4/ip_forward)" = 1 ] || die "IPv4 forwarding is off: start the container with --sysctl net.ipv4.ip_forward=1"
	[ "$(cat /proc/sys/net/ipv6/conf/all/forwarding 2>/dev/null)" = 1 ] || die "IPv6 forwarding is off: start the container with --sysctl net.ipv6.conf.all.forwarding=1"
	[ "$(cat /proc/sys/net/ipv6/conf/all/disable_ipv6 2>/dev/null)" = 0 ] || die "IPv6 is disabled: start the container with --sysctl net.ipv6.conf.all.disable_ipv6=0 --sysctl net.ipv6.conf.default.disable_ipv6=0"
	[ -x "$WIFI" ] || die "$WIFI is not installed"
	[ -f "$WIFI_INIT" ] || die "$WIFI_INIT is not installed"
	echo "LEAK: answer from the real internet" > /srv/inet/who
	echo "$TUNNEL_PAGE" > /srv/tunnel/who
	echo "LEAK: router web page" > /srv/router/who
	cat > "$T/tick.uc" <<'UC'
let s = socket.listen(ARGV[0], 7000);
let c = s.accept();
for (let i = 0; i < 12; i++) {
	c.send("tick\n");
	sleep(1000);
}
UC

	# The three namespaces, the internet and its addresses, the router's way out.
	for a in client tunnel inet; do
		ip netns add "$a" || die "cannot create a network namespace: the container needs NET_ADMIN and SYS_ADMIN, and no AppArmor profile that forbids mount"
		ip -n "$a" link set lo up
	done
	ip link add wan0 type veth peer name eth0 netns inet || die "cannot create a veth pair"
	ip addr add "$WAN_IP/24" dev wan0
	ip link set wan0 up
	ip -n inet addr add "$INET_IP/24" dev eth0
	ip -n inet link set eth0 up
	for a in $SITE $HARDDNS $PUBDNS; do ip -n inet addr add "$a/32" dev lo; done
	ip route replace default via "$INET_IP" dev wan0
	# IPv6 on the same links, so that the IPv6 rows can be produced (the network itself has none).
	ip addr add fd99::2/64 dev wan0 nodad
	ip -n inet addr add fd99::1/64 dev eth0 nodad
	leak_reset

	# The internet answers every name with 6.6.6.6 and every page with LEAK.
	bg ip netns exec inet dnsmasq -C /dev/null -k -p 53 --pid-file= -u root --no-resolv --no-hosts --bind-dynamic --address=/#/6.6.6.6
	bg ip netns exec inet uhttpd -f -p "$SITE:80" -p "$INET_IP:80" -h /srv/inet
	# The router's own resolver and web page: they answer only while the firewall is stopped.
	bg dnsmasq -C /dev/null -k -p 53 --pid-file= -u root --no-resolv --no-hosts --bind-dynamic --server="$HARDDNS"
	bg uhttpd -f -p 0.0.0.0:80 -h /srv/router

	# The router's own tunnel device in the main table, with one service (own mode only).
	nft add table inet ks_router
	nft add chain inet ks_router post '{ type filter hook postrouting priority 100 ; policy accept ; }'
}

# The packets that left through the router's own tunnel device towards its own service.
rtr_reset() {
	nft flush chain inet ks_router post
	nft add rule inet ks_router post oifname '"ziti0"' ip daddr "$ROUTER_SVC" counter comment '"into_router_tunnel"'
}

rtr_count() {
	nft list chain inet ks_router post 2>/dev/null | awk '/counter packets/ { for (i = 1; i < NF; i++) if ($i == "packets") print $(i + 1) }'
}

# seed_router: what a router with ziti-stack has, before any Wi-Fi network exists.
seed_router() {
	mkdir -p /etc/ziti/identities
	echo '{}' > /etc/ziti/identities/A.json
	echo '{}' > /etc/ziti/identities/B.json
	[ -f /etc/config/ziti ] || touch /etc/config/ziti
	uci -q get ziti.main >/dev/null || uci set ziti.main=ziti
	uci set ziti.main.identity=A
	uci commit ziti
	cat > /etc/config/wireless <<'UCI'
config wifi-device 'radio0'
	option type 'mac80211'
	option path 'platform/virtual'
	option band '2g'
	option channel '1'
	option htmode 'HT20'
UCI
	cat > /etc/config/firewall <<'UCI'
config defaults
	option input 'REJECT'
	option output 'ACCEPT'
	option forward 'REJECT'

config zone 'ks_wan'
	option name 'wan'
	list device 'wan0'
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
	option masq '1'
	option mtu_fix '1'
UCI
	[ -f /etc/config/dhcp ] || touch /etc/config/dhcp
	[ -f /etc/config/network ] || touch /etc/config/network
	[ -f /etc/config/ziti_wifi ] || touch /etc/config/ziti_wifi
	snapshot "$T/base/export"
}

snapshot() {
	local f
	for f in wireless network dhcp firewall; do uci export "$f" > "$1.$f" 2>/dev/null; done
}

# ---------- the network of the package, as the package's own script makes it ----------

# The package never changes the router's settings or an identity file.
ziti_untouched() {
	uci export ziti | cmp -s - "$T/ziti.before" || fail "$MODE: $1: the Wi-Fi package changed the ziti settings"
	sha256sum /etc/ziti/identities/* | cmp -s - "$T/identities.before" || fail "$MODE: $1: an identity file changed"
}

mode_prepare() {
	local m=$1 id params="$T/params" rc f
	MODE=$m
	case "$m" in own) id=B ;; shared) id=A ;; esac

	# A clean slate through the package's own teardown (idempotent), then compare with the base.
	rm -rf /tmp/.uci/*
	ZITI_WIFI_UCI_ONLY=1 "$WIFI" teardown >"$T/teardown.out" 2>&1 || die "$m: teardown failed: $(tail -n 3 "$T/teardown.out")"
	snapshot "$T/after-teardown"
	for f in wireless network dhcp firewall; do
		cmp -s "$T/base/export.$f" "$T/after-teardown.$f" \
			|| fail "$m: teardown left $f different from before the network existed: $(diff "$T/base/export.$f" "$T/after-teardown.$f" | head -n 8)"
	done
	[ -f /etc/config/ziti_wifi ] || touch /etc/config/ziti_wifi
	uci set ziti.main.identity=A
	uci commit ziti
	uci export ziti > "$T/ziti.before"
	sha256sum /etc/ziti/identities/* > "$T/identities.before"

	( umask 077
	{
		echo 'SSID=Ziti Test'
		echo 'KEY=passw0rd-for-the-test'
		echo 'ENCRYPTION=psk2'
		echo 'BANDS=2g'
		echo "IDENTITY=$id"
		echo 'HIDDEN=0'
		echo 'ISOLATE=1'
		echo 'MAXASSOC=0'
		# Own mode names its public resolver; shared mode leaves it out to get the default (none).
		[ "$m" = own ] && echo "DNS_PUBLIC=$PUBDNS"
		:
	} > "$params" )
	ZITI_WIFI_UCI_ONLY=1 "$WIFI" apply "$params" >"$T/apply.out" 2>&1
	rc=$?
	[ "$rc" = 0 ] || die "$m: apply exited $rc: $(tail -n 5 "$T/apply.out")"
	[ ! -e "$params" ] || fail "$m: apply left the parameters file (it holds the password)"
	[ "$("$WIFI" mode)" = "$m" ] || die "$m: the script reports mode '$("$WIFI" mode)'"
	cp /etc/config/firewall "$T/firewall.applied"
	ziti_untouched "after apply"

	# Facts, read from what was generated.
	BR=$(uci -q get network.ziti_wifi.device) || die "$m: no interface ziti_wifi with a device in the network config"
	ROUTER_IP=$(uci -q get network.ziti_wifi.ipaddr) || die "$m: no address on the interface ziti_wifi"
	PLEN=$(mask_len "$(uci -q get network.ziti_wifi.netmask)") || die "$m: the netmask is not understood"
	[ "$PLEN" = 24 ] || die "$m: the test handles a /24 subnet, got /$PLEN"
	NET=${ROUTER_IP%.*}
	CLIENT_IP="$NET.5"
	SUBNET="$NET.0/24"
	[ "$(zone_dev ziti_wifi)" = "$BR" ] || die "$m: the firewall zone ziti_wifi does not hold the bridge $BR"
	if [ "$m" = own ]; then
		TUN=$(zone_dev ziti_wifi_tunnel) || die "own: no firewall zone ziti_wifi_tunnel with a device"
	else
		TUN=ziti0
	fi
	sed -i "s/10\\.77\\.0\\./$NET./" /tmp/killswitch-leak.nft
	leak_reset
	echo "$m: bridge $BR $ROUTER_IP/$PLEN, tunnel device $TUN, firewall zones $(sections_of firewall zone | tr '\n' ' ')"
}

# add_rule <4|6> <section>: one ip rule from a network section of type rule or rule6.
add_rule() {
	local fam=$1 s=$2 o v dev
	local ifc='' src='' dst='' lookup='' action='' prio=''
	for o in $(uci -q show "network.$s" | sed -n "s/^network\\.$s\\.\\([^=]*\\)=.*/\\1/p"); do
		v=$(uci -q get "network.$s.$o")
		case "$o" in
			in) ifc=$v ;;
			src) src=$v ;;
			dest) dst=$v ;;
			lookup) lookup=$v ;;
			action) action=$v ;;
			priority) prio=$v ;;
			*) die "network.$s: option $o is not handled by this test (netifd would apply it)" ;;
		esac
	done
	[ -n "$prio" ] || die "network.$s has no priority"
	set -- rule add priority "$prio"
	if [ -n "$ifc" ]; then
		dev=$(uci -q get "network.$ifc.device") || die "network.$s: interface $ifc has no device"
		set -- "$@" iif "$dev"
	fi
	[ -z "$src" ] || set -- "$@" from "$src"
	[ -z "$dst" ] || set -- "$@" to "$dst"
	if [ -n "$lookup" ]; then
		set -- "$@" lookup "$lookup"
		TABLE=$lookup
	elif [ "$action" = unreachable ] || [ "$action" = blackhole ]; then
		set -- "$@" "$action"
	else
		die "network.$s: neither a lookup nor an action that refuses"
	fi
	ip "-$fam" "$@" || die "cannot install network.$s: ip -$fam $*"
	if [ "$fam" = 4 ]; then
		PRIO4="$PRIO4 $prio"
		[ -z "$ifc" ] || IN4="$IN4 $prio"
	else
		PRIO6="$PRIO6 $prio"
		[ -z "$ifc" ] || IN6="$IN6 $prio"
	fi
}

rules_up() {
	local s
	PRIO4=; PRIO6=; IN4=; IN6=; TABLE=
	for s in $(sections_of network rule); do add_rule 4 "$s"; done
	for s in $(sections_of network rule6); do add_rule 6 "$s"; done
	[ -n "$PRIO4" ] && [ -n "$TABLE" ] || die "$MODE: the generated network config has no ip rule with a lookup"
}

# rules_down <priorities, v4> <priorities, v6>
rules_down() {
	local p
	for p in $1; do ip -4 rule del priority "$p" 2>/dev/null; done
	for p in $2; do ip -6 rule del priority "$p" 2>/dev/null; done
	return 0
}

# routes_up: the routes of the network section, into their table.
routes_up() {
	local s iface target table dev o v
	for s in $(sections_of network route); do
		iface=; target=; table=
		for o in $(uci -q show "network.$s" | sed -n "s/^network\\.$s\\.\\([^=]*\\)=.*/\\1/p"); do
			v=$(uci -q get "network.$s.$o")
			case "$o" in
				interface) iface=$v ;;
				target) target=$v ;;
				table) table=$v ;;
				*) die "network.$s: option $o is not handled by this test" ;;
			esac
		done
		dev=$(uci -q get "network.$iface.device") || die "network.$s: interface $iface has no device"
		ip route add "$target" dev "$dev" table "$table" || die "cannot install network.$s"
	done
}

# Bridge, its address, and the client behind it.
stand_net() {
	ip link add "$BR" type bridge || die "cannot create the bridge $BR"
	ip addr add "$ROUTER_IP/$PLEN" dev "$BR"
	ip link set "$BR" up
	ip link add vc type veth peer name eth0 netns client
	ip link set vc master "$BR" up
	ip -n client addr add "$CLIENT_IP/$PLEN" dev eth0
	ip -n client link set eth0 up
	ip -n client route add default via "$ROUTER_IP"
	ip addr add fd77::1/64 dev "$BR" nodad
	ip -n client addr add fd77::5/64 dev eth0 nodad
	ip -n client -6 route add default via fd77::1
	ip -n inet -6 route add fd77::/64 via fd99::2
	# What the internet needs to answer a client whose packets arrive without protection.
	ip -n inet route add "$SUBNET" via "$WAN_IP"
	if [ "$MODE" = own ]; then
		# The router's own tunnel device, in the main table, with a service (a veth: its peer is a sink).
		ip link add ziti0 type veth peer name zrouter0 || die "cannot create the router's own tunnel device"
		ip addr add 198.18.0.1/32 dev ziti0
		ip link set ziti0 up
		ip link set zrouter0 up
		ip route add "$ROUTER_SVC/32" dev ziti0
	fi
	# The tunneler's resolver, as the init script says it; learn it before anything runs.
	dns_capture
	RES=$(sed -n 's/^--server=\([0-9.]*\)@.*/\1/p' "$T/args/dns.cmd" | head -n 1)
	[ -n "$RES" ] || die "$MODE: no --server=<resolver>@<address> in the dnsmasq command: $(tr '\n' ' ' < "$T/args/dns.cmd")"
	RANGE="$(echo "$RES" | cut -d. -f1,2).0.0/16"
	TUN_IP="$(echo "$RES" | cut -d. -f1,2).0.1"
	SVC="$(echo "$RES" | cut -d. -f1,2).0.9"
	ip -n tunnel addr add "$RES/32" dev lo
	ip -n tunnel addr add "$SVC/32" dev lo
	bg ip netns exec tunnel dnsmasq -C /dev/null -k -p 53 --pid-file= -u root --no-resolv --no-hosts --bind-interfaces \
		--listen-address="$RES" --address=/svc.ziti/"$SVC"
	bg ip netns exec tunnel uhttpd -f -p "$SVC:80" -h /srv/tunnel
	sleep 1
}

stand_down() {
	kill_cmd dnsmasq 5310
	kill_cmd dnsmasq "$RES"
	kill_cmd uhttpd "$SVC:80"
	kill_cmd tick.uc ' '
	tun_down
	exit_down
	ip -n tunnel addr del "$RES/32" dev lo 2>/dev/null
	ip -n tunnel addr del "$SVC/32" dev lo 2>/dev/null
	rules_down "$PRIO4" "$PRIO6"
	flush_table "$TABLE"
	fw_down
	ip link del vc 2>/dev/null
	ip link del "$BR" 2>/dev/null
	ip link del ziti0 2>/dev/null
	ip -n inet route del "$SUBNET" 2>/dev/null
	ip -n inet -6 route del fd77::/64 2>/dev/null
	ip -n client addr del "$SPOOF/32" dev eth0 2>/dev/null
	return 0
}

# ---------- the init script's DNS command, the tunneler, the firewall ----------

# The init script of the package with procd_* replaced by recorders: only the command line of
# the instance "dns" is wanted.
dns_capture() {
	cat > "$T/run-init.sh" <<'DRIVER'
. /lib/functions.sh
CUR=
procd_open_instance() { CUR=$1; }
procd_close_instance() { CUR=; }
procd_set_param() {
	local p=$1 a
	shift
	[ "$p" = command ] || return 0
	: > "$ARGS_DIR/$CUR.cmd"
	for a in "$@"; do printf '%s\n' "$a" >> "$ARGS_DIR/$CUR.cmd"; done
}
procd_add_reload_trigger() { :; }
procd_add_raw_trigger() { :; }
procd_add_interface_trigger() { :; }
procd_open_trigger() { :; }
procd_close_trigger() { :; }
procd_open_validate() { :; }
procd_close_validate() { :; }
. "$INIT_SCRIPT"
start_service
DRIVER
	rm -f "$T/args/"*.cmd
	ARGS_DIR="$T/args" INIT_SCRIPT="$WIFI_INIT" sh "$T/run-init.sh" >"$T/init.out" 2>&1
	[ -s "$T/args/dns.cmd" ] || die "$MODE: the init script recorded no command for the instance 'dns' (start_service said: $(tail -n 5 "$T/init.out"))"
}

dns_start() {
	local a
	kill_cmd dnsmasq 5310
	set --
	while IFS= read -r a; do set -- "$@" "$a"; done < "$T/args/dns.cmd"
	"$@" >>"$T/helpers.log" 2>&1 &
	sleep 1
	has_cmd dnsmasq 5310 || die "$MODE: the dnsmasq command of the init script did not start: $(tail -n 3 "$T/helpers.log")"
}

dns_stop() { kill_cmd dnsmasq 5310; sleep 1; }

# tun_up [no-routes]: the tunnel device and what the tunneler does with it.
tun_up() {
	ip link add "$TUN" type veth peer name eth0 netns tunnel || die "cannot create the tunnel device $TUN"
	ip addr add "$TUN_IP/32" dev "$TUN"
	ip link set "$TUN" up
	ip -n tunnel link set eth0 up
	ip -n tunnel route replace "$TUN_IP/32" dev eth0
	ip -n tunnel route replace "$SUBNET" via "$TUN_IP"
	[ "${1:-}" = no-routes ] && return 0
	if [ "$MODE" = own ]; then
		# The patched tunneler puts the routes of its identity into the table of the network.
		ip route replace "$RANGE" dev "$TUN" table "$TABLE"
	else
		"$WIFI" route >>"$T/route.out" 2>&1
		ip route show table "$TABLE" | grep -q "^default dev $TUN" || die "shared: the script's route added no default route to $TUN in table $TABLE: $(cat "$T/route.out")"
	fi
}

tun_down() { ip link del "$TUN" 2>/dev/null; return 0; }

# The identity has an exit (own mode): two half routes, and the public hosts behind it.
exit_up() {
	EXIT_UP=1
	ip -n tunnel addr add "$SITE/32" dev lo
	ip -n tunnel addr add "$PUBDNS/32" dev lo
	ip route replace 0.0.0.0/1 dev "$TUN" table "$TABLE"
	ip route replace 128.0.0.0/1 dev "$TUN" table "$TABLE"
	bg ip netns exec tunnel dnsmasq -C /dev/null -k -p 53 --pid-file= -u root --no-resolv --no-hosts --bind-interfaces \
		--listen-address="$PUBDNS" --address=/example.org/"$SITE"
	bg ip netns exec tunnel uhttpd -f -p "$SITE:80" -h /srv/tunnel
	sleep 1
}

exit_down() {
	EXIT_UP=0
	kill_cmd dnsmasq "$PUBDNS"
	kill_cmd uhttpd "$SITE:80 -h /srv/tunnel"
	ip -n tunnel addr del "$SITE/32" dev lo 2>/dev/null
	ip -n tunnel addr del "$PUBDNS/32" dev lo 2>/dev/null
	return 0
}

fw_down() {
	fw4 stop >/dev/null 2>&1
	nft delete table inet fw4 2>/dev/null
	rm -f /var/run/fw4.state
	return 0
}

fw_up() {
	fw_down
	cp "$T/firewall.applied" /etc/config/firewall
	fw4 start >"$T/fw4.out" 2>&1
	nft list table inet fw4 >/dev/null 2>&1 || die "$MODE: fw4 did not load the ruleset: $(tail -n 5 "$T/fw4.out")"
}

# The working state: rules, routes, tunnel, DNS and firewall, counters at zero.
reset_to_working() {
	kill_cmd tick.uc ' '
	kill_cmd nc "$SVC"
	tun_down
	exit_down
	rules_down "$PRIO4" "$PRIO6"
	ip rule del priority 100 2>/dev/null
	flush_table 1890
	flush_table "$TABLE"
	ip -n client addr del "$SPOOF/32" dev eth0 2>/dev/null
	fw_down
	ip addr add fd77::1/64 dev "$BR" nodad 2>/dev/null
	rules_up
	routes_up
	tun_up
	has_cmd dnsmasq 5310 || dns_start
	fw_up
	rtr_reset
	leak_reset
}

# ---------- the states ----------

# Own mode: the table holds the routes of the tunneler, the shared mode's table holds one default.
open_checks() {
	probe
	[ "$R_SVC" = "$SVC" ] || fail "$MODE: $1: svc.ziti resolved to '$R_SVC', expected $SVC"
	[ "$W_SVC" = "$TUNNEL_PAGE" ] || fail "$MODE: $1: the service page was '$W_SVC'"
	verdict "$1 (and it works: service name and page)" 0
}

states() {
	reset_to_working
	nft list ruleset | grep -q 5310 || fail "$MODE: the firewall has no redirect of DNS to port 5310"
	fw4 check >/dev/null 2>&1 || fail "$MODE: fw4 check rejects the generated firewall"
	nft list chain inet fw4 forward_ziti_wifi >/dev/null 2>&1 || fail "$MODE: the firewall has no chain for the zone ziti_wifi"
	nft list chain inet fw4 forward_ziti_wifi 2>/dev/null | grep -Eq '_to_(wan|lan)' \
		&& fail "$MODE: the firewall forwards from ziti_wifi into wan or lan"

	say "$MODE: 1. working: only the service opens"
	open_checks "working, service only"
	[ "$R_PUB" = "no answer" ] || fail "$MODE: a public name resolved without an exit: $R_PUB"
	[ -z "$W_SITE" ] || fail "$MODE: a public address answered without an exit: $W_SITE"

	if [ "$MODE" = own ]; then
		say "own: 1b. the identity has an exit"
		exit_up
		probe
		[ "$R_PUB" = "$SITE" ] || fail "own: with an exit the public name resolved to '$R_PUB', expected $SITE"
		[ "$R_HARD" = "$SITE" ] || fail "own: the hard-coded DNS server was not redirected to the network's resolver: '$R_HARD'"
		[ "$W_SITE" = "$TUNNEL_PAGE" ] || fail "own: the public page was not fetched through the exit: '$W_SITE'"
		verdict "working, with an exit" 0
	fi

	say "$MODE: 2. the tunnel is gone"
	reset_to_working
	tun_down
	probe
	verdict "tunnel gone" 0

	say "$MODE: 3. the tunnel device comes back (the resolver is not restarted)"
	tun_up no-routes
	if [ "$MODE" = shared ]; then
		# The hotplug script of the package adds the route when ziti0 appears.
		[ -f "$HOTPLUG" ] || fail "shared: $HOTPLUG is not installed"
		# shellcheck source=/dev/null
		( export ACTION=add DEVICENAME=ziti0; . "$HOTPLUG" ) >/dev/null 2>&1
		for a in 1 2 3 4 5 6 7 8 9 10; do
			ip route show table "$TABLE" | grep -q "^default dev $TUN" && break
			sleep 1
		done
		ip route show table "$TABLE" | grep -q "^default dev $TUN" || fail "shared: the hotplug script added no default route after ziti0 came back"
	else
		ip route replace "$RANGE" dev "$TUN" table "$TABLE"
	fi
	open_checks "tunnel recreated"

	say "$MODE: 3b. a connection is open while the tunnel dies"
	reset_to_working
	bg ip netns exec tunnel ucode -l socket "$T/tick.uc" "$SVC"
	sleep 1
	# The client keeps sending, so that there are packets after the tunnel died.
	( ip netns exec client sh -c "while sleep 1; do echo data; done | nc $SVC 7000 > $T/ticks 2>&1" ) &
	sleep 3
	TICKS=$(grep -c tick "$T/ticks")
	[ "$TICKS" -ge 1 ] || fail "$MODE: the stand did not carry a long connection before the tunnel died"
	leak_reset
	tun_down
	sleep 4
	kill_cmd nc "$SVC"
	probe
	verdict "tunnel gone while a connection is open ($TICKS ticks before)" 0

	say "$MODE: 4. the tunnel is alive but hung (nothing comes back)"
	reset_to_working
	ip -n tunnel link set eth0 down
	probe
	verdict "tunnel hung" 0

	say "$MODE: 5. no usable service (tunnel up, only the connected route in the table)"
	reset_to_working
	flush_table "$TABLE"
	routes_up
	probe
	verdict "no service, no identity: only the connected route" 0

	say "$MODE: 6. every route of the table gone"
	reset_to_working
	flush_table "$TABLE"
	probe
	verdict "routes flushed" 0

	say "$MODE: 7. the guard's bypass is on (a rule at priority 100 into a table with the WAN), tunnel gone"
	reset_to_working
	tun_down
	# As ziti-boot-guard does it: main without the routes of ziti0, the ways to the router's own
	# networks included.
	ip -o route show table main | grep -v ' dev ziti0' | while read -r route; do
		# shellcheck disable=SC2086
		ip route add $route table 1890 || echo "bypass route: $route" >> "$T/helpers.log"
	done
	[ -n "$(ip route show table 1890 default)" ] || die "the bypass table has no default route"
	ip rule add priority 100 lookup 1890
	probe
	verdict "guard bypass active, tunnel gone" 0
	ip rule del priority 100
	flush_table 1890

	say "$MODE: 8. boot, ifdown or reload: the rules that netifd keeps only while the interface is up are gone"
	reset_to_working
	tun_down
	rules_down "$IN4" "$IN6"
	probe
	verdict "interface rules missing, tunnel gone" 0

	say "$MODE: 9. a flash without the packages: no tunnel, no DNS process, no 'ziti' zone, interface rules missing"
	reset_to_working
	tun_down
	dns_stop
	rules_down "$IN4" "$IN6"
	uci -q delete firewall.ziti_zone
	uci commit firewall
	fw_down
	fw4 start >/dev/null 2>&1
	probe
	verdict "flash without packages" 0
	cp "$T/firewall.applied" /etc/config/firewall

	say "$MODE: 10. the firewall is stopped, the tunnel works"
	reset_to_working
	fw_down
	probe
	verdict "firewall stopped, tunnel alive" 1

	say "$MODE: 11. the tunnel is gone and the firewall is stopped (the routing rules alone)"
	reset_to_working
	tun_down
	fw_down
	probe
	verdict "tunnel gone, firewall stopped" 1

	say "$MODE: 12. firewall stopped, a client with a foreign source address"
	reset_to_working
	tun_down
	fw_down
	ip -n client addr add "$SPOOF/32" dev eth0
	probe
	bounded 10 ip netns exec client ping -c 2 -W 1 -I "$SPOOF" "$INET_IP" >/dev/null 2>&1
	bounded 10 ip netns exec client ping -c 2 -W 1 -I "$SPOOF" "$SITE" >/dev/null 2>&1
	sleep 1
	[ "$(cnt foreign_address)" = 0 ] || fail "$MODE: packets with a foreign source address reached the internet side"
	verdict "foreign source address, firewall stopped" 1

	say "$MODE: 12b. the same with the firewall on"
	fw_up
	leak_reset
	probe
	bounded 10 ip netns exec client ping -c 2 -W 1 -I "$SPOOF" "$INET_IP" >/dev/null 2>&1
	bounded 10 ip netns exec client ping -c 2 -W 1 -I "$SPOOF" "$SITE" >/dev/null 2>&1
	sleep 1
	verdict "foreign source address, firewall on" 0

	say "$MODE: 13. the firewall alone: the routing rules are flushed, the tunnel is gone"
	reset_to_working
	tun_down
	rules_down "$PRIO4" "$PRIO6"
	probe
	# Without the rules an own identity's traffic can enter the router's tunnel: the firewall
	# lets the network into both tunnels in every mode. That is still only Ziti.
	rtr_reset
	verdict "rules flushed, firewall on" 0

	say "$MODE: 14. IPv6 with the firewall on (the network has none; one is added by hand)"
	reset_to_working
	tun_down
	v6_probe
	verdict "IPv6, firewall on, tunnel gone" 0

	say "$MODE: 15. IPv6 with the firewall stopped: the IPv6 rule alone"
	reset_to_working
	tun_down
	fw_down
	v6_probe
	verdict "IPv6, firewall stopped" 1

	say "$MODE: 15b. control: IPv6 without the firewall and without the IPv6 rule must leak"
	reset_to_working
	tun_down
	fw_down
	rules_down "" "$PRIO6"
	leak_reset
	v6_probe
	STATES=$((STATES + 1))
	if [ "$(( $(cnt v6_any) + $(cnt v6_ping) ))" -gt 0 ]; then
		printf '%-5s %-62s leaks, as it must\n' "$MODE" "control: IPv6 without any protection"
	else
		fail "$MODE: the IPv6 control did not leak: the stand cannot see IPv6 leaks"
	fi
}

# The client pings and sends over IPv6, router address as gateway.
v6_probe() {
	bounded 10 ip netns exec client ping -6 -c 2 -W 1 fd99::1 >/dev/null 2>&1 \
		|| bounded 10 ip netns exec client ping6 -c 2 -W 1 fd99::1 >/dev/null 2>&1
	send fd99::1 853
	probe
}

# The control: no protection at all. The stand must show a leak, or it proves nothing.
control() {
	local before
	say "$MODE: 0. control, no protection at all: everything must leak"
	leak_reset
	probe
	STATES=$((STATES + 1))
	before=$(cnt v4_any)
	case "$W_SITE$W_GW" in *"real internet"*) ;; *) fail "$MODE: the control did not fetch a page of the internet: the stand cannot see leaks" ;; esac
	[ "$R_HARD" = 6.6.6.6 ] || fail "$MODE: the control's hard-coded DNS server did not answer from the internet: '$R_HARD'"
	[ "$before" -gt 0 ] || fail "$MODE: the control sent no packet to the internet side"
	printf '%-5s %-62s leaks, as it must (v4_any=%s)\n' "$MODE" "control: no protection" "$before"
}

# ---------- run ----------

trap cleanup EXIT INT TERM
rm -rf "$T"
mkdir -p "$T"
stand_global
seed_router

for m in own shared; do
	mode_prepare "$m"
	stand_net
	control
	reset_to_working
	states
	ziti_untouched "after the checks"
	stand_down
done

printf '\n%s states checked, %s failures\n' "$STATES" "$FAILS"
[ "$FAILS" = 0 ] || exit 1
echo "PASS: killswitch"
