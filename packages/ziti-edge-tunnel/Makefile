#
# Copyright (C) 2026 OpenZiti contributors
#
# This is free software, licensed under the Apache License, Version 2.0.
#

include $(TOPDIR)/rules.mk

PKG_NAME:=ziti-edge-tunnel
PKG_VERSION:=1.18.1
PKG_RELEASE:=4

PKG_SOURCE:=$(PKG_NAME)-$(PKG_VERSION).tar.gz
PKG_SOURCE_URL:=https://codeload.github.com/openziti/ziti-tunnel-sdk-c/tar.gz/refs/tags/v$(PKG_VERSION)?
PKG_SOURCE_SUBDIR:=ziti-tunnel-sdk-c-$(PKG_VERSION)
# sha256 of the codeload source tarball at refs/tags/v$(PKG_VERSION).
PKG_HASH:=9f780b7d46da7467941f800966a39a634b65b02bc36bfb953ffd3784ca6659ff
# Commits of the sources that the upstream configure step fetches (see versions.env, which
# scripts/build.sh copies here); Build/Configure stops on any other commit.
ZET_PIN_SUBCOMMAND:=
ZET_PIN_TLSUV:=
ZET_PIN_ZITI_SDK:=
ZET_PIN_LWIP:=
ZET_PIN_LWIP_CONTRIB:=

PKG_MAINTAINER:=OpenZiti contributors <developers@openziti.org>
PKG_LICENSE:=Apache-2.0
PKG_LICENSE_FILES:=LICENSE

PKG_BUILD_DIR:=$(BUILD_DIR)/ziti-tunnel-sdk-c-$(PKG_VERSION)
PKG_BUILD_PARALLEL:=1
PKG_USE_MIPS16:=0

# Build-only dep: tlsuv (vendored inside ZET) calls find_package(llhttp).
# llhttp lives as a sibling package in this feed; this declaration causes
# the SDK to build+stage it before our cmake configure runs.
PKG_BUILD_DEPENDS:=llhttp stc

CMAKE_INSTALL:=1

include $(INCLUDE_DIR)/package.mk
include $(INCLUDE_DIR)/cmake.mk

define Package/ziti-edge-tunnel
  SECTION:=net
  CATEGORY:=Network
  SUBMENU:=VPN
  TITLE:=OpenZiti edge tunneler (ZET)
  URL:=https://openziti.io/
  DEPENDS:=+libuv +libopenssl +zlib +libjson-c +libsodium +libprotobuf-c +libpcap +llhttp +libatomic +kmod-tun +ip-full +ca-bundle
  # ziti-boot-guard runs curl for its reachability probes.
  EXTRA_DEPENDS:=curl (>=0)
endef

define Package/ziti-edge-tunnel/description
  ziti-edge-tunnel is the C tunneler from openziti/ziti-tunnel-sdk-c.
  It hosts and dials OpenZiti services and exposes them locally via a tun
  device, providing transparent zero-trust connectivity. State and enrolled
  identities live under /etc/ziti/ on overlay so they survive reboots.
endef

define Package/ziti-edge-tunnel/conffiles
/etc/config/ziti
/etc/ziti/identities/
/etc/ziti/state/
endef

define Package/ziti-edge-tunnel/prerm
#!/bin/sh
[ -n "$$IPKG_INSTROOT" ] || /usr/libexec/ziti-boot-guard uninstall
exit 0
endef

# Favor system libs over the upstream's vendored copies. Build only the
# tunneler binary, not tests/samples. TLSUV_TLSLIB selects the TLS backend;
# we pick openssl because OpenWRT's mbedtls is built without debug
# symbols (e.g. mbedtls_debug_set_threshold) that tlsuv's mbedtls engine
# references unconditionally -- causing link errors. Community NetFoundry
# scripts also use openssl for the same reason. Footprint hit is
# acceptable on aarch64/x86_64 targets we support.
CMAKE_OPTIONS += \
	-DCMAKE_BUILD_TYPE=Release \
	-DTLSUV_TLSLIB=openssl \
	-DUSE_OPENSSL=ON \
	-DUSE_MBEDTLS=OFF \
	-DBUILD_DIST_PACKAGES=OFF \
	-DBUILD_TESTS=OFF \
	-DEXCLUDE_PROGRAMS=OFF \
	-DHAVE_LIBUV=ON \
	-DHAVE_LIBSODIUM=ON \
	-DZITI_TUNNEL_BUILD_TESTS=OFF \
	-DDISABLE_SEMVER_VERIFICATION=ON \
	-DGIT_VERSION=v$(PKG_VERSION) \
	-DPROJECT_SEMVER=$(PKG_VERSION) \
	-Dunofficial-sodium_DIR=$(PKG_BUILD_DIR)/.cmake-shims/unofficial-sodium \
	-DDISABLE_LIBSYSTEMD_FEATURE=ON

# The tunneler falls back to editing /etc/resolv.conf when no resolver helper is
# available. On OpenWrt this can change a shared resolver file. Keep the write in
# a private runtime file and disable the resolvconf and busctl helper paths.
# The escaping preserves quoted paths through the shell and CMake.
TARGET_CFLAGS += \
	-DRESOLV_CONF_FILE=\\\"/var/run/ziti-edge-tunnel/resolv.conf\\\" \
	-DRESOLVCONF=\\\"/var/run/ziti-edge-tunnel/no-resolver-helper\\\" \
	-DBUSCTL=\\\"/var/run/ziti-edge-tunnel/no-resolver-helper\\\"

# Drop the vcpkg-name shim into the source tree before cmake configure
# runs. It re-exports OpenWRT's libsodium under the "unofficial-sodium"
# CMake target name that ziti-sdk-c expects.
# The logging patches send ZET's log to syslog with each line's own priority
# (procd logs all of stderr as err) and move to DEBUG the lines that every watchdog
# check produces and the data that arrives after a connection closed. The SDK
# source exists only after cmake fetched it.
# The tlsuv patch sets TCP_USER_TIMEOUT (15s) on controller API connections: a path
# that silently drops packets mid-connection otherwise holds a request until the
# kernel gives up (~16 min), and the SDK only fails over on a transport error.
# It also starts keepalive probes after 10s of quiet and repeats them every second
# (TCP_KEEPIDLE, TCP_KEEPINTVL), so a request whose answer never arrives fails as
# well; upstream sets the first delay only through TCP_KEEPALIVE, which musl lacks,
# and OpenWrt's default is 120s.
# The tun patch makes the tunneler look up the route to its own controller and edge routers
# in the main routing table only. With "table all" the first line can come from another
# table (reproduced: a route into another tunnel device), and the exclusion route then
# pointed there.
# The instance patch lets a second tunneler run beside the main one (the Wi-Fi package): a
# tunnel name, a routing table for its routes, a socket directory and a syslog name, each
# from an environment variable. With none set the commands and paths are the ones above.
# It comes after the two patches above and changes none of the lines they assert.
# The exit patch ends a tunneler that hangs while it ends. The handlers of SIGTERM and of a
# crash write a log line and call exit(), which take locks that the interrupted code may
# hold; about one stop in 25 left a process that neither worked nor ended.
# A configure run that failed leaves its patches applied; a retry accepts a patch
# only if all of it is already there, and otherwise applies it. The check uses
# --force: --batch would take an unapplied patch for a reversed one and pass.
ziti_apply_patch = patch --force -R --dry-run -d $(1) -p1 < $(2) >/dev/null 2>&1 || \
	patch --batch --forward -d $(1) -p1 < $(2)

define Build/Configure
	mkdir -p $(PKG_BUILD_DIR)/.cmake-shims/unofficial-sodium
	$(CP) ./files/cmake-shims/unofficial-sodium/unofficial-sodiumConfig.cmake \
		$(PKG_BUILD_DIR)/.cmake-shims/unofficial-sodium/
	$(call ziti_apply_patch,$(PKG_BUILD_DIR),/opt/openwrt-ziti-stack/patches/ziti-tunnel-sdk-c/syslog-log-levels.patch)
	# One strict guard per patched line: a hunk that no longer applies, or that moved,
	# stops the build instead of shipping an unpatched binary.
	grep -Fqx '#include <syslog.h>' \
		$(PKG_BUILD_DIR)/programs/ziti-edge-tunnel/ziti-edge-tunnel.c
	grep -Fqx 'static void syslog_log_writer(int level, const char *loc, const char *msg, size_t msglen) {' \
		$(PKG_BUILD_DIR)/programs/ziti-edge-tunnel/ziti-edge-tunnel.c
	grep -Fqx '    static const int priorities[] = { LOG_ERR, LOG_ERR, LOG_WARNING, LOG_INFO, LOG_DEBUG, LOG_DEBUG, LOG_DEBUG };' \
		$(PKG_BUILD_DIR)/programs/ziti-edge-tunnel/ziti-edge-tunnel.c
	grep -Fqx '    static const char *const labels[] = { "NONE", "ERROR", "WARN", "INFO", "DEBUG", "VERBOSE", "TRACE" };' \
		$(PKG_BUILD_DIR)/programs/ziti-edge-tunnel/ziti-edge-tunnel.c
	grep -Fqx '    syslog(priorities[i], "%7s %s %.*s", labels[i], loc, (int) msglen, msg);' \
		$(PKG_BUILD_DIR)/programs/ziti-edge-tunnel/ziti-edge-tunnel.c
	grep -Fqx '    const char *syslog_ident = getenv("ZITI_SYSLOG_IDENT");' \
		$(PKG_BUILD_DIR)/programs/ziti-edge-tunnel/ziti-edge-tunnel.c
	grep -Fqx '    openlog((syslog_ident != NULL && syslog_ident[0] != 0) ? syslog_ident : "ziti-edge-tunnel", LOG_PID, LOG_DAEMON);' \
		$(PKG_BUILD_DIR)/programs/ziti-edge-tunnel/ziti-edge-tunnel.c
	! grep -Fqx '    openlog("ziti-edge-tunnel", LOG_PID, LOG_DAEMON);' \
		$(PKG_BUILD_DIR)/programs/ziti-edge-tunnel/ziti-edge-tunnel.c
	grep -Fqx '    log_fn = syslog_log_writer;' \
		$(PKG_BUILD_DIR)/programs/ziti-edge-tunnel/ziti-edge-tunnel.c
	grep -Fqx '            ZITI_LOG(DEBUG, "ziti dump started ");' \
		$(PKG_BUILD_DIR)/lib/ziti-tunnel-cbs/ziti_tunnel_ctrl.c
	grep -Fqx '            ZITI_LOG(DEBUG, "ziti dump finished ");' \
		$(PKG_BUILD_DIR)/lib/ziti-tunnel-cbs/ziti_tunnel_ctrl.c
	grep -Fqx '            ZITI_LOG(DEBUG, "found record[%s] for query[%d:%s]", a->data,' \
		$(PKG_BUILD_DIR)/lib/ziti-tunnel-cbs/ziti_dns.c
	$(call ziti_apply_patch,$(PKG_BUILD_DIR),/opt/openwrt-ziti-stack/patches/ziti-tunnel-sdk-c/exclude-route-main-table.patch)
	grep -Fqx '        "ip -o route show match %s table main | "' \
		$(PKG_BUILD_DIR)/programs/ziti-edge-tunnel/netif_driver/linux/tun.c
	! grep -Fq 'show match %s table all' \
		$(PKG_BUILD_DIR)/programs/ziti-edge-tunnel/netif_driver/linux/tun.c
	$(call ziti_apply_patch,$(PKG_BUILD_DIR),/opt/openwrt-ziti-stack/patches/ziti-tunnel-sdk-c/instance-env.patch)
	grep -Fqx 'static const char *zet_socket_dir(void) {' \
		$(PKG_BUILD_DIR)/programs/ziti-edge-tunnel/ziti-edge-tunnel.c
	grep -Fqx '    const char *env = getenv("ZITI_IPC_DIR");' \
		$(PKG_BUILD_DIR)/programs/ziti-edge-tunnel/ziti-edge-tunnel.c
	grep -Fqx '#define SOCKET_PATH (zet_socket_dir())' \
		$(PKG_BUILD_DIR)/programs/ziti-edge-tunnel/ziti-edge-tunnel.c
	! grep -Fqx '#define SOCKET_PATH "/tmp/.ziti/"' \
		$(PKG_BUILD_DIR)/programs/ziti-edge-tunnel/ziti-edge-tunnel.c
	grep -Fqx 'static int tun_table_env(const char **table) {' \
		$(PKG_BUILD_DIR)/programs/ziti-edge-tunnel/netif_driver/linux/tun.c
	grep -Fqx '    const char *t = getenv("ZITI_TUN_TABLE");' \
		$(PKG_BUILD_DIR)/programs/ziti-edge-tunnel/netif_driver/linux/tun.c
	grep -Fqx 'static int tun_name_env(const char **name) {' \
		$(PKG_BUILD_DIR)/programs/ziti-edge-tunnel/netif_driver/linux/tun.c
	grep -Fqx '    const char *n = getenv("ZITI_TUN_NAME");' \
		$(PKG_BUILD_DIR)/programs/ziti-edge-tunnel/netif_driver/linux/tun.c
	grep -Fqx '                int len = snprintf(buf, sizeof(buf), "route %s %s dev %s%s\n", verb, prefix, cmd->tun->name, table_suffix);' \
		$(PKG_BUILD_DIR)/programs/ziti-edge-tunnel/netif_driver/linux/tun.c
	! grep -Fqx '                int len = snprintf(buf, sizeof(buf), "route %s %s dev %s\n", verb, prefix, cmd->tun->name);' \
		$(PKG_BUILD_DIR)/programs/ziti-edge-tunnel/netif_driver/linux/tun.c
	grep -Fqx '    if (tun_table_env(&table) != 0) return 0;' \
		$(PKG_BUILD_DIR)/programs/ziti-edge-tunnel/netif_driver/linux/tun.c
	grep -Fqx '    if (tun_name_env(&env_name) < 0 || tun_table_env(&env_table) < 0) {' \
		$(PKG_BUILD_DIR)/programs/ziti-edge-tunnel/netif_driver/linux/tun.c
	grep -Fqx '    if (env_name != NULL) snprintf(ifr.ifr_name, sizeof ifr.ifr_name, "%s", env_name);' \
		$(PKG_BUILD_DIR)/programs/ziti-edge-tunnel/netif_driver/linux/tun.c
	grep -Fqx '    if (dns_ip && env_table == NULL) {' \
		$(PKG_BUILD_DIR)/programs/ziti-edge-tunnel/netif_driver/linux/tun.c
	grep -Fqx '        run_command("ip route add %s dev %s%s", dns_block, tun->name, table_suffix);' \
		$(PKG_BUILD_DIR)/programs/ziti-edge-tunnel/netif_driver/linux/tun.c
	! grep -Fqx '        run_command("ip route add %s dev %s", dns_block, tun->name);' \
		$(PKG_BUILD_DIR)/programs/ziti-edge-tunnel/netif_driver/linux/tun.c
	$(call ziti_apply_patch,$(PKG_BUILD_DIR),/opt/openwrt-ziti-stack/patches/ziti-tunnel-sdk-c/exit-on-signal.patch)
	grep -Fqx '    signal(SIGALRM, SIG_DFL);' \
		$(PKG_BUILD_DIR)/programs/ziti-edge-tunnel/ziti-edge-tunnel.c
	grep -Fqx '    alarm(3);' \
		$(PKG_BUILD_DIR)/programs/ziti-edge-tunnel/ziti-edge-tunnel.c
	grep -Fcx '    end_within_3_seconds();' \
		$(PKG_BUILD_DIR)/programs/ziti-edge-tunnel/ziti-edge-tunnel.c | grep -qx 2
	$(call Build/Configure/Default)
	# The upstream configure step has fetched its dependencies; before anything of them is
	# patched or built, each must be at its pinned commit and no other may exist.
	sh /opt/openwrt-ziti-stack/scripts/check-deps.sh $(PKG_BUILD_DIR)/_deps \
		subcommand=$(ZET_PIN_SUBCOMMAND) tlsuv=$(ZET_PIN_TLSUV) ziti-sdk-c=$(ZET_PIN_ZITI_SDK) \
		lwip=$(ZET_PIN_LWIP) lwip-contrib=$(ZET_PIN_LWIP_CONTRIB)
	$(call ziti_apply_patch,$(PKG_BUILD_DIR)/_deps/ziti-sdk-c-src,/opt/openwrt-ziti-stack/patches/ziti-sdk-c/closed-connection-debug.patch)
	grep -Fqx '        CONN_LOG(DEBUG, "inbound data on closed connection");' \
		$(PKG_BUILD_DIR)/_deps/ziti-sdk-c-src/library/connect.c
	$(call ziti_apply_patch,$(PKG_BUILD_DIR)/_deps/ziti-sdk-c-src,/opt/openwrt-ziti-stack/patches/ziti-sdk-c/unknown-connection-data-debug.patch)
	grep -Fqx '                if (has_conn_id && ct == ContentTypeData) {' \
		$(PKG_BUILD_DIR)/_deps/ziti-sdk-c-src/library/channel.c
	grep -Fqx '                    CH_LOG(DEBUG, "received message without conn_id or for unknown connection ct[%s] conn_id[%d]",' \
		$(PKG_BUILD_DIR)/_deps/ziti-sdk-c-src/library/channel.c
	grep -Fqx '                    CH_LOG(WARN, "received message without conn_id or for unknown connection ct[%s] conn_id[%d]",' \
		$(PKG_BUILD_DIR)/_deps/ziti-sdk-c-src/library/channel.c
	test -f $(PKG_BUILD_DIR)/_deps/ziti-sdk-c-src/library/zitilib/daemon.c
	grep -Fxc '    uv_thread_setname("zitilib-daemon");' $(PKG_BUILD_DIR)/_deps/ziti-sdk-c-src/library/zitilib/daemon.c | grep -qx '1'
	$(call ziti_apply_patch,$(PKG_BUILD_DIR)/_deps/ziti-sdk-c-src,/opt/openwrt-ziti-stack/patches/ziti-sdk-c/libuv-before-1.50.patch)
	grep -Fqx '#if UV_VERSION_HEX >= 0x013200' \
		$(PKG_BUILD_DIR)/_deps/ziti-sdk-c-src/library/zitilib/daemon.c
	grep -Fqx '#endif /* libuv >= 1.50.0 */' \
		$(PKG_BUILD_DIR)/_deps/ziti-sdk-c-src/library/zitilib/daemon.c
	test -f $(PKG_BUILD_DIR)/_deps/tlsuv-src/src/http.c
	$(call ziti_apply_patch,$(PKG_BUILD_DIR)/_deps/tlsuv-src,/opt/openwrt-ziti-stack/patches/tlsuv/controller-user-timeout.patch)
	grep -Fqx '#include <netinet/tcp.h>' \
		$(PKG_BUILD_DIR)/_deps/tlsuv-src/src/http.c
	grep -Fqx '#if defined(TCP_USER_TIMEOUT)' \
		$(PKG_BUILD_DIR)/_deps/tlsuv-src/src/http.c
	grep -Fqx '        unsigned int user_timeout_ms = 15000;' \
		$(PKG_BUILD_DIR)/_deps/tlsuv-src/src/http.c
	grep -Fqx '        setsockopt(sock, IPPROTO_TCP, TCP_USER_TIMEOUT, (const void *) &user_timeout_ms, sizeof(user_timeout_ms));' \
		$(PKG_BUILD_DIR)/_deps/tlsuv-src/src/http.c
	grep -Fqx '#if defined(TCP_KEEPIDLE) && defined(TCP_KEEPINTVL)' \
		$(PKG_BUILD_DIR)/_deps/tlsuv-src/src/http.c
	grep -Fqx '        int keepalive_idle_s = 10;' \
		$(PKG_BUILD_DIR)/_deps/tlsuv-src/src/http.c
	grep -Fqx '        int keepalive_intvl_s = 1;' \
		$(PKG_BUILD_DIR)/_deps/tlsuv-src/src/http.c
	grep -Fqx '        setsockopt(sock, SOL_SOCKET, SO_KEEPALIVE, (const void *) &keepalive_on, sizeof(keepalive_on));' \
		$(PKG_BUILD_DIR)/_deps/tlsuv-src/src/http.c
	grep -Fqx '        setsockopt(sock, IPPROTO_TCP, TCP_KEEPIDLE, (const void *) &keepalive_idle_s, sizeof(keepalive_idle_s));' \
		$(PKG_BUILD_DIR)/_deps/tlsuv-src/src/http.c
	grep -Fqx '        setsockopt(sock, IPPROTO_TCP, TCP_KEEPINTVL, (const void *) &keepalive_intvl_s, sizeof(keepalive_intvl_s));' \
		$(PKG_BUILD_DIR)/_deps/tlsuv-src/src/http.c
endef

# The upstream tree installs the binary as ziti-edge-tunnel under bin/.
define Package/ziti-edge-tunnel/install
	$(INSTALL_DIR) $(1)/usr/bin
	$(INSTALL_BIN) $(PKG_INSTALL_DIR)/usr/bin/ziti-edge-tunnel $(1)/usr/bin/ziti-edge-tunnel

	$(INSTALL_DIR) $(1)/etc/init.d
	$(INSTALL_BIN) ./files/etc/init.d/ziti-edge-tunnel $(1)/etc/init.d/ziti-edge-tunnel
	$(INSTALL_BIN) ./files/etc/init.d/ziti-guard $(1)/etc/init.d/ziti-guard

	$(INSTALL_DIR) $(1)/usr/libexec
	$(INSTALL_BIN) ./files/usr/libexec/ziti-boot-guard $(1)/usr/libexec/ziti-boot-guard

	$(INSTALL_DIR) $(1)/etc/config
	$(INSTALL_CONF) ./files/etc/config/ziti $(1)/etc/config/ziti

	$(INSTALL_DIR) $(1)/etc/iproute2/rt_tables.d
	$(INSTALL_DATA) ./files/etc/iproute2/rt_tables.d/ziti-edge-tunnel.conf $(1)/etc/iproute2/rt_tables.d/ziti-edge-tunnel.conf

	$(INSTALL_DIR) $(1)/etc/ziti
	$(INSTALL_DIR) $(1)/etc/ziti/identities
	$(INSTALL_DIR) $(1)/etc/ziti/state
endef

define Package/ziti-edge-tunnel/postinst
#!/bin/sh
[ -n "$${IPKG_INSTROOT}" ] && exit 0
chmod 0700 /etc/ziti/identities 2>/dev/null
chmod 0700 /etc/ziti/state 2>/dev/null

# Create the 'ziti' system group if missing. ZET expects it to exist
# for its IPC socket server (`tunnel_status` etc); without it the
# server is disabled and the LuCI Status tab cannot query live state.
# BusyBox lacks groupadd, so append to /etc/group directly using a
# free system-range gid.
if ! grep -q '^ziti:' /etc/group; then
	gid=900
	while [ $${gid} -lt 1000 ] && awk -F: -v g=$${gid} '$$3 == g { f = 1 } END { exit !f }' /etc/group; do
		gid=$$((gid + 1))
	done
	if [ $${gid} -lt 1000 ]; then
		echo "ziti:x:$${gid}:" >> /etc/group
	else
		logger -t ziti "no free group id from 900 to 999 for the ziti group"
	fi
fi

/usr/libexec/ziti-boot-guard setup

# The watchdog runs all the time and idles while the tunnel is stopped. The tunnel's
# own autostart is left to the system's default_postinst, which keeps the choice on upgrade.
/etc/init.d/ziti-guard enable 2>/dev/null
/etc/init.d/ziti-guard restart 2>/dev/null

exit 0
endef

$(eval $(call BuildPackage,ziti-edge-tunnel))
