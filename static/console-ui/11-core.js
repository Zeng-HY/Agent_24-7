  function applySavedWidth() {
    let w = root.dataset.consoleDesign === 'mono' ? Math.round(Math.min(322, Math.max(282, innerWidth * .21))) : root.dataset.consoleSkin === 'classic' ? 364 : DEFAULT_W;
    try {
      const saved = Number(localStorage.getItem(SIDEBAR_W_KEY));
      if (Number.isFinite(saved) && saved >= MIN_W && saved <= MAX_W) w = Math.round(saved);
    } catch (e) {}
    root.style.setProperty('--console-sidebar-w', w + 'px');
    applySavedAuxWidth();
  }

  function mountDesktop() {
    if (mounted) return;
    mounted = true;
    root.dataset.console = '1';
    applySavedWidth();

    const header = document.querySelector('body > header') || sidebar.querySelector('header');
    const homeSec = document.querySelector('section.conversation-home');
    const convView = $('convView');
    const newSheet = $('newSheet');
    const navFoot = $('navSheet')?.querySelector('.nav-foot');
    const navLinks = $('navSheet')?.querySelector('.nav-links');

    origHeaderNext = header?.nextSibling || null;
    origHomeNext = homeSec?.nextSibling || null;
    origConvNext = convView?.nextSibling || null;
    origNewNext = newSheet?.nextSibling || null;
    origNavFoot = navFoot || null;
    origNavLinks = navLinks || null;

    if (!sidebar.isConnected) document.body.prepend(sidebar, resizer, main, auxResizer, auxPane);
    syncAuxVisibility();

    if (header) {
      const topRow = header.querySelector('.app-top');
      const newChatBtn = topRow?.querySelector('button[aria-label="新建对话"]');
      if (topRow && !brandMark.isConnected) topRow.prepend(brandMark);
      if (topRow && newChatBtn) {
        newChatBtn.title = '新建对话 (Alt+N)';
        headActions.replaceChildren(newGroupHeadBtn, newChatBtn);
        topRow.append(headActions);
      }
      sidebar.append(header);
    }

    // Assemble compact filter stack: Search + Display Options (⋯) on row 1, single-line Agent Chips on row 2
    const searchBox = document.querySelector('.conversation-search');
    const displayBtn = document.querySelector('.list-display');
    const chipsBox = homeSec?.querySelector('.chips') || filterStack.querySelector('.chips');

    if (searchBox && searchBox.parentElement !== searchWrap) {
      origSearchParent = searchBox.parentElement;
      searchWrap.append(searchBox, searchKbd);
      const inp = searchBox.querySelector('input');
      if (inp && !inp._consoleWired) {
        inp._consoleWired = true;
        const syncHasVal = () => searchWrap.classList.toggle('has-value', !!inp.value);
        inp.addEventListener('input', syncHasVal);
        syncHasVal();
      }
    }
    if (displayBtn && displayBtn.parentElement !== searchRow) {
      origDisplayParent = displayBtn.parentElement;
      displayBtn.title = '列表排序与筛选';
      searchRow.append(displayBtn);
    }
    if (chipsBox && chipsBox.parentElement !== filterStack) {
      origChipsParent = chipsBox.parentElement;
      origChipsNext = chipsBox.nextSibling;
      filterStack.append(chipsBox);
    }
    wireMultiSelectChips(chipsBox);
    loadSavedMultiApps();
    applyMultiAppSelection(false);

    sidebar.append(viewBar, filterStack, sideScroll, sideFoot);
    if (homeSec) sideScroll.append(homeSec);
    sideScroll.append(projectHost);

    const dot = $('serviceDot'), status = $('serviceStatus');
    if (dot && status) {
      sideFoot.replaceChildren(dot, status, footActions);
      window.consoleSettings?.mountAccount?.(sideFoot, dot, status);
      formatDesktopServiceStatus();
    }

    if (convView) {
      const cvTop = convView.querySelector('.cv-top');
      const cvTitle = cvTop?.querySelector('.cv-title');
      const moreBtn = cvTop?.querySelector('button[aria-label="对话菜单"]');
      if (cvTop && cvTitle && !agentPill.isConnected) cvTop.insertBefore(agentPill, cvTitle);
      if (cvTop && !deskArrows.isConnected) cvTop.prepend(deskArrows);
      if (cvTop && !cvTools.isConnected) {
        cvTools.replaceChildren(branchesTopBtn, sideChatTopBtn, previewDirTopBtn);
        if (moreBtn) cvTop.insertBefore(cvTools, moreBtn);
        else cvTop.append(cvTools);
      }
      main.append(convView);
    }

    if (newSheet) {
      const folderBtn = $('newFolderChoice'), modelBtn = $('newModelChoice'), permBtn = $('newPermissionChoice');
      if (folderBtn && modelBtn && permBtn && !folderBtn.parentElement?.classList.contains('console-new-options-grid')) {
        const grid = el('div', 'console-new-options-grid');
        folderBtn.before(grid);
        grid.append(folderBtn, modelBtn, permBtn);
      }
      const shHead = newSheet.querySelector('.sh-head');
      const closeBtn = shHead?.querySelector(':scope > button');
      if (shHead && !newGroupTargetBadge.isConnected) {
        if (closeBtn) shHead.insertBefore(newGroupTargetBadge, closeBtn);
        else shHead.append(newGroupTargetBadge);
      }
      if (closeBtn && !origNewCloseHandler) {
        origNewCloseHandler = closeBtn.onclick;
        closeBtn.removeAttribute('onclick');
        closeBtn.onclick = () => {
          if (isDesktop()) {
            if (cur) showChatStage();
          } else {
            closeSheet('newSheet');
          }
        };
      }
      if (overlays.some(o => o.id === 'newSheet')) closeSheet('newSheet');
      newSheet.removeAttribute('role');
      newSheet.removeAttribute('aria-modal');
      newSheet.style.display = '';
      main.append(newSheet);
    }

    mountGlass();
    startMono();
    addDesktopSettings();
    applySidebarView(sidebarView);
    renderDesktopConvs();
    if (convApp !== 'all' && convApp.includes(',')) {
      window.readingUI ? readingUI.loadList(false, true) : loadConvs();
    }
    fetchLayout();
    loadDeviceLayout();

    if (cur) {
      showChatStage();
    } else {
      openNewStage();
      window.openNewSheet?.();
    }
  }

  function unmountDesktop() {
    window.consoleWall?.exit();
    stopMono();
    deskArrows.remove();
    window.consoleGlass?.destroy();
    hideRowPreview();
    delete root.dataset.console;
    delete root.dataset.consoleStage;
    delete root.dataset.consoleAux;
    delete root.dataset.hasCur;
    if (!mounted) return;
    mounted = false;
    hideSelection();

    const header = sidebar.querySelector('header');
    const homeSec = sideScroll.querySelector('section.conversation-home');
    const convView = $('convView');
    const newSheet = $('newSheet');
    const navTree = projectHost.querySelector('.nav-tree');

    // Restore mobile header button, chips, searchBox, displayBtn
    if (header) {
      const topRow = header.querySelector('.app-top');
      const newChatBtn = headActions.querySelector('button[aria-label="新建对话"]');
      if (topRow && newChatBtn) topRow.append(newChatBtn);
      headActions.remove();
      brandMark.remove();
    }
    const chipsBox = filterStack.querySelector('.chips');
    const searchBox = searchWrap.querySelector('.conversation-search');
    const displayBtn = searchRow.querySelector('.list-display');
    if (chipsBox && origChipsParent) {
      origChipsParent.insertBefore(chipsBox, origChipsNext?.parentNode === origChipsParent ? origChipsNext : origChipsParent.firstChild);
    }
    if (displayBtn && (chipsBox || origDisplayParent)) {
      (chipsBox || origDisplayParent).append(displayBtn);
    }
    if (searchBox && chipsBox?.parentNode) {
      chipsBox.after(searchBox);
    }

    if (homeSec) homeSec.hidden = false;
    if (navTree && origNavLinks) origNavLinks.append(navTree);
    const dot = $('serviceDot'), status = $('serviceStatus'), gear = $('settingsBtn');
    if (origNavFoot && dot && status) {
      origNavFoot.prepend(dot, status);
      if (gear && !gear.isConnected) origNavFoot.append(gear);
    }
    if (header) document.body.insertBefore(header, origHeaderNext?.parentNode === document.body ? origHeaderNext : document.body.firstChild);
    if (homeSec) document.body.insertBefore(homeSec, origHomeNext?.parentNode === document.body ? origHomeNext : null);
    if (convView) {
      document.body.insertBefore(convView, origConvNext?.parentNode === document.body ? origConvNext : null);
      convView.style.display = cur ? 'flex' : 'none';
    }
    if (newSheet) {
      const closeBtn = newSheet.querySelector('.sh-head > button');
      if (closeBtn) closeBtn.textContent = '关闭';
      newSheet.style.display = 'none';
      document.body.insertBefore(newSheet, origNewNext?.parentNode === document.body ? origNewNext : null);
    }
    baseRenderConvs();
    syncInert();
  }

  function syncLayoutMode() {
    if (shouldUseConsole()) mountDesktop();
    else unmountDesktop();
  }

  // ---- Sidebar width drag resizer (rAF-throttled for 60fps resizing)
  resizer.addEventListener('pointerdown', e => {
    if (e.button !== 0 || !isDesktop()) return;
    e.preventDefault();
    resizer.setPointerCapture(e.pointerId);
    resizer.classList.add('dragging');
    let raf = 0, latestW = 0;
    const onMove = ev => {
      latestW = Math.max(MIN_W, Math.min(MAX_W, Math.round(ev.clientX)));
      if (!raf) {
        raf = requestAnimationFrame(() => {
          raf = 0;
          root.style.setProperty('--console-sidebar-w', latestW + 'px');
        });
      }
    };
    const onUp = ev => {
      if (raf) { cancelAnimationFrame(raf); raf = 0; }
      resizer.classList.remove('dragging');
      resizer.removeEventListener('pointermove', onMove);
      resizer.removeEventListener('pointerup', onUp);
      resizer.removeEventListener('pointercancel', onUp);
      const w = latestW || Math.max(MIN_W, Math.min(MAX_W, Math.round(ev.clientX)));
      root.style.setProperty('--console-sidebar-w', w + 'px');
      try { localStorage.setItem(SIDEBAR_W_KEY, String(w)); } catch (err) {}
      saveDeviceLayout({left_width: w});
    };
    resizer.addEventListener('pointermove', onMove);
    resizer.addEventListener('pointerup', onUp);
    resizer.addEventListener('pointercancel', onUp);
  });

  // The main pane owns a small back/forward stack. Keep only routing fields,
  // never messages or draft text. openConv handles draft and scroll restoration.
  const deskTrail = [];
  const readingPlaces = new Map();
  function saveReadingPlace() {
    const box = $('cvMsgs');
    if (!cur || root.dataset.consoleStage !== 'chat' || !box?.dataset.ready || !box.clientHeight) return;
    const key = chatKey(cur);
    readingPlaces.delete(key);
    if (atMessageEnd(box, 12) && !window.readingUI?.historyWindow) return;
    const top = box.getBoundingClientRect().top;
    const row = [...box.children].find(n => n.getBoundingClientRect().bottom > top);
    if (!row) return;
    // A DOM key may contain projected text. Only a real message ID can go to the API.
    const id = row.dataset.messageId || row.querySelector('[data-message-id]')?.dataset.messageId;
    readingPlaces.set(key, {id, tail: currentMessages.at(-1)?.id, key: row.dataset.key, offset: row.getBoundingClientRect().top - top});
    if (readingPlaces.size > 80) readingPlaces.delete(readingPlaces.keys().next().value);
  }
  let deskPosition = -1;
  const deskArrows = el('div', 'desk-arrows');
  function trailButton(direction, label, iconName) {
    const b = el('button', 'icon-btn');
    b.type = 'button';
    b.title = label;
    b.setAttribute('aria-label', label);
    b.innerHTML = Icons.svg(iconName, {size: 16});
    b.disabled = true;
    b.onclick = () => moveInTrail(direction);
    deskArrows.append(b);
    return b;
  }
  const deskPrev = trailButton(-1, '上一条对话 (Alt+←)', 'chevron-left');
  const deskNext = trailButton(1, '下一条对话 (Alt+→)', 'chevron-right');
  function trackMainChat(c, restore, position) {
    if (!c?.app || !c.id || c.group || window.newChatUI?.isPreview?.(c)) return;
    const same = chatKey(deskTrail[deskPosition]) === chatKey(c);
    if (position != null) deskPosition = position;
    else if (!same) {
      deskTrail.splice(deskPosition + 1);
      if (deskTrail.length >= 80) deskTrail.shift();
      deskPosition = deskTrail.length;
    }
    const {app, id, title, folder, cwd, kind, parent, parent_title, status, updated} = c;
    deskTrail[deskPosition] = {app, id, title, folder, cwd, kind, parent, parent_title, status, updated};
    deskPrev.disabled = deskPosition <= 0;
    deskNext.disabled = deskPosition >= deskTrail.length - 1;
    if (!restore && !same && root.dataset.consoleDesign === 'mono') {
      window.deskMemory?.visit?.(c);
      window.deskViews?.showVisit?.(c);
    }
  }
  function moveInTrail(step) {
    const position = deskPosition + step;
    const target = deskTrail[position];
    if (!target || root.dataset.consoleStage !== 'chat' || root.dataset.consoleWall === '1') return;
    const live = buildLiveConvMap().get(chatKey(target));
    window.openConv(live || target, true, {position});
    if (chatKey(cur) === chatKey(target)) replaceUIState();
  }
  document.addEventListener('keydown', e => {
    if (!isDesktop() || root.dataset.consoleDesign !== 'mono' || !e.altKey ||
        e.ctrlKey || e.shiftKey || e.metaKey || e.isComposing || e.defaultPrevented ||
        !['ArrowLeft', 'ArrowRight'].includes(e.key) || overlays.length ||
        document.querySelector('dialog[open]') || e.target.closest?.('#consoleAuxPane')) return;
    e.preventDefault();
    moveInTrail(e.key === 'ArrowLeft' ? -1 : 1);
  });

  // ---- Hook openConv & closeConv so switching chats updates stage & active row highlight cleanly
  const baseOpenConv = window.openConv;
  window.openConv = function (c, fromHistory = false, navigation = {}) {
    hideSelection();
    if (isDesktop() && window.consoleWall?.focusExisting(c)) return;
    if (isDesktop() && root.dataset.consoleDesign === 'mono') {
      saveReadingPlace();
      const place = readingPlaces.get(chatKey(c));
      if (place && !c.messages) c = {...c, readingPlace: {...place, explicit: navigation.position != null}};
    }
    const res = baseOpenConv.call(this, c, fromHistory);
    if (cur && projectKey(cur) && !cur.kind && !window.newChatUI?.isPreview(cur)) {
      visited.set(cur.app + ':' + projectKey(cur), {...cur});
      if (visited.size > 80) visited.delete(visited.keys().next().value);
    }
    if (isDesktop() && cur) {
      if (chatKey(c) === chatKey(cur)) trackMainChat(cur, navigation.restore, navigation.position);
      showChatStage();
    }
    return res;
  };

  const baseCloseConv = window.closeConv;
  window.closeConv = function (fromHistory) {
    const res = baseCloseConv.call(this, fromHistory);
    if (isDesktop()) {
      openNewStage();
      window.openNewSheet?.();
    }
    return res;
  };

  new MutationObserver(() => {
    applyProjectOrderToTree();
    syncActiveRowHighlight();
  }).observe(projectHost, {childList: true, subtree: true});

  // File intake is shared with the + picker. Only claim OS files, never the
  // sidebar's pointer-based ordering or an ordinary selection/text paste.
  function fileZone(target) {
    if (!isDesktop() || overlays.length || document.querySelector('dialog[open]')) return null;
    if (root.dataset.consoleStage === 'new' && target.closest?.('#newSheet')) return $('newText')?.closest('.new-composer');
    if (root.dataset.consoleStage === 'chat' && cur && target.closest?.('#convView .message-region, #convView .cv-bottom')) {
      return $('cvText')?.closest('.cv-row');
    }
    return null;
  }
  function receiveFiles(zone, files) {
    if (!zone || !files.length) return;
    const tile=zone.closest('.cw-tile');
    if(tile && !tile.classList.contains('cw-active'))return toast('请先选中接收附件的对话',true);
    const fresh = zone.classList.contains('new-composer');
    const add = fresh ? window.newChatUI?.addDesktopFiles : window.filesUI?.addDesktopFiles;
    if (!add) return toast('附件功能未能加载，请重新打开中控台', true);
    if (fresh ? add(files) : add(cur, files)) $(fresh ? 'newText' : 'cvText').focus({preventScroll:true});
  }
  document.addEventListener('paste', e => {
    if (e.defaultPrevented || !['newText','cvText'].includes(e.target.id)) return;
    const data = e.clipboardData;
    if (!data || data.getData('text/plain')) return;
    const files = data.files?.length ? [...data.files] : Array.from(data.items || [])
      .filter(item => item.kind === 'file').map(item => item.getAsFile()).filter(Boolean);
    if (!files.length) return;
    const zone = fileZone(e.target);
    if (!zone) return;
    e.preventDefault();
    if (!data.files && e.target.id === 'newText' && files.every(f => f.type.startsWith('image/'))) {
      window.newChatUI?.addFiles(files);
    } else receiveFiles(zone, files);
  });

  let highlighted = null;
  function highlight(zone) {
    if (highlighted === zone) return;
    highlighted?.classList.remove('composer-drop-target');
    highlighted = zone;
    zone?.classList.add('composer-drop-target');
  }
  function isFileDrag(e) {
    return isDesktop() && e.dataTransfer?.types.includes('Files');
  }
  for (const type of ['dragenter','dragover']) document.addEventListener(type, e => {
    if (!isFileDrag(e)) return;
    e.preventDefault();
    const zone = fileZone(e.target);
    e.dataTransfer.dropEffect = zone ? 'copy' : 'none';
    highlight(zone);
  });
  window.addEventListener('dragleave', e => {
    if (highlighted && !e.relatedTarget) highlight(null);
  });
  for (const type of ['dragend','blur']) window.addEventListener(type, () => highlight(null));
  document.addEventListener('drop', e => {
    highlight(null);
    if (!isFileDrag(e)) return;
    e.preventDefault();
    const zone = fileZone(e.target);
    if (!zone) return toast('请把文件拖到主对话或新建对话中');
    const items = [...e.dataTransfer.items].filter(item => item.kind === 'file');
    const folders = items.filter(item => item.webkitGetAsEntry?.()?.isDirectory);
    const host=window.filesUI?.canHostDrop?.();
    const folderFiles=host?folders.map(item=>item.getAsFile()).filter(Boolean):[];
    const files = items.length ? items.filter(item => !folders.includes(item)).map(item => item.getAsFile()).filter(Boolean)
      : [...e.dataTransfer.files];
    if (!files.length && !folderFiles.length) {
      if (folders.length) return toast('文件夹请通过「添加文件夹」选择');
      return toast('未能读取拖入的文件', true);
    }
    if (folders.length > folderFiles.length) toast('文件夹请通过「添加文件夹」选择');
    receiveFiles(zone, [...files, ...folderFiles]);
  });

  // ---- Native Slash Command & Local Skill Autocomplete Palette (/ in #cvText & #newText)
  const slashPalette = el('div', 'console-slash-palette');
  slashPalette.id = 'consoleSlashPalette';
  slashPalette.hidden = true;
  slashPalette.setAttribute('role', 'listbox');
  slashPalette.setAttribute('aria-label', '本地技能与斜杠命令');
  document.body.append(slashPalette);

  const slashCache = new Map();
  let slashTargetInput = null;
  let slashMatches = [];
  let slashSelectedIdx = 0;
  let slashGen = 0;

