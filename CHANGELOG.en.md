# Changelog

[Русский](CHANGELOG.md) · **English**

## 1.4.0 — 2026-12-04

- **English.** The interface, panel messages and errors, operation and watchdog logs,
  the installer, removal, password change and startup scripts are in Russian and
  English. The language is switched with the `EN` / `RU` button at the top of the panel
  and is shared by all devices; the installer asks for it on first installation (or use
  `--lang ru|en`). Russian stays the default language: nothing changes after an update.
- English documentation is in `docs/en/`, the README in `README.en.md`.
- The message about a failed restart referred to a section with the wrong name; it now
  names the “Xray log” section, as it is called in the panel.
- `install.sh --clean` no longer loses the mark that the installer disabled the system
  lighttpd autostart: removing the panel still tells you how to turn it back on.
- Tested on the router: switching servers, the Xray watchdog, failover (including not
  switching when the router has no internet), `install.sh --clean`, `uninstall.sh --all`.

## 1.3.0 — 2026-12-04

- **VPN provider subscription**: a new “Servers” tab. Paste the subscription link, and
  the panel shows the server list, the term and traffic (if the provider reports them)
  and keeps the list up to date. A server is connected with one button, with a check and
  automatic rollback. The subscription link is never shown and never written to logs.
- **Failover.** If sites do not open through the current server while the router has
  direct internet access, the panel tries the subscription servers in order and keeps
  the first working one; if none works, it restores the previous one. At most 3 switches
  per hour; servers can be excluded from auto-pick. Settings `FAILOVER_INTERVAL`,
  `DIRECT_CHECK_URL`, `SUB_USER_AGENT`.
- Fragmentation for subscription servers is chosen by transport: off for XHTTP, on for
  the others; it can be changed in the “Connect” window.
- Warnings about the end of the subscription term and traffic, also on the “Status”
  tab.
- Diagnostic report: a section about the subscription; the addresses of its servers are
  masked.

## 1.2.0 — 2026-12-04

- **Xray watchdog.** If Xray crashes, the panel restarts it by itself within
  1–2 minutes, but at most 3 times per hour. The watchdog does not touch Xray stopped
  with the `stop` command. Setting `WATCHDOG_INTERVAL`.
- **Full removal**: `uninstall.sh --all` removes the panel together with Xray, its
  config and the packages the installer installed. Someone else’s `S24xray` and packages
  that were installed before the panel stay.
- **Clean reinstall**: `install.sh --clean` (with `--keep-xray-config`, the Xray config
  is kept).
- **Diagnostic report**: a button on the “Status” tab. Versions, memory, state and the
  ends of the logs in one text, without secrets and with the server address masked.
- **Routers with 256 and 512 MB of memory.** The Xray limits (`GOMEMLIMIT`, `GOGC`) are
  picked by memory size. The “Status” tab shows the memory class and the limits from the
  startup script.
- The SOCKS port check also works on big-endian MIPS (`mipssf-k3.4`).
- The installer installs only the missing packages: when the panel is updated, opkg does
  not touch the ones already installed (previously `opkg install` could upgrade them),
  and no internet access is needed.
- The documentation is split into sections in `docs/`; the README has only the essentials.

## 1.1.0 — 2026-12-03

- Installing the Xray core from scratch: the “Install the core” button, an installer
  question or `install.sh --with-xray`. Only the `xray-core` package and the `S24xray`
  startup script with memory limits are installed; an existing script is not changed;
  a core that does not run on the router is removed.
- Instructions for setting up Proxy0 in Keenetic, including UDP.

## 1.0.1 — 2026-12-03

Fixes after testing on the router:
- restoring the previous config works with a real Xray (it does not read
  `config.json.bak`, so the check goes through a temporary copy);
- the log watchdog can be turned off (`LOG_GUARD_INTERVAL=0`);
- for `xhttp` links, a hint to turn fragmentation off if the tunnel does not work;
- a false warning about “additional outbounds” was removed.

## 1.0.0 — 2026-12-03

The first version: Xray and Proxy0 status, a tunnel check, switching the server with
a `vless://` link and upgrading the core with automatic rollback.
