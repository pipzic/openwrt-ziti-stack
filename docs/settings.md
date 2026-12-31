# Settings

Change them under **Services > OpenZiti > Settings**, or with `uci` in `/etc/config/ziti`. Rarely needed ones are under **Additional settings**. A change works at once and does not restart the tunnel. There are two exceptions: another `identity` restarts the tunnel, and `bypass_table`, `bypass_priority` and `reply_mark` need a reboot.

| Option | Default | Meaning |
|---|---|---|
| `identity` | not set | The identity the router uses: an id, `none`, or not set (every enabled identity, as before r36). Any other value counts as `none` |
| `log_level` | `INFO` | Log detail level |
| `source_zones` | `lan` | Firewall zones whose traffic may enter the tunnel |
| `watchdog_enabled` | `1` | Check the tunnel and send traffic around it on failure |
| `block_on_failure` | `0` | During bypass, block traffic to cached service addresses and names. With the watchdog on, installed rules also prevent source-zone traffic to cached non-default service prefixes from falling back to less specific routes after an unexpected process exit |
| `watchdog_probes` | none | Resources that must accept a connection, as `address[:port]` or `name[:port]`, port 443 if omitted |
| `watchdog_interval` | `5` | Seconds between checks |
| `watchdog_sync_interval` | `15` | Seconds between routine syncs of the firewall, DNS and routing rules. A tunnel start, stop or crash, a watchdog state change, a WAN route change or a settings change starts one at once |
| `watchdog_fails` | `3` | Consecutive failed checks before bypass; an unresponsive tunnel triggers bypass immediately |
| `watchdog_recover` | `2` | Consecutive successful checks before restoring tunnel routing |
| `watchdog_timeout` | `12` | Seconds to wait for one address. The fabric reports a failed connection after about 10 seconds, so keep it at 11 or more |
| `watchdog_grace` | `15` | Seconds before the first check after a start |
| `watchdog_probe_count` | `3` | Maximum addresses sampled per check, from services or the custom resource list |
| `watchdog_wan_probes` | `1.1.1.1 8.8.8.8 9.9.9.9 208.67.222.222` | Addresses checked outside the tunnel to distinguish an internet outage from an OpenZiti network failure |
| `watchdog_restart_delays` | `30 120 600 1800` | Seconds before each restart; the last one repeats |
| `watchdog_status_timeout` | `4` | Timeout in seconds for each tunnel status request; a failed request or timeout marks the tunnel as unresponsive |
| `watchdog_wan_timeout` | `3` | Seconds to wait for one internet check address |
| `watchdog_dns_timeout` | `3` | Seconds to wait for a DNS answer |
| `bypass_table` | `1890` | Routing table of the bypass. Exceptions use the next two tables. Changes wait for a new allocation as described above |
| `bypass_priority` | `100` | Priority of the rule that selects the bypass table, 7 to 32700. Exceptions use the six priorities before it, blocking rules the two after it. Changes wait for a new allocation as described above |
| `direct_fabric` | `1` | Ziti controllers and routers found in the LAN bypass the tunnel completely |
| `direct_sources` | none | Addresses or subnets that bypass the tunnel completely |
| `services_sources` | none | Addresses or subnets that use the tunnel only for services |
| `reply_mark` | `0x20000000` | Connection mark bit for connections from WAN; choose another if other software uses it. Changes wait for a new allocation as described above |
| `fabric_refresh` | `300` | Seconds after a lookup round finishes before the next round starts |
| `fabric_stale` | `3600` | Seconds since the last confirmation before a cached fabric entry expires |

The watchdog recognises its routing rules by their numbers. If another program uses the same table numbers or priorities, choose free ones in the settings.

## What cannot be changed

- **The addresses for service names,** `198.18.0.0/16`, with the OpenZiti resolver at `198.18.0.2`.
- **The dnsmasq instance.** The package changes the first one (`dhcp.@dnsmasq[0]`) and puts its rules into the configuration directory of the first one it finds. With several instances these may be two different ones.
