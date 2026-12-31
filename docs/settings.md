# Settings

Change them under **Services > OpenZiti > Settings**, or with `uci` in `/etc/config/ziti`. Rarely needed ones are under **Additional settings**. A change works at once and does not restart the tunnel. There are two exceptions: another `identity` restarts the tunnel, and `bypass_table`, `bypass_priority` and `reply_mark` need a reboot.

| Option | Default | Meaning |
|---|---|---|
| `identity` | not set | The identity the router uses: an id, `none`, or not set (every enabled identity, as in package release r35 and older). Any other value counts as `none` |
| `log_level` | `INFO` | Log detail level |
| `source_zones` | `lan` | Firewall zones whose traffic may enter the tunnel |
| `watchdog_enabled` | `1` | Check the tunnel, and send traffic around it when it fails |
| `block_on_failure` | `0` | During bypass, refuse traffic to the remembered service addresses and names. With the watchdog on, extra rules also stop traffic from the source zones to these addresses from taking a less specific route when the tunnel process exits unexpectedly. See [Blocking on failure](how-it-works.md#blocking-on-failure) |
| `watchdog_probes` | none | Resources that must accept a connection, as `address[:port]` or `name[:port]`, port 443 if omitted |
| `watchdog_interval` | `5` | Seconds between checks |
| `watchdog_sync_interval` | `15` | Seconds between routine updates of the firewall, DNS and routing rules. A tunnel start, stop or crash, a change of watchdog state, a WAN route change or a settings change starts one at once |
| `watchdog_fails` | `3` | Failed checks in a row before bypass starts. A tunnel that does not respond starts it at once |
| `watchdog_recover` | `2` | Good checks in a row before traffic returns to the tunnel |
| `watchdog_timeout` | `12` | Seconds to wait for one address. OpenZiti reports a failed connection after about 10 seconds, so keep this at 11 or more |
| `watchdog_grace` | `15` | Seconds before the first check after a start |
| `watchdog_probe_count` | `3` | How many addresses one check picks, from the services or from your own list |
| `watchdog_wan_probes` | `1.1.1.1 8.8.8.8 9.9.9.9 208.67.222.222` | Addresses that the watchdog tries outside the tunnel, to tell a lost internet connection from a failure of the OpenZiti network |
| `watchdog_restart_delays` | `30 120 600 1800` | Pauses before the restarts, in seconds. The last one repeats |
| `watchdog_status_timeout` | `4` | Seconds to wait for each status request to the tunnel. A request that fails or times out counts the tunnel as not responding |
| `watchdog_wan_timeout` | `3` | Seconds to wait for one internet check address |
| `watchdog_dns_timeout` | `3` | Seconds to wait for a DNS answer |
| `bypass_table` | `1890` | Routing table of the bypass. The hosts that stay out of the tunnel use the next two tables. A change needs a reboot |
| `bypass_priority` | `100` | Priority of the rule that selects the bypass table, 7 to 32700. The rules for hosts that stay out of the tunnel use the six priorities before it, and the blocking rules use the two after it. A change needs a reboot |
| `direct_fabric` | `1` | Ziti controllers and routers found in your LAN stay out of the tunnel |
| `direct_sources` | none | Devices (addresses or subnets) that never use the tunnel |
| `services_sources` | none | Devices (addresses or subnets) that use the tunnel only for services |
| `reply_mark` | `0x20000000` | The mark bit that tags connections coming in from the WAN. Choose another if other software uses it. A change needs a reboot |
| `fabric_refresh` | `300` | Seconds between two searches for controllers and routers in your LAN |
| `fabric_stale` | `3600` | Seconds after which a host that was not confirmed again is forgotten |

The watchdog recognises its routing rules by their numbers. If another program uses the same table numbers or priorities, choose free ones in the settings.

## What cannot be changed

- **The addresses for service names,** `198.18.0.0/16`, with the OpenZiti resolver at `198.18.0.2`.
- **The dnsmasq instance.** The package changes the first one (`dhcp.@dnsmasq[0]`) and puts its rules into the configuration directory of the first one it finds. With several instances these may be two different ones.
