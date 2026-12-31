# SPDX-License-Identifier: Apache-2.0
#
# luci-app-ziti-wifi -- one Wi-Fi network that works only through OpenZiti, with a tab in
# the OpenZiti pages of LuCI. Not installed by default.
#
include $(TOPDIR)/rules.mk

PKG_NAME:=luci-app-ziti-wifi
PKG_VERSION:=0.1.0
PKG_RELEASE:=39

PKG_LICENSE:=Apache-2.0
PKG_MAINTAINER:=openwrt-ziti-stack contributors

PKG_BUILD_DIR:=$(BUILD_DIR)/$(PKG_NAME)

include $(INCLUDE_DIR)/package.mk

# No DEFAULT: the package is never part of an image or an install by itself.
define Package/$(PKG_NAME)
  SECTION:=luci
  CATEGORY:=LuCI
  SUBMENU:=3. Applications
  TITLE:=Wi-Fi network for OpenZiti (LuCI)
  DEPENDS:=+ip-full +dnsmasq
  # Runtime only, and tied to this release: the second tunneler needs the patched binary,
  # and the Identities page and the guard's calls come from luci-app-ziti.
  EXTRA_DEPENDS:=ziti-edge-tunnel (>=1.22.1-r$(PKG_RELEASE)), luci-app-ziti (>=0.1.0-r$(PKG_RELEASE)), luci-base (>=0)
  PKGARCH:=all
  URL:=https://openziti.io
endef

define Package/$(PKG_NAME)/description
  One Wi-Fi network whose clients reach nothing except what an OpenZiti identity
  intercepts. If Ziti is not working, nothing opens. Adds a Wi-Fi tab to the OpenZiti
  pages of LuCI. The identity is one of the identities of luci-app-ziti, chosen by the
  user. Removing the network or the package removes everything it created.
endef

# The settings survive a firmware upgrade with the other files of /etc/config.
define Package/$(PKG_NAME)/conffiles
/etc/config/ziti_wifi
endef

define Build/Prepare
	mkdir -p $(PKG_BUILD_DIR)
endef

define Build/Configure
endef

# PO2LMO is passed in by scripts/build.sh, built from the SDK's LuCI feed.
define Build/Compile
	$(PO2LMO) ./po/ru/ziti-wifi.po $(PKG_BUILD_DIR)/ziti-wifi.ru.lmo
endef

define Package/$(PKG_NAME)/install
	$(INSTALL_DIR) $(1)/usr/libexec/ziti-wifi
	$(INSTALL_BIN) ./root/usr/libexec/ziti-wifi/ziti-wifi $(1)/usr/libexec/ziti-wifi/ziti-wifi
	$(INSTALL_BIN) ./root/usr/libexec/ziti-wifi/keeper $(1)/usr/libexec/ziti-wifi/keeper
	# The same binary under its own name: the second tunneler is told apart by argv[0].
	$(LN) /usr/bin/ziti-edge-tunnel $(1)/usr/libexec/ziti-wifi/ziti-wifi-tunnel
	$(INSTALL_DIR) $(1)/usr/libexec/rpcd
	$(INSTALL_BIN) ./root/usr/libexec/rpcd/ziti_wifi $(1)/usr/libexec/rpcd/ziti_wifi
	$(INSTALL_DIR) $(1)/etc/init.d
	$(INSTALL_BIN) ./root/etc/init.d/ziti-wifi $(1)/etc/init.d/ziti-wifi
	$(INSTALL_DIR) $(1)/etc/hotplug.d/net
	$(INSTALL_DATA) ./root/etc/hotplug.d/net/90-ziti-wifi $(1)/etc/hotplug.d/net/90-ziti-wifi
	$(INSTALL_DIR) $(1)/etc/iproute2/rt_tables.d
	$(INSTALL_DATA) ./root/etc/iproute2/rt_tables.d/ziti_wifi.conf $(1)/etc/iproute2/rt_tables.d/ziti_wifi.conf
	$(INSTALL_DIR) $(1)/etc/config
	$(INSTALL_CONF) ./root/etc/config/ziti_wifi $(1)/etc/config/ziti_wifi
	$(INSTALL_DIR) $(1)/usr/share/rpcd/acl.d
	$(INSTALL_DATA) ./root/usr/share/rpcd/acl.d/luci-app-ziti-wifi.json $(1)/usr/share/rpcd/acl.d/luci-app-ziti-wifi.json
	$(INSTALL_DIR) $(1)/usr/share/luci/menu.d
	$(INSTALL_DATA) ./root/usr/share/luci/menu.d/luci-app-ziti-wifi.json $(1)/usr/share/luci/menu.d/luci-app-ziti-wifi.json
	$(INSTALL_DIR) $(1)/www/luci-static/resources/view/ziti
	$(INSTALL_DATA) ./htdocs/luci-static/resources/view/ziti/wifi.js $(1)/www/luci-static/resources/view/ziti/wifi.js
	$(INSTALL_DIR) $(1)/usr/lib/lua/luci/i18n
	$(INSTALL_DATA) $(PKG_BUILD_DIR)/ziti-wifi.ru.lmo $(1)/usr/lib/lua/luci/i18n/ziti-wifi.ru.lmo
endef

# The service is enabled and started by the system's default_postinst on a new install. On an
# upgrade it keeps the choice, except that a network that exists needs it enabled. rpcd only
# scans its plugin directory at startup; SIGHUP makes it load the new backend.
define Package/$(PKG_NAME)/postinst
#!/bin/sh
[ -n "$${IPKG_INSTROOT}" ] && exit 0
rm -rf /tmp/luci-modulecache
[ -e /etc/config/ziti_wifi ] || touch /etc/config/ziti_wifi
[ "$$(uci -q get network.ziti_wifi)" = interface ] && /etc/init.d/ziti-wifi enable
killall -HUP rpcd 2>/dev/null
exit 0
endef

# Real removal only: an upgrade does not run it. Everything the package created goes, by name
# and in the order that keeps the network closed; the identities, ziti.* and everything else
# of the router stay as they are.
define Package/$(PKG_NAME)/prerm
#!/bin/sh
[ -n "$${IPKG_INSTROOT}" ] && exit 0
[ "$${PKG_UPGRADE:-}" = 1 ] && exit 0
/usr/libexec/ziti-wifi/ziti-wifi teardown purge
exit 0
endef

# The lock file that procd makes for every service. The stop that OpenWrt adds after the
# script above makes it once more, so it goes here.
define Package/$(PKG_NAME)/postrm
#!/bin/sh
[ -n "$${IPKG_INSTROOT}" ] && exit 0
[ "$${PKG_UPGRADE:-}" = 1 ] && exit 0
rm -f /var/lock/procd_ziti-wifi.lock
exit 0
endef

$(eval $(call BuildPackage,$(PKG_NAME)))
