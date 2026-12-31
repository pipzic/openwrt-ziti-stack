# Changes on the router

What the packages add and change, so that you can find it and check it. The parts of the Wi-Fi network have their own list in [the Wi-Fi network](wifi.md#what-is-this-on-my-router).

## Files and settings

| What | Where |
|---|---|
| The tunneler, the watchdog and their two services | `/usr/bin/ziti-edge-tunnel`, `/usr/libexec/ziti-boot-guard`, `/etc/init.d/ziti-edge-tunnel`, `/etc/init.d/ziti-guard`, with links in `/etc/rc.d` |
| Settings and identities | `/etc/config/ziti`, `/etc/ziti/identities/`, `/etc/ziti/state/` |
| What the watchdog remembers | `/etc/ziti/dns.saved` (your original `strictorder`), `/etc/ziti/service-names` and `/etc/ziti/service-prefixes` (for blocking) |
| Firewall zone `ziti` | Device `ziti0`. Input and forward rejected, output accepted, masquerading and MSS clamping on |
| Firewall forwardings `ziti_fwd_<zone>` | From each zone in `source_zones` to `ziti`. Forwardings that you made yourself stay |
| Firewall rules for replies to connections from the internet | `/etc/ziti/fw4-replies.nft`, included by the section `ziti_replies` |
| System group `ziti` | In `/etc/group`, for the control socket of the tunneler |
| dnsmasq, `strictorder` | Set to `1`, so that OpenZiti is asked before your own servers |
| dnsmasq, `server` list | `198.18.0.2` is added at the top while the tunnel works. Your entries keep their order. dnsmasq restarts when this changes |
| Names of the routing tables | `/etc/iproute2/rt_tables.d/ziti-edge-tunnel.conf` |
| Other packages | `curl`, `ip-full`, `kmod-tun` and libraries |
| Web interface (`luci-app-ziti`) | Pages in `/www/luci-static/resources/view/ziti/`, `/usr/libexec/rpcd/ziti`, its access rules and menu entry, the Russian translation |
| Feed (`install.sh`) | `/etc/apk/keys/openwrt-ziti-stack.pem`, `/etc/apk/repositories.d/openwrt-ziti-stack.list` |

Not touched: your DNS servers, rebind protection, `/etc/hosts`, your own forwardings into `ziti`, the forwarding from `lan` to `wan`, WAN and wireless settings.

## While it runs

| What | When |
|---|---|
| `ziti0`, and a route in the main table for each service | While the tunnel runs |
| `/var/run/ziti-*`, `/var/run/ziti-edge-tunnel/` | Runtime files, gone after a reboot |
| `ziti-fabric.conf` in dnsmasq's configuration directory | While the watchdog runs: where to ask for the names of controllers and routers |
| `ziti-block.conf` in the same directory | During bypass, with **Block services on failure** on |

## Routing rules and tables

You need this table only when you look for a conflict with other routing software; there is nothing to set up. It shows the default settings. `ip rule` and `ip route show table <name>` show them; `ip -N rule` prints numbers instead of names.

| Priority | What it does | When |
|---|---|---|
| 94 | The watchdog's own checks through `ziti0` use the main table | Always |
| 95 | Replies to connections from the internet use table `1891` | Always |
| 96 | The router's traffic to controllers, routers and the DNS servers that know them uses table `1891` | Always |
| 97, 98 | Devices that bypass the tunnel completely: service-name addresses are refused, everything else uses table `1891` | Always |
| 99 | Devices that use the tunnel only for services, and the router itself: table `1892` | Always |
| 100 | Table `1890`. A first rule lets the watchdog's checks still reach the tunnel | During bypass |
| 101, 102 | Traffic to a remembered service address may use only a specific route, otherwise it is refused. One pair per source-zone device and address | With **Block services on failure** on, while the tunnel is meant to run |

"Always" means: from the first pass of the watchdog until the package is removed or the router reboots, whether the tunnel works or not.

| Table | Contents |
|---|---|
| `1890`, `ziti_bypass` | The main table without the tunnel's routes |
| `1891`, `ziti_direct` | The same, for traffic that must stay out of the tunnel |
| `1892`, `ziti_services` | The same, but addresses of services are passed on to the following rules |

Each table ends with "unreachable", so traffic never falls through into the tunnel by accident. Not copied: routes on a link that is down, multipath routes, nexthop-object routes, `throw` routes and local addresses. The tables are updated in place and never emptied while they are in use.

With another `bypass_priority` or `bypass_table` all numbers move along. The names belong to the default numbers.

## After `apk del`

The removal stops both services and takes away the rules, the tables, the firewall sections and the dnsmasq changes, and puts your `strictorder` back. What stays:

- Your identities and state in `/etc/ziti/`, changed settings, and the group `ziti`, so that you can install again.
- The key and the feed list. [Remove them](update-and-remove.md#remove-the-packages) after the packages.
- Some files in `/var/run` until the next reboot.

If the cleanup fails, for example because the router loses power, rules or settings can stay behind. A reboot removes the rules and tables.
