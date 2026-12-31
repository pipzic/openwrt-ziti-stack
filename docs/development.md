# Building, tests and sources

- [Where the packages come from](#where-the-packages-come-from)
- [Differences from upstream](#differences-from-upstream)
- [Build and test on another machine](#build-and-test-on-another-machine)
- [Tests](#tests)

## Where the packages come from

GitHub Actions builds every package from this repository with the OpenWrt SDK, which is checked against OpenWrt's signed checksums. See [the workflow](../.github/workflows/build.yml).

The package index is signed with this project's key. `apk` checks the signature and the hashes in the index. Only the signing job has the private key. The public key is in [`keys/`](../keys/), and `install.sh` checks its SHA-256.

The source of the tunneler is pinned by hash. Its build downloads five more sources (`subcommands.c`, `tlsuv`, `ziti-sdk-c`, `lwip` and `lwip-contrib`). Each is pinned to a commit in `versions.env` (`ZET_PIN_*`), and `scripts/check-deps.sh` stops the build if a commit differs or if anything else was downloaded. `subcommands.c` has no releases, so its pin is a commit of its `main` branch. A change upstream reaches the packages only after someone has looked at it and moved the pin.

## Differences from upstream

The recipes in [`packages/`](../packages/) started as a copy of [ziti-openwrt](https://github.com/openziti/ziti-openwrt) at commit `f54a5d7`. The main differences:

- They are built for OpenWrt 25.12 and `apk`. `ziti-edge-tunnel` 1.22.1 has a guard for libuv older than 1.50, because OpenWrt 25.12 ships 1.48.
- `ziti-edge-tunnel` depends on `curl`, which the watchdog needs.
- The "full" and "split" modes are gone. A new watchdog keeps the tunnel running through failures.
- Service names get addresses from `198.18.0.0/16` instead of `100.64.0.0/10`, so OpenWrt's rebind protection stays on.
- dnsmasq asks OpenZiti first and then the router's own DNS servers.
- The router uses one identity that you choose.
- The log goes to syslog with the right priority for each line. Lines that every check produces are logged at DEBUG.
- Requests to the controller give up after about 15 seconds when the connection has silently died, instead of 16 minutes.
- A tunneler that hangs while it stops is ended after 3 seconds.
- The tunneler can run a second time for the Wi-Fi network, with its own device, routing table, control socket and log name. The variables are `ZITI_TUN_NAME`, `ZITI_TUN_TABLE`, `ZITI_IPC_DIR` and `ZITI_SYSLOG_IDENT`. Without them it behaves as before.
- The web interface uses `apk` for its update check and has a Russian translation.

## Build and test on another machine

The builds and most tests need Linux. With [offlap](https://github.com/pipzic/offlap) they run on another machine over SSH; the tasks are in [`offlap.toml`](../offlap.toml):

```sh
offlap run --on SERVER unit                              # the unit tests
offlap run --on SERVER build -- 25.12.7                  # the packages of one release, into out/
offlap run --on SERVER rootfs-x86 -- sh tests/guard.sh   # any command inside OpenWrt
```

With Docker, `scripts/build.sh` builds inside the image of the [`Dockerfile`](../Dockerfile), and `scripts/test.sh` runs all container tests on a signed feed. The workflow shows the exact commands.

## Tests

CI runs these before it publishes anything. Every patch and every changed script has a test that fails when the change is lost.

- **Build guards** (`packages/ziti-edge-tunnel/Makefile`): after each patch the build checks every patched line with `grep -Fqx`, so a hunk that no longer applies stops the build.
- **Binary tests** (`scripts/test-binary.sh`): run on the package from the signed feed, inside an OpenWrt rootfs container, for every release. They scan the binary and start the tunneler without a tun device.
- **Dependency pins** (`scripts/check-deps.sh`): in the build, right after the upstream configure step, every fetched source must be at its pinned commit and no other source may be present.
- **Lifecycle test** (`scripts/test-in-rootfs.sh`, case `lifecycle`): inside an OpenWrt rootfs container, installs `ziti-edge-tunnel` and `luci-app-ziti` with their scripts, checks what the setup creates, then removes them and checks that the firewall and dhcp configuration, routing rules and tables, nft rules and package files are back as before. Identities and the `ziti` settings stay.
- **Unit tests** (`tests/guard.sh`): run under `sh` and `dash` in the config job, and under BusyBox with OpenWrt's `jsonfilter` in the container. Run them locally with `sh tests/guard.sh` (needs `python3` for the `jsonfilter` stand-in in `tests/bin`).
- **RPC tests** (`tests/rpcd.sh`): run under `sh` and `dash` in the config job. They run a copy of the LuCI backend against stubs: the router's choice in the status, the mapping of the guard's exit codes to error codes, and the ACL.
- **Identity test** (`scripts/test-in-rootfs.sh`, case `identity`): with the real tunneler under emulation, checks that one identity in its own state directory is loaded alone, that a switch-off survives a restart, and that the init script builds the right command line for each value of the choice.
- **Release detection tests** (`tests/releases.sh`): run under `sh` and `dash` in the config job. They check `scripts/detect-releases.sh` against a fake download server (new, release candidate, partly published, known, older and several new releases, a network or listing error, HTTP 403/5xx and a server that ignores `Range`) and the feed layout check of the signing job and `scripts/add-releases.sh`. See [Signatures and new OpenWrt releases](releases.md#new-openwrt-releases).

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
| Log name from `ZITI_SYSLOG_IDENT`, `ziti-edge-tunnel` by default (`syslog-log-levels.patch`, r37) | the `getenv` and `openlog` lines, and the old `openlog` call is gone | `instance-env` in `scripts/test-binary.sh`: log lines carry the new name only |
| Second instance: tun name, routing table, control socket directory (`instance-env.patch`, r37) | every patched line, and the old lines are gone | `instance-env` in `scripts/test-binary.sh`: the four variable names and both route formats are in the binary, and at run time the socket is only in `ZITI_IPC_DIR` |
| The Wi-Fi network: creation, removal, rollback, refusals, the init script, the keeper, the backend and the tab (r37) | | `tests/wifi.sh`, `tests/rpcd-wifi.sh` (run under `sh` and `dash` in the config job, which also runs `node --check` on the tab) |
| The Wi-Fi's kill switch in every state: tunnel gone, hung, no service, routes flushed, rules missing, firewall stopped, IPv6 | | `tests/killswitch.sh`, case `killswitch` of `scripts/test.sh`: network namespaces with the real script, `fw4` and `dnsmasq`; it fails if a packet or an answer reaches the internet side |
| Installing and removing `luci-app-ziti-wifi` leaves the router as it was | | the `lifecycle` case of `scripts/test-in-rootfs.sh` |
| A tunneler that hangs while it ends is gone after 3 seconds (`exit-on-signal.patch`, r37) | the timer and both calls | the binary imports `alarm`; at run time the system log is frozen so that the SIGTERM handler hangs, and the process must end all the same |
| Fetched sources are pinned (`ZET_PIN_*`) | `scripts/check-deps.sh` after the configure step | the script is checked by shellcheck in CI |
| Package install and removal leave the router as it was | | the `lifecycle` case of `scripts/test-in-rootfs.sh` |
| Names for the routing tables, `bypass_gap`, the DNS retry, the identity changes bounded, the service-name cache (r35) | | `tests/guard.sh`, block "r35 fixes" |
| One identity for the router, enroll and remove rules (r36); the watchdog applies a changed choice (r38) | | `tests/guard.sh`, blocks "r36" and "r38"; `tests/rpcd.sh`; the `identity` case |
| `ziti-boot-guard` reads the 1.22 dump (`Data.Dumps`) and the 1.18 dump (`Data[...]`) | | `tests/guard.sh`: both layouts, no identity, two identities |
| Count of authenticated identities in a pretty-printed dump | | `tests/guard.sh`: two identities, one authenticated, none |
| `checked_log_level` and `verbosity_for` in the init script | | `tests/guard.sh`: every level in both cases, an unknown or empty value, `NONE`; `start_service` and `reload_service` run with mocks (the checked level reaches `set_log_level` and `--verbose`) |
