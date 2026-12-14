  function openNewStage() {
    if (!isDesktop()) return;
    dismissOverlays();
    root.dataset.consoleStage = 'new';
    window.consoleWall?.sync();
    root.dataset.hasCur = cur ? '1' : '0';
    const closeBtn = $('newSheet')?.querySelector('.sh-head > button');
    if (closeBtn) closeBtn.textContent = cur ? '返回当前对话' : '关闭';
    syncNewGroupTargetBadge();
    syncInert();
    syncActiveRowHighlight();
    requestAnimationFrame(() => $('newText')?.focus({preventScroll: true}));
  }

  function showChatStage() {
    if (!isDesktop()) return;
    root.dataset.consoleStage = 'chat';
    syncActiveHeader();
    syncActiveRowHighlight();
    syncInert();
  }

  // ---- Remember original parent anchors so resizing below 960px restores mobile DOM cleanly
  let origHeaderNext = null;
  let origHomeNext = null;
  let origConvNext = null;
  let origNewNext = null;
  let origNavFoot = null;
  let origNavLinks = null;
  let origNewCloseHandler = null;
  let origChipsParent = null;
  let origChipsNext = null;
  let origSearchParent = null;
  let origDisplayParent = null;

  // ==================== Right Auxiliary Workbench Pane (File/Markdown Preview + Native/Cross-Agent SideChat) ====================
  const AUX_W_KEY = 'lbr_console_aux_w';
  const AUX_MIN_W = 320, AUX_MAX_W = 780, AUX_DEFAULT_W = 470;

  const auxResizer = el('div');
  auxResizer.id = 'consoleAuxResizer';
  auxResizer.setAttribute('role', 'separator');
  auxResizer.setAttribute('aria-orientation', 'vertical');
  auxResizer.title = '拖动调整右侧副窗格宽度';

  const auxPane = el('aside');
  auxPane.id = 'consoleAuxPane';
  auxPane.setAttribute('aria-label', '右侧预览与侧边对话副窗格');

  const auxHead = el('div', 'console-aux-head');
  const auxTabsBar = el('div', 'console-aux-tabs');
  auxTabsBar.setAttribute('role', 'tablist');

  const auxHeadActions = el('div', 'console-aux-head-actions');
  const auxNewSideBtn = el('button', 'console-mini-btn');
  auxNewSideBtn.type = 'button';
  auxNewSideBtn.innerHTML = PLUS_SVG;
  auxNewSideBtn.title = '新增侧边对话标签页 (Alt+S)';
  auxNewSideBtn.setAttribute('aria-label', '新增侧边对话标签页');
  auxNewSideBtn.onclick = () => openSideChatTab({parentConv: cur ? {...cur} : null, forceNew: true});

  const auxCloseAllBtn = el('button', 'console-mini-btn');
  auxCloseAllBtn.type = 'button';
  auxCloseAllBtn.innerHTML = icon('close');
  auxCloseAllBtn.title = '收起右侧副窗格';
  auxCloseAllBtn.setAttribute('aria-label', '收起右侧副窗格');

  auxHeadActions.append(auxNewSideBtn, auxCloseAllBtn);
  auxHead.append(auxTabsBar, auxHeadActions);

  const auxBody = el('div', 'console-aux-body');
  auxPane.append(auxHead, auxBody);

  const auxTabs = [];
  let activeAuxTabId = '';
  let auxTabSeq = 0;

