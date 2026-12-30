# openwrt-ziti-stack

Signed [OpenZiti](https://openziti.io) packages for OpenWrt 25.12. Install with `apk add`.

The upstream [ziti-openwrt](https://github.com/openziti/ziti-openwrt) project publishes `opkg` packages for OpenWrt 23.05. This repository builds the same software for the `apk` package manager used since OpenWrt 25.12.

## Why this project exists

OpenWrt 25.12 replaced `opkg` with `apk`. Using the upstream OpenZiti packages on this release requires rebuilding them with the OpenWrt SDK and applying compatibility fixes for each release.

This project:

- builds packages for the listed 25.12.x releases and publishes a signed feed for installation and updates with `apk`;
- fixes what stops the upstream packages from working on a clean 25.12 system: the libuv version, the missing `curl` dependency, and the `opkg` calls in the web interface;
- tests package installation, signature checks, detection of modified packages, and every patch in the built binary in containers before publishing (see [Tests](#tests)).

## What OpenZiti does on a router

[OpenZiti](https://openziti.io) is a zero-trust overlay network. It grants access to individual services using cryptographic identities and policies defined on your controller. The tunneler makes outbound connections, so the router needs no open inbound ports or public IP address.

Running the tunneler on a router gives you:

- **Access for devices that cannot run a tunneler.** Printers, TVs, phones, and guest devices behind the router can reach Ziti services without installing OpenZiti software.
- **LAN IPv4 traffic through a remote exit.** A travel router can send TCP and UDP traffic through an exit at home, so clients use the exit's public address.
- **An exit or entry point into a network.** The router can publish services from its own LAN to the overlay, again without opening ports.

OpenZiti carries TCP and UDP, not ICMP, so `ping` does not work through the tunnel. The tunneler runs in user space, so expect lower throughput than a kernel VPN.

## Packages

| Package | Purpose | When to install |
|---|---|---|
| `ziti-edge-tunnel` | The tunneler, its watchdog, and the firewall zone | Always |
| `llhttp9` | HTTP parser library | Pulled in automatically |
| `luci-app-ziti` | Web interface under Services > OpenZiti | Optional |

The device's role depends on service configurations and policies on your Ziti controller:

- **Exit point:** an identity with a Bind policy.
- **LAN gateway:** an identity with a Dial policy.
- **Both:** one identity with both policies, or two identities.

## Supported systems

Only official OpenWrt firmware is supported. Vendor firmware has different kernels, libraries, and package managers.

| Architecture | OpenWrt | Built | Installed in a container |
|---|---|---|---|
| `aarch64_cortex-a53` | every 25.12.x listed in `RELEASES` of [`versions.env`](versions.env) | Yes | Yes, in an `aarch64_generic` image |

Use the latest supported 25.12.x release for security fixes. Packages for older releases remain available for existing installations.

Container tests install packages without running installation scripts. They do not test a live tunnel, procd, ubus, or router networking.

### Router compatibility

These routers have official OpenWrt 25.12.6 images for `mediatek/filogic`, the build target used by this project. Check [the OpenWrt firmware selector](https://firmware-selector.openwrt.org/) for other models. Hardware specifications come from secondary sources and may vary by revision; check your device.

| Router | SoC | RAM | Tested on a live router |
|---|---|---|---|
| Cudy WR3000P v1 | MT7981B | 512 MB | Yes, OpenWrt 25.12.6 |
| Cudy WR3000P v1 (OpenWrt U-Boot layout) | MT7981B | 512 MB | Yes, same hardware as the WR3000P v1 |
| Cudy TR3000 v1 | MT7981B | 512 MB | Not yet; same SoC and RAM as the WR3000P |
| GL.iNet GL-MT3000 | MT7981B | 512 MB | Not yet; same SoC and RAM as the WR3000P |
| OpenWrt One | MT7981B | 1 GB | Not yet |
| Cudy WR3000E v1 | MT7981B | 256 MB | Not yet |
| Cudy WR3000H v1 | MT7981B | 256 MB | Not yet |
| ASUS TUF-AX4200 | MT7986 | 512 MB | Not yet |
| ASUS RT-AX59U | MT7986 | 512 MB | Not yet |
| Banana Pi BPI-R3 | MT7986 | 2 GB | Not yet |
| Banana Pi BPI-R4 | MT7988 | 4 GB | Not yet |

GL.iNet's own firmware is not supported, even on these models: use official OpenWrt. Other targets with the `aarch64_cortex-a53` architecture may work but have not been tried. A matching architecture does not prove that a specific device works, because kernel modules and hardware offload differ between targets.

## Install

The official OpenWrt repositories must stay enabled, because they supply the dependencies. `ziti-edge-tunnel` and its dependencies take about 9 MB of unpacked disk space, so check the free space on your router first.

With [`install.sh`](install.sh):

```sh
uclient-fetch -q -O - https://raw.githubusercontent.com/pipzic/openwrt-ziti-stack/master/install.sh | sh
```

If `curl` is installed, you can use it instead (OpenWrt does not include it by default):

```sh
curl -fsSL https://raw.githubusercontent.com/pipzic/openwrt-ziti-stack/master/install.sh | sh
```

This installs `ziti-edge-tunnel`. To choose the packages, pass them as arguments:

```sh
uclient-fetch -q -O - https://raw.githubusercontent.com/pipzic/openwrt-ziti-stack/master/install.sh | sh -s -- ziti-edge-tunnel luci-app-ziti
```

To review the script before running it, download it and read it before passing it to `sh`.

Or paste the same steps over SSH:

```sh
(
  set -e
  . /etc/openwrt_release
  ARCH=$(head -n 1 /etc/apk/arch)
  FEED=https://pipzic.github.io/openwrt-ziti-stack
  REPO="$FEED/$DISTRIB_RELEASE/$ARCH/packages.adb"
  uclient-fetch -q -O /dev/null "$REPO"          # stops here on an unsupported release or architecture
  umask 077
  TMP_KEY=$(mktemp /tmp/ziti-key.XXXXXX)
  trap 'rm -f "$TMP_KEY"' EXIT INT TERM
  uclient-fetch -q -O "$TMP_KEY" "$FEED/openwrt-ziti-stack.pem"
  echo "a479efa32458cbd16fba98ed2b0dc2d921329312490729739a04f6531d56ceae  $TMP_KEY" | sha256sum -c -
  umask 022
  mkdir -p /etc/apk/keys /etc/apk/repositories.d
  mv "$TMP_KEY" /etc/apk/keys/openwrt-ziti-stack.pem
  chmod 0644 /etc/apk/keys/openwrt-ziti-stack.pem
  echo "$REPO" > /etc/apk/repositories.d/openwrt-ziti-stack.list
  apk update
  apk add ziti-edge-tunnel                       # optional: luci-app-ziti
)
```

## Enroll an identity

Create an identity on your Ziti controller and download its enrollment token (a `.jwt` file).

Use Services > OpenZiti > Identities in the web interface (requires `luci-app-ziti`), or copy the token to `/tmp/device.jwt` on the router and run:

```sh
ziti-edge-tunnel enroll --jwt /tmp/device.jwt --identity /etc/ziti/identities/device.json
chmod 600 /etc/ziti/identities/device.json
rm /tmp/device.jwt
/etc/init.d/ziti-edge-tunnel restart
```

LuCI background jobs use the action name as their ID, so two browsers running the same action at the same time can read each other's result.

## How it behaves

The tunneler loads one identity, the one chosen for the router (see [Which identity the router uses](#which-identity-the-router-uses)). Its service intercept configurations determine which traffic enters the tunnel. Under Services > OpenZiti > Identities you can turn that identity off and on.

A service that should carry all IPv4 traffic must intercept `0.0.0.0/1` and `128.0.0.0/1`. An intercept of `0.0.0.0/0` does not work on a router: the tunneler cannot add a second default route.

**A full tunnel and port forwards.** With `0.0.0.0/1` and `128.0.0.0/1` in the tunnel, replies to connections from WAN can follow the tunnel. The package routes marked replies outside the tunnel. By default, Ziti controllers and routers found in the source zones also bypass the tunnel. See [Exceptions](#exceptions) for the limits.

**On tunnel failure,** the watchdog enables bypass while leaving the tunnel running so it can reconnect. Routing through the tunnel resumes after the configured number of successful checks. The watchdog restarts the tunnel if it stops responding, remains disconnected despite working internet access, or a check finds missing tunnel routes. It does not start a tunnel you stopped manually. After a reboot, the autostart setting determines whether the tunnel starts.

During bypass, traffic follows the router's normal routes and uses its normal public address. With the bypass rules installed, traffic that matches no route outside the tunnel is rejected rather than sent into it. To block traffic to service addresses and names instead, enable **Block services on failure** in the settings. Blocking also applies if the tunnel process exits unexpectedly, until procd restarts it and the checks pass. Selecting **Stop** removes the blocking.

The tunnel's routes disappear when its process exits. The watchdog notices on a later check; checks and other work can make this take longer than one interval. With the watchdog and blocking enabled, once service prefixes have been cached, the watchdog installs two rules for each source-zone device and cached non-default service prefix. It also adds a pair for `198.18.0.0/16`. These rules remain while the tunnel is started and has not been stopped. The first rule uses the main table only if its matching route is at least as specific as the protected prefix. The second rejects traffic that did not find such a route. Once installed, the rules prevent traffic from falling back to a less specific route when the tunnel exits. Equally specific or more specific routes outside the tunnel still work. These early rules do not touch the router's own traffic. Once the bypass is on, it is different: the bypass table rejects the cached service prefixes, and the router's own traffic to those addresses is rejected too. Only service addresses that are public IP addresses can matter, and the tunnel is down anyway; the router's other Internet traffic is not affected.

**Limits of Block services on failure.** The early rules are installed by the watchdog, which starts together with the tunnel service. Right after a reboot there is therefore a short time, before the watchdog's first pass, when nothing is blocked. The blocking knows only the services from the last working connection: the service addresses and names are cached while the tunnel works. A service added since then, or a router that never had a working connection, is not blocked.

Cached service prefixes are pruned from the tunnel's routes in the main table once the tunnel is healthy and all active identities are reported authenticated; a service route the tunneler failed to install can drop out of the cache.

**By default, the watchdog checks the OpenZiti network rather than service availability.** Each check randomly selects up to the configured number of addresses from enabled identities' services. It resolves any selected hostnames and starts TCP connection attempts through the tunnel in parallel. A successful connection ends the check and cancels the remaining attempts. If no connection succeeds, certain failure messages in the tunneler log also count as a response from OpenZiti:

| Connection result | Automatic check | Custom resources |
|---|---|---|
| Connected | Passes | Passes |
| Target refused the connection, no service terminators, or a route-creation error reported for a dial | Passes if a new matching failure appears in the tunneler log | Does not count |
| No answer | Does not count | Does not count |

An unavailable service can therefore leave the tunnel marked healthy while connections to that service fail. This also applies to an exit service carrying all intercepted traffic. To require a successful TCP connection, list resources under **Check specific resources**. Each check samples only that list, up to the configured address count, and fails if none of the selected resources accepts a connection.

Each unique address-and-port pair has the same chance of selection. Hostnames are resolved when selected. For an IPv4 subnet, the probe uses the listed address plus one where possible, such as `128.0.0.1` for `128.0.0.0/1`; `/31` and `/32` addresses are used unchanged. Wildcard names, IPv6 addresses, and UDP-only services are excluded from automatic probes. Automatic probes and service names come only from services the router dials; services it only hosts are not intercepted on it. If no probe targets are available, the watchdog relies on authentication and router connection status. A router that only hosts services is therefore healthy while its identities are authenticated and connected.

The TCP probes are bound to `ziti0`, so they can reach the tunnel even when its route is missing from the main table. Before starting the connections, the watchdog checks the longest matching IPv4 prefix in the main table for each resolved target. If any target has only a default route outside the tunnel, or no matching route, the check returns "Tunnel routes missing". The watchdog schedules a restart after the configured pause to reload the routes. Targets with a more specific route outside the tunnel, such as a LAN subnet, are skipped. If at least one target is skipped and none remain to probe, the traffic check passes, including for custom resources. This examines the main table only; it does not evaluate other policy routing rules.

To see what it would check, run `/usr/libexec/ziti-boot-guard probes`.

```mermaid
flowchart TD
    A[Every check interval] --> B{Tunnel process running?}
    B -->|No| X{Exited without Stop, blocking on?}
    X -->|No| S[Stopped: no bypass, Ziti DNS unlisted]
    X -->|Yes| CR[Exited: bypass with blocking until the tunnel is back]
    B -->|Yes| C{Watchdog on?}
    C -->|No| U[Not checked]
    C -->|Yes| D{Startup delay over?}
    D -->|No| ST[Starting]
    D -->|Yes| E{Tunnel answers?}
    E -->|No| H[Frozen: bypass at once, restart after a pause]
    E -->|Yes| F{Identity on, authenticated, connected to a router?}
    F -->|No identity on| NS[No services]
    F -->|Not connected| W{Internet works outside the tunnel?}
    W -->|Yes| NC[No connection: restart after a pause]
    W -->|No| NI[No internet: no restart]
    F -->|Yes| G{Any services?}
    G -->|No| NS
    G -->|Yes| I[Pick random addresses, or the ones set by hand]
    I --> RT{Any resolved target has only a default route outside the tunnel, or no route in main?}
    RT -->|Yes| NR[No routes: failed check, restart after a pause]
    RT -->|No: skip targets routed elsewhere| J{Check passed using the criteria above?}
    J -->|No| W2{Internet works outside the tunnel?}
    W2 -->|Yes| ND[No data]
    W2 -->|No| NI
    J -->|Yes| OK[Healthy]
    NS --> BAD[Failed check]
    NC --> BAD
    NI --> BAD
    ND --> BAD
    NR --> BAD
    BAD --> L{Enough failed checks in a row?}
    L -->|Yes| BY[Bypass on, Ziti DNS unlisted]
    OK --> M{Enough good checks in a row?}
    M -->|Yes| BACK[Bypass off, Ziti DNS listed]
```

How the parts fit together:

```mermaid
flowchart LR
    C[LAN clients] -->|names| D[dnsmasq]
    D -->|first, while healthy| Z[Ziti resolver 198.18.0.2]
    D -->|names it refuses, and while broken| RD[Router's own DNS]
    D -->|controller and router names| RD
    C -->|traffic| R{Routing rules}
    R -->|service address, main table| T[ziti0]
    R -->|any other address| WAN[WAN]
    R -->|bypass on, second table; unblocked traffic| WAN
    T --> FAB[OpenZiti fabric] --> E[Service exit]
    WD[Watchdog] -.->|TCP checks| T
    WD -.->|adds and removes the rule| R
    WD -.->|adds or removes the resolver; updates controller and router DNS rules| D
```

### Exceptions

These IPv4 exceptions apply to traffic from the source zones. There are also exceptions for the router's own traffic and replies to connections from WAN:

- **Replies to connections from WAN.** The watchdog treats firewall zones containing an IPv4 default-route device as WAN zones. New connections arriving on their devices, including port forwards and connections to services on the router, get a connection mark bit (`reply_mark`, default `0x20000000`). Marked replies use routes outside the tunnel. One WAN is supported: with several WANs, a reply can leave through a different WAN. Already established connections are not marked retroactively.
- **Bypass the tunnel completely** (`direct_sources`). With the exception rules installed, traffic from these addresses or subnets uses routes outside the tunnel, including traffic to IP-based services. Traffic to service-name addresses (`198.18.0.0/16`) is rejected. If no route outside the tunnel matches, traffic is rejected instead of entering the tunnel.
- **Tunnel only for services** (`services_sources`). Internet traffic goes directly; services go through the tunnel. On failure, their service traffic follows bypass and blocking like that of any other host. A newly added IP service reaches them through the tunnel from the next sync; until then its traffic goes directly. A more specific ordinary route inside a service prefix still wins, as with early blocking.
- **The router's own traffic.** It uses the tunnel only for services, through the same table as `services_sources`. Internet traffic from the router, including the tunneler's connections for services the router hosts, goes directly, so a full tunnel such as `0.0.0.0/1` and `128.0.0.0/1` carries only the source zones. A router that hosts an exit and dials a full tunnel for its LAN therefore keeps the two apart. The early blocking rules do not apply to the router's own traffic. While the bypass is on, its table also rejects the router's own traffic to cached service prefixes (see [How it behaves](#how-it-behaves)). The rule is installed only while the table has a default route; a multipath or nexthop-object default route is not copied, and the router's traffic then follows the main table as before. Until the watchdog installs the rule after a start, the router's traffic follows the main table.

**Controllers and routers in the LAN.** The watchdog takes controller and router addresses from the identity files and the tunnel's state (`ziti-edge-tunnel dump`). It resolves names using the DNS forwarding settings described under [DNS](#dns), then classifies each address using the main table's routes outside the tunnel. It does not follow other policy routing tables.

- An address in a source zone: that host bypasses the tunnel completely (`direct_fabric`, on by default).
- An address of the router itself: the watchdog looks for one matching WAN port forward to a host in a source zone. If no forward matches, several match, or a matching forward has unsupported restrictions, the host remains undetermined.
- An address reached through another device: the router reaches it outside the tunnel. An address with no usable route, or with a competing route the watchdog cannot copy, remains undetermined.

The router's own traffic to addresses classified as LAN or outside uses routes outside the tunnel. The same applies to the IPv4 DNS server addresses selected for their names. Unresolved fabric addresses get no destination exception. Discovery covers endpoints found in the identities and the tunnel's state; add other LAN hosts under **Bypass the tunnel completely**. Lookups run in the background. After a round finishes, the next starts after `fabric_refresh` seconds. Changes to the inputs start a new round sooner. Cached entries expire `fabric_stale` seconds after their last confirmation. A successful lookup removes old addresses immediately. The Status page lists the hosts found.

**How it is built**, with the default settings:

| Priority | Rule |
|---|---|
| 94 | The watchdog's own checks through `ziti0` use the main table |
| 95 | Replies to connections from WAN use table `1891` |
| 96 | The router's own traffic to classified fabric addresses and the IPv4 DNS servers selected for their names uses table `1891` |
| 97, 98 | Hosts that bypass the tunnel completely: traffic to service-name addresses rejected, everything else in table `1891` |
| 99 | Hosts that use the tunnel only for services, and the router's own traffic: table `1892` |

Table `1891` copies usable IPv4 routes from the main table and adds an unreachable default route. Tunnel routes, routes marked `linkdown`, multipath routes, nexthop-ID routes, existing `throw` routes and local-address route types are left out. Table `1892` uses the same routes, with `throw` routes for cached service prefixes except `/0` and `/1`, and for `198.18.0.0/16`. These destinations continue to the later bypass, blocking and main-table rules. A copied route with the same prefix is replaced by the `throw` route; more specific copied routes still win. The watchdog checks both tables on every sync and updates them without flushing them.

The tables have names in `/etc/iproute2/rt_tables.d/ziti-edge-tunnel.conf`: `1890` is `ziti_bypass`, `1891` is `ziti_direct` and `1892` is `ziti_services`. The names go with the default numbers; with another `bypass_table`, `ip` shows plain numbers for the new ones. `ip rule` shows the names, and `ip -N rule` shows the numbers; `table 1890` and `table ziti_bypass` are the same table for every `ip` command.

Flow offloading: offloaded connections may keep the path they were created with. A mode change, bypass or blocking applies to new connections; existing connections may keep their old path until they end or expire.

IPv6 is not covered by the exceptions.

### DNS

The package uses your DNS servers: those supplied by your provider, configured on the WAN interface, or listed under Network > DHCP and DNS > Forwards. It places the OpenZiti resolver first in dnsmasq's server list:

- While the tunnel is healthy, dnsmasq sends queries without a more specific forwarding rule to OpenZiti first. OpenZiti resolves service names and refuses other queries, which dnsmasq then sends to your DNS servers.
- While the tunnel is broken, OpenZiti is taken out of the list, and dnsmasq asks only your own servers.
- The watchdog adds DNS forwarding rules for controller and router names using your existing DNS servers. This prevents a broad service intercept, such as `*.org`, from resolving the tunnel's own endpoints to addresses inside the tunnel. Existing domain rules, such as `/example.org/192.168.1.53`, determine which servers these rules use. If no upstream server is available for a name, the watchdog cannot add a rule for it.

The watchdog keeps the rules for the controller and router names up to date. It rewrites them when you change your DNS servers, when your provider hands out new ones, or when a new controller or router appears.

UCI changes are batched but are not transactional, so forced termination by procd after its 60-second stop timeout can leave part of a change pending until the next commit.

The tunneler is built to write its own resolver line only to `/var/run/ziti-edge-tunnel/resolv.conf`. It does not edit `/etc/resolv.conf`, although its log message still names that file.

The tunneler is also built to log through syslog, so `logread` and LuCI show each line with its own priority: `daemon.info`, `daemon.warn` or `daemon.err`. The lines that every watchdog check produces, such as the state dump and the probe's name lookup, are logged at DEBUG, as is data that arrives for a connection that has already closed.

HTTP connections for controller, authentication and enrollment requests are also built to give up after 15 seconds when sent data is not acknowledged (`TCP_USER_TIMEOUT`). A network path that silently drops a connection's packets then fails a request in about 15 seconds instead of about 16 minutes; the tunneler's usual retry and controller selection decide what happens next. The same holds when the request arrives but the answer is lost on the way back: after 10 seconds without any packet the connection sends keepalive probes, one a second, and when none is answered it fails about 15 seconds after the last packet received, instead of after 2 minutes (OpenWrt's default keepalive delay, which applied because upstream sets its 10-second delay in a way that Linux ignores). Slow responses over a healthy connection are not affected: its peer answers the probes.

A DNS server that is reachable only through the tunnel works like any other address of a service: add a forwarding rule for its domain under Forwards, and make sure a service intercepts its address. It answers only while the tunnel is healthy.

DNS servers bound with `@interface` or `@source` are not used for fabric lookups, and no warning is shown.

> [!IMPORTANT]
> **This project overrides the tunneler's DNS range.** By default the tunneler gives service names addresses from `100.64.0.0/10`. dnsmasq rebind protection, on by default in OpenWrt, drops those answers, as it does for `10.0.0.0/8`, so service names would work only with that protection turned off. Answers from `198.18.0.0/16` pass it (tested with dnsmasq 2.93). The package therefore starts the tunneler with `--dns-ip-range 198.18.0.1/16`, and the protection stays on.
>
> The range is fixed and is not a setting. Do not use this package on a network that already uses `198.18.0.0/16`.

### Which identity the router uses

All enrolled identities live in one list (`/etc/ziti/identities/`) and are managed on the Identities page: enroll, remove, and choose. The router uses exactly one of them, or none. You choose it with the radio buttons on that page, or with `uci set ziti.main.identity=<id>` (`<id>` is the file name without `.json`) followed by `uci commit ziti` and a restart of the tunnel. **None** keeps all identities in the list and the tunnel does not run. Only your own choice changes it: enrolling a new identity never switches the router to it, except when the list was empty. A choice restarts the tunnel and drops connections for a few seconds.

**Upgrade.** Nothing is changed for you. An installation without a choice (`identity` not set) keeps loading every enabled identity, as before, and the Identities page asks you to choose. With one enabled identity it is shown as the router's, and one click makes that permanent. If you enroll another identity before choosing, and exactly one identity is enabled, that one is chosen for you so that the new file is not loaded by accident. With several enabled identities enrolling is refused until you choose.

**Why a delete can be refused.** The identity the router uses cannot be removed: choose another one, or None, first. Turning an identity on or off works only for the chosen one; the others are shown as "Not used".

**State directory.** The tunneler keeps what it learns at run time (names, on/off) in `/etc/ziti/state/<id>/`, one directory per chosen identity, so a switch never lists the earlier identity. Removing an identity removes its directory.

### Settings

Set these in the web interface under Services > OpenZiti > Settings, or with `uci` in `/etc/config/ziti`. The web interface folds the rarely changed ones into **Additional settings**. Changes apply without restarting the tunnel, except `bypass_table`, `bypass_priority` and `reply_mark`: a pending or saved allocation keeps its values until a reboot or successful uninstall and reallocation.

Rule and table ownership is recognised by their shape and records in `/var/run` rather than a durable journal, so another package using the same table numbers or priorities can confuse cleanup; choose free values in the settings.

| Option | Default | Meaning |
|---|---|---|
| `identity` | not set | The identity the router uses: an id, `none`, or not set (every enabled identity, as before r36). Set it on the Identities page. Any other value counts as `none` |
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

To check that a full tunnel can reach a public resource through its exit, add a target under **Check specific resources**, for example `1.1.1.1:443`. If the TCP connection fails for the configured number of checks, the watchdog enables bypass. This checks connectivity, not the exit's public IP address.

### Fixed values

These are set in the code and cannot be changed in the settings:

- **Addresses for service names:** `198.18.0.0/16`, with the OpenZiti resolver at `198.18.0.2`. If your network already uses this range, its addresses clash with service names.
- **dnsmasq instance:** the package changes the first dnsmasq instance (`dhcp.@dnsmasq[0]`) and puts its rules into the configuration directory of the first one it finds. With several instances, the two may not be the same one.

## What this changes on your router

**Adds:**

| What | Where |
|---|---|
| The tunneler, the watchdog, two services | `/usr/bin/ziti-edge-tunnel`, `/usr/libexec/ziti-boot-guard`, `/etc/init.d/ziti-edge-tunnel`, `/etc/init.d/ziti-guard`, and their `/etc/rc.d` links |
| Settings and identities | `/etc/config/ziti`, `/etc/ziti/identities/` |
| Saved state | `/etc/ziti/dns.saved` (your original `strictorder`), `/etc/ziti/service-names` and `/etc/ziti/service-prefixes` (for blocking), `/var/run/ziti-*` (including the token while Enroll runs), `/var/run/ziti-edge-tunnel/` (the tunneler's own resolver file) |
| Firewall rules for replies to connections from WAN | `/etc/ziti/fw4-replies.nft`, included through the firewall section `ziti_replies` |
| Firewall zone `ziti` | Device `ziti0`, input and forward rejected, output accepted, masquerading and MSS clamping on |
| Firewall forwardings | From each zone in `source_zones` to `ziti`, named `ziti_fwd_<zone>`. Existing user-created forwardings are preserved |
| System group `ziti` | `/etc/group`, for the tunneler's control socket |
| Dependencies | `curl`, `ip-full`, `kmod-tun`, and the libraries `apk` pulls in |
| Web interface, with `luci-app-ziti` | Views under `/www/luci-static/resources/view/ziti/`, `/usr/libexec/rpcd/ziti`, its ACL and menu entry, the Russian translation |
| Feed, with `install.sh` | `/etc/apk/keys/openwrt-ziti-stack.pem`, `/etc/apk/repositories.d/openwrt-ziti-stack.list` |

**Changes:**

| What | How |
|---|---|
| dnsmasq `strictorder` | Set to `1`, so dnsmasq asks OpenZiti before your own servers |
| dnsmasq `server` list | Gains `198.18.0.2` at the top while the tunnel is healthy. Your entries keep their order. dnsmasq restarts when this changes |

**While running:**

| What | When |
|---|---|
| Interface `ziti0`, and a route in the main table for each service | While the tunnel runs |
| `ziti-fabric.conf` in dnsmasq's configuration directory, with the rules for the controller and router names | While the watchdog runs |
| Two routing rules per address family at priority `100`, and table `1890` | While bypass is enabled. The first rule lets the watchdog's own checks reach the tunnel |
| `ziti-block.conf` in dnsmasq's configuration directory | While traffic goes around the tunnel, with **Block services on failure** ticked |
| Routing rules at `bypass_priority - 6` to `bypass_priority - 1` (`94` to `99` by default) and tables `bypass_table + 1` and `bypass_table + 2` (`1891`, `1892`) | Installed by the watchdog when allocation succeeds, regardless of tunnel health, the watchdog setting or Stop. They remain if the watchdog service stops and are removed on uninstall or reboot. See [Exceptions](#exceptions) |
| Routing rules at `bypass_priority + 1` and `bypass_priority + 2` (`101` and `102` by default), two per source-zone device and cached non-default service prefix, plus a pair for `198.18.0.0/16` | Installed by the watchdog once service prefixes are cached, with the watchdog on, **Block services on failure** enabled, at least one identity present, and the tunnel started without Stop |

**Leaves alone:** your DNS servers during normal operation, rebind protection, `/etc/hosts`, forwardings into `ziti` that you made yourself, the `lan` to `wan` forwarding, WAN and wireless settings. DNS updates have the interruption limitation described under [DNS](#dns).

**After `apk del`:** the removal script stops both services and attempts to remove the bypass, blocking and exception rules, their tables, the firewall include and package-managed firewall sections, and the dnsmasq changes, and restore your original `strictorder` value. Failed cleanup can leave rules, tables or configuration changes behind. Runtime markers, LuCI job files and the private resolver directory can also remain until reboot. Identities and modified settings remain for later reinstallation, as does the `ziti` group. Remove the key and feed list as shown under [Remove](#remove).

## Update the packages

```sh
apk update
apk add --upgrade ziti-edge-tunnel luci-app-ziti
```

Leave out `luci-app-ziti` if you do not use the web interface.

## After a system upgrade

`sysupgrade` replaces the installed packages. Whether the signing key and the feed list survive depends on how you upgrade. Run the install snippet again for the new release, then install the same optional packages. Identities and settings under `/etc` are kept by a normal keep-settings upgrade.

Attended Sysupgrade and `owut` do not carry packages from third-party feeds into the new image. Reinstall these packages for the new release after the upgrade.

## Remove

```sh
apk del luci-app-ziti ziti-edge-tunnel
rm /etc/apk/repositories.d/openwrt-ziti-stack.list /etc/apk/keys/openwrt-ziti-stack.pem
```

## Differences from upstream

- Built for OpenWrt 25.12 and `apk`, from a copy of upstream commit `f54a5d7` kept in this repository.
- `ziti-edge-tunnel` 1.22.1, with a guard for libuv older than 1.50, because OpenWrt 25.12 ships 1.48.
- `ziti-edge-tunnel` depends on `curl`, which the watchdog uses for its checks.
- The web interface's update check uses `apk`.
- The full and split modes are gone, and a new watchdog keeps the tunnel running through failures.
- The tunneler gives service names addresses from `198.18.0.0/16` instead of `100.64.0.0/10`, so rebind protection stays on.
- dnsmasq asks OpenZiti first for queries without a more specific forwarding rule, then uses the router's own DNS servers. The watchdog adds separate forwarding rules for controller and router names.
- Identities can be turned on and off, and their names and state come from the tunnel.
- The firewall zone is created on installation.
- The web interface includes a Russian translation.

The modified packages are in [`packages/`](packages/).

## Tests

CI runs these before it publishes anything. Every patch and every changed script has a test that fails when the change is lost.

- **Build guards** (`packages/ziti-edge-tunnel/Makefile`): after each patch the build checks every patched line with `grep -Fqx`, so a hunk that no longer applies stops the build.
- **Binary tests** (`scripts/test-binary.sh`): run on the package from the signed feed, inside an OpenWrt rootfs container, for every release. They scan the binary and start the tunneler without a tun device.
- **Dependency pins** (`scripts/check-deps.sh`): in the build, right after the upstream configure step, every fetched source must be at its pinned commit and no other source may be present.
- **Lifecycle test** (`scripts/test-in-rootfs.sh`, case `lifecycle`): inside an OpenWrt rootfs container, installs `ziti-edge-tunnel` and `luci-app-ziti` with their scripts, checks what the setup creates, then removes them and checks that the firewall and dhcp configuration, routing rules and tables, nft rules and package files are back as before. Identities and the `ziti` settings stay.
- **Unit tests** (`tests/guard.sh`): run under `sh` and `dash` in the config job, and under BusyBox with OpenWrt's `jsonfilter` in the container. Run them locally with `sh tests/guard.sh` (needs `python3` for the `jsonfilter` stand-in in `tests/bin`).
- **RPC tests** (`tests/rpcd.sh`): run under `sh` and `dash` in the config job. They run a copy of the LuCI backend against stubs: the router's choice in the status, the job `set_router_identity` with its errors, the mapping of the guard's exit codes to error codes, and the ACL.
- **Identity test** (`scripts/test-in-rootfs.sh`, case `identity`): with the real tunneler under emulation, checks that one identity in its own state directory is loaded alone, that a switch-off survives a restart, and that the init script builds the right command line for each value of the choice.
- **Release detection tests** (`tests/releases.sh`): run under `sh` and `dash` in the config job. They check `scripts/detect-releases.sh` against a fake download server (new, release candidate, partly published, known, older and several new releases, a network or listing error, HTTP 403/5xx and a server that ignores `Range`) and the feed layout check of the signing job and `scripts/add-releases.sh`. See [New OpenWrt releases](#new-openwrt-releases).

| Change | Build guard | Binary or unit test |
|---|---|---|
| Syslog writer with real priorities (`syslog-log-levels.patch`) | the includes, the writer, `openlog`, `log_fn` | the binary imports `openlog` and `syslog`; at run time every log line's priority matches its level |
| "ziti dump started/finished" at DEBUG | both lines | at `-v 3` `ziti-edge-tunnel dump` logs neither; at `-v 4` it logs each once, at DEBUG |
| "found record" at DEBUG | the line in `ziti_dns.c` | build guard only: it needs a DNS answer for a real service |
| "inbound data on closed connection" at DEBUG (`closed-connection-debug.patch`) | the line in `connect.c` | build guard only: it needs a live edge router |
| "unknown connection" at DEBUG for data only (`unknown-connection-data-debug.patch`) | the condition, the DEBUG and the WARN call | build guard only: it needs a live edge router |
| No `uv_thread_setname` before libuv 1.50 (`libuv-before-1.50.patch`) | the unpatched call count, both `#if` lines | no `uv_thread_setname` in the binary; `ziti-edge-tunnel version` runs |
| `TCP_USER_TIMEOUT` of 15 s on controller connections (`controller-user-timeout.patch`) | the includes, the `#if`, the value, the `setsockopt` call | the binary holds exactly one `setsockopt(IPPROTO_TCP, TCP_USER_TIMEOUT, 15000)` call site |
| Keepalive probes after 10 s of quiet, then every second, on controller connections (same patch) | the `#if`, both values, the three `setsockopt` calls | at run time a connection to a controller that never answers has its keepalive timer due in at most 10 s, and once an `nft` rule drops the controller's packets, two unanswered probes follow each other before the connection closes (`/proc/net/tcp`) |
| The tunneler's exclusion routes use `table main` instead of `table all` (`exclude-route-main-table.patch`) | the changed line is present and `table all` is not | the binary holds the `table main` string and not the `table all` one (`exclude-route-main-table`) |
| Fetched sources are pinned (`ZET_PIN_*`) | `scripts/check-deps.sh` after the configure step | the script is checked by shellcheck in CI |
| Package install and removal leave the router as it was | | the `lifecycle` case of `scripts/test-in-rootfs.sh` |
| Names for the routing tables, `bypass_gap`, the DNS retry, the identity changes bounded, the service-name cache (r35) | | `tests/guard.sh`, block "r35 fixes" |
| One identity for the router, the choice, `identity-choose`, enroll and remove rules (r36) | | `tests/guard.sh`, blocks "r36"; `tests/rpcd.sh`; the `identity` case |
| `ziti-boot-guard` reads the 1.22 dump (`Data.Dumps`) and the 1.18 dump (`Data[...]`) | | `tests/guard.sh`: both layouts, no identity, two identities |
| Count of authenticated identities in a pretty-printed dump | | `tests/guard.sh`: two identities, one authenticated, none |
| `checked_log_level` and `verbosity_for` in the init script | | `tests/guard.sh`: every level in both cases, an unknown or empty value, `NONE`; `start_service` and `reload_service` run with mocks (the checked level reaches `set_log_level` and `--verbose`) |

## New OpenWrt releases

New stable 25.12.x releases are added automatically. The `new-release` workflow runs every day (and on demand from the Actions tab). It reads the release list on downloads.openwrt.org and ignores release candidates and snapshots. A release counts only when everything the build and the tests read is published: the signed checksums, the SDK, the test rootfs and every package index that the build and the test rootfs read (including the kmods and the `aarch64_generic` feeds). Only releases newer than the newest one in `RELEASES` count, and an unfinished release holds back the ones after it. The detection is `scripts/detect-releases.sh`, with its own tests in `tests/releases.sh`.

For a new release the workflow runs the whole build for all releases: build, sign, install, tamper and binary tests in a container. Only after every test passes does it publish the feed and then add the release to `RELEASES` in `versions.env` (a commit by `github-actions[bot]` on `master`). If something fails, the run fails and GitHub emails the owner; nothing is committed, and the next daily run tries again. If the deployment fails, `master` does not list the release, so the next run finds it new and builds it again.

If a run fails, open it in the Actions tab and read the failed job. Typical causes: the release's files are not fully published yet (it fixes itself), the new release needs a package or patch change (fix it and push; a normal push builds all releases), or `master` moved during the run (start `new-release` again). To add a release by hand, put it into `RELEASES` in `versions.env` and push. GitHub stops scheduled workflows in a repository without activity for 60 days, silently and without an email: if you have seen no run for about two months, start `new-release` by hand or push a commit to enable it again. A scheduled run that waits behind another deployment can be cancelled by a newer push build (it shows as cancelled, without an email); the next day's run tries again.

## Trust model

Each package index is signed with this project's key, and `apk` checks that signature and the package hashes it contains. The private key is used only by the signing job. The public key is in [`keys/`](keys/), and its SHA-256 is in the snippet above.

A valid signature only shows that this repository published the package. It does not show that the code is safe. The package recipes, web interface, and scripts are in this repository. The tunneler source is pinned by hash. Its build also fetches five more sources by itself (`subcommands.c`, `tlsuv`, `ziti-sdk-c`, `lwip` and `lwip-contrib`); each one is pinned by commit in `versions.env` (`ZET_PIN_*`), and `scripts/check-deps.sh` stops the build right after the fetch if a commit differs or if the build fetched anything that is not pinned. `subcommands.c` has no release tag: the pin is a commit of its `main` branch, so a change upstream does not reach the packages until someone reviews it and updates the pin. This is a commit pin, not a hash of an archive.

GitHub Actions builds every package from this repository with the OpenWrt SDK, verified against OpenWrt's signed checksums. See [the workflow](.github/workflows/build.yml).

## License

[Apache License 2.0](LICENSE). See [NOTICE](NOTICE) for third-party software.
