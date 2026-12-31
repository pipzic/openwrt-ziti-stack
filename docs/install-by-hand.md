# Install and enroll by hand

- [Install the packages](#install-the-packages)
- [Enroll an identity](#enroll-an-identity)

## Install the packages

[`install.sh`](../install.sh) adds the package feed and installs the packages that you name, or `ziti-edge-tunnel` alone if you name none. The official OpenWrt feeds must stay enabled, because they contain what the packages depend on.

If `curl` is installed, you can use it to run the script:

```sh
curl -fsSL https://raw.githubusercontent.com/pipzic/openwrt-ziti-stack/master/install.sh | sh -s -- ziti-edge-tunnel luci-app-ziti
```

Or do the same steps yourself. Paste this over SSH:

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

The **Identities** page of the web interface does this for you. Without the web interface, copy the `.jwt` file from your controller to `/tmp/device.jwt` on the router and run:

```sh
ziti-edge-tunnel enroll --jwt /tmp/device.jwt --identity /etc/ziti/identities/device.json
chmod 600 /etc/ziti/identities/device.json
rm /tmp/device.jwt
uci set ziti.main.identity=device
uci commit ziti
```

- `enroll` turns the one-time token into the identity file `device.json`. The file holds a private key, so `chmod 600` keeps other users away from it.
- `rm` deletes the token. It is no longer needed, because a token works only once.
- The last two lines make the router use this identity. The watchdog applies the choice within a few seconds and restarts the tunnel. The name must be the file name without `.json`, may contain only letters, digits, `.`, `_` and `-`, and cannot be `config` or `none`.

Skip the last two lines if the router already uses another identity and should keep it. If no identity is chosen on the Settings page, the router loads every enabled file in `/etc/ziti/identities/`, this one too. [Which identity the router uses](how-it-works.md#which-identity-the-router-uses) explains the choice.
