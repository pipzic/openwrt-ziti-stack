# Update, upgrade, turn off, remove

- [Update the packages](#update-the-packages)
- [After an OpenWrt upgrade](#after-an-openwrt-upgrade)
- [Turn the tunnel off](#turn-the-tunnel-off)
- [Remove the packages](#remove-the-packages)

## Update the packages

```sh
apk update
apk add --upgrade ziti-edge-tunnel luci-app-ziti
```

Name only the packages you have. If you use the Wi-Fi network, add `luci-app-ziti-wifi`. Do not run `apk upgrade` for this: it upgrades every package on the router.

## After an OpenWrt upgrade

A new firmware does not contain these packages. This is true also when Attended Sysupgrade or `owut` builds the image. If you keep settings during the upgrade, your identities and settings stay on the router. Run the install command again with the packages you had before:

```sh
uclient-fetch -q -O - https://raw.githubusercontent.com/pipzic/openwrt-ziti-stack/master/install.sh | sh -s -- ziti-edge-tunnel luci-app-ziti
```

[openwrt-upgrade](https://github.com/pipzic/openwrt-upgrade) can do this step for you after the upgrade.

Until then, a Wi-Fi network made by `luci-app-ziti-wifi` stays on the air, but nothing opens on it. [The Wi-Fi page](wifi.md#after-an-openwrt-upgrade) says more.

## Turn the tunnel off

Stop the tunnel now, and keep it off after a reboot:

```sh
/etc/init.d/ziti-edge-tunnel stop
/etc/init.d/ziti-edge-tunnel disable
```

The same is possible on the **Status** page with **Stop** and the **Start at boot** button. The watchdog never starts a tunnel that you stopped. To use Ziti again, run `enable` and `start` instead.

## Remove the packages

```sh
apk del luci-app-ziti-wifi luci-app-ziti ziti-edge-tunnel
rm /etc/apk/repositories.d/openwrt-ziti-stack.list /etc/apk/keys/openwrt-ziti-stack.pem
```

The first line removes the packages together with the routing rules, the firewall sections and the dnsmasq changes that they made. The second line removes the package feed and its key. List only the packages you installed.

**What stays.** Your identities and state in `/etc/ziti/` and your changed settings stay, so that you can install again. Delete them yourself if you do not need them. [Changes on the router](changes.md#after-apk-del) lists everything that stays.

If something looks wrong after the removal, reboot the router. A reboot clears routing rules that the removal could not.
