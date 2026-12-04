/* keenetic-entware-xray-panel — интерфейс. Vanilla ES2020, без зависимостей и CDN.
 * Данные из API выводятся только через textContent: HTML из ответов не вставляется. */
'use strict';

(function () {
  // ---------- Тема: применяется сразу, до отрисовки страницы ----------
  const root = document.documentElement;
  const THEMES = ['auto', 'light', 'dark'];
  const THEME_ICONS = { auto: '◐', light: '☀', dark: '☾' };
  const THEME_NAMES = { auto: 'авто', light: 'светлая', dark: 'тёмная' };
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
    apply: 'Применение конфига',
    'rollback-config': 'Возврат предыдущего конфига',
    restart: 'Перезапуск Xray',
    'core-check': 'Проверка обновлений ядра',
    'core-upgrade': 'Обновление ядра Xray',
    'core-rollback': 'Возврат к резервному ядру',
    'core-delete-backup': 'Удаление резервной копии ядра',
    'core-install': 'Установка ядра Xray',
    watchdog: 'Сторож: перезапуск Xray',
    'sub-set': 'Подключение подписки',
    'sub-update': 'Обновление подписки',
    'sub-delete': 'Удаление подписки',
    failover: 'Автопереключение сервера',
  };
  const STEP_LABELS = {
    test: 'Проверка конфига (xray run -test)',
    backup: 'Резервная копия текущего конфига',
    replace: 'Запись нового конфига',
    restart: 'Перезапуск Xray',
    verify: 'Проверка: процесс жив и порт слушается',
    rollback: 'Автоматический откат',
    update: 'Обновление списка пакетов',
    compare: 'Сравнение версий',
    prepare: 'Подготовка и копия текущего ядра',
    install: 'Установка пакета xray-core',
    check: 'Проверка нового ядра',
    delete: 'Удаление файла',
    init: 'Создание скрипта автозапуска S24xray',
    download: 'Загрузка подписки',
    save: 'Сохранение списка серверов',
    select: 'Выбор сервера из подписки',
    switch: 'Переключение сервера',
    probe: 'Проверка: открываются ли сайты',
  };
  const FINAL_TITLES = {
    ok: 'Готово',
    rolled_back: 'Изменения отменены автоматически',
    failed: 'Не получилось',
    critical: 'Нужна ручная проверка',
    interrupted: 'Операция прервана',
  };
  const FINAL_CLASS = { ok: 'ok', rolled_back: 'warn', failed: 'bad', critical: 'bad', interrupted: 'warn' };

  function stepLabel(kind, step) {
    if (step === 'swap') return kind === 'core-rollback' ? 'Замена ядра на резервное' : 'Замена конфига на предыдущий';
    if (step === 'check' && kind === 'core-rollback') return 'Проверка резервного ядра';
    if (step === 'test' && kind === 'rollback-config') return 'Проверка предыдущего конфига';
    if (step === 'delete' && kind === 'sub-delete') return 'Удаление подписки';
    if (step === 'rollback' && kind === 'failover') return 'Возврат прежнего сервера';
    if (kind === 'core-install') {
      if (step === 'prepare') return 'Проверка, что уже установлено';
      if (step === 'check') return 'Проверка ядра (xray version)';
      if (step === 'test') return 'Проверка текущего конфига';
      if (step === 'restart') return 'Запуск Xray';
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
    job: null,
    jobTimer: 0,
    sheetOpen: false,
    jsonLoaded: false,
    jsonDirty: false,
    fmTouched: false,
    sub: null,
    subEditing: false,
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
  const nf1 = new Intl.NumberFormat('ru-RU', { maximumFractionDigits: 1 });

  function fmtKB(kb) {
    if (kb == null) return '';
    if (kb >= 1048576) return nf1.format(kb / 1048576) + ' ГБ';
    if (kb >= 1024) return nf1.format(kb / 1024) + ' МБ';
    return Math.round(kb) + ' КБ';
  }

  function fmtBytes(b) {
    if (b == null) return '';
    return b < 1024 ? b + ' Б' : fmtKB(b / 1024);
  }

  function fmtDuration(sec) {
    if (sec == null) return '';
    sec = Math.max(0, Math.floor(sec));
    const d = Math.floor(sec / 86400);
    const hh = Math.floor((sec % 86400) / 3600);
    const m = Math.floor((sec % 3600) / 60);
    if (d) return `${d} д ${hh} ч`;
    if (hh) return `${hh} ч ${m} мин`;
    if (m) return `${m} мин ${sec % 60} с`;
    return `${sec} с`;
  }

  function fmtTime(unix) {
    if (!unix) return '';
    return new Date(unix * 1000).toLocaleString('ru-RU', {
      day: 'numeric', month: 'short', hour: '2-digit', minute: '2-digit',
    });
  }

  function fmtDate(unix) {
    if (!unix) return '';
    return new Date(unix * 1000).toLocaleDateString('ru-RU', { day: 'numeric', month: 'long', year: 'numeric' });
  }

  function plural(n, one, few, many) {
    const m10 = n % 10;
    const m100 = n % 100;
    if (m10 === 1 && m100 !== 11) return one;
    if (m10 >= 2 && m10 <= 4 && (m100 < 12 || m100 > 14)) return few;
    return many;
  }

  function fmtEvery(sec) {
    return sec % 60 === 0 ? `${sec / 60} мин` : `${sec} с`;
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
        throw new ApiError(413, 'too_big', 'Слишком большой конфиг: панель принимает до 64 КБ.');
      }
    }
    let res;
    try {
      res = await fetch(API + path, opts);
    } catch (e) {
      throw new ApiError(0, 'network', 'Нет связи с роутером. Проверьте, что устройство в домашней сети.');
    }
    if (res.status === 401) throw new ApiError(401, 'auth', 'Нужно войти заново — обновите страницу.');
    if (res.status === 413) throw new ApiError(413, 'too_big', 'Слишком большой запрос: панель принимает до 64 КБ.');
    let data = null;
    try { data = await res.json(); } catch (e) { /* не JSON */ }
    if (!data || typeof data !== 'object') {
      throw new ApiError(res.status, 'bad_response', `Неожиданный ответ панели (HTTP ${res.status}).`);
    }
    if (!data.ok) {
      const e = data.error || {};
      throw new ApiError(res.status, e.code || 'error', e.message || 'Ошибка', e.details);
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
      yes.textContent = yesLabel || 'Да';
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
  const TABS = ['status', 'servers', 'config', 'core'];

  function showTab(name, updateHash) {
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
    } else if (name === 'core') {
      loadCore();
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
      S.status = d;
      S.netWarned = false;
      renderStatus(d);
      if (S.tab === 'status' && $('log-auto').checked) refreshLog();
    } catch (e) {
      setPill('bad', 'Нет связи');
      if (!(e.code === 'network' && S.netWarned)) showError(e);
      S.netWarned = e.code === 'network';
    } finally {
      S.statusLoading = false;
      scheduleStatus();
    }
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
    if (!lim.gomemlimit) return ['Лимит памяти', 'не задан в скрипте запуска', 'warn-text'];
    let text = `${lim.gomemlimit}, GOGC ${lim.gogc || '—'}`;
    if (prof && (prof.gomemlimit !== lim.gomemlimit || (lim.gogc && prof.gogc !== lim.gogc))) {
      text += ` (для этого роутера советуем ${prof.gomemlimit} и ${prof.gogc})`;
    }
    return ['Лимит памяти', text];
  }

  const WD_REASONS = { dead: 'процесс завершился', port: 'не слушал порт' };

  function watchdogRow(w) {
    if (!w) return null;
    if (!w.enabled) return ['Сторож', 'выключен (WATCHDOG_INTERVAL=0)'];
    if (!w.pidfile) return ['Сторож', 'не следит: скрипт запуска не пишет PID-файл', 'warn-text'];
    if (w.stale) return ['Сторож', 'не отвечает — перезапустите панель: S85xray-panel restart', 'warn-text'];
    if (w.gave_up) return ['Сторож', 'перестал перезапускать Xray — см. предупреждение выше', 'bad'];
    let text = `следит, проверка раз в ${w.interval} с`;
    if (w.last_restart) {
      text += `; перезапускал Xray ${fmtTime(w.last_restart)}`
        + (WD_REASONS[w.last_reason] ? ` (${WD_REASONS[w.last_reason]})` : '');
    }
    return ['Сторож', text];
  }

  function renderStatus(d) {
    const x = d.xray || {};
    if (x.running && x.listen_tcp) setPill('ok', 'Xray работает');
    else if (x.running) setPill('warn', 'Xray без порта');
    else setPill('bad', 'Xray остановлен');

    // Предупреждения
    const w = $('warnings');
    clear(w);
    for (const msg of d.warnings || []) w.append(notice('warn', null, null, h('p', null, msg)));
    if (d.config_error) w.append(notice('bad', null, null, h('p', null, d.config_error)));

    // Xray
    if (x.running) setBadge($('x-badge'), x.listen_tcp ? 'ok' : 'warn', x.listen_tcp ? 'работает' : 'порт не слушается');
    else setBadge($('x-badge'), 'bad', 'остановлен');
    let version = x.version || (x.binary_exists ? 'не определена' : 'ядро не установлено');
    if (x.version && !x.finalmask_supported) version += ' (без finalmask)';
    setKV($('x-kv'), [
      ['Версия', version],
      x.running && ['PID', String(x.pid)],
      x.running && ['Работает', fmtDuration(x.uptime_sec)],
      x.running && x.rss_kb != null && ['Память', fmtKB(x.rss_kb) + (x.hwm_kb ? ` (пик ${fmtKB(x.hwm_kb)})` : '')],
      // Только TCP: UDP-сокет Xray 26+ открывает на время UDP ASSOCIATE.
      ['SOCKS-порт', x.listen_tcp ? 'слушает' : 'не слушается',
        x.listen_tcp ? 'ok' : (x.running ? 'warn-text' : 'bad')],
      limitsRow(x.init_limits, d.mem_profile),
      watchdogRow(d.watchdog),
    ]);

    // Proxy0
    const p = d.proxy || {};
    if (!p.available) {
      setBadge($('p-badge'), '', 'нет данных');
      setKV($('p-kv'), [['Proxy0', p.error || 'нет данных']]);
    } else if (!p.found) {
      setBadge($('p-badge'), 'bad', 'не найден');
      setKV($('p-kv'), [['Интерфейс', p.error || p.name]]);
    } else {
      setBadge($('p-badge'), p.up ? 'ok' : 'bad', p.up ? 'подключён' : 'отключён');
      const state = [p.state, p.link && `link ${p.link}`, p.connected && `connected ${p.connected}`]
        .filter(Boolean).join(', ');
      const rows = [
        ['Интерфейс', p.name + (p.description ? ` — ${p.description}` : '')],
        ['Состояние', state],
        ['Адрес', p.address],
        ['Подключён', p.uptime != null ? fmtDuration(p.uptime) : ''],
      ];
      for (const [k, v] of Object.entries(p.extra || {}).slice(0, 3)) rows.push([k, v]);
      setKV($('p-kv'), rows);
    }

    // Сервер
    const s = d.server;
    if (s) {
      const fm = s.finalmask || {};
      const fmText = fm.enabled
        ? `включена: ${fm.packets || 'tlshello'}, ${fm.length || '?'}${fm.delay ? `, задержка ${fm.delay}` : ''}`
        : 'выключена';
      setKV($('s-kv'), [
        ['Адрес', `${s.address || '?'}:${s.port || '?'}`],
        ['Из подписки', s.sub_name],
        ['Протокол', [s.protocol, s.network, s.security].filter(Boolean).join(' / ')],
        ['SNI', s.sni],
        ['Отпечаток', s.fingerprint],
        ['Flow', s.flow],
        ['UUID', s.uuid_masked],
        ['Фрагментация', fmText],
      ]);
    } else {
      setKV($('s-kv'), [['Конфиг', d.config_error ? 'ошибка — см. сообщение выше' : 'нет данных о сервере']]);
    }
    const cb = (d.backups && d.backups.config) || {};
    $('s-backup').textContent = cb.exists
      ? `Предыдущий конфиг сохранён ${fmtTime(cb.mtime)}${cb.address ? ` (сервер ${cb.address}:${cb.port})` : ''}.`
      : 'Резервной копии конфига пока нет — она появится после первого применения.';

    // Роутер
    const mem = $('mem');
    clear(mem);
    const m = d.memory;
    if (m && m.ram_total_kb) {
      const used = m.ram_total_kb - m.ram_available_kb;
      const ramCls = m.ram_available_kb < 16384 ? 'bad' : (m.ram_available_kb < 24576 ? 'warn' : '');
      mem.append(meter('Оперативная память', `свободно ${fmtKB(m.ram_available_kb)} из ${fmtKB(m.ram_total_kb)}`,
        used / m.ram_total_kb, ramCls));
      if (m.swap_total_kb > 0) {
        mem.append(meter('Подкачка (swap)', `занято ${fmtKB(m.swap_used_kb)} из ${fmtKB(m.swap_total_kb)}`,
          m.swap_used_kb / m.swap_total_kb, m.swap_used_kb > 65536 ? 'warn' : ''));
      }
    }
    const prof = d.mem_profile;
    setKV($('r-kv'), [
      prof && ['Класс памяти', `${prof.class === 512 ? '512 МБ и больше' : prof.class + ' МБ'}`
        + ` — лимиты для Xray ${prof.gomemlimit} и GOGC ${prof.gogc}${prof.auto ? '' : ' (из panel.conf)'}`],
      ['Журнал Xray', d.log ? `${fmtBytes(d.log.size)} (обрезается после ${d.log.max_kb} КБ)` : ''],
      ['Панель', d.panel ? `версия ${d.panel.version}` : ''],
    ]);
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
  }

  // ---------- Журнал ----------
  async function refreshLog() {
    const pre = $('log');
    try {
      const d = await api('GET', '/logs?lines=150');
      const atBottom = pre.scrollTop + pre.clientHeight >= pre.scrollHeight - 24;
      if (d.lines.length) pre.textContent = d.lines.join('\n');
      else pre.textContent = d.exists ? 'Журнал пуст.' : `Файла журнала нет: ${d.path}`;
      if (atBottom) pre.scrollTop = pre.scrollHeight;
    } catch (e) {
      pre.textContent = 'Не удалось загрузить журнал: ' + e.message;
    }
  }

  // ---------- Отчёт для диагностики ----------
  async function makeReport() {
    await withBusy($('btn-report'), 'Собираю…', async () => {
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
      toast('Отчёт скопирован', 'ok');
    } catch (e) {
      ta.focus();
      ta.select();
      toast('Не удалось скопировать автоматически — текст выделен, скопируйте его вручную', 'warn');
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
    if (!(await confirmBox('Очистить журнал Xray?', 'Текущие записи журнала будут удалены.', 'Очистить'))) return;
    try {
      await api('POST', '/logs/clear', {});
      toast('Журнал очищен', 'ok');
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
      ? `сайт отвечает (код ${p.http_code}${p.time_ms != null ? `, ${p.time_ms} мс` : ''})`
      : `сайт: ${p.url_error}`;
    return `${ip}; ${url}`;
  }

  async function tunnelCheck() {
    const box = $('tc-result');
    await withBusy($('btn-tunnel'), 'Проверяю… (до 15 с)', async () => {
      try {
        const r = await api('POST', '/tunnel-check', {});
        const kind = r.verdict === 'ok' ? 'ok' : (r.verdict === 'partial' ? 'warn' : 'bad');
        const dl = h('dl', { class: 'probe' },
          h('dt', null, 'Через Proxy0'), h('dd', null, probeText(r.iface)),
          h('dt', null, 'Через SOCKS'), h('dd', null, probeText(r.socks)));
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
    $('sheet-title').textContent = KIND_TITLES[kind] || 'Операция';
    clear($('sheet-steps'));
    const msg = $('sheet-msg');
    msg.textContent = 'Запускаю…';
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
      $('sheet-msg').textContent = 'Нет связи с роутером, повторяю… Операция продолжается на роутере.';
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
    $('sheet-title').textContent = KIND_TITLES[kind] || 'Операция';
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
      msg.textContent = `${FINAL_TITLES[j.status]}. ${j.message || ''}`;
      msg.className = 'sheet-msg ' + FINAL_CLASS[j.status];
    } else {
      msg.textContent = j.message || 'Выполняется…';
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
    if (j.kind === 'apply' || j.kind === 'rollback-config' || j.kind === 'failover') {
      S.jsonLoaded = false;
      S.jsonDirty = false;
    }
    // После переключения на сервер подписки — сразу проверить туннель.
    const after = S.afterJob;
    S.afterJob = null;
    if (after && after.kind === 'sub-check' && j.kind === 'apply' && j.status === 'ok') subTunnelCheck(after.name);
    if (S.tab === 'servers') loadSub();
    refreshStatus();
    if (S.tab === 'core') loadCore();
    if (S.tab === 'status') refreshLog();
    $('sheet-close').focus();
  }

  function closeSheet() {
    if (S.job) return;
    $('sheet').hidden = true;
    S.sheetOpen = false;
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
    const ok = await confirmBox('Перезапустить Xray?', 'Туннель прервётся на несколько секунд.', 'Перезапустить');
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
      ? `Сохранена ${fmtTime(cb.mtime)}${cb.address ? ` — сервер ${cb.address}:${cb.port}` : ''}. Возврат поменяет текущий и предыдущий конфиги местами.`
      : 'Резервной копии пока нет: она появится после первого применения конфига.';
  }

  async function loadJson(force) {
    const ta = $('json');
    if (force && S.jsonDirty && ta.value.trim()) {
      const ok = await confirmBox('Загрузить текущий конфиг?', 'Несохранённые правки в поле будут заменены.', 'Загрузить');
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
        toast('Файла config.json пока нет — вставьте конфиг сюда или используйте ссылку.');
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
      toast('Вставьте ссылку vless://', 'bad');
      return null;
    }
    try {
      const d = await api('POST', '/link/parse', { link });
      const s = d.server;
      setKV($('parsed-kv'), [
        ['Название', s.remark],
        ['Адрес', `${s.address}:${s.port}`],
        ['Транспорт', s.network],
        ['Защита', s.security],
        ['SNI', s.sni],
        ['Отпечаток', s.fingerprint],
        ['Flow', s.flow || 'нет'],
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
          'В текущем конфиге есть ручные настройки, которых нет в шаблоне. После применения ссылки они пропадут:')));
        const ul = h('ul');
        for (const x of d.replaces_custom) ul.append(h('li', null, x));
        rw.append(ul, h('p', null, 'Если они нужны — правьте конфиг на вкладке JSON.'));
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
        toast('Вставьте ссылку vless://', 'bad');
        return null;
      }
      return { mode: 'link', link, finalmask: finalmaskBody() };
    }
    const text = $('json').value;
    if (!text.trim()) {
      toast('Поле конфига пустое', 'bad');
      return null;
    }
    return { mode: 'json', text };
  }

  async function testConfig() {
    const body = buildBody();
    if (!body) return;
    const btn = S.mode === 'link' ? $('btn-link-test') : $('btn-json-test');
    await withBusy(btn, 'Проверяю…', async () => {
      try {
        const d = await api('POST', '/config/test', body);
        if (d.passed) showCfgResult('ok', 'Xray принял конфиг — можно применять.', d.warnings);
        else showCfgResult('bad', 'Xray отклонил конфиг. Рабочий конфиг не изменён.', d.warnings, d.output);
      } catch (e) {
        handleActionError(e);
      }
    });
  }

  async function applyConfig() {
    const body = buildBody();
    if (!body) return;
    if (S.mode === 'link' && !(await parseLink())) return;
    const ok = await confirmBox('Применить новый конфиг?',
      'Xray перезапустится, туннель прервётся на несколько секунд. Если новый конфиг не заработает, панель сама вернёт предыдущий.',
      'Применить');
    if (!ok) return;
    try {
      const d = await api('POST', '/config/apply', body);
      if (d.warnings && d.warnings.length) showCfgResult('warn', 'Применяется с предупреждениями:', d.warnings);
      else clear($('cfg-result'));
      watchJob(d.job_id, 'apply');
    } catch (e) {
      handleActionError(e);
    }
  }

  async function rollbackConfig() {
    const ok = await confirmBox('Вернуть предыдущий конфиг?',
      'Текущий и предыдущий конфиги поменяются местами, Xray перезапустится. Если предыдущий не заработает, панель оставит текущий.',
      'Вернуть');
    if (ok) startJob('/config/rollback', {}, 'rollback-config');
  }

  // ---------- Серверы (подписка) ----------
  const FO_STATES = {
    ok: 'сервер отвечает',
    suspect: 'сервер не ответил на проверку — перепроверяю',
    offline: 'у роутера нет интернета — серверы не переключаются',
    switching: 'ищет работающий сервер…',
    gave_up: 'перестало переключать: за час уже было 3 переключения',
    busy: 'ждёт окончания операции панели',
    idle: 'ждёт, пока заработает Xray',
    na: 'переключить нельзя',
    off: 'выключено',
  };
  const NET_NAMES = { tcp: 'TCP', ws: 'WebSocket', grpc: 'gRPC', xhttp: 'XHTTP', httpupgrade: 'HTTPUpgrade' };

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
    if (left <= 0) return ' (закончилась)';
    const days = Math.ceil(left / 86400);
    return ` (осталось ${days} ${plural(days, 'день', 'дня', 'дней')})`;
  }

  function renderSub(d) {
    const alerts = $('sub-alerts');
    clear(alerts);
    if (!d.configured) {
      S.subEditing = false;
      $('sub-main').hidden = true;
      $('sub-add').hidden = false;
      $('btn-sub-cancel').hidden = true;
      $('sub-add-title').textContent = 'Подписка провайдера';
      if (d.error) alerts.append(notice('bad', null, null, h('p', null, d.error)));
      updateLocks();
      return;
    }
    $('sub-main').hidden = false;
    $('sub-add').hidden = !S.subEditing;

    for (const a of d.alerts || []) alerts.append(notice(a.level, null, null, h('p', null, a.text)));
    if (d.last_error) {
      alerts.append(notice('bad', 'Не удалось обновить подписку', null,
        h('p', null, `${fmtTime(d.last_try)}: ${d.last_error}. Показан список с прошлого обновления.`)));
    }
    for (const msg of d.info || []) alerts.append(notice('warn', null, null, h('p', null, `Сообщение провайдера: ${msg}`)));

    const expired = (d.alerts || []).some((a) => a.level === 'bad');
    if (expired) setBadge($('sub-badge'), 'bad', 'не действует');
    else if (d.last_error) setBadge($('sub-badge'), 'warn', 'ошибка обновления');
    else setBadge($('sub-badge'), 'ok', 'подключена');
    const ui = d.userinfo;
    const via = d.via === 'tunnel' ? ' (через туннель)' : (d.via === 'direct' ? ' (напрямую)' : '');
    setKV($('sub-kv'), [
      ['Название', d.title],
      ['Сайт', d.url_host],
      ['Обновлена', d.updated ? fmtTime(d.updated) + via : ''],
      ['Следующее', d.prefs.auto_update ? fmtTime(d.next_update) : 'автообновление выключено'],
      ui && (ui.expire ? ['Действует до', fmtDate(ui.expire) + daysLeft(ui.expire)] : ['Срок', 'бессрочно']),
    ]);
    const usage = $('sub-usage');
    clear(usage);
    if (ui) {
      const used = (ui.upload || 0) + (ui.download || 0);
      if (ui.total > 0) {
        const frac = used / ui.total;
        usage.append(meter('Трафик', `${fmtBytes(used)} из ${fmtBytes(ui.total)}`, frac,
          frac >= 1 ? 'bad' : (frac >= 0.9 ? 'warn' : '')));
      } else {
        usage.append(meter('Трафик', `${fmtBytes(used)}, без ограничения`, 0, ''));
      }
    }
    $('sub-announce').textContent = d.announce || '';
    $('sub-announce').hidden = !d.announce;
    const sup = $('sub-support');
    clear(sup);
    if (d.support_url) {
      sup.append('Поддержка провайдера: ',
        h('a', { href: d.support_url, target: '_blank', rel: 'noopener noreferrer' }, d.support_url));
    }
    sup.hidden = !d.support_url;

    $('sub-auto-update').checked = !!d.prefs.auto_update;
    $('sub-auto-update-text').textContent =
      `Обновлять список серверов (раз в ${d.interval_hours || 12} ч — как советует провайдер)`;
    $('sub-auto-switch').checked = !!d.prefs.auto_switch;
    renderFailover(d);
    renderServers(d);
    updateLocks();
  }

  function renderFailover(d) {
    const fo = d.failover || {};
    const rows = [];
    if (!fo.enabled) {
      rows.push(['Сейчас', 'проверка выключена в panel.conf (FAILOVER_INTERVAL=0)', 'warn-text']);
    } else if (!d.prefs.auto_switch) {
      rows.push(['Сейчас', 'выключено']);
    } else if (!fo.ready) {
      rows.push(['Сейчас', `не действует: ${fo.reason}`, 'warn-text']);
    } else {
      let st = FO_STATES[fo.state] || 'ждёт первой проверки';
      if (fo.state === 'ok' && fo.checked) st += ` (проверено ${fmtTime(fo.checked)})`;
      const cls = fo.state === 'ok' ? 'ok' : (['gave_up', 'offline', 'na'].includes(fo.state) ? 'warn-text' : null);
      rows.push(['Сейчас', st, cls]);
    }
    if (fo.last_switch) rows.push(['Переключение', `${fmtTime(fo.last_switch)}; за час — ${fo.switches_hour || 0}`]);
    setKV($('fo-kv'), rows);
    $('fo-hint').textContent = fo.enabled
      ? `Раз в ${fmtEvery(fo.interval)} панель проверяет, открываются ли сайты через текущий сервер. `
        + 'Если две проверки подряд не прошли, а напрямую интернет у роутера есть, панель пробует серверы '
        + 'по порядку списка и оставляет первый, через который сайты открываются. Не больше 3 переключений в час. '
        + 'Серверы без отметки «автовыбор» панель сама не выбирает.'
      : 'Проверка туннеля выключена настройкой FAILOVER_INTERVAL=0 в panel.conf.';
    const ev = $('fo-events');
    clear(ev);
    for (const line of fo.events || []) ev.append(h('li', null, line));
  }

  function renderServers(d) {
    const list = $('sub-servers');
    clear(list);
    const servers = d.servers || [];
    setBadge($('sub-count'), '', String(servers.length));
    const note = $('sub-note');
    clear(note);
    if (!d.active && servers.length) {
      note.append(notice('warn', null, null, h('p', null,
        'Сейчас работает сервер не из этого списка, поэтому автопереключение не действует. '
        + 'Чтобы оно заработало, подключите сервер из списка.')));
    } else if (d.active_stale) {
      note.append(notice('warn', null, null, h('p', null,
        'Провайдер изменил настройки текущего сервера. Сейчас работают прежние; чтобы применить новые, '
        + 'нажмите «Обновить» у отмеченного сервера.')));
    }
    if (d.custom_parts && d.custom_parts.length) {
      note.append(notice('warn', null, null, h('p', null,
        `В текущем конфиге есть ручные настройки (${d.custom_parts.join('; ')}). При переключении на сервер `
        + 'из списка они пропадут, поэтому автопереключение такой конфиг не трогает.')));
    }
    if (d.skipped) note.append(h('p', { class: 'hint' }, `Пропущены: ${d.skipped}.`));
    for (const s of servers) {
      const isCur = !!s.active;
      const stale = !isCur && d.active_stale && s.key === d.active;
      const meta = [`${s.address}:${s.port}`, NET_NAMES[s.network] || s.network, s.security,
        s.flow ? 'Vision' : null].filter(Boolean).join(' · ');
      const name = h('div', { class: 'server-name' }, s.name,
        isCur ? h('span', { class: 'badge ok' }, 'сейчас') : null,
        stale ? h('span', { class: 'badge warn' }, 'настройки изменились') : null);
      const cb = h('input', { type: 'checkbox', 'data-key': s.key });
      cb.checked = !s.excluded;
      cb.addEventListener('change', saveExcluded);
      const side = h('div', { class: 'server-side' },
        h('label', { class: 'check', title: 'Панель может выбрать этот сервер автоматически' }, cb, 'автовыбор'));
      const btn = h('button', { type: 'button', class: 'btn', 'data-busy-lock': true },
        isCur ? 'Переподключить' : (stale ? 'Обновить' : 'Подключить'));
      btn.addEventListener('click', () => subApply(s));
      side.append(btn);
      list.append(h('li', { class: 'server' + (isCur ? ' active' : '') + (s.excluded ? ' excluded' : '') },
        h('div', { class: 'server-main' }, name, h('div', { class: 'server-meta' }, meta)), side));
    }
  }

  async function subSet() {
    const input = $('sub-url');
    const url = input.value.trim();
    if (!url) {
      toast('Вставьте ссылку на подписку', 'bad');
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
    $('btn-sub-cancel').hidden = !show;
    $('sub-add-title').textContent = 'Новая ссылка на подписку';
    $('sub-url').value = '';
    if (show) $('sub-url').focus();
  }

  async function subDelete() {
    const ok = await confirmBox('Удалить подписку?',
      'Список серверов и настройки автопереключения будут удалены. Текущий сервер продолжит работать.', 'Удалить', true);
    if (ok) startJob('/sub/delete', {}, 'sub-delete');
  }

  async function subApply(s) {
    const d = S.sub || {};
    let text = 'Xray перезапустится, туннель прервётся на несколько секунд. Если сервер не заработает, '
      + 'панель сама вернёт предыдущий конфиг.';
    if (d.custom_parts && d.custom_parts.length) text += ' Ручные настройки текущего конфига пропадут.';
    // По умолчанию — как выберет и автопереключение: для XHTTP выключена, для остальных включена.
    const xhttp = s.network === 'xhttp';
    const frag = h('input', { type: 'checkbox' });
    frag.checked = !xhttp;
    const extra = h('div', { class: 'stack' },
      h('label', { class: 'check' }, frag, 'Фрагментация ClientHello (finalmask)'),
      h('p', { class: 'hint' }, xhttp
        ? 'Для XHTTP фрагментация по умолчанию выключена: этому транспорту она иногда мешает. Если сервер '
          + 'без неё не заработает, нажмите «Переподключить» и включите её.'
        : 'Помогает, когда провайдер интернета блокирует соединение по имени сайта. Параметры — как в текущем '
          + 'конфиге, а если в нём фрагментации нет, — рекомендуемые.'));
    const again = !!s.active;
    if (!(await confirmBox(`${again ? 'Переподключить' : 'Подключить'} «${s.name}»?`, text,
      again ? 'Переподключить' : 'Подключить', false, extra))) return;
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
    box.append(notice('', null, null, h('p', null, `Проверяю, открываются ли сайты через «${name}»…`)));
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
      toast(value ? 'Включено' : 'Выключено', 'ok');
    } catch (e) {
      showError(e);
    }
    loadSub();
  }

  async function saveExcluded() {
    const exclude = [];
    for (const cb of $('sub-servers').querySelectorAll('input[data-key]')) {
      if (!cb.checked) exclude.push(cb.dataset.key);
    }
    try {
      await api('POST', '/sub/prefs', { exclude });
      toast('Сохранено', 'ok');
    } catch (e) {
      showError(e);
    }
    loadSub();
  }

  // ---------- Ядро ----------
  async function loadCore() {
    try {
      const d = await api('GET', '/core');
      S.core = d;
      const needBin = !d.binary_exists;
      const needInit = !d.init_exists;
      $('core-install-card').hidden = !(needBin || needInit);
      if (needBin) {
        $('core-install-title').textContent = 'Ядро Xray не установлено';
        $('core-install-text').textContent = 'Панель установит пакет xray-core из Entware'
          + (needInit ? ' и создаст скрипт автозапуска S24xray с лимитами памяти под объём памяти этого роутера' : '')
          + '. Нужен интернет на самом роутере. После установки вставьте ссылку vless:// на вкладке «Конфиг».';
        $('btn-core-install').textContent = 'Установить ядро';
      } else if (needInit) {
        $('core-install-title').textContent = 'Нет скрипта автозапуска Xray';
        $('core-install-text').textContent = `Без ${d.init} Xray не запустится после перезагрузки роутера. `
          + 'Панель создаст его с лимитами памяти под объём памяти этого роутера.';
        $('btn-core-install').textContent = 'Создать скрипт автозапуска';
      }
      $('btn-core-upgrade').hidden = needBin;
      setKV($('core-kv'), [
        ['Установлено', d.version || (needBin ? 'ядра нет' : 'не определено')],
        ['По данным opkg', d.opkg_version || 'нет данных'],
        d.mismatch && ['Внимание', 'версия файла и запись opkg различаются (после отката ядра это нормально)', 'warn-text'],
        !needBin && ['Фрагментация', d.finalmask_supported ? 'поддерживается' : `нужна версия ${d.finalmask_min} или новее`,
          d.finalmask_supported ? 'ok' : 'warn-text'],
      ]);
      const box = $('core-check');
      const lc = d.last_check;
      clear(box);
      if (lc && lc.missing) {
        box.append(notice('warn', 'Пакет xray-core не установлен', null, h('p', null, d.binary_exists
          ? `Проверено ${fmtTime(lc.time)}. Ядро поставлено не из opkg — панель обновляет только пакет xray-core.`
          : `Проверено ${fmtTime(lc.time)}. В Entware доступна версия ${lc.available || '?'} — установите её кнопкой «Установить ядро».`)));
        box.hidden = false;
      } else if (lc) {
        box.append(lc.upgradable
          ? notice('warn', `Доступна версия ${lc.available}`, null,
            h('p', null, `Проверено ${fmtTime(lc.time)}. Установлена ${lc.installed || '?'}.`))
          : notice('ok', 'Установлена последняя версия', null,
            h('p', null, `Проверено ${fmtTime(lc.time)}: ${lc.installed || '?'}.`)));
        box.hidden = false;
      } else {
        box.hidden = true;
      }
      const b = d.backup || {};
      $('core-backup').textContent = b.exists
        ? `Сохранена версия ${b.version || '?'} (${fmtTime(b.mtime)}). К ней можно вернуться, если новое ядро работает хуже.`
        : 'Резервной копии ядра нет. Она создаётся автоматически перед обновлением.';
      if (S.status && S.status.backups) S.status.backups.core = { exists: !!b.exists, mtime: b.mtime };
      if (S.status) S.status.busy = d.busy;
      updateLocks();
    } catch (e) {
      showError(e);
    }
  }

  async function coreInstall() {
    const c = S.core || {};
    const ok = await confirmBox(c.binary_exists ? 'Создать скрипт автозапуска?' : 'Установить ядро Xray?',
      c.binary_exists
        ? `Панель создаст ${c.init || 'S24xray'} с лимитами памяти и, если конфиг уже есть, запустит Xray.`
        : 'Панель скачает пакет xray-core (около 11 МБ) из Entware и, если нужно, создаст скрипт автозапуска с лимитами памяти. Если конфиг уже есть, Xray запустится. Ядро, которое не заработает на роутере, панель удалит сама.',
      c.binary_exists ? 'Создать' : 'Установить');
    if (ok) startJob('/core/install', {}, 'core-install');
  }

  async function coreUpgrade() {
    const ok = await confirmBox('Обновить ядро Xray?',
      'Панель обновит только пакет xray-core, сохранит копию текущего ядра и перезапустит Xray. Туннель прервётся примерно на полминуты. Если новое ядро не заработает, панель вернёт старое.',
      'Обновить');
    if (ok) startJob('/core/upgrade', {}, 'core-upgrade');
  }

  async function coreRollback() {
    const ok = await confirmBox('Вернуться к резервному ядру?',
      'Текущее и резервное ядра поменяются местами, Xray перезапустится.', 'Вернуться');
    if (ok) startJob('/core/rollback', {}, 'core-rollback');
  }

  async function coreDeleteBackup() {
    const ok = await confirmBox('Удалить резервную копию ядра?',
      'Освободится место на накопителе, но вернуться к этой версии будет нельзя.', 'Удалить', true);
    if (ok) startJob('/core/backup/delete', {}, 'core-delete-backup');
  }

  // ---------- Тема ----------
  function updateThemeButton() {
    const b = $('theme');
    b.textContent = THEME_ICONS[theme];
    b.title = 'Тема: ' + THEME_NAMES[theme];
    b.setAttribute('aria-label', `Сменить тему (сейчас: ${THEME_NAMES[theme]})`);
  }

  function cycleTheme() {
    theme = THEMES[(THEMES.indexOf(theme) + 1) % THEMES.length];
    try { localStorage.setItem('xp-theme', theme); } catch (e) { /* приватный режим */ }
    applyTheme();
    updateThemeButton();
  }

  // ---------- Запуск ----------
  function init() {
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
    on('btn-core-check', () => startJob('/core/check', {}, 'core-check'));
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
    $('sub-url').addEventListener('keydown', (ev) => { if (ev.key === 'Enter') subSet(); });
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
