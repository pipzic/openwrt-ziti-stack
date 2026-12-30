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
		[ "$n" -lt 6 ] || return 1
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
	while [ "$i" -lt 60 ]; do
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

case_install() {
	prepare
	trust_feed
	use_feed "$FEED"
	apk update
	retry apk add --no-scripts ziti-edge-tunnel luci-app-ziti

	ziti-edge-tunnel version
	curl --version >/dev/null || fail "curl is missing"
	[ -f /www/luci-static/resources/view/ziti/status.js ] || fail "LuCI views are missing"
	[ -s /usr/lib/lua/luci/i18n/ziti.ru.lmo ] || fail "the translation is missing"
	/usr/libexec/ziti-boot-guard identities | jsonfilter -e '@' >/dev/null || fail "guard identities"
	/usr/libexec/rpcd/ziti list | jsonfilter -e '@.set_identity' >/dev/null || fail "rpcd set_identity"

	/usr/libexec/rpcd/ziti list | jsonfilter -e '@.check_update' >/dev/null || fail "rpcd list"
	result="$(check_update)"
	echo "$result"
	[ -n "$(echo "$result" | jsonfilter -e '@.installed')" ] || fail "check_update reports no installed version"
	expect_equal "feed in check_update" "$(echo "$result" | jsonfilter -e '@.feed')" "$FEED/packages.adb"

	# The mixed-architecture database must stay usable for later commands.
	apk list -I ziti-edge-tunnel | grep -q '^ziti-edge-tunnel-' || fail "apk lost the installed package"

	# apk only warns about an untrusted index, so the update check must report it.
	rm /etc/apk/keys/openwrt-ziti-stack.pem
	result="$(check_update)"
	echo "$result"
	expect_equal "check_update without the key" "$(echo "$result" | jsonfilter -e '@.error.code')" update_failed
}

case_wrong_key() {
	prepare
	# Our key stays out: only OpenWrt's own key is trusted.
	use_feed "$FEED"
	apk update || true
	if apk add --no-scripts ziti-edge-tunnel; then
		fail "installed from an index signed by an untrusted key"
	fi
	# Prove the failure came from trust, not from an unreadable index.
	apk --allow-untrusted list ziti-edge-tunnel | grep -q '^ziti-edge-tunnel-' \
		|| fail "the index was not readable, so the check proved nothing"
}

case_tampered() {
	prepare
	trust_feed
	mkdir -p /tmp/feed
	cp "$FEED"/* /tmp/feed/
	for package in /tmp/feed/ziti-edge-tunnel-*.apk; do
		printf 'tampered' >> "$package"
	done
	use_feed /tmp/feed
	apk update
	apk list ziti-edge-tunnel | grep -q '^ziti-edge-tunnel-' \
		|| fail "the index was not readable, so the check proved nothing"
	if apk add --no-cache --no-scripts ziti-edge-tunnel; then
		fail "installed a modified package"
	fi
	if apk list -I ziti-edge-tunnel | grep -q '^ziti-edge-tunnel-'; then
		fail "a modified package is recorded as installed"
	fi
}

# The built binary carries every patch: static scan of the file from the feed, and the
# tunneler run without an identity (scripts/test-binary.sh explains each check).
case_binary() {
	prepare
	trust_feed
	use_feed "$FEED"
	apk update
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
# nothing but what the README says stays. Scripts are the ones apk stored from the package, not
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
# A compared /etc/config file is not byte for byte: uci rewrites a committed file without the
# comments of the default one, so the comparison is "uci export".
case_lifecycle() {
	local s f found
	prepare
	trust_feed
	use_feed "$FEED"
	apk update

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
	mkdir -p /var/cache/apk
	ln -sfn /var/cache/apk /etc/apk/cache
	retry apk cache download --add-dependencies ziti-edge-tunnel luci-app-ziti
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

case "$test_case" in
	install)   case_install ;;
	wrong-key) case_wrong_key ;;
	tampered)  case_tampered ;;
	binary)    case_binary ;;
	guard-unit) case_guard_unit ;;
	lifecycle) case_lifecycle ;;
	*)         fail "unknown test case: $test_case" ;;
esac
echo "PASS: $test_case on $release"
