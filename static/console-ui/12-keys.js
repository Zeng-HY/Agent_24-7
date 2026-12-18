  async function fetchSlashCatalog(forNewStage) {
    const app = forNewStage ? (window.newChatUI?.currentApp?.() || Agents.ids()[0]) : cur?.app;
    const cid = forNewStage ? '' : (cur?.id || '');
    if (!app) return [];
    const cacheKey = app + ':' + (forNewStage ? '__new__' : cid);
    const cached = slashCache.get(cacheKey);
    if (cached && Date.now() - cached.at < 30000) return cached.items;

    let items = [];
    if (!forNewStage && cid) {
      const res = await api('/api/composer/commands?app=' + encodeURIComponent(app) + '&id=' + encodeURIComponent(cid));
      items = Array.isArray(res?.items) ? res.items : [];
    } else {
      const defaults = app === 'claude' ? [
        {name: 'compact', text: '/compact', title: '压缩上下文', detail: '把较早的对话压成摘要，腾出上下文', scope: '内置命令'},
        {name: 'init', text: '/init', title: '生成 CLAUDE.md', detail: '读一遍这个项目，写一份给 Claude 看的说明', scope: '内置命令'},
        {name: 'review', text: '/review', title: '审查改动', detail: '审查当前的代码改动', scope: '内置命令'},
        {name: 'plan', text: '/plan', title: '计划模式', detail: '先出计划、不改文件；后面写要计划的事', input: '要计划的事', scope: '内置命令'},
        {name: 'goal', text: '/goal', title: '长任务目标', detail: '设一个目标，Claude 停下前先检查做到没有；/goal clear 清除', input: '目标', scope: '内置命令'},
      ] : [];
      try {
        const folder = ($('newFolderChoice')?.querySelector('small')?.textContent || '').trim();
        const folderQ = folder && /[\\/]/.test(folder) ? '&folder=' + encodeURIComponent(folder) : '';
        const sk = await api('/api/chat/new/references?app=' + encodeURIComponent(app) + '&kind=skill&query=' + folderQ);
        const skills = (sk?.items || []).map(s => ({
          name: s.name,
          text: '/' + s.name,
          title: '',
          detail: s.description || '',
          scope: s.scope || '本地技能',
        }));
        const seen = new Set(defaults.map(d => d.name));
        items = [...defaults, ...skills.filter(s => s.name && !seen.has(s.name) && seen.add(s.name))];
      } catch (e) {
        items = defaults;
      }
    }
    slashCache.set(cacheKey, {at: Date.now(), items});
    return items;
  }

  function withRefs(fn) {
    if (window.referencesUI) fn(window.referencesUI);
    else addEventListener('teleply-references-ready', () => fn(window.referencesUI), {once: true});
  }
  withRefs(refs => {
    refs.setSlashSource(input => fetchSlashCatalog(input?.id === 'newText'));
    refs.attach($('newText'), {owner: () => null, kinds: ['slash']});
    const when = input => input?.id === 'cvText' && !!cur && !window.newChatUI?.isPreview?.(cur);
    refs.registerCommand({name:'switch', title:'换助手接着做', detail:'把这件事交给另一家接着做', when,
      run: () => $('cvAgentSwitch')?.click()});
    refs.registerCommand({name:'linked', title:'附带挂靠', detail:'选下一条消息带上哪些挂靠的对话', when,
      run: () => window.linkedUI?.openMenu()});
    refs.registerCommand({name:'side', title:'侧问', detail:'在右栏开一条侧边对话', when,
      run: () => openSideChatTab({parentConv:{...cur}})});
    refs.registerCommand({name:'quote', title:'引用对话', detail:'插入 @，从候选里选一条对话', when,
      run: input => refs.insertTrigger(input, '@')});
    refs.registerCommand({name:'split', title:'分屏', detail:'把这条对话放进分屏', when: input => when(input) && window.consoleWall,
      run: () => window.consoleWall.add({...cur})});
    refs.registerCommand({name:'new', title:'新建对话', detail:'沿用这条对话的分组、文件夹和助手', when,
      run: () => openSameDirNew(cur.app, false, groupForConvKey(cur.app + ':' + cur.id)?.id || '')});
  });
  document.addEventListener('pointerdown', e => {
    if (!selectionBar.contains(e.target)) hideSelection();
  }, true);

  function openDeskFind() {
    if (!isDesktop() || document.querySelector('dialog[open]') || overlays.length) return;
    const origin = document.activeElement;
    const dialog = el('dialog', 'desk-find');
    dialog.setAttribute('aria-label', '跨助手查找对话');
    const head = el('div', 'desk-find-head');
    head.append(Icons.el('search', {size: 20}));
    const input = el('input');
    input.placeholder = '搜索对话、分组、助手或最近进展';
    input.setAttribute('aria-label', input.placeholder);
    input.setAttribute('role', 'combobox');
    input.setAttribute('aria-expanded', 'true');
    input.setAttribute('aria-controls', 'deskFindList');
    input.autocomplete = 'off';
    input.maxLength = 200;
    const dismiss = el('button', '', 'Esc');
    dismiss.setAttribute('aria-label', '关闭查找');
    head.append(input, dismiss);
    const list = el('div', 'desk-find-list');
    list.id = 'deskFindList';
    list.setAttribute('role', 'listbox');
    list.setAttribute('aria-label', '会话');
    const note = el('div', 'desk-find-note');
    note.setAttribute('role', 'status');
    const foot = el('div', 'desk-find-foot');
    foot.append(el('span', '', '↑ ↓　选择'), el('span', '', 'Enter　打开'), el('span', '', 'Esc　返回原处'));
    dialog.append(head, note, list, foot);

    const memory = window.deskMemory;
    const local = new Map();
    const keyOf = c => c.app + ':' + c.id;
    function add(map, c) {
      if (!c?.app || !c.id || c.group || c.readable === false || window.newChatUI?.isPreview?.(c)) return;
      const key = keyOf(c), prev = map.get(key);
      const merged = {...prev, ...c};
      for (const field of ['title', 'folder', 'cwd', 'preview']) {
        if (!merged[field] && prev?.[field]) merged[field] = prev[field];
      }
      map.set(key, merged);
    }
    const groups = new Map();
    for (const g of layout.groups || []) {
      for (const key of g.items || []) {
        groups.set(key, g.name);
        const cached = resolveConvByKey(key, local);
        if (cached) add(local, {...cached, status: 'unknown'});
      }
    }
    for (const c of Object.values(layout.meta_cache || {})) add(local, c);
    for(const c of window.deskArrangement?.removed()||[])add(local,c);
    for (const c of memory?.aliases?.() || []) add(local, c);
    for (const c of memory?.recent?.() || []) add(local, c);
    for (const row of document.querySelectorAll('.tree-item,.tree-branch')) add(local, row._consoleConversation);
    for (const c of buildLiveConvMap().values()) add(local, c);
    add(local, cur);

    let timer, revision = 0, composing = false, results = [], selected = -1;
    function close() {
      ++revision;
      clearTimeout(timer);
      dialog.close();
      dialog.remove();
      if (origin?.isConnected) origin.focus({preventScroll: true});
    }
    function pick(index) {
      const c = results[index]?.c;
      if (c) { close(); window.openConv(c); }
    }
    function select(index, scroll) {
      list.children[selected]?.setAttribute('aria-selected', 'false');
      selected = index;
      const row = list.children[index];
      if (!row) { input.removeAttribute('aria-activedescendant'); return; }
      row.setAttribute('aria-selected', 'true');
      input.setAttribute('aria-activedescendant', row.id);
      if (scroll) row.scrollIntoView({block: 'nearest'});
    }
    function draw(q, remoteRows, status) {
      const needle = q.toLowerCase();
      const merged = new Map(local);
      for (const c of remoteRows) add(merged, c);
      const prior = selected > 0 ? results[selected]?.key : '';
      results = [];
      const matches = s => s && s.toLowerCase().includes(needle);
      function marked(tag, value) {
        const node = el(tag);
        const at = needle ? value.toLowerCase().indexOf(needle) : -1;
        if (at < 0) node.textContent = value;
        else node.append(value.slice(0, at), el('mark', '', value.slice(at, at + q.length)), value.slice(at + q.length));
        return node;
      }
      for (const [key, c] of merged) {
        const alias = memory?.alias?.(c) || c.alias || '';
        const title = memory?.title?.(c) || alias || c.title || '未命名对话';
        const source = Agents.name(c.app) || c.app;
        const place = [...new Set([groups.get(key), c.folder, c.cwd !== c.folder && c.cwd].filter(Boolean))].join(' · ') || '未分组';
        const fields = [title, alias, c.title, source, c.app, place, c.preview, c.id];
        const rank = fields.findIndex(matches);
        if (q && rank < 0) continue;
        let context = c.preview || (c.title !== title && c.title) || '';
        if (q && rank > 0 && ![source, place].includes(fields[rank])) context = fields[rank];
        if (context && q) {
          const at = context.toLowerCase().indexOf(needle);
          if (at > 30) context = '…' + context.slice(at - 24);
        }
        results.push({key, c, title, source, place, context, rank});
      }
      results.sort((a, b) => (q ? a.rank - b.rank : (b.c.openedAt || 0) - (a.c.openedAt || 0)) ||
        (b.c.updated || 0) - (a.c.updated || 0));
      note.textContent = [q ? '搜索结果' : '最近访问和活动', String(results.length), status].filter(Boolean).join(' · ');
      if (!results.length && !status) note.textContent = q ? '没有找到匹配的会话' : '暂无最近访问或活动';
      const rows = results.map(({title, source, place, c, context}, i) => {
        const row = el('div', 'desk-find-row');
        row.id = 'deskFindHit' + i;
        row.setAttribute('role', 'option');
        row.setAttribute('aria-selected', 'false');
        const icon = el('span', 'desk-find-icon');
        icon.innerHTML = Agents.icon(c.app);
        const main = el('span', 'desk-find-main');
        main.append(marked('strong', title));
        if (context) main.append(marked('small', context));
        const meta = el('span', 'desk-find-meta');
        meta.title = place;
        meta.append(marked('small', [source, place].filter(Boolean).join(' · ')),
          el('small', '', window.deskArrangement?.hidden(keyOf(c))?'已从列表移除':STATUS[c.status] || STATUS.unknown));
        row.append(icon, main, meta);
        row.onclick = () => pick(i);
        return row;
      });
      list.replaceChildren(...rows);
      select(results.length ? Math.max(0, results.findIndex(r => r.key === prior)) : -1, !!prior);
    }

    function refresh() {
      clearTimeout(timer);
      const seq = ++revision, q = input.value.trim();
      selected = -1;
      list.scrollTop = 0;
      draw(q, [], '查找中…');
      timer = setTimeout(async () => {
        const params = new URLSearchParams({app: 'all', query: q, limit: '100'});
        const searches = [params];
        // The list service searches titles and IDs. Agent names are a separate filter.
        if (q) for (const a of Agents.list()) {
          if ([a.id, Agents.name(a.id)].some(s => s?.toLowerCase().includes(q.toLowerCase())))
            searches.push(new URLSearchParams({app: a.id, query: '', limit: '100'}));
        }
        const replies = await Promise.allSettled(searches.map(p => api('/api/chats?' + p, null, 10000)));
        if (revision !== seq || !dialog.open) return;
        const remoteRows = replies.flatMap(r => r.value?.items || [])
          .flatMap(c => [c, ...(c.children || [])]);
        const failed = replies.some(r => r.status === 'rejected');
        const more = replies.some(r => r.value?.has_more);
        draw(q, remoteRows, failed ? '部分列表读取失败' : more ? '仅显示最近匹配项，可继续输入' : '');
      }, q ? 180 : 0);
    }

    input.addEventListener('compositionstart', () => { composing = true; ++revision; clearTimeout(timer); });
    input.addEventListener('compositionend', () => { composing = false; refresh(); });
    input.oninput = e => { if (!composing && !e.isComposing) refresh(); };
    dialog.onkeydown = e => {
      e.stopPropagation();
      if (composing || e.isComposing || e.keyCode === 229) return;
      if (e.key === 'Escape') { e.preventDefault(); close(); }
      else if (e.target === input && e.key === 'Enter') { e.preventDefault(); pick(selected); }
      else if (e.target === input && ['ArrowDown', 'ArrowUp'].includes(e.key) && results.length) {
        e.preventDefault();
        select((selected + (e.key === 'ArrowDown' ? 1 : -1) + results.length) % results.length, true);
      }
    };
    dialog.oncancel = e => { e.preventDefault(); if (!composing) close(); };
    dismiss.onclick = close;
    dialog.onclick = e => { if (e.target === dialog) close(); };
    document.body.append(dialog);
    dialog.showModal();
    input.focus({preventScroll: true});
    refresh();
  }
  window.deskFind = {open: openDeskFind};

  // ---- Desktop keyboard shortcuts
  document.addEventListener('keydown', e => {
    // An overlay (including a project picker) may already have consumed Escape.
    if (!isDesktop() || e.isComposing || e.defaultPrevented || overlays.length) return;
    if (document.querySelector('dialog[open]')) return;
    if (e.altKey && !e.ctrlKey && !e.metaKey && e.key.toLowerCase() === 'l') {
      e.preventDefault();
      window.linkedUI?.openMenu();
      return;
    }
    // Alt+S: Open SideChat in right auxiliary pane (carrying any selected text!)
    if (e.altKey && !e.ctrlKey && !e.metaKey && e.key.toLowerCase() === 's') {
      e.preventDefault();
      const sel = (window.getSelection?.()?.toString() || '').trim();
      openSideChatTab({parentConv: cur ? {...cur} : null, quoteText: sel});
      return;
    }
    // Alt+P: Preview current conversation's working directory in right auxiliary pane
    if (e.altKey && !e.ctrlKey && !e.metaKey && e.key.toLowerCase() === 'p') {
      e.preventDefault();
      const folder = currentFolderForNew();
      if (folder) openPreviewTab({target: cur ? {...cur} : null, href: folder, cwd: folder});
      return;
    }
    // Alt+N or Ctrl+Shift+N: New Conversation in right pane
    if ((e.altKey && !e.ctrlKey && !e.metaKey && e.key.toLowerCase() === 'n') ||
        ((e.ctrlKey || e.metaKey) && e.shiftKey && e.key.toLowerCase() === 'n')) {
      e.preventDefault();
      const g = cur ? groupForConvKey(cur.app + ':' + cur.id) : null;
      openSameDirNew(cur?.app, false, g?.id || '');
      return;
    }
    // Mono has a global finder. Other designs keep their sidebar shortcut.
    if ((e.ctrlKey || e.metaKey) && !e.shiftKey && !e.altKey && e.key.toLowerCase() === 'k') {
      e.preventDefault();
      if (root.dataset.consoleDesign === 'mono') return openDeskFind();
      if (root.dataset.cgDrawer === '1') document.querySelector('.cg-navigation')?.click();
      else if (root.dataset.sidebarCollapsed === '1') toggleSidebar();
      if (sidebarView !== 'recent') applySidebarView('recent');
      const searchInput = document.querySelector('.conversation-search input');
      searchInput?.focus();
      searchInput?.select?.();
      return;
    }
    // Alt+1..9 while in New Conversation Stage: quick switch agent
    if (e.altKey && !e.ctrlKey && !e.metaKey && /^[1-9]$/.test(e.key) && root.dataset.consoleStage === 'new') {
      const apps = Agents.list().filter(a => Agents.can(a.id, 'new'));
      const picked = apps[Number(e.key) - 1];
      if (picked) {
        e.preventDefault();
        window.newChatUI?.selectApp?.(picked.id);
      }
      return;
    }
    // Escape while in New Conversation Stage (with no overlay open and cur existing): return to cur
    if (e.key === 'Escape' && !overlays.length && root.dataset.consoleStage === 'new' && cur) {
      e.preventDefault();
      showChatStage();
    }
  });

