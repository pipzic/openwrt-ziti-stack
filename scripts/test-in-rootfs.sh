#!/bin/sh
# shellcheck shell=dash
# One test case, run inside a fresh, disposable OpenWrt rootfs container.
#   test-in-rootfs.sh <case> <release>
#
# The container is not a booted router: there is no procd, ubus, or tunnel.
set -eu

test_case="$1"
release="$2"
ARCH=aarch64_cortex-a53
FEED="/feed/$release/$ARCH"

fail() {
	echo "FAIL: $*" >&2
	exit 1
}

# Prepare what a boot would have created. The armsr image is aarch64_generic;
# adding the second architecture lets it accept this feed's packages.
prepare() {
	mkdir -p /var/lock /var/run /var/log /tmp/.uci
	printf 'aarch64_generic\n%s\n' "$ARCH" > /etc/apk/arch
	# The cases of one release share what the first one (fetch) has downloaded.
	if [ -d /apk-cache ]; then ln -sfn /apk-cache /etc/apk/cache; fi
}

use_feed() {
	echo "$1/packages.adb" > /etc/apk/repositories.d/openwrt-ziti-stack.list
}

trust_feed() {
	cp /feed/openwrt-ziti-stack.pem /etc/apk/keys/
}

# The OpenWrt download server drops a transfer now and then. Every try goes on with what
# is still missing.
retry() {
	local n=0
	until "$@"; do
		n=$((n + 1))
		[ "$n" -lt 20 ] || return 1
		echo "failed, trying again ($n): $*"
		sleep 5
	done
}

expect_equal() {
	[ "$2" = "$3" ] || fail "$1: expected '$3', got '$2'"
}

# check_update answers at once and leaves its result to job_status.
check_update() {
	local i=0 st
	/usr/libexec/rpcd/ziti call check_update </dev/null >/dev/null
	while [ "$i" -lt 180 ]; do
		st="$(/usr/libexec/rpcd/ziti call job_status </dev/null)"
		if [ "$(echo "$st" | jsonfilter -e '@.running')" != true ]; then
			echo "$st" | jsonfilter -e '@.result'
			return
		fi
		sleep 1
		i=$((i + 1))
	done
	fail "check_update did not finish: $st; $(ls -l /var/run/ziti-job 2>&1 | tr '\n' ' '); $(ps 2>&1 | tr '\n' ' ')"
}

# The check refreshes every repository of the router, so a transfer that the OpenWrt server breaks
# fails it too. Leaves the answer in $result.
check_update_answers() {
	result="$(check_update)"
	[ -n "$(echo "$result" | jsonfilter -e '@.installed')" ]
}

# Everything the other cases install, with many tries: the OpenWrt server breaks transfers.
case_fetch() {
	[ -d /apk-cache ] || fail "no /apk-cache to download into"
	prepare
	trust_feed
	use_feed "$FEED"
	retry apk update
	retry apk cache download --add-dependencies ziti-edge-tunnel luci-app-ziti luci-app-ziti-wifi uhttpd ucode-mod-socket ip-full
}

case_install() {
	prepare
	trust_feed
	use_feed "$FEED"
	retry apk update
	retry apk add --no-scripts ziti-edge-tunnel luci-app-ziti

	ziti-edge-tunnel version
	curl --version >/dev/null || fail "curl is missing"
	[ -f /www/luci-static/resources/view/ziti/status.js ] || fail "LuCI views are missing"
	[ -s /usr/lib/lua/luci/i18n/ziti.ru.lmo ] || fail "the translation is missing"
	/usr/libexec/ziti-boot-guard identities | jsonfilter -e '@' >/dev/null || fail "guard identities"
	/usr/libexec/rpcd/ziti list | jsonfilter -e '@.set_identity' >/dev/null || fail "rpcd set_identity"

	/usr/libexec/rpcd/ziti list | jsonfilter -e '@.check_update' >/dev/null || fail "rpcd list"
	retry check_update_answers || fail "check_update reports no installed version: $result"
	echo "$result"
	expect_equal "feed in check_update" "$(echo "$result" | jsonfilter -e '@.feed')" "$FEED/packages.adb"

	# The mixed-architecture database must stay usable for later commands.
	apk list -I ziti-edge-tunnel | grep -q '^ziti-edge-tunnel-' || fail "apk lost the installed package"

	# The Wi-Fi package is optional: the two above did not pull it in, nothing depends on it, and
	# the feed has it. It comes only when asked for by name (install.sh passes the names to apk).
	apk info -e luci-app-ziti-wifi >/dev/null 2>&1 && fail "luci-app-ziti-wifi was installed without being asked for"
	apk info -R ziti-edge-tunnel luci-app-ziti | grep -q 'wifi' && fail "a default package depends on luci-app-ziti-wifi: $(apk info -R ziti-edge-tunnel luci-app-ziti)"
	apk list luci-app-ziti-wifi | grep -q '^luci-app-ziti-wifi-' || fail "the feed has no luci-app-ziti-wifi"
	retry apk add --no-scripts luci-app-ziti-wifi
	apk info -e luci-app-ziti-wifi >/dev/null || fail "luci-app-ziti-wifi is not installed after apk add"
	apk info -R luci-app-ziti-wifi | grep -v ' depends on' | grep -q 'ziti-edge-tunnel' || fail "luci-app-ziti-wifi does not depend on ziti-edge-tunnel"
	apk info -R luci-app-ziti-wifi | grep -v ' depends on' | grep -q 'luci-app-ziti' || fail "luci-app-ziti-wifi does not depend on luci-app-ziti"
	for f in /usr/libexec/ziti-wifi/ziti-wifi /etc/init.d/ziti-wifi /usr/libexec/rpcd/ziti_wifi; do
		[ -x "$f" ] || fail "$f is missing or not executable"
		sh -n "$f" || fail "syntax error in $f"
	done
	for f in /usr/libexec/ziti-wifi/keeper /etc/hotplug.d/net/90-ziti-wifi; do
		[ -e "$f" ] && { sh -n "$f" || fail "syntax error in $f"; }
	done
	[ -f /www/luci-static/resources/view/ziti/wifi.js ] || fail "the Wi-Fi LuCI view is missing"
	[ -s /usr/lib/lua/luci/i18n/ziti-wifi.ru.lmo ] || fail "the Wi-Fi translation is missing"
	[ -s /etc/iproute2/rt_tables.d/ziti_wifi.conf ] || fail "the routing table name file of the Wi-Fi is missing"
	for f in /usr/share/rpcd/acl.d/luci-app-ziti-wifi.json /usr/share/luci/menu.d/luci-app-ziti-wifi.json; do
		jsonfilter -i "$f" -e '@' >/dev/null || fail "$f is not valid JSON"
	done
	/usr/libexec/rpcd/ziti_wifi list | jsonfilter -e '@.apply' >/dev/null || fail "rpcd ziti_wifi list has no apply"
	# Installing it changes nothing of the router's identity: the files of the router's packages.
	[ -z "$(uci -q get ziti.main.identity)" ] || fail "installing the Wi-Fi package set ziti.main.identity"

	# apk only warns about an untrusted index, so the update check must report it.
	rm /etc/apk/keys/openwrt-ziti-stack.pem
	result="$(check_update)"
	echo "$result"
	expect_equal "check_update without the key" "$(echo "$result" | jsonfilter -e '@.error.code')" update_failed
}

case_wrong_key() {
	local package
	prepare
	# Our key stays out: only OpenWrt's own key is trusted.
	use_feed "$FEED"
	apk update || true
	for package in ziti-edge-tunnel luci-app-ziti luci-app-ziti-wifi; do
		if apk add --no-scripts "$package"; then
			fail "installed $package from an index signed by an untrusted key"
		fi
		# Prove the failure came from trust, not from an unreadable index.
		apk --allow-untrusted list "$package" | grep -q "^$package-" \
			|| fail "the index was not readable for $package, so the check proved nothing"
	done
}

case_tampered() {
	local package
	prepare
	trust_feed
	mkdir -p /tmp/feed
	cp "$FEED"/* /tmp/feed/
	for package in /tmp/feed/ziti-edge-tunnel-*.apk; do
		printf 'tampered' >> "$package"
	done
	use_feed /tmp/feed
	retry apk update
	apk list ziti-edge-tunnel | grep -q '^ziti-edge-tunnel-' \
		|| fail "the index was not readable, so the check proved nothing"
	if apk add --no-cache --no-scripts ziti-edge-tunnel; then
		fail "installed a modified package"
	fi
	if apk list -I ziti-edge-tunnel | grep -q '^ziti-edge-tunnel-'; then
		fail "a modified package is recorded as installed"
	fi

	# The same for the optional package alone: its dependencies are intact, it is not.
	mkdir -p /tmp/feed-wifi
	cp "$FEED"/* /tmp/feed-wifi/
	for package in /tmp/feed-wifi/luci-app-ziti-wifi-*.apk; do
		printf 'tampered' >> "$package"
	done
	use_feed /tmp/feed-wifi
	retry apk update
	apk list luci-app-ziti-wifi | grep -q '^luci-app-ziti-wifi-' \
		|| fail "the index was not readable, so the check proved nothing (luci-app-ziti-wifi)"
	if apk add --no-cache --no-scripts luci-app-ziti-wifi; then
		fail "installed a modified luci-app-ziti-wifi"
	fi
	if apk list -I luci-app-ziti-wifi | grep -q '^luci-app-ziti-wifi-'; then
		fail "a modified luci-app-ziti-wifi is recorded as installed"
	fi
}

# The built binary carries every patch: static scan of the file from the feed, and the
# tunneler run without an identity (scripts/test-binary.sh explains each check).
case_binary() {
	prepare
	trust_feed
	use_feed "$FEED"
	retry apk update
	# ucode-mod-socket (official feed) plays a controller that never answers.
	retry apk add --no-scripts ziti-edge-tunnel ucode-mod-socket
	set -- "$FEED"/ziti-edge-tunnel-*.apk
	[ -f "$1" ] || fail "no ziti-edge-tunnel package in $FEED"
	/bin/sh /test/test-binary.sh --runtime --expect-version "${ZET_VERSION:?ZET_VERSION is not set}" "$1"
}

# The unit tests of the guard and init script under BusyBox ash, with OpenWrt's jsonfilter.
case_guard_unit() {
	prepare
	USE_REAL_JSONFILTER=1 /bin/sh /repo/tests/guard.sh
}

# The maintainer scripts, run for real: install both packages with their scripts, check what
# setup creates, seed what the watchdog would have added, remove the packages and check that
# nothing but what docs/changes.md says stays. Scripts are the ones apk stored from the package, not
# the source files. The container has no procd and no ubusd, and the scripts need neither to
# reach this point:
#  - procd_* in the init scripts and "ubus call" fail at once ("Connection failed") and are
#    not fatal: default_postinst's "start" and the scripts' own "restart", "reload" and "stop"
#    of ziti-guard, ziti-edge-tunnel, dnsmasq and firewall do nothing, and every call of the
#    guard to them discards its output. So no watchdog runs and the tunneler is not started;
#    no stub is needed, and none is used.
#  - fw4 cannot read the interfaces without ubus, so "firewall reload" loads no ruleset.
#    The UCI side of the firewall (zone, forwardings, include) is real and is what is compared.
#  - uci is real. A /tmp/.uci directory is made by prepare. dnsmasq is not running, so its
#    restart does nothing; its UCI options are what setup and uninstall change.
#  - The watchdog never ran, so it left no bypass and no replies include. They are seeded
#    below, in the form the guard writes them (the marker "<table> <priority>" in
#    /var/run/ziti-bypass, a routing rule, the terminal route of the table, the include section
#    and its file, the cached service names and prefixes). That needs NET_ADMIN (scripts/test.sh).
# The optional Wi-Fi package is installed, used and removed in the middle (lifecycle_wifi).
# A compared /etc/config file is not byte for byte: uci rewrites a committed file without the
# comments of the default one, so the comparison is "uci export".
case_lifecycle() {
	local s f found
	prepare
	trust_feed
	use_feed "$FEED"
	retry apk update

	# Before: /etc/config as the image has it, the routing rules, and the tables used.
	[ -s /etc/config/firewall ] && [ -s /etc/config/dhcp ] || fail "the image has no firewall or dhcp config"
	uci -q show firewall | grep -q "\.name='lan'" || fail "the image's firewall has no lan zone"
	uci -q show firewall | grep -q "\.name='ziti'" && fail "the image already has a ziti zone"
	mkdir -p /tmp/lifecycle
	cp -R /etc/config /tmp/lifecycle/config
	uci export firewall > /tmp/lifecycle/firewall.before
	uci export dhcp > /tmp/lifecycle/dhcp.before
	ip -4 rule show > /tmp/lifecycle/rules4.before
	ip -6 rule show > /tmp/lifecycle/rules6.before
	ip -4 rule show | grep -q 'lookup 189[0-2]' && fail "the image already uses table 1890 to 1892"

	# Download first, install then: a transfer that breaks during the installation would leave
	# a dependency out while the scripts already run.
	if [ ! -d /apk-cache ]; then
		mkdir -p /var/cache/apk
		ln -sfn /var/cache/apk /etc/apk/cache
	fi
	retry apk cache download --add-dependencies ziti-edge-tunnel luci-app-ziti luci-app-ziti-wifi
	# One try: a second one would hide a script that failed.
	apk add ziti-edge-tunnel luci-app-ziti
	apk info -e ziti-edge-tunnel luci-app-ziti >/dev/null || fail "the packages are not installed"

	# The scripts that apk stored must parse.
	mkdir /tmp/lifecycle/scripts
	[ -f /lib/apk/db/scripts.tar.gz ] || fail "apk kept no scripts: they did not run, or apk stores them elsewhere"
	tar -xzf /lib/apk/db/scripts.tar.gz -C /tmp/lifecycle/scripts
	found=0
	for f in /tmp/lifecycle/scripts/*; do
		[ -f "$f" ] || continue
		sh -n "$f" || fail "syntax error in $f"
		case "$f" in *ziti-edge-tunnel-*post-install|*ziti-edge-tunnel-*pre-deinstall) found=$((found + 1)) ;; esac
	done
	[ "$found" = 2 ] || fail "expected the post-install and pre-deinstall scripts of ziti-edge-tunnel, found $found of them: $(ls /tmp/lifecycle/scripts)"

	# What setup must have created.
	uci -q show firewall | grep -q "\.name='ziti'" || fail "setup created no firewall zone ziti"
	found=
	for s in $(uci -q show firewall | sed -n 's/^firewall\.\([^.=]*\)=forwarding$/\1/p'); do
		[ "$(uci -q get "firewall.$s.src")" = lan ] && [ "$(uci -q get "firewall.$s.dest")" = ziti ] && found=1
	done
	[ -n "$found" ] || fail "setup created no forwarding from lan into ziti"
	[ -f /etc/config/ziti ] || fail "the package left no /etc/config/ziti"
	expect_equal "dnsmasq strictorder after setup" "$(uci -q get 'dhcp.@dnsmasq[0].strictorder')" 1
	grep -q '^ziti:' /etc/group || fail "the ziti group was not created"
	ls /etc/rc.d/S*ziti-guard >/dev/null 2>&1 || fail "ziti-guard is not enabled"
	# The file list of the packages, for the check after the removal.
	apk info -L ziti-edge-tunnel luci-app-ziti | grep -v ' contains:$' | grep . | sed 's#^/*#/#' > /tmp/lifecycle/files
	[ "$(wc -l < /tmp/lifecycle/files)" -gt 10 ] || fail "apk lists too few files of the packages: $(cat /tmp/lifecycle/files)"

	# The optional Wi-Fi package, installed, used and removed on top of this state.
	lifecycle_wifi

	# What the watchdog would have added (see the comment above the case).
	ip rule add priority 100 lookup 1890 || fail "cannot add a routing rule (NET_ADMIN is missing)"
	ip route add unreachable default metric 4294967295 table 1890 || fail "cannot add a route to table 1890"
	echo '1890 100' > /var/run/ziti-bypass
	printf '%s\n' "set firewall.ziti_replies=include" "set firewall.ziti_replies.type='nftables'" \
		"set firewall.ziti_replies.path='/etc/ziti/fw4-replies.nft'" "set firewall.ziti_replies.position='table-post'" \
		"commit firewall" | uci -q batch
	echo '# seeded by the lifecycle test' > /etc/ziti/fw4-replies.nft
	echo seed.example.org > /etc/ziti/service-names
	echo '-4 192.0.2.0/24' > /etc/ziti/service-prefixes
	echo '{}' > /etc/ziti/identities/seed.json

	apk del ziti-edge-tunnel luci-app-ziti
	apk info -e ziti-edge-tunnel luci-app-ziti >/dev/null 2>&1 && fail "the packages are still installed"

	# Back to the start: the two config files, rules, tables and the firewall.
	uci export firewall > /tmp/lifecycle/firewall.after
	uci export dhcp > /tmp/lifecycle/dhcp.after
	cmp -s /tmp/lifecycle/firewall.before /tmp/lifecycle/firewall.after \
		|| fail "firewall config differs after removal: $(grep -vxFf /tmp/lifecycle/firewall.before /tmp/lifecycle/firewall.after | head -n 20) (missing: $(grep -vxFf /tmp/lifecycle/firewall.after /tmp/lifecycle/firewall.before | head -n 20))"
	cmp -s /tmp/lifecycle/dhcp.before /tmp/lifecycle/dhcp.after \
		|| fail "dhcp config differs after removal: $(grep -vxFf /tmp/lifecycle/dhcp.before /tmp/lifecycle/dhcp.after | head -n 20) (missing: $(grep -vxFf /tmp/lifecycle/dhcp.after /tmp/lifecycle/dhcp.before | head -n 20))"
	ip -4 rule show > /tmp/lifecycle/rules4.after
	ip -6 rule show > /tmp/lifecycle/rules6.after
	cmp -s /tmp/lifecycle/rules4.before /tmp/lifecycle/rules4.after || fail "IPv4 routing rules left: $(cat /tmp/lifecycle/rules4.after)"
	cmp -s /tmp/lifecycle/rules6.before /tmp/lifecycle/rules6.after || fail "IPv6 routing rules left: $(cat /tmp/lifecycle/rules6.after)"
	for f in 1890 1891 1892; do
		[ -z "$(ip -4 route show table "$f" 2>/dev/null)" ] || fail "routes left in table $f: $(ip -4 route show table "$f")"
		[ -z "$(ip -6 route show table "$f" 2>/dev/null)" ] || fail "IPv6 routes left in table $f"
	done
	if nft list ruleset 2>/dev/null | grep -qi ziti; then
		fail "nft rules or tables of the package are left: $(nft list ruleset | grep -i ziti | head -n 5)"
	fi
	ls /etc/rc.d/*ziti* >/dev/null 2>&1 && fail "init links left in /etc/rc.d: $(ls /etc/rc.d/*ziti*)"

	# Every file of the packages is gone, except the settings and the identities that stay.
	while IFS= read -r f; do
		case "$f" in /etc/config/ziti|/etc/ziti/identities/*) continue ;; esac
		[ -e "$f" ] || [ -L "$f" ] && fail "a file of the packages is left: $f"
	done < /tmp/lifecycle/files
	# BusyBox find has no -mindepth.
	found="$(find /etc/ziti | grep -v -e '^/etc/ziti$' -e '^/etc/ziti/identities' || true)"
	[ -z "$found" ] || fail "files under /etc/ziti outside identities are left: $found"
	[ -f /etc/ziti/identities/seed.json ] || fail "an identity was removed with the package"
	[ ! -e /etc/ziti/dns.saved ] || fail "/etc/ziti/dns.saved is left"
	echo "ok: lifecycle (install, setup, removal)"
}

# What the Wi-Fi package leaves behind: nothing. ziti-edge-tunnel and luci-app-ziti are installed
# (by case_lifecycle), identities and a router choice are the user's. The package is installed
# WITH its scripts, the network is made by the package's own script, the package is removed
# alone, and every file the others own must be as it was before the Wi-Fi package came.
#  - The script runs with ZITI_WIFI_UCI_ONLY=1: it validates, writes and commits the UCI files
#    and does nothing else (no reload, no start, no radio or wpad probe: there is no netifd,
#    procd, ubus or radio here). The network section is a real radio-less one: a wifi-device
#    is seeded, as a router with a Wi-Fi chip has it.
#  - The identity of the Wi-Fi is the router's own (shared mode), so "ziti-wifi route" can add
#    its default route to table 1910 on a veth device ziti0, which stands for the tunnel.
#  - Not emulated: netifd (it would remove the ip rules and the bridge on a reload, so none are
#    seeded; the rules are compared only to show that nothing added any) and the processes
#    (procd starts none here; the check is that none is left).
lifecycle_wifi() {
	local d=/tmp/lifecycle/wifi f found
	mkdir -p "$d"
	cat > /etc/config/wireless <<'UCI'
config wifi-device 'radio0'
	option type 'mac80211'
	option path 'platform/virtual'
	option band '2g'
	option channel '1'
	option htmode 'HT20'
UCI
	[ -f /etc/config/network ] || touch /etc/config/network
	echo '{}' > /etc/ziti/identities/router.json
	echo '{}' > /etc/ziti/identities/other.json
	uci set ziti.main.identity=router
	uci commit ziti

	# Before the Wi-Fi package: the settings of everyone else.
	for f in wireless network dhcp firewall ziti; do uci export "$f" > "$d/$f.before"; done
	cp /etc/config/ziti "$d/ziti.file.before"
	sha256sum /etc/ziti/identities/* > "$d/identities.before"
	ip -4 rule show > "$d/rules4.before"
	ip -6 rule show > "$d/rules6.before"
	ls /etc/rc.d > "$d/rc.before"
	find /etc/ziti | sort > "$d/etcziti.before"

	apk add luci-app-ziti-wifi
	apk info -e luci-app-ziti-wifi >/dev/null || fail "luci-app-ziti-wifi is not installed"
	apk info -L luci-app-ziti-wifi | grep -v ' contains:$' | grep . | sed 's#^/*#/#' > "$d/files"
	[ "$(wc -l < "$d/files")" -gt 5 ] || fail "apk lists too few files of luci-app-ziti-wifi: $(cat "$d/files")"
	[ -f /etc/config/ziti_wifi ] || fail "installation did not create /etc/config/ziti_wifi"
	expect_equal "ziti.main.identity after the Wi-Fi install" "$(uci -q get ziti.main.identity)" router
	# Nothing under /etc/ziti or in the ziti settings changed by the installation.
	cmp -s /etc/config/ziti "$d/ziti.file.before" || fail "installing the Wi-Fi package changed /etc/config/ziti"
	sha256sum /etc/ziti/identities/* | cmp -s - "$d/identities.before" || fail "installing the Wi-Fi package changed an identity file"

	# Create the network.
	ip link add ziti0 type veth peer name zsink0 || fail "cannot add a veth device (NET_ADMIN is missing)"
	ip addr add 198.18.0.1/32 dev ziti0
	ip link set ziti0 up
	ip link set zsink0 up
	( umask 077
	printf '%s\n' 'SSID=Ziti Lifecycle' 'KEY=lifecycle-test-password' 'ENCRYPTION=psk2' 'BANDS=2g' \
		'IDENTITY=router' 'HIDDEN=0' 'ISOLATE=1' 'MAXASSOC=0' > "$d/params" )
	ZITI_WIFI_UCI_ONLY=1 /usr/libexec/ziti-wifi/ziti-wifi apply "$d/params" > "$d/apply.out" 2>&1 \
		|| fail "the script could not create the network: $(tail -n 3 "$d/apply.out")"
	expect_equal "mode of the created network" "$(/usr/libexec/ziti-wifi/ziti-wifi mode)" shared
	/usr/libexec/ziti-wifi/ziti-wifi route
	# The network exists: every file it is made of has a section of the package.
	for f in wireless network dhcp firewall; do
		uci export "$f" | grep -q 'ziti_wifi' || fail "the network left no ziti_wifi section in $f"
	done
	[ -n "$(ip route show table 1910)" ] || fail "table 1910 has no route, so the check that it is removed would prove nothing"
	found="$(find /etc/ziti | sort | grep -vxFf "$d/etcziti.before" || true)"
	[ -z "$found" ] || fail "the Wi-Fi package wrote under /etc/ziti: $found"

	# Remove only the Wi-Fi package. Its prerm tears the network down.
	ZITI_WIFI_UCI_ONLY=1 apk del luci-app-ziti-wifi
	apk info -e luci-app-ziti-wifi >/dev/null 2>&1 && fail "luci-app-ziti-wifi is still installed"
	apk info -e ziti-edge-tunnel luci-app-ziti >/dev/null || fail "removing the Wi-Fi package removed another package"

	# The settings of everyone else are exactly as before.
	for f in wireless network dhcp firewall ziti; do
		uci export "$f" > "$d/$f.after"
		cmp -s "$d/$f.before" "$d/$f.after" \
			|| fail "$f differs after removing the Wi-Fi package: $(grep -vxFf "$d/$f.before" "$d/$f.after" | head -n 10) (missing: $(grep -vxFf "$d/$f.after" "$d/$f.before" | head -n 10))"
	done
	cmp -s /etc/config/ziti "$d/ziti.file.before" || fail "/etc/config/ziti is not byte for byte as before"
	sha256sum /etc/ziti/identities/* | cmp -s - "$d/identities.before" || fail "an identity file differs after removing the Wi-Fi package"
	expect_equal "ziti.main.identity after the removal" "$(uci -q get ziti.main.identity)" router
	# Nothing of the package is left: rules, routes, tables, files, processes.
	ip -4 rule show | cmp -s - "$d/rules4.before" || fail "IPv4 routing rules differ: $(ip -4 rule show)"
	ip -6 rule show | cmp -s - "$d/rules6.before" || fail "IPv6 routing rules differ: $(ip -6 rule show)"
	[ -z "$(ip -4 route show table 1910 2>/dev/null)" ] || fail "routes left in table 1910: $(ip -4 route show table 1910)"
	[ -z "$(ip -6 route show table 1910 2>/dev/null)" ] || fail "IPv6 routes left in table 1910"
	if nft list ruleset 2>/dev/null | grep -qi ziti_wifi; then
		fail "nft rules of the Wi-Fi network are left: $(nft list ruleset | grep -i ziti_wifi | head -n 5)"
	fi
	[ -f /etc/config/ziti_wifi ] && fail "/etc/config/ziti_wifi is left"
	ls /etc/rc.d > "$d/rc.after"
	cmp -s "$d/rc.before" "$d/rc.after" || fail "init links differ after the removal: $(grep -vxFf "$d/rc.before" "$d/rc.after") (missing: $(grep -vxFf "$d/rc.after" "$d/rc.before"))"
	while IFS= read -r f; do
		[ -e "$f" ] || [ -L "$f" ] && fail "a file of luci-app-ziti-wifi is left: $f"
	done < "$d/files"
	for f in /etc/ziti-wifi /var/run/ziti-wifi /tmp/.ziti-wifi /var/run/ziti-wifi.lock /etc/iproute2/rt_tables.d/ziti_wifi.conf; do
		[ -e "$f" ] && fail "$f is left"
	done
	for f in /proc/[0-9]*; do
		if tr '\0' ' ' < "$f/cmdline" 2>/dev/null | grep -q -e 'ziti[-]wifi' -e 'dnsmasq.* 5310'; then
			fail "a process of the Wi-Fi network is left: $(tr '\0' ' ' < "$f/cmdline")"
		fi
	done
	ip link del ziti0 2>/dev/null || true
	echo "ok: lifecycle (wifi package: install, network, removal; everything else as before)"
}

# Which identity the tunneler loads, with the real binary and the real init script of the
# package (design: one identity for the router, section 1.7). No controller is needed to
# load an identity: the fake ones point at a port that refuses connections, so the tunneler
# lists them (with no services) and keeps retrying. run-host needs no tun device, and the
# process is stopped by pid, as scripts/test-binary.sh does. Nothing here is a router: no
# procd, so the init script runs with its three procd_* functions replaced by recorders.
#
# Why the state directory is one per identity (the control run in step 3): a state
# directory keeps the entry of every identity it has seen, and the tunneler lists every
# entry whose file still exists, loaded or not.
case_identity() {
	local T=/tmp/identity-test L S SH L2 i
	prepare
	trust_feed
	use_feed "$FEED"
	retry apk update
	retry apk add --no-scripts ziti-edge-tunnel
	# The post-install script makes this group; without it the tunneler opens no control socket.
	grep -q '^ziti:' /etc/group || echo 'ziti:x:900:' >> /etc/group
	mkdir -p "$T"
	L="$T/list"
	S="$T/state"
	trap 'identity_stop_tunneler' EXIT
	identity_make_fakes "$T" "$L"

	# 1. A state directory and -i A: exactly A is loaded, B (in the same list) never appears.
	identity_start --identity-dir "$S/A" -i "$L/A.json"
	identity_wait 1
	sleep 3
	expect_equal "(1) loaded identities" "$(identity_names)" "A.json"
	expect_equal "(1) Identifier is the path as given" "$(identity_ids)" "$L/A.json"
	i=0
	while [ ! -f "$S/A/config.json" ] && [ "$i" -lt 20 ]; do sleep 1; i=$((i + 1)); done
	[ -f "$S/A/config.json" ] || fail "(1) no config.json in the state directory $S/A: $(ls "$S/A")"
	[ ! -e "$L/config.json" ] || fail "(1) config.json appeared in the identity list"
	expect_equal "(1) the identity list" "$(cd "$L" && echo *)" "A.json B.json"
	expect_equal "(1) Active" "$(identity_active A)" true
	echo "ok: identity (1) one identity from a state directory and -i"

	# 2. Switching it off is kept in the state directory, also after another start. Without a
	# tun device (run-host) the tunneler ends when its only identity is off, so the saved
	# state is read, not the control socket. With a tun device it stays up.
	ziti-edge-tunnel on_off_identity -i "$L/A.json" -o f >/dev/null 2>&1 || fail "(2) on_off_identity failed"
	i=0
	while [ "$(identity_saved "$S/A")" != false ] && [ "$i" -lt 20 ]; do sleep 1; i=$((i + 1)); done
	expect_equal "(2) saved Active after switching off" "$(identity_saved "$S/A")" false
	identity_stop_tunneler
	ziti-edge-tunnel run-host --identity-dir "$S/A" -i "$L/A.json" --verbose 3 >/tmp/identity-test/zet.out 2>&1 &
	sleep 10
	expect_equal "(2) saved Active after another start" "$(identity_saved "$S/A")" false
	echo "ok: identity (2) switched off stays off after a restart"

	# 3. After A, B with its own state directory: only B is listed (A's file still exists).
	identity_stop_tunneler
	identity_start --identity-dir "$S/B" -i "$L/B.json"
	identity_wait 1
	sleep 3
	expect_equal "(3) loaded identities after A, own state directories" "$(identity_names)" "B.json"
	identity_stop_tunneler
	echo "ok: identity (3) a state directory per identity lists only the chosen one"

	# The control: one state directory shared by A and then B lists A too.
	SH="$T/shared"
	identity_start --identity-dir "$SH" -i "$L/A.json"
	identity_wait 1
	i=0
	while [ ! -f "$SH/config.json" ] && [ "$i" -lt 20 ]; do sleep 1; i=$((i + 1)); done
	[ -f "$SH/config.json" ] || echo "note: identity (3 control) no config.json in the shared state directory; control skipped"
	sleep 1
	identity_stop_tunneler
	identity_start --identity-dir "$SH" -i "$L/B.json"
	identity_wait_name B.json
	sleep 3
	# An assumption about the upstream tunneler, not a defect of this package: a difference
	# is reported, not failed.
	if [ "$(identity_names)" = "A.json B.json" ]; then
		echo "ok: identity (3 control) a shared state directory keeps A in the list"
	else
		echo "note: identity (3 control) the shared state directory listed '$(identity_names)': upstream behaviour changed, review the one-directory-per-identity layout"
	fi
	identity_stop_tunneler

	# 4. --identity-dir on the list alone (no choice) loads every file.
	L2="$T/list2"
	mkdir -p "$L2"
	cp "$L/A.json" "$L/B.json" "$L2/"
	identity_start --identity-dir "$L2"
	identity_wait 2
	sleep 3
	expect_equal "(4) loaded identities from the whole directory" "$(identity_names)" "A.json B.json"
	identity_stop_tunneler
	echo "ok: identity (4) no choice loads the whole directory"

	identity_init_cases
}

# A key and a self-signed certificate made by px5g (as in test-binary.sh), two identity
# files A and B made of them, and a controller address that refuses connections.
identity_make_fakes() {
	px5g selfsigned -newkey ec -pkeyopt ec_paramgen_curve:P-256 -days 2 -subj /CN=test \
		-keyout "$1/key.pem" -out "$1/cert.pem" >/dev/null 2>&1 \
		|| fail "px5g could not make a test certificate"
	mkdir -p "$2"
	{
		printf '{"ztAPI":"https://127.0.0.1:1","id":{"key":"pem:'
		awk '{ printf "%s\\n", $0 }' "$1/key.pem"
		printf '","cert":"pem:'
		awk '{ printf "%s\\n", $0 }' "$1/cert.pem"
		printf '","ca":"pem:'
		awk '{ printf "%s\\n", $0 }' "$1/cert.pem"
		printf '"}}\n'
	} > "$2/A.json"
	cp "$2/A.json" "$2/B.json"
}

# The tunneler may leave its first process behind under emulation: stop whatever runs
# under its name and wait until nothing does.
identity_stop_tunneler() {
	local n=0
	while [ -n "$(pidof ziti-edge-tunnel 2>/dev/null)" ] && [ "$n" -lt 20 ]; do
		# shellcheck disable=SC2046
		kill $(pidof ziti-edge-tunnel) 2>/dev/null || true
		sleep 1
		n=$((n + 1))
	done
	[ -n "$(pidof ziti-edge-tunnel 2>/dev/null)" ] || return 0
	# This happened before exit-on-signal.patch, once in about 25 stops: show what there is to see.
	for n in $(pidof ziti-edge-tunnel); do
		grep -E '^(State|Threads|ShdPnd|SigBlk|SigCgt)' "/proc/$n/status" | tr '\n' ' '
		echo
	done
	tail -n 5 /tmp/identity-test/zet.out 2>/dev/null
	fail "the tunneler does not stop"
	rm -rf /tmp/.ziti
}

# identity_start <run-host arguments>: start it and wait until it answers the control socket.
identity_start() {
	local i=0
	rm -rf /tmp/.ziti
	# The tunneler creates only the last directory of the path; the init script makes the rest.
	mkdir -p /tmp/identity-test/state
	ziti-edge-tunnel run-host "$@" --verbose 3 >/tmp/identity-test/zet.out 2>&1 &
	until ziti-edge-tunnel tunnel_status >/tmp/identity-test/status.out 2>&1; do
		i=$((i + 1))
		[ "$i" -lt 120 ] || fail "the tunneler did not answer 'tunnel_status': $(cat /tmp/identity-test/zet.out /tmp/identity-test/status.out)"
		sleep 1
	done
}

# The Identifier of every identity the tunneler lists, one per line, sorted.
identity_ids() {
	ziti-edge-tunnel tunnel_status 2>/dev/null | jsonfilter -e '@.Data.Identities[*].Identifier' | sort || true
}

# The same as base names on one line.
identity_names() {
	identity_ids | sed 's#.*/##' | tr '\n' ' ' | sed 's/ $//'
}

# identity_saved <state directory>: the saved on/off state of its identity.
identity_saved() {
	jsonfilter -i "$1/config.json" -e '@.Identities[0].Active' 2>/dev/null || true
}

# identity_active <id>: true or false, as the tunneler reports it.
identity_active() {
	ziti-edge-tunnel tunnel_status 2>/dev/null \
		| jsonfilter -e "@.Data.Identities[@.Identifier=\"/tmp/identity-test/list/$1.json\"].Active" || true
}

# identity_wait <count>: until the tunneler lists at least that many identities.
identity_wait() {
	local i=0 n
	while [ "$i" -lt 120 ]; do
		n=$(identity_ids | grep -c .) || n=0
		[ "$n" -ge "$1" ] && return 0
		sleep 1
		i=$((i + 1))
	done
	fail "the tunneler lists fewer than $1 identities: '$(identity_ids)'; $(cat /tmp/identity-test/zet.out)"
}

# identity_wait_name <file name>: until the tunneler lists that identity.
identity_wait_name() {
	local i=0
	while [ "$i" -lt 120 ]; do
		case " $(identity_names) " in *" $1 "*) return 0 ;; esac
		sleep 1
		i=$((i + 1))
	done
	fail "the tunneler does not list $1: '$(identity_ids)'; $(cat /tmp/identity-test/zet.out)"
}

# The packaged init script, as installed: for each value of ziti.main.identity, the command
# line it hands to procd. Only procd_open_instance, procd_set_param and procd_close_instance
# are replaced (they record what they get, one argument per line); /lib/functions.sh, uci
# and the script's own functions are real. /etc/init.d/ziti-guard start inside start_service
# does nothing in the container (no procd, no ubus), as in the lifecycle case.
identity_init_cases() {
	local d=/etc/ziti/identities log=/tmp/identity-test/procd.log
	mkdir -p "$d"
	echo '{}' > "$d/A.json"
	echo '{}' > "$d/B.json"
	cat > /tmp/identity-test/run-init.sh <<'DRIVER'
. /lib/functions.sh
procd_open_instance() { echo "open $*" >> "$PROCD_LOG"; }
procd_set_param() {
	echo "param $1" >> "$PROCD_LOG"
	[ "$1" = command ] || return 0
	shift
	for a in "$@"; do echo "arg $a" >> "$PROCD_LOG"; done
}
procd_close_instance() { echo close >> "$PROCD_LOG"; }
. /etc/init.d/ziti-edge-tunnel
start_service
DRIVER
	uci -q get ziti.main >/dev/null || uci set ziti.main=ziti

	# unset: today's command line, the whole directory.
	identity_init_run unset
	identity_expect_arg "init unset" --identity-dir "$d"
	[ "$(grep -c '^arg -i$' "$log")" = 0 ] || fail "init unset: passes -i: $(cat "$log")"
	[ ! -e /etc/ziti/state/A ] || fail "init unset: made a state directory"

	# an empty option is the same as unset.
	identity_init_run ''
	identity_expect_arg "init empty" --identity-dir "$d"

	# an id: only that file, state in its own directory.
	identity_init_run A
	identity_expect_arg "init id" --identity-dir /etc/ziti/state/A
	identity_expect_arg "init id" -i "$d/A.json"
	[ "$(grep -c '^arg -i$' "$log")" = 1 ] || fail "init id: expected exactly one -i: $(cat "$log")"
	[ "$(grep -c '^arg --identity-dir$' "$log")" = 1 ] || fail "init id: expected exactly one --identity-dir: $(cat "$log")"
	[ -d /etc/ziti/state/A ] || fail "init id: no state directory /etc/ziti/state/A"
	expect_equal "init id: mode of the state directory" "$(ls -ld /etc/ziti/state/A | cut -c1-10)" drwx------
	[ ! -e /etc/ziti/state/B ] || fail "init id: made a state directory for another identity"

	# none, a missing file and an invalid value: nothing is started.
	identity_init_run none
	identity_expect_no_instance "init none"
	identity_init_run Z
	identity_expect_no_instance "init missing file"
	identity_init_run ../x
	identity_expect_no_instance "init invalid id"

	uci -q delete ziti.main.identity || true
	uci commit ziti
	echo "ok: identity (init script: unset, empty, id, none, missing file, invalid id)"
}

# identity_init_run <option value | unset>: set the option and run start_service once.
identity_init_run() {
	rm -f /tmp/identity-test/procd.log
	if [ "$1" = unset ]; then
		uci -q delete ziti.main.identity || true
	else
		uci set "ziti.main.identity=$1"
	fi
	uci commit ziti
	PROCD_LOG=/tmp/identity-test/procd.log sh /tmp/identity-test/run-init.sh >/tmp/identity-test/init.out 2>&1 \
		|| fail "the init script failed with identity '$1': $(cat /tmp/identity-test/init.out)"
	touch /tmp/identity-test/procd.log
}

# identity_expect_arg <what> <option> <value>: the command line holds "<option> <value>".
identity_expect_arg() {
	awk -v o="$2" -v v="$3" '
		$0 == "arg " o { want = 1; next }
		want { if ($0 == "arg " v) found = 1; want = 0 }
		END { exit !found }' /tmp/identity-test/procd.log \
		|| fail "$1: the command line has no '$2 $3': $(cat /tmp/identity-test/procd.log)"
}

identity_expect_no_instance() {
	[ ! -s /tmp/identity-test/procd.log ] || fail "$1: the init script started an instance: $(cat /tmp/identity-test/procd.log)"
}

# The Wi-Fi network never lets a packet or a DNS query out to the internet, in every state of
# the kill-switch table (tests/killswitch.sh explains the stand and what is emulated). It needs
# NET_ADMIN, SYS_ADMIN and the sysctls that scripts/test.sh passes. The official packages the
# stand uses are installed first, with their scripts: ip-full replaces the BusyBox ip. The
# stand replaces the container's default route, so nothing is installed afterwards.
case_killswitch() {
	prepare
	trust_feed
	use_feed "$FEED"
	retry apk update
	retry apk add ip-full uhttpd ucode-mod-socket
	retry apk add --no-scripts ziti-edge-tunnel luci-app-ziti luci-app-ziti-wifi
	/bin/sh /repo/tests/killswitch.sh
}

case "$test_case" in
	fetch)     case_fetch ;;
	install)   case_install ;;
	wrong-key) case_wrong_key ;;
	tampered)  case_tampered ;;
	binary)    case_binary ;;
	guard-unit) case_guard_unit ;;
	lifecycle) case_lifecycle ;;
	identity)  case_identity ;;
	killswitch) case_killswitch ;;
	*)         fail "unknown test case: $test_case" ;;
esac
echo "PASS: $test_case on $release"
