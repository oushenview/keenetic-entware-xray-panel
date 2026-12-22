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
| `/opt/etc/xray-panel/panel.conf` | [panel settings](settings.md#panelconf) |
| `/opt/etc/xray-panel/htdigest` | the login and the password hash (`600` permissions) |
| `/opt/etc/xray-panel/lang` | the [panel language](settings.md#language): `ru` or `en` |
| `/opt/etc/xray-panel/lighttpd.conf` | the panel web server config (the installer builds it) |
| `/opt/etc/xray-panel/subscription.json` | the subscription: the link and the server list (`600` permissions); next to it, `subscription.prefs` (auto-update, failover, “auto-pick”) and `subscription.active` (which subscription server is connected) |
| `/opt/etc/init.d/S85xray-panel` | starts the panel |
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
  restarts a crashed Xray, and the subscription is not updated automatically.
- With a subscription, the watchdog downloads the server list once every few hours, and
  for failover it makes a short HTTPS request through the tunnel every 2 minutes: about
  6 KB, roughly 130 MB a month. Without a subscription, with failover turned off, or
  when failover cannot work (the current server is not from the subscription), there
  are no such requests.
