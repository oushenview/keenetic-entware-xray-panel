# keenetic-entware-xray-panel

[Русский](README.md) · **English**

A lightweight web panel for managing **Xray** on **Keenetic** routers with **Entware**
and the built-in proxy connection **Proxy0**. It works from a phone or a computer,
without internet access (all files are on the router, no external CDNs), and uses
almost no memory: when idle, only a small web server and a watchdog are running.

- Paste a `vless://…` link, and the panel builds the config and applies it. If Xray
  does not work with the new config, the panel restores the previous one by itself.
- A VPN provider subscription and your own servers in one list: search, favorites,
  one-click switching, term and traffic. If a server stops responding, the panel finds
  a working one and switches to it by itself, and when the one you selected works again,
  it switches back.
- Status of Xray, Proxy0 and the server, a tunnel check, the Xray log.
- One-click installation and upgrade of the `xray-core` core, also with automatic
  rollback.
- The panel itself and its packages are also updated with a button. If the new version
  does not work or the power goes out, the previous one comes back.
- A watchdog restarts Xray if it crashes or does not start after a power outage.
- The router stays available remotely: if the KeenDNS cloud or the DNS servers do not
  respond to it directly, the panel sends these connections through the VPN.
- A readiness check tells you what to fix before you leave the router unattended.
- A diagnostic report without secrets, for asking for help.
- The interface, messages and installer are in Russian and English (the RU/EN button).

> [!WARNING]
> **Do not run `opkg upgrade` without a package name.** It overwrites
> `/opt/etc/init.d/S24xray` with a version without memory limits, and the router may
> start to hang. Upgrade the core and the panel packages with the buttons on the
> “Updates” tab, and other packages one by one, by name.
> [More details](docs/en/manual.md#do-not-upgrade-all-packages-at-once).

## Requirements

- A Keenetic router with Entware and SSH access to it (usually port 222).
- 128 MB of RAM or more. Tested on Keenetic Viva KN-1910 (128 MB, KeeneticOS
  5.1.10 and 5.2.2); the required packages exist for all Keenetic CPUs, see
  [“CPUs and models”](docs/en/settings.md#cpus-and-models).
- The KeeneticOS “Proxy client” component, for the Proxy0 connection.
- A VLESS server with REALITY or TLS: a `vless://…` link to it or a provider
  subscription with such servers.
- Internet access on the router during installation. The installer installs the rest
  (`lighttpd`, `lua5.4`, `flock`, `curl` and, if needed, Xray itself).

## Installation

Log in to the router over SSH and run:

```sh
opkg update && opkg install curl
cd /opt/tmp && curl -fsSL https://github.com/oushenview/keenetic-entware-xray-panel/archive/refs/heads/main.tar.gz | gzip -dc | tar -xf - && sh keenetic-entware-xray-panel-main/install.sh --lang en
```

If the router cannot download the archive itself, you can
[copy it from a computer](docs/en/install.md#if-the-router-cannot-download-the-archive).

The installer asks for the panel language (without `--lang`) and the password, and
offers to install Xray if it is not there yet. At the end it shows the panel address,
usually **`http://192.168.1.1:8088/`**; the panel opens only from the home network.
Installer options are described in
[docs/en/install.md](docs/en/install.md#installer-options).

## First setup

1. The “Config” tab → paste the `vless://…` link → “Apply”. If you have a provider
   subscription, use the “Servers” tab → the subscription link → “Connect”.
2. In the Keenetic web interface, add a SOCKS5 proxy connection to `127.0.0.1:1080`
   (this is Proxy0) and choose which devices go through it.
3. “Status” → “Check the tunnel”.

A detailed walkthrough, including UDP and policies, is in
[docs/en/setup.md](docs/en/setup.md).

## Updating and removing

- To update the panel, use the button on the “Updates” tab, or unpack the new version and
  run `sh install.sh` again: the settings and the password are kept.
- To remove the panel: `sh /opt/share/xray-panel/uninstall.sh`; together with Xray:
  `sh /opt/share/xray-panel/uninstall.sh --all`.

More details, including a clean reinstall, are in [docs/en/install.md](docs/en/install.md).

## Documentation

- [First setup](docs/en/setup.md): the Xray core, the server link, Proxy0 in Keenetic
- [User guide](docs/en/manual.md): every tab and button, the subscription and failover,
  updates, the watchdog, the diagnostic report, the language
- [Installing, updating and removing](docs/en/install.md)
- [Settings](docs/en/settings.md): `panel.conf`, the language, routers with 128, 256
  and 512 MB
- [Troubleshooting](docs/en/troubleshooting.md)
- [Checking on the router](docs/en/checklist.md)
- [How it works](docs/en/how-it-works.md) · [For developers](docs/en/development.md) ·
  [Changelog](CHANGELOG.en.md)

## License

[MIT](LICENSE)
