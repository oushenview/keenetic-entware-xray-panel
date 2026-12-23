# Changelog

[Русский](CHANGELOG.md) · **English**

## 1.7.0 — 2026-12-23

- **The router stays available remotely even if the KeenDNS cloud does not respond
  directly.** This cloud is how you connect to a router without a public address: over SSTP
  or to its web interface. Once a minute the panel checks that the router is connected to
  it. If there is no direct connection but the tunnel works, the panel sends it through the
  VPN, and when the direct path opens again, puts everything back. Keenetic settings do not
  change.
- **Router DNS goes through the VPN too when needed.** When the router's DNS servers do not
  respond directly or do not resolve all names, requests to them go through the tunnel. The
  panel remembers the addresses of VPN servers set by name in advance, so the tunnel stays up
  without DNS.
- **The “Remote access” card on the “Status” tab.** It shows whether the router is visible
  from outside and which way its connections to the cloud and DNS go. The “Check from
  outside” button checks this right away.
- **The panel switches back to the selected server.** Before, the tunnel stayed on a spare
  server forever after a failure. Now, when the server you selected works again for
  10 minutes in a row, the panel checks it without touching the tunnel and switches back.
  If the server comes and goes, the panel waits longer. You can turn this off on the
  “Servers” tab or choose to stay on the spare server.
- **A check that the router is ready to run unattended.** The “Check readiness” button on the
  “Status” tab shows what would keep the router from restoring the connection by itself when
  nobody is around, in the panel and KeeneticOS settings, and what to do about it.
- **The router clock is right even without time servers.** After a power outage the router
  does not know the date, and if the time servers do not respond, the subscription is not
  updated and some VPN servers do not connect. Now the panel takes the time from an ordinary
  website.

## 1.6.0 — 2026-12-23

- **Failover finds a working server in a large subscription too.** The panel used to try up
  to 8 servers one by one, restarting Xray for each. Now it first finds out which addresses
  respond, checks servers in groups next to the running tunnel and switches once, to a server
  that has already been checked. This usually takes less than a minute. Servers in the same
  country are tried before the others.
- **The search does not stop.** The panel used to give up after three attempts within an
  hour. Now, if there is no working server, it updates the subscription and searches again,
  with pauses of up to half an hour, until the tunnel works.
- **The panel notices servers that do not pass data.** Sometimes a server responds, but the
  connection stalls after the first kilobytes, and sites do not open. This is now checked
  during a search, by the “Check the tunnel” button and once an hour.
- **Fragmentation is chosen automatically.** During a search each server is checked both
  with it and without it.
- **The “Find a working server” button.** It starts the same search right away, even when
  failover is turned off.
- **Favorite servers.** Mark a server with a star: it moves to the top of the list, and the
  panel tries it before the others. You can let the panel choose only from favorites.
- **Search and filter in the server list.** By name, address and country. The list now holds
  up to 1000 servers and is shown in parts, and the section headings that a provider adds to
  the subscription are no longer treated as servers.
- **Your own servers next to the subscription.** You can add `vless://` links to the same
  list: subscription updates do not touch them, and failover chooses from them too. It also
  works without a subscription. A server applied on the “Config” tab is added to the list
  automatically.
- **Wrong time on the router does not get in the way of checks.** After a power outage the
  clock is behind until the router learns the exact time, and site certificates look invalid
  to it. The panel no longer takes this for a lost connection.

## 1.5.0 — 2026-12-22

- **The panel is updated with a button.** The “Core” tab is now called “Updates”: one
  button checks the panel, the Xray core and the packages. A new version is first
  checked on your router, then replaces the previous one, and if the panel does not
  respond after that, the previous version comes back by itself. The settings, password
  and subscription stay. The same over SSH: `sh /opt/share/xray-panel/scripts/update.sh`.
- **An update survives a power outage.** If the power goes out while the files of the
  panel or packages are being replaced, everything returns to the previous version when
  the router starts, and the “Status” tab tells you about it.
- **You can go back to the previous panel version.** It is kept nearby; the button is on
  the same tab.
- **The panel packages are upgraded together.** `lighttpd` does not work with modules of
  another version, and `curl` does not work with an old `libcurl`, so upgrading them one
  by one was risky. Now the panel downloads all the packages first, saves the previous
  ones, installs the new ones and checks both itself and other programs that need the
  same libraries. If something does not work, it restores the previous ones.
- **The panel learns about new versions itself.** Once a day the watchdog downloads the
  description of the latest release (a couple of kilobytes) and shows it on the “Updates” tab.
  It never installs anything by itself. To turn it off: `UPDATE_CHECK_HOURS=0` in
  `panel.conf`.
- **Ready for future Xray versions.** Core versions after 26.11.9 do not understand the
  old way the server is written in `config.json` (`settings.vnext`). The panel now writes
  the config the new way and converts an old one itself: when upgrading the core, on
  a restart and from the watchdog. The server and settings do not change.
- **A new core is also checked in practice.** If sites opened through the tunnel before
  the core upgrade but do not open with the new core, the panel restores the previous one.
- **The installer rolls back too.** `install.sh` no longer stops the panel until it has
  checked the new version, and restores the previous one if the new one does not work.
- **A third-party package source does not get in the way.** If `opkg update` could not
  update only a third-party source while the Entware lists were updated, the panel goes on.
- **Advice in the documentation is fixed.** `lighttpd` must not be upgraded separately
  from its modules: the panel web server would not start after that.

## 1.4.1 — 2026-12-22

Fixes after two and a half weeks on a router that sometimes loses power.

- **After the router booted, subscription auto-update and failover did not work.**
  KeeneticOS starts services at boot with the `LD_BIND_NOW=1` variable, and `curl` does
  not start with it if its `libcurl` library is older, although it works over SSH. The
  panel reported “curl is not installed” and “the router has no internet”. Now it clears
  this variable, and the installer checks `curl` and upgrades its library if needed. If
  `curl` still does not start, the panel says so and suggests the command.
- **Logs no longer fill up with repeats.** “The router has no internet” is written once
  for the whole outage, and one more line appears when the internet is back: how long it
  was down.
- **The watchdog starts Xray if it did not start when the router booted.** Before, this
  looked like the `stop` command, and the watchdog did not step in. If a restart does
  not help either, it tries again, within the same 3 times per hour.
- **Damaged files are restored from the backup.** If Xray does not start because a power
  outage damaged `config.json` or the core, the watchdog restores the previous config
  (the damaged one stays as `config.json.failed`) or the previous core and shows
  a warning about it on the “Status” tab.
- The config, the core, the subscription and the startup script are written to the drive
  right away (`fsync`): a sudden power loss does not leave an empty file in their place.
- The core check recognizes an empty file; before, it was considered working.
- New warnings on the “Status” tab: the subscription has not been updated for a long
  time; the core does not start; the Entware drive is read-only or has file system
  errors.
- The diagnostic report shows how long the router has been up, the state of the drive
  and the `curl` and `libcurl` versions.
- Documentation: the
  [“After a power outage”](docs/en/troubleshooting.md#after-a-power-outage) section;
  `curl` must be upgraded together with `libcurl`.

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
