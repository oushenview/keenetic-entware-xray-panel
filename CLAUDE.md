# CLAUDE.md — keenetic-entware-xray-panel

Контекст и жёсткие инженерные правила проекта **`keenetic-entware-xray-panel`** — ультралёгкого mobile-first веб-интерфейса для управления `xray-core` на роутерах **Keenetic** с **Entware** и штатным интерфейсом **`Proxy0`** (`hev-socks5-tunnel`).

Исходная спецификация MVP и перечень требований — в [`docs/spec.md`](./docs/spec.md) (историческая, не обновляется). Документация для пользователей — в [`docs/`](./docs/README.md), см. раздел 6.

## 1. Целевая платформа (проверено на реальном роутере)

- **Роутер:** Keenetic Viva (`KN-1910`), KeeneticOS `5.1.10`, ядро Linux `4.9-ndm-5`.
- **CPU / Архитектура:** MediaTek MT7621A (2 ядра / 4 потока, 880 МГц), `mipsel-3.4_kn` (32-bit little-endian MIPS, **softfloat**).
- **RAM:** **128 МБ RAM** (~31–40 МБ свободно при работающем `xray-core` + `Proxy0`); 1 ГБ swap на `/dev/sda1` (постоянный свопинг недопустим).
- **Хранилище:** `/opt` на USB-флешке `ext4` (12.8 ГБ). **Беречь ресурс флешки:** все временные файлы, PID, логи и статусы задач пишутся строго в `/tmp` и `/var/run` (`tmpfs`), никогда не писать периодические логи на `/opt`.
- **Схема трафика (НЕ ломать и НЕ переводить на TPROXY / XKeen):**
  ```text
  [Клиенты в политике Policy1]
    -> KeeneticOS Proxy0 (hev-socks5-tunnel, t2s0, 172.20.12.1)
    -> Entware xray-core (SOCKS5 TCP+UDP 127.0.0.1:1080)
    -> VLESS Reality + Vision + finalmask TCP fragment (tlshello, 10-20)
  ```
- **Реальные пути на роутере (конфигурируются через `/opt/etc/xray-panel/panel.conf` и env `XRAY_PANEL_CONF`):**
  - `/opt/sbin/xray` — бинарник из пакета `xray-core`
  - `/opt/etc/xray/config.json` — рабочий конфиг (`chmod 600`)
  - `/opt/etc/init.d/S24xray` — автозапуск Xray (`GOMEMLIMIT="24MiB"`, `GOGC="25"`)
  - `/var/run/opt-xray.pid` — PID Xray (`tmpfs`)
  - `/tmp/opt-xray.log` — лог Xray (`tmpfs`)
  - `/bin/ndmc` — CLI KeeneticOS

## 2. Утверждённый стек (проверен по живому индексу Entware `mipselsf-k3.4`)

- **HTTP-сервер:** отдельный экземпляр `lighttpd` (`1.4.85-1`) + `lighttpd-mod-cgi`, `lighttpd-mod-auth`, `lighttpd-mod-authn_file`, `lighttpd-mod-setenv`.
  - Отдельный конфиг `/opt/etc/xray-panel/lighttpd.conf` и сервис `/opt/etc/init.d/S85xray-panel` (НЕ трогать системный `/opt/etc/lighttpd/lighttpd.conf`).
  - Bind строго на LAN IP (по умолчанию `192.168.1.1:8088`), `server.max-request-size = 64`, accesslog выключен, errorlog в `/tmp/xray-panel-httpd.log`.
  - Авторизация: HTTP Digest Auth (`auth.backend = "htdigest"`, `method => "digest"`, файл `/opt/etc/xray-panel/htdigest`, `chmod 600`), генерация хэша через BusyBox `md5sum` без `openssl`/`htdigest`.
- **CGI-бэкенд:** **`/opt/bin/lua5.4`** (пакет `lua5.4` `5.4.7-3`; **НЕ** `/opt/bin/lua`, т.к. пакет `lua` в Entware — это Lua 5.1!).
  - В простое 0 МБ RAM.
  - В Entware `mipselsf-k3.4` **нет `lua-cjson`** — использовать собственный самодостаточный pure-Lua JSON модуль (`lib/json.lua`, RFC 8259) без зависимости от `jq` и без C-расширений Lua.
- **Системные воркеры:** строго **POSIX `sh`** (под BusyBox `ash`!) + `/opt/bin/flock` (пакет `flock` `2.42.2-1`).
- **Фронтенд:** чистый **Vanilla HTML5 + CSS3 + ES2020 JS** без npm/фреймворков/сборки и **ZERO внешних CDN** (100% offline-first: панель должна открываться мгновенно даже при полностью упавшем интернете/туннеле).

**Запрещено использовать:** Python, Node.js, Go-демоны (RAM; утверждение о баге Go 1.24+ `runtime.futexwakeup` на Linux 4.9 `mipsle` **не подтвердилось** — `xray-core` 26.10.29 из Entware собран на go1.27.3), `jq`, `ss`/`netstat` (порт `127.0.0.1:1080` проверять через `/proc/net/tcp`: `0100007F:0438` в состоянии `0A`), ICMP `ping` через `Proxy0` (SOCKS5 не проксирует ICMP).

## 3. Жёсткие правила кода, безопасности и инвариантов

1. **Никакого shell injection:** пользовательский ввод НИКОГДА не передаётся в `os.execute()` / `io.popen()` / аргументы shell-скриптов. Передача данных в воркеры — только через staging-файл в `/tmp` с фиксированным шаблоном имени (`xray-panel-candidate.<id>.json`, `id` формирует сервер; `chmod 600`) или жёсткий whitelist.
2. **CSRF-защита:** все `POST`-эндпоинты обязаны требовать `X-Requested-With: xray-panel` и `Content-Type: application/json`, иначе `403`.
3. **Строгий POSIX `sh`:** все `.sh`-скрипты должны проходить `shellcheck -s sh` без предупреждений и работать под `busybox sh` / `dash` (никаких `[[ ]]`, массивов, `set -o pipefail`, bash-подстановок).
4. **Инварианты `config.json` Xray:**
   - `"log": {"access": "none", "loglevel": "warning"}` (или `"error"`).
   - Inbound `socks-in` всегда на `127.0.0.1:1080` с `"udp": true`.
   - Outbound `blocked` (`blackhole`) + первое правило `routing.rules` блокирует `127.0.0.0/8`, `169.254.0.0/16`, `::1/128`.
   - Никаких `geoip:` / `geosite:` (OOM на 128 МБ RAM).
   - Сохранять поддержку `finalmask` TCP fragment (`tlshello`, `10-20`).
5. **Автооткат везде:** и применение нового конфига, и обновление ядра `xray-core` обязаны делать бэкап (`.bak`), проверять `xray run -test`, перезапускать `S24xray`, проверять живой PID + `LISTEN` на `127.0.0.1:1080` в `/proc/net/tcp` и **автоматически откатываться** при любой ошибке. UDP-сокет не проверять: у Xray 26+ его нет до UDP ASSOCIATE.
6. **Никаких секретов в коде, логах и git:** не логировать UUID, `publicKey`, `shortId`, пароли, полные `vless://`-ссылки; `chmod 600` на конфиги и `htdigest`.
7. **Два языка (русский — основной, английский — копия):** всё, что видит пользователь, пишется парой в месте вызова — Lua и JS: `L("по-русски", "in English")` (`lib/i18n.lua`; в Lua не заводить таблицы сообщений на уровне модуля — только внутри функций); sh: `xp_log`/`xp_running`/`xp_finish`/`xp_guard_event`/`say`/`die`/`xp_t`/`xp_tr` с русской и английской строкой; HTML: `data-en`, `data-en-title`, `data-en-placeholder`, `data-en-aria-label`. В английском — кавычки “…” (в таких sh-файлах `# shellcheck disable=SC1111`). Метку «Создан панелью keenetic-entware-xray-panel» не переводить. `tests/lint_i18n.lua` ловит строки без пары; исключения — с пометкой `i18n-ok`.

## 4. Среда разработки на этом VPS

На этом сервере уже доступны инструменты для локальной проверки и публикации:
- `lua5.4` и `luac5.4` — для юнит-тестов и проверки синтаксиса Lua;
- `shellcheck` и `busybox sh` / `dash` — для проверки POSIX `sh`-скриптов;
- `flock`, `curl` — для интеграционных тестов;
- `bun` (`/root/.bun/bin/bun`) — доступен для проверки JS-синтаксиса (если нужно);
- `git` и `gh` (авторизован под аккаунтом `OushenView`).

Все проверки одной командой: `sh tests/run_all.sh` (быстрые — `--quick`).

## 5. Архитектурные решения (проверены тестами, не ломать)

- **Фоновые задачи:** все изменяющие операции идут через `bin/job.sh` под `flock` на дескрипторе 9. Запуск синхронный: `job.sh <тип> <id>` берёт блокировку (`flock -w 3`), пишет состояние `queued` и передаёт fd 9 воркеру (`job.sh <тип> <id> worker`). Проверка занятости — только общий режим `flock -n -s` (иначе опросы дают ложное «занято» и мешают запуску задач). Долгоживущим потомкам — всегда `9>&-`, иначе демон xray унаследует блокировку.
- **Порядок записи:** журнал → состояние; итоговое состояние → выход (освобождение блокировки). `jobs.read` при свободной блокировке перечитывает состояние перед выводом «прервалась».
- **lighttpd mod_cgi не передаёт окружение:** `PATH` и `XRAY_PANEL_CONF` задаются через `setenv.add-environment`. Заголовки безопасности — `setenv.set-response-header` (CSP запрещает inline-скрипты и стили).
- **Веб-сервер панели** запускается через жёсткую ссылку `xray-panel-httpd` (BusyBox `pidof`/`killall lighttpd` из `rc.func` его не трогают). `S80lighttpd` отключается, только если `lighttpd` поставил наш установщик.
- **Перенаправление у специальных встроенных команд** (`:`, `exec`, `.`) при ошибке завершает весь `sh` — пробы вроде `/dev/tty` делать в подоболочке: `( : </dev/tty ) 2>/dev/null`.
- **Xray 26+:** запрещает VLESS без TLS/REALITY к публичным адресам (разбор ссылок повторяет правило); `pbk` — ровно 43 символа base64url, `pqv` — 2603; ошибки Xray печатают значения REALITY без кавычек — `redact.lua` и `xp_redact` это маскируют.
- **Обновление ядра:** только `opkg --tmp-dir /opt/tmp upgrade xray-core`, никогда голый `opkg upgrade`; `S24xray` и `config.json` сверяются по md5 и восстанавливаются.
- **Установка ядра (`core-install`):** только пакет `xray-core`, никогда мета-пакет `xray` (его `S24xray` без лимитов памяти). `S24xray` создаётся из `etc/S24xray.in`, только если его нет и Xray не запускает другой исполняемый `S*`; существующий не перезаписывается. Ядро, не прошедшее `xray version`, удаляется (`opkg remove xray-core`). Proxy0/политику не настраивать через `ndmc` — только инструкция в `docs/setup.md`.
- **Лимиты памяти Xray по объёму RAM:** `XRAY_GOMEMLIMIT`/`XRAY_GOGC` по умолчанию `auto` — `xp_mem_profile` (sh) и `sysinfo.mem_profile` (Lua) выбирают по `MemTotal`: до 192 МБ — `24MiB`/`25`, до 384 МБ — `64MiB`/`50`, больше — `128MiB`/`100` (тест сверяет sh и Lua). Порт в `/proc/net/tcp` ищется в обоих порядках байтов (`0100007F` и `7F000001`): на big-endian MIPS (`mipssf-k3.4`) адрес печатается наоборот.
- **Сторож Xray** живёт в том же фоновом процессе, что сторож журнала (`bin/log-guard.sh`, `WATCHDOG_INTERVAL`, по умолчанию 60 с): перезапуск через `job.sh watchdog` только после двух неудачных проверок подряд, только если PID-файл остался (`S24xray stop` его удаляет — это не падение), не во время операции (`flock -n -s`) и не больше 3 раз в час. Состояние и события — в `/tmp` (`xray-panel-watchdog.state`/`.log`).
- **Полное удаление (`uninstall.sh --all`) и `install.sh --clean`:** `S24xray` удаляется только с пометкой «Создан панелью keenetic-entware-xray-panel» из `etc/S24xray.in` (`xray.INIT_MARKER`; не убирать из шаблона). Пакеты удаляются только из списка `/opt/etc/xray-panel/.installed-packages`, который пишет установщик (то, чего не было до него), по одному и с `--autoremove`. Настройки KeeneticOS (Proxy0) не трогаются — только напоминание.
- **Отчёт для диагностики (`GET /report`, `lib/report.lua`):** только чтение; весь текст проходит `redact.text`, адрес сервера и SNI маскируются (`redact.mask_host`) — и в журналах тоже.
- **Xray читает конфиг только с расширением `.json`/`.jsonc`** (`-format json` не помогает; найдено на роутере): `xp_xray_test` проверяет другие файлы (`config.json.bak`) через временную копию `/tmp/xray-panel-check.<pid>.json`. Резервные и временные файлы в каталоге Xray — только без суффикса `.json`, иначе `-confdir` их подхватит. Мок `xray` повторяет это правило.
- **Подписка провайдера (`lib/sub.lua`, `bin/sub.lua`):** ссылка на подписку — секрет (в ней токен): не попадает в ответы API, журналы, отчёт и командную строку. `curl` читает её из файла `-K` (`RUN_DIR/xray-panel-sub-curl.<id>`, `chmod 600`), новая ссылка доходит до задачи через файл кандидата `xray-panel-candidate.<id>.json`. `subscription.json` пишут только задачи `sub-set`/`sub-update`, `subscription.prefs` — только CGI; состояние — в `/tmp` (`xray-panel-sub.state`, `xray-panel-failover.state`). `profile-web-page-url` не сохраняется (в нём токен), `x-hwid` не отправляется (занял бы слот устройства у провайдера). Отпечаток сервера — адрес|порт|uuid|транспорт|защита|sni|path (без названия и фрагментации): по нему и по `subscription.active` узнаётся текущий сервер. Фрагментация для сервера подписки (и при автопереключении) выбирается по транспорту: XHTTP — выключена, остальные — включена с параметрами текущего конфига (или рекомендуемыми); `/sub/apply` может задать её явно (`fragment`). Выбор для одного сервера не переходит на другие — иначе выключенная для XHTTP фрагментация досталась бы всем кандидатам автопереключения.
- **Язык (`lang`):** файл `lang` рядом с `panel.conf` (`ru`|`en`, нет файла — `ru`, принимается только ровно `en`, допускается `\r`); пишут установщик (`--lang`, вопрос только при первой установке с терминалом; `--clean` передаёт язык в `uninstall.sh` и записывает заново) и `POST /lang`; читают `i18n.init(conf)` (в начале `app.handle` и в `bin/sub.lua`), `xp_load_lang` в `xp_init`, сторож — заново на каждом круге, `uninstall.sh`/`set-password.sh`/`S85xray-panel` — сами. Создаваемый `S24xray` получает язык подстановкой `@LANG@`. JS берёт язык из `localStorage` (`xp-lang`; если недоступно — `?lang=`), `/status` отдаёт `lang`, при расхождении страница перезагружается; таблицы JS с `L()` строятся при загрузке. Английский манифест `manifest.en.webmanifest` открыт без пароля, как и основной.
- **Автопереключение:** `job.sh failover` запускает только сторож (в `jobs.KINDS` его нет): после 2 неудачных проверок подряд через SOCKS, только при живом интернете напрямую (`DIRECT_CHECK_URL`, запрос HEAD), не во время операции (`flock -n -s`), не больше 3 раз в час, не для конфига с ручными настройками (`custom_parts`) и не для сервера не из подписки. Если переключать нельзя, туннель не проверяется вовсе (трафик): `sub.lua can-failover` запускается, только когда меняется md5 конфига или файлов подписки. Задача пробует кандидатов (`xray -test`, `.bak` один раз, перезапуск, PID + порт, проба через SOCKS), а если не заработал ни один — возвращает `.bak` (`rolled_back`; не запустился и он — `critical`). Интервал фонового процесса — минимум из включённых `LOG_GUARD_INTERVAL`, `WATCHDOG_INTERVAL`, `FAILOVER_INTERVAL` (не меньше 30 с); процесса нет, только если все три равны 0.

## 6. Документация

- `README.md` — только минимум: что это, что нужно, установка, первая настройка, ссылки на `docs/`. Подробности — в `docs/`: `setup.md` (первая настройка, Proxy0), `manual.md` (вкладки, сторож, отчёт, `opkg upgrade`), `install.md` (установщик, обновление, удаление), `settings.md` (`panel.conf`, память, процессоры), `troubleshooting.md`, `checklist.md`, `how-it-works.md`, `development.md` (структура, API, тесты, планы).
- Новая возможность — описать в `docs/` и строкой в `CHANGELOG.md`; новый маршрут API — в `docs/development.md`; новая настройка — в `docs/settings.md` и `etc/panel.conf.example`. Ссылки и якоря проверять (GitHub: нижний регистр, без знаков препинания, пробелы → `-`).
- **Английские копии:** `README.en.md`, `CHANGELOG.en.md`, `docs/en/*.md` (все документы, кроме исторической `docs/spec.md`), `etc/panel.conf.example.en` — любое изменение русского текста повторять в английском. В начале каждого документа — строка выбора языка. `tests/lint_docs.lua` проверяет ссылки, якоря и наличие английских копий. `CLAUDE.md` и комментарии в коде — только по-русски.
