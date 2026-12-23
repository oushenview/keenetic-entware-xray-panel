/* keenetic-entware-xray-panel — интерфейс. Vanilla ES2020, без зависимостей и CDN.
 * Данные из API выводятся только через textContent: HTML из ответов не вставляется. */
'use strict';

(function () {
  const root = document.documentElement;

  // ---------- Язык: ru или en ----------
  // Главный выбор хранится на роутере (файл lang, его отдаёт /status как lang, меняет
  // POST /lang). Здесь — копия в localStorage, чтобы страница сразу открывалась на нужном
  // языке; без неё — ?lang= в адресе (если хранилище недоступно), иначе язык браузера.
  // Все тексты пишутся парами L('по-русски', 'in English'); при смене языка страница
  // перезагружается, поэтому таблицы с L() можно строить при загрузке.
  const LANGS = ['ru', 'en'];
  let LANG = new URLSearchParams(location.search).get('lang');
  if (!LANGS.includes(LANG)) {
    try { LANG = localStorage.getItem('xp-lang'); } catch (e) { /* приватный режим */ }
  }
  if (!LANGS.includes(LANG)) LANG = /^ru\b/i.test(navigator.language || '') ? 'ru' : 'en';
  const L = (ru, en) => (LANG === 'en' ? en : ru);
  const LOCALE = L('ru-RU', 'en-GB');
  root.lang = LANG;

  // ---------- Тема: применяется сразу, до отрисовки страницы ----------
  const THEMES = ['auto', 'light', 'dark'];
  const THEME_ICONS = { auto: '◐', light: '☀', dark: '☾' };
  const THEME_NAMES = { auto: L('авто', 'auto'), light: L('светлая', 'light'), dark: L('тёмная', 'dark') };
  let theme = 'auto';
  try { theme = localStorage.getItem('xp-theme') || 'auto'; } catch (e) { /* приватный режим */ }
  if (!THEMES.includes(theme)) theme = 'auto';
  const applyTheme = () => {
    if (theme === 'auto') root.removeAttribute('data-theme');
    else root.setAttribute('data-theme', theme);
  };
  applyTheme();

  // ---------- Константы ----------
  const API = 'cgi-bin/api.lua';
  const FINAL = new Set(['ok', 'failed', 'rolled_back', 'critical', 'interrupted']);
  const POLL_STATUS_ACTIVE = 5000;
  const POLL_STATUS_IDLE = 15000;
  const POLL_JOB = 1000;
  const MAX_BODY = 60000;

  const KIND_TITLES = {
    apply: L('Применение конфига', 'Applying a config'),
    'rollback-config': L('Возврат предыдущего конфига', 'Restoring the previous config'),
    restart: L('Перезапуск Xray', 'Restarting Xray'),
    'core-check': L('Проверка обновлений ядра', 'Checking for core updates'),
    'core-upgrade': L('Обновление ядра Xray', 'Upgrading the Xray core'),
    'core-rollback': L('Возврат к резервному ядру', 'Switching to the backup core'),
    'core-delete-backup': L('Удаление резервной копии ядра', 'Deleting the core backup'),
    'core-install': L('Установка ядра Xray', 'Installing the Xray core'),
    watchdog: L('Сторож: перезапуск Xray', 'Watchdog: restarting Xray'),
    'updates-check': L('Проверка обновлений', 'Checking for updates'),
    'panel-upgrade': L('Обновление панели', 'Updating the panel'),
    'panel-rollback': L('Возврат прежней версии панели', 'Going back to the previous panel version'),
    'pkgs-upgrade': L('Обновление пакетов панели', 'Upgrading the panel packages'),
    'sub-set': L('Подключение подписки', 'Connecting the subscription'),
    'sub-update': L('Обновление подписки', 'Updating the subscription'),
    'sub-delete': L('Удаление подписки', 'Deleting the subscription'),
    failover: L('Поиск рабочего сервера', 'Looking for a working server'),
    failback: L('Возврат на выбранный сервер', 'Switching back to the selected server'),
  };
  // Эти операции на несколько секунд останавливают веб-сервер панели.
  const RESTARTS_PANEL = new Set(['panel-upgrade', 'panel-rollback', 'pkgs-upgrade']);
  const STEP_LABELS = {
    test: L('Проверка конфига (xray run -test)', 'Config check (xray run -test)'),
    backup: L('Резервная копия текущего конфига', 'Backup of the current config'),
    replace: L('Запись нового конфига', 'Writing the new config'),
    restart: L('Перезапуск Xray', 'Restarting Xray'),
    verify: L('Проверка: процесс жив и порт слушается', 'Check: the process is alive and the port is listening'),
    rollback: L('Автоматический откат', 'Automatic rollback'),
    update: L('Обновление списка пакетов', 'Updating the package list'),
    compare: L('Сравнение версий', 'Comparing versions'),
    prepare: L('Подготовка и копия текущего ядра', 'Preparation and a copy of the current core'),
    install: L('Установка пакета xray-core', 'Installing the xray-core package'),
    check: L('Проверка нового ядра', 'Checking the new core'),
    delete: L('Удаление файла', 'Deleting the file'),
    init: L('Создание скрипта автозапуска S24xray', 'Creating the S24xray startup script'),
    download: L('Загрузка подписки', 'Downloading the subscription'),
    save: L('Сохранение списка серверов', 'Saving the server list'),
    probe: L('Проверка: открываются ли сайты', 'Check: do sites open'),
    panel: L('Новая версия панели', 'A new panel version'),
  };
  // Названия шагов, которые у этой операции значат другое, чем обычно.
  const KIND_STEP_LABELS = {
    failover: {
      select: L('Какие серверы отвечают', 'Which servers respond'),
      check: L('Проверка серверов — туннель пока на прежнем', 'Checking servers while the tunnel stays on the current one'),
      switch: L('Переключение', 'Switching'),
      rollback: L('Возврат прежнего сервера', 'Restoring the previous server'),
    },
    failback: {
      select: L('Отвечает ли выбранный сервер', 'Does the selected server respond'),
      check: L('Проверка сервера — туннель пока на запасном', 'Checking the server while the tunnel stays on the spare one'),
      switch: L('Переключение', 'Switching'),
      rollback: L('Возврат запасного сервера', 'Restoring the spare server'),
    },
    'panel-upgrade': {
      download: L('Скачивание новой версии', 'Downloading the new version'),
      unpack: L('Распаковка архива', 'Unpacking the archive'),
      install: L('Проверка новой версии и замена файлов', 'Checking the new version and replacing the files'),
      rollback: L('Возврат прежней версии', 'Restoring the previous version'),
    },
    'panel-rollback': {
      check: L('Проверка прежней версии', 'Checking the previous version'),
      swap: L('Замена файлов панели', 'Replacing the panel files'),
      verify: L('Проверка: панель отвечает', 'Check: the panel responds'),
      rollback: L('Возврат нынешней версии', 'Restoring the current version'),
    },
    'pkgs-upgrade': {
      prepare: L('Что можно обновить', 'What can be upgraded'),
      download: L('Скачивание пакетов', 'Downloading the packages'),
      install: L('Копия прежних пакетов и установка новых', 'A copy of the previous packages and installing the new ones'),
      check: L('Проверка программ и панели', 'Checking the programs and the panel'),
      rollback: L('Возврат прежних пакетов', 'Restoring the previous packages'),
    },
  };
  const FINAL_TITLES = {
    ok: L('Готово', 'Done'),
    rolled_back: L('Изменения отменены автоматически', 'Changes were rolled back automatically'),
    failed: L('Не получилось', 'Failed'),
    critical: L('Нужна ручная проверка', 'A manual check is needed'),
    interrupted: L('Операция прервана', 'The operation was interrupted'),
  };
  const FINAL_CLASS = { ok: 'ok', rolled_back: 'warn', failed: 'bad', critical: 'bad', interrupted: 'warn' };

  function stepLabel(kind, step) {
    if (KIND_STEP_LABELS[kind] && KIND_STEP_LABELS[kind][step]) return KIND_STEP_LABELS[kind][step];
    if (step === 'swap') return kind === 'core-rollback' ? L('Замена ядра на резервное', 'Switching to the backup core') : L('Замена конфига на предыдущий', 'Swapping in the previous config');
    if (step === 'check' && kind === 'core-rollback') return L('Проверка резервного ядра', 'Checking the backup core');
    if (step === 'test' && kind === 'rollback-config') return L('Проверка предыдущего конфига', 'Checking the previous config');
    if (step === 'delete' && kind === 'sub-delete') return L('Удаление подписки', 'Deleting the subscription');
    if (kind === 'core-install') {
      if (step === 'prepare') return L('Проверка, что уже установлено', 'Checking what is already installed');
      if (step === 'check') return L('Проверка ядра (xray version)', 'Checking the core (xray version)');
      if (step === 'test') return L('Проверка текущего конфига', 'Checking the current config');
      if (step === 'restart') return L('Запуск Xray', 'Starting Xray');
    }
    return STEP_LABELS[step] || step;
  }

  // ---------- Состояние ----------
  const S = {
    tab: 'status',
    mode: 'link',
    status: null,
    statusTimer: 0,
    statusLoading: false,
    netWarned: false,
    core: null,
    updates: null,
    panelVersion: '',
    reload: false,
    job: null,
    jobTimer: 0,
    sheetOpen: false,
    jsonLoaded: false,
    jsonDirty: false,
    fmTouched: false,
    sub: null,
    subEditing: false,
    srvQuery: '',
    srvFilter: '',
    srvLimit: 40,
    afterJob: null,
  };

  // ---------- DOM ----------
  const $ = (id) => document.getElementById(id);

  function h(tag, props, ...children) {
    const el = document.createElement(tag);
    if (props) {
      for (const [k, v] of Object.entries(props)) {
        if (v == null || v === false) continue;
        if (k === 'class') el.className = v;
        else el.setAttribute(k, v === true ? '' : String(v));
      }
    }
    for (const c of children) {
      if (c == null || c === false) continue;
      el.append(c instanceof Node ? c : document.createTextNode(String(c)));
    }
    return el;
  }

  function clear(el) {
    while (el.firstChild) el.removeChild(el.firstChild);
  }

  function setKV(dl, rows) {
    clear(dl);
    for (const row of rows) {
      if (!row) continue;
      const [k, v, cls] = row;
      if (v == null || v === '') continue;
      dl.append(h('dt', null, k), h('dd', cls ? { class: cls } : null, v));
    }
  }

  function setBadge(el, kind, text) {
    el.className = 'badge' + (kind ? ' ' + kind : '');
    el.textContent = text || '';
  }

  function notice(kind, title, lines, extra) {
    const n = h('div', { class: 'notice ' + kind });
    if (title) n.append(h('p', null, h('strong', null, title)));
    if (lines && lines.length) {
      const ul = h('ul');
      for (const l of lines) ul.append(h('li', null, l));
      n.append(ul);
    }
    if (extra) n.append(extra);
    return n;
  }

  // ---------- Форматирование ----------
  const nf1 = new Intl.NumberFormat(LOCALE, { maximumFractionDigits: 1 });

  function fmtKB(kb) {
    if (kb == null) return '';
    if (kb >= 1048576) return nf1.format(kb / 1048576) + L(' ГБ', ' GB');
    if (kb >= 1024) return nf1.format(kb / 1024) + L(' МБ', ' MB');
    return Math.round(kb) + L(' КБ', ' KB');
  }

  function fmtBytes(b) {
    if (b == null) return '';
    return b < 1024 ? b + L(' Б', ' B') : fmtKB(b / 1024);
  }

  function fmtDuration(sec) {
    if (sec == null) return '';
    sec = Math.max(0, Math.floor(sec));
    const d = Math.floor(sec / 86400);
    const hh = Math.floor((sec % 86400) / 3600);
    const m = Math.floor((sec % 3600) / 60);
    if (d) return L(`${d} д ${hh} ч`, `${d} d ${hh} h`);
    if (hh) return L(`${hh} ч ${m} мин`, `${hh} h ${m} min`);
    if (m) return L(`${m} мин ${sec % 60} с`, `${m} min ${sec % 60} s`);
    return L(`${sec} с`, `${sec} s`);
  }

  function fmtTime(unix) {
    if (!unix) return '';
    return new Date(unix * 1000).toLocaleString(LOCALE, {
      day: 'numeric', month: 'short', hour: '2-digit', minute: '2-digit',
    });
  }

  function fmtDate(unix) {
    if (!unix) return '';
    return new Date(unix * 1000).toLocaleDateString(LOCALE, { day: 'numeric', month: 'long', year: 'numeric' });
  }

  // День выпуска: «2027-01-20».
  function fmtDay(day) {
    return new Date(day + 'T00:00:00').toLocaleDateString(LOCALE, { day: 'numeric', month: 'long', year: 'numeric' });
  }

  function plural(n, one, few, many) {
    const m10 = n % 10;
    const m100 = n % 100;
    if (m10 === 1 && m100 !== 11) return one;
    if (m10 >= 2 && m10 <= 4 && (m100 < 12 || m100 > 14)) return few;
    return many;
  }

  function fmtEvery(sec) {
    return sec % 60 === 0 ? L(`${sec / 60} мин`, `${sec / 60} min`) : L(`${sec} с`, `${sec} s`);
  }

  // ---------- API ----------
  class ApiError extends Error {
    constructor(status, code, message, details) {
      super(message);
      this.status = status;
      this.code = code;
      this.details = Array.isArray(details) ? details : [];
    }
  }

  async function api(method, path, body) {
    const opts = { method, credentials: 'same-origin', cache: 'no-store', headers: {} };
    if (method === 'POST') {
      opts.headers['Content-Type'] = 'application/json';
      opts.headers['X-Requested-With'] = 'xray-panel';
      opts.body = JSON.stringify(body || {});
      if (opts.body.length > MAX_BODY) {
        throw new ApiError(413, 'too_big', L('Слишком большой конфиг: панель принимает до 64 КБ.', 'The config is too large: the panel accepts up to 64 KB.'));
      }
    }
    let res;
    try {
      res = await fetch(API + path, opts);
    } catch (e) {
      throw new ApiError(0, 'network', L('Нет связи с роутером. Проверьте, что устройство в домашней сети.', 'No connection to the router. Check that the device is on the home network.'));
    }
    if (res.status === 401) throw new ApiError(401, 'auth', L('Нужно войти заново — обновите страницу.', 'You need to sign in again: reload the page.'));
    if (res.status === 413) throw new ApiError(413, 'too_big', L('Слишком большой запрос: панель принимает до 64 КБ.', 'The request is too large: the panel accepts up to 64 KB.'));
    let data = null;
    try { data = await res.json(); } catch (e) { /* не JSON */ }
    if (!data || typeof data !== 'object') {
      throw new ApiError(res.status, 'bad_response', L(`Неожиданный ответ панели (HTTP ${res.status}).`, `Unexpected panel response (HTTP ${res.status}).`));
    }
    if (!data.ok) {
      const e = data.error || {};
      throw new ApiError(res.status, e.code || 'error', e.message || L('Ошибка', 'Error'), e.details);
    }
    return data.data;
  }

  // ---------- Уведомления и подтверждения ----------
  let toastTimer = 0;
  function toast(msg, kind) {
    const t = $('toast');
    t.textContent = msg;
    t.className = 'toast' + (kind ? ' ' + kind : '');
    t.hidden = false;
    clearTimeout(toastTimer);
    toastTimer = setTimeout(() => { t.hidden = true; }, kind === 'bad' || kind === 'warn' ? 8000 : 3500);
  }

  function showError(e) {
    let msg = e && e.message ? e.message : String(e);
    if (e && Array.isArray(e.details) && e.details.length) msg += ': ' + e.details.join('; ');
    toast(msg, 'bad');
  }

  // extra — необязательный элемент под текстом (например, переключатель).
  function confirmBox(title, text, yesLabel, danger, extra) {
    return new Promise((resolve) => {
      const ov = $('confirm');
      const yes = $('confirm-yes');
      const no = $('confirm-no');
      $('confirm-title').textContent = title;
      $('confirm-text').textContent = text;
      const box = $('confirm-extra');
      clear(box);
      if (extra) box.append(extra);
      box.hidden = !extra;
      yes.textContent = yesLabel || L('Да', 'Yes');
      yes.className = 'btn ' + (danger ? 'danger' : 'primary');
      const onKey = (ev) => { if (ev.key === 'Escape') done(false); };
      const done = (v) => {
        ov.hidden = true;
        yes.onclick = null;
        no.onclick = null;
        ov.onclick = null;
        document.removeEventListener('keydown', onKey);
        resolve(v);
      };
      yes.onclick = () => done(true);
      no.onclick = () => done(false);
      ov.onclick = (ev) => { if (ev.target === ov) done(false); };
      document.addEventListener('keydown', onKey);
      ov.hidden = false;
      no.focus();
    });
  }

  async function withBusy(btn, label, fn) {
    const old = btn.textContent;
    btn.disabled = true;
    btn.textContent = label;
    try {
      return await fn();
    } finally {
      btn.textContent = old;
      btn.disabled = false;
      updateLocks();
    }
  }

  // ---------- Вкладки ----------
  const TABS = ['status', 'servers', 'config', 'updates'];

  function showTab(name, updateHash) {
    if (name === 'core') name = 'updates'; // так вкладка называлась до 1.5.0
    if (!TABS.includes(name)) name = 'status';
    S.tab = name;
    for (const b of document.querySelectorAll('.tabs [data-tab]')) {
      b.setAttribute('aria-selected', String(b.dataset.tab === name));
    }
    for (const t of TABS) $('tab-' + t).hidden = t !== name;
    if (updateHash && location.hash !== '#' + name) history.replaceState(null, '', '#' + name);
    if (name === 'status') {
      refreshStatus();
      refreshLog();
    } else if (name === 'servers') {
      loadSub();
    } else if (name === 'config') {
      renderConfigBackup();
      if (S.mode === 'json' && !S.jsonLoaded) loadJson(false);
    } else if (name === 'updates') {
      loadUpdates();
    }
  }

  // ---------- Статус ----------
  function scheduleStatus() {
    clearTimeout(S.statusTimer);
    if (document.hidden) return;
    S.statusTimer = setTimeout(refreshStatus, S.tab === 'status' ? POLL_STATUS_ACTIVE : POLL_STATUS_IDLE);
  }

  function setPill(kind, text) {
    const p = $('pill');
    p.className = 'pill' + (kind ? ' ' + kind : '');
    p.textContent = text;
  }

  async function refreshStatus() {
    if (S.statusLoading) return;
    S.statusLoading = true;
    try {
      const d = await api('GET', '/status');
      // Язык сменили на роутере (с другого устройства или установщиком) — перейти на него.
      if (LANGS.includes(d.lang) && d.lang !== LANG && reloadInLang(d.lang)) return;
      S.status = d;
      S.netWarned = false;
      if (panelReplaced(d)) return;
      renderStatus(d);
      if (S.tab === 'status' && $('log-auto').checked) refreshLog();
    } catch (e) {
      setPill('bad', L('Нет связи', 'No connection'));
      if (!(e.code === 'network' && S.netWarned)) showError(e);
      S.netWarned = e.code === 'network';
    } finally {
      S.statusLoading = false;
      scheduleStatus();
    }
  }

  // Панель обновили или вернули прежнюю версию (кнопкой, по SSH, с другого устройства):
  // открытая страница — от другой версии, её нужно перезагрузить. Не под руку: не пока
  // открыто окно операции и не когда в поле JSON есть несохранённые правки.
  function panelReplaced(d) {
    const v = (d.panel && d.panel.version) || '';
    if (!S.panelVersion) S.panelVersion = v;
    S.reload = v !== '' && v !== S.panelVersion;
    if (!S.reload || S.sheetOpen || S.jsonDirty || !$('confirm').hidden) return false;
    location.reload();
    return true;
  }

  function meter(label, text, frac, cls) {
    const fill = h('i');
    fill.style.width = Math.max(0, Math.min(100, frac * 100)).toFixed(1) + '%';
    return h('div', { class: 'meter' },
      h('div', { class: 'meter-head' }, h('span', null, label), h('span', null, text)),
      h('div', { class: 'bar' + (cls ? ' ' + cls : '') }, fill));
  }

  // Лимиты памяти Go из скрипта запуска; если они не те, что панель советует
  // для этого объёма памяти, — подсказка.
  function limitsRow(lim, prof) {
    if (!lim) return null;
    if (!lim.gomemlimit) return [L('Лимит памяти', 'Memory limit'), L('не задан в скрипте запуска', 'not set in the startup script'), 'warn-text'];
    let text = `${lim.gomemlimit}, GOGC ${lim.gogc || '—'}`;
    if (prof && (prof.gomemlimit !== lim.gomemlimit || (lim.gogc && prof.gogc !== lim.gogc))) {
      text += L(` (для этого роутера советуем ${prof.gomemlimit} и ${prof.gogc})`, ` (for this router we recommend ${prof.gomemlimit} and ${prof.gogc})`);
    }
    return [L('Лимит памяти', 'Memory limit'), text];
  }

  const WD_REASONS = {
    dead: L('процесс завершился', 'the process exited'),
    port: L('не слушал порт', 'did not listen on the port'),
    boot: L('не запустился при включении роутера', 'did not start when the router booted'),
  };

  function watchdogRow(w) {
    if (!w) return null;
    if (!w.enabled) return [L('Сторож', 'Watchdog'), L('выключен (WATCHDOG_INTERVAL=0)', 'off (WATCHDOG_INTERVAL=0)')];
    if (!w.pidfile) return [L('Сторож', 'Watchdog'), L('не следит: скрипт запуска не пишет PID-файл', 'not watching: the startup script does not write a PID file'), 'warn-text'];
    if (w.stale) return [L('Сторож', 'Watchdog'), L('не отвечает — перезапустите панель: S85xray-panel restart', 'not responding: restart the panel with S85xray-panel restart'), 'warn-text'];
    if (w.gave_up) return [L('Сторож', 'Watchdog'), L('перестал перезапускать Xray — см. предупреждение выше', 'stopped restarting Xray, see the warning above'), 'bad'];
    let text = L(`следит, проверка раз в ${w.interval} с`, `watching, checks every ${w.interval} s`);
    if (w.last_restart) {
      text += L(`; перезапускал Xray ${fmtTime(w.last_restart)}`, `; restarted Xray ${fmtTime(w.last_restart)}`)
        + (WD_REASONS[w.last_reason] ? ` (${WD_REASONS[w.last_reason]})` : '');
    }
    return [L('Сторож', 'Watchdog'), text];
  }

  function renderStatus(d) {
    const x = d.xray || {};
    if (x.running && x.listen_tcp) setPill('ok', L('Xray работает', 'Xray is running'));
    else if (x.running) setPill('warn', L('Xray без порта', 'Xray without a port'));
    else setPill('bad', L('Xray остановлен', 'Xray is stopped'));

    // Предупреждения
    const w = $('warnings');
    clear(w);
    for (const msg of d.warnings || []) w.append(notice('warn', null, null, h('p', null, msg)));
    if (d.config_error) w.append(notice('bad', null, null, h('p', null, d.config_error)));

    // Xray
    if (x.running) setBadge($('x-badge'), x.listen_tcp ? 'ok' : 'warn', x.listen_tcp ? L('работает', 'running') : L('порт не слушается', 'port not listening'));
    else setBadge($('x-badge'), 'bad', L('остановлен', 'stopped'));
    let version = x.version || (x.binary_exists ? L('не определена', 'unknown') : L('ядро не установлено', 'core not installed'));
    if (x.version && !x.finalmask_supported) version += L(' (без finalmask)', ' (no finalmask)');
    setKV($('x-kv'), [
      [L('Версия', 'Version'), version],
      x.running && ['PID', String(x.pid)],
      x.running && [L('Работает', 'Uptime'), fmtDuration(x.uptime_sec)],
      x.running && x.rss_kb != null && [L('Память', 'Memory'), fmtKB(x.rss_kb) + (x.hwm_kb ? L(` (пик ${fmtKB(x.hwm_kb)})`, ` (peak ${fmtKB(x.hwm_kb)})`) : '')],
      // Только TCP: UDP-сокет Xray 26+ открывает на время UDP ASSOCIATE.
      [L('SOCKS-порт', 'SOCKS port'), x.listen_tcp ? L('слушает', 'listening') : L('не слушается', 'not listening'),
        x.listen_tcp ? 'ok' : (x.running ? 'warn-text' : 'bad')],
      limitsRow(x.init_limits, d.mem_profile),
      watchdogRow(d.watchdog),
    ]);

    // Proxy0
    const p = d.proxy || {};
    if (!p.available) {
      setBadge($('p-badge'), '', L('нет данных', 'no data'));
      setKV($('p-kv'), [['Proxy0', p.error || L('нет данных', 'no data')]]);
    } else if (!p.found) {
      setBadge($('p-badge'), 'bad', L('не найден', 'not found'));
      setKV($('p-kv'), [[L('Интерфейс', 'Interface'), p.error || p.name]]);
    } else {
      setBadge($('p-badge'), p.up ? 'ok' : 'bad', p.up ? L('подключён', 'connected') : L('отключён', 'disconnected'));
      const state = [p.state, p.link && `link ${p.link}`, p.connected && `connected ${p.connected}`]
        .filter(Boolean).join(', ');
      const rows = [
        [L('Интерфейс', 'Interface'), p.name + (p.description ? ` — ${p.description}` : '')],
        [L('Состояние', 'State'), state],
        [L('Адрес', 'Address'), p.address],
        [L('Подключён', 'Connected for'), p.uptime != null ? fmtDuration(p.uptime) : ''],
      ];
      for (const [k, v] of Object.entries(p.extra || {}).slice(0, 3)) rows.push([k, v]);
      setKV($('p-kv'), rows);
    }

    // Сервер
    const s = d.server;
    if (s) {
      const fm = s.finalmask || {};
      const fmText = fm.enabled
        ? L(`включена: ${fm.packets || 'tlshello'}, ${fm.length || '?'}${fm.delay ? `, задержка ${fm.delay}` : ''}`, `on: ${fm.packets || 'tlshello'}, ${fm.length || '?'}${fm.delay ? `, delay ${fm.delay}` : ''}`)
        : L('выключена', 'off');
      setKV($('s-kv'), [
        [L('Адрес', 'Address'), `${s.address || '?'}:${s.port || '?'}`],
        [L('Название', 'Name'), s.sub_name],
        [L('Выбран', 'Selected'), s.main_name ? L(`«${s.main_name}» — пока не работает, туннель на запасном`, `“${s.main_name}”: not working now, the tunnel uses a spare one`) : '', 'warn-text'],
        [L('Протокол', 'Protocol'), [s.protocol, s.network, s.security].filter(Boolean).join(' / ')],
        ['SNI', s.sni],
        [L('Отпечаток', 'Fingerprint'), s.fingerprint],
        ['Flow', s.flow],
        ['UUID', s.uuid_masked],
        [L('Фрагментация', 'Fragmentation'), fmText],
      ]);
    } else {
      setKV($('s-kv'), [[L('Конфиг', 'Config'), d.config_error ? L('ошибка — см. сообщение выше', 'error, see the message above') : L('нет данных о сервере', 'no server data')]]);
    }
    const cb = (d.backups && d.backups.config) || {};
    $('s-backup').textContent = cb.exists
      ? L(`Предыдущий конфиг сохранён ${fmtTime(cb.mtime)}${cb.address ? ` (сервер ${cb.address}:${cb.port})` : ''}.`, `The previous config was saved ${fmtTime(cb.mtime)}${cb.address ? ` (server ${cb.address}:${cb.port})` : ''}.`)
      : L('Резервной копии конфига пока нет — она появится после первого применения.', 'There is no config backup yet: it will appear after the first apply.');

    renderUplink(d.uplink);

    // Роутер
    const mem = $('mem');
    clear(mem);
    const m = d.memory;
    if (m && m.ram_total_kb) {
      const used = m.ram_total_kb - m.ram_available_kb;
      const ramCls = m.ram_available_kb < 16384 ? 'bad' : (m.ram_available_kb < 24576 ? 'warn' : '');
      mem.append(meter(L('Оперативная память', 'RAM'), L(`свободно ${fmtKB(m.ram_available_kb)} из ${fmtKB(m.ram_total_kb)}`, `${fmtKB(m.ram_available_kb)} free of ${fmtKB(m.ram_total_kb)}`),
        used / m.ram_total_kb, ramCls));
      if (m.swap_total_kb > 0) {
        mem.append(meter(L('Подкачка (swap)', 'Swap'), L(`занято ${fmtKB(m.swap_used_kb)} из ${fmtKB(m.swap_total_kb)}`, `${fmtKB(m.swap_used_kb)} used of ${fmtKB(m.swap_total_kb)}`),
          m.swap_used_kb / m.swap_total_kb, m.swap_used_kb > 65536 ? 'warn' : ''));
      }
    }
    const prof = d.mem_profile;
    setKV($('r-kv'), [
      prof && [L('Класс памяти', 'Memory class'), L(`${prof.class === 512 ? '512 МБ и больше' : prof.class + ' МБ'}`, `${prof.class === 512 ? '512 MB or more' : prof.class + ' MB'}`)
        + L(` — лимиты для Xray ${prof.gomemlimit} и GOGC ${prof.gogc}${prof.auto ? '' : ' (из panel.conf)'}`, `: Xray limits ${prof.gomemlimit} and GOGC ${prof.gogc}${prof.auto ? '' : ' (from panel.conf)'}`)],
      [L('Журнал Xray', 'Xray log'), d.log ? L(`${fmtBytes(d.log.size)} (обрезается после ${d.log.max_kb} КБ)`, `${fmtBytes(d.log.size)} (trimmed after ${d.log.max_kb} KB)`) : ''],
      [L('Панель', 'Panel'), d.panel ? L(`версия ${d.panel.version}`, `version ${d.panel.version}`)
        + (d.panel.update ? L(` (вышла ${d.panel.update} — вкладка «Обновления»)`, ` (${d.panel.update} is out, see the “Updates” tab)`) : '') : ''],
    ]);
    const news = d.panel && d.panel.update;
    const tb = $('tabbtn-updates');
    tb.classList.toggle('news', !!news);
    if (news) tb.title = L(`Вышла новая версия панели: ${news}`, `A new panel version is out: ${news}`);
    else tb.removeAttribute('title');
    $('footer-version').textContent = d.panel ? `keenetic-entware-xray-panel ${d.panel.version}` : '';

    renderConfigBackup();
    updateLocks();

    // Операция идёт (например, запущена с другого устройства) — показать её ход.
    // Плановое обновление подписки (id «su-…», запускает сторож) окно не открывает:
    // кнопки на это время и так заблокированы.
    const j = d.job;
    if (j && (j.status === 'running' || j.status === 'queued') && !S.sheetOpen
      && !String(j.id || '').startsWith('su-')) watchJob(j.id, j.kind);
  }

  // ---------- Готовность к работе без присмотра (GET /ready) ----------
  function readyCheck() {
    return withBusy($('btn-ready'), L('Проверяю, около 10 секунд…', 'Checking, about 10 seconds…'), async () => {
      try {
        const r = await api('GET', '/ready');
        const list = $('rd-list');
        clear(list);
        for (const level of ['bad', 'warn']) {
          for (const i of r.items) if (i.level === level) list.append(notice(level, i.text, null, i.hint ? h('p', null, i.hint) : null));
        }
        const fine = r.items.filter((i) => i.level === 'ok');
        if (fine.length) {
          const ul = h('ul', { class: 'events' });
          for (const i of fine) ul.append(h('li', null, '✓ ' + i.text));
          const n = fine.length;
          list.append(h('details', r.bad + r.warn ? null : { open: true }, h('summary', null, L('В порядке: ', 'Fine: ') + n), ul));
        }
        list.hidden = false;
        $('rd-hint').hidden = true;
        const badge = $('rd-badge');
        if (r.bad) setBadge(badge, 'bad', L(`исправить: ${r.bad}`, `to fix: ${r.bad}`));
        else if (r.warn) setBadge(badge, 'warn', L(`замечаний: ${r.warn}`, `notes: ${r.warn}`));
        else setBadge(badge, 'ok', L('всё готово', 'all set'));
      } catch (e) {
        showError(e);
      }
    });
  }

  // ---------- Удалённый доступ: связь самого роутера с облаком KeenDNS и DNS ----------
  function renderUplink(u) {
    $('ul-card').hidden = !u;
    if (!u) return;
    const box = $('ul-enabled');
    box.checked = u.enabled;
    box.disabled = !u.interval;
    const live = u.state === 'ok' && !u.stale;
    $('btn-ul-check').hidden = !(live && u.access === 'cloud');
    const events = $('ul-events');
    clear(events);
    for (const line of u.events || []) events.append(h('li', null, line));

    const badge = $('ul-badge');
    const hint = $('ul-hint');
    if (!live) {
      setKV($('ul-kv'), []);
      if (u.state === 'off') {
        setBadge(badge, '', L('выключено', 'off'));
        hint.textContent = u.interval
          ? L('Панель не следит за связью роутера с облаком KeenDNS и DNS-серверами.', 'The panel does not watch the router\'s connections to the KeenDNS cloud and DNS servers.')
          : L('Проверка выключена в panel.conf (UPLINK_INTERVAL=0).', 'The check is turned off in panel.conf (UPLINK_INTERVAL=0).');
      } else if (u.state === 'wait') {
        setBadge(badge, '', L('ещё не проверялся', 'not checked yet'));
        hint.textContent = L('Первая проверка — примерно через минуту после запуска панели.', 'The first check runs about a minute after the panel starts.');
      } else if (u.stale) {
        setBadge(badge, 'warn', L('проверка не идёт', 'not being checked'));
        hint.textContent = L(`Последняя проверка — ${fmtTime(u.checked) || 'неизвестно когда'}. Если так и останется, перезапустите роутер.`, `Last checked: ${fmtTime(u.checked) || 'unknown'}. If this does not change, restart the router.`);
      } else {
        setBadge(badge, 'warn', L('нет данных', 'no data'));
        hint.textContent = L('KeeneticOS не ответила на запрос панели. Она спросит снова через минуту.', 'KeeneticOS did not answer the panel\'s request. The panel will ask again in a minute.');
      }
      return;
    }

    const path = (way, since) => (way === 'vpn'
      ? L('через VPN', 'through the VPN') + (since ? L(` с ${fmtTime(since)}`, ` since ${fmtTime(since)}`) : '')
      : L('напрямую', 'direct'));
    const rows = [[L('Имя', 'Name'), u.name]];
    hint.textContent = '';
    if (u.access === 'cloud') {
      if (u.outside === true) setBadge(badge, 'ok', L('виден снаружи', 'visible from outside'));
      else if (u.outside === false) setBadge(badge, 'bad', L('не виден снаружи', 'not visible from outside'));
      else setBadge(badge, '', L('неизвестно', 'unknown'));
      rows.push(u.outside === true ? [L('Проверен', 'Checked'), fmtTime(u.checked)]
        : u.outside === false ? [L('Не виден', 'Not visible for'), u.down_for >= 60 ? fmtDuration(u.down_for) : L('меньше минуты', 'less than a minute'), 'bad']
          : [L('Проверка', 'Check'), L('идёт через VPN, а он не отвечает', 'goes through the VPN, which does not respond'), 'warn-text']);
      rows.push([L('Облако KeenDNS', 'KeenDNS cloud'), path(u.cloud, u.cloud_since)]);
    } else if (u.access === 'direct') {
      setBadge(badge, '', L('без облака', 'without the cloud'));
      hint.textContent = L('У роутера прямой доступ из интернета, облако KeenDNS ему не нужно.', 'The router is reachable from the internet directly and does not need the KeenDNS cloud.');
    } else {
      setBadge(badge, '', L('нет имени KeenDNS', 'no KeenDNS name'));
      hint.textContent = L('Чтобы подключаться к роутеру издалека, задайте ему имя KeenDNS в KeeneticOS.', 'To connect to the router remotely, set a KeenDNS name for it in KeeneticOS.');
    }
    rows.push([L('DNS роутера', 'Router DNS'), u.dns_ok === false ? L('не отвечает', 'not responding') : path(u.dns, u.dns_since), u.dns_ok === false ? 'bad' : null]);
    setKV($('ul-kv'), rows);
  }

  async function uplinkToggle(ev) {
    const on = ev.target.checked;
    const u = (S.status && S.status.uplink) || {};
    if (!on && (u.cloud === 'vpn' || u.dns === 'vpn')) {
      ev.target.checked = true;
      const yes = await confirmBox(L('Вернуть прямой путь?', 'Go back to the direct path?'),
        L('Сейчас связь роутера идёт через VPN: напрямую она не работала. Если вы подключены издалека, доступ к роутеру может пропасть, и включить это снова получится только из домашней сети.', 'The router\'s connections go through the VPN now because the direct path did not work. If you are connected remotely, you may lose access to the router and will only be able to turn this back on from the home network.'),
        L('Выключить', 'Turn off'), true);
      if (!yes) return;
      ev.target.checked = false;
    }
    try {
      await api('POST', '/uplink/prefs', { enabled: on });
      toast(on ? L('Включено', 'On') : L('Выключено', 'Off'), 'ok');
    } catch (e) {
      showError(e);
    }
    refreshStatus();
  }

  function uplinkCheck() {
    return withBusy($('btn-ul-check'), L('Проверяю…', 'Checking…'), async () => {
      try {
        const r = await api('POST', '/uplink/check', {});
        if (r.outside === true) toast(L('Роутер виден снаружи', 'The router is visible from outside'), 'ok');
        else if (r.outside === false) toast(L('Роутер снаружи не виден', 'The router is not visible from outside'), 'bad');
        else toast(L('Проверить не удалось: ', 'Could not check: ') + (r.reason || '?'), 'warn');
      } catch (e) {
        showError(e);
      }
    });
  }

  function updateLocks() {
    const st = S.status;
    const busy = !!(st && st.busy) || !!S.job;
    const cfgBak = !!(st && st.backups && st.backups.config && st.backups.config.exists);
    const coreBak = !!(st && st.backups && st.backups.core && st.backups.core.exists);
    for (const b of document.querySelectorAll('[data-busy-lock]')) b.disabled = busy;
    if (!cfgBak) $('btn-cfg-rollback').disabled = true;
    $('btn-status-rollback').hidden = !cfgBak;
    if (!coreBak) {
      $('btn-core-rollback').disabled = true;
      $('btn-core-delete').disabled = true;
    }
    if (!(S.sub && S.sub.failover && S.sub.failover.searchable)) $('btn-fo-search').disabled = true;
  }

  // ---------- Журнал ----------
  async function refreshLog() {
    const pre = $('log');
    try {
      const d = await api('GET', '/logs?lines=150');
      const atBottom = pre.scrollTop + pre.clientHeight >= pre.scrollHeight - 24;
      if (d.lines.length) pre.textContent = d.lines.join('\n');
      else pre.textContent = d.exists ? L('Журнал пуст.', 'The log is empty.') : L(`Файла журнала нет: ${d.path}`, `There is no log file: ${d.path}`);
      if (atBottom) pre.scrollTop = pre.scrollHeight;
    } catch (e) {
      pre.textContent = L('Не удалось загрузить журнал: ', 'Could not load the log: ') + e.message;
    }
  }

  // ---------- Отчёт для диагностики ----------
  async function makeReport() {
    await withBusy($('btn-report'), L('Собираю…', 'Collecting…'), async () => {
      try {
        const d = await api('GET', '/report');
        S.report = d;
        $('report-text').value = d.text;
        $('report').hidden = false;
      } catch (e) {
        showError(e);
      }
    });
  }

  async function copyReport() {
    const ta = $('report-text');
    // navigator.clipboard работает только на https; панель открывается по http —
    // запасной путь: выделить текст и execCommand('copy').
    try {
      if (navigator.clipboard && window.isSecureContext) {
        await navigator.clipboard.writeText(ta.value);
      } else {
        ta.focus();
        ta.select();
        ta.setSelectionRange(0, ta.value.length);
        if (!document.execCommand('copy')) throw new Error('copy');
      }
      toast(L('Отчёт скопирован', 'Report copied'), 'ok');
    } catch (e) {
      ta.focus();
      ta.select();
      toast(L('Не удалось скопировать автоматически — текст выделен, скопируйте его вручную', 'Could not copy automatically: the text is selected, copy it manually'), 'warn');
    }
  }

  function saveReport() {
    if (!S.report) return;
    const blob = new Blob([S.report.text], { type: 'text/plain;charset=utf-8' });
    const url = URL.createObjectURL(blob);
    const a = h('a', { href: url, download: S.report.filename || 'xray-panel-report.txt' });
    document.body.append(a);
    a.click();
    a.remove();
    setTimeout(() => URL.revokeObjectURL(url), 10000);
  }

  async function clearLog() {
    if (!(await confirmBox(L('Очистить журнал Xray?', 'Clear the Xray log?'), L('Текущие записи журнала будут удалены.', 'The current log entries will be deleted.'), L('Очистить', 'Clear')))) return;
    try {
      await api('POST', '/logs/clear', {});
      toast(L('Журнал очищен', 'Log cleared'), 'ok');
      refreshLog();
    } catch (e) {
      showError(e);
    }
  }

  // ---------- Проверка туннеля ----------
  function probeText(p) {
    if (!p) return '—';
    const ip = p.ip_ok ? `IP ${p.ip}` : `IP: ${p.ip_error}`;
    const url = p.url_ok
      ? L(`сайт отвечает (код ${p.http_code}${p.time_ms != null ? `, ${p.time_ms} мс` : ''})`, `the site responds (code ${p.http_code}${p.time_ms != null ? `, ${p.time_ms} ms` : ''})`)
      : L(`сайт: ${p.url_error}`, `site: ${p.url_error}`);
    return `${ip}; ${url}`;
  }

  async function tunnelCheck() {
    const box = $('tc-result');
    await withBusy($('btn-tunnel'), L('Проверяю… (до 20 с)', 'Checking… (up to 20 s)'), async () => {
      try {
        const r = await api('POST', '/tunnel-check', {});
        const kind = r.verdict === 'ok' ? 'ok' : (r.verdict === 'partial' ? 'warn' : 'bad');
        const dl = h('dl', { class: 'probe' },
          h('dt', null, L('Через Proxy0', 'Through Proxy0')), h('dd', null, probeText(r.iface)),
          h('dt', null, L('Через SOCKS', 'Through SOCKS')), h('dd', null, probeText(r.socks)));
        clear(box);
        box.append(notice(kind, r.message, null, dl));
        box.hidden = false;
      } catch (e) {
        showError(e);
      }
    });
  }

  // ---------- Фоновые операции ----------
  async function startJob(path, body, kind) {
    try {
      const d = await api('POST', path, body || {});
      watchJob(d.job_id, kind);
      return d;
    } catch (e) {
      handleActionError(e);
      return null;
    }
  }

  function watchJob(id, kind) {
    S.job = { id, kind };
    S.sheetOpen = true;
    $('sheet-title').textContent = KIND_TITLES[kind] || L('Операция', 'Operation');
    clear($('sheet-steps'));
    const msg = $('sheet-msg');
    msg.textContent = L('Запускаю…', 'Starting…');
    msg.className = 'sheet-msg';
    $('sheet-log').textContent = '';
    $('sheet-logbox').open = false;
    $('sheet-close').disabled = true;
    $('sheet-hint').hidden = false;
    $('sheet').hidden = false;
    updateLocks();
    pollJob();
  }

  async function pollJob() {
    clearTimeout(S.jobTimer);
    if (!S.job) return;
    let j = null;
    try {
      j = (await api('GET', '/job')).job;
    } catch (e) {
      $('sheet-msg').textContent = RESTARTS_PANEL.has(S.job && S.job.kind)
        ? L('Панель перезапускается — подождите несколько секунд…', 'The panel is restarting, wait a few seconds…')
        : L('Нет связи с роутером, повторяю… Операция продолжается на роутере.', 'No connection to the router, retrying… The operation continues on the router.');
      S.jobTimer = setTimeout(pollJob, 2000);
      return;
    }
    if (j) {
      renderJob(j);
      if (FINAL.has(j.status)) {
        finishJob(j);
        return;
      }
    }
    if (!document.hidden) S.jobTimer = setTimeout(pollJob, POLL_JOB);
  }

  function renderJob(j) {
    const kind = j.kind || (S.job && S.job.kind);
    $('sheet-title').textContent = KIND_TITLES[kind] || L('Операция', 'Operation');
    const steps = Array.isArray(j.steps) ? j.steps : [];
    const cur = steps.indexOf(j.step);
    const failedIdx = j.failed_step ? steps.indexOf(j.failed_step) : -1;
    const running = j.status === 'running' || j.status === 'queued';
    const ol = $('sheet-steps');
    clear(ol);
    steps.forEach((st, i) => {
      let cls;
      if (failedIdx >= 0 && i === failedIdx) cls = 'failed';
      else if (failedIdx >= 0 && i > failedIdx && st !== 'rollback') cls = 'skipped';
      else if (running) cls = i < cur ? 'done' : (i === cur ? 'active' : '');
      else if (j.status === 'ok') cls = i <= cur ? 'done' : 'skipped';
      else if (st === 'rollback' && i === cur) cls = j.status === 'rolled_back' ? 'warn' : 'failed';
      else cls = i < cur ? 'done' : (i === cur ? 'failed' : 'skipped');
      ol.append(h('li', cls ? { class: cls } : null, stepLabel(kind, st)));
    });
    const msg = $('sheet-msg');
    if (FINAL.has(j.status)) {
      // Многие итоги и сами начинаются со слова «Готово».
      const title = FINAL_TITLES[j.status];
      const text = j.message || '';
      msg.textContent = text.startsWith(title) ? text : `${title}. ${text}`;
      msg.className = 'sheet-msg ' + FINAL_CLASS[j.status];
    } else {
      msg.textContent = j.message || L('Выполняется…', 'In progress…');
      msg.className = 'sheet-msg';
    }
    if (Array.isArray(j.log)) {
      const log = $('sheet-log');
      log.textContent = j.log.join('\n');
      log.scrollTop = log.scrollHeight;
    }
  }

  function finishJob(j) {
    $('sheet-close').disabled = false;
    $('sheet-hint').hidden = true;
    if (j.status !== 'ok') $('sheet-logbox').open = true;
    S.job = null;
    if (j.kind === 'apply' || j.kind === 'rollback-config' || j.kind === 'failover' || j.kind === 'failback') {
      S.jsonLoaded = false;
      S.jsonDirty = false;
    }
    // После переключения на сервер из списка — сразу проверить туннель; после применения по
    // ссылке — добавить сервер в список.
    const after = S.afterJob;
    S.afterJob = null;
    if (after && j.kind === 'apply' && j.status === 'ok') {
      if (after.kind === 'sub-check') subTunnelCheck(after.name);
      if (after.kind === 'own-add') ownAddApplied(after.link);
    }
    if (S.tab === 'servers') loadSub();
    refreshStatus();
    if (S.tab === 'updates') loadUpdates();
    if (S.tab === 'status') refreshLog();
    $('sheet-close').focus();
  }

  function closeSheet() {
    if (S.job) return;
    $('sheet').hidden = true;
    S.sheetOpen = false;
    if (S.reload) {
      location.reload();
      return;
    }
    if (S.tab === 'config' && S.mode === 'json' && !S.jsonLoaded) loadJson(false);
  }

  function handleActionError(e) {
    if (e.status === 422 || e.code === 'bad_link' || e.code === 'bad_json' || e.code === 'bad_finalmask') {
      showCfgResult('bad', e.message, e.details);
    } else {
      showError(e);
    }
  }

  // ---------- Действия на вкладке «Статус» ----------
  async function restartXray() {
    const ok = await confirmBox(L('Перезапустить Xray?', 'Restart Xray?'), L('Туннель прервётся на несколько секунд.', 'The tunnel will be interrupted for a few seconds.'), L('Перезапустить', 'Restart'));
    if (ok) startJob('/xray/restart', {}, 'restart');
  }

  // ---------- Конфиг ----------
  function setMode(mode) {
    S.mode = mode;
    for (const b of document.querySelectorAll('.segmented [data-mode]')) {
      b.setAttribute('aria-pressed', String(b.dataset.mode === mode));
    }
    $('mode-link').hidden = mode !== 'link';
    $('mode-json').hidden = mode !== 'json';
    clear($('cfg-result'));
    if (mode === 'json' && !S.jsonLoaded) loadJson(false);
  }

  function renderConfigBackup() {
    const st = S.status;
    const cb = (st && st.backups && st.backups.config) || {};
    $('cfg-backup').textContent = cb.exists
      ? L(`Сохранена ${fmtTime(cb.mtime)}${cb.address ? ` — сервер ${cb.address}:${cb.port}` : ''}. Возврат поменяет текущий и предыдущий конфиги местами.`, `Saved ${fmtTime(cb.mtime)}${cb.address ? `, server ${cb.address}:${cb.port}` : ''}. Restoring swaps the current and the previous configs.`)
      : L('Резервной копии пока нет: она появится после первого применения конфига.', 'There is no backup yet: it will appear after the first config apply.');
  }

  async function loadJson(force) {
    const ta = $('json');
    if (force && S.jsonDirty && ta.value.trim()) {
      const ok = await confirmBox(L('Загрузить текущий конфиг?', 'Load the current config?'), L('Несохранённые правки в поле будут заменены.', 'Unsaved edits in the field will be replaced.'), L('Загрузить', 'Load'));
      if (!ok) return;
    }
    try {
      const d = await api('GET', '/config');
      ta.value = d.text;
      S.jsonLoaded = true;
      S.jsonDirty = false;
    } catch (e) {
      if (e.code === 'no_config') {
        S.jsonLoaded = true;
        toast(L('Файла config.json пока нет — вставьте конфиг сюда или используйте ссылку.', 'There is no config.json yet: paste a config here or use a link.'));
      } else {
        showError(e);
      }
    }
  }

  function fillFinalmask(fm) {
    $('fm-enabled').checked = !!fm.enabled;
    $('fm-packets').value = fm.packets || 'tlshello';
    $('fm-length').value = fm.length || '10-20';
    $('fm-delay').value = fm.delay || '';
  }

  function finalmaskBody() {
    const fm = {
      enabled: $('fm-enabled').checked,
      packets: $('fm-packets').value.trim(),
      length: $('fm-length').value.trim(),
    };
    const delay = $('fm-delay').value.trim();
    if (delay) fm.delay = delay;
    return fm;
  }

  function showCfgResult(kind, title, lines, output) {
    const box = $('cfg-result');
    clear(box);
    const n = notice(kind, title, lines);
    if (output) n.append(h('pre', { class: 'log' }, output));
    box.append(n);
    if (S.tab === 'config') box.scrollIntoView({ behavior: 'smooth', block: 'nearest' });
  }

  async function parseLink() {
    const link = $('link').value.trim();
    if (!link) {
      toast(L('Вставьте ссылку vless://', 'Paste a vless:// link'), 'bad');
      return null;
    }
    try {
      const d = await api('POST', '/link/parse', { link });
      const s = d.server;
      setKV($('parsed-kv'), [
        [L('Название', 'Name'), s.remark],
        [L('Адрес', 'Address'), `${s.address}:${s.port}`],
        [L('Транспорт', 'Transport'), s.network],
        [L('Защита', 'Security'), s.security],
        ['SNI', s.sni],
        [L('Отпечаток', 'Fingerprint'), s.fingerprint],
        ['Flow', s.flow || L('нет', 'none')],
        ['UUID', s.uuid_masked],
      ]);
      const pw = $('parsed-warn');
      clear(pw);
      for (const w of d.warnings || []) pw.append(notice('warn', null, null, h('p', null, w)));
      $('parsed').hidden = false;
      $('fm-xhttp-hint').hidden = s.network !== 'xhttp';
      if (!S.fmTouched && d.finalmask) fillFinalmask(d.finalmask);
      const rw = $('replace-warn');
      clear(rw);
      if (d.replaces_custom && d.replaces_custom.length) {
        rw.append(h('p', null, h('strong', null,
          L('В текущем конфиге есть ручные настройки, которых нет в шаблоне. После применения ссылки они пропадут:', 'The current config has manual settings that are not in the template. They will be lost after applying the link:'))));
        const ul = h('ul');
        for (const x of d.replaces_custom) ul.append(h('li', null, x));
        rw.append(ul, h('p', null, L('Если они нужны — правьте конфиг на вкладке JSON.', 'If you need them, edit the config on the JSON tab.')));
        rw.hidden = false;
      } else {
        rw.hidden = true;
      }
      clear($('cfg-result'));
      return d;
    } catch (e) {
      $('parsed').hidden = true;
      $('fm-xhttp-hint').hidden = true;
      handleActionError(e);
      return null;
    }
  }

  function buildBody() {
    if (S.mode === 'link') {
      const link = $('link').value.trim();
      if (!link) {
        toast(L('Вставьте ссылку vless://', 'Paste a vless:// link'), 'bad');
        return null;
      }
      return { mode: 'link', link, finalmask: finalmaskBody() };
    }
    const text = $('json').value;
    if (!text.trim()) {
      toast(L('Поле конфига пустое', 'The config field is empty'), 'bad');
      return null;
    }
    return { mode: 'json', text };
  }

  async function testConfig() {
    const body = buildBody();
    if (!body) return;
    const btn = S.mode === 'link' ? $('btn-link-test') : $('btn-json-test');
    await withBusy(btn, L('Проверяю…', 'Checking…'), async () => {
      try {
        const d = await api('POST', '/config/test', body);
        if (d.passed) showCfgResult('ok', L('Xray принял конфиг — можно применять.', 'Xray accepted the config: you can apply it.'), d.warnings);
        else showCfgResult('bad', L('Xray отклонил конфиг. Рабочий конфиг не изменён.', 'Xray rejected the config. The working config is unchanged.'), d.warnings, d.output);
      } catch (e) {
        handleActionError(e);
      }
    });
  }

  async function applyConfig() {
    const body = buildBody();
    if (!body) return;
    if (S.mode === 'link' && !(await parseLink())) return;
    const ok = await confirmBox(L('Применить новый конфиг?', 'Apply the new config?'),
      L('Xray перезапустится, туннель прервётся на несколько секунд. Если новый конфиг не заработает, панель сама вернёт предыдущий.', 'Xray will restart and the tunnel will be interrupted for a few seconds. If the new config does not work, the panel will restore the previous one by itself.'),
      L('Применить', 'Apply'));
    if (!ok) return;
    try {
      const d = await api('POST', '/config/apply', body);
      if (d.warnings && d.warnings.length) showCfgResult('warn', L('Применяется с предупреждениями:', 'Applying with warnings:'), d.warnings);
      else clear($('cfg-result'));
      if (S.mode === 'link' && $('link-own').checked) S.afterJob = { kind: 'own-add', link: body.link };
      watchJob(d.job_id, 'apply');
    } catch (e) {
      handleActionError(e);
    }
  }

  async function rollbackConfig() {
    const ok = await confirmBox(L('Вернуть предыдущий конфиг?', 'Restore the previous config?'),
      L('Текущий и предыдущий конфиги поменяются местами, Xray перезапустится. Если предыдущий не заработает, панель оставит текущий.', 'The current and the previous configs will be swapped and Xray will restart. If the previous one does not work, the panel will keep the current one.'),
      L('Вернуть', 'Restore'));
    if (ok) startJob('/config/rollback', {}, 'rollback-config');
  }

  // ---------- Серверы: подписка, свои серверы, автопереключение ----------
  const FO_STATES = {
    ok: L('сервер отвечает', 'the server responds'),
    suspect: L('сервер не ответил на проверку — перепроверяю', 'the server did not answer the check, rechecking'),
    offline: L('у роутера нет интернета — серверы не переключаются', 'the router has no internet, servers are not switched'),
    nocurl: L('не запускается curl — проверить серверы нельзя', 'curl does not start, servers cannot be checked'),
    switching: L('ищет рабочий сервер…', 'looking for a working server…'),
    waiting: L('рабочий сервер пока не нашёлся', 'no working server has been found yet'),
    busy: L('ждёт окончания операции панели', 'waiting for a panel operation to finish'),
    idle: L('ждёт, пока заработает Xray', 'waiting for Xray to start working'),
    na: L('переключить нельзя', 'cannot switch'),
    off: L('выключено', 'off'),
  };
  const NET_NAMES = { tcp: 'TCP', ws: 'WebSocket', grpc: 'gRPC', xhttp: 'XHTTP', httpupgrade: 'HTTPUpgrade' };
  // Серверов больше SRV_MANY — появляются поиск и выбор страны, а текущий сервер и
  // избранные показаны сверху. Строк сразу — SRV_PAGE, остальные — кнопкой.
  const SRV_MANY = 10;
  const SRV_PAGE = 40;

  async function loadSub() {
    try {
      const d = await api('GET', '/sub');
      S.sub = d;
      renderSub(d);
    } catch (e) {
      showError(e);
    }
  }

  function daysLeft(expire) {
    const left = expire - Date.now() / 1000;
    if (left <= 0) return L(' (закончилась)', ' (expired)');
    const days = Math.ceil(left / 86400);
    return L(` (осталось ${days} ${plural(days, 'день', 'дня', 'дней')})`, ` (${days} ${days === 1 ? 'day' : 'days'} left)`);
  }

  function renderSub(d) {
    const alerts = $('sub-alerts');
    const any = (d.servers || []).length > 0;
    clear(alerts);
    if (!d.configured) S.subEditing = false;
    $('sub-card').hidden = !d.configured;
    $('auto-card').hidden = !any;
    $('sub-add').hidden = d.configured && !S.subEditing;
    $('sub-add').classList.toggle('wide', S.subEditing || !any);
    $('btn-sub-cancel').hidden = !S.subEditing;
    if (!d.configured) $('sub-add-title').textContent = L('Подписка провайдера', 'Provider subscription');
    if (d.error) alerts.append(notice('bad', null, null, h('p', null, d.error)));
    if (d.configured) renderSubCard(d, alerts);
    if (d.main) alerts.append(spareNotice(d));

    $('sub-auto-update-row').hidden = !d.configured;
    $('sub-auto-update').checked = !!d.prefs.auto_update;
    $('sub-auto-update-text').textContent =
      L(`Обновлять список серверов (раз в ${d.interval_hours || 12} ч — как советует провайдер)`, `Update the server list (every ${d.interval_hours || 12} h, as the provider recommends)`);
    $('sub-auto-switch').checked = !!d.prefs.auto_switch;
    $('sub-auto-return').checked = !!d.prefs.auto_return;
    $('sub-only-star').checked = !!d.prefs.only_star;
    if (!any && !d.configured) $('own-box').open = true;
    renderFailover(d);
    renderServers(d);
    updateLocks();
  }

  function renderSubCard(d, alerts) {
    for (const a of d.alerts || []) alerts.append(notice(a.level, null, null, h('p', null, a.text)));
    if (d.last_error) {
      alerts.append(notice('bad', L('Не удалось обновить подписку', 'Could not update the subscription'), null,
        h('p', null, L(`${fmtTime(d.last_try)}: ${d.last_error}. Показан список с прошлого обновления.`, `${fmtTime(d.last_try)}: ${d.last_error}. The list from the previous update is shown.`))));
    }
    for (const msg of d.info || []) alerts.append(notice('warn', null, null, h('p', null, L(`Сообщение провайдера: ${msg}`, `Message from the provider: ${msg}`))));

    const expired = (d.alerts || []).some((a) => a.level === 'bad');
    if (expired) setBadge($('sub-badge'), 'bad', L('не действует', 'not valid'));
    else if (d.last_error) setBadge($('sub-badge'), 'warn', L('ошибка обновления', 'update error'));
    else setBadge($('sub-badge'), 'ok', L('подключена', 'connected'));
    const ui = d.userinfo;
    const via = d.via === 'tunnel' ? L(' (через туннель)', ' (through the tunnel)') : (d.via === 'direct' ? L(' (напрямую)', ' (directly)') : '');
    setKV($('sub-kv'), [
      [L('Название', 'Name'), d.title],
      [L('Сайт', 'Site'), d.url_host],
      [L('Обновлена', 'Updated'), d.updated ? fmtTime(d.updated) + via : ''],
      [L('Следующее', 'Next'), d.prefs.auto_update ? fmtTime(d.next_update) : L('автообновление выключено', 'auto-update is off')],
      ui && (ui.expire ? [L('Действует до', 'Valid until'), fmtDate(ui.expire) + daysLeft(ui.expire)] : [L('Срок', 'Term'), L('бессрочно', 'unlimited')]),
    ]);
    const usage = $('sub-usage');
    clear(usage);
    if (ui) {
      const used = (ui.upload || 0) + (ui.download || 0);
      if (ui.total > 0) {
        const frac = used / ui.total;
        usage.append(meter(L('Трафик', 'Traffic'), L(`${fmtBytes(used)} из ${fmtBytes(ui.total)}`, `${fmtBytes(used)} of ${fmtBytes(ui.total)}`), frac,
          frac >= 1 ? 'bad' : (frac >= 0.9 ? 'warn' : '')));
      } else {
        usage.append(meter(L('Трафик', 'Traffic'), L(`${fmtBytes(used)}, без ограничения`, `${fmtBytes(used)}, unlimited`), 0, ''));
      }
    }
    $('sub-announce').textContent = d.announce || '';
    $('sub-announce').hidden = !d.announce;
    const sup = $('sub-support');
    clear(sup);
    if (d.support_url) {
      sup.append(L('Поддержка провайдера: ', 'Provider support: '),
        h('a', { href: d.support_url, target: '_blank', rel: 'noopener noreferrer' }, d.support_url));
    }
    sup.hidden = !d.support_url;
  }

  // Туннель на запасном сервере: какой был выбран и вернётся ли панель на него сама.
  function spareNotice(d) {
    const m = d.main;
    const cur = (d.servers || []).find((s) => s.active);
    const keep = h('button', { type: 'button', class: 'btn', 'data-busy-lock': '' }, L('Остаться на запасном', 'Stay on the spare server'));
    keep.addEventListener('click', keepSpare);
    const now = cur ? L(`Сейчас работает «${cur.name}». `, `“${cur.name}” is in use now. `) : '';
    const box = (title, text, ...buttons) => notice('warn', title, null,
      h('div', { class: 'stack' }, h('p', null, text), h('div', { class: 'actions' }, ...buttons)));
    const main = (d.servers || []).find((s) => m.key && s.key === m.key);
    if (!main) {
      return box(L('Выбранного сервера больше нет в списке', 'The selected server is no longer in the list'),
        now + L(`Вы выбирали «${m.name}», но провайдер убрал его из подписки. Выберите другой сервер или останьтесь на этом.`, `You had selected “${m.name}”, but the provider removed it from the subscription. Choose another server or stay on this one.`), keep);
    }
    const back = h('button', { type: 'button', class: 'btn', 'data-busy-lock': '' }, L('Вернуться сейчас', 'Switch back now'));
    back.addEventListener('click', () => subApply(main, d));
    const auto = d.prefs.auto_switch && d.prefs.auto_return && d.failover && d.failover.enabled;
    let next;
    if (!auto) next = L('Сама панель не вернётся: это выключено.', 'The panel will not switch back by itself: this is turned off.');
    else if (m.excluded) next = L('Сама панель не вернётся: у него снят «автовыбор».', 'The panel will not switch back by itself: “auto-pick” is off for it.');
    else if (m.alive && m.wait != null) {
      const min = Math.max(1, Math.ceil(m.wait / 60));
      next = L(`Он снова отвечает. Если не пропадёт, панель вернётся на него примерно через ${min} мин.`, `It responds again. If it stays up, the panel will switch back to it in about ${min} min.`);
    } else if (m.alive) next = L('Он отвечает, но сайты через него ещё не открываются. Панель попробует снова.', 'It responds, but sites do not open through it yet. The panel will try again.');
    else next = L('Когда он снова заработает, панель вернётся на него сама.', 'When it works again, the panel will switch back to it by itself.');
    return box(L('Туннель работает через запасной сервер', 'The tunnel works through a spare server'),
      now + L(`Выбранный вами «${m.name}» перестал отвечать ${fmtTime(m.since)}. `, `“${m.name}”, which you selected, stopped responding ${fmtTime(m.since)}. `) + next, back, keep);
  }

  async function keepSpare() {
    try {
      await api('POST', '/sub/keep', {});
      toast(L('Теперь выбран этот сервер', 'This server is now the selected one'), 'ok');
    } catch (e) {
      showError(e);
    }
    loadSub();
  }

  function renderFailover(d) {
    const fo = d.failover || {};
    const rows = [];
    let why = fo.reason;
    if (!fo.enabled) {
      rows.push([L('Сейчас', 'Now'), L('проверка выключена в panel.conf (FAILOVER_INTERVAL=0)', 'checks are off in panel.conf (FAILOVER_INTERVAL=0)'), 'warn-text']);
    } else if (!d.prefs.auto_switch) {
      rows.push([L('Сейчас', 'Now'), L('выключено', 'off')]);
    } else if (!fo.ready) {
      rows.push([L('Сейчас', 'Now'), L(`не действует: ${why}`, `not active: ${why}`), 'warn-text']);
      why = null;
    } else {
      let st = FO_STATES[fo.state] || L('ждёт первой проверки', 'waiting for the first check');
      if (fo.state === 'ok' && fo.checked) st += L(` (проверено ${fmtTime(fo.checked)})`, ` (checked ${fmtTime(fo.checked)})`);
      if (fo.state === 'waiting') {
        const min = Math.max(1, Math.round((fo.next_in || 0) / 60));
        st += L(` — поищу ещё раз примерно через ${min} мин`, `; will search again in about ${min} min`);
      }
      const cls = fo.state === 'ok' ? 'ok' : (['waiting', 'offline', 'nocurl', 'na'].includes(fo.state) ? 'warn-text' : null);
      rows.push([L('Сейчас', 'Now'), st, cls]);
    }
    if (!fo.searchable && why) rows.push([L('Поиск', 'Search'), L(`невозможен: ${why}`, `not possible: ${why}`), 'warn-text']);
    if (fo.last_search) rows.push([L('Последний поиск', 'Last search'), fmtTime(fo.last_search)]);
    setKV($('fo-kv'), rows);
    const auto = fo.enabled && d.prefs.auto_switch;
    $('fo-hint').textContent = (auto
      ? L(`Раз в ${fmtEvery(fo.interval)} панель проверяет, открываются ли сайты через текущий сервер. После двух неудач подряд она ищет рабочий: `, `Every ${fmtEvery(fo.interval)} the panel checks whether sites open through the current server. After two failures in a row it looks for a working one: `)
      : L('Кнопка запускает поиск рабочего сервера: ', 'The button starts a search for a working server: '))
      + L('сначала среди избранных и в той же стране, потом среди остальных с отметкой «автовыбор». ', 'first among the favorites and in the same country, then among the rest with the “auto-pick” mark. ')
      + L('Туннель всё это время остаётся на прежнем сервере и переключается один раз — на уже проверенный.', 'All this time the tunnel stays on the current server and then switches once, to a server that has already been checked.')
      + (auto ? L(' Не нашёлся — панель обновит подписку и поищет ещё раз позже.', ' If none is found, the panel updates the subscription and searches again later.') : '');
    const ev = $('fo-events');
    clear(ev);
    for (const line of fo.events || []) ev.append(h('li', null, line));
  }

  // --- Список серверов ---
  // Страна — код из флага в названии: «DE». Название страны — на языке панели.
  let regions = null;
  try { regions = new Intl.DisplayNames([LANG], { type: 'region' }); } catch (e) { /* старый браузер */ }
  function countryName(cc) {
    try { return (regions && regions.of(cc)) || cc; } catch (e) { return cc; }
  }
  const countryFlag = (cc) => String.fromCodePoint(...Array.from(cc, (c) => 0x1F1A5 + c.charCodeAt(0)));

  const searchText = (s) => s.toLowerCase().replace(/ё/g, 'е'); // i18n-ok: ищут и без «ё»
  const isCurrent = (s) => s.active || !!(S.sub.active_stale && s.key === S.sub.active);

  function serverMatches(s) {
    const f = S.srvFilter;
    if (f === 'star' ? !s.star : (f === 'own' ? !s.own : (f && s.cc !== f))) return false;
    const text = searchText(`${s.name} ${s.address} ${s.cc ? countryName(s.cc) : ''}`);
    return searchText(S.srvQuery).split(/\s+/).every((w) => text.includes(w));
  }

  // Строки списка по порядку: { title } — название раздела, { s } — сервер. Заголовки
  // разделов из подписки показаны, только если под ними что-то есть.
  function serverRows(d) {
    const all = d.servers || [];
    const real = all.filter((s) => !s.heading);
    const rows = [];
    const top = new Set();
    if (real.length > SRV_MANY && !S.srvQuery.trim() && !S.srvFilter) {
      for (const s of [...real.filter(isCurrent), ...real.filter((x) => x.star)]) top.add(s);
      if (top.size) rows.push({ title: L('Текущий и избранные', 'Current and favorites') });
      for (const s of top) rows.push({ s });
    }
    const sections = top.size > 0 || real.some((s) => s.own);
    let titles = [];
    let inHeadings = false;
    let own = null;
    for (const s of all) {
      if (s.heading) {
        if (!inHeadings) titles = [];
        inHeadings = true;
        titles.push(s.name);
        continue;
      }
      if (sections && own !== !!s.own) {
        own = !!s.own;
        const name = d.title ? L(`Подписка «${d.title}»`, `Subscription “${d.title}”`) : L('Подписка', 'Subscription');
        titles = [own ? L('Свои серверы', 'Your own servers') : name, ...(inHeadings ? titles : [])];
      }
      inHeadings = false;
      if (top.has(s) || !serverMatches(s)) continue;
      for (const title of titles) rows.push({ title });
      titles = [];
      rows.push({ s });
    }
    return rows;
  }

  // Отметки сохраняются по очереди: каждый запрос перечитывает и пишет один и тот же
  // файл. Список при этом не перерисовывается, чтобы строки не прыгали под пальцем.
  let marks = Promise.resolve();
  let marksLeft = 0;
  function setMark(s, patch, paint) {
    const old = { star: s.star, excluded: s.excluded };
    if ('star' in patch) s.star = patch.star;
    if ('auto' in patch) s.excluded = !patch.auto;
    paint();
    marksLeft += 1;
    marks = marks.then(async () => {
      try {
        await api('POST', '/sub/server', { key: s.key, ...patch });
      } catch (e) {
        Object.assign(s, old);
        paint();
        showError(e);
      }
      marksLeft -= 1;
      if (marksLeft) return;
      try {
        const d = await api('GET', '/sub');
        S.sub.failover = d.failover;
        renderFailover(S.sub);
        renderFilter(S.sub);
        updateLocks();
      } catch (e) { /* покажет следующая загрузка вкладки */ }
    });
  }

  function serverRow(s, d) {
    const cur = !!s.active;
    const stale = !cur && isCurrent(s);
    const star = h('button', { type: 'button', class: 'star' });
    const cb = h('input', { type: 'checkbox' });
    const li = h('li', { class: 'server' + (cur ? ' active' : '') });
    const paint = () => {
      star.textContent = s.star ? '★' : '☆';
      star.title = s.star ? L('Убрать из избранного', 'Remove from favorites') : L('В избранное: панель пробует такие серверы первыми', 'Add to favorites: the panel tries such servers first');
      star.setAttribute('aria-pressed', String(!!s.star));
      star.setAttribute('aria-label', L(`Избранный: ${s.name}`, `Favorite: ${s.name}`));
      cb.checked = !s.excluded;
      li.classList.toggle('excluded', !!s.excluded);
    };
    star.addEventListener('click', () => setMark(s, { star: !s.star }, paint));
    cb.addEventListener('change', () => setMark(s, { auto: cb.checked }, paint));
    paint();

    const meta = [`${s.address}:${s.port}`, NET_NAMES[s.network] || s.network, s.security,
      s.flow ? 'Vision' : null].filter(Boolean).join(' · ');
    const name = h('div', { class: 'server-name' }, s.name,
      cur ? h('span', { class: 'badge ok' }, L('сейчас', 'current')) : null,
      stale ? h('span', { class: 'badge warn' }, L('настройки изменились', 'settings changed')) : null);
    const side = h('div', { class: 'server-side' },
      h('label', { class: 'check', title: L('Панель может выбрать этот сервер автоматически', 'The panel may pick this server automatically') }, cb, L('автовыбор', 'auto-pick')));
    let del = null;
    if (s.own) {
      del = h('button', { type: 'button', class: 'icon-btn', title: L('Удалить из списка', 'Remove from the list'), 'aria-label': L(`Удалить из списка: ${s.name}`, `Remove from the list: ${s.name}`) }, '✕');
      del.addEventListener('click', () => ownDelete(s));
    }
    const btn = h('button', { type: 'button', class: 'btn', 'data-busy-lock': true },
      cur ? L('Переподключить', 'Reconnect') : (stale ? L('Обновить', 'Update') : L('Подключить', 'Connect')));
    btn.addEventListener('click', () => subApply(s, d));
    side.append(btn);
    li.append(star, h('div', { class: 'server-main' }, name, h('div', { class: 'server-meta' }, meta)), ...(del ? [del] : []), side);
    return li;
  }

  // Что показать: все, избранные, свои или одна страна.
  function renderFilter(d) {
    const real = (d.servers || []).filter((s) => !s.heading);
    const countries = new Map();
    for (const s of real) if (s.cc) countries.set(s.cc, (countries.get(s.cc) || 0) + 1);
    const count = (key) => real.filter((s) => s[key]).length;
    const options = [['', L(`Все серверы (${real.length})`, `All servers (${real.length})`)]];
    if (count('star')) options.push(['star', L(`★ Избранные (${count('star')})`, `★ Favorites (${count('star')})`)]);
    if (count('own') && d.configured) options.push(['own', L(`Свои (${count('own')})`, `Your own (${count('own')})`)]);
    options.push(...[...countries].map(([cc, n]) => [cc, `${countryFlag(cc)} ${countryName(cc)} (${n})`, countryName(cc)])
      .sort((a, b) => a[2].localeCompare(b[2], LANG)));
    if (!options.some(([v]) => v === S.srvFilter)) S.srvFilter = '';
    const sel = $('srv-filter');
    clear(sel);
    for (const [value, text] of options) sel.append(h('option', { value }, text));
    sel.value = S.srvFilter;
  }

  function renderList() {
    const d = S.sub;
    const rows = serverRows(d);
    const list = $('sub-servers');
    clear(list);
    let left = S.srvLimit;
    let more = 0;
    for (const row of rows) {
      if (row.s && left > 0) {
        left -= 1;
        list.append(serverRow(row.s, d));
      } else if (row.s) {
        more += 1;
      } else if (left > 0) {
        list.append(h('li', { class: 'server-title' }, row.title));
      }
    }
    $('srv-none').hidden = rows.length > 0 || !(d.servers || []).length;
    const btn = $('btn-srv-more');
    btn.hidden = more === 0;
    btn.textContent = L(`Показать ещё (осталось ${more})`, `Show more (${more} left)`);
    updateLocks();
  }

  function renderServers(d) {
    const servers = (d.servers || []).filter((s) => !s.heading);
    setBadge($('sub-count'), '', servers.length ? String(servers.length) : '');
    const note = $('sub-note');
    clear(note);
    if (d.no_config && servers.length) {
      note.append(notice('warn', null, null, h('p', null,
        L('Сервер ещё не выбран: нажмите «Подключить» у любого из списка.', 'No server is chosen yet: click “Connect” next to any server in the list.'))));
    } else if (!d.active && servers.length) {
      note.append(notice('warn', null, null, h('p', null,
        L('Сейчас работает сервер не из этого списка, поэтому автопереключение не действует. ', 'The current server is not from this list, so failover is not active. ')
        + L('Чтобы оно заработало, подключите сервер из списка или добавьте в него текущий по его ссылке.', 'To enable it, connect a server from the list or add the current one to it by its link.'))));
    } else if (d.active_stale) {
      note.append(notice('warn', null, null, h('p', null,
        L('Провайдер изменил настройки текущего сервера. Сейчас работают прежние; чтобы применить новые, ', 'The provider changed the settings of the current server. The old ones are still in use; to apply the new ones, ')
        + L('нажмите «Обновить» у отмеченного сервера.', 'press “Update” next to the marked server.'))));
    }
    if (servers.length && d.custom_parts && d.custom_parts.length) {
      note.append(notice('warn', null, null, h('p', null,
        L(`В текущем конфиге есть ручные настройки (${d.custom_parts.join('; ')}). При переключении на сервер `, `The current config has manual settings (${d.custom_parts.join('; ')}). Switching to a server `)
        + L('из списка они пропадут, поэтому автопереключение такой конфиг не трогает.', 'from the list would lose them, so failover leaves such a config alone.'))));
    }
    if (d.skipped) note.append(h('p', { class: 'hint' }, L(`Пропущены: ${d.skipped}.`, `Skipped: ${d.skipped}.`)));
    const many = servers.length > SRV_MANY;
    $('srv-tools').hidden = !many;
    if (!many) {
      S.srvQuery = '';
      S.srvFilter = '';
      $('srv-search').value = '';
    }
    renderFilter(d);
    renderList();
  }

  // Поиск или фильтр изменились: список — с начала.
  function filterServers() {
    S.srvQuery = $('srv-search').value;
    S.srvFilter = $('srv-filter').value;
    S.srvLimit = SRV_PAGE;
    renderList();
  }

  async function subSet() {
    const input = $('sub-url');
    const url = input.value.trim();
    if (!url) {
      toast(L('Вставьте ссылку на подписку', 'Paste the subscription link'), 'bad');
      return;
    }
    try {
      const d = await api('POST', '/sub/set', { url });
      // Ссылка — секрет (в ней токен): не оставлять её в поле.
      input.value = '';
      S.subEditing = false;
      $('sub-add').hidden = !!(S.sub && S.sub.configured);
      watchJob(d.job_id, 'sub-set');
    } catch (e) {
      showError(e);
    }
  }

  function subEdit(show) {
    S.subEditing = show;
    $('sub-add').hidden = !show;
    $('sub-add').classList.toggle('wide', show);
    $('btn-sub-cancel').hidden = !show;
    $('sub-add-title').textContent = L('Новая ссылка на подписку', 'New subscription link');
    $('sub-url').value = '';
    if (show) $('sub-url').focus();
  }

  async function subDelete() {
    const own = ((S.sub && S.sub.servers) || []).some((s) => s.own);
    const ok = await confirmBox(L('Удалить подписку?', 'Delete the subscription?'),
      (own
        ? L('Серверы подписки пропадут из списка, свои серверы останутся. ', 'The subscription servers will disappear from the list, your own servers will stay. ')
        : L('Список серверов и настройки автопереключения будут удалены. ', 'The server list and the failover settings will be deleted. '))
      + L('Текущий сервер продолжит работать.', 'The current server will keep working.'), L('Удалить', 'Delete'), true);
    if (ok) startJob('/sub/delete', {}, 'sub-delete');
  }

  async function ownAdd() {
    const ta = $('own-links');
    const box = $('own-result');
    clear(box);
    if (!ta.value.trim()) {
      toast(L('Вставьте ссылку vless://', 'Paste a vless:// link'), 'bad');
      return;
    }
    await withBusy($('btn-own-add'), L('Добавляю…', 'Adding…'), async () => {
      try {
        const d = await api('POST', '/servers/add', { links: ta.value });
        const done = [];
        if (d.added.length) done.push(L(`Добавлено: ${d.added.length}`, `Added: ${d.added.length}`));
        if (d.known) done.push(L(`Уже есть в списке: ${d.known}`, `Already in the list: ${d.known}`));
        toast(done.join('. '), 'ok');
        // В ссылках — ключи доступа: в поле они остаются, только если есть что исправить.
        if (d.invalid.length) box.append(notice('warn', L('Не удалось разобрать:', 'Could not parse:'), d.invalid));
        else ta.value = '';
        await loadSub();
      } catch (e) {
        if (e.details && e.details.length) box.append(notice('bad', e.message, e.details));
        else showError(e);
      }
    });
  }

  async function ownDelete(s) {
    const ok = await confirmBox(L(`Удалить «${s.name}»?`, `Remove “${s.name}”?`),
      s.active
        ? L('Сервер пропадёт из списка. Он сейчас подключён и продолжит работать, но автопереключение действовать не будет.', 'The server will disappear from the list. It is connected now and will keep working, but failover will not be active.')
        : L('Сервер пропадёт из списка. Вернуть его можно по той же ссылке.', 'The server will disappear from the list. You can add it back by the same link.'),
      L('Удалить', 'Delete'), true);
    if (!ok) return;
    try {
      await api('POST', '/servers/delete', { key: s.key });
      toast(L('Удалён', 'Removed'), 'ok');
    } catch (e) {
      showError(e);
    }
    loadSub();
  }

  // Конфиг применён по ссылке с вкладки «Конфиг»: добавить сервер и в список, если его
  // там ещё нет, — иначе автопереключение не действует.
  async function ownAddApplied(link) {
    try {
      const d = await api('GET', '/sub');
      if (d.active && !d.active_stale) return;
      const r = await api('POST', '/servers/add', { links: link });
      if (r.added.length) toast(L(`Сервер «${r.added[0]}» добавлен в список на вкладке «Серверы»`, `Server “${r.added[0]}” is added to the list on the “Servers” tab`), 'ok');
      if (S.tab === 'servers') loadSub();
    } catch (e) {
      showError(e);
    }
  }

  async function subApply(s, d) {
    let text = d.no_config
      ? L('Панель создаст конфиг Xray с этим сервером и запустит Xray.', 'The panel will create an Xray config with this server and start Xray.')
      : L('Xray перезапустится, туннель прервётся на несколько секунд. Если сервер не заработает, ', 'Xray will restart and the tunnel will be interrupted for a few seconds. If the server does not work, ')
        + L('панель сама вернёт предыдущий конфиг.', 'the panel will restore the previous config by itself.');
    if (d.custom_parts && d.custom_parts.length) text += L(' Ручные настройки текущего конфига пропадут.', ' The manual settings of the current config will be lost.');
    // По умолчанию — как выберет и автопереключение: для XHTTP выключена, для остальных
    // включена; для выбранного сервера, с которого туннель ушёл на запасной, — как было.
    const xhttp = s.network === 'xhttp';
    const frag = h('input', { type: 'checkbox' });
    frag.checked = d.main && d.main.key === s.key && d.main.fragment != null ? d.main.fragment : !xhttp;
    const extra = h('div', { class: 'stack' },
      h('label', { class: 'check' }, frag, L('Фрагментация ClientHello (finalmask)', 'ClientHello fragmentation (finalmask)')),
      h('p', { class: 'hint' }, xhttp
        ? L('Для XHTTP фрагментация по умолчанию выключена: этому транспорту она иногда мешает. Если сервер ', 'For XHTTP, fragmentation is off by default: it sometimes gets in the way of this transport. If the server ')
          + L('без неё не заработает, нажмите «Переподключить» и включите её.', 'does not work without it, press “Reconnect” and turn it on.')
        : L('Помогает, когда провайдер интернета блокирует соединение по имени сайта. Параметры — как в текущем ', 'Helps when the internet provider blocks connections by site name. The parameters are taken from the current ')
          + L('конфиге, а если в нём фрагментации нет, — рекомендуемые.', 'config, or the recommended ones if it has no fragmentation.')));
    const again = !!s.active;
    if (!(await confirmBox(L(`${again ? 'Переподключить' : 'Подключить'} «${s.name}»?`, `${again ? 'Reconnect' : 'Connect'} “${s.name}”?`), text,
      again ? L('Переподключить', 'Reconnect') : L('Подключить', 'Connect'), false, extra))) return;
    try {
      const r = await api('POST', '/sub/apply', { key: s.key, fragment: frag.checked });
      S.afterJob = { kind: 'sub-check', name: s.name };
      clear($('sub-check'));
      $('sub-check').hidden = true;
      watchJob(r.job_id, 'apply');
    } catch (e) {
      showError(e);
    }
  }

  async function subTunnelCheck(name) {
    const box = $('sub-check');
    clear(box);
    box.append(notice('', null, null, h('p', null, L(`Проверяю, открываются ли сайты через «${name}»…`, `Checking whether sites open through “${name}”…`))));
    box.hidden = false;
    try {
      const r = await api('POST', '/tunnel-check', {});
      const kind = r.verdict === 'ok' ? 'ok' : (r.verdict === 'partial' ? 'warn' : 'bad');
      clear(box);
      box.append(notice(kind, null, null, h('p', null, r.message)));
    } catch (e) {
      clear(box);
      box.append(notice('bad', null, null, h('p', null, e.message)));
    }
  }

  async function savePref(name, value) {
    try {
      await api('POST', '/sub/prefs', { [name]: value });
      toast(value ? L('Включено', 'On') : L('Выключено', 'Off'), 'ok');
    } catch (e) {
      showError(e);
    }
    loadSub();
  }

  // ---------- Обновления: панель и её пакеты ----------
  function loadUpdates() {
    loadPanelUpdates();
    loadCore();
  }

  async function loadPanelUpdates() {
    let d;
    try {
      d = await api('GET', '/updates');
    } catch (e) {
      showError(e);
      return;
    }
    S.updates = d;
    const p = d.panel || {};
    const c = p.check;
    $('upd-hint').textContent = L('Панель проверит, не вышли ли новые версии: её самой, ядра Xray и пакетов, на которых она работает. Устанавливаете их вы — кнопками ниже.', 'The panel will check for new versions of itself, the Xray core and the packages it runs on. You install them with the buttons below.')
      + (d.auto_hours ? L(` О своих новых версиях она узнаёт и сама, раз в ${d.auto_hours} ч.`, ` It also learns about its own new versions by itself, every ${d.auto_hours} h.`) : '');

    // Панель
    const box = $('pn-check');
    clear(box);
    if (c && c.available) {
      setBadge($('pn-badge'), 'warn', L('есть новая версия', 'a new version is out'));
      const date = c.date ? L(` от ${fmtDay(c.date)}`, `, ${fmtDay(c.date)}`) : '';
      box.append(notice('warn', L(`Вышла версия ${c.available}${date}`, `Version ${c.available} is out${date}`), c.notes));
    } else if (c && c.none) {
      box.append(notice('', null, null, h('p', null, L(`Проверено ${fmtTime(c.time)}: опубликованных выпусков пока нет.`, `Checked ${fmtTime(c.time)}: there are no published releases yet.`))));
    } else if (c && !c.error) {
      box.append(notice('ok', L('Установлена последняя версия', 'The latest version is installed'), null,
        h('p', null, L(`Проверено ${fmtTime(c.time)}.`, `Checked ${fmtTime(c.time)}.`))));
    }
    if (!(c && c.available)) setBadge($('pn-badge'), '', '');
    if (c && c.error) {
      box.append(notice('', null, null, h('p', null, L(`Последняя проверка (${fmtTime(c.time)}) не удалась: ${c.error}.`, `The last check (${fmtTime(c.time)}) failed: ${c.error}.`))));
    }
    box.hidden = !box.firstChild;
    setKV($('pn-kv'), [
      [L('Установлена', 'Installed'), p.version],
      p.previous && [L('Прежняя', 'Previous'), p.previous],
      !c && [L('Проверка', 'Check'), L('после включения роутера ещё не проверялось', 'not checked since the router was turned on')],
    ]);
    $('btn-panel-upgrade').hidden = !(c && c.available);
    $('btn-panel-rollback').hidden = !p.previous;
    $('btn-panel-rollback').textContent = L(`Вернуть версию ${p.previous}`, `Go back to version ${p.previous}`);

    // Пакеты
    const pk = d.packages;
    const list = (pk && pk.list) || [];
    setBadge($('pk-badge'), list.length ? 'warn' : '', list.length ? L(`можно обновить: ${list.length}`, `can be upgraded: ${list.length}`) : '');
    setKV($('pk-kv'), list.length
      ? list.map((x) => [x.name, `${x.old} → ${x.new}`])
      : [[L('Проверка', 'Check'), pk ? L(`${fmtTime(pk.time)}, новых версий нет`, `${fmtTime(pk.time)}, no new versions`)
        : L('после включения роутера ещё не проверялось', 'not checked since the router was turned on')]]);
    $('btn-pkgs-upgrade').hidden = !list.length;
    if (S.status) S.status.busy = d.busy;
    updateLocks();
  }

  async function panelUpgrade() {
    const c = (S.updates && S.updates.panel && S.updates.panel.check) || {};
    const size = c.size ? ` (${fmtBytes(c.size)})` : '';
    const ok = await confirmBox(L(`Обновить панель до версии ${c.available}?`, `Update the panel to version ${c.available}?`),
      L(`Панель скачает новую версию${size}, проверит её на этом роутере и заменит свои файлы: на несколько секунд страница перестанет отвечать. Xray и туннель продолжат работать. Настройки, пароль и подписка сохранятся. Если новая версия не заработает, вернётся прежняя.`, `The panel will download the new version${size}, check it on this router and replace its files: the page will stop responding for a few seconds. Xray and the tunnel will keep working. The settings, password and subscription stay. If the new version does not work, the previous one comes back.`),
      L('Обновить', 'Update'));
    if (ok) startJob('/panel/upgrade', {}, 'panel-upgrade');
  }

  async function panelRollback() {
    const p = (S.updates && S.updates.panel) || {};
    const ok = await confirmBox(L(`Вернуть версию ${p.previous}?`, `Go back to version ${p.previous}?`),
      L('Страница на несколько секунд перестанет отвечать, Xray и туннель продолжат работать. Настройки, пароль и подписка не изменятся. ', 'The page will stop responding for a few seconds; Xray and the tunnel will keep working. The settings, password and subscription will not change. ')
        + (p.back_by_ssh
          ? L(`В версии ${p.previous} ещё нет обновления кнопкой, поэтому перейти обратно на ${p.version} можно будет только по SSH, командой: ${p.back_by_ssh}`, `Version ${p.previous} cannot be updated with a button yet, so switching back to ${p.version} will only be possible over SSH, with the command: ${p.back_by_ssh}`)
          : L(`Версия ${p.version} останется на роутере — к ней тоже можно будет вернуться.`, `Version ${p.version} stays on the router, so you can go back to it as well.`)),
      L('Вернуть', 'Go back'));
    if (ok) startJob('/panel/rollback', {}, 'panel-rollback');
  }

  async function packagesUpgrade() {
    const ok = await confirmBox(L('Обновить пакеты панели?', 'Upgrade the panel packages?'),
      L('Панель скачает новые пакеты, сохранит прежние, установит новые и проверит, что всё работает: страница на несколько секунд перестанет отвечать. Xray и туннель продолжат работать. Если что-то не заработает, вернутся прежние пакеты. Не выключайте роутер минуту-две.', 'The panel will download the new packages, save the previous ones, install the new ones and check that everything works: the page will stop responding for a few seconds. Xray and the tunnel will keep working. If something does not work, the previous packages come back. Do not turn off the router for a minute or two.'),
      L('Обновить', 'Upgrade'));
    if (ok) startJob('/packages/upgrade', {}, 'pkgs-upgrade');
  }

  // ---------- Обновления: ядро Xray ----------
  async function loadCore() {
    try {
      const d = await api('GET', '/core');
      S.core = d;
      const needBin = !d.binary_exists;
      const needInit = !d.init_exists;
      $('core-install-card').hidden = !(needBin || needInit);
      if (needBin) {
        $('core-install-title').textContent = L('Ядро Xray не установлено', 'The Xray core is not installed');
        $('core-install-text').textContent = L('Панель установит пакет xray-core из Entware', 'The panel will install the xray-core package from Entware')
          + (needInit ? L(' и создаст скрипт автозапуска S24xray с лимитами памяти под объём памяти этого роутера', ' and create the S24xray startup script with memory limits that fit the memory of this router') : '')
          + L('. Нужен интернет на самом роутере. После установки вставьте ссылку vless:// на вкладке «Конфиг».', '. The router itself needs internet access. After the installation, paste a vless:// link on the “Config” tab.');
        $('btn-core-install').textContent = L('Установить ядро', 'Install the core');
      } else if (needInit) {
        $('core-install-title').textContent = L('Нет скрипта автозапуска Xray', 'There is no Xray startup script');
        $('core-install-text').textContent = L(`Без ${d.init} Xray не запустится после перезагрузки роутера. `, `Without ${d.init}, Xray will not start after a router reboot. `)
          + L('Панель создаст его с лимитами памяти под объём памяти этого роутера.', 'The panel will create it with memory limits that fit the memory of this router.');
        $('btn-core-install').textContent = L('Создать скрипт автозапуска', 'Create the startup script');
      }
      $('btn-core-upgrade').hidden = needBin;
      setKV($('core-kv'), [
        [L('Установлено', 'Installed'), d.version || (needBin ? L('ядра нет', 'no core') : L('не определено', 'unknown'))],
        [L('По данным opkg', 'According to opkg'), d.opkg_version || L('нет данных', 'no data')],
        d.mismatch && [L('Внимание', 'Warning'), L('версия файла и запись opkg различаются (после отката ядра это нормально)', 'the file version and the opkg record differ (this is normal after a core rollback)'), 'warn-text'],
        !needBin && [L('Фрагментация', 'Fragmentation'), d.finalmask_supported ? L('поддерживается', 'supported') : L(`нужна версия ${d.finalmask_min} или новее`, `version ${d.finalmask_min} or newer is needed`),
          d.finalmask_supported ? 'ok' : 'warn-text'],
      ]);
      const box = $('core-check');
      const lc = d.last_check;
      const news = !!(lc && lc.upgradable);
      setBadge($('core-badge'), news ? 'warn' : '', news ? L('есть новая версия', 'a new version is out') : '');
      $('btn-core-upgrade').classList.toggle('primary', news);
      clear(box);
      if (lc && lc.missing) {
        box.append(notice('warn', L('Пакет xray-core не установлен', 'The xray-core package is not installed'), null, h('p', null, d.binary_exists
          ? L(`Проверено ${fmtTime(lc.time)}. Ядро поставлено не из opkg — панель обновляет только пакет xray-core.`, `Checked ${fmtTime(lc.time)}. The core was not installed with opkg, and the panel upgrades only the xray-core package.`)
          : L(`Проверено ${fmtTime(lc.time)}. В Entware доступна версия ${lc.available || '?'} — установите её кнопкой «Установить ядро».`, `Checked ${fmtTime(lc.time)}. Entware has version ${lc.available || '?'}: install it with the “Install the core” button.`))));
        box.hidden = false;
      } else if (lc) {
        box.append(lc.upgradable
          ? notice('warn', L(`Доступна версия ${lc.available}`, `Version ${lc.available} is available`), null,
            h('p', null, L(`Проверено ${fmtTime(lc.time)}. Установлена ${lc.installed || '?'}.`, `Checked ${fmtTime(lc.time)}. Installed: ${lc.installed || '?'}.`)))
          : notice('ok', L('Установлена последняя версия', 'The latest version is installed'), null,
            h('p', null, L(`Проверено ${fmtTime(lc.time)}: ${lc.installed || '?'}.`, `Checked ${fmtTime(lc.time)}: ${lc.installed || '?'}.`))));
        box.hidden = false;
      } else {
        box.hidden = true;
      }
      const b = d.backup || {};
      $('core-backup').textContent = b.exists
        ? L(`Сохранена версия ${b.version || '?'} (${fmtTime(b.mtime)}). К ней можно вернуться, если новое ядро работает хуже.`, `Version ${b.version || '?'} is saved (${fmtTime(b.mtime)}). You can switch back to it if the new core works worse.`)
        : L('Резервной копии ядра нет. Она создаётся автоматически перед обновлением.', 'There is no core backup. It is created automatically before an upgrade.');
      if (S.status && S.status.backups) S.status.backups.core = { exists: !!b.exists, mtime: b.mtime };
      if (S.status) S.status.busy = d.busy;
      updateLocks();
    } catch (e) {
      showError(e);
    }
  }

  async function coreInstall() {
    const c = S.core || {};
    const ok = await confirmBox(c.binary_exists ? L('Создать скрипт автозапуска?', 'Create the startup script?') : L('Установить ядро Xray?', 'Install the Xray core?'),
      c.binary_exists
        ? L(`Панель создаст ${c.init || 'S24xray'} с лимитами памяти и, если конфиг уже есть, запустит Xray.`, `The panel will create ${c.init || 'S24xray'} with memory limits and, if a config already exists, start Xray.`)
        : L('Панель скачает пакет xray-core (около 11 МБ) из Entware и, если нужно, создаст скрипт автозапуска с лимитами памяти. Если конфиг уже есть, Xray запустится. Ядро, которое не заработает на роутере, панель удалит сама.', 'The panel will download the xray-core package (about 11 MB) from Entware and, if needed, create a startup script with memory limits. If a config already exists, Xray will start. If the core does not work on the router, the panel will remove it by itself.'),
      c.binary_exists ? L('Создать', 'Create') : L('Установить', 'Install'));
    if (ok) startJob('/core/install', {}, 'core-install');
  }

  async function coreUpgrade() {
    const ok = await confirmBox(L('Обновить ядро Xray?', 'Upgrade the Xray core?'),
      L('Панель обновит только пакет xray-core, сохранит копию текущего ядра и перезапустит Xray. Туннель прервётся примерно на полминуты. Если новое ядро не заработает, панель вернёт старое.', 'The panel will upgrade only the xray-core package, keep a copy of the current core and restart Xray. The tunnel will be interrupted for about half a minute. If the new core does not work, the panel will restore the old one.'),
      L('Обновить', 'Upgrade'));
    if (ok) startJob('/core/upgrade', {}, 'core-upgrade');
  }

  async function coreRollback() {
    const ok = await confirmBox(L('Вернуться к резервному ядру?', 'Switch back to the backup core?'),
      L('Текущее и резервное ядра поменяются местами, Xray перезапустится.', 'The current and the backup cores will be swapped and Xray will restart.'), L('Вернуться', 'Switch back'));
    if (ok) startJob('/core/rollback', {}, 'core-rollback');
  }

  async function coreDeleteBackup() {
    const ok = await confirmBox(L('Удалить резервную копию ядра?', 'Delete the core backup?'),
      L('Освободится место на накопителе, но вернуться к этой версии будет нельзя.', 'This frees space on the storage, but you will not be able to switch back to this version.'), L('Удалить', 'Delete'), true);
    if (ok) startJob('/core/backup/delete', {}, 'core-delete-backup');
  }

  // ---------- Тема ----------
  function updateThemeButton() {
    const b = $('theme');
    b.textContent = THEME_ICONS[theme];
    b.title = L('Тема: ', 'Theme: ') + THEME_NAMES[theme];
    b.setAttribute('aria-label', L(`Сменить тему (сейчас: ${THEME_NAMES[theme]})`, `Change the theme (now: ${THEME_NAMES[theme]})`));
  }

  function cycleTheme() {
    theme = THEMES[(THEMES.indexOf(theme) + 1) % THEMES.length];
    try { localStorage.setItem('xp-theme', theme); } catch (e) { /* приватный режим */ }
    applyTheme();
    updateThemeButton();
  }

  // ---------- Язык интерфейса ----------
  // Запомнить язык и перезагрузить страницу: тексты собираются при загрузке.
  // false — перезагрузка не нужна или не удалась (тогда остаёмся на текущем языке).
  function reloadInLang(lang) {
    if (lang === LANG) return false;
    let saved = false;
    try {
      localStorage.setItem('xp-lang', lang);
      saved = localStorage.getItem('xp-lang') === lang;
    } catch (e) { /* приватный режим */ }
    const url = new URL(location.href);
    if (saved && !url.searchParams.has('lang')) {
      location.reload();
      return true;
    }
    if (saved) url.searchParams.delete('lang');
    else url.searchParams.set('lang', lang);
    location.replace(url.href);
    return true;
  }

  // Кнопка показывает язык, на который переключит, и подсказку на нём же.
  function updateLangButton() {
    const b = $('lang');
    const other = LANG === 'en' ? 'ru' : 'en';
    b.textContent = other.toUpperCase();
    b.title = other === 'en' ? 'Switch to English' : 'Переключить на русский'; // i18n-ok: подсказка на языке, на который переключаем
    b.setAttribute('aria-label', b.title);
  }

  async function switchLang() {
    const other = LANG === 'en' ? 'ru' : 'en';
    const b = $('lang');
    b.disabled = true;
    try {
      await api('POST', '/lang', { lang: other });
      reloadInLang(other);
    } catch (e) {
      showError(e);
    } finally {
      b.disabled = false;
    }
  }

  // Статичные тексты страницы: у элементов с английским вариантом — атрибуты data-en
  // (текст; `так` — фрагмент <code>), data-en-title, data-en-placeholder, data-en-aria-label,
  // data-en-href (английский манифест).
  // Текст собирается через DOM (текстовые узлы и <code>): HTML из атрибутов не вставляется.
  function translateStatic() {
    if (LANG !== 'en') return;
    for (const el of document.querySelectorAll('[data-en]')) {
      const parts = el.dataset.en.split('`');
      clear(el);
      parts.forEach((part, i) => {
        if (part) el.append(i % 2 ? h('code', null, part) : part);
      });
    }
    for (const attr of ['title', 'placeholder', 'aria-label', 'href']) {
      const key = 'data-en-' + attr;
      for (const el of document.querySelectorAll('[' + key + ']')) {
        el.setAttribute(attr, el.getAttribute(key));
      }
    }
  }

  // ---------- Запуск ----------
  function init() {
    translateStatic();
    updateLangButton();
    $('lang').addEventListener('click', switchLang);
    updateThemeButton();
    $('theme').addEventListener('click', cycleTheme);
    for (const b of document.querySelectorAll('.tabs [data-tab]')) {
      b.addEventListener('click', () => showTab(b.dataset.tab, true));
    }
    for (const b of document.querySelectorAll('.segmented [data-mode]')) {
      b.addEventListener('click', () => setMode(b.dataset.mode));
    }
    const on = (id, fn) => $(id).addEventListener('click', fn);
    on('btn-restart', restartXray);
    on('btn-tunnel', tunnelCheck);
    on('btn-ul-check', uplinkCheck);
    on('btn-ready', readyCheck);
    $('ul-enabled').addEventListener('change', uplinkToggle);
    on('btn-status-rollback', rollbackConfig);
    on('btn-cfg-rollback', rollbackConfig);
    on('btn-log-refresh', refreshLog);
    on('btn-log-clear', clearLog);
    on('btn-report', makeReport);
    on('btn-report-copy', copyReport);
    on('btn-report-save', saveReport);
    on('btn-parse', parseLink);
    on('btn-link-test', testConfig);
    on('btn-json-test', testConfig);
    on('btn-link-apply', applyConfig);
    on('btn-json-apply', applyConfig);
    on('btn-json-load', () => loadJson(true));
    on('btn-upd-check', () => startJob('/updates/check', {}, 'updates-check'));
    on('btn-panel-upgrade', panelUpgrade);
    on('btn-panel-rollback', panelRollback);
    on('btn-pkgs-upgrade', packagesUpgrade);
    on('btn-core-upgrade', coreUpgrade);
    on('btn-core-install', coreInstall);
    on('btn-core-rollback', coreRollback);
    on('btn-core-delete', coreDeleteBackup);
    on('btn-sub-set', subSet);
    on('btn-sub-cancel', () => subEdit(false));
    on('btn-sub-edit', () => subEdit(true));
    on('btn-sub-update', () => startJob('/sub/update', {}, 'sub-update'));
    on('btn-sub-delete', subDelete);
    $('sub-auto-update').addEventListener('change', (ev) => savePref('auto_update', ev.target.checked));
    $('sub-auto-switch').addEventListener('change', (ev) => savePref('auto_switch', ev.target.checked));
    $('sub-auto-return').addEventListener('change', (ev) => savePref('auto_return', ev.target.checked));
    $('sub-only-star').addEventListener('change', (ev) => savePref('only_star', ev.target.checked));
    $('sub-url').addEventListener('keydown', (ev) => { if (ev.key === 'Enter') subSet(); });
    on('btn-fo-search', () => startJob('/sub/search', {}, 'failover'));
    on('btn-own-add', ownAdd);
    on('btn-srv-more', () => { S.srvLimit += SRV_PAGE; renderList(); });
    $('srv-search').addEventListener('input', filterServers);
    $('srv-filter').addEventListener('change', filterServers);
    on('sheet-close', closeSheet);
    for (const id of ['fm-enabled', 'fm-packets', 'fm-length', 'fm-delay']) {
      $(id).addEventListener('input', () => { S.fmTouched = true; });
      $(id).addEventListener('change', () => { S.fmTouched = true; });
    }
    $('json').addEventListener('input', () => { S.jsonDirty = true; });
    $('link').addEventListener('paste', () => setTimeout(parseLink, 0));
    document.addEventListener('keydown', (ev) => {
      if (ev.key === 'Escape' && S.sheetOpen && !S.job && $('confirm').hidden) closeSheet();
    });
    document.addEventListener('visibilitychange', () => {
      if (document.hidden) return;
      refreshStatus();
      if (S.job) pollJob();
    });
    window.addEventListener('hashchange', () => showTab(location.hash.slice(1), false));
    refreshStatus();
    showTab(location.hash.slice(1) || 'status', false);
  }

  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', init);
  else init();
})();
