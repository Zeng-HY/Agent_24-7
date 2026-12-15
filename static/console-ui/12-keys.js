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

