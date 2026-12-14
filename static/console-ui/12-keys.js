  function hideSlashPalette() {
    slashGen++;
    slashPalette.hidden = true;
    slashTargetInput = null;
    slashMatches = [];
    slashSelectedIdx = 0;
  }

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

  function positionSlashPalette(inp) {
    const anchor = inp.closest('.cv-row, .new-composer') || inp;
    const r = anchor.getBoundingClientRect();
    slashPalette.style.left = Math.max(12, r.left) + 'px';
    slashPalette.style.width = Math.min(540, Math.max(280, r.width)) + 'px';
    slashPalette.style.bottom = Math.max(12, window.innerHeight - r.top + 8) + 'px';
  }

  function applySlashPick(item) {
    if (!slashTargetInput || !item) return;
    const inp = slashTargetInput;
    const val = inp.value;
    const m = val.match(/^\s*\/[^\s\n]*/);
    const rest = m ? val.slice(m[0].length).replace(/^\s*/, '') : '';
    const prefix = (item.text || ('/' + item.name)) + ' ';
    inp.value = prefix + rest;
    const pos = prefix.length;
    inp.setSelectionRange(pos, pos);
    inp.dispatchEvent(new Event('input', {bubbles: true}));
    hideSlashPalette();
    inp.focus({preventScroll: true});
  }

  function renderSlashPalette() {
    slashPalette.replaceChildren();
    if (!slashMatches.length || !slashTargetInput) {
      slashPalette.hidden = true;
      return;
    }
    slashMatches.forEach((item, idx) => {
      const btn = el('button', 'console-slash-item');
      btn.type = 'button';
      btn.setAttribute('role', 'option');
      btn.setAttribute('aria-selected', String(idx === slashSelectedIdx));
      btn.append(
        el('span', 'console-slash-cmd', item.text || ('/' + item.name)),
        el('span', 'console-slash-desc', [item.title, item.detail].filter(Boolean).join(' · ') || '本地技能')
      );
      if (item.scope) btn.append(el('span', 'console-slash-scope', item.scope));
      btn.onpointerdown = ev => ev.preventDefault();
      btn.onclick = () => applySlashPick(item);
      slashPalette.append(btn);
    });
    slashPalette.hidden = false;
    positionSlashPalette(slashTargetInput);
    const activeNode = slashPalette.children[slashSelectedIdx];
    activeNode?.scrollIntoView?.({block: 'nearest'});
  }

  async function checkSlashTrigger(inp) {
    if (!isDesktop() || !inp) { hideSlashPalette(); return; }
    const forNew = inp.id === 'newText';
    if (!forNew && !cur) { hideSlashPalette(); return; }
    const val = inp.value;
    // Match leading /command token on first line while cursor is inside that first token
    const m = val.match(/^\/([A-Za-z0-9_:.-]{0,48})(?:\s|$)/);
    if (!m || inp.selectionStart > 1 + m[1].length || val.includes('\n')) {
      hideSlashPalette();
      return;
    }
    const needle = m[1].toLowerCase();
    const myGen = ++slashGen;
    try {
      const catalog = await fetchSlashCatalog(forNew);
      if (myGen !== slashGen || document.activeElement !== inp) return;
      const filtered = catalog.filter(it =>
        !needle ||
        String(it.name || '').toLowerCase().includes(needle) ||
        String(it.title || '').toLowerCase().includes(needle) ||
        String(it.detail || '').toLowerCase().includes(needle)
      ).slice(0, 24);
      if (!filtered.length) { hideSlashPalette(); return; }
      slashTargetInput = inp;
      slashMatches = filtered;
      slashSelectedIdx = 0;
      renderSlashPalette();
    } catch (e) {
      if (myGen === slashGen) hideSlashPalette();
    }
  }

  for (const id of ['cvText', 'newText']) {
    const inp = $(id);
    if (!inp) continue;
    inp.addEventListener('input', e => { if (!e.isComposing) checkSlashTrigger(inp); });
    inp.addEventListener('click', () => checkSlashTrigger(inp));
    inp.addEventListener('keydown', e => {
      if (slashPalette.hidden || slashTargetInput !== inp || e.isComposing) return;
      if (e.key === 'ArrowDown' || e.key === 'ArrowUp') {
        e.preventDefault();
        slashSelectedIdx = (slashSelectedIdx + (e.key === 'ArrowDown' ? 1 : -1) + slashMatches.length) % slashMatches.length;
        renderSlashPalette();
      } else if ((e.key === 'Enter' && !e.ctrlKey && !e.metaKey && !e.shiftKey) || e.key === 'Tab') {
        e.preventDefault();
        e.stopImmediatePropagation();
        applySlashPick(slashMatches[slashSelectedIdx]);
      } else if (e.key === 'Escape') {
        e.preventDefault();
        e.stopImmediatePropagation();
        hideSlashPalette();
      }
    }, true);
  }
  document.addEventListener('pointerdown', e => {
    if (!slashPalette.hidden && e.target !== slashTargetInput && !slashPalette.contains(e.target)) {
      hideSlashPalette();
    }
    if (!selectionBar.contains(e.target)) hideSelection();
  }, true);

  // ---- Desktop keyboard shortcuts
  document.addEventListener('keydown', e => {
    // An overlay (including a project picker) may already have consumed Escape.
    if (!isDesktop() || e.isComposing || e.defaultPrevented || overlays.length) return;
    if (document.querySelector('dialog[open]')) return;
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
    // Ctrl+K: Focus left sidebar search input
    if ((e.ctrlKey || e.metaKey) && !e.shiftKey && !e.altKey && e.key.toLowerCase() === 'k') {
      e.preventDefault();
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

