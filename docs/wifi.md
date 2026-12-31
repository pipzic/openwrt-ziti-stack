# The Wi-Fi network that works only through Ziti

`luci-app-ziti-wifi` adds the tab **Services > OpenZiti > Wi-Fi**. It creates one Wi-Fi network whose devices reach what one Ziti identity offers, and nothing else.

- [Create the network](#create-the-network)
- [Which identity to choose](#which-identity-to-choose)
- [When Ziti does not work](#when-ziti-does-not-work)
- [Turn off, change, delete](#turn-off-change-delete)
- [After an OpenWrt upgrade](#after-an-openwrt-upgrade)
- [Limits](#limits)
- [What is this on my router](#what-is-this-on-my-router)

## Create the network

You need `ziti-edge-tunnel`, `luci-app-ziti` and an identity that is enrolled on the Identities page. The package is never installed by default:

```sh
apk update
apk add luci-app-ziti-wifi
```

1. On the Settings page, choose the identity of the router first, if you have not done that yet.
2. Open the **Wi-Fi** tab and choose the identity for the Wi-Fi. Nothing is chosen for you.
3. Enter the name and the password.
4. Press **Create Wi-Fi**.

The bands (2.4 and 5 GHz) and the encryption (WPA2 and WPA3 together) have good defaults. Under **Additional settings** you can hide the name, let the devices see each other, limit their number, or set other DNS servers.

Everything else (a MAC filter, roaming and so on) is on the page **Network > Wireless**, where the access points of this network are listed like any other. The link **Open the Wireless page** leads there. What you set there stays when you save on this tab. Do not change Network, Mode and RADIUS Dynamic VLAN Assignment there: devices could get past Ziti or lose the network. If they can get past Ziti, the tab shows a red warning. **Check** finds all three, and **Repair** puts them back.

The network is closed before its name appears on the air, so there is no moment without protection. The tab then says in plain words whether the network works now.

## Which identity to choose

| Identity of the Wi-Fi | What opens from the Wi-Fi |
|---|---|
| The router's own, without an exit | Only the services of the identity |
| The router's own, with an exit | The whole internet, through Ziti. The LAN of the router does the same, as before |
| Another one, without an exit | Only the services of that identity |
| Another one, with an exit | The whole internet, through that identity |

An exit is a service for all addresses. Without it other sites do not open, and their names do not even resolve.

The router keeps its own identity in all four cases. For another identity the package starts a second tunnel. The package never changes, turns off or deletes an identity, and an identity that the Wi-Fi uses cannot be removed on the Identities page.

## When Ziti does not work

Nothing opens. This holds when the tunnel has stopped or hangs, when the identity is not connected or has no services, while the router starts, and when the package itself is missing after a firmware upgrade.

Two independent things make sure of that. The routing rules send everything from this network into a table that knows only the Ziti tunnel, and refuse what is left. The firewall lets this network into the Ziti tunnel and nowhere else.

A tunnel that hangs is noticed and restarted. If someone changed a part by hand, the tab warns you. **Check** lists what is wrong, and **Repair** puts back what is missing. A firewall rule or zone that you added yourself stays until you remove it.

## Turn off, change, delete

- **Turn off** takes the network off the air and keeps its settings.
- **Save & Apply** applies a changed name, password, identity or band.
- **Delete** removes the network and every part of the list below.
- `apk del luci-app-ziti-wifi` does the same and removes the package.

Other networks, the router's own settings and all identities stay as they are. If LuCI has changes that you have not applied yet (Network, Wireless, DHCP, Firewall), the tab asks you to apply or drop them first. Otherwise it would apply them for you.

## After an OpenWrt upgrade

A new firmware does not contain the package. If you kept the settings, the Wi-Fi network is still on the air with its name and password. Devices connect and get an address, but nothing opens. That is safe, but it looks broken. Install `luci-app-ziti-wifi` again, and it works as before. If you do not want it any more, delete the network before the upgrade.

## Limits

- One network, IPv4 only. IPv6 is off on it.
- Another identity needs a second tunnel and therefore memory. With less than 100 MB free the network is not created.
- The second tunnel reaches its controller over the normal routes of the router. If the router itself sends everything through an exit, this path may go through the exit too.
- Public DNS servers must not be addresses of the router. Its own DNS would answer even when Ziti is down. The form refuses them.
- While the firewall is stopped by hand (`service firewall stop`), the router's own DNS answers this network. The names that a device looks up then leave the router. The devices still reach nothing.
- A Wi-Fi VLAN (`config wifi-vlan` in `/etc/config/wireless`) without the option `iface` belongs to every access point, this network included, and can put a device into another network. The tab warns about it, but does not change it: it is not part of this network.
- If the routing rules are removed by hand, a Wi-Fi with an identity of its own can get into the tunnel of the router. It still does not get past Ziti.
- A band without a radio, or with a radio that is off, is skipped, and the tab says so. Changing the network interrupts other Wi-Fi networks on the same radio for a moment.

## What is this on my router

Everything has `ziti_wifi` in its name. It appears when you create the network and goes away with it.

| Name | What it is | What for |
|---|---|---|
| `wireless.ziti_wifi_2g`, `wireless.ziti_wifi_5g` | Access points | The Wi-Fi name on each band |
| `network.ziti_wifi_device`, `br-ziti_wifi` | Bridge | Joins the access points |
| `network.ziti_wifi` | Interface, `10.77.0.1/24` by default | The router's address in this network |
| `dhcp.ziti_wifi` | Address pool | Gives the devices their addresses |
| `network.ziti_wifi_rule_src`, `_rule_in` | Routing rules, priority 60 and 61 | Send the traffic of this network into table `1910` (`ziti_wifi`) |
| `network.ziti_wifi_rule_src_dead`, `_rule_in_dead`, `_rule6_dead` | Routing rules, priority 62 and 63, IPv6 60 | The kill switch: what the table does not route is refused |
| `network.ziti_wifi_route` | Route in table `1910` | The address range of the network itself |
| `firewall.ziti_wifi_zone` | Firewall zone `ziti_wifi` | Lets nothing through except into the two zones below |
| `firewall.ziti_wifi_tunnel_zone` | Firewall zone `ziti_wifi_tunnel` | The device `ziti_wifi0` of the second tunnel |
| `firewall.ziti_wifi_forwarding`, `_forwarding_main` | Forwardings to `ziti_wifi_tunnel` and to `ziti` | The only two ways out |
| `firewall.ziti_wifi_rule_dhcp` | Firewall rule | Lets the devices ask for an address |
| `firewall.ziti_wifi_redirect_dns` | Redirect | Sends every DNS question to the network's own DNS, also one for `8.8.8.8` |
| `firewall.ziti_wifi_rule_dns_main`, `_dns_own`, `_dns_dead` | Firewall rules | That DNS asks only through a Ziti tunnel |
| Service `ziti-wifi` | DNS on port `5310`, the second tunnel `ziti-wifi-tunnel` and its watchdog | Runs only while the network is on. The second tunnel runs only for another identity |
| `/var/run/ziti-wifi*`, `/tmp/.ziti-wifi/` | Runtime files in memory | Empty after **Delete**, gone with the package or a reboot |

The settings are in `/etc/config/ziti_wifi`. That file and the name of the routing table (`/etc/iproute2/rt_tables.d/ziti_wifi.conf`) belong to the package and are removed with it.

The package does not write to `/etc/config/ziti` or `/etc/ziti/`. It does not use the zone, tables (`1890` to `1892`) or rule numbers (`94` to `102`) of the router's own tunnel.
