# How it works

- [The parts](#the-parts)
- [What goes into the tunnel](#what-goes-into-the-tunnel)
- [Which identity the router uses](#which-identity-the-router-uses)
- [The watchdog](#the-watchdog)
- [Blocking on failure](#blocking-on-failure)
- [Traffic that stays out of the tunnel](#traffic-that-stays-out-of-the-tunnel)
- [DNS](#dns)

## The parts

`ziti-edge-tunnel` is the tunnel ("the tunneler"). It creates the network device `ziti0` and adds a route for each service. `ziti-guard` is the watchdog. It checks the tunnel, changes routing rules and tells dnsmasq which DNS server to ask first.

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
    T --> FAB[OpenZiti network] --> E[Service exit]
    WD[Watchdog] -.->|TCP checks| T
    WD -.->|adds and removes the rule| R
    WD -.->|adds or removes the resolver; updates controller and router DNS rules| D
```

Three words are used below:

- **Source zone:** a firewall zone whose traffic may enter the tunnel. The default is `lan`.
- **Bypass:** the state in which traffic goes around the tunnel because the tunnel does not work.
- **Fabric:** the OpenZiti controllers and routers themselves.

## What goes into the tunnel

The controller decides. Its policies say what the router may do: a Dial policy lets the router and its LAN use a service, and a Bind policy lets the router offer one. The settings of each service name the addresses that belong to it (OpenZiti calls this *intercept*), and the tunnel software sends traffic for these addresses into the tunnel. Traffic to any other address uses your normal internet connection.

**Sending all traffic through Ziti.** Use a service that intercepts `0.0.0.0/1` and `128.0.0.0/1`. Together they cover all IPv4 addresses. A service with `0.0.0.0/0` does not work on a router, because the tunneler would have to add a second default route and cannot.

With such a full tunnel, replies to connections from the internet (port forwards, SSH from outside) would follow the tunnel too and get lost. The watchdog marks these connections and keeps their replies outside the tunnel.

## Which identity the router uses

All enrolled identities are in one list, `/etc/ziti/identities/`. The router uses exactly one of them, or none. Choose it on the Settings page, or run:

```sh
uci set ziti.main.identity=<id>     # the file name without .json, or none
uci commit ziti
```

The watchdog applies the choice within a few seconds, whoever made it. The tunnel restarts and connections drop for a few seconds. With **None** the list stays and the tunnel does not run.

- **Only you change the choice.** A newly enrolled identity is chosen automatically only when the list was empty.
- **The Identities page shows who uses each identity:** the router, the Wi-Fi network, or nobody. Nothing is chosen there.
- **The identity in use cannot be removed.** Choose another one, or None, first. Enable and Disable work only for the identity of the router.
- **After an update from package release r35 or older** nothing changes: without a choice the router loads every enabled identity, as before, and the Status page asks you to choose. If exactly one is enabled when you enroll another, the enabled one is chosen for you. If several are enabled, enrolling is refused until you choose.
- **State.** What the tunneler learns at run time (names, on/off) is in `/etc/ziti/state/<id>/`. It is removed together with the identity.

## The watchdog

### When the tunnel fails

1. After several failed checks in a row (3 by default, 5 seconds apart) the watchdog turns the bypass on. A check that gets no answer waits up to 12 seconds, so this can take longer. The tunnel keeps running, so that it can reconnect.
2. It restarts the tunnel if the tunnel does not respond, stays disconnected although the internet works, or has lost its routes. The pauses between restarts grow from 30 seconds to 30 minutes.
3. After several good checks in a row (2 by default) traffic returns to the tunnel.

During bypass, your internet keeps working. Traffic uses your normal routes and your normal public address. Traffic that has no route outside the tunnel is refused. If you would rather have no access than the wrong path, turn on [**Block services on failure**](#blocking-on-failure).

The watchdog never starts a tunnel that you stopped. After a reboot, the autostart setting decides.

### What is checked

By default the watchdog checks that OpenZiti works, not that every service does. For each check it picks a few random addresses from the services of the identity (3 by default) and opens TCP connections to them through the tunnel. One success is enough.

| Result | Automatic check | Your own list |
|---|---|---|
| Connected | Good | Good |
| Refused by the target, no host for the service, or no route to it reported by OpenZiti | Good: OpenZiti itself answered | Does not count |
| No answer | Does not count | Does not count |

So a service can be down while the state is still **Working**, and this includes a service that carries all your traffic. To demand a real connection, fill in **Check specific resources**. Then only that list is used, and a check fails if none of the picked addresses accepts a connection. For a full tunnel, `1.1.1.1:443` is a good choice. It shows that the exit reaches the internet, not which public address it has.

`/usr/libexec/ziti-boot-guard probes` prints what would be checked.

Details:

- Every address-and-port pair is equally likely to be picked. For a subnet the first address after the listed one is used, for example `128.0.0.1` for `128.0.0.0/1`.
- Wildcard names, IPv6 addresses and UDP-only services are not checked. Neither are services that the router only offers itself.
- If there is nothing to check, being authenticated and connected is enough.
- The checks go out through `ziti0` even when its route is missing. So the watchdog first looks at the main routing table: if the address of a service has only the default route, or none, the state is "Tunnel routes missing" and a restart follows. Addresses with a more specific route elsewhere, for example in your LAN, are skipped.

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
    I --> RT{Any of them with only a default route outside the tunnel, or no route?}
    RT -->|Yes| NR[No routes: failed check, restart after a pause]
    RT -->|No: skip addresses routed elsewhere| J{Check passed?}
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

## Blocking on failure

By default a broken tunnel means that traffic to service addresses goes out through your normal connection. With **Block services on failure** it is refused instead. The watchdog remembers the addresses and names of the services while the tunnel works, and refuses exactly these when it does not.

The routes of the tunnel vanish at the moment its process ends, before the next check. To cover that gap, the watchdog keeps two extra rules for each remembered service address while the tunnel is meant to run. When the route of the tunnel is gone, these rules refuse traffic from the source zones to that address. A route of your own for the same addresses, or for a part of them, still works.

Limits:

- After a reboot nothing is blocked until the watchdog has made its first pass.
- Only services from the last working connection are known. A service added since then, or a router that never had a connection, is not blocked.
- The extra rules do not concern the router itself. While the bypass is on, the router's own traffic to the remembered addresses is refused too.
- A service route that the tunneler failed to install can drop out of the memory.
- **Stop** ends the blocking.

This setting is about services. If you want a network that has no other way out at all, use [the Wi-Fi network](wifi.md).

## Traffic that stays out of the tunnel

All of this is for IPv4 only.

| What | How it behaves |
|---|---|
| Replies to connections from the internet | Leave the way the connection came in. Works with one WAN; with several, a reply can leave through the wrong one. Connections that existed before are not marked |
| **Bypass the tunnel completely** (`direct_sources`) | These devices never use the tunnel, not even for services with an IP address. Service names do not work for them |
| **Tunnel only for services** (`services_sources`) | These devices use Ziti services, and their internet traffic goes out directly even with a full tunnel. If the tunnel fails, they are treated like all others |
| The router itself | Uses the tunnel only for services. This lets one router offer an exit and use a full tunnel for its LAN at the same time |
| Controllers and routers in your LAN (`direct_fabric`) | Found automatically and left out, because they must not depend on the tunnel that needs them |

**How controllers and routers are found.** Their names and addresses come from the identity files and from the running tunnel. The watchdog resolves them and looks at the route to each:

- In a source zone: that host bypasses the tunnel.
- The router's own address: the watchdog looks for the one port forward that leads to the host. If there is none, more than one, or one with special conditions, the location stays unknown.
- Reached another way: the router talks to it outside the tunnel.

The Status page lists the result. If a host in your LAN is missing there, add it under **Bypass the tunnel completely**. The search repeats every 5 minutes (`fabric_refresh`), and an entry that is no longer confirmed is forgotten after an hour (`fabric_stale`).

**Limits.** A default route made of several paths (multipath) or of a nexthop object is not copied, and the router's own traffic then follows the normal table. A newly added service reaches the "only for services" devices with the next sync, within 15 seconds. With flow offloading, connections that are already open can keep their old path until they end.

The rules and tables behind this are listed in [Changes on the router](changes.md#routing-rules-and-tables).

## DNS

Your DNS servers stay in use: those of your provider, those of the WAN interface and those under **Network > DHCP and DNS > Forwards**. The package puts the resolver of OpenZiti in front of them.

- **While the tunnel works,** dnsmasq asks OpenZiti first. It answers for service names and refuses all others, and dnsmasq then asks your servers.
- **While it does not,** OpenZiti is taken out of the list.
- **Names of controllers and routers** are always asked at your own servers. Otherwise a service such as `*.org` could swallow the name of its own controller. Your rules for single domains, such as `/example.org/192.168.1.53`, are respected.

A DNS server that you reach only through the tunnel works like any other service: add a rule for its domain under Forwards, and let a service intercept its address. It answers only while the tunnel works.

**Why 198.18.0.0/16.** The tunneler gives each service name an address of its own. The upstream default is `100.64.0.0/10`, but OpenWrt's protection against DNS rebinding drops such answers, and you would have to turn it off. Answers from `198.18.0.0/16` pass, so the package uses that range. It is fixed. A Wi-Fi network with an identity of its own runs a second tunnel, and that one uses `198.19.0.0/16`. Do not use the package in a network that already has these addresses.

Good to know:

- The tunneler writes its own DNS line to `/var/run/ziti-edge-tunnel/resolv.conf` and leaves `/etc/resolv.conf` alone, although its log names that file.
- DNS servers with `@interface` or `@source` are not used to look up controllers and routers.
- A settings change is written in several steps. If the watchdog is killed in the middle, part of the change waits until the next time you save settings.
- With several dnsmasq instances, only the first one is changed.
