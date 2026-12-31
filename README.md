# openwrt-ziti-stack

[OpenZiti](https://openziti.io) for OpenWrt 25.12 routers: signed packages, installed with `apk`.

With OpenZiti on the router, every device behind it can use your private services. TVs, printers and guests' phones need no software of their own, and the router needs no open ports and no public IP address. The router can also:

- send the internet traffic of your LAN through another place, for example a travel router through your home;
- offer services from its own LAN to other Ziti users;
- run a separate Wi-Fi network that works only through Ziti.

Before you start:

- You need an OpenZiti controller, your own or someone else's, that gives the router an identity.
- Only official OpenWrt firmware is supported, not the firmware of the router's maker. Packages are built for `aarch64_cortex-a53` ([tested routers](docs/compatibility.md)).
- OpenZiti carries TCP and UDP only, so `ping` through the tunnel does not tell you anything.
- The tunnel is slower than WireGuard and other VPNs that run in the kernel.
- The package uses the addresses `198.18.0.0/16`. Do not install it if your network already uses them.

## Install

The packages take about 9 MB. Run this on the router over SSH:

```sh
uclient-fetch -q -O - https://raw.githubusercontent.com/pipzic/openwrt-ziti-stack/master/install.sh | sh -s -- ziti-edge-tunnel luci-app-ziti
```

The script adds this project's package feed and its key, then installs what you name. To see every step or do it by hand, read [Install by hand](docs/install-by-hand.md).

| Package | What it is |
|---|---|
| `ziti-edge-tunnel` | The tunnel itself and a watchdog that looks after it. Always needed |
| `luci-app-ziti` | The pages under **Services > OpenZiti** in the web interface |
| `luci-app-ziti-wifi` | A Wi-Fi network that works only through Ziti. Install it only if you want one |

## Connect the router

1. Create an identity for the router on your controller and download its `.jwt` file.
2. Open **Services > OpenZiti > Identities**, select the file and press **Enroll**.
3. Open the **Status** page. After about a minute the state is **Working**.

Without the web interface, copy the file to `/tmp/device.jwt` on the router and run:

```sh
ziti-edge-tunnel enroll --jwt /tmp/device.jwt --identity /etc/ziti/identities/device.json
chmod 600 /etc/ziti/identities/device.json
rm /tmp/device.jwt
uci set ziti.main.identity=device
uci commit ziti
/etc/init.d/ziti-edge-tunnel restart
```

What the router may do is decided on the controller. A Dial policy lets the router and its LAN use a service. A Bind policy lets the router offer one.

You can enroll several identities, but the router uses one of them: the one you select on the Identities page.

## What to expect

**Only Ziti services go through the tunnel.** Everything else leaves through your normal internet connection. To send all traffic of the LAN through Ziti, use a service that intercepts `0.0.0.0/1` and `128.0.0.0/1`. A service with `0.0.0.0/0` does not work on a router.

**If the tunnel breaks, your internet keeps working.** The watchdog notices it, usually within half a minute, sends traffic around the tunnel, repairs the tunnel, and then goes back to it. During that time your traffic has your normal public address. If you would rather have no access than the wrong path, turn on **Block services on failure** in the settings.

**The watchdog checks the tunnel, not every service.** A single service can be down while the state is still **Working**. To watch a certain address, add it under **Check specific resources**.

**Some hosts can stay out of the tunnel.** In the settings you can list devices that never use it, or that use it only for services. A Ziti controller or router in your own LAN is found and left out automatically. This works for IPv4 only.

More: [how it works](docs/how-it-works.md), [all settings](docs/settings.md).

## A Wi-Fi network that works only through Ziti

`luci-app-ziti-wifi` adds a second Wi-Fi network to the router. Devices on it reach what one Ziti identity offers and nothing else: not your LAN, not the router, not the internet past Ziti. If Ziti is not working, nothing opens on this network. It never falls back to the normal internet.

```sh
apk update
apk add luci-app-ziti-wifi
```

Open **Services > OpenZiti > Wi-Fi**, enter a name and a password, choose the identity, and press **Create Wi-Fi**. The tab then tells you whether the network works right now.

What opens depends on the identity:

- **An identity with an exit** (a service for all addresses): the whole internet, through Ziti.
- **An identity without an exit:** only its own services. Other sites do not open.

The Wi-Fi can use the router's identity or a different one. The two choices do not affect each other. A different identity needs about 100 MB of free memory, because a second tunnel runs for it.

**Delete** in the tab, or `apk del luci-app-ziti-wifi`, removes the network and everything that was created for it. Your identities and your other networks stay as they are.

Details, limits and the names of everything it creates: [the Wi-Fi network](docs/wifi.md).

## What it changes on your router

- **Adds** two services (`ziti-edge-tunnel` and `ziti-guard`, the watchdog), the settings in `/etc/config/ziti`, your identities in `/etc/ziti/`, the network device `ziti0` and a firewall zone `ziti`.
- **Changes** two settings of dnsmasq, the router's DNS server: Ziti is asked first, then your own DNS servers.
- **Does not touch** your DNS servers, WAN, Wi-Fi networks, `/etc/hosts`, or firewall rules that you made.

The full list, with routing tables and rule numbers: [changes on the router](docs/changes.md).

## Update

```sh
apk update
apk add --upgrade ziti-edge-tunnel luci-app-ziti
```

Name only the packages you have. If you use the Wi-Fi network, add `luci-app-ziti-wifi`.

## After an OpenWrt upgrade

A new firmware does not contain these packages, also when it is built by Attended Sysupgrade or `owut`. Your identities and settings are kept if you keep settings during the upgrade. Run the install command again with the same packages, and everything works as before. [openwrt-upgrade](https://github.com/pipzic/openwrt-upgrade) does this for you.

Until then a Wi-Fi network made by `luci-app-ziti-wifi` stays on the air, but nothing opens on it.

## Turn off or remove

Stop the tunnel now, and keep it off after a reboot:

```sh
/etc/init.d/ziti-edge-tunnel stop
/etc/init.d/ziti-edge-tunnel disable
```

Remove everything:

```sh
apk del luci-app-ziti-wifi luci-app-ziti ziti-edge-tunnel
rm /etc/apk/repositories.d/openwrt-ziti-stack.list /etc/apk/keys/openwrt-ziti-stack.pem
```

Your identities in `/etc/ziti/` and changed settings stay, so that you can install again. Delete them yourself if you do not need them. If something looks wrong after the removal, reboot: routing rules do not survive that.

## If something is wrong

Start with **Services > OpenZiti > Status**. The log is under **Status > System Log**, or `logread | grep -i ziti`.

| What you see | What to do |
|---|---|
| No connection to the controller or OpenZiti routers | The internet works, but Ziti does not answer. Check the controller. The watchdog keeps trying by itself |
| Connected, but traffic checks failed | Test an address of a service you can use. Add it under **Check specific resources** if the automatic choice does not fit |
| A service name does not open | Check on the controller that the identity has a Dial policy for it. A device must use the router as its DNS server |
| `ping` answers, but the service does not work | The tunneler answers every `ping` by itself. Test with the program you want to use |
| The LAN has no internet | Press **Stop** on the Status page or run the stop command above. If the internet returns, look at the log before you start the tunnel again |

## Can you trust these packages?

GitHub builds every package from this repository, and only if all tests pass. The package list is signed, and `apk` refuses packages that were changed later. The signature shows that a package comes from this project. It cannot show that the code is good: the code is here for you to read. New OpenWrt 25.12 releases are added automatically, usually within a day.

More about it: [building, tests and sources](docs/development.md), [releases](docs/releases.md), [changelog](CHANGELOG.md).

## License

[Apache License 2.0](LICENSE). See [NOTICE](NOTICE) for third-party software. The packages are based on the upstream project [ziti-openwrt](https://github.com/openziti/ziti-openwrt), which is made for OpenWrt 23.05.
