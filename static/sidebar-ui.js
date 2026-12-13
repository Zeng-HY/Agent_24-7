/* The sidebar's conversations, grouped the way the desktop apps group them: Codex and Claude; under each, its projects,
   named as on the desktop (most recently used first, 其他对话 last); under each project, its conversations, newest first.
   Tap Codex, Claude or a project to fold or unfold it; the folds are kept on this phone. Tap a conversation to open it:
   the chat is put in place and the drawer slides away over it. 10 per project at first, 显示更多 adds 30 at a time.
   Each project's ＋ opens 新建对话 with that app and project filled in; 其他对话's ＋ starts a conversation in no project.
   Data: GET /api/chat/projects (remote.py, chat_projects.py), read when the drawer opens, at most every 15 s.

   Flat outline folders and brand-colour marks; reduced motion preserves static navigation. */
(() => {
  const drawer = $('navSheet'), links = drawer && drawer.querySelector('.nav-links');
  if (!links) return;
  const FOLDS = 'lbr_sidebar_folds', MORE = 30, STALE = 15000;
  let folds = {}; try { folds = JSON.parse(localStorage.getItem(FOLDS) || '{}') || {}; } catch (e) {}
  let data = null, loadedAt = 0, loading = null, failed = '', fresh = '';
  const extra = new Map(); // "app|key" -> conversations added with 显示更多 since the last full read
  const box = el('div', 'nav-tree'); box.setAttribute('role', 'tree'); box.setAttribute('aria-label', '按项目分组的对话');
  links.append(box);
  const E = 'cubic-bezier(.32,.72,0,1)'; // the one spring, as the drawer and the chat use
  const css = el('style');
  css.textContent = `.nav-tree{display:flex;flex-direction:column;padding-bottom:8px}
.tree-group{display:flex;flex-direction:column}
.tree-row{position:relative;display:flex;align-items:center;gap:9px;min-height:44px;padding:0 8px 0 12px;border-radius:12px;color:var(--text);cursor:pointer;-webkit-user-select:none;user-select:none;-webkit-touch-callout:none;outline:0;transition:background .16s}
.tree-row:active{background:rgba(29,35,48,.07)}.tree-row:focus-visible{box-shadow:inset 0 0 0 2px var(--blue)}
.tree-app{margin-top:12px;min-height:42px;font-size:14px;font-weight:600}
.tree-proj{font-size:15px;font-weight:500}
.tree-item{min-height:40px;padding-left:43px;font-size:14px}
.tree-branch-toggle{position:relative;z-index:3;flex:none;display:inline-flex;align-items:center;gap:2px;min-height:28px;padding:0 6px;border-radius:999px;font-size:12px;color:var(--muted);background:rgba(29,35,48,.05);font-variant-numeric:tabular-nums}
.tree-branch-toggle:active{background:rgba(29,35,48,.12)}
.tree-branches{display:flex;flex-direction:column;margin-left:43px;padding-left:10px;border-left:2px solid var(--line)}
.tree-branches[hidden]{display:none}
.tree-branch{min-height:36px;padding-left:10px;font-size:13px}
.tree-branch .tree-dot{left:-5px}
.tree-branch-tag{flex:none;font-size:11px;padding:1px 6px;border-radius:999px;color:var(--muted);background:rgba(29,35,48,.06)}
.tree-name{flex:1;min-width:0;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
.tree-name small{display:block;font-size:12px;color:var(--muted);overflow:hidden;text-overflow:ellipsis}
.tree-time{flex:none;font-size:12px;color:var(--muted);font-variant-numeric:tabular-nums}
.tree-chev{flex:none;display:flex;color:var(--muted);transition:transform .34s ${E}}.tree-chev svg{width:16px;height:16px}
.tree-group.open>.tree-row .tree-chev{transform:rotate(90deg)}
.tree-more{min-height:40px;padding-left:43px;font-size:13px;color:var(--blue)}
.tree-note{font-size:13px;color:var(--muted);padding:8px 12px}
.tree-add{position:relative;z-index:3;flex:none;display:flex;align-items:center;justify-content:center;width:36px;height:36px;margin:-4px 0;border-radius:10px;color:var(--muted);outline:0;transition:transform .18s ${E},background .16s}
.tree-add svg{width:18px;height:18px}.tree-add:active{transform:scale(.82);background:rgba(29,35,48,.1)}.tree-add:focus-visible{box-shadow:inset 0 0 0 2px var(--blue)}
/* folding: the rows of an opening group grow in and arrive one after another; a closing group just goes */
.tree-kids{display:grid;grid-template-rows:0fr;transition:grid-template-rows .34s ${E}}
.tree-group.open>.tree-kids{grid-template-rows:1fr}
.tree-kids-in{overflow:hidden;min-height:0}
.tree-kids-in>*{opacity:0;transform:translateY(-5px);transition:opacity .2s ease,transform .34s ${E}}
.tree-group.open>.tree-kids>.tree-kids-in>*{opacity:1;transform:none;transition-delay:calc(var(--i,0)*24ms)}
/* icons */
.fd,.mark{width:24px;height:24px;flex:none;overflow:visible;filter:none}
.fd{color:#606975;fill:none;stroke:currentColor;stroke-width:1.5;stroke-linecap:round;stroke-linejoin:round}
.mark.codex{color:#1e222a}.mark.claude{fill:#d97757}.mark.deepseek{fill:#4d6bfe}.mark-img{width:24px;height:24px;object-fit:contain;border-radius:6px;flex:none}
/* running: a slow breathing ring round the green dot */
.tree-dot{position:absolute;left:26px;top:50%;width:7px;height:7px;margin-top:-3.5px;border-radius:50%;background:var(--green)}
.tree-dot::after{content:'';position:absolute;inset:0;border-radius:inherit;background:inherit;animation:lbrPing 1.8s ${E} infinite}
@keyframes lbrPing{0%{transform:scale(1);opacity:.55}100%{transform:scale(2.8);opacity:0}}
/* a conversation just made from the phone: lit up the next time the drawer shows it */
.tree-item.fresh{animation:lbrGlow 1.6s ease-out}
@keyframes lbrGlow{0%,30%{background:#fff4cc}100%{background:transparent}}
/* opening the drawer with a tap: its contents arrive one after another (navigation-ui.js adds lbr-entering) */
#navSheet .lbr-entering .nav-links>button,#navSheet .lbr-entering .nav-tree>.tree-group{animation:lbrRowIn .3s ${E} backwards;animation-delay:calc(var(--n,0)*24ms + 20ms)}
@keyframes lbrRowIn{from{opacity:0;transform:translateX(-10px)}}
#settingsBtn svg{transition:transform .46s ${E}}#settingsBtn.spin svg{transform:rotate(90deg)}`;
  document.head.append(css);
  const CHEV = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="m9 6 6 6-6 6"/></svg>';
  const PLUS = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" aria-hidden="true"><path d="M12 5v14M5 12h14"/></svg>';
  const folder = () => '<svg class="fd" viewBox="0 0 24 24" aria-hidden="true"><path d="M3 8V6.5A2.5 2.5 0 0 1 5.5 4H9l2.5 2.5h7A2.5 2.5 0 0 1 21 9v8.5a2.5 2.5 0 0 1-2.5 2.5h-13A2.5 2.5 0 0 1 3 17.5V8Zm0 1h18"/></svg>';
  const LOOSE = '<svg class="fd loose" viewBox="0 0 24 24" aria-hidden="true"><path d="M6 5h12a3 3 0 0 1 3 3v8a3 3 0 0 1-3 3H9l-5 3V8a3 3 0 0 1 2-3Z"/></svg>';

  const folded = (key, open) => key in folds ? !folds[key] : !open; // apps start open, projects closed
  function setFold(key, open) { folds[key] = open; try { localStorage.setItem(FOLDS, JSON.stringify(folds)); } catch (e) {} }
  function when(ms) {
    if (!ms) return '';
    const d = new Date(ms), now = new Date(), s = (now - d) / 1000;
    if (s < 60) return '刚刚';
    if (s < 3600) return Math.floor(s / 60) + '分钟';
    if (d.toDateString() === now.toDateString()) return hhmm(d);
    if (d.toDateString() === new Date(now - 86400000).toDateString()) return '昨天';
    return (d.getFullYear() === now.getFullYear() ? '' : String(d.getFullYear()).slice(2) + '-') + (d.getMonth() + 1) + '-' + d.getDate();
  }
  // One row: a div acting as a button (a label inside it gives the iPhone's tick, see navigation-ui.js tapLabel)
  function row(cls, level, act) {
    const r = el('div', 'tree-row ' + cls); r.setAttribute('role', 'treeitem'); r.setAttribute('aria-level', String(level)); r.tabIndex = 0;
    r.onclick = act; r.onkeydown = e => { if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); act(); } };
    window.navigationUI?.tapLabel?.(r);
    return r;
  }
  function chev() { const c = el('span', 'tree-chev'); c.innerHTML = CHEV; return c; }
  // A group: its head row, and its rows below in a box that grows open and shut. All rows are in the page from the
  // start, so opening only flips a class (and the head's label stays in the page to pass the tap on to the tick).
  function group(kind, key, openAtFirst, lead, label, level) {
    const g = el('div', 'tree-group'), open = !folded(key, openAtFirst); g.dataset.key = key; g.classList.toggle('open', open);
    const head = row('tree-' + kind, level, () => setOpen(g, !g.classList.contains('open')));
    head.setAttribute('aria-expanded', String(open)); head.insertAdjacentHTML('afterbegin', lead); head.append(el('span', 'tree-name', label), chev());
    const kids = el('div', 'tree-kids'), inner = el('div', 'tree-kids-in'); kids.inert = !open; kids.setAttribute('role', 'group');
    kids.append(inner); g.append(head, kids);
    return [g, head, inner];
  }
  function setOpen(g, open) {
    setFold(g.dataset.key, open); g.classList.toggle('open', open);
    g.firstElementChild.setAttribute('aria-expanded', String(open)); g.querySelector(':scope>.tree-kids').inert = !open;
  }
  // A project's ＋: the 新建对话 sheet with this app and this project filled in; 其他对话's ＋ makes a conversation in no
  // project (Codex: a new folder under Documents\Codex; Claude: No folder). Above the row's own label, so the tap is its.
  function plus(app, p) {
    const b = el('span', 'tree-add'); b.innerHTML = PLUS; b.setAttribute('role', 'button'); b.tabIndex = 0;
    b.setAttribute('aria-label', p.projectless ? '新建不在项目里的 ' + Agents.name(app) + ' 对话' : '在「' + p.name + '」新建对话');
    // not the row's: no fold. A click keeps its default, which is the label passing the tap on to the tick switch.
    const go = e => { e.stopPropagation(); window.newChatUI?.open({app, folder: p.folder, projectless: !!p.projectless, name: p.name}); };
    b.onclick = go; b.onkeydown = e => { if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); go(e); } };
    window.navigationUI?.tapLabel?.(b);
    return b;
  }
  const BRANCH_TAG = {side_chat: '侧边', fork: '分叉', side_session: '子会话'};
  function branchRow(b, parent) {
    const r = row('tree-branch', 4, () => openItem({...b, parent_title: parent.title}));
    r.dataset.id = b.app + ':' + b.id;
    r._consoleConversation = b;
    if (b.status === 'running' || b.status === 'waiting') {
      const dot = el('span', 'tree-dot');
      dot.setAttribute('aria-label', b.status === 'waiting' ? '等待你处理' : '运行中');
      if (b.status === 'waiting') dot.style.background = 'var(--amber)';
      r.append(dot);
    }
    const tag = BRANCH_TAG[b.kind];
    if (tag) r.append(el('span', 'tree-branch-tag', tag));
    r.append(el('span', 'tree-name', b.title), el('span', 'tree-time', when(b.updated)));
    return r;
  }
  function item(c) {
    const r = row('tree-item', 3, () => openItem(c)), name = el('span', 'tree-name', c.title);
    r.dataset.id = c.app + ':' + c.id;
    r._consoleConversation = c;
    if (c.place) name.append(el('small', '', c.place));
    if (c.status === 'running' || c.status === 'waiting') { const dot = el('span', 'tree-dot'); dot.setAttribute('aria-label', c.status==='waiting'?'等待你处理':'运行中');if(c.status==='waiting')dot.style.background='var(--amber)';r.append(dot); }
    r.append(name);
    const branches = Array.isArray(c.branches) ? c.branches : [];
    if (branches.length) {
      const bKey = 'br:' + c.app + ':' + c.id;
      const activeCur = typeof cur !== 'undefined' ? cur : null;
      const autoOpen = branches.some(b => b.status === 'running' || b.status === 'waiting' || (activeCur && activeCur.app === b.app && activeCur.id === b.id));
      const open = bKey in folds ? !!folds[bKey] : autoOpen;
      const boxWrap = el('div', 'tree-item-wrap');
      const list = el('div', 'tree-branches'); list.hidden = !open; list.setAttribute('role', 'group');
      const loadedIds = new Set(branches.map(b => b.id));
      let loadedCount = branches.length;
      const totalCount = Math.max(c.branch_count || 0, loadedCount);
      branches.forEach(b => list.append(branchRow(b, c)));
      if (totalCount > loadedCount) {
        const moreBtn = el('button', 'tree-more', '加载其余 ' + (totalCount - loadedCount) + ' 条支线');
        moreBtn.type = 'button';
        moreBtn.style.paddingLeft = '44px';
        moreBtn.onclick = async ev => {
          ev.stopPropagation();
          moreBtn.disabled = true;
          moreBtn.textContent = '读取中…';
          try {
            const res = await api('/api/chats/children?app=' + encodeURIComponent(c.app) + '&id=' + encodeURIComponent(c.id) + '&offset=0&limit=' + Math.max(50, totalCount));
            const items = Array.isArray(res?.items) ? res.items : [];
            for (const extra of items) {
              if (!extra?.id || loadedIds.has(extra.id)) continue;
              loadedIds.add(extra.id);
              loadedCount++;
              moreBtn.before(branchRow({...extra, app: extra.app || c.app}, c));
            }
            if (loadedCount >= (res?.total || totalCount) || !res?.has_more) moreBtn.remove();
            else { moreBtn.disabled = false; moreBtn.textContent = '加载其余 ' + ((res?.total || totalCount) - loadedCount) + ' 条支线'; }
          } catch (err) {
            moreBtn.disabled = false;
            moreBtn.textContent = '重试加载其余支线';
            toast(err.message || '读取支线失败', true);
          }
        };
        list.append(moreBtn);
      }
      const btn = el('span', 'tree-branch-toggle', (open ? '▾ ' : '▸ ') + (c.branch_count || branches.length));
      btn.setAttribute('role', 'button'); btn.tabIndex = 0;
      btn.setAttribute('aria-expanded', String(open));
      btn.setAttribute('aria-label', (open ? '收起' : '展开') + '侧边与分叉对话');
      const flip = e => {
        e.stopPropagation();
        const next = list.hidden;
        list.hidden = !next;
        setFold(bKey, next);
        btn.textContent = (next ? '▾ ' : '▸ ') + (c.branch_count || branches.length);
        btn.setAttribute('aria-expanded', String(next));
      };
      btn.onclick = flip; btn.onkeydown = e => { if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); flip(e); } };
      r.append(btn, el('span', 'tree-time', when(c.updated)));
      boxWrap.append(r, list);
      return boxWrap;
    }
    r.append(el('span', 'tree-time', when(c.updated)));
    return r;
  }
  function openItem(c) {
    const conv = {app: c.app, id: c.id, title: c.title, folder: c.folder, cwd: c.cwd, status: c.status, updated: c.updated,
                  ...(c.kind ? {kind: c.kind} : {}), ...(c.parent ? {parent: c.parent} : {}),
                  ...(c.parent_title ? {parent_title: c.parent_title} : {}), ...(c.branches ? {branches: c.branches, branch_count: c.branch_count} : {})};
    if (window.navigationUI?.openFromDrawer) navigationUI.openFromDrawer(() => openConv(conv)); else openConv(conv);
  }

  function render() {
    const keep = links.scrollTop;
    box.replaceChildren();
    if (!data) { box.append(el('div', 'tree-note', failed ? '读不到项目：' + failed : '读取中…')); return; }
    data.apps.forEach((app, n) => {
      const [ag, , apps] = group('app', 'app:' + app.app, true, Agents.icon(app.app), app.name || Agents.name(app.app), 1);
      ag.style.setProperty('--n', n + 1);
      const desktop = document.documentElement.dataset.console === '1';
      if (desktop) {
        const head = ag.firstElementChild;
        head.insertBefore(el('span','tree-count',String(app.projects.length)),head.lastElementChild);
        head.setAttribute('aria-label', (app.name || Agents.name(app.app)) + '，' + app.projects.length + ' 组');
      }
      if (!app.projects.length) apps.append(el('div', 'tree-note', '没有对话'));
      app.projects.forEach((p, i) => {
        const pk = app.app + '|' + p.key, [pg, ph, rows] = group('proj', 'p:' + pk, false, p.projectless ? LOOSE : folder(), p.name, 2);
        pg.style.setProperty('--i', Math.min(i, 10));
        if (desktop) {
          ph.title = p.folder || p.name;
          ph.insertBefore(el('span','tree-count',String(p.count ?? p.items.length)),ph.lastElementChild);
        }
        if (p.folder || p.projectless) ph.insertBefore(plus(app.app, p), ph.querySelector('.tree-chev'));
        const seen = new Set(), list = [...p.items, ...(extra.get(pk) || [])].filter(c => !seen.has(c.id) && seen.add(c.id));
        list.forEach((c, j) => { const r = item(c); r.style.setProperty('--i', Math.min(j, 10)); rows.append(r); });
        if (list.length < p.count) {
          const m = row('tree-more', 3, () => more(app.app, p, list.length, m));
          m.append(el('span', 'tree-name', '显示更多（还有 ' + (p.count - list.length) + ' 个）')); m.style.setProperty('--i', Math.min(list.length, 10));
          rows.append(m);
        }
        apps.append(pg);
      });
      box.append(ag);
    });
    links.scrollTop = keep;
  }
  async function more(app, p, have, rowNode) {
    if (rowNode.dataset.busy) return; rowNode.dataset.busy = '1'; rowNode.querySelector('.tree-name').textContent = '读取中…';
    try {
      const j = await api('/api/chat/projects?app=' + app + '&key=' + encodeURIComponent(p.key) + '&offset=' + have + '&limit=' + MORE);
      const pk = app + '|' + p.key; extra.set(pk, [...(extra.get(pk) || []), ...j.items]); p.count = j.count;
    } catch (e) { toast('没读到更多对话：' + e.message, true); }
    render();
  }
  // Drawn once the drawer stands still. The PC answers in about 0.6 s and the drawer opens in 0.36 s, so the answer used
  // to arrive just after it stopped: the whole tree was rebuilt and its entrance played a second time, which the user saw
  // as the end of the opening stuttering (10-14). An answer like the last one leaves the rows as they are.
  function whenStill(draw) {
    const sheetBox = drawer.querySelector('.box');
    if (!sheetBox || !sheetBox.classList.contains('lbr-entering')) { draw(); return; }
    const watch = new MutationObserver(() => { if (!sheetBox.classList.contains('lbr-entering')) { watch.disconnect(); draw(); } });
    watch.observe(sheetBox, {attributes: true, attributeFilter: ['class']});
  }
  // A full read; projects opened further with 显示更多 come back as long as they were
  function load(force) {
    if (loading || (!force && data && Date.now() - loadedAt < STALE)) return loading;
    const wanted = [...extra].filter(([, v]) => v.length).map(([k, v]) => { const i = k.indexOf('|'); return [k.slice(0, i), k.slice(i + 1), v.length]; });
    loading = (async () => {
      const shown = () => JSON.stringify([data && data.apps, failed, [...extra]]), before = shown();  // not data.now, the PC's clock
      try {
        data = await api('/api/chat/projects' + (wanted.length ? '?more=' + encodeURIComponent(JSON.stringify(wanted)) : ''));
        loadedAt = Date.now(); failed = ''; extra.clear();
      } catch (e) { failed = e.message; }
      if (shown() !== before) await new Promise(done => whenStill(() => { try { render(); } finally { done(); } }));
      loading = null;
    })();
    return loading;
  }
  // The conversation made last from the phone, lit up and in view the next time the drawer opens (its groups unfold)
  function showFresh() {
    const r = fresh && box.querySelector(`.tree-item[data-id="${CSS.escape(fresh)}"]`);
    if (!r) return;
    fresh = '';
    for (let g = r.closest('.tree-group'); g; g = g.parentElement && g.parentElement.closest('.tree-group')) if (!g.classList.contains('open')) setOpen(g, true);
    r.classList.remove('fresh'); void r.offsetWidth; r.classList.add('fresh');
    setTimeout(() => r.scrollIntoView({block: 'nearest'}), 380);
  }
  // Read when the drawer opens (class is-open comes with every way of opening it), and once soon after the page loads
  new MutationObserver(() => { if (drawer.classList.contains('is-open')) Promise.resolve(load(false)).then(showFresh); }).observe(drawer, {attributes: true, attributeFilter: ['class']});
  // the gear turns a quarter as the settings come up
  const gear = $('settingsBtn');
  if (gear) gear.addEventListener('click', () => { gear.classList.add('spin'); setTimeout(() => gear.classList.remove('spin'), 520); });
  render();
  if (document.readyState === 'complete') setTimeout(() => load(false), 1500); else addEventListener('load', () => setTimeout(() => load(false), 1500), {once: true});
  window.sidebarUI = {load, render, highlight(id) { fresh = id; }};
})();
