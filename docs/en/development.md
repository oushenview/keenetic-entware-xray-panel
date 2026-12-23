# For developers

[Русский](../development.md) · **English**

## Structure

```text
bin/        background jobs (POSIX sh): job.sh, job-update.sh (updating the panel and packages),
            pkgs.sh (a copy of the packages and going back to it), tunnel-check.sh, log-guard.sh
            (watchdog), common.sh; for them: sub.lua (the subscription), scout.lua (looking for
            a working server), uplink.lua (the router's own connections), update.lua (what to
            update and from where), migrate-config.lua (converting config.json to the new form)
lib/        Lua modules: app (API), http, json, vless, config_builder, jobs, xray, report, sub,
            servers (the server list and your own servers), scout (looking for a working
            server), back (switching back to the selected one), uplink (the KeenDNS cloud and
            router DNS through the VPN), clock (the router clock), ready (whether the router
            is ready to run unattended), ndm (KeeneticOS), update, fetch (downloading),
            i18n (language), ...
www/        the interface (index.html, app.css, app.js) and cgi-bin/api.lua
etc/        templates: lighttpd.conf.in, S85xray-panel.in, S24xray.in, panel.conf.example(.en)
scripts/    set-password.sh, update.sh (updating over SSH)
tools/      release.sh: building a release; gen-icons.lua
tests/      unit, integration and e2e tests
docs/       documentation (Russian); docs/en/: the same in English
install.sh, uninstall.sh: installation and removal
```

## Rules

The project’s hard rules and the decisions verified on the router (what must not be
broken) are in [`CLAUDE.md`](../../CLAUDE.md) (in Russian): both people and AI
assistants read it. The main points:
- user input never gets into a command line;
- all POST requests require the `X-Requested-With: xray-panel` header and JSON;
- scripts are strict POSIX `sh` (BusyBox `ash`), with no `shellcheck -s sh` warnings;
- everything that changes on the router has a backup and automatic rollback;
- temporary files and logs go only to `/tmp` and `/var/run`;
- no secrets in logs or in git;
- everything the user sees is in two languages (see [“Two languages”](#two-languages)).

The original requirements of the first version are in [spec.md](../spec.md) (in
Russian).

## API

Paths are `/cgi-bin/api.lua/…`, responses are JSON:

| Method | Path | What it does |
|---|---|---|
| GET | `/status` | the state of Xray, Proxy0, the server, memory, the Entware drive (`storage`), the watchdog, the current operation; `uplink`: the router's own connections (the KeenDNS cloud, DNS); `lang` is the panel language |
| GET | `/logs?lines=N` | the Xray log (masked) |
| GET | `/config` | the current `config.json` |
| GET | `/core` | the core version, the backup, the result of the update check |
| GET | `/job` | the state and log of the current or last operation |
| GET | `/report` | the diagnostic report (text without secrets) |
| GET | `/ready` | whether the router is ready to run unattended (takes a few seconds): `items` is a list of `{level, text, hint}`, `level` is `bad`, `warn` or `ok`; how many of each: `bad`, `warn`, `ok` |
| GET | `/sub` | the server list (the subscription and your own servers), term and traffic, failover; without the subscription link and without server links; `main` is the selected server while a spare one is in use: `key` (absent if it is no longer in the list), `name`, `since`, `alive`, `wait` (seconds until switching back) |
| POST | `/link/parse` | parse a `vless://` link |
| POST | `/config/test` | check a config (`xray run -test`) |
| POST | `/config/apply` | apply a config (a background operation with automatic rollback) |
| POST | `/config/rollback` | restore the previous config |
| POST | `/xray/restart` | restart Xray |
| POST | `/tunnel-check` | check the tunnel: `verdict` is `ok`, `stall` (data does not get through), `xray_down`, `proxy0`, `partial` or `server` (`503`, `no_curl`: `curl` does not start) |
| POST | `/logs/clear` | clear the Xray log |
| POST | `/core/check`, `/core/upgrade`, `/core/rollback`, `/core/backup/delete` | the core |
| POST | `/core/install` | install `xray-core` and/or `S24xray`, only what is missing |
| GET | `/updates` | the panel: version, previous version (and the command for the way back if the previous one has no buttons yet), what the last check found; the packages that can be upgraded |
| POST | `/updates/check` | check for updates of the panel, the core and the packages, the `updates-check` operation |
| POST | `/panel/upgrade`, `/panel/rollback` | update the panel to the latest release; go back to the previous version |
| POST | `/packages/upgrade` | upgrade the panel packages (`pkgs-upgrade`) |
| POST | `/sub/set` | connect a subscription or change the link (`{"url": …}`), the `sub-set` background operation |
| POST | `/sub/update` | update the server list (`sub-update`) |
| POST | `/sub/delete` | delete the subscription (`sub-delete`) |
| POST | `/sub/apply` | connect a server from the list (`{"key": …, "fragment": true/false}`), the `apply` operation |
| POST | `/sub/prefs` | `auto_update`, `auto_switch`, `auto_return`: switch back to the selected server, `only_star`: choose only from favorites (true/false) |
| POST | `/sub/server` | marks of a server: `{"key": …, "star": true/false, "auto": true/false}`, favorite and “auto-pick” |
| POST | `/sub/search` | find a working server now, the `failover` operation |
| POST | `/sub/keep` | stay on the spare server: it becomes the selected one |
| POST | `/servers/add` | add your own servers (`{"links": "vless://…\nvless://…"}`); the response has `added`, `known`, `invalid` |
| POST | `/servers/delete` | remove your own server (`{"key": "own-…"}`) |
| POST | `/uplink/prefs` | send the router's connections through the VPN when they do not work directly (`{"enabled": true/false}`) |
| POST | `/uplink/check` | whether the router is visible from outside right now: `outside` is `true` or `false`; if that cannot be found out, there is `reason` instead |
| POST | `/lang` | change the panel language (`{"lang": "ru"}` or `{"lang": "en"}`) |

The `failover` operation (looking for a working server) is started by the watchdog
(`bin/log-guard.sh`) and by `/sub/search`, and `failback` (switching back to the selected
one) only by the watchdog.

All POST requests require the `X-Requested-With: xray-panel` and
`Content-Type: application/json` headers.

## Updates and releases

How it works is described in [“Updating without risk”](how-it-works.md#updating-without-risk).
What must not change, because installed versions rely on it:
- **the release description `update.txt`**: `key=value` lines with `version`, `date`,
  `file`, `size`, `sha256` and the “what is new” items `ru=` and `en=`. The panel skips
  unknown keys, so new ones can be added;
- **the archive**: a `tar.gz` with one directory inside, which has `install.sh` and
  `VERSION`; only files and directories, no links;
- **running the installer from the panel**: `XRAY_PANEL_JOB=<id> sh install.sh --yes
  [--root DIR]`, descriptor 9 is the operation lock, already taken. Exit codes:
  0 installed, 1 nothing was changed, 3 the previous version was restored, 4 it does not
  respond either. The reason is in the `ОШИБКА: …` or `ERROR: …` line;
- **the operation state** (`/tmp/xray-panel-job.json`): the previous version starts the
  operation, and the new one shows it.

To build a release:

1. Raise the number in `VERSION` and `M.VERSION` (`lib/app.lua`), describe the version in
   `CHANGELOG.md` and `CHANGELOG.en.md` with the same number of items. The bold beginning
   of each item goes into “what is new”.
2. Run `sh tools/release.sh`: it creates `dist/xray-panel-X.Y.Z.tar.gz` and
   `dist/update.txt`. The same sources give the same archive.
3. Check it on the router before publishing: serve `dist` from your computer
   (`python3 -m http.server`), set it in `panel.conf` (`UPDATE_URL=http://address:8000`)
   and update the panel with the button.
4. Upload both files to a GitHub release:
   `gh release create vX.Y.Z dist/xray-panel-X.Y.Z.tar.gz dist/update.txt`.

## Two languages

Russian is the primary language, and English is its copy. The choice is stored in the
`lang` file next to `panel.conf` (`ru` or `en`, `ru` by default); the installer
(`--lang`) and `POST /lang` write it, and all parts of the panel read it. Both versions
of a string sit side by side, at the call site:
- Lua: `L("по-русски", "in English")` from `lib/i18n.lua`. Do not build message tables
  at module level: build strings inside functions;
- JS: `L('по-русски', 'in English')`; the language comes from `localStorage`, and
  `/status` reports the router’s choice (if it differs, the page reloads);
- HTML: the Russian text is in the markup, the English one in `data-en`
  (`` `like this` `` marks a `<code>` fragment), `data-en-title`, `data-en-placeholder`,
  `data-en-aria-label`;
- sh: `xp_log "по-русски" "in English"`, `say`/`die "по-русски" "in English"`;
  `xp_t`/`xp_tr` for everything else (`bin/common.sh`). English text uses “…” quotes,
  so such files have `# shellcheck disable=SC1111`.

Do not translate the `Создан панелью keenetic-entware-xray-panel` mark in `S24xray`:
`uninstall.sh --all` uses it to recognize a script created by the panel. The
`tests/lint_i18n.lua` test finds strings without an English version; intentional
exceptions are marked `i18n-ok`.

## Tests

```sh
sh tests/run_all.sh          # everything
sh tests/run_all.sh --quick  # quick checks only
```

What is checked:
- Lua syntax, `shellcheck -s sh` for all scripts, parsing under `busybox sh` and `dash`,
  JS syntax; all messages in two languages (`tests/lint_i18n.lua`); documentation links
  and anchors, and an English copy of every document (`tests/lint_docs.lua`);
- Lua unit tests (`tests/lua`): JSON, link parsing, config building and checking,
  secret masking, memory profiles, the subscription (parsing, server fingerprints), your
  own servers and section headings, looking for a working server (the order, the quick
  check, the temporary Xray), updates (the release description, downloading, choosing
  packages), the language, and more;
- integration tests, twice: background scripts under `dash` and under BusyBox (as on
  the router). `tests/integration/test_api.sh` covers requests, the config and the
  language; `tests/integration/test_core.sh` covers installing and upgrading the core and
  converting the config to the new form; `tests/integration/test_watch.sh` covers the
  watchdog, the subscription, failover and the report, including starting after a power
  outage and damaged files;
- e2e (`tests/e2e/test_lighttpd.sh`): a real lighttpd with our config, Digest sign-in,
  security headers, installation (including `--lang en`), removal (including `--all`)
  and a clean reinstall;
- e2e of updates (`tests/e2e/test_update.sh`): the button, `scripts/update.sh` and
  `install.sh` on a running panel; releases that do not start, do not respond or are
  forged; an interruption at every step of the replacement; packages that did not
  download, did not install or do not work;
- a check with a real Xray (`tests/integration/test_real_xray.sh`): all kinds of links
  pass `xray run -test`, a running Xray is visible to the panel, config apply and
  restore, subscription server configs and failover, restoring a damaged config and
  core, the startup script from the template starts Xray with memory limits;
- looking for a working server with a real Xray and `curl`
  (`tests/integration/test_failover.sh`): 12 servers on the same computer, controlled by
  the test: they are silent, closed, accept a connection and stall after the first
  kilobytes, work only without fragmentation.

`run_all.sh` runs the long checks at the same time: each has its own sandbox. The real
Xray runs separately from the mock suites: it works with the real `/proc` and could take
someone else’s mock for its own process. That is why `test_failover.sh` runs in its own
process and network namespace (`unshare`), and where that is not possible, after the
others, one part at a time.

**What mocks are.** A developer’s computer has no router, so for integration tests the
router programs are replaced with “mocks” (`tests/mocks`): fake `xray`, `S24xray`,
`opkg`, `ndmc`, `curl` and a fake `/proc` directory. They behave like the real ones but
can be controlled: for example, you can tell them “the new core crashes after
3 seconds” or “opkg is busy” and make sure the panel rolls back correctly. The check
with a real Xray complements the mocks.

Requirements: `lua5.4`, `luac5.4`, `shellcheck`, `busybox`, `dash`, `flock`; for e2e,
`lighttpd` and `curl`; for the JS check, `node` or `bun`. The same checks run in
GitHub Actions.

## Plans

- “Check all servers”: availability and latency of each without switching.
- Going back to the server chosen by the user when it works again.
- Checking a server before applying a link.
- A backup of the panel settings and the Xray config in one file.
