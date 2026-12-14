(() => {
  if (document.documentElement.dataset.console !== '1') return;
  const KIND = {side_chat:'侧问', fork:'分叉', manual:'拖入'};
  const STATUS = {running:'运行中', waiting:'等你处理', failed:'出错', error:'出错', idle:'空闲', done:'已完成', completed:'已完成'};
  const state = new Map();
  let timer = 0;

  function stamp(v) {
    const n = typeof v === 'number' || /^\d+$/.test(v) ? Number(v) : typeof v === 'string' ? Date.parse(v) : 0;
    return Number.isFinite(n) && n > 0 ? (n >= 1e12 ? n : n * 1000) : 0;
  }

  async function refresh(c, force = false) {
    if (!c?.app || c.id == null || c.id === '' || window.newChatUI?.isPreview?.(c)) return;
    const key = chatKey(c);
    if (!state.has(key)) state.set(key, {at:0, seq:0, marks:[]});
    const s = state.get(key);
    if (!force && Date.now() - s.at < 5000) return;
    s.at = Date.now();
    const seq = ++s.seq;
    try {
      const data = await api('/api/console/relations?' + new URLSearchParams({app:c.app, id:String(c.id)}));
      if (seq !== s.seq) return;
      const marks = data.children.filter(m => Object.hasOwn(KIND, m.kind))
        .map(m => ({app:m.app, id:String(m.id), kind:m.kind, title:m.title || '', status:m.status || 'unknown', created:stamp(m.created_at)}))
        .filter(m => m.created).sort((a,b) => a.created - b.created);
      const changed = JSON.stringify(s.marks) !== JSON.stringify(marks);
      s.marks = marks;
      if (changed && cur && chatKey(cur) === key && $('cvMsgs').dataset.ready) renderMsgs(currentMessages);
    } catch {}
  }

  function stopTimer() {
    clearTimeout(timer);
    timer = 0;
  }
  function onOpen(c) {
    stopTimer();
    refresh(c, true);
  }
  document.addEventListener('teleply-linked-changed', () => cur && refresh(cur));

  function decorateRows(rows, list) {
    if (!cur) return stopTimer();
    const s = state.get(chatKey(cur));
    if (Date.now() - (s?.at || 0) > 60000) setTimeout(() => refresh(cur), 0);
    if (!s?.marks.length) return stopTimer();
    const index = new Map();
    function visit(items) {
      for (const c of items) {
        index.set(chatKey(c), c);
        if (c.children) visit(c.children);
      }
    }
    visit(convItems);
    const times = rows.map(r => Date.parse((r.message || r.activity?.items?.[0])?.time));
    const inserts = [];
    for (const m of s.marks) {
      const at = times.findLastIndex(time => Number.isFinite(time) && time <= m.created);
      if (at < 0) continue;
      const live = index.get(chatKey(m));
      inserts.push({at, mark:{...m, status:live?.status || m.status, title:live?.title || m.title}});
    }
    const running = inserts.some(({mark}) => mark.status === 'running');
    for (const {at, mark} of inserts.reverse()) rows.splice(at + 1, 0, {key:'mark:' + chatKey(mark), mark});
    if (!running) stopTimer();
    else if (!timer && document.visibilityState === 'visible') {
      timer = setTimeout(() => { timer = 0; refresh(cur, true); }, 10000);
    }
  }

  function render(n, mark) {
    const span = (name, text) => el('span', 'thread-mark-' + name, text);
    const icon = span('icon');
    icon.innerHTML = Agents.icon(mark.app);
    const title = span('title', mark.title || '未命名对话');
    title.title = title.textContent;
    const actions = span('actions');
    function button(act, label, click) {
      const b = el('button', 'thread-mark-act', label);
      b.type = 'button';
      b.dataset.act = act;
      b.onclick = click;
      actions.append(b);
      return b;
    }
    if (mark.status !== 'running') {
      const b = button('handback', '交回结论', async () => {
        b.disabled = true;
        try { await window.referencesUI.handback({app:mark.app, id:mark.id}, {...cur}, 'smart'); }
        catch (err) { toast('交回没成功：' + err.message, true); }
        finally { b.disabled = false; }
      });
    }
    button('open', '在右栏打开', () => window.consoleAuxUI?.openSideChat({
      parentConv:{...cur}, sideConv:{app:mark.app, id:mark.id, title:mark.title, status:mark.status}
    }));
    n.className = 'thread-mark';
    n.replaceChildren(span('kind', '↳ ' + KIND[mark.kind]), span('sep', '·'), icon, title);
    if (Object.hasOwn(STATUS, mark.status)) n.append(span('sep', '·'), span('status', STATUS[mark.status]));
    n.append(actions);
  }
  window.threadMarks = {onOpen, refresh, decorateRows, render, polling: () => !!timer};
})();
