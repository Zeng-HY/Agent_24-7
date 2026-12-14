(() => {
  if (document.documentElement.dataset.console !== '1') return;
  const TICK_MS = 1000, POLL_MS = 60000, OPEN_FRESH_MS = 30000, TIMEOUT_MS = 15000;
  const WARN = 80, CRIT = 95, NARROW = 460;
  const cache = new Map();
  const current = () => typeof cur !== 'undefined' ? cur : null;
  const runtime = () => typeof lastRuntime !== 'undefined' ? lastRuntime : null;
  const main = {app: () => current()?.app, chat: current, runtime, side: false};
  const meters = new Set([main]);
  const supported = app => typeof Agents !== 'undefined' && Agents.can(app, 'usage');
  const hasBalance = app => typeof Agents !== 'undefined' && Agents.can(app, 'balance');
  const money = w => (w.currency === 'CNY' ? '¥' : '$') + Number(w.balance).toFixed(2);
  const name = app => typeof Agents !== 'undefined' ? Agents.name(app) : app;
  function element(tag, cls, text) {
    const node = document.createElement(tag);
    if (cls) node.className = cls;
    if (text != null) node.textContent = text;
    return node;
  }
  function level(node, percent) {
    if (percent >= WARN) node.dataset.level = percent >= CRIT ? 'crit' : 'warn';
    else delete node.dataset.level;
  }
  const hm = date => [date.getHours(), date.getMinutes()].map(n => String(n).padStart(2, '0')).join(':');
  const md = date => (date.getMonth() + 1) + '月' + date.getDate() + '日';
  function reset(row) {
    if (!Number.isFinite(row.resets_at)) return row.resets_text || '';
    const date = new Date(row.resets_at * 1000), now = new Date();
    if (date <= now) return '';
    if (date.toDateString() === now.toDateString()) return hm(date);
    if (date - now <= 7 * 86400000) return '周' + '日一二三四五六'[date.getDay()] + ' ' + hm(date);
    return md(date);
  }
  function tokens(n) {
    if (n >= 1e6) return (n / 1e6).toFixed(n % 1e6 ? 1 : 0) + 'M';
    return n >= 1000 ? Math.round(n / 1000) + 'k' : String(n);
  }
  function newButton(m) {
    const button = element('button', 'usage-meter');
    if (m.side) button.classList.add('cside-usage');
    else button.id = 'usageMeter';
    button.type = 'button';
    button.setAttribute('aria-haspopup', 'dialog');
    button.setAttribute('aria-expanded', 'false');
    button.innerHTML = '<svg class="usage-ring" width="16" height="16" viewBox="0 0 16 16" aria-hidden="true"><circle class="track" cx="8" cy="8" r="6.25"/><circle class="value" cx="8" cy="8" r="6.25" pathLength="100" transform="rotate(-90 8 8)"/></svg><span class="usage-ctx"></span><span class="usage-quota"></span>';
    button.onclick = () => m.panel ? close(m) : open(m);
    return button;
  }
  function mount() {
    const send = document.querySelector('#cvBtn');
    if (!send) return false;
    const parent = send.parentElement;
    const anchor = parent.querySelector(':scope > .mic-btn') || send;
    const button = main.button || (main.button = newButton(main));
    if (button.nextElementSibling !== anchor) parent.insertBefore(button, anchor);
    parent.classList.add('has-usage-meter');
    document.documentElement.dataset.usageMeter = '1';
    return true;
  }
  async function load(app, live) {
    if (document.hidden || !app || !(supported(app) || hasBalance(app)) || typeof api === 'undefined') return;
    const entry = cache.get(app) || {};
    if (entry.loading) return;
    cache.set(app, entry);
    entry.loading = true;
    for (const m of meters) draw(m);
    try {
      entry.data = await api('/api/agents/' + encodeURIComponent(app) + (supported(app) ? '/usage' : '/balance') + (live ? '?live=1' : ''), null, TIMEOUT_MS);
      entry.error = '';
    } catch (e) {
      entry.error = e?.message || '读取失败';
    } finally {
      entry.at = Date.now();
      entry.loading = false;
      for (const m of meters) draw(m);
    }
  }
  function draw(m) {
    const {button, panel} = m;
    const app = m.app();
    if (!button) return;
    button.hidden = !app;
    if (!app) { close(m); return; }
    const r = m.runtime(), entry = cache.get(app) || {}, data = entry.data;
    const pct = r?.context_state === 'available' && Number.isFinite(r.percent)
      ? Math.max(0, Math.min(100, Math.round(r.percent))) : null;
    const rows = data?.available && Array.isArray(data.windows) ? data.windows : [];
    let tight;
    for (const row of rows) {
      if (row.active !== false && (!tight || tight.used_percent < row.used_percent)) tight = row;
    }
    const ring = button.querySelector('.usage-ring'), quota = button.querySelector('.usage-quota');
    ring.classList.toggle('is-empty', pct === null);
    ring.querySelector('.value').setAttribute('stroke-dasharray', (pct || 0) + ' 100');
    button.querySelector('.usage-ctx').textContent = pct === null ? '' : pct + '%';
    const short = tight && ({'5h':'5小时', weekly:'本周'}[tight.kind] || tight.name.slice(0, 8));
    quota.textContent = tight ? short + ' ' + tight.used_percent + '%' : '';
    const balance = !supported(app) && hasBalance(app);
    const wallets = balance && data?.available ? data.wallets || [] : [];
    const wallet = wallets.find(w => w.kind === 'normal') || wallets[0];
    if (wallet) quota.textContent = '余额 ' + money(wallet);
    level(ring, pct);
    level(quota, tight?.used_percent);
    const when = tight && reset(tight);
    const desc = tight ? tight.name + '额度已用 ' + tight.used_percent + '%' + (when ? '，' + when + '重置' : '')
      : supported(app) ? '额度暂无数据' : '没有订阅额度';
    button.title = name(app) + ' · ' + (pct === null ? '上下文暂无数据' : '上下文约 ' + pct + '%') + '；' + desc;
    if (balance) {
      const label = name(app) + ' ' + (quota.textContent || '余额暂无数据');
      button.title = pct === null ? label : '上下文 ' + pct + '%，' + label;
    }
    button.setAttribute('aria-label', button.title);
    if (panel) drawPanel(m, app, r, pct, entry, rows);
  }
  function meter(parent, title, pct) {
    const line = element('div', 'usage-line');
    line.append(element('span', '', title), element('span', '', pct + '%'));
    const bar = element('div', 'usage-bar'), fill = element('div');
    fill.style.width = pct + '%';
    level(fill, pct);
    bar.append(fill);
    parent.append(line, bar);
  }
  function drawPanel(m, app, r, pct, entry, rows) {
    const {button, panel} = m;
    const focus = panel.contains(document.activeElement) && document.activeElement.dataset.action;
    panel.replaceChildren();
    panel.setAttribute('aria-label', name(app) + '的额度和上下文');
    const context = element('section'), quota = element('section'), footer = element('footer');
    const note = (parent, text) => parent.append(element('small', '', text));
    panel.append(context, quota, footer);
    if (pct !== null) {
      meter(context, '上下文', pct);
      if (Number.isFinite(r.used_tokens)) note(context, tokens(r.used_tokens) +
        (r.context_window ? ' / ' + tokens(r.context_window) : '') + ' tokens');
    } else {
      context.append(element('strong', '', '上下文'));
      note(context, app === 'antigravity' ? 'Antigravity 的上下文占比还读不到'
        : r?.context_state === 'waiting' ? '上下文等待更新' : '还没有上下文记录（发一条消息后会有）');
    }
    const balance = !supported(app) && hasBalance(app);
    quota.append(element('strong', '', name(app) + (balance ? ' 余额' : ' 额度')));
    const data = entry.data;
    if (!supported(app) && !balance) note(quota, app === 'deepseek' ? 'DeepSeek 按用量计费，没有订阅额度' : name(app) + '没有可读的订阅额度');
    else if (!data && entry.loading) note(quota, '正在读…');
    else if (!data && entry.error) note(quota, '读取失败：' + entry.error);
    else if (data?.available === false) note(quota, data.reason || '额度暂不可用');
    else if (balance && data?.available) {
      for (const wallet of data.wallets || []) {
        const line = element('div', 'usage-wallet');
        line.append(element('span', '', wallet.kind === 'bonus' ? '赠送余额' : '充值余额'),
          element('span', '', money(wallet)));
        quota.append(line);
      }
      note(quota, '按用量计费，没有订阅额度');
      if (data.stale) note(quota, '余额是上次读到的');
    }
    else if (!rows.length) note(quota, '没有额度数据');
    for (const row of rows) {
      const box = element('div', 'usage-window');
      box.classList.toggle('is-inactive', row.active === false);
      meter(box, row.name, row.used_percent);
      const when = reset(row);
      if (when) note(box, when + ' 重置');
      quota.append(box);
    }
    if (data?.extra_usage?.enabled && Number.isFinite(data.extra_usage.used_percent))
      note(quota, '额外用量已用 ' + data.extra_usage.used_percent + '%');
    if (data?.minimized) note(quota, 'Claude 窗口最小化时数字可能是旧的');
    if (data?.live_error) note(quota, data.live_error);
    const stamp = data?.as_of || entry.at;
    if (stamp) {
      const date = new Date(stamp);
      note(footer, '更新于 ' + (date.toDateString() === new Date().toDateString() ? '' : md(date) + ' ') + hm(date));
    }
    const refresh = element('button', '', entry.loading ? '正在读…' : '刷新');
    refresh.dataset.action = 'refresh';
    refresh.disabled = !!entry.loading || !(supported(app) || hasBalance(app));
    refresh.onclick = () => load(app, true);
    footer.append(refresh);
    if (!m.side) {
      const status = element('button', '', '会话状态');
      status.dataset.action = 'status';
      status.onclick = () => { close(m); if (typeof openRuntime !== 'undefined') openRuntime(button); };
      footer.append(status);
    }
    if (focus) (panel.querySelector('[data-action="' + focus + '"]:not(:disabled)') || panel).focus();
    position(m);
  }
  function position(m) {
    const {button, panel} = m;
    if (!panel) return;
    const rect = button.getBoundingClientRect();
    panel.style.left = Math.max(0, rect.right - panel.offsetWidth) + 'px';
    panel.style.top = (rect.top < 320 ? rect.bottom + 8 : Math.max(0, rect.top - panel.offsetHeight - 8)) + 'px';
  }
  function close(m) {
    const {button, panel} = m;
    if (!panel) return;
    panel.remove();
    m.panel = null;
    button.setAttribute('aria-expanded', 'false');
  }
  function open(m) {
    const {button} = m;
    const app = m.app();
    if (m.panel || !app || !button) return;
    const panel = m.panel = element('div', 'usage-pop');
    if (!m.side) panel.id = 'usageMeterPop';
    panel.tabIndex = -1;
    panel.setAttribute('role', 'dialog');
    panel.onkeydown = e => {
      if (e.key === 'Escape') { e.stopPropagation(); close(m); button.focus(); }
    };
    document.body.append(panel);
    button.setAttribute('aria-expanded', 'true');
    draw(m);
    panel.focus();
    const entry = cache.get(app);
    if (!entry || Date.now() - entry.at > OPEN_FRESH_MS) load(app, false);
  }
  function poll(app) {
    const entry = cache.get(app);
    if (app && (!entry || Date.now() - entry.at >= POLL_MS)) load(app, false);
  }
  function tick() {
    if (document.hidden) return;
    mount();
    for (const m of meters) {
      const button = m.button;
      if (!button?.isConnected) continue;
      const app = m.app(), id = m.chat()?.id, r = m.runtime();
      const box = (m.side && button.closest('.cside-composer')) || button.parentElement;
      button.classList.toggle('is-compact', box.clientWidth < NARROW);
      if (!app || m.prevApp !== app || m.prevId !== id || m.prevRuntime !== r) draw(m);
      m.prevApp = app;
      m.prevId = id;
      m.prevRuntime = r;
      poll(app);
      position(m);
    }
  }
  function attach({app, runtime}) {
    const m = {app, chat: () => null, runtime, side: true};
    m.button = newButton(m);
    meters.add(m);
    draw(m);
    return {
      button: m.button,
      update() { draw(m); poll(app()); },
      destroy() { close(m); meters.delete(m); m.button.remove(); }
    };
  }
  document.addEventListener('click', e => {
    for (const m of meters) {
      if (m.panel && !m.panel.contains(e.target) && !m.button.contains(e.target)) close(m);
    }
  }, true);
  document.addEventListener('visibilitychange', tick);
  window.usageMeter = {refresh: live => load(current()?.app, live), open: () => open(main), close: () => close(main), attach};
  tick();
  setInterval(tick, TICK_MS);
})();
