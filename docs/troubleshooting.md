# If something is wrong

Start with **Services > OpenZiti > Status**. It shows the state of the tunnel in words. The log is under **Status > System Log** in the web interface, or on the command line:

```sh
logread | grep -i ziti
```

- [The state on the Status page](#the-state-on-the-status-page)
- [Names, services and devices](#names-services-and-devices)
- [Enrolling](#enrolling)
- [The internet is gone](#the-internet-is-gone)

## The state on the Status page

| State | What it means | What to do |
|---|---|---|
| Working | The check passed | Nothing. A single service can still be down: the check covers OpenZiti, not every service. See [what is checked](how-it-works.md#what-is-checked) |
| Starting | The tunnel has just started | Wait. The first check comes about 15 seconds after the start (`watchdog_grace`) |
| No connection to the controller or OpenZiti routers | The internet works, but Ziti does not answer | Check the controller. The watchdog restarts the tunnel by itself, after pauses that grow from 30 seconds to 30 minutes |
| No internet connection | The router cannot reach the internet outside the tunnel | Fix the WAN connection first. The watchdog does not restart the tunnel for this |
| Connected, but traffic checks failed | The tunnel is connected, but no test connection through it worked | Test an address of a service you can use. If the automatic choice does not fit, add an address under **Check specific resources** |
| Tunnel routes missing | The tunnel runs, but the routes of the services are not in the routing table | The watchdog restarts the tunnel after a pause. If it repeats, read the log |
| Tunnel not responding | The tunnel does not answer the watchdog | The watchdog sends traffic around it and restarts it after a pause |
| No identity chosen or enrolled for the router | The router has no identity to use | Enroll one on the Identities page, or choose one on the Settings page |
| No services available | The identity is off, or it has no services | Check the Dial policies on the controller. Check that the identity is enabled on the Identities page |
| Tunnel process exited | The tunnel ended without **Stop**, and the system (procd) starts it again | Wait a few seconds. If it keeps happening, read the log |
| Not checked: the watchdog is off | `watchdog_enabled` is `0` | Turn the watchdog on in the settings |
| Stopped | You stopped the tunnel | Press **Start** |

In every state with "tunnel bypass enabled", your traffic goes around the tunnel with your normal public address, unless you turned on **Block services on failure**.

## Names, services and devices

| What you see | What to do |
|---|---|
| A service name does not open | On the controller, check that the identity has a Dial policy for the service. Make sure the device uses the router as its DNS server. A device in the list **Bypass the tunnel completely** cannot use service names at all |
| A service with an IP address does not open | On the controller, check the Dial policy. Check that the device is in a firewall zone listed in `source_zones` |
| `ping` answers, but the service does not work | The tunneler answers every `ping` by itself, and OpenZiti carries only TCP and UDP. Test with the program that you want to use |
| A DNS server behind the tunnel does not answer | Add a rule for its domain under **Network > DHCP and DNS > Forwards**, and use a service that intercepts the server's address. It answers only while the tunnel works |
| A controller or router in your LAN is missing on the Status page | Add its address under **Bypass the tunnel completely**. The search repeats every 5 minutes |
| The Status page says that tunnel exceptions could not be enabled, because a table or a priority is taken | Another program uses the same routing table or rule priority. Choose free numbers for `bypass_table` and `bypass_priority` in the settings, then reboot |
| The Status page says that default routes were found on more than one device | The router has several WAN connections. Replies to connections from the internet can leave through the wrong one |
| A port forward or SSH from outside stopped working with a full tunnel | The watchdog keeps these replies outside the tunnel. This works with one WAN connection. See [Traffic that stays out of the tunnel](how-it-works.md#traffic-that-stays-out-of-the-tunnel) |
| Nothing opens on the Ziti-only Wi-Fi after an OpenWrt upgrade | The package is gone with the firmware. Install `luci-app-ziti-wifi` again. See [the Wi-Fi page](wifi.md#after-an-openwrt-upgrade) |

## Enrolling

| Message | What to do |
|---|---|
| The token is invalid: it has expired, was already used, or was revoked | Create a new identity and a new `.jwt` file on the controller. A token works only once |
| The selected file is not an OpenZiti token | Select the `.jwt` file that your controller made |
| Cannot reach the controller named in the token | Check the internet connection of the router and the controller's address |
| Choose the router identity on the Settings page first | Several identities are enabled and none is chosen. Choose one, then enroll again |
| The router uses this identity, or the Wi-Fi network uses it | You cannot remove an identity that is in use. Choose another one on the Settings page or the Wi-Fi page first |

Enrolling without the web interface: [Install and enroll by hand](install-by-hand.md#enroll-an-identity).

## The internet is gone

If the LAN has no internet, press **Stop** on the Status page, or run:

```sh
/etc/init.d/ziti-edge-tunnel stop
```

**Stop** also ends [blocking on failure](how-it-works.md#blocking-on-failure). If the internet returns, read the log before you start the tunnel again.
