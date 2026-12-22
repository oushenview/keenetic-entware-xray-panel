# Installing, updating and removing

[Русский](../install.md) · **English**

## Requirements

- A Keenetic router with Entware on a USB drive and SSH access to Entware (usually
  port 222, user `root`).
- Internet access on the router itself during installation: the installer installs
  packages with `opkg`.
- Space on the USB drive: a few megabytes for the panel and packages, and about 11 MB
  for the `xray-core` package if it is not installed yet. To upgrade the core, the
  panel requires 128 MB of free space.
- Proxy0, a Keenetic proxy connection to SOCKS `127.0.0.1:1080`
  ([how to set it up](setup.md#3-proxy0-in-the-keenetic-web-interface)).

The installer installs the missing packages by itself: `lighttpd` with the `cgi`,
`auth`, `authn_file` and `setenv` modules, as well as `lua5.4`, `flock` and `curl`.
It looks for Xray where the `xray-core` package puts it: `/opt/sbin/xray`,
`/opt/etc/xray/config.json`, `/opt/etc/init.d/S24xray`. Other paths can be set in
[`panel.conf`](settings.md#panelconf).

## Installation

Log in to the router over SSH and run:

```sh
opkg update && opkg install curl
cd /opt/tmp && curl -fsSL https://github.com/oushenview/keenetic-entware-xray-panel/archive/refs/heads/main.tar.gz | gzip -dc | tar -xf - && sh keenetic-entware-xray-panel-main/install.sh --lang en
```

### If the router cannot download the archive

1. On the repository page, click **Code → Download ZIP**.
2. Copy the archive to the router into `/opt/tmp`:
   - Windows: with WinSCP (SFTP or SCP protocol, port 222);
   - macOS/Linux: `scp -P 222 keenetic-entware-xray-panel-main.zip root@192.168.1.1:/opt/tmp/`.
3. Log in to the router over SSH and run:

   ```sh
   cd /opt/tmp
   unzip -o keenetic-entware-xray-panel-main.zip
   sh keenetic-entware-xray-panel-main/install.sh --lang en
   ```

### What the installer does

- installs the missing packages with `opkg install` (and **never** upgrades all
  packages at once); remembers which packages it installed itself, so that a full
  removal removes only those;
- checks that `curl` starts. If its library is older than `curl` itself, upgrades only
  the library: `opkg upgrade libcurl` (and `libnghttp2` if that does not help);
- copies the panel to `/opt/share/xray-panel` and the settings to
  `/opt/etc/xray-panel`;
- on first installation, asks for the panel language, Russian or English (you can
  change it later with the button in the panel);
- finds the router LAN address by itself (usually `192.168.1.1`) and checks that port
  `8088` is free;
- asks for the login (`admin` by default) and the password;
- sets `600` permissions on `config.json` and saves a copy of `S24xray` to
  `/opt/root/S24xray.backup`;
- shows how much memory the router has and which limits it recommends for Xray;
- starts the panel and shows its address;
- if there is no Xray core, offers to install the `xray-core` package and the startup
  script (with `--with-xray`, without asking), see [“First setup”](setup.md).

### Installer options

`sh install.sh --help` shows all of them:

| Option | What it does |
|---|---|
| `--host IP` | LAN address for the panel (detected automatically by default) |
| `--port N` | panel port (`8088` by default) |
| `--user LOGIN` | login (`admin` by default) |
| `--password-stdin` | read the password from standard input |
| `--yes` | do not ask questions |
| `--skip-packages` | do not install packages with opkg |
| `--no-start` | do not start the panel after installation |
| `--with-xray` | if there is no Xray core, install `xray-core` and the startup script without asking |
| `--clean` | clean reinstall: remove the panel (with its settings and password) and Xray with its config, then install again, see [“Clean reinstall”](#clean-reinstall) |
| `--keep-xray-config` | together with `--clean`: keep the Xray config (the server link) |
| `--lang ru` or `--lang en` | the installer and panel language. Without it, the previous choice is used, and on first installation the installer asks. You can also change the language in the panel itself (see [“Language”](manual.md#language)) |

## Updating the panel

With any method the settings, password, language, subscription, Xray and its config stay
as they were. What has changed is in the [changelog](../../CHANGELOG.en.md).

### With the button

The “Updates” tab → “Check for updates” → “Update the panel”. Details are in the
[user guide](manual.md#updates).

### Over SSH

```sh
sh /opt/share/xray-panel/scripts/update.sh
```

The same as the button, but with the log in the terminal. Other commands:

| Command | What it does |
|---|---|
| `update.sh --file ARCHIVE` | installs the version from the file `xray-panel-X.Y.Z.tar.gz` (you can download it from the **Releases** page of the repository and copy it to the router into `/opt/tmp`) |
| `update.sh --rollback` | goes back to the previous panel version |
| `update.sh --packages` | upgrades the [panel packages](manual.md#panel-packages) |
| `update.sh --check` | only finds out what can be updated |

### With the installer

Download the new version and unpack it the same way as during installation, then run
`sh install.sh` from the unpacked directory again. This also updates a panel older than
1.5.0, which does not have the button yet.

### If something goes wrong

The new version is first checked on your router: the previous one keeps running
meanwhile, and no error here changes anything in it. Then the panel stops for a few
seconds, its files are replaced, and the new version must answer a request. If it does
not, the previous one comes back.

If the power goes out during those seconds, the previous version comes back when the
router starts. It also stays on the router after a successful update: you can go back to
it with a button on the “Updates” tab.

## Changing the password

```sh
sh /opt/share/xray-panel/scripts/set-password.sh
```

No restart is needed: the new password works right away. You can use the same command
to set a password if you have forgotten it. Messages are in the panel language (or use
`--lang ru|en`).

## Removing

### Only the panel

```sh
sh /opt/share/xray-panel/uninstall.sh
```

Only the panel files are removed, together with its settings and password (to keep
them, use `--keep-config`: handy if you are going to install the panel again). Xray,
its config, the backups and `S24xray` stay as they are. The packages (`lighttpd`,
`lua5.4`, `flock`, `curl`) also stay: remove them with `opkg remove` if nothing else
needs them. `--yes` skips the confirmation. Removal messages are in the panel language
(or use `--lang ru|en`).

### Removing the panel together with Xray

```sh
sh /opt/share/xray-panel/uninstall.sh --all
```

Everything related to the panel and Xray is removed:
- the `xray-core` package (and the `xray` meta-package, if installed, together with its
  `S24xray`);
- the `S24xray` startup script, **only if the panel created it** (it contains the line
  “Создан панелью keenetic-entware-xray-panel”, which means “Created by the
  keenetic-entware-xray-panel panel”). Someone else’s script stays, and the removal
  suggests a command in case you no longer need it;
- the `/opt/etc/xray/config.json` config and its copy (to keep them:
  `--keep-xray-config`), the core backup, the Xray log and PID file;
- the packages installed by the panel installer, if nothing else needs them (to keep
  them: `--keep-packages`). Packages that were installed before the panel are not
  removed.

The panel does not change Keenetic settings, so **the Proxy0 connection stays**.
It does not work without Xray: if it is first in “Connection priorities” or assigned
to a policy, those devices lose internet access. Disable or delete it in the web
interface: “Other connections” → “Proxy connections”. The removal reminds you of this.

### Clean reinstall

To remove the panel and Xray and install everything again, as on a new router, run
from the unpacked archive of the new version:

```sh
sh install.sh --clean
```

The installer shows what it will remove and asks for confirmation, then asks the usual
questions (password, core installation). The panel address, port and language are
kept. You will need to paste the `vless://` link again afterwards (or run with
`--keep-xray-config` to keep the Xray config). While the reinstall is running,
internet through Proxy0 does not work.
