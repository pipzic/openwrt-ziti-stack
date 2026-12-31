# Changelog

Package versions are `<ziti-edge-tunnel version>-r<PACKAGE_RELEASE>`, for example `1.22.1-r33`. The first part is the version of the upstream tunneler. The `r` number goes up with every change to the packages, because `apk` upgrades only to a higher version.

Releases r6 to r21 were test builds and were not published. r22 is the first published release after r5. Each entry lists what changed since the build before it.

## 1.22.1-r40 - 2026-12-31

### Fixed

- **An update of the package no longer takes Ziti out of the router's DNS.** For up to half a minute the names of Ziti services did not work or led past the tunnel, and dnsmasq was restarted twice. The DNS now stays as it is while the tunnel works.

## 1.22.1-r39 - 2026-12-31

### Added

- **A link from the Wi-Fi page to all settings of the access points** (Network > Wireless), such as a MAC filter or roaming. What is set there stays when you save on the Wi-Fi page.
- The Wi-Fi page warns when a change made elsewhere lets devices past Ziti: an access point moved to another network, dynamic VLAN, or a Wi-Fi VLAN that belongs to every access point. **Check** also finds an access point in another mode. **Repair** puts back everything that belongs to this network.

## 1.22.1-r38 - 2026-12-31

The web interface is easier to read, and each choice is made in one place.

### Changed

- **The identity of the router is chosen on the Settings page,** as an ordinary setting that is saved with **Save & Apply**. The watchdog applies it within a few seconds, whether it was changed in LuCI, with `uci`, or by LuCI taking a change back. Only this setting restarts the tunnel.
- **The Identities page only shows who uses each identity:** the router, the Wi-Fi network, or nobody. Enroll, Remove, Enable and Disable are there as before.
- **The Wi-Fi page looks and works like the Settings page:** the state and its buttons first, then the main settings, then the rarely needed ones. A new identity is enrolled on the Identities page only.

### Removed

- The rpcd method `set_router_identity`. The choice is the option `ziti.main.identity`.

### Fixed

- **Check for updates** on the Settings page could not be pressed since r35.
- A failed enrollment changes nothing on the router.
- The Identities page shows the real state of an identity that only the Wi-Fi uses. Before, it said "Not used".
- The Wi-Fi page keeps what you typed in when a change fails, and offers no form when it cannot read the current settings.
- The Wi-Fi page warns about parts changed by hand while the network is off too.

## 1.22.1-r37 - 2026-12-31

A new optional package adds a Wi-Fi network that works only through Ziti.

### Added

- **`luci-app-ziti-wifi`.** It is not installed by default. After installation, **Services > OpenZiti > Wi-Fi** creates one Wi-Fi network (name, password, security, bands, hidden name, client isolation, number of clients, public DNS) with one button, and everything it needs: access points, bridge, address range, DHCP, firewall zones, routing rules and its own DNS. Devices on it reach only what the one identity you choose offers. If Ziti is not working, nothing opens. Deleting the network or removing the package removes every part it created, all named `ziti_wifi`, and nothing else. The settings live in `/etc/config/ziti_wifi` and survive an upgrade.
- **An identity of its own.** The Wi-Fi uses exactly one identity that you pick; nothing is chosen for you. If it is not the router's identity, a second tunneler runs for it, so the router keeps its own identity. The package never changes, picks, moves, turns off or deletes an identity.
- `ziti-edge-tunnel` can run a second time, with its own device name, routing table, control socket directory and log name, set by `ZITI_TUN_NAME`, `ZITI_TUN_TABLE`, `ZITI_IPC_DIR` and `ZITI_SYSLOG_IDENT` (`instance-env.patch`). Without them it behaves as before.
- The Identities page marks an identity used by the Wi-Fi, and refuses to remove it.

### Changed

- The status of the router's tunnel no longer counts the Wi-Fi's tunneler.
- Changing the router's identity stops the Wi-Fi's tunneler first and restarts it afterwards.
- Updating `ziti-edge-tunnel` from the web interface restarts the Wi-Fi service too.
- **Documentation.** The README is short now: what this is, how to install and connect it, what to expect, and what to do when something is wrong. The details have their own pages in `docs/`.
- `offlap.toml` describes how to build and test on another machine.

### Fixed

- **The tunneler could hang for ever while it stopped.** Its handlers for SIGTERM and for crashes write to the log and run the normal exit code, which can wait for a lock that the interrupted code holds. In tests about 1 stop in 25 hung, and then the tunnel did not come back until the process was killed. The process now ends after 3 seconds at the latest (`exit-on-signal.patch`).

## 1.22.1-r36 - 2026-12-31

The router now uses one identity that you choose.

### Added

- **One identity for the router.** The Identities page has a column with one choice per identity and a choice **None**. The router uses only the chosen identity. Two cannot be chosen. The others stay in the list and can be enrolled, removed and chosen later. Choosing restarts the tunnel and drops connections for a few seconds.
- The Status page shows which identity the router uses.
- **Readable names in the list.** An identity that the router does not use is shown by its last known name. A new one is shown by the name of its `.jwt` file until it connects for the first time.

### Changed

- **Nothing changes by itself.** After the upgrade the router keeps loading its enabled identities, as before, and the Identities page asks you to choose. Enrolling a new identity does not switch the router to it, unless the list was empty. If exactly one identity is enabled and you have not chosen, it is chosen when you enroll another one. With several enabled, enrolling asks you to choose first.
- The identity the router uses cannot be removed. Choose another one or **None** first.
- Turning an identity off and on works only for the identity the router uses. **Disable** asks for confirmation.
- The tunneler keeps its runtime data for the chosen identity in `/etc/ziti/state/<id>/`.

### Fixed

- **Names as text.** The pages put identity names and controller addresses into the page as HTML. A name with HTML in it, set on the controller, could run code in the browser of whoever opened the page. All values are now shown as plain text.

## 1.22.1-r35 - 2026-12-30

This release fixes problems found in a full review of the code. There are no new features.

### Fixed

- **Two identities and blocking.** With **Block services on failure** on and two identities enabled, one identity that was not connected yet could make the router forget the service names of the other. Their traffic was then not blocked. The names are now forgotten only after every identity has connected.
- **Two internet providers in one route.** If the router's default route has several gateways (multipath), a tunnel failure cut off the internet completely, and the tunnel could not come back. The bypass is now left out in this case, and the Status page says why.
- **Stop stays stopped.** If you pressed Stop while a check was running, the watchdog could start the tunnel again.
- **A crashed tunnel gets time to start.** After a crash the watchdog judged the new process before it was ready and turned on the bypass for no reason.
- **Clock changes.** When the router's clock was set back, the watchdog could wait for hours before it checked the tunnel again.
- **Full or read-only flash.** If a DNS change could not be saved, dnsmasq was restarted every 5 seconds. Now the watchdog tries once a minute and leaves dnsmasq alone.
- **A tunnel that does not answer.** Turning an identity on or off, or removing it, no longer hangs the web page. The page shows an error after a few seconds, and a removed identity is really gone.
- **Settings that were ignored without a word.** The settings page now refuses addresses with a netmask such as `10.0.0.0/255.255.255.0`, the prefix `/0` and ports outside 1 to 65535. The watchdog treats an interval or a timeout of 0 as not set, and ignores addresses with leading zeros such as `192.168.001.010`; one such address used to switch off all exceptions.
- **Identities page.** If the list cannot be read, the page shows the error instead of "No identities enrolled".
- A changed bypass priority applies to the blocking rules at the same time as to the other rules, not earlier.
- Service names that are not valid host names can no longer break the dnsmasq configuration.
- A firewall rule or redirect that happens to be called `ziti` is no longer taken for the Ziti zone.

### Changed

- **Routing tables have names.** `ip rule` now shows `ziti_bypass`, `ziti_direct` and `ziti_services` instead of 1890, 1891 and 1892. The firewall chains of the package carry a comment that says what they are for.
- The tunneler looks for the way to its controllers and routers only in the main routing table. With several routing tables it could pick a route into another tunnel.
- **Check for updates** needs write access, because it runs `apk update`. For a read-only user the button is disabled.
- The build checks the exact commit of every source it downloads and stops if one differs. The README lists them under Trust model.
- README: the limits of **Block services on failure** are described.

### Tests

- A new test installs the packages in an OpenWrt container, removes them and checks that nothing is left behind.
- Every fix above has a test. CI also checks that the key hash in `install.sh` and in the README matches the published key.

## 1.22.1-r34 - 2026-12-30

### Fixed

- A controller request whose answer is lost on the way back now fails in about 15 seconds instead of about 2 minutes. The request reached the controller, so `TCP_USER_TIMEOUT` did not apply, and the keepalive probes that should catch such a connection started only after OpenWrt's default of 120 seconds: upstream sets its 10-second delay through `TCP_KEEPALIVE`, an option Linux does not have. Controller connections now start probes after 10 seconds without any packet and repeat them every second (`TCP_KEEPIDLE`, `TCP_KEEPINTVL`), and a connection whose probes go unanswered fails, so the tunneler moves on to another controller sooner. On a path that loses the answers to one controller, the tunneler used to wait about 2.5 minutes per request before it switched to the other one.
- The binary test also checks this at run time: a connection to a controller that never answers has its keepalive timer due in at most 10 seconds, and when a firewall rule drops the controller's packets, the unanswered probes follow each other within a second. The test container gets `NET_ADMIN` for that rule and installs `ucode-mod-socket` for the silent controller.

## 1.22.1-r33 - 2026-12-28

### Changed

- The tunneler is upgraded from 1.18.7 to 1.22.1. It brings OpenZiti SDK 1.22.1 and tlsuv 0.46.3 (was 0.42.4), so connection and TLS handling, error texts and reconnect timing can differ from before.
- A CA bundle in an identity that cannot be loaded now fails the identity (`ZITI_INVALID_CONFIG`) instead of silently using the router's system certificates, as upstream changed in 1.20.0.
- `set_log_level` reports an unknown level as an error instead of ignoring it.
- The `log_level` setting in `/etc/config/ziti` is checked on start and reload. An unknown value is reported in the system log (tag `ziti`) and INFO is used. Accepted levels are NONE, ERROR, WARN, INFO, DEBUG, VERBOSE and TRACE, in any letter case; start and reload now treat them the same.
- The logging patch is rebuilt for the new source; the lines moved to DEBUG are the same as in r30.
- Every patch and the changed scripts now have tests that fail when a change is lost: a build guard for each patched line, binary checks and a run of the tunneler on the package from the feed, and unit tests for the guard and the init script. See the Tests section of the README.

### Fixed

- The guard reads the identity state in the new answer format of the tunneler's dump command. Without this every identity would have shown as not connected. The old format is still read, for a tunneler process that has not been restarted since the upgrade.

## 1.18.7-r32 for OpenWrt 25.12.7 - 2026-12-28

### Added

- Packages for OpenWrt 25.12.7, built with its SDK. They are the same r32 as for the other releases, so routers on earlier releases see no upgrade.

## 1.18.7-r32 - 2026-11-24

### Changed

- HTTP connections for controller, authentication and enrollment requests give up after 15 seconds when sent data is not acknowledged (`TCP_USER_TIMEOUT`). When a network path starts dropping a connection's packets without closing it, a request used to hang until the kernel gave up, about 16 minutes, and the tunneler re-authenticated afterwards and dropped all router connections. Now the request fails in about 15 seconds and the tunneler's usual retry and controller selection take over, so full recovery can take longer. Slow responses over a healthy connection are not affected.

## 1.18.7-r31 - 2026-11-20

### Changed

- "received message without conn_id or for unknown connection ct[DataType]" is logged at DEBUG when the message carries a connection ID. It means data arrived after the connection had closed, which is normal at teardown, and the tunneler still tells the router that the connection is gone. On a router with a few services it was over 100 WARN lines an hour. The same message for other content types, or without a connection ID, stays at WARN.

## 1.18.7-r30 - 2026-11-19

### Changed

- The tunneler logs through syslog, so each line keeps its own priority in `logread` and LuCI: `daemon.info` for INFO, `daemon.warn` for WARN, `daemon.err` for ERROR. Before, procd logged everything the tunneler wrote to stderr as `daemon.err`.
- Lines that every watchdog check produced are logged at DEBUG: "ziti dump started" and "ziti dump finished", "found record" for a resolved service name, and "inbound data on closed connection" after a probe. At the default INFO level they filled most of the log buffer: on a router with one dialed service, about 80% of the lines.

## 1.18.7-r29 - 2026-11-17

### Changed

- The router's own traffic uses the tunnel only for services. A full tunnel (`0.0.0.0/1` and `128.0.0.0/1`) now carries only the source zones: the router's internet traffic, including the tunneler's connections for services the router hosts, goes directly. A router that hosts an exit and sends its LAN through another exit no longer chains the two.

## 1.18.7-r28 - 2026-11-17

### Changed

- The identity and Start at boot buttons in LuCI name the action: a red Disable while on, a plain Enable while off.

### Fixed

- On a router that only hosts services, the watchdog probed the hosted services, found no tunnel routes for them and turned bypass on. It then restarted the tunnel every 30 minutes and dropped hosted connections. Probes and service names now come only from services the router dials.
- While bypass was on, the IPv6 bypass table could never match the main table when several devices had a route with the same prefix and metric, such as `fe80::/64`. The watchdog logged "bypass not complete; trying again" on every check. Such device routes are now appended.

## 1.18.7-r27 - 2026-11-16

### Added

- `watchdog_sync_interval` setting, also in LuCI under Additional settings, Checks.

### Changed

- The watchdog checks the tunnel every 5 seconds as before, but syncs the firewall, DNS and routing rules every 15 seconds. A tunnel start, stop or crash, a watchdog state change, a WAN route change or a settings change starts a sync at once. This lowers idle CPU use.

## 1.18.7-r26 - 2026-11-15

### Changed

- The watchdog uses less CPU while the tunnel is idle.
- Routine watchdog checks make fewer writes to flash.

### Fixed

- Turning bypass off could leave an IPv6 route behind and disable tunnel exceptions after a reinstall. Cleanup now deletes this route explicitly.

## 1.18.7-r25 - 2026-11-08

### Added

- Tunnel exceptions on the settings page: **Bypass the tunnel completely** (`direct_sources`) and **Tunnel only for services** (`services_sources`) for IPv4 addresses or subnets in the source zones. With its rules installed, complete bypass uses routes outside the tunnel and rejects traffic when no route matches. Traffic to service-name addresses is rejected. Services-only hosts send internet traffic directly and keep the usual bypass and blocking behaviour for services.
- The watchdog finds Ziti controllers and routers from the identities and the tunnel's state. Hosts reached through source-zone devices bypass the tunnel completely (`direct_fabric`, on by default). If an endpoint uses the router's own address, the watchdog looks for one matching WAN port forward to a source-zone host. The router's own traffic to classified fabric addresses and the IPv4 DNS servers selected for their names uses routes outside the tunnel. Addresses that cannot be classified get no destination exception. The Status page lists the hosts found.
- New connections from WAN get a connection mark, and marked replies use routes outside the tunnel. This covers port forwards and connections to services on the router. Previously, the `/1` routes of a full tunnel could send replies into the tunnel and break the connection. One WAN is supported; replies are not pinned to the incoming WAN.

### Changed

- A pending or saved allocation keeps its `bypass_table`, `bypass_priority` and new `reply_mark` values until a reboot or successful uninstall and reallocation. This keeps live rules and marked connections on their original settings. Exceptions use the next two tables and the six priorities before the bypass rule. `bypass_priority` must be from 7 to 32700.
- Early blocking rules are checked against the kernel on every pass: a missing rule is added again, and one that could not be removed is retried.
- "Additional watchdog settings" is renamed "Additional settings".

### Fixed

- The tunneler could leave `nameserver 198.18.0.2` in the router's resolver file after startup or interface events. That could make fabric DNS lookups use the OpenZiti resolver and wait for it during a failure. The tunneler now writes to `/var/run/ziti-edge-tunnel/resolv.conf`, and the watchdog excludes `198.18.0.0/16` when selecting upstream DNS servers for fabric names. The package does not remove lines written by earlier releases; they remain until the affected file is rewritten or the line is removed by hand.
- During bypass, the bypass table was emptied and refilled whenever the main table changed, so traffic could reach the tunnel's routes for a moment; without a WAN default route it fell through to them. The table is now updated without being emptied and ends in an unreachable default route.
- While the tunnel was starting, the cached service prefixes were replaced by the few routes already back, which lifted blocking for the other services. Pruning now waits for the configured number of healthy checks and for all active identities to be reported authenticated. It still uses the tunnel's routes in the main table, so a service route that was not installed can drop out of the cache.
- Routing settings are checked before use. Missing or malformed decimal values use defaults. When a new exception allocation is checked, out-of-range table or priority values, or an invalid `reply_mark`, turn exceptions off with a warning. Without an allocation, bypass uses defaults for an invalid table or priority.
- Routing table names from `/etc/iproute2/rt_tables` no longer confuse the watchdog's check of its own rules.
- Error messages from enrollment and upgrades are escaped with jshn, so quotes, backslashes and control characters no longer break the JSON sent to LuCI.
- LuCI takes the background-operation lock before staging work and checks its owner and age before reclaiming it. This improves normal admission, but reclaiming a stale lock can still admit two jobs.
- `install.sh` downloads the feed key into a private temporary file instead of a fixed path in `/tmp`.
- When group IDs 900 to 999 were all taken, the package added the `ziti` group with an unchecked ID. It now logs the problem and adds no group.
- Changes to the dnsmasq server list and to the firewall are now made in one `uci batch` each. The watchdog handles a normal stop between steps, but a batch is not a transaction: forced termination can still leave partial changes pending until the next commit.
- A quick command could stop its timeout timer before the timer had set a variable, logging "s: parameter not set". The variable is now set before the stop handler is installed.
- Failure to create a temporary file while preparing bypass routes now reports failure and removes any temporary file already created.
- Bypass records its table and priority before adding rules, so an interrupted activation can resume on the next pass. Cleanup removes only a recorded bypass.
- New bypass rules are added for an address family only when its table has the terminal unreachable route. The probe rule and table rule are checked separately, and a missing one is repaired.
- Exception policy rules are added or changed only after both exception tables have been built in that pass.
- If exception policy rules cannot be removed, their tables and allocation records are kept.
- Uninstall waits up to 15 seconds for the guard, fabric worker and tunneler to stop, then sends SIGKILL to leftovers. Early blocking rules are removed from their record; uninstall no longer deletes every rule at the two blocking priorities. The fallback sweep of the six exception priorities remains.
- The watchdog checks its stop flag before restarting the tunnel. A fabric worker that has not stopped after five seconds is killed.
- Enrollment output is written to a private temporary file instead of a predictable path in `/tmp`.

## 1.18.7-r24 - 2026-11-07

### Added

- With the watchdog and **Block services on failure** enabled, the watchdog installs routing rules to protect cached service prefixes before an unexpected tunnel process exit. Once installed, these rules prevent source-zone traffic from falling back to less specific routes before the watchdog notices the exit. There are two rules per source-zone device and cached non-default service prefix, plus a pair for `198.18.0.0/16`, at `bypass_priority + 1` and `bypass_priority + 2`. Equally specific or more specific routes in the main table still work. The router's own traffic is not affected.

### Changed

- The README explains why a full tunnel breaks port forwards to LAN servers and can disrupt a controller or OpenZiti router behind the same router.
- The watchdog section on the settings page is named "Watchdog" in both languages instead of "Resilience watchdog". The log level field keeps LuCI's own Russian name, and the package no longer carries its own translation for it.

### Fixed

- Probes bound to `ziti0` could pass even when tunnel routes were missing from the main table and client traffic used normal routes. Before starting connections, the watchdog now checks the longest matching IPv4 prefix for each resolved target. A target with only a default route outside the tunnel, or no matching route, fails the check with the new state "Tunnel routes missing" and schedules a restart after the configured pause. Targets with a more specific route outside the tunnel are skipped. If at least one target is skipped and none remain to probe, the traffic check passes, including for custom resources.
- In Russian, the update check showed "Feed:", "Signature:", "Installed:" and "Newest in feed:", and the "Check failed:" and "Upgrade failed:" prefixes, in English. LuCI drops the spaces around a string before it looks up the translation, so strings that began or ended with a space were never found. The spaces are now outside the translated strings.

## 1.18.7-r23 - 2026-11-07

The package preserves the router's DNS server settings and no longer edits `/etc/hosts`.

Upgrading does not revert changes made by earlier releases. Before upgrading from r22, run `apk del luci-app-ziti ziti-edge-tunnel`. The r22 removal script restores `noresolv`, removes the DNS servers it added, and removes its block from `/etc/hosts`. Identities and settings are preserved.

### Added

- `source_zones` ("Source zones") selects the firewall zones allowed to forward traffic to the tunnel. The default is `lan`; guest networks in separate zones can also be selected. The watchdog manages forwardings named `ziti_fwd_<zone>` for existing zones, removes managed forwardings for deselected zones, and preserves user-created forwardings.
- With **Block services on failure** enabled, an unexpected tunnel process exit keeps services blocked until procd restarts the tunnel and health checks pass. Service subnets are cached in `/etc/ziti/service-prefixes`, alongside cached service names, because the process exit removes the tunnel's routes. Previously, service traffic used normal routes until the restart. Selecting Stop removes the blocking. The status page now reports the process exit and pending procd restart.
- Enroll, update checks, and upgrades run in the background while LuCI polls for the result. LuCI's 20-second request timeout previously caused slow upgrades to appear to fail while they continued, allowing another click to start a second operation. Further operations are now rejected while one is running.
- The watchdog writes DNS forwarding rules for controller and router names to `ziti-fabric.conf` in dnsmasq's configuration directory, using the router's existing DNS configuration. This prevents broad service intercepts, such as `*.org`, from resolving OpenZiti endpoints to tunnel addresses and routing the tunnel's own connections through itself. A test with a domain-wide service intercept reproduced this routing loop. Existing domain rules, such as `/example.org/192.168.1.53`, determine the upstream servers used. The watchdog updates the file and restarts dnsmasq only when the rules change.

### Changed

- DNS queries for names outside service intercepts now use the router's configured DNS servers, including those supplied by the provider, set on the WAN interface, or listed under Forwards. Previously, the package enabled `noresolv` and added `1.1.1.1` and `8.8.8.8`, bypassing the provider's servers. The OpenZiti resolver now refuses queries outside service intercepts so dnsmasq can try the configured servers.
- `198.18.0.2` goes to the top of the dnsmasq server list while the tunnel is healthy. Your own entries keep their order and no longer come before OpenZiti.
- The watchdog checks every 5 seconds instead of 10, with a startup delay of 15 seconds instead of 20. The first restart attempt for a disconnected or unresponsive tunnel is scheduled after 30 seconds instead of 60; subsequent delays are 120, 600, and 1800 seconds. Internet and DNS check timeouts are reduced to 3 seconds from 4 and 5 seconds respectively; measured responses took well under a second. The connection timeout remains 12 seconds because OpenZiti reports failed connections after about 10 seconds. The tunnel status timeout remains 4 seconds; a failed request or timeout enables bypass immediately.
- Probe connection attempts now run in parallel. A successful connection ends the check; otherwise, matching failure messages from OpenZiti can satisfy an automatic check. In a test with OpenZiti connectivity cut, bypass began after 39 seconds instead of 84 seconds. A normal check now starts up to three connections rather than usually one.
- Update checks consider only versions from the project feed. If another repository has a newer version than the project feed, it is shown but no upgrade is offered, because apk would select that version instead.
- Tunnel status and DNS requests return as soon as they finish, removing a one-second wait per request. A healthy check now takes a fraction of a second instead of about 3 seconds. A service that accepts a TCP connection but sends no data no longer holds the probe open for the full 12-second timeout.
- The watchdog's log messages use plain terms that are easy to search: "bypass on", "bypass off", "Ziti DNS added to dnsmasq".
- The README updates only these packages instead of running `apk upgrade`, which upgrades every package on the router.
- On the settings page, "Internet and exit" is renamed to "Internet check", and the DNS section is removed. Settings apply without restarting the tunnel.

### Fixed

- Enroll left the token file in `/etc/ziti/.jwt-stage` after each attempt because the exit cleanup referenced a function-local variable that was no longer set. Tokens are now staged in `/var/run/ziti-jwt` in RAM, keeping any file left by a terminated rpcd call off flash and out of persistent backups.
- When traffic went around the tunnel or came back, the status showed the old state for a few seconds while dnsmasq restarted. The watchdog now writes the state first.
- With **Block services on failure** enabled, blocking routes also rejected the watchdog's own probes. A tunnel with only IP-based services could therefore remain in bypass after recovery. Probes now skip the bypass table.
- During bypass, the watchdog flushed and rebuilt the bypass table on every check, briefly allowing traffic to use the tunnel's routes. The table is now rebuilt only when the source routes, cached service prefixes, or blocking setting change.
- If `strictorder` was turned off after installation, the watchdog restarted dnsmasq on every check without turning it back on. It now sets it again.
- DNS server selection for controller and router names now respects more specific forwarding rules that use `#` or specify no server, matches `*.example.org`, and compares names without regard to case.
- Bypass detection now checks both rule priority and routing table for IPv4 and IPv6. Previously, an unrelated rule at the same priority could be mistaken for bypass, and an IPv6 bypass rule left without its IPv4 counterpart was not removed.
- Enroll ignored the tunneler's exit code, and two enrollments in the same second got the same file name.
- Update checks now select the newest available version instead of the first version listed by `apk`, which could be older than the installed version.
- "Override internet check addresses" accepted IPv6 addresses, which the check cannot use. It now takes IPv4 only.
- An identity name with a control character broke the identity list.
- Two backend error messages are now translated in the Russian interface.

### Removed

- Controller address entries in `/etc/hosts` and the `refresh-hosts` command. The command queried dnsmasq, which returned the same cached addresses, preventing discovery of a controller whose address changed while the router was off. The tunneler resolves controller and router names when connecting.
- `dns_upstream` ("Override upstream DNS server") and `dns_fallback_servers` ("Override fallback DNS servers"). These selected DNS servers for names outside service intercepts while the tunnel was healthy or unavailable. The router's DNS configuration now controls both cases.
- The exit address check: `verify_expect_ip`, `verify_url` and `verify_timeout`. It queried one address through one service from the router and depended on a third-party public IP service. Custom targets under "Check specific resources" can check exit connectivity. Bypass did not address cases where the exit worked but had an unexpected public IP address.
- Upgrade-time cleanup of settings, DNS changes, and the `/etc/hosts` block left by earlier releases. The package no longer migrates these changes; remove the older release before installing this one.
- An empty translation template that pointed to a script that does not exist.

## 1.18.7-r22 - 2026-11-07

### Added

- The README now says that the host in `verify_url` must be part of a service of your identity. The exit address check connects through the tunnel, so any other host makes the check fail, and traffic then goes around the tunnel.
- The README also warns that the router sends that host into the tunnel for every device on your network, not only for the check. A dynamic DNS client that uses the same host to find your public address would get the exit address instead, and might publish it. Do not pick a host that anything on your network relies on.
- This changelog.

### Changed

- A token that has expired, was already used, or was revoked now gives one `Enroll` error that tells you to create a new token on the controller. The controller often reports an expired token as invalid, so the three cases cannot be told apart.
- `Enroll` errors now start with "Enrollment failed". They used to start with "connection error" in Russian, which was misleading, because a bad token has nothing to do with the connection.
- English and Russian texts are reworded across the interface to read like OpenWrt's own LuCI, and to mean the same in both languages. For example, "Select a JWT file." replaces "Please select a JWT file.", and "restart pauses" became "restart delays".

## 1.18.7-r21 - 2026-11-02

A small text fix. The build also passed the full release test chain and was installed on a router.

### Fixed

- On the Russian settings page, the heading of the restart group read "Перезапустить", which is a command. The heading and the `Restart` button on the Status page shared one string. The heading is now `Restarts` in English and "Перезапуск" in Russian, and the button keeps its own text.

## 1.18.7-r20 - 2026-11-02

### Added

- `Enroll` errors name the cause instead of showing the tunneler's raw line, such as `JWT not accepted by controller(-3)`. You now see a message for an unusable token, a file that is not a token, or a controller that cannot be reached. Any other failure shows the last line of the tunneler's output.
- The groups on the settings page have headings in the colour of the LuCI theme, with a line under them: Checks, Timeouts, Restart, Internet and exit, Bypass. A flat list of about twenty settings was hard to scan.

### Changed

- The watchdog checks a subnet through its first address, such as `128.0.0.1` for `128.0.0.0/1`, so all service addresses count the same. A random address would not do: a connection to a random host every ten seconds looks like a port scan from your exit address. A failed connection to the first address still proves the fabric works, because the fabric reports the failure.
- `watchdog_public_probes` is renamed `watchdog_wan_probes`. It now only checks the internet connection, which tells a lost internet connection from a fabric failure.
- `watchdog_timeout` cannot be set below 11 seconds, because the fabric reports a failed connection after about 10 seconds. The default stays 12.

### Removed

- `watchdog_narrow_prefix`. It decided which subnets counted as "wide" and were checked through public addresses. The split is not needed now that every address is treated the same.

## 1.18.7-r19 - 2026-11-02

Fixes found by running r18 on a router.

### Fixed

- A service without terminators passed the first check and then failed the next ones, so traffic went around the tunnel although the fabric was answering. The tunnel logs the same "no terminators" reason word for word, and the watchdog took the repeat for an old message. It now compares the whole log line, including its time.
- With the exit address check on, the check failed while traffic was going around the tunnel, because it could not look up the name of its service. It now asks the Ziti resolver directly.
- Setting values lost letters, for example in `verify_url`, so the exit address check used a broken address. BusyBox `tr -d '[:space:]'` does not know the class and deleted the letters `s`, `p`, `a`, `c` and `e`. The call is gone.

## 1.18.7-r18 - 2026-11-02

### Added

- Each check picks random addresses from all your services, a new choice every time, instead of taking the first three the tunnel lists. `watchdog_probe_count` sets how many (default 3). The first three could all belong to one dead service, which would send all traffic around the tunnel.
- The watchdog keeps the list of addresses between checks and rebuilds it only when the services, the tunnel's routes or the settings change. Reading a large list is slow: with 500 addresses and 100 names it takes about 17 seconds once, and a check then takes about 0.07 seconds.
- Two settings decide how subnets wider than a limit are checked: `watchdog_narrow_prefix` (default 24) and `watchdog_public_probes`. A subnet with a shorter prefix counts as wide, and the watchdog checks the public addresses that fall inside it instead.
- `/usr/libexec/ziti-boot-guard probes` shows how many addresses the watchdog knows and which ones the next check would pick.
- Settings for the restart delays (`watchdog_restart_delays`), the timeouts of the tunnel's answer, the internet check and DNS, the exit address service (`verify_url`, `verify_timeout`), and the bypass table and rule priority (`bypass_table`, `bypass_priority`). A bypass that is already running keeps its old table and priority, so a changed setting cannot strand its routing rule.
- The settings page folds the watchdog parameters into the list "Additional watchdog settings". The list opens by itself while any of its settings is changed, so a change is never hidden. Every field has a format hint.
- The README describes how the watchdog decides, with a flowchart and a diagram of how the parts fit together. It also lists every setting, explains why the DNS range is overridden, and lists what the package adds, changes and leaves alone on the router.

### Changed

- A connection that the target refuses, or a service that has no terminators, now counts as an answer from the fabric. A dead service alone no longer sends traffic around the tunnel. The fabric did carry the request, and the watchdog checks the fabric, not each service. The cost is that traffic of a dead service fails until the service returns.
- `watchdog_probes` ("Check specific resources") now lists resources that must really answer. When it is set, the watchdog checks only these addresses, and an answer of "refused" or "no terminators" does not count. Use it for a resource that must work, such as the exit of a full tunnel.

### Fixed

- An upgrade of the package wiped a changed `watchdog_timeout`, because the cleanup meant for old releases ran on every upgrade. It now runs only on a configuration that still has `tunnel_mode`.
- The block of controller addresses stayed in `/etc/hosts` after `apk del`. The package now removes it, and creates it again on installation.

## 1.18.7-r17 - 2026-11-02

### Fixed

- On the Status page, the `Start`, `Stop` and `Restart` buttons showed as the text `[object HTMLButtonElement]`. LuCI turns a list inside a list into text, so the page now builds a flat list.
- After `Stop` or `Restart`, the Status page still showed the old state, such as "Stopped" with "Working". A check that was already running overwrote the state file. The page now works out the state when it reads it: a manual stop and the startup delay come first.

## 1.18.7-r16 - 2026-11-02

A test build made while the full release test chain ran. It has one fix.

### Fixed

- After the tunnel process died on its own, the Status page showed "Starting" for as long as the tunnel stayed down. It now shows "Starting" only during the startup delay, and "Stopped" after that.

## 1.18.7-r15 - 2026-11-02

A test build made after the first live tests of the new watchdog.

### Changed

- When the package is upgraded from an older release, it removes the defaults that release had written to `/etc/config/ziti`, such as a short `watchdog_timeout`. The old timeout was too short for the new check, which waits for the fabric to answer.

### Fixed

- When the tunnel lost its connection to the controller, the Status page said "No services available", and the watchdog did not restart the tunnel. A tunnel that is not logged in lists no services, and the watchdog checked for services first. It now checks the connection first and reports "No connection", and the tunnel restarts after a pause. "No services" is left for a tunnel that is connected but has no services, or has every identity turned off.

## 1.18.7-r14 - 2026-11-02

A redesign of the watchdog, the modes and the settings page. The goal is reliable remote access to routers without open ports, whatever the provider or the IP address does. The old watchdog stopped the tunnel on a failure and never started it again, and that also cut remote access to the router.

### Added

- A new watchdog, started by the `ziti-guard` service and run by `/usr/libexec/ziti-boot-guard`. It checks the OpenZiti fabric by opening TCP connections to service addresses through the tunnel. It also tells a lost internet connection from a fabric failure, so it does not restart the tunnel when the internet is down.
- While the tunnel is broken, it keeps running and keeps trying to reconnect, and traffic goes around it. The watchdog keeps a copy of the main routing table without the routes of `ziti0`, and switches to it with one routing rule. A route that the tunnel adds later stays out of the way. When the connection returns, the watchdog removes the rule.
- An optional setting, `block_on_failure` ("Block services on failure"), blocks the addresses and names of the services instead of letting them go directly. It is off by default.
- The Status page shows why the tunnel is in its state: working, starting, stopped, not checked because the watchdog is off, no identities enrolled, no services available, no internet connection, no connection to the controller or the OpenZiti routers, connected but services do not respond, and the tunnel does not respond.
- The watchdog restarts the tunnel only when it does not respond, or has no connection to the controller while the internet works. The pauses grow: 1 minute, then 5, 15, and 30 minutes from then on. A tunnel that you stopped yourself stays stopped. After a reboot, the autostart button decides.
- dnsmasq asks OpenZiti first and falls back to other servers while the tunnel is broken. The package sets `noresolv` and `strictorder` to make the order strict, and restores your values on `apk del`. The OpenZiti resolver is listed only while the tunnel is healthy, because `strictorder` waits for a server that stays silent.
- An optional check that traffic leaves from the expected public address (`verify_expect_ip`).
- The controller's addresses are kept in `/etc/hosts`, so the tunnel reaches the controller without asking its own resolver, even while DNS is broken or the controller's name falls under a service.
- The firewall zone `ziti` and the forwarding from `lan` to `ziti` are created on installation. Forwarding from `lan` to `wan` and flow offload stay as they are. The removed `openwrt-ziti-gateway` package did this job, and it also turned offload off.
- Each identity has an `Enabled` or `Disabled` button in the table on the Identities page. The choice survives a reboot. The status of an identity is real: it is "Active" only when the identity is signed in and connected to a router, and otherwise "No connection", "Tunnel stopped" or "Disabled".
- Each setting with a default has an "Override" checkbox. The hint shows the default value, and the field appears when you tick the box. This replaces the `Show advanced settings` checkboxes. The default is now always visible, and a field appears only when you override it.

### Changed

- One tunnel serves all identities, and the services of the identities decide what enters the tunnel. The `full` and `split` modes did not decide that: they only chose an identity and removed forwarding from `lan` to `wan`. A failure is now handled the same way in every case.
- Service names get addresses from the fixed range `198.18.0.0/16`. dnsmasq rebind protection drops the default range `100.64.0.0/10`, so service names stayed unresolved for the devices behind the router unless you turned the protection off. Answers from `198.18.0.0/16` pass it.
- The settings apply without restarting the tunnel, except `dns_upstream`. Turning an identity on or off and removing one need no restart either. `Enroll` still restarts the tunnel, because the tunneler's `add` command does not work.
- `Start at boot` is a button in the style of OpenWrt: green "Enabled" or red "Disabled". It only decides whether the tunnel starts at boot. `Start` works whether or not it is enabled, which the old `Enabled` setting prevented. The old setting `enabled` is gone.
- The log levels read `Error`, `Warning`, `Info`, `Debug`, `Verbose` and `Trace`, not in capital letters. The values in `/etc/config/ziti` are the same as before.
- The Russian texts follow the wording of OpenWrt's own LuCI translation. `OpenZiti` is used in headings and the menu, and `Ziti` in running text.
- An upgrade from an older release cleans up after it. It removes the retired settings, restores the dnsmasq values the older DNS mode had saved, and turns identities back on that the old modes had switched off by renaming their files.

### Removed

- The `Tunnel Mode` page, the `full` and `split` modes, and the settings `tunnel_mode`, `full_identity` and `split_identity`.
- The `Send all DNS through Ziti first` setting (`dns_failover`): DNS always goes through OpenZiti first now.
- The Ziti resolver address setting and the list of Ziti domains. The address range is fixed, and the list is not needed when all DNS goes through OpenZiti.
- The cache of identity names: the tunnel's own configuration has them.

## 1.18.7-r13 - 2026-11-02

Never finished. The build was stopped before it completed, and its changes first shipped in r14.

## 1.18.7-r12 - 2026-11-02

### Changed

- About 40 Russian texts are rewritten in plain language, because the first translation was too literal. For example, the hint for the log level now begins "Уровень логирования ziti-edge-tunnel". Hints for checkboxes read "Когда включено… Когда выключено…". Hints for empty fields read "Если поле пустое: …". Several field names are reworded.

## 1.18.7-r11 - 2026-11-02

### Changed

- `Enroll`, `Resilience watchdog` and `watchdog` stay in English in the Russian interface, as names, not words to translate. The Russian word "сторож" is replaced by `watchdog` in related texts, so the term is the same everywhere.

## 1.18.7-r10 - 2026-11-02

### Added

- A Russian translation inside `luci-app-ziti`, with all 117 strings of the interface: the menu, hints and errors. LuCI shows it when the interface language is Russian. The build compiles it with `po2lmo`, which it takes from the LuCI sources pinned in the SDK, without building LuCI itself. The rootfs test checks that the translation is installed. It is part of the package, not a separate `luci-i18n-*` package, because one language of 13 KB does not justify a second package.

### Changed

- The `Enroll` button on the Identities page sits next to the file chooser. The extra text under the chooser is gone.

## 1.18.7-r9 - 2026-11-01

### Changed

- `Enroll` needs only the `.jwt` file. The name of the identity comes from the controller, as in the regular Ziti clients. The token does not contain it, so the tunnel reports it after it loads the identity. The file is saved as `identity-<time>.json`, and the name is cached, so it shows even while the tunnel is stopped.
- The Status page shows the service state, the version, an `Enabled` checkbox and the control buttons. `Start` and `Restart` do nothing while the box is unticked. The change applies at once, without `Save & Apply`.
- The Identities page lists name, controller and status, with a remove button. Below it are the file chooser and the `Enroll` button.
- The Tunnel Mode page no longer has the "Loaded identity" row. The drop-down lists show the names from the controller.

### Removed

- The `Enabled` setting on the settings page. It moved to the Status page.
- The "Guard state" row and its state file. Nothing read them any more.

### Fixed

- After `Enroll`, the page showed the name of the file until the next refresh, because the controller's name arrives a moment later. The page now waits up to 10 seconds for it.

## 1.18.7-r8 - 2026-11-01

A test build between r7 and r9. Its changes are listed under r9.

## 1.18.7-r7 - 2026-11-01

### Changed

- Rarely used settings are hidden behind `Show advanced settings`. The checkbox stores nothing, and hidden values are kept when you save.
- Every field says what happens when it is empty, and lists the default value.
- Adding or removing an identity restarts the tunnel, so the change applies at once.
- The documentation link points to this project's README.
- The headings and blocks on the four pages look the same.

### Removed

- The `verify` command and the settings `max_boot_failures`, `verify_tries` and `verify_interval`. Nothing ever ran the `verify` command, so the failure counter never turned the service off, and the settings had no effect.
- Dead leftovers: the build stamp on the pages, empty stubs and extra entries in the ACL, a `luci.mk` branch in the `Makefile`, and two outdated package READMEs that still described `opkg` and version 1.15.1.

### Fixed

- Log level `VERBOSE` worked as `INFO`.
- The check interval, the failure count and the timeout accepted 0. That gave a loop with no pause, or a check with no timeout. The minimum is now 1.
- The version was shown as `v1.18.7.v1.18.7`.
- Removing an identity showed no errors, left its `.disabled` file, and kept the tunnel on the old identity. It now cleans up and restarts the tunnel, and also clears the mode choice that pointed at the identity.
- Several hints promised things that did not happen. The probe targets field said `host:port` but accepts no port. The `Startup grace` pause happens only when the watchdog starts, not on every tunnel restart. The `Tunnel Mode` hint spoke of a highlighted button, but the active button is grey. The hints now match the code.

## 1.18.7-r6 - 2026-11-01

### Added

- A DNS setting, `Send all DNS through Ziti first` (`dns_failover`), off by default. While the tunnel is healthy, dnsmasq asks OpenZiti first, so service names work without a list of Ziti domains. When the tunnel stops, the watchdog takes OpenZiti out of the list, and names resolve through the fallback servers `1.1.1.1` and `8.8.8.8` within 12 seconds (32 seconds if the tunnel hangs). The mode turns off dnsmasq rebind protection for the whole router, because that protection drops the `100.64.x.x` addresses of the tunnel. The hint and the README say so.
- The settings page shows default values that were hidden in the code: probe addresses, intervals and the Ziti DNS address.

### Changed

- `llhttp`, `stc`, `luci-app-ziti` and `ziti-edge-tunnel` live in `packages/`, derived from ziti-openwrt `f54a5d76`, instead of being cloned and patched at build time. The UI and watchdog patch had grown to 490 lines, and every new change had to sit on top of it. Now one repository holds the code, and `git diff` shows every change. Fixes from upstream no longer arrive by themselves.
- `ZET DNS upstream` defaults to `1.1.1.1`, so the fallback works after installation without further setup. The value `none` makes the tunnel refuse names it does not know.
- One enable checkbox instead of two: `Start at boot` is gone, and `Enabled` stays. The two did almost the same, and it was unclear which one won.

### Removed

- `ZITI_OPENWRT_REV` and the ziti-openwrt patches. Only the patch for libuv older than 1.50 stays, because it applies to code that the build downloads.
- The `autostart` field from the status of the service.

## 1.18.7-r5 - 2026-11-01

The first release.

### Added

- A signed apk feed on GitHub Pages with `ziti-edge-tunnel` 1.18.7 and `luci-app-ziti` for OpenWrt 25.12.0 to 25.12.6, built for `aarch64_cortex-a53` (`mediatek/filogic`). `llhttp9` comes along as a dependency.
- The packages are built from ziti-openwrt `f54a5d76` with three patches: a guard for libuv older than 1.50, because OpenWrt 25.12 ships 1.48; a `curl` dependency, because the boot guard uses it and otherwise counts a healthy full tunnel as dead; and an update check in the web interface that uses `apk` instead of `opkg`. The OpenZiti C SDK, which the build downloads, gets a patch for the same libuv problem.
- Every OpenWrt release is built, signed and tested before publishing. The tests install the packages in an OpenWrt container and check that `apk` refuses a wrong key and a tampered package. GitHub Actions runs the build, the signing and the tests.
- `install.sh` adds the feed key, after it checks its SHA-256, and the feed list, then installs `ziti-edge-tunnel`. You can name other packages as arguments.
- The web interface under Services > OpenZiti, with the pages Status, Identities, Tunnel Mode and Settings.

### Removed

- The `openwrt-ziti-gateway` package, which was in the first commit of this release. `ziti-edge-tunnel` does its job from r14.
