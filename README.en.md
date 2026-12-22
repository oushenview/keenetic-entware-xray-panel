# keenetic-entware-xray-panel

[Русский](README.md) · **English**

A lightweight web panel for managing **Xray** on **Keenetic** routers with **Entware**
and the built-in proxy connection **Proxy0**. It works from a phone or a computer,
without internet access (all files are on the router, no external CDNs), and uses
almost no memory: when idle, only a small web server and a watchdog are running.

- Paste a `vless://…` link, and the panel builds the config and applies it. If Xray
  does not work with the new config, the panel restores the previous one by itself.
- VPN provider subscription: server list, one-click switching, term and traffic.
  If a server stops responding, the panel switches to a working one by itself.
- Status of Xray, Proxy0 and the server, a tunnel check, the Xray log.
- One-click installation and upgrade of the `xray-core` core, also with automatic
  rollback.
- A watchdog restarts Xray if it crashes or does not start after a power outage.
- A diagnostic report without secrets, for asking for help.
- The interface, messages and installer are in Russian and English (the RU/EN button).

> [!WARNING]
> **Do not run `opkg upgrade` without a package name.** It overwrites
> `/opt/etc/init.d/S24xray` with a version without memory limits, and the router may
> start to hang. Upgrade the core with the button in the panel or with
> `opkg upgrade xray-core`, and other packages one by one, by name.
> [More details](docs/en/manual.md#do-not-upgrade-all-packages-at-once).

## Requirements

- A Keenetic router with Entware and SSH access to it (usually port 222).
- 128 MB of RAM or more. Tested on Keenetic Viva KN-1910 (128 MB); the required
  packages exist for all Keenetic CPUs, see
  [“CPUs and models”](docs/en/settings.md#cpus-and-models).
- The KeeneticOS “Proxy client” component, for the Proxy0 connection.
- A VLESS server with REALITY or TLS: a `vless://…` link to it or a provider
  subscription with such servers.
- Internet access on the router during installation. The installer installs the rest
  (`lighttpd`, `lua5.4`, `flock`, `curl` and, if needed, Xray itself).

## Installation

While the repository is private:

1. On the repository page, click **Code → Download ZIP**.
2. Copy the archive to the router into `/opt/tmp`, with WinSCP (port 222) or with
   `scp -P 222 keenetic-entware-xray-panel-main.zip root@192.168.1.1:/opt/tmp/`.
3. Log in to the router over SSH and run:

   ```sh
   cd /opt/tmp
   unzip -o keenetic-entware-xray-panel-main.zip
   sh keenetic-entware-xray-panel-main/install.sh --lang en
   ```

When the repository becomes public, a single command will do:

```sh
opkg update && opkg install curl
cd /opt/tmp && curl -fsSL https://github.com/OushenView/keenetic-entware-xray-panel/archive/refs/heads/main.tar.gz | gzip -dc | tar -xf - && sh keenetic-entware-xray-panel-main/install.sh --lang en
```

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

- To update the panel, unpack the new version and run `sh install.sh` again:
  the settings and the password are kept.
- To remove the panel: `sh /opt/share/xray-panel/uninstall.sh`; together with Xray:
  `sh /opt/share/xray-panel/uninstall.sh --all`.

More details, including a clean reinstall, are in [docs/en/install.md](docs/en/install.md).

## Documentation

- [First setup](docs/en/setup.md): the Xray core, the server link, Proxy0 in Keenetic
- [User guide](docs/en/manual.md): every tab and button, the subscription and failover,
  the watchdog, the diagnostic report, the language
- [Installing, updating and removing](docs/en/install.md)
- [Settings](docs/en/settings.md): `panel.conf`, the language, routers with 128, 256
  and 512 MB
- [Troubleshooting](docs/en/troubleshooting.md)
- [Checking on the router](docs/en/checklist.md)
- [How it works](docs/en/how-it-works.md) · [For developers](docs/en/development.md) ·
  [Changelog](CHANGELOG.en.md)

## License

[MIT](LICENSE)
