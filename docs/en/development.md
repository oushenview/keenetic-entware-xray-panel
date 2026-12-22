# For developers

[Русский](../development.md) · **English**

## Structure

```text
bin/        background jobs (POSIX sh): job.sh, tunnel-check.sh, log-guard.sh (watchdog), common.sh;
            sub.lua: the subscription for background jobs (download, failover candidates)
lib/        Lua modules: app (API), http, json, vless, config_builder, jobs, xray, report, sub,
            i18n (language), ...
www/        the interface (index.html, app.css, app.js) and cgi-bin/api.lua
etc/        templates: lighttpd.conf.in, S85xray-panel.in, S24xray.in, panel.conf.example(.en)
scripts/    set-password.sh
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
| GET | `/status` | the state of Xray, Proxy0, the server, memory, the Entware drive (`storage`), the watchdog, the current operation; `lang` is the panel language |
| GET | `/logs?lines=N` | the Xray log (masked) |
| GET | `/config` | the current `config.json` |
| GET | `/core` | the core version, the backup, the result of the update check |
| GET | `/job` | the state and log of the current or last operation |
| GET | `/report` | the diagnostic report (text without secrets) |
| GET | `/sub` | the subscription: servers, term and traffic, failover; without the subscription link and without server links |
| POST | `/link/parse` | parse a `vless://` link |
| POST | `/config/test` | check a config (`xray run -test`) |
| POST | `/config/apply` | apply a config (a background operation with automatic rollback) |
| POST | `/config/rollback` | restore the previous config |
| POST | `/xray/restart` | restart Xray |
| POST | `/tunnel-check` | check the tunnel (`503`, `no_curl`: `curl` does not start) |
| POST | `/logs/clear` | clear the Xray log |
| POST | `/core/check`, `/core/upgrade`, `/core/rollback`, `/core/backup/delete` | the core |
| POST | `/core/install` | install `xray-core` and/or `S24xray`, only what is missing |
| POST | `/sub/set` | connect a subscription or change the link (`{"url": …}`), the `sub-set` background operation |
| POST | `/sub/update` | update the server list (`sub-update`) |
| POST | `/sub/delete` | delete the subscription (`sub-delete`) |
| POST | `/sub/apply` | connect a subscription server (`{"key": …, "fragment": true/false}`), the `apply` operation |
| POST | `/sub/prefs` | `auto_update`, `auto_switch` (true/false), `exclude` (keys of servers without “auto-pick”) |
| POST | `/lang` | change the panel language (`{"lang": "ru"}` or `{"lang": "en"}`) |

The `failover` operation is started only by the watchdog (`bin/log-guard.sh`); it
cannot be started through the API.

All POST requests require the `X-Requested-With: xray-panel` and
`Content-Type: application/json` headers.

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
  secret masking, memory profiles, the subscription (parsing, server fingerprints,
  candidate selection), the language, and more;
- integration tests, twice: background scripts under `dash` and under BusyBox (as on
  the router). `tests/integration/test_api.sh` covers requests, the config, the core and
  the language; `tests/integration/test_watch.sh` covers the watchdog, the subscription,
  failover and the report, including starting after a power outage and damaged files;
- e2e (`tests/e2e/test_lighttpd.sh`): a real lighttpd with our config, Digest sign-in,
  security headers, installation (including `--lang en`), removal (including `--all`)
  and a clean reinstall;
- a check with a real Xray (`tests/integration/test_real_xray.sh`): all kinds of links
  pass `xray run -test`, a running Xray is visible to the panel, config apply and
  restore, subscription server configs and failover, restoring a damaged config and
  core, the startup script from the template starts Xray with memory limits.

`run_all.sh` runs the long checks at the same time: each has its own sandbox. The real
Xray runs separately from the mock suites: it works with the real `/proc` and could take
someone else’s mock for its own process.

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

- “Check all servers” of the subscription: availability and latency of each without
  switching.
- Checking a server before applying a link.
- A backup of the panel settings and the Xray config in one file.
- Updating the panel from the panel itself.
- Release builds with checksums.
