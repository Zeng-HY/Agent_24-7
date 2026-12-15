  function applySavedAuxWidth() {
    let w = AUX_DEFAULT_W;
    try {
      const saved = Number(localStorage.getItem(AUX_W_KEY));
      if (Number.isFinite(saved) && saved >= AUX_MIN_W && saved <= AUX_MAX_W) w = Math.round(saved);
    } catch (e) {}
    root.style.setProperty('--console-aux-w', w + 'px');
  }

  function syncAuxVisibility() {
    if (isDesktop() && auxTabs.length > 0) {
      root.dataset.consoleAux = '1';
    } else {
      delete root.dataset.consoleAux;
    }
  }

  function renderAuxTabStrip() {
    auxTabsBar.replaceChildren();
    for (const t of auxTabs) {
      const isAct = t.id === activeAuxTabId;
      const btn = el('div', 'console-aux-tab' + (isAct ? ' is-active' : ''));
      btn.setAttribute('role', 'tab');
      btn.setAttribute('aria-selected', String(isAct));
      btn.dataset.tabId = t.id;
      btn.title = t.subtitle || t.title || '';

      const ic = el('span', 'console-aux-tab-icon');
      if (t.kind === 'sidechat' && t.app && window.Agents) {
        ic.innerHTML = Agents.icon(t.app);
      } else if (t.kind === 'sidechat') {
        ic.innerHTML = SIDECHAT_SVG;
      } else {
        ic.textContent = t.isFolder ? '📁' : '📄';
      }
      btn.append(ic, el('span', 'console-aux-tab-label', t.title || (t.kind === 'sidechat' ? '侧边对话' : '文件预览')));

      if (t.status === 'running') {
        btn.append(el('span', 'console-aux-tab-dot'));
      }

      const closeBtn = el('button', 'console-aux-tab-close', '×');
      closeBtn.type = 'button';
      closeBtn.title = '关闭此标签页';
      closeBtn.setAttribute('aria-label', '关闭 ' + (t.title || '标签页'));
      closeBtn.onclick = ev => {
        ev.stopPropagation();
        closeAuxTab(t.id);
      };
      btn.append(closeBtn);
      btn.onclick = () => activateAuxTab(t.id);
      auxTabsBar.append(btn);
      t.panel.classList.toggle('is-active', isAct);
      t.controller?.setVisible?.(isAct && auxTabs.length > 0);
    }
    syncAuxVisibility();
  }

  function activateAuxTab(tabId) {
    if (!auxTabs.some(t => t.id === tabId)) return;
    activeAuxTabId = tabId;
    renderAuxTabStrip();
  }

  function closeAuxTab(tabId) {
    const idx = auxTabs.findIndex(t => t.id === tabId);
    if (idx < 0) return;
    const [removed] = auxTabs.splice(idx, 1);
    try { removed.controller?.destroy?.(); } catch (e) {}
    removed.panel.remove();
    if (activeAuxTabId === tabId) {
      const next = auxTabs[Math.min(idx, auxTabs.length - 1)];
      activeAuxTabId = next ? next.id : '';
    }
    renderAuxTabStrip();
  }

  function closeAllAuxTabs() {
    while (auxTabs.length) {
      const t = auxTabs.pop();
      try { t.controller?.destroy?.(); } catch (e) {}
      t.panel.remove();
    }
    activeAuxTabId = '';
    renderAuxTabStrip();
  }
  auxCloseAllBtn.onclick = closeAllAuxTabs;

  function normPreviewKey(req) {
    if (req.file?.id && req.target?.app && req.target?.id) {
      return 'fileid:' + req.target.app + ':' + req.target.id + ':' + req.file.id;
    }
    let raw = String(req.href || req.path || req.file?.path || '').trim().replace(/\\/g, '/');
    if (!req.literal) raw = raw.replace(/#L\d+(?:C\d+)?(?:-L?\d+)?$/i, '');
    if (raw && !/^(?:file:|[A-Za-z]:\/|\/)/i.test(raw)) {
      raw = (req.cwd || req.target?.cwd || '').replace(/\\/g,'/').replace(/\/$/,'') + '/' + raw;
    }
    return raw ? 'href:' + raw.toLowerCase() : '';
  }

  const MAX_PREVIEW_TABS = 6;
  function openPreviewTab(req = {}) {
    if (!isDesktop() || !window.consolePreviewUI?.openInContainer) return null;
    const dedupeKey = normPreviewKey(req);
    if (dedupeKey) {
      const existing = auxTabs.find(t => t.kind === 'preview' && t.dedupeKey === dedupeKey && t.ownerKey === chatKey(req.target));
      if (existing) {
        activateAuxTab(existing.id);
        existing.controller?.refresh?.();
        return existing.id;
      }
    }
    const previewTabs = auxTabs.filter(t => t.kind === 'preview');
    if (previewTabs.length >= MAX_PREVIEW_TABS) {
      const victim = previewTabs.find(t => t.id !== activeAuxTabId) || previewTabs[0];
      if (victim) closeAuxTab(victim.id);
    }
    const id = 'aux_' + (++auxTabSeq);
    const panel = el('div', 'console-aux-panel');
    auxBody.append(panel);
    const rawHref = String(req.href || req.path || req.file?.path || '');
    const initTitle = req.title || req.file?.name || rawHref.replace(/[\\/]+$/, '').split(/[\\/]/).pop() || '文件预览';
    const tab = {
      id,
      kind: 'preview',
      ownerKey: chatKey(req.target),
      dedupeKey,
      title: initTitle,
      subtitle: rawHref,
      isFolder: req.file?.view === 'folder' || (!/\.[A-Za-z0-9]{1,10}$/.test(initTitle) && !req.file?.ext),
      panel,
      controller: null,
    };
    auxTabs.push(tab);
    activeAuxTabId = id;
    renderAuxTabStrip();

    tab.controller = window.consolePreviewUI.openInContainer(panel, req, {
      onTitle(newTitle, fullPath) {
        if (newTitle) tab.title = newTitle;
        if (fullPath) {
          tab.subtitle = fullPath;
          tab.dedupeKey = 'href:' + String(fullPath).replace(/\\/g, '/').toLowerCase();
          tab.isFolder = !/\.[A-Za-z0-9]{1,10}$/.test(tab.title);
        }
        renderAuxTabStrip();
      },
    });
    return id;
  }

  function focusSideTab(tab) {
    const trigger = document.activeElement;
    requestAnimationFrame(() => {
      // Do not steal typing from the main draft or a newly opened menu.
      if (activeAuxTabId === tab.id && document.activeElement === trigger && !overlays.length) {
        tab.controller?.focusInput?.();
      }
    });
  }

  function openSideChatTab({parentConv = null, sideConv = null, quoteText = '', forceNew = false, initialMode = ''} = {}) {
    if (!isDesktop() || !window.consoleSideChatUI?.mount) return null;
    const effParent = parentConv || (cur ? {...cur} : null);
    if (sideConv?.app && sideConv?.id) {
      const convKeyStr = sideConv.app + ':' + sideConv.id;
      const existing = auxTabs.find(t => t.kind === 'sidechat' && t.convKey === convKeyStr);
      if (existing) {
        activateAuxTab(existing.id);
        if (quoteText) existing.controller?.setQuote?.(quoteText);
        focusSideTab(existing);
        return existing.id;
      }
    } else if (!forceNew) {
      const draftExisting = auxTabs.find(t => t.kind === 'sidechat' && !t.convKey && t.parentKey === (effParent ? effParent.app + ':' + effParent.id : ''));
      if (draftExisting) {
        activateAuxTab(draftExisting.id);
        if (initialMode) draftExisting.controller?.setMode?.(initialMode);
        if (quoteText) draftExisting.controller?.setQuote?.(quoteText);
        focusSideTab(draftExisting);
        return draftExisting.id;
      }
    }

    const id = 'aux_' + (++auxTabSeq);
    const panel = el('div', 'console-aux-panel');
    auxBody.append(panel);
    const tab = {
      id,
      kind: 'sidechat',
      app: sideConv?.app || effParent?.app || '',
      convKey: sideConv?.app && sideConv?.id ? (sideConv.app + ':' + sideConv.id) : '',
      parentKey: effParent?.app && effParent?.id ? (effParent.app + ':' + effParent.id) : '',
      title: sideConv?.title || (initialMode === 'fork' ? '新建上下文分叉' : '新建侧边对话'),
      subtitle: sideConv?.cwd || effParent?.cwd || '',
      status: sideConv?.status || 'idle',
      panel,
      controller: null,
    };
    auxTabs.push(tab);
    activeAuxTabId = id;
    renderAuxTabStrip();

    tab.controller = window.consoleSideChatUI.mount(panel, {
      parentConv: effParent,
      sideConv,
      quoteText,
      initialMode,
      getExistingBranches(p) {
        return p ? collectBranchesForConv(p).filter(b => b.kind !== 'subagent') : [];
      },
      onSwitchBranch(switched) {
        const nextKey = switched.app + ':' + switched.id;
        const dup = auxTabs.find(t => t !== tab && t.kind === 'sidechat' && t.convKey === nextKey);
        if (dup) {
          const draftVal = tab.controller?.getDraft?.() || '';
          const quoteVal = tab.controller?.getQuote?.() || '';
          closeAuxTab(tab.id);
          activateAuxTab(dup.id);
          if (quoteVal) dup.controller?.setQuote?.(quoteVal);
          if (draftVal) dup.controller?.setDraftIfEmpty?.(draftVal);
          focusSideTab(dup);
          return false;
        }
        tab.app = switched.app;
        tab.convKey = nextKey;
        tab.title = switched.title || '侧边对话';
        tab.status = switched.status || 'idle';
        renderAuxTabStrip();
        return true;
      },
      onCreated(created) {
        tab.app = created.app;
        tab.convKey = created.app + ':' + created.id;
        tab.title = created.title || '侧边对话';
        tab.status = 'running';
        renderAuxTabStrip();
        fetchLayout();
        window.threadMarks?.refresh?.(effParent, true);
        window.readingUI ? readingUI.loadList(false, true) : loadConvs();
      },
      onTitleChange(newTitle, newStatus) {
        if (newTitle) tab.title = newTitle;
        if (newStatus) tab.status = newStatus;
        const curConv = tab.controller?.getConv?.();
        if (curConv?.app) tab.app = curConv.app;
        renderAuxTabStrip();
      },
      onOpenFile(fileReq) {
        openPreviewTab({
          target: tab.controller?.getConv?.() || effParent,
          href: fileReq.href,
          cwd: fileReq.cwd || effParent?.cwd || '',
          title: fileReq.title || '',
        });
      },
      onPromoteToMain(targetConv) {
        openConv(targetConv);
      },
    });
    focusSideTab(tab);
    return id;
  }

  window.consoleAuxUI = {
    openPreview: openPreviewTab,
    openSideChat: openSideChatTab,
    closeTab: closeAuxTab,
    closeAll: closeAllAuxTabs,
    isOpen: () => auxTabs.length > 0 && root.dataset.consoleAux === '1',
    getTabs: () => auxTabs.map(t => ({id: t.id, kind: t.kind, title: t.title, convKey: t.convKey, dedupeKey: t.dedupeKey})),
    promoteToMain: c => openConv(c),
  };

  // The popover belongs to the selection and to its original conversation.
  const selectionBar = el('div', 'console-selection');
  function selectionAction(id, name, label, title) {
    const button = el('button'); button.id = id; button.type = 'button'; button.title = title;
    button.innerHTML = Icons.svg(name, {size:16}); button.append(el('span','',label));
    return button;
  }
  const quoteBtn = selectionAction('consoleSelQuoteBtn','message-square-quote','引用','引用到草稿 (Ctrl+L)');
  const selSideBtn = selectionAction('consoleSelSideChatBtn','panel-right-open','侧问','带着这段开侧问 (Alt+S)');
  selSideBtn.className = 'console-sel-sidechat';
  const sendBtn = selectionAction('consoleSelSendBtn','send','发给…','发给别的对话 (Ctrl+Shift+L)');
  const copySelection = selectionAction('consoleSelCopyBtn','copy','复制','复制');
  selectionBar.append(quoteBtn, selSideBtn, sendBtn, copySelection);
  selectionBar.hidden = true;
  document.body.append(selectionBar);
  let selectedText = '', selectedSource = null, selectedOwner = null, selectionFrame;
  function hideSelection() {
    cancelAnimationFrame(selectionFrame);
    selectedText = '';
    selectedSource = null;
    selectionBar.hidden = true;
  }
  function updateSelectionPill() {
    hideSelection();
    if (!isDesktop() || !cur || root.dataset.consoleStage !== 'chat' || overlays.length) return;
    const sel = window.getSelection();
    if (!sel?.rangeCount || sel.isCollapsed) return;
    const range = sel.getRangeAt(0);
    const ancestor = range.commonAncestorContainer;
    const box = (ancestor.nodeType === 1 ? ancestor : ancestor.parentElement)?.closest('#cvMsgs, .cside-msgs');
    if (!box) return;
    const {app,id,title} = box.id === 'cvMsgs' ? cur : box.dataset;
    if (app && id) selectedSource = {app,id,title:title || ''};
    else {
      const chat = box.closest('.cw-tile[data-chat]')?.dataset.chat || '';
      const split = chat.indexOf(':');
      if (split > 0 && split < chat.length-1) selectedSource = {app:chat.slice(0,split),id:chat.slice(split+1),title:''};
    }
    quoteBtn.hidden = sendBtn.hidden = !selectedSource;
    const text = sel.toString().trim();
    if (!text) return;
    const rect = range.getBoundingClientRect();
    const bounds = box.getBoundingClientRect();
    if (rect.bottom < bounds.top || rect.top > bounds.bottom || !rect.width) return;
    selectionBar.hidden = false;
    const w = selectionBar.offsetWidth, h = selectionBar.offsetHeight;
    const left = Math.max(0, bounds.left) + 8;
    const right = Math.min(innerWidth, bounds.right) - w - 8;
    const top = rect.top - h - 8 >= bounds.top ? rect.top - h - 8 : rect.bottom + 8;
    if (left > right || top + h > Math.min(innerHeight, bounds.bottom)) return hideSelection();
    selectedText = text;
    selectedOwner = cur;
    selectionBar.style.left = Math.min(right, Math.max(left, rect.left + (rect.width - w) / 2)) + 'px';
    selectionBar.style.top = top + 'px';
  }
  selectionBar.onmousedown = e => e.preventDefault();
  quoteBtn.onclick = () => {
    if (cur !== selectedOwner || !selectedSource) return hideSelection();
    if (window.referencesUI.addQuote(cur,{text:selectedText,source:selectedSource})) {
      if (selectedText.length > 2000) toast('引文超过 2000 字，只带首尾');
      hideSelection(); window.getSelection()?.removeAllRanges(); $('cvText').focus();
    }
  };
  sendBtn.onclick = () => {
    if (cur !== selectedOwner || !selectedSource) return hideSelection();
    const text = selectedText, source = selectedSource;
    hideSelection();
    window.referencesUI.pickChat('发给…', target => {
      if (window.referencesUI.addQuote(target,{text,source})) window.openConv(target);
    });
  };
  document.addEventListener('keydown', e => {
    if (selectionBar.hidden || !(e.ctrlKey || e.metaKey) || e.altKey || e.key.toLowerCase() !== 'l') return;
    const button = e.shiftKey ? sendBtn : quoteBtn;
    if (!button.hidden) { e.preventDefault(); button.click(); }
  });
  selSideBtn.onclick = () => {
    if (cur !== selectedOwner || !selectedText) return hideSelection();
    const quoteText = selectedText;
    hideSelection();
    window.getSelection()?.removeAllRanges();
    openSideChatTab({parentConv: {...cur}, quoteText, forceNew: true});
  };
  copySelection.onclick = async () => {
    if (cur !== selectedOwner || !selectedText) return hideSelection();
    try { await navigator.clipboard.writeText(selectedText); }
    catch { toast('请按 Ctrl+C 复制选中的文字', true); }
    hideSelection();
  };
  document.addEventListener('mouseup', e => {
    if (e.button === 0 && e.target.closest?.("#cvMsgs, .cside-msgs")) selectionFrame = requestAnimationFrame(updateSelectionPill);
  });
  document.addEventListener('keyup', e => {
    if (e.key === 'Escape') { hideSelection(); hideRowPreview(); }
    else if (e.shiftKey && /^(Arrow|Home|End)/.test(e.key)) updateSelectionPill();
  });
  $('cvMsgs').addEventListener('scroll', hideSelection, {passive:true});
  window.addEventListener('resize', hideSelection);
  window.addEventListener('blur', hideSelection);
  document.addEventListener('selectionchange', () => {
    if (!selectionBar.hidden && window.getSelection()?.isCollapsed) hideSelection();
  });

  auxResizer.addEventListener('pointerdown', e => {
    if (!isDesktop()) return;
    e.preventDefault();
    auxResizer.classList.add('is-dragging');
    auxResizer.setPointerCapture?.(e.pointerId);
    let raf = 0, latestW = 0;
    const move = ev => {
      const maxAllowed = Math.min(AUX_MAX_W, Math.max(AUX_MIN_W, window.innerWidth - 760));
      latestW = Math.max(AUX_MIN_W, Math.min(maxAllowed, Math.round(window.innerWidth - ev.clientX)));
      if (!raf) {
        raf = requestAnimationFrame(() => {
          raf = 0;
          root.style.setProperty('--console-aux-w', latestW + 'px');
        });
      }
    };
    const stop = () => {
      if (raf) { cancelAnimationFrame(raf); raf = 0; }
      if (latestW) {
        root.style.setProperty('--console-aux-w', latestW + 'px');
        try { localStorage.setItem(AUX_W_KEY, String(latestW)); } catch (err) {}
        saveDeviceLayout({right_width: latestW});
      }
      auxResizer.classList.remove('is-dragging');
      window.removeEventListener('pointermove', move);
      window.removeEventListener('pointerup', stop);
      window.removeEventListener('pointercancel', stop);
    };
    window.addEventListener('pointermove', move);
    window.addEventListener('pointerup', stop);
    window.addEventListener('pointercancel', stop);
  });

