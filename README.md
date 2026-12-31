# openwrt-ziti-stack

[![build](https://github.com/pipzic/openwrt-ziti-stack/actions/workflows/build.yml/badge.svg)](https://github.com/pipzic/openwrt-ziti-stack/actions/workflows/build.yml)
[![OpenWrt 25.12](https://img.shields.io/badge/OpenWrt-25.12-00a3e0)](docs/compatibility.md)
[![license](https://img.shields.io/github/license/pipzic/openwrt-ziti-stack)](LICENSE)

**Put [OpenZiti](https://openziti.io) on your OpenWrt router, and every device on its LAN can use your private services. You install nothing on the devices.**

You cannot install a tunnel on a TV or a printer, and you do not want to set one up on every guest's phone. The router has one for all of them. You open no ports, and the router needs no public IP address.

```mermaid
flowchart LR
  tv[TV] --> router
  phone[phone] --> router
  laptop[laptop] --> router
  router[OpenWrt router] -- "your private services" --> ziti([OpenZiti]) --> there[home, office, cloud]
  router -- "everything else" --> net([internet])
```

New to OpenZiti? A *service* is something you reach through it, like a file server or a web page. An *identity* is a key. The controller, the server that runs your OpenZiti network, decides which services each key opens. Here the router has the key, and all devices on the LAN share it.

## What you can do with it

- **Reach things that are somewhere else.** The files at home, the camera at the summer house, the admin page at work. Every device on your LAN can open them.
- **Use your home internet while you travel.** Take a small router with you and [send the traffic behind it through your home](docs/how-it-works.md#what-goes-into-the-tunnel).
- **Share one thing and nothing more.** Other people in your OpenZiti network reach the service you offer, not the rest of your network.
- **Make a separate Wi-Fi that works only through OpenZiti.** Choose an identity, a name and a password, and press **Create Wi-Fi**. If the tunnel is down, nothing opens there. This network never falls back to the normal internet.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/wifi-dark.png">
  <img alt="The Wi-Fi page in the router's web interface: the network is on and works through OpenZiti" src="docs/images/wifi-light.png" width="700">
</picture>

## Before you install

- **The router** runs official OpenWrt 25.12, and `cat /etc/apk/arch` on it prints `aarch64_cortex-a53`. See [the list of routers](docs/compatibility.md).
- **You have an OpenZiti controller,** [your own](https://netfoundry.io/docs/openziti/learn/quickstarts/network/) or someone else's. Get a `.jwt` file for the router from it, and access to the services you want.
- **The addresses `198.18.0.0/16` are free in your network,** because the tunnel will use them. A separate Wi-Fi with an identity of its own also needs `198.19.0.0/16`. If something in your network already uses these addresses, do not install the packages.

## Install

Run this on the router over SSH:

```sh
uclient-fetch -q -O - https://raw.githubusercontent.com/pipzic/openwrt-ziti-stack/master/install.sh | sh -s -- ziti-edge-tunnel luci-app-ziti
```

The script adds this project's package feed with its key and installs two packages with what they need, about 9 MB. You can also [do each step yourself](docs/install-by-hand.md).

Then open the web interface of the router:

1. In **Services > OpenZiti > Identities**, choose the `.jwt` file and press **Enroll**.
2. Open **Status**. In about a minute it says **Working**. If it does not, see [Something is wrong](docs/troubleshooting.md).

For the separate Wi-Fi, run `apk add luci-app-ziti-wifi` and open the new **Wi-Fi** tab.

## Good to know

- **Only your OpenZiti services use the tunnel.** Everything else leaves through your normal internet, unless you decide to send it all.
- **If the tunnel breaks, your internet comes back by itself.** After a few failed checks the router sends traffic around the tunnel, repairs it, and then uses it again. During that time websites see your normal address. If you would rather lose a service than reach it the wrong way, turn on [Block services on failure](docs/how-it-works.md#blocking-on-failure).
- **Do not test with `ping`.** The tunnel carries TCP and UDP only. It is also slower than WireGuard.
- **A firmware upgrade removes the packages.** Your identities and settings stay if you keep settings during the upgrade. Run the install command again, or let [openwrt-upgrade](https://github.com/pipzic/openwrt-upgrade) do it for you.

## Read more

| Page | What you find there |
|---|---|
| [How it works](docs/how-it-works.md) | What goes through the tunnel and what happens when it breaks |
| [Settings](docs/settings.md) | Every option and its default |
| [The Wi-Fi network](docs/wifi.md) | Which identity to choose, limits, what it creates |
| [Something is wrong](docs/troubleshooting.md) | What you see and what to do |
| [Update and remove](docs/update-and-remove.md) | Also what to do after a new OpenWrt |
| [What changes on the router](docs/changes.md) | Every file, rule and setting |
| [Install by hand](docs/install-by-hand.md) | Also without the web interface |
| [Releases](docs/releases.md) and [development](docs/development.md) | How the packages are built, tested and signed |

What is new: [changelog](CHANGELOG.md). Questions and bug reports are welcome in the [issues](https://github.com/pipzic/openwrt-ziti-stack/issues).

## License

[Apache-2.0](LICENSE). The packages grew out of [ziti-openwrt](https://github.com/openziti/ziti-openwrt) by the OpenZiti project. [NOTICE](NOTICE) lists the other software inside.
