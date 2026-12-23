# How it works

[Русский](../how-it-works.md) · **English**

## Traffic flow

The panel **does not change** the traffic flow and does not move anything to TPROXY or
XKeen:

```text
[Devices in a policy with Proxy0]
  -> KeeneticOS Proxy0 (hev-socks5-tunnel, t2s0)
  -> Entware xray-core (SOCKS5 TCP+UDP 127.0.0.1:1080)
  -> server: VLESS + REALITY + Vision, finalmask fragmentation (tlshello, 10-20)
```

KeeneticOS itself sends the traffic of the selected devices to the Proxy0 proxy
connection, and Proxy0 passes it to the Xray SOCKS port on the router itself. The panel
manages only Xray: its config, its core and how it starts.

## Components

- a separate instance of the **lighttpd** web server, with its own config and its own
  `S85xray-panel` service; the system lighttpd, if there is one, is not touched.
  Password sign-in (HTTP Digest);
- a request handler in **Lua 5.4**, which runs only for the duration of a request;
- background operations: ordinary `sh` scripts under a `flock` lock, one operation
  at a time;
- the [watchdog](manual.md#watchdog): one small background `sh` process that watches
  Xray and its log, updates the subscription and switches servers;
- the interface: HTML, CSS and JavaScript without external dependencies, so the panel
  opens even when there is no internet at all.

## Where things are

| Path | What it is |
|---|---|
| `/opt/share/xray-panel` | the panel files (the installer updates them) |
| `/opt/share/xray-panel.old` | the previous panel version, you can [go back](manual.md#panel) to it |
| `/opt/etc/xray-panel/panel.conf` | [panel settings](settings.md#panelconf) |
| `/opt/etc/xray-panel/htdigest` | the login and the password hash (`600` permissions) |
| `/opt/etc/xray-panel/lang` | the [panel language](settings.md#language): `ru` or `en` |
| `/opt/etc/xray-panel/lighttpd.conf` | the panel web server config (the installer builds it) |
| `/opt/etc/xray-panel/subscription.json` | the subscription: the link and the server list (`600` permissions); next to it, `subscription.prefs` (auto-update, failover, favorites, “auto-pick”) and `subscription.active` (which server from the list is connected) |
| `/opt/etc/xray-panel/servers.json` | [your own servers](manual.md#your-own-servers) added by links (`600` permissions) |
| `/opt/etc/xray-panel/.update`, `.packages` | marks meaning “the panel files (packages) are being replaced”; they exist only during an update |
| `/opt/etc/init.d/S85xray-panel` | starts the panel; it also restores the previous version if an update was interrupted |
| `/opt/tmp/xray-panel-pkgs` | a copy of the previous packages, only while they are being upgraded |
| `/opt/etc/xray/config.json` | the working Xray config (`600` permissions); next to it, the `config.json.bak` copy and, if the watchdog has restored that copy, the damaged file itself, `config.json.failed` |
| `/opt/etc/init.d/S24xray` | starts Xray |
| `/opt/sbin/xray`, `/opt/sbin/xray.bak` | the Xray core and its backup |
| `/opt/root/S24xray.backup` | a copy of the Xray startup script made by the installer |
| `/tmp/opt-xray.log`, `/var/run/opt-xray.pid` | the Xray log and PID file |
| `/tmp/xray-panel-*` | panel logs and state: operations, the watchdog, the subscription, the web server |

Everything that changes at runtime (logs, operation state, the lock) is kept in RAM,
in `/tmp` and `/var/run`. In the background the panel writes nothing to the USB drive
and does not wear it out. Only what you change yourself goes to the USB drive: the Xray
config, the panel settings, the core during an upgrade. The exception is the
subscription: the updated server list (a few kilobytes) is written once every few
hours, and during failover, a new Xray config.

The router may lose power at any moment, so the config, the subscription, the startup
script and the backups are first written to a temporary file next to the old one, and
only a finished file replaces it, as a whole. There is no such thing as a half-written
config. If a file is damaged in some other way and Xray does not start, the
[watchdog](manual.md#watchdog) restores the backup.

## Looking for a working server

This is how the panel looks for a server when the current one stops responding (what you
see on the screen is described in the [“User guide”](manual.md#failover)).

1. **A quick check of addresses.** A large subscription has hundreds of servers, but
   usually only a few dozen addresses. One `curl` process opens connections to all of them
   at once and checks whether the TLS handshake completes, with the same site name (SNI)
   as the server has. On Keenetic Viva this takes from 10 to 30 seconds: the more addresses
   are silent, the longer. This check only sets the order: addresses that respond come
   first.
2. **The real check.** A temporary Xray runs next to the working one. It holds up to
   8 servers, each with its own local port on `127.0.0.1` (starting from 21700) for the
   variant with fragmentation and another one for the variant without it. Through each
   port `curl` downloads 64 KB (`DATA_CHECK_URL`). A server is suitable if at least 40 KB
   arrive: with some servers the connection stalls after the first 16–20 KB. Such a server
   is taken only if there is nothing better and the current one does not respond at all.
3. **The switch.** The working Xray is restarted once, with a server that has already been
   checked, with a backup of the config and a check that sites open. Until then the tunnel
   stays on the current server.

One search checks up to 24 servers (3 groups). The first group is always the best ones in the
order, and the next groups take those that have not been reached yet: this way, several
searches cover the whole list.

The temporary Xray runs for a short time and shares the program code with the working one,
so it needs little memory: on Keenetic Viva, available memory drops by about 10 MB during
a search. If there is very little memory (less than 16 MB available and less than 64 MB
free in swap) or the temporary Xray did not start, the panel tries one group of servers on
the working one, one by one.

## Updating without risk

A panel update is built so that at any moment, whether there is an error, a lost
connection or a power outage, the router is left with a working panel: the new one or
the previous one.

1. The new version is prepared in a separate directory nearby. It is checked there: do
   its scripts run on this router, does the web server accept its config. The previous
   version keeps running meanwhile.
2. The web server and startup files that are about to be replaced are copied. The
   `.update` mark is written: “files are being replaced”.
3. The panel stops, the directories are swapped by renaming (this is instant), the new
   version starts and must answer a request with the password.
4. If it answers, the mark is removed. If not, everything is put back.

If the router turned off at step 3, `S85xray-panel` sees the mark at boot and restores the
previous version. The same goes for packages: their files and the `opkg` records about them
are saved before the upgrade, because `opkg` cannot go back to previous versions, and
Entware no longer has them.

New panel versions are releases on GitHub: an archive and its description with a SHA-256
checksum. The description is downloaded only over HTTPS (over HTTP only if you set such an
address in `UPDATE_URL` yourself). When the panel checks for updates, GitHub sees the same as when you open any page: the address the request came from (usually
the address of your server, because the request goes through the tunnel). The panel sends
nothing about the router or about you.

## Future Xray versions

The server in `config.json` can be written in two ways: inside `settings.vnext` (as it has
always been) and right in `settings` (versions 25.9.11 and later can do this). Versions
after 26.11.9 understand only the second one. The panel writes configs the second way and
converts an old one when the core rejects the config because of it: when upgrading the
core, applying, restoring, restarting and from the watchdog. The conversion changes only
the form; the previous file stays as `config.json.bak`.

## Security

- Password sign-in (HTTP Digest: the password is not sent over the network in plain
  text), the password file has `600` permissions.
- The web server listens only on the router LAN address; requests with an unknown host
  name are rejected (protection against DNS rebinding).
- All requests that change something require a special header and JSON, so another site
  cannot send them from your browser (protection against CSRF).
- User input never gets into a command line: the config is passed to background scripts
  through a temporary file with `600` permissions.
- UUIDs, REALITY keys, shortIds, passwords and full `vless://` links are not written to
  logs and are not shown in responses, only masks.
- The subscription link (it contains your personal token) is kept only on the router,
  with `600` permissions. The panel does not show it in the interface or write it to
  logs, and `curl` gets it from a temporary file rather than from the command line (all
  programs on the router can see a process command line).
- A strict content security policy (CSP) for the page: no external code.

## Router resources

- When idle, only the lighttpd web server and the watchdog are running. On Keenetic Viva
  each takes about 1.5–2 MB of RSS; this figure includes libraries shared with other
  programs, so the real cost is lower.
- Lua and the scripts run for the duration of a request and exit right away.
- Status polling runs only while the panel page is open.
- The watchdog trims the Xray log in `/tmp` so that it does not fill the RAM. Once
  a minute the watchdog also checks the state of Xray: a few short reads of `/proc`. You
  can turn the watchdog off (`LOG_GUARD_INTERVAL=0`, `WATCHDOG_INTERVAL=0` and
  `FAILOVER_INTERVAL=0`): then the panel itself trims the log when you open it, nobody
  restarts a crashed Xray, and the subscription is not updated automatically. The panel
  then learns about new versions only from the button.
- With a subscription, the watchdog downloads the server list once every few hours. For
  failover it makes a short HTTPS request through the tunnel every 2 minutes (about 6 KB,
  roughly 130 MB a month) and downloads 64 KB once an hour (about 50 MB a month). With
  failover turned off, or when it cannot work (for example, the current server is not in
  the list), there are no such requests.
- [Looking for a working server](#looking-for-a-working-server) uses up to a few megabytes
  and keeps the processor busy for a minute or two. Temporary files are in `/tmp`; only the
  config of the server that was found is written to the USB drive.
