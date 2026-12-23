# User guide

[Русский](../manual.md) · **English**

The panel opens at the address the installer showed, usually
**`http://192.168.1.1:8088/`**, and only from the home network. You sign in with the
login and password you set during installation. On a phone you can add the panel to
the home screen (“Add to Home Screen” / “Install app”).

At the top are the overall state (“Xray is running”, “Xray without a port”, “Xray is
stopped”), the [language](#language) button (`EN` / `RU`) and the theme button
(light, dark or the system one). Sections: [Status](#status), [Servers](#servers),
[Config](#config), [Updates](#updates). Below that: [background operations](#background-operations),
the [watchdog](#watchdog), the [diagnostic report](#diagnostic-report), the
[interface language](#language) and why you
[should not upgrade all packages at once](#do-not-upgrade-all-packages-at-once).

## Status

Warnings appear above the cards when the panel notices something: the core is not
installed or does not start, there is no startup script or it has no memory limit,
there are extra `*.json` files next to `config.json`, the core is too old for
fragmentation, Xray keeps crashing, the [watchdog](#watchdog) has restored the config
or the core from the backup, the [subscription](#subscription) is running out of time
or traffic or has not been updated for a long time, [failover](#failover) does not work
or has not found a working server yet, the router is
[not visible from outside](#remote-access) or its DNS servers do not respond, the Entware
drive has errors. Each warning says what to do.

### Xray

- The core **Version**, the **PID**, how long Xray has been running (**Uptime**) and
  how much **Memory** it uses (the peak in parentheses).
- **SOCKS port**: whether Xray is listening on `127.0.0.1:1080`. Proxy0 connects to
  this port: if it is not listening, the tunnel does not work.
- **Memory limit**: `GOMEMLIMIT` and `GOGC` from the `S24xray` startup script. If they
  do not match the recommendation for this router, a hint is shown next to them
  (see [“Router memory”](settings.md#router-memory-128-256-and-512-mb)).
- **Watchdog**: whether it is watching Xray and when it last restarted it
  (see [“Watchdog”](#watchdog)).
- The **“Restart Xray”** button.

### Tunnel

The state of the Proxy0 proxy connection in KeeneticOS: whether it is connected, its
address, how long it has been up. The panel only reads this data (through `ndmc`):
it does not change Keenetic settings.

### Check the tunnel

The “Check the tunnel” button (up to 20 seconds) requests the external IP address and
a test page in two ways: through the Proxy0 interface, the same way devices do, and
directly through the Xray SOCKS port. It also downloads 64 KB to make sure that data
passes through the server too. By comparing the results, the panel tells you where the
problem is:

| Result | What it means and what to do |
|---|---|
| “The tunnel works: external IP …” | everything is fine; this is the IP of your server |
| “Xray is not running” | restart Xray; the reason it stopped is in the log |
| “…traffic does not pass through Proxy0” | Xray and the server are fine, the problem is Proxy0: check that the connection is turned on in the Keenetic web interface |
| “Traffic goes through Proxy0, but the direct SOCKS check failed” | look at the Xray log |
| “Xray cannot reach the server” | check the link and the server itself, look at the Xray log |
| “The tunnel responds, but data does not get through the server” | connections through this server stall after the first kilobytes; choose another one: the [“Servers”](#servers) tab, the “Find a working server” button |

`ping` does not work through Proxy0, and that is not a fault: SOCKS5 does not carry
ICMP. That is why the panel checks the tunnel with ordinary HTTPS requests.

### Server

The server from the current config: address and port, protocol, SNI, fingerprint,
flow, fragmentation, and if it is in the [server list](#servers), its name too.
The UUID is masked (`1111…5555`), and REALITY keys are not shown at all. Below is
when the previous config was saved; if there is a backup, the “Restore the previous
config” button is here too.

### Remote access

Whether the router is visible from outside and which way its own connections go: to the
KeenDNS cloud (CrazeDNS on Netcraze) and to DNS servers. This cloud is how you connect to
a router without a public address, over SSTP or to its web interface. How to prepare
everything is described in [“First setup”](setup.md#5-remote-access).

Devices go online through the VPN, but the router itself goes directly. So if the cloud or
the DNS servers do not respond directly, the router drops out of sight even while the VPN
works. Once a minute the panel checks these connections and, if needed, sends them through
the VPN. The router is usually visible again in 3–5 minutes.

- **Name** is the router's KeenDNS name; **Checked** is when the panel last made sure the
  router is visible: it checks this from the internet, through the VPN.
- **KeenDNS cloud** and **Router DNS**: “direct” or “through the VPN”.
- **“If the direct path does not work, use the VPN”**: without this mark the panel does not
  watch the router's connections.
- The **“Check from outside”** button checks right now.

The connections return to the direct path by themselves when it has been open for about an
hour and nobody is connected through the cloud. The panel does not change Keenetic
settings: everything it has done for this disappears after a reboot or when the panel
stops.

If the VPN server is set by name rather than by IP address, it cannot be reached without
DNS. So the panel remembers the addresses of the servers from the [list](#server-list) in
advance, within a few minutes after the list changes, and uses them while DNS does not
respond or does not resolve these names.

### Unattended operation

The **“Check readiness”** button (up to 10 seconds) shows what would keep the router from
restoring the connection by itself when nobody is around. It is useful when the router is
far away or you are leaving for a long time. The panel looks at:

- whether Xray and the watchdog will start after a power outage and whether the Entware
  drive is fine;
- whether there is anything to switch to: whether [failover](#failover) is on, whether
  there are spare servers with other addresses, whether the subscription is about to
  expire;
- whether the router has a KeenDNS name and is visible from outside, whether the SSTP
  server is on and has a user, whether DNS can go through the VPN if needed, whether the
  addresses of the VPN servers are remembered;
- KeeneticOS settings: whether Proxy0 is on and not above the internet connection, whether
  there are devices in the policy with it, which sites the router uses to check the modem,
  whether KeeneticOS updates itself.

What needs fixing comes first, then the notes: each says what to do and where. The rest is
collected in the “Fine” line. The panel only reads the settings and changes nothing.

### Router

- RAM and swap. The memory bar turns yellow when less than 24 MB is free and red
  when less than 16 MB is free.
- **Memory class**: which limits the panel recommends for Xray on this router.
- The Xray log size and the panel version.
- The **“Diagnostic report”** button (see [below](#diagnostic-report)).

### Xray log

The last 150 lines of the Xray log (`/tmp/opt-xray.log`); UUIDs, keys and links in
it are hidden. “Refresh automatically” refreshes the log while the page is open;
“Clear” erases it. The log is kept in RAM and is trimmed when it grows beyond
512 KB.

## Servers

The list of servers from the VPN provider [subscription](#subscription) and of those
[you have added](#your-own-servers). The panel keeps the subscription up to date by
itself and, if the current server stops responding,
[switches to a working one](#failover).

### Subscription

Copy the subscription link from the provider’s account page or bot (the same one you
paste into apps like v2rayN, Happ or Streisand; it starts with `https://`), paste it
and click “Connect”. The panel understands subscriptions in the common format: a list
of links, as plain text or in base64. VLESS servers are supported, the same ones as on
the [“Config”](#by-link) tab, up to 1000 in the list. Servers with other protocols
(Trojan, Shadowsocks, VMess, Hysteria) are skipped, and the panel says how many there
were.

The subscription link is like a password: anyone who has it gets your servers. The
panel keeps it only on the router (in a file with `600` permissions), does not show it
in the interface and does not write it to logs or to the diagnostic report. After
“Connect”, the field is cleared.

The “Subscription” card shows the name, the provider’s site (only the site name),
when the list was updated and when it will be updated again and, if the provider
reports them, the term, traffic, announcements and a support link. 3 days before the
term ends and when 90% of the traffic is used, a warning appears, here and on the
“Status” tab.

The list is downloaded through the tunnel or, if that fails, directly. It is updated
as often as the provider recommends: usually every 12 hours, at most once an hour and
at least once a week. If the download fails, the panel keeps the previous list, shows
the error and tries again in 15 minutes; if it keeps failing for more than a day,
a warning also appears on the “Status” tab. Buttons:
- “Update the list”: download it now;
- “Change the link”: if the provider gave you a new one;
- “Delete”: remove the list; the current server keeps working, and your own servers
  stay.

### Your own servers

“Add your own servers by links”: paste `vless://…` links, one per line (up to 50
servers in total). They are kept on the router separately from the subscription:
updating or deleting it does not touch them. Such servers are useful as reserves, in
case the subscription ends or its site is not available, and also if you have no
subscription at all.

A server that you apply by a link on the “Config” tab also gets into this list, unless
you clear the “Also add the server to the list” checkbox there. To remove a server from
the list, click “✕”.

### Server list

Each server shows its name, address, transport and security; the current one is
marked “current”. “Connect” switches Xray to that server. This is an ordinary
[config apply](#applying-and-automatic-rollback): with a check, a backup of the
previous config and automatic rollback. The tunnel is interrupted for a few seconds,
and after the switch the panel checks by itself whether sites open.

In a long list the current server and favorites come first, and above it there is
a search by name, address or country (for example, `germ lte`) and a filter: favorites,
your own servers, one country. The panel recognizes the country by the flag in the
server name.

Marks next to a server:
- **★ (favorite)**: the server is at the top of the list, and during failover the panel
  tries it before the others;
- **“auto-pick”**: the panel may pick this server by itself during failover. Clear the
  mark for servers that do not suit you: for example, those with higher traffic costs or
  in an inconvenient country.

In the confirmation window you can turn fragmentation on or off. By default it is on,
and for servers with the XHTTP transport it is off: it sometimes gets in the way of
that transport. A choice made for one server does not carry over to others. The
fragmentation parameters are taken from the current config. If a server does not work,
click “Reconnect” next to it and change the checkbox.

If the provider has changed the settings of the current server (port, key and so on),
“settings changed” appears next to it, and its button becomes “Update”. Until you
click it, the old settings are used.

### Failover

The “Automatically” card. Every 2 minutes the panel checks whether sites open through
the current server, and once an hour whether data passes through it: sometimes a server
responds to short requests, but the connection stalls after the first kilobytes. If two
checks in a row fail, the panel looks for a working server:
1. It finds out whether the router itself has internet access: it opens a site directly,
   bypassing Xray, and if that fails, checks whether at least one server from the list
   responds. If not, the server is not the problem, and nothing is changed. The watchdog
   log gets two lines: that there is no internet and, when it is back, how long it was
   down.
2. It opens connections to the addresses of all servers at once (up to 64) to find out
   which of them respond.
3. It checks servers in groups of 8, starting with those that responded. For this,
   a second, temporary Xray runs for a short time next to the working one, and a small
   file is downloaded through each server, with fragmentation and without it (for XHTTP,
   only without it). The tunnel stays on the current server all this time.
4. It switches Xray to the server it has found and checks once more that sites open. The
   previous config is saved as a backup.
5. If there is no working server, it updates the subscription (at most once every half
   an hour and if auto-update is on) and tries again. If there is still none, the config
   stays the same, and the search is repeated: the first time almost at once, then with
   pauses from 5 minutes to half an hour, until the tunnel works.

The order is: the current server (sometimes it is enough to turn fragmentation on or
off), favorites, servers in the same country, the rest; servers in Russia come last. If
the panel is already on a spare server, the one you selected comes first. One search checks
up to 24 servers, and the next one starts with the same best ones and goes on with those
that have not been reached yet. With “Choose only from favorites” the panel tries only them
and the current one.

A search usually takes less than a minute, and if there are no working servers, up to three
minutes.

The **“Find a working server”** button starts the same search right away, even when
failover is turned off. If the current server is fine, the panel stays on it.

Failover does not work:
- if the current server is not in the list: connect a server from the list or add the
  current one to it by a link;
- if the current config has manual settings (your own routing rules, extra outbounds):
  they would be lost when switching;
- if there is nothing to switch to: there are no other servers with the “auto-pick”
  mark;
- during panel operations: the check waits.

Recent events are shown in the “Automatically” card and in the watchdog log, and if
there is no working server yet, the “Status” tab says so too.

The check every 2 minutes is one small HTTPS request through the tunnel, about 6 KB:
roughly 130 MB a month. The hourly check adds about 50 MB a month. A search uses up to
a few megabytes. To check less often or not to check the amount of data, use the
`FAILOVER_INTERVAL` and `DATA_CHECK_URL` settings
(see [“Settings”](settings.md#panelconf)). If failover is turned off or cannot work,
there are no checks.

### Switching back to the selected server

The server you connected yourself is the selected one for the panel, and the one found by
failover is a spare. While the tunnel is on a spare server, the top of the “Servers” tab
and the “Server” card on the “Status” tab say so.

Every 5 minutes the panel checks whether the selected server responds, with one short
connection that bypasses the tunnel. If it responds for 10 minutes in a row, the panel
checks it for real, as during a search, without touching the tunnel, and switches back with
the same fragmentation as before. If the server does not work, the spare one stays, and the
next attempt comes later: in 20 minutes, 40 and so on, up to 6 hours.

Switching interrupts connections for a few seconds, so the panel does not chase a server
that comes and goes: if it did not last a day after the switch back, next time the panel
waits longer: 40 minutes, then almost 3 hours, and a day at most.

If the spare server is in Russia, while the selected one was in another country and is
silent, every half an hour the panel also checks the other servers and moves to the first
working one outside Russia.

The notice has two buttons: **“Switch back now”** and **“Stay on the spare server”**, which
makes it the selected one. The same happens when you connect any other server yourself. To
turn this off, clear “Switch back to the selected server” in the “Automatically” card, or
clear “auto-pick” for a single server.

## Config

The Xray config can be set with a link or as full JSON. In both modes, “Check” only
checks it (`xray run -test`), and “Apply” changes the config on the router, with
automatic rollback.

### By link

1. Paste the `vless://…` link into the “Server link” field: the panel parses it right
   away (or click “Parse the link”) and shows what you will get: name, address,
   transport, security, SNI, fingerprint, flow. If something is wrong with the link,
   it warns you.
2. **Fragmentation (finalmask)** splits the TLS ClientHello into parts. This helps
   when the provider blocks connections by site name (SNI). It is on by default:
   packets `tlshello`, part length `10-20`. It needs core 26.3.27 or newer. With the
   `xhttp` transport (especially through a CDN), fragmentation sometimes gets in the
   way of the connection: the panel gives a hint; if the tunnel does not work, turn it
   off.
3. “Check”, then “Apply”. The “Also add the server to the list” checkbox saves the
   server on the [“Servers”](#your-own-servers) tab as well: without that, failover does
   not work with it.

The panel understands VLESS links with REALITY or TLS security and the TCP (RAW),
XHTTP, WebSocket, gRPC and HTTPUpgrade transports. mKCP, QUIC, HTTP/2 and Hysteria
are not supported. Xray 26 and newer does not accept a link without security
(`security=none`) to a public address, and the panel says so right away.

From the link, the panel builds a config with all the settings the router requires:
- the SOCKS inbound `127.0.0.1:1080` with UDP, which Proxy0 connects to;
- blocking of local addresses (`127.0.0.0/8`, `169.254.0.0/16`, `::1/128`), so that
  the router itself cannot be reached through the tunnel;
- a log without an entry for every connection, which saves memory;
- no geoip and geosite databases: they take tens of megabytes, and a router with
  128–256 MB does not have enough memory.

### JSON

For those who edit `config.json` by hand: “Load the current one”, edit, “Check”,
“Apply”. Before applying, the panel checks the required rules (the SOCKS inbound
`127.0.0.1:1080` with UDP, blocking of local addresses, no geoip or geosite), and then
Xray checks the config itself.

### Applying and automatic rollback

“Apply” is a [background operation](#background-operations) with five steps:
1. a check of the new config (`xray run -test`);
2. a backup of the current config (`config.json.bak`);
3. replacing the config;
4. restarting Xray;
5. a check that Xray is alive and listening on `127.0.0.1:1080`.

If any step fails, the panel restores the previous config by itself and starts Xray
again.

### Config backup

“Restore the previous config” swaps the current config and the backup, with the same
check and automatic rollback. Click it again to swap them back.

## Updates

The “Check for updates” button checks everything at once: whether there are new versions
of the panel, the Xray core and the packages the panel runs on. It only checks (the
package lists are updated for that, `opkg update`); you install the updates yourself,
with the buttons in the cards below.

The panel also learns about its own new versions by itself, once a day: a dot then
appears next to the tab name. To turn this off, set `UPDATE_CHECK_HOURS=0` in
[`panel.conf`](settings.md#panelconf).

### Panel

- **“Update the panel”** appears when a new version is out; what is new in it is shown
  above the button. The panel:
  1. downloads the archive (through the tunnel, or directly if that fails) and verifies
     its checksum;
  2. checks the new version on your router while the previous one keeps running;
  3. stops for a few seconds, replaces the files and starts again;
  4. makes sure the new version responds. If it does not, restores the previous one.

  Xray does not stop meanwhile, and the tunnel works. The settings, password and
  subscription stay. After the update, the page reloads by itself.
- **“Go back to version X”** swaps the current and the previous versions. The same button
  takes you back again. If the previous version is older than 1.5.0, it has no update
  buttons yet; the way back from it is a command over SSH:
  `sh /opt/share/xray-panel.old/.saved/S85xray-panel swap`.

If the power went out during the update, the previous version comes back when the router
starts, and the “Status” tab shows a warning for a day. You can do the same over SSH, see
[“Updating the panel”](install.md#updating-the-panel).

### Panel packages

The Entware programs the panel runs on: the `lighttpd` web server with its modules,
`lua5.4`, `flock`, `curl` and their libraries. Upgrading them one by one is risky:
`lighttpd` does not start with modules of another version, nor `curl` with an old
library, and `opkg` itself does not watch for that. The “Upgrade the packages” button:
1. first downloads all the new packages, so a lost connection breaks nothing;
2. saves the files of the previous packages (Entware no longer has the previous
   versions);
3. installs the new ones, checks that the programs start and restarts the panel;
4. also checks your other programs that need these libraries (for example, `socat` or
   `dig`): whether the new versions have everything they use;
5. if something does not work, restores the previous ones. If the power went out, the
   same happens when the router starts.

The upgrade takes about a minute. For a few seconds of it the new files are still being
written to the USB drive, and a program that needs them (for example, `curl` in your own
script) may fail to start at that moment. Programs that are already running, Xray
included, are not affected.

The panel does not touch other packages, including the base of Entware (`libc`,
`busybox`, `opkg`): all programs need it at once.

### Xray core

- **Installed**: the core version and whether it supports fragmentation.
- **“Upgrade the core”** upgrades only the `xray-core` package, with automatic
  rollback:
  1. checks that there is enough space on `/opt` (128 MB, the `UPGRADE_MIN_FREE_MB`
     setting);
  2. saves a copy of the current core (`/opt/sbin/xray.bak`);
  3. installs the upgrade: `opkg --tmp-dir /opt/tmp upgrade xray-core` (temporary
     files go to the USB drive, not to RAM);
  4. if opkg overwrote `S24xray` or `config.json`, puts yours back;
  5. checks the config with the new core, restarts Xray and watches it for 15 seconds.
     If sites opened through the tunnel before the upgrade, checks that they still do.

  If the new core does not work, the panel restores the old one. During the upgrade,
  the tunnel is interrupted for about half a minute.

Core versions after 26.11.9 do not understand the old way the server is written in
`config.json` (the `settings.vnext` section). If a new core rejects the config because of
it, the panel converts it to the new form by itself: the server and all the settings
stay the same, only the form changes.

### Core backup

- “Switch back to it”: the current and the backup cores are swapped, and Xray restarts
  (with a check and automatic rollback).
- “Delete the backup”: free up space on the USB drive.

### If there is no core

There is a “The Xray core is not installed” card with the “Install the core” button at
the top of the tab, see
[“First setup”](setup.md#1-the-xray-core-and-the-startup-script).

## Background operations

Applying and restoring a config, restarting Xray, installing, upgrading and restoring
the core, updating the panel and its packages, downloading the subscription and looking
for a working server run in the background, one at a time. The operation window shows
the steps and a detailed log. You can close the page or turn off the phone screen: the
operation finishes or rolls back, and the next time you open the panel, it shows the
result. While an operation runs, the buttons that change something on the router are
unavailable.

## Watchdog

A background process of the panel checks every minute that Xray is alive and listening
on the SOCKS port. If Xray has crashed, the watchdog restarts it within 1–2 minutes:
it waits for two failed checks in a row so as not to react to a random glitch. The
“Watchdog” row in the Xray card shows whether it is watching and when it last
restarted Xray.

The watchdog also starts Xray if it did not start when the router booted. If
a restart does not help, it checks whether a power outage damaged the files and
restores the backup:
- a `config.json` that Xray does not accept is replaced with the previous config
  (`config.json.bak`), possibly with a different server. The damaged file stays next to
  it as `config.json.failed`;
- a core that does not start is swapped with `xray.bak` (this copy appears after a core
  upgrade from the panel).

A warning about it stays on the “Status” tab for a day.

What the watchdog does not do:
- it does not touch Xray stopped with `/opt/etc/init.d/S24xray stop`: that is not
  a crash;
- it does not interfere with operations: while a config is being applied or the core
  upgraded, it waits;
- it does not restart endlessly: after 3 restarts within an hour it stops and shows
  the “Xray keeps crashing” warning. The reason is in the Xray log (often a lack of
  memory or an error in the config). Fix it and click “Restart Xray”: as soon as Xray
  works, the watchdog starts watching again.

The same process makes sure the Xray log does not take up all the RAM, updates the
[subscription](#subscription) on schedule, checks the tunnel for
[failover](#failover), watches the router's connections to the
[cloud and DNS](#remote-access) and once a day finds out whether a new
[panel version](#updates) is out. Check intervals and turning checks off are described in
[“Settings”](settings.md#panelconf) (`WATCHDOG_INTERVAL`, `LOG_GUARD_INTERVAL`,
`FAILOVER_INTERVAL`, `UPLINK_INTERVAL`, `UPDATE_CHECK_HOURS`).

## Diagnostic report

“Status” → the “Router” card → “Diagnostic report”. The panel collects everything
needed to understand a problem into one text:
- the router model, the KeeneticOS version, the CPU and the Entware architecture;
- how long the router has been up, the state of the Entware drive, the versions of
  `curl` and its library;
- memory, the memory class and the Xray limits;
- the versions of the panel and its packages, the last update check;
- the Xray version and state, the server from the config, the Proxy0 state;
- servers: how many there are in the list and how many of them are your own, when the
  subscription was updated, the failover state;
- remote access and router DNS: which way the connections go and whether they work;
- what stands in the way of [unattended operation](#unattended-operation);
- panel warnings and the last operation;
- the ends of the logs: the watchdog, Xray, the panel web server.

UUIDs, keys, shortIds, passwords and `vless://` links are hidden in the report; server
addresses (including subscription servers), SNI and the router's KeenDNS name are masked
(for example, `o***.com`, `203.0.x.x`), and the subscription link is not in the report. You can copy the report
or download it as a file and send it to whoever helps you. It is still worth looking
through it before sending.

## Language

The panel works in Russian and English. The button at the top switches the language:
`EN` to English, `RU` to Russian. The choice is stored on the router (the
`/opt/etc/xray-panel/lang` file), so it is shared by all devices: if you change the
language on your phone, the panel open on your computer switches to it by itself
within a few seconds.

The selected language is used for the interface, panel messages and errors, operation
and watchdog logs, as well as the installer, removal, password change and startup
scripts. Entries made before the language change stay as they were. The `S24xray`
startup script writes its messages in the language that was selected when the panel
created it.

The language is also chosen during installation: the installer asks for it on first
installation, and the `--lang ru` or `--lang en` option sets it right away (see
[“Installer options”](install.md#installer-options)).

## Do not upgrade all packages at once

The `opkg upgrade` command without a package name upgrades everything at once and
**overwrites `/opt/etc/init.d/S24xray`** with the stock version, without the
`GOMEMLIMIT` and `GOGC` memory limits. Without a limit, Xray may eventually use all
free memory, and a router with 128–256 MB starts to hang and reboot.

- Upgrade the Xray core and the [panel packages](#panel-packages) (`lighttpd` with its
  modules, `lua5.4`, `flock`, `curl`) **with the buttons on the [“Updates”](#updates)
  tab**: the panel saves the previous versions and restores them if the new ones do not
  work.
- Do not upgrade `lighttpd` alone or `curl` alone with `opkg upgrade`. `lighttpd` does not
  start with modules of another version, and the panel stops opening; a `curl` newer than
  its library may not start either. If this has already happened, run
  `sh /opt/share/xray-panel/scripts/update.sh --packages`.
- Upgrade your other packages **one by one, by name**: `opkg upgrade NAME`.
- Keep a copy of the startup script. The installer saves it by itself to
  `/opt/root/S24xray.backup` if there is no copy yet. To make a copy by hand:

  ```sh
  cp /opt/etc/init.d/S24xray /opt/root/S24xray.backup
  ```

  To restore it: `cp /opt/root/S24xray.backup /opt/etc/init.d/S24xray && /opt/etc/init.d/S24xray restart`.

If `S24xray` was overwritten anyway, the panel shows it: “Memory limit” in the Xray
card says “not set in the startup script”, and a warning appears at the top.
