# Settings

[Русский](../settings.md) · **English**

## panel.conf

The `/opt/etc/xray-panel/panel.conf` file consists of simple `KEY=value` lines. It is
read as data and is not executed. By default almost everything is commented out:
a line with `#` shows the default value. To change a setting, remove the `#` and edit
the value.

What to do after a change:
- of the panel address or port: run `install.sh` again, it rebuilds the web server
  config;
- of `WATCHDOG_INTERVAL`, `LOG_GUARD_INTERVAL`, `FAILOVER_INTERVAL`, `UPLINK_INTERVAL` or
  `UPDATE_CHECK_HOURS`: `/opt/etc/init.d/S85xray-panel restart`;
- of other settings: nothing, the panel rereads the file on every request.

The most commonly needed ones:

| Setting | Default | Purpose |
|---|---|---|
| `PANEL_HOST`, `PANEL_PORT` | `192.168.1.1`, `8088` | the panel address |
| `PANEL_EXTRA_HOSTS` | — | other names the panel opens under, for example `my.keenetic.net` |
| `XRAY_BIN`, `XRAY_CONFIG`, `XRAY_INIT` | `/opt/sbin/xray`, `/opt/etc/xray/config.json`, `/opt/etc/init.d/S24xray` | the Xray core, working config and startup script |
| `XRAY_GOMEMLIMIT`, `XRAY_GOGC` | `auto` | Go memory limits for Xray: `auto` picks them by router memory (see [below](#router-memory-128-256-and-512-mb)) |
| `WATCHDOG_INTERVAL` | `60` | how often (in seconds) the [watchdog](manual.md#watchdog) checks that Xray is alive; `0` turns the Xray watchdog off |
| `LOG_GUARD_INTERVAL` | `300` | how often (in seconds) the watchdog checks the Xray log size. If you turn off (`0`) this one, `WATCHDOG_INTERVAL`, `FAILOVER_INTERVAL` and `UPLINK_INTERVAL`, there is no background process: the log is trimmed only while the panel is open or an operation runs, and the subscription is updated only with the button |
| `XRAY_LOG_MAX_KB`, `XRAY_LOG_KEEP_KB` | `512`, `64` | the Xray log (it is in RAM) above `XRAY_LOG_MAX_KB` is trimmed to the last `XRAY_LOG_KEEP_KB` |
| `PROXY_IFACE` | `Proxy0` | the name of the proxy connection in KeeneticOS |
| `CHECK_IP_URL`, `CHECK_URL` | `https://api.ipify.org`, `https://www.gstatic.com/generate_204` | what “Check the tunnel” (and the failover check) requests |
| `FAILOVER_INTERVAL` | `120` | how often (in seconds) to check the tunnel for [failover](manual.md#failover), at most once per 30 seconds; `0` means no checks and no switching. Each check is about 6 KB of traffic through the server |
| `DIRECT_CHECK_URL` | `https://ya.ru` | the site failover opens directly, bypassing Xray, to find out whether the router has internet access; if it does not respond, `CHECK_URL` is tried, and then the servers from the list themselves |
| `DATA_CHECK_URL` | a jQuery file on `ajax.googleapis.com` | a file of at least 64 KB that shows whether data passes through a server, not only short responses. The panel downloads its first 64 KB when looking for a working server, by the “Check the tunnel” button and once an hour; `0` means no such check |
| `UPLINK_INTERVAL` | `60` | how often (in seconds) to check the router's own connections to the KeenDNS cloud and DNS ([remote access](manual.md#remote-access)), at most once per 30 seconds; `0` means no checks and never sending them through the VPN |
| `SUB_USER_AGENT` | `xray-panel` | which app the panel introduces itself as when downloading the [subscription](manual.md#subscription). If the provider returns a web page or JSON instead of a server list, try `v2rayN` |
| `UPDATE_CHECK_HOURS` | `24` | how often (in hours) the [watchdog](manual.md#watchdog) finds out whether a new panel version is out (only its description is downloaded, a couple of kilobytes); `0` means never. It installs nothing by itself |
| `UPDATE_URL` | the latest release on GitHub | where the panel downloads new versions from: a directory with the files `update.txt` and `xray-panel-X.Y.Z.tar.gz`. Useful if you keep your own copy of the releases |
| `APPLY_TIMEOUT` | `10` | how many seconds to wait for Xray to start after applying a config |
| `UPGRADE_SOAK` | `15` | how many seconds to watch the new core after an upgrade |
| `UPGRADE_MIN_FREE_MB` | `128` | minimum free space on `/opt` for a core upgrade |

The full list with explanations is in
[`etc/panel.conf.example.en`](../../etc/panel.conf.example.en) (in Russian:
[`etc/panel.conf.example`](../../etc/panel.conf.example)).

## Language

The panel language is stored not in `panel.conf` but in the
`/opt/etc/xray-panel/lang` file next to it: one word, `ru` or `en`. It is usually
changed with the button in the panel (see [“Language”](manual.md#language)) or with
the installer option `--lang`. Without the panel, over SSH:

```sh
echo en > /opt/etc/xray-panel/lang
```

No restart is needed: the panel and the background scripts read the file again. If the
file is missing or contains something else, the panel works in Russian.

## Router memory: 128, 256 and 512 MB

The panel detects the router memory size by itself and picks Go memory limits for
Xray. It writes them into a new `S24xray` startup script and uses them when checking
a config:

| Router memory | `GOMEMLIMIT` | `GOGC` |
|---|---|---|
| 128 MB | `24MiB` | `25` |
| 256 MB | `64MiB` | `50` |
| 512 MB and more | `128MiB` | `100` |

The size is taken from `MemTotal` in `/proc/meminfo`, which is slightly less than the
nominal size. That is why the boundaries lie halfway: up to 192 MB is the first row of
the table, up to 384 MB the second, above that the third. Which class is selected is
shown on the “Status” tab (“Memory class”), and the installer prints it at the start.

The panel does not change an existing `S24xray`: its limits are shown in the Xray card
(“Memory limit”). If they do not match the recommendation for this router, the panel
gives a hint. You can set your own value in `panel.conf`, for example
`XRAY_GOMEMLIMIT=48MiB`.

## CPUs and models

All the required packages (`lighttpd` with its modules, `lua5.4`, `flock`, `curl`,
`xray-core`) exist in Entware for all three kinds of Keenetic CPUs:
- `mipselsf-k3.4`: MIPS little-endian (MT7621 and similar);
- `mipssf-k3.4`: MIPS big-endian;
- `aarch64-k3.10`: ARM.

Checked against the Entware package indexes on December 4, 2026. Only Keenetic Viva
KN-1910 (`mipsel`, 128 MB) has been tested on a real router. If you have a different
model, please tell us how it went and attach a
[diagnostic report](manual.md#diagnostic-report).
