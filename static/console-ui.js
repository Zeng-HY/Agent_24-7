/* Teleply PC Unified Central Console controller (Phase 2 & Phase 3).
 * - Two-pane wide-screen layout (left conversation workbench + right unified multi-agent workspace)
 * - Silent background execution header (X-Teleply-Silent: 1)
 * - In-window 4-agent switching with draft & @conversation reference carry-over
 * - Custom cross-agent conversation groups, hierarchical conversation docking, and mouse drag-and-drop ordering
 * - Clipboard screenshot paste (Ctrl+V), drag-and-drop image upload, and keyboard shortcuts
 */
function initializeConsoleUI() {
  'use strict';

  const SIDEBAR_W_KEY = 'lbr_console_sidebar_w';
  const SIDEBAR_VIEW_KEY = 'lbr_console_sidebar_view';
  const LAYOUT_CACHE_KEY = 'lbr_console_layout_v1';
  const DOCK_FOLDS_KEY = 'lbr_console_dock_folds';
  const MIN_W = 224, MAX_W = 520, DEFAULT_W = 252;

  const BRAND_SVG = '<svg viewBox="0 0 1000 822" aria-hidden="true"><path fill="currentColor" d="M952.29 309.99C971.64 360.41 950.3 394.33 930.26 439.36L829.81 664.97C813.37 701.89 801.23 742.69 764.78 764.89C737.69 781.39 704.59 786.56 674.16 777.12C660.58 772.91 647.68 766.24 634.71 760.47L576.24 734.43C531.76 714.63 494.65 703.75 475.56 654.04C456.21 603.63 477.55 569.7 497.59 524.67L598.04 299.06C614.48 262.14 626.62 221.35 663.07 199.15C690.16 182.65 723.26 177.47 753.69 186.91C767.27 191.13 780.17 197.79 793.14 203.56L851.61 229.6C896.09 249.4 933.2 260.28 952.29 309.99ZM680.54 141.66C655.54 148.78 631.82 161.42 612.97 179.49L606.82 150.56C603.85 136.61 602.91 119.77 586.75 115.01C576.82 112.08 564.83 116.96 555.11 119.03L483.53 134.24L227.89 188.58L152.91 204.52C141.71 206.9 126.92 207.23 119.25 216.97C116.42 220.55 114.54 224.88 114.17 229.44C113.45 238.47 122.47 273.05 124.84 284.18L159.02 445C161.28 455.64 166.61 488.21 170.82 495.92C172.63 499.25 175.32 502 178.49 504.06C189.95 511.5 204.19 505.52 216.31 502.94L301.4 484.86L481.79 446.51L444.61 530.03C366.84 546.56 289.17 563.74 211.26 579.63C169.84 588.08 125.73 569 105.56 531.16C94.69 510.75 90.83 479.91 85.95 456.96L56.86 320.09L47.4 275.61C41.89 249.7 35.97 226.69 44.98 200.63C54.89 171.95 77.67 148.55 106.68 139.27C119.97 135.02 134.12 132.9 147.76 130L215.93 115.51L474.97 60.45L536.33 47.41C548.85 44.74 561.5 41.25 574.3 40.3C583.38 39.62 592.54 40.22 601.42 42.22C633.03 49.32 660.49 72.84 671.44 103.38C675.85 115.68 677.83 128.91 680.54 141.66ZM544.61 627.54C551.23 644.76 568.12 649.86 583.59 656.74L674.54 697.24C692.18 705.09 707.12 713.47 725.72 701.94C736.41 695.31 740.4 683.95 745.27 673.02L766.49 625.35L855.62 425.16L876.84 377.5C882.9 363.89 888.98 351.45 883.24 336.5C876.63 319.27 859.73 314.17 844.27 307.29L753.31 266.79C735.67 258.94 720.73 250.57 702.13 262.1C691.44 268.72 687.45 280.08 682.59 291.01L661.36 338.68L572.23 538.87L551.01 586.53C544.95 600.14 538.87 612.58 544.61 627.54ZM429.34 566.36C421.14 591.08 419.3 617.46 424.37 643.03L151.16 701.1L120.43 707.63C102.59 711.42 87.83 714.89 73.12 700.79C66.92 694.85 63.29 686.82 62.29 678.34C60.42 662.6 69.66 646.55 84.31 640.39C91.84 637.22 100.51 636.25 108.46 634.56L142.59 627.31L429.34 566.36ZM277.59 333.97L231.58 308.02C223.32 303.36 213.19 299.36 207.2 291.71C196.39 277.91 199.85 256.71 214.76 247.34C230.98 237.14 243.72 245.24 258.21 253.41L316.02 286.01C325.27 291.23 337.02 295.77 344.46 303.49C352.79 312.11 355.13 325.68 350.23 336.58C345.8 346.46 308.11 394.62 298.9 407.03C291.6 416.86 284.56 430.68 273.04 436.06C252.39 445.69 228.7 429.6 229.64 406.97C230.18 393.87 240.82 383.52 248.21 373.56L277.59 333.97ZM497.63 358.08C500.35 370.9 494.33 384.65 482.72 390.98C473.29 396.11 454.1 398.34 443.07 400.68L391.07 411.73C381.61 413.74 371.05 417.57 361.31 416.78C348.13 415.73 337.03 405.61 334.31 392.8C331.59 379.99 337.61 366.23 349.22 359.91C357.8 355.23 369 354.42 378.46 352.41L430.46 341.36C441.49 339.02 459.93 333.24 470.63 334.1C483.81 335.16 494.9 345.27 497.63 358.08ZM840.91 349.25C848.14 368.08 833.52 389.04 813.22 388.51C803.59 388.26 794.31 382.4 785.72 378.58L736.15 356.5C725.48 351.76 715.52 347.76 711.04 336.08C703.8 317.24 718.42 296.28 738.72 296.81C748.35 297.07 757.63 302.92 766.22 306.75L815.79 328.82C826.46 333.56 836.42 337.57 840.91 349.25Z"/></svg>';
  const REFRESH_SVG = '<svg class="icon" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M20 7v5h-5M4 17v-5h5M6.1 7a7 7 0 0 1 11.5-1.7L20 8M4 16l2.4 2.7A7 7 0 0 0 18 17"/></svg>';
  const PLUS_SVG = '<svg class="icon" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M12 5v14M5 12h14"/></svg>';
  const FOLDER_PLUS_SVG = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M3 8V6.5A2.5 2.5 0 0 1 5.5 4H9l2.3 2.5h7.2A2.5 2.5 0 0 1 21 9v8.5a2.5 2.5 0 0 1-2.5 2.5h-13A2.5 2.5 0 0 1 3 17.5V8Z"/><path d="M12 10.5v5M9.5 13h5"/></svg>';
  const SEARCH_SVG = '<svg class="console-search-icon" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><circle cx="11" cy="11" r="6.5"/><path d="m16 16 4.2 4.2"/></svg>';
  const CHEV_DOWN_SVG = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="m6 9 6 6 6-6"/></svg>';
  const MORE_SVG = '<svg viewBox="0 0 24 24" fill="currentColor" aria-hidden="true"><circle cx="5" cy="12" r="1.8"/><circle cx="12" cy="12" r="1.8"/><circle cx="19" cy="12" r="1.8"/></svg>';
  const GRIP_SVG = '<svg viewBox="0 0 10 14" fill="currentColor" aria-hidden="true"><circle cx="3" cy="3" r="1.1"/><circle cx="7" cy="3" r="1.1"/><circle cx="3" cy="7" r="1.1"/><circle cx="7" cy="7" r="1.1"/><circle cx="3" cy="11" r="1.1"/><circle cx="7" cy="11" r="1.1"/></svg>';
  const PIN_SVG = '<svg viewBox="0 0 24 24" width="13" height="13" fill="none" stroke="currentColor" stroke-width="1.9" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="m15 4 5 5-4.5 4.5-.5 4.5-4.5-4.5L5 19M9 9.5 13.5 5"/></svg>';

  const GROUP_COLORS = [
    ['blue', '#3b82f6', '蓝'],
    ['green', '#10b981', '绿'],
    ['amber', '#f59e0b', '琥珀'],
    ['coral', '#ea580c', '橙'],
    ['purple', '#8b5cf6', '紫'],
    ['slate', '#64748b', '灰'],
  ];

  const root = document.documentElement;
  const params = new URLSearchParams(location.search);
  const forcedConsole = params.get('console') === '1';
  const forcedMobile = params.get('mobile') === '1';
  const embeddedNative = params.get('embedded') === '1';
  if (embeddedNative) root.dataset.embedded = '1';

  function shouldUseConsole() {
    return forcedConsole && !forcedMobile;
  }

  function isDesktop() {
    return root.dataset.console === '1';
  }

  // ---- Silent background header wrapper (never pops Codex / Claude windows on PC console)
  if (!window.__arSilentFetchWrapped) {
    window.__arSilentFetchWrapped = true;
    const prevFetch = window.fetch.bind(window);
    window.fetch = function (input, init) {
      if (isDesktop()) {
        try {
          const rawUrl = typeof input === 'string' || input instanceof URL ? String(input) : input?.url || '';
          const u = new URL(rawUrl, location.href);
          const isExplicitOpen = u.pathname === '/api/chat/open' || /^\/api\/agents\/[^/]+\/open$/.test(u.pathname);
          if (u.origin === location.origin && u.pathname.startsWith('/api/') && !isExplicitOpen) {
            const headers = new Headers(init?.headers || (input instanceof Request ? input.headers : undefined) || {});
            if (!headers.has('X-Teleply-Silent')) headers.set('X-Teleply-Silent', '1');
            init = {...(init || {}), headers};
          }
        } catch (e) {}
      }
      return prevFetch(input, init);
    };
  }

  // ==================== Persistent Sidebar Layout State ====================
  function defaultLayout() {
    return {
      version: 1,
      updated_at: 0,
      pinned: [],
      pinned_sort: 'manual',
      pinned_collapsed: false,
      groups: [],
      docked: {},
      project_order: [],
      meta_cache: {},
    };
  }

  let layout = defaultLayout();
  try {
    const cached = JSON.parse(localStorage.getItem(LAYOUT_CACHE_KEY) || 'null');
    if (cached && typeof cached === 'object') layout = {...defaultLayout(), ...cached};
  } catch (e) {}

  let dockCollapsed = new Set();
  try {
    dockCollapsed = new Set(JSON.parse(localStorage.getItem(DOCK_FOLDS_KEY) || '[]'));
  } catch (e) {}

  function saveDockCollapsed() {
    try { localStorage.setItem(DOCK_FOLDS_KEY, JSON.stringify([...dockCollapsed].slice(-300))); } catch (e) {}
  }

  let pendingNewGroupId = ''; // Set when clicking '+' on a custom group so the newly created chat auto-docks into it
  let dragState = null;
  let pendingRenderAfterDrag = false;
  let suppressClickUntil = 0;
  let lastMetaSyncSig = '';

  function cacheLayoutLocally(next) {
    if (!next || typeof next !== 'object') return;
    const createdId = next.created_group_id;
    layout = {
      ...defaultLayout(),
      ...next,
      groups: Array.isArray(next.groups) ? next.groups : [],
      pinned: Array.isArray(next.pinned) ? next.pinned : [],
      docked: next.docked && typeof next.docked === 'object' ? next.docked : {},
      project_order: Array.isArray(next.project_order) ? next.project_order : [],
      meta_cache: next.meta_cache && typeof next.meta_cache === 'object' ? next.meta_cache : {},
    };
    delete layout.created_group_id;
    try { localStorage.setItem(LAYOUT_CACHE_KEY, JSON.stringify(layout)); } catch (e) {}
    return createdId;
  }

  async function fetchLayout() {
    try {
      const remoteLayout = await api('/api/console/layout');
      if (remoteLayout && typeof remoteLayout === 'object') {
        cacheLayoutLocally(remoteLayout);
        if (isDesktop()) {
          renderConvs();
          applyProjectOrderToTree();
          syncActiveHeader();
        }
      }
    } catch (e) {}
  }

  async function mutateLayout(payload, silentToast = '') {
    try {
      const updated = await api('/api/console/layout', payload);
      const createdId = cacheLayoutLocally(updated);
      if (isDesktop()) {
        renderConvs();
        applyProjectOrderToTree();
        syncActiveHeader();
      }
      if (silentToast) toast(silentToast);
      return {ok: true, createdId, layout};
    } catch (e) {
      toast(e.message || '保存布局失败', true);
      return {ok: false};
    }
  }

  function convMetaFor(c) {
    if (!c || !c.app || !c.id) return null;
    return {
      app: c.app,
      id: c.id,
      title: c.title || '新对话',
      ...(c.folder ? {folder: c.folder} : {}),
      ...(c.cwd ? {cwd: c.cwd} : {}),
    };
  }

  function buildLiveConvMap() {
    const map = new Map();
    const visit = item => {
      if (!item || !item.app || !item.id) return;
      map.set(item.app + ':' + item.id, item);
      if (Array.isArray(item.children)) item.children.forEach(visit);
    };
    (convItems || []).forEach(visit);
    return map;
  }

  function resolveConvByKey(key, liveMap) {
    if (liveMap.has(key)) return liveMap.get(key);
    const cached = layout.meta_cache?.[key];
    if (cached && cached.app && cached.id) {
      return {
        app: cached.app,
        id: cached.id,
        title: cached.title || '历史对话',
        folder: cached.folder || '',
        cwd: cached.cwd || '',
        status: 'idle',
        updated: 0,
        preview: '',
      };
    }
    const idx = key.indexOf(':');
    if (idx <= 0) return null;
    return {
      app: key.slice(0, idx),
      id: key.slice(idx + 1),
      title: '历史对话',
      folder: '',
      status: 'idle',
      updated: 0,
      preview: '',
    };
  }

  function groupForConvKey(key) {
    if (!key) return null;
    for (const g of layout.groups || []) {
      if (Array.isArray(g.items) && g.items.includes(key)) return g;
    }
    return null;
  }

  function syncReferencedMetas(liveMap) {
    const referenced = new Set([
      ...(layout.pinned || []),
      ...Object.keys(layout.docked || {}),
      ...Object.values(layout.docked || {}),
    ]);
    for (const g of layout.groups || []) {
      for (const k of g.items || []) referenced.add(k);
    }
    if (!referenced.size) return;
    const metas = {};
    let changed = false;
    for (const k of referenced) {
      const live = liveMap.get(k);
      if (!live) continue;
      const prev = layout.meta_cache?.[k];
      const next = convMetaFor(live);
      if (!prev || prev.title !== next.title || (prev.folder || '') !== (next.folder || '')) {
        metas[k] = next;
        changed = true;
      }
    }
    if (!changed) return;
    const sig = JSON.stringify(metas);
    if (sig === lastMetaSyncSig) return;
    lastMetaSyncSig = sig;
    layout.meta_cache = {...(layout.meta_cache || {}), ...metas};
    api('/api/console/layout', {action: 'sync_meta', metas}).then(cacheLayoutLocally).catch(() => {});
  }

  // ==================== Build DOM Containers ====================
  let mounted = false;
  let sidebarView = 'recent';
  try { sidebarView = localStorage.getItem(SIDEBAR_VIEW_KEY) === 'projects' ? 'projects' : 'recent'; } catch (e) {}

  const sidebar = el('aside');
  sidebar.id = 'consoleSidebar';
  sidebar.setAttribute('aria-label', '对话列表侧边栏');

  const resizer = el('div');
  resizer.id = 'consoleResizer';
  resizer.setAttribute('role', 'separator');
  resizer.setAttribute('aria-orientation', 'vertical');
  resizer.setAttribute('aria-label', '拖动调整侧边栏宽度');

  const main = el('main');
  main.id = 'consoleMain';
  main.setAttribute('aria-label', '对话主窗口');

  const brandMark = el('span', 'console-brand-mark');
  brandMark.innerHTML = BRAND_SVG;
  brandMark.setAttribute('aria-hidden', 'true');

  const headActions = el('div', 'console-head-actions');
  const newGroupHeadBtn = el('button', 'console-head-btn');
  newGroupHeadBtn.id = 'consoleNewGroupBtn';
  newGroupHeadBtn.type = 'button';
  newGroupHeadBtn.innerHTML = FOLDER_PLUS_SVG;
  newGroupHeadBtn.title = '新建自定义分组';
  newGroupHeadBtn.setAttribute('aria-label', '新建自定义分组');
  newGroupHeadBtn.onclick = () => openGroupDialog(null);

  const viewBar = el('div', 'console-view-bar');
  const viewSwitch = el('div', 'console-view-switch');
  viewSwitch.setAttribute('role', 'radiogroup');
  viewSwitch.setAttribute('aria-label', '侧栏视图');
  const btnRecent = el('button', '', '最近对话');
  const btnProjects = el('button', '', '按项目');
  btnRecent.type = btnProjects.type = 'button';
  btnRecent.setAttribute('role', 'radio');
  btnProjects.setAttribute('role', 'radio');
  viewSwitch.append(btnRecent, btnProjects);
  viewBar.append(viewSwitch);

  const filterStack = el('div', 'console-filter-stack');
  const searchRow = el('div', 'console-search-row');
  const searchWrap = el('div', 'console-search-wrap');
  const searchKbd = el('span', 'console-search-kbd', 'Ctrl K');
  searchWrap.insertAdjacentHTML('afterbegin', SEARCH_SVG);
  searchRow.append(searchWrap);
  filterStack.append(searchRow);

  const sideScroll = el('div', 'console-side-scroll');
  const projectHost = el('div', 'console-project-host');
  projectHost.hidden = true;

  const sideFoot = el('div', 'console-side-foot');
  const footActions = el('div', 'console-foot-actions');
  const refreshBtn = el('button', 'icon-btn');
  refreshBtn.type = 'button';
  refreshBtn.setAttribute('aria-label', '刷新对话列表');
  refreshBtn.title = '刷新对话列表';
  refreshBtn.innerHTML = REFRESH_SVG;
  refreshBtn.onclick = () => {
    window.readingUI ? readingUI.loadList(false, true) : loadConvs();
    window.sidebarUI?.load?.(true);
    fetchLayout();
    toast('已刷新列表');
  };
  const consoleSettingsBtn = el('button', 'icon-btn');
  consoleSettingsBtn.type = 'button';
  consoleSettingsBtn.setAttribute('aria-label', '设置');
  consoleSettingsBtn.title = '设置';
  consoleSettingsBtn.innerHTML = icon('settings');
  consoleSettingsBtn.onclick = () => openSheet('settingsSheet');
  footActions.append(refreshBtn, consoleSettingsBtn);

  // Target group badge inside #newSheet .sh-head
  const newGroupTargetBadge = el('span', 'console-new-group-target');
  newGroupTargetBadge.hidden = true;

  function syncNewGroupTargetBadge() {
    const grp = pendingNewGroupId ? (layout.groups || []).find(g => g.id === pendingNewGroupId) : null;
    if (!grp) {
      pendingNewGroupId = '';
      newGroupTargetBadge.hidden = true;
      newGroupTargetBadge.replaceChildren();
      return;
    }
    newGroupTargetBadge.hidden = false;
    const clearBtn = el('button', '', '×');
    clearBtn.type = 'button';
    clearBtn.title = '取消自动归组';
    clearBtn.setAttribute('aria-label', '取消自动归组');
    clearBtn.onclick = () => {
      pendingNewGroupId = '';
      syncNewGroupTargetBadge();
    };
    newGroupTargetBadge.replaceChildren(
      el('span', '', '归入「' + grp.name + '」'),
      clearBtn
    );
  }

  // ---- Active conversation header enhancements: Agent Switcher Pill & Quick Toolbar
  const agentPill = el('button', 'cv-agent-pill');
  agentPill.id = 'cvAgentSwitch';
  agentPill.type = 'button';
  agentPill.title = '在此目录新建对话';
  agentPill.setAttribute('aria-label', '切换助手');

  const agentMenu = el('div', 'sheet popover');
  agentMenu.id = 'agentSwitchMenu';
  agentMenu.setAttribute('aria-label', '切换助手');
  const agentMenuBox = el('div', 'box tp-menu');
  agentMenu.append(agentMenuBox);
  document.body.append(agentMenu);

  const rowMenu = el('div', 'sheet popover');
  rowMenu.id = 'consoleRowMenu';
  rowMenu.setAttribute('aria-label', '对话规整与挂靠菜单');
  const rowMenuBox = el('div', 'box tp-menu');
  rowMenu.append(rowMenuBox);
  document.body.append(rowMenu);

  const groupMenu = el('div', 'sheet popover');
  groupMenu.id = 'consoleGroupMenu';
  groupMenu.setAttribute('aria-label', '分组管理菜单');
  const groupMenuBox = el('div', 'box tp-menu');
  groupMenu.append(groupMenuBox);
  document.body.append(groupMenu);

  const branchesMenu = el('div', 'sheet popover');
  branchesMenu.id = 'consoleBranchesPopover';
  branchesMenu.setAttribute('aria-label', '侧边与分叉支线');
  const branchesMenuBox = el('div', 'box tp-menu console-branches-popover-box');
  branchesMenu.append(branchesMenuBox);
  document.body.append(branchesMenu);

  const cvTools = el('div', 'tp-toolbar cv-console-tools');
  const SIDECHAT_SVG = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.9" stroke-linecap="round" stroke-linejoin="round"><rect x="3" y="4" width="18" height="16" rx="3"/><path d="M14 4v16"/><path d="M7 9h4M7 13h3"/></svg>';
  const FOLDER_DOC_SVG = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.9" stroke-linecap="round" stroke-linejoin="round"><path d="M3 7a2 2 0 0 1 2-2h4l2 2h8a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2z"/></svg>';
  const FORK_BRANCH_SVG = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.9" stroke-linecap="round" stroke-linejoin="round"><circle cx="6" cy="6" r="2.5"/><circle cx="18" cy="7" r="2.5"/><circle cx="6" cy="18" r="2.5"/><path d="M6 8.5v7M18 9.5c0 4.5-12 2.5-12 6"/></svg>';

  const branchesTopBtn = el('button', 'cv-branches-pill');
  branchesTopBtn.id = 'cvBranchesPill';
  branchesTopBtn.type = 'button';
  branchesTopBtn.hidden = true;
  branchesTopBtn.title = '查看这条对话关联的侧边提问、上下文分叉与子任务';
  branchesTopBtn.setAttribute('aria-label', '查看侧边与分叉支线');

  const sideChatTopBtn = el('button', 'cv-sidechat-btn');
  sideChatTopBtn.id = 'cvOpenSideChat';
  sideChatTopBtn.type = 'button';
  sideChatTopBtn.innerHTML = SIDECHAT_SVG + '<span>侧边对话</span>';
  sideChatTopBtn.title = '在右侧并排开启原生或跨助手侧边对话 (Alt+S)';
  sideChatTopBtn.setAttribute('aria-label', '打开侧边对话');
  sideChatTopBtn.onclick = () => {
    const sel = (window.getSelection?.()?.toString() || '').trim();
    openSideChatTab({parentConv: cur ? {...cur} : null, quoteText: sel});
  };

  const previewDirTopBtn = el('button', 'tp-icon-button');
  previewDirTopBtn.id = 'cvPreviewProjectDir';
  previewDirTopBtn.type = 'button';
  previewDirTopBtn.innerHTML = FOLDER_DOC_SVG;
  previewDirTopBtn.title = '在右侧预览当前项目目录与文件 (Alt+P)';
  previewDirTopBtn.setAttribute('aria-label', '在右侧预览项目目录');
  previewDirTopBtn.onclick = () => {
    const folder = currentFolderForNew();
    if (!folder) {
      toast('当前对话没有关联本地工作目录', true);
      return;
    }
    openPreviewTab({
      target: cur ? {...cur} : null,
      href: folder,
      cwd: folder,
      title: folder.split(/[\\/]/).filter(Boolean).pop() || folder,
    });
  };

  const sameDirNewBtn = el('button', 'tp-icon-button');
  sameDirNewBtn.type = 'button';
  sameDirNewBtn.innerHTML = PLUS_SVG;
  sameDirNewBtn.title = '在当前目录新建对话 (Alt+N)';
  sameDirNewBtn.setAttribute('aria-label', '在当前目录新建对话');
  sameDirNewBtn.onclick = () => {
    const g = cur ? groupForConvKey(cur.app + ':' + cur.id) : null;
    openSameDirNew(cur?.app, false, g?.id || '');
  };

  function currentFolderForNew() {
    if (!cur) return '';
    const candidate = cur.cwd || ($('convFolder')?.textContent || '').trim();
    if (candidate && candidate !== '没有工作目录信息' && /[\\/]/.test(candidate)) return candidate;
    return cur.cwd || '';
  }

  function toggleSidebar() {
    if (root.dataset.sidebarCollapsed === '1') delete root.dataset.sidebarCollapsed;
    else root.dataset.sidebarCollapsed = '1';
    window.consoleGlass?.sync();
  }

  // Remember only conversations visited in this window. Never infer a project
  // from just a display name: unrelated folders often have the same basename.
  const visited = new Map();
  function projectKey(c) {
    return String(c?.cwd || '').replaceAll('/', '\\').replace(/\\+$/, '').toLowerCase();
  }
  function switchAgent(app) {
    if (root.dataset.consoleStage === 'new') return window.newChatUI?.selectApp(app);
    if (!cur || app === cur.app) return;
    const dir = projectKey(cur);
    const recent = (convItems || []).filter(c => c.app === app && !c.group && !c.kind)
      .sort((a,b) => Number(b.updated || 0) - Number(a.updated || 0));
    const target = dir && (visited.get(app + ':' + dir) || recent.find(c => projectKey(c) === dir));
    if (target) return openConv(target);

    // No match in the loaded conversations: new chats are always explicit.
    const trigger = document.activeElement?.closest?.('button') || agentPill;
    agentMenuBox.replaceChildren();
    if (Agents.can(app, 'new')) {
      const add = el('button', 'agent-switch-item', '用 ' + Agents.name(app) + (dir ? ' 在此目录新建' : ' 新建对话'));
      add.onclick = () => {
        closeSheet(agentMenu.id);
        openSameDirNew(app, false, groupForConvKey(cur.app + ':' + cur.id)?.id || '', '', false);
      };
      agentMenuBox.append(add);
    }
    for (const c of recent.slice(0, 6)) {
      const btn = el('button', 'agent-switch-item');
      const label = el('span', 'agent-switch-text');
      label.append(el('strong', '', c.title || '未命名对话'), el('small', '', c.cwd || c.folder || Agents.name(app)));
      btn.append(label);
      btn.onclick = () => { closeSheet(agentMenu.id); openConv(c); };
      agentMenuBox.append(btn);
    }
    if (!agentMenuBox.childElementCount) return toast('没有可切换的对话');
    openSheet(agentMenu.id, trigger);
  }

  function mountGlass() {
    if (root.dataset.consoleSkin !== 'glass') return;
    try {
      if (!window.consoleGlass?.mount) throw Error('玻璃界面模块未加载');
      window.consoleGlass.mount({switchAgent, toggleSidebar});
    } catch (error) {
      root.dataset.consoleSkin = 'classic';
      console.warn('已使用经典界面', error);
    }
  }

  function stopMono() {
    window.consoleMonoMenus?.destroy?.();
    window.consoleMonoShell?.destroy?.();
  }

  function startMono() {
    if (root.dataset.consoleDesign !== 'mono') return;
    if (root.dataset.consoleSkin !== 'glass') { root.dataset.consoleDesign = 'classic'; return; }
    window.consoleMonoShell?.mount?.({switchAgent, toggleSidebar, applySidebarView});
    window.consoleMonoMenus?.mount?.();
  }

  function desktopAppearance() {
    const row = el('label', 'console-preference');
    const select = el('select');
    select.name = 'consoleDesign';
    select.setAttribute('aria-label', '桌面外观');
    for (const [value,label] of [['mono','黑白'], ['glass','液态玻璃'], ['classic','经典']]) {
      const option = el('option','',label);
      option.value = value;
      select.append(option);
    }
    select.value = root.dataset.consoleDesign;
    select.onchange = () => {
      const design = select.value;
      if (design === root.dataset.consoleDesign) return;
      stopMono();
      window.consoleGlass?.destroy();
      root.dataset.consoleDesign = design;
      root.dataset.consoleSkin = design === 'classic' ? 'classic' : 'glass';
      if (design === 'classic') delete root.dataset.sidebarCollapsed;
      applySavedWidth();
      mountGlass();
      startMono();
      if (cur?.app === 'codex') window.codexUI?.paintComposer?.();
      select.value = root.dataset.consoleDesign;
      try { localStorage.setItem('teleply.console.skin', select.value); } catch {}
      renderDesktopConvs();
      syncActiveHeader();
      fitOverlays();
    };
    row.append(el('span','','界面风格'),select);
    return row;
  }

  function desktopSetting(label, name, key, on, off, change) {
    const row = el('label', 'console-preference');
    const input = el('input');
    input.type = 'checkbox';
    input.name = name;
    input.checked = root.dataset[name] === on;
    input.onchange = () => {
      const value = input.checked ? on : off;
      root.dataset[name] = value;
      try { localStorage.setItem('teleply.console.' + key, value); } catch {}
      change?.(input.checked);
      input.checked = root.dataset[name] === on;
    };
    row.append(el('span','',label), input);
    return row;
  }

  function addDesktopSettings() {
    if (!$('settingsBody') || $('consolePreferences')) return;
    const group = el('div', 'console-preferences');
    group.id = 'consolePreferences';
    group.append(desktopAppearance(), desktopSetting('减少动效', 'glassQuality', 'quality', 'lite', 'full'));
    const summary = desktopSetting('显示对话摘要', 'consoleSummary', 'summary', '1', '0', () => renderDesktopConvs());
    if (window.consoleSettings) {
      window.consoleSettings.section('appearance').append(group);
      window.consoleSettings.section('chat').prepend(summary);
    } else {
      group.append(summary);
      $('settingsBody').prepend(group);
    }
  }

  const rowPreviews = new WeakMap();
  const previewTip = el('div', 'console-row-preview');
  previewTip.id = 'consoleRowPreview';
  previewTip.hidden = true;
  previewTip.setAttribute('role', 'tooltip');
  document.body.append(previewTip);
  let previewTimer, previewRow;
  function hideRowPreview() {
    clearTimeout(previewTimer);
    previewRow?.removeAttribute('aria-describedby');
    previewRow = null;
    previewTip.hidden = true;
  }
  function scheduleRowPreview(event) {
    const row = event.target.closest?.('.console-conv-row');
    if (row && row === previewRow && !event.target.closest('button')) return;
    hideRowPreview();
    const c = rowPreviews.get(row);
    if (!c || event.target.closest('button') || event.buttons || event.pointerType === 'touch' ||
        root.dataset.consoleSummary === '1' || root.dataset.consoleSkin !== 'glass') return;
    previewRow = row;
    previewTimer = setTimeout(() => {
      if (!row.isConnected || !row.offsetWidth || dragState || overlays.length || document.hidden) return;
      previewTip.replaceChildren(el('b', '', c.title || '未命名对话'),
        el('small', '', [Agents.name(c.app), c.folder, c.updated && ago(c.updated)].filter(Boolean).join(' · ')));
      if (c.preview) previewTip.append(el('div', '', c.preview.slice(0, 320)));
      previewTip.hidden = false;
      row.setAttribute('aria-describedby', previewTip.id);
      const r = row.getBoundingClientRect();
      const w = previewTip.offsetWidth, h = previewTip.offsetHeight;
      previewTip.style.left = Math.max(8, Math.min(r.right + 10, innerWidth - w - 8)) + 'px';
      previewTip.style.top = Math.max(8, Math.min(r.top, innerHeight - h - 8)) + 'px';
    }, 450);
  }
  sideScroll.addEventListener('pointerover', scheduleRowPreview);
  sideScroll.addEventListener('focusin', scheduleRowPreview);
  for (const type of ['pointerleave','pointerdown','focusout','contextmenu']) sideScroll.addEventListener(type, hideRowPreview);
  sideScroll.addEventListener('scroll', hideRowPreview, true);
  window.addEventListener('blur', hideRowPreview);
  window.addEventListener('resize', hideRowPreview);

  function openSameDirNew(targetApp, withRef = false, targetGroupId = '', overrideFolder = '', carryText = true) {
    const app = targetApp || cur?.app || Agents.ids()[0];
    const folder = overrideFolder || currentFolderForNew();
    const unsent = ($('cvText')?.value || '').trim();
    pendingNewGroupId = targetGroupId || '';
    syncNewGroupTargetBadge();
    const payload = {
      app,
      ...(folder ? {folder, name: (!overrideFolder && cur?.folder) || folder.split(/[\\/]/).pop()} : {}),
      ...(unsent && carryText && !overrideFolder ? {text: $('cvText').value} : {}),
      ...(withRef && cur ? {
        reference: {
          kind: 'chat',
          app: cur.app,
          id: cur.id,
          title: cur.title || '当前对话',
          folder: cur.folder || '',
        },
      } : {}),
    };
    window.openNewSheet?.(payload);
  }

  function openAgentSwitchPopover() {
    if (!cur) return;
    agentMenuBox.replaceChildren();
    const candidates = Agents.list().filter(a => Agents.can(a.id, 'new'));
    const dirLabel = cur.folder || (currentFolderForNew().split(/[\\/]/).pop()) || '当前目录';
    const curGrp = groupForConvKey(cur.app + ':' + cur.id);

    for (const a of candidates) {
      const isCurrent = a.id === cur.app;
      const row = el('button', 'agent-switch-item');
      row.type = 'button';
      row.insertAdjacentHTML('afterbegin', Agents.icon(a.id));
      const textWrap = el('span', 'agent-switch-text');
      textWrap.append(
        el('strong', '', '用 ' + Agents.name(a.id) + ' 新建对话'),
        el('small', '', '在「' + dirLabel + '」开启新对话' + (curGrp ? ' · 自动归入「' + curGrp.name + '」' : '') + (($('cvText')?.value || '').trim() ? '（保留草稿）' : ''))
      );
      row.append(textWrap);
      if (isCurrent) row.append(el('span', 'hint', '当前来源'));
      row.onclick = () => {
        closeSheet(agentMenu.id);
        openSameDirNew(a.id, false, curGrp?.id || '');
      };
      agentMenuBox.append(row);
    }

    const others = candidates.filter(a => a.id !== cur.app);
    if (others.length) {
      agentMenuBox.append(el('div', 'agent-switch-divider'));
      for (const a of others) {
        const row = el('button', 'agent-switch-item');
        row.type = 'button';
        row.insertAdjacentHTML('afterbegin', Agents.icon(a.id));
        const textWrap = el('span', 'agent-switch-text');
        textWrap.append(
          el('strong', '', '引用当前对话切到 ' + Agents.name(a.id)),
          el('small', '', '自动带上 @' + (cur.title || '当前对话').slice(0, 22))
        );
        row.append(textWrap);
        row.onclick = () => {
          closeSheet(agentMenu.id);
          openSameDirNew(a.id, true, curGrp?.id || '');
        };
        agentMenuBox.append(row);
      }
    }
    openSheet(agentMenu.id, agentPill);
  }

  agentPill.onclick = openAgentSwitchPopover;

  // Clean #cvMeta on desktop so it doesn't repeat the agent name already shown in #cvAgentSwitch
  function syncActiveMetaLine() {
    if (!isDesktop() || !cur) return;
    const metaNode = $('cvMeta');
    if (!metaNode) return;
    const bits = [];
    const grp = groupForConvKey(cur.app + ':' + cur.id);
    if (grp) bits.push('分组：' + grp.name);
    const parentKey = layout.docked?.[cur.app + ':' + cur.id];
    if (parentKey) {
      const pMeta = layout.meta_cache?.[parentKey];
      if (pMeta?.title) bits.push('挂靠于「' + pMeta.title.slice(0, 16) + '」');
    }
    if (cur.folder) bits.push(cur.folder);
    // The transcript can still say running after the control stream has published a question.
    const pending = $('cvOpts')?.querySelector('.gc-wrap') &&
      window.genericAgentUI?.lastControl?.(cur)?.questions?.find?.(card => card?.status === 'pending');
    if (pending) bits.push(pending.kind === 'approval' ? '等待批准' : '等待回答');
    else if (cur.status === 'waiting') bits.push('等待你处理');
    else if (cur.status === 'running') bits.push('● 运行中');
    else if (cur.status === 'unknown') bits.push('状态不明');
    const nextText = bits.join(' · ') || Agents.name(cur.app);
    if (metaNode.textContent !== nextText) metaNode.textContent = nextText;
  }

  const CHILD_KIND_META = {
    side_chat: {tag: '侧边', cls: 'kind-side', group: 'side'},
    fork: {tag: '分叉', cls: 'kind-fork', group: 'fork'},
    delegated: {tag: '跨助手', cls: 'kind-delegated', group: 'sub'},
    side_session: {tag: '子会话', cls: 'kind-sub', group: 'sub'},
    subagent: {tag: '子任务', cls: 'kind-sub', group: 'sub'},
    manual: {tag: '挂靠', cls: 'kind-dock', group: 'side'},
  };

  function collectBranchesForConv(targetConv, liveMap = null, dockedChildrenMap = null) {
    if (!targetConv || !targetConv.app || !targetConv.id) return [];
    const map = liveMap || buildLiveConvMap();
    const key = targetConv.app + ':' + targetConv.id;
    const liveRow = map.get(key);
    const out = [];
    const seen = new Set([key]);
    const pushChild = (item, fallbackKind = '') => {
      if (!item || !item.id) return;
      const app = item.app || targetConv.app;
      const ck = app + ':' + item.id;
      if (seen.has(ck)) return;
      seen.add(ck);
      const liveHit = map.get(ck);
      out.push({
        ...(liveHit || {}),
        ...item,
        app,
        kind: item.kind || liveHit?.kind || fallbackKind || 'side_chat',
        manualDocked: fallbackKind === 'manual' && !item.kind && !liveHit?.kind,
      });
    };

    if (Array.isArray(targetConv.branches)) {
      targetConv.branches.forEach(b => pushChild(b, b.kind || 'side_chat'));
    }
    if (Array.isArray(liveRow?.children)) {
      liveRow.children.forEach(ch => pushChild(ch, ch.kind || 'subagent'));
    }
    if (Array.isArray(targetConv.children)) {
      targetConv.children.forEach(ch => pushChild(ch, ch.kind || 'subagent'));
    }
    for (const extraCh of (convMoreKids.get(key) || [])) {
      pushChild(extraCh, extraCh.kind || 'subagent');
    }

    const manualKeys = dockedChildrenMap
      ? (dockedChildrenMap.get(key) || [])
      : Object.entries(layout.docked || {}).filter(([, pk]) => pk === key).map(([ck]) => ck);
    for (const mk of manualKeys) {
      const resolved = resolveConvByKey(mk, map);
      if (resolved) pushChild(resolved, 'manual');
    }
    return out;
  }

  function syncBranchesTopPill() {
    if (!isDesktop() || !cur) {
      branchesTopBtn.hidden = true;
      return;
    }
    const items = collectBranchesForConv(cur);
    const total = Math.max(items.length, Number(cur.branch_count) || 0, Number(buildLiveConvMap().get(cur.app + ':' + cur.id)?.child_count) || 0);
    if (!total) {
      branchesTopBtn.hidden = true;
      return;
    }
    const hasRunning = items.some(b => b.status === 'running' || b.status === 'waiting');
    const allSub = items.length > 0 && items.every(b => b.kind === 'subagent' || b.kind === 'delegated' || b.kind === 'side_session');
    const noun = allSub ? '子任务' : '支线';
    branchesTopBtn.hidden = false;
    branchesTopBtn.innerHTML =
      FORK_BRANCH_SVG +
      '<span>' + noun + ' · ' + total + '</span>' +
      (hasRunning ? '<span class="cv-branch-live-dot"></span>' : '') +
      '<span class="cv-agent-caret" aria-hidden="true"><svg viewBox="0 0 12 12" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round"><path d="M2.5 4.25 6 7.75l3.5-3.5"/></svg></span>';
  }

  function openConsoleBranchesPopover(anchorEl = branchesTopBtn) {
    if (!cur) return;
    branchesMenuBox.replaceChildren();
    const items = collectBranchesForConv(cur);

    const groups = [
      ['side', '侧边对话与并排挂靠', items.filter(b => (CHILD_KIND_META[b.kind]?.group || 'side') === 'side')],
      ['fork', '上下文分叉', items.filter(b => CHILD_KIND_META[b.kind]?.group === 'fork')],
      ['sub', '关联子任务', items.filter(b => CHILD_KIND_META[b.kind]?.group === 'sub')],
    ].filter(([, , list]) => list.length > 0);

    if (!groups.length) {
      branchesMenuBox.append(el('div', 'console-branches-empty', '这条对话还没有侧边提问或分叉'));
    } else {
      for (const [gid, heading, list] of groups) {
        const sec = el('div', 'console-branch-group');
        sec.append(el('div', 'console-menu-head', heading + '（' + list.length + '）'));
        for (const b of list) {
          const meta = CHILD_KIND_META[b.kind] || CHILD_KIND_META.side_chat;
          const row = el('div', 'console-branch-pop-row');

          const mainBtn = el('button', 'console-branch-pop-main');
          mainBtn.type = 'button';
          mainBtn.insertAdjacentHTML('afterbegin', Agents.icon(b.app || cur.app));
          const tag = el('span', 'console-child-tag ' + meta.cls, meta.tag);
          const titleWrap = el('span', 'console-branch-pop-text');
          titleWrap.append(el('strong', '', b.title || '未命名支线'));
          const statusBits = [];
          if (b.status === 'running') statusBits.push('● 运行中');
          else if (b.status === 'waiting') statusBits.push('等待处理');
          if (b.updated) statusBits.push(ago(b.updated));
          if (statusBits.length) titleWrap.append(el('small', '', statusBits.join(' · ')));
          mainBtn.append(tag, titleWrap);

          const preferSidePane = gid === 'side';
          mainBtn.title = preferSidePane ? '在右侧副窗格并排打开' : '在主窗口打开';
          mainBtn.onclick = () => {
            closeSheet(branchesMenu.id);
            if (preferSidePane) {
              openSideChatTab({parentConv: {...cur}, sideConv: {...b, app: b.app || cur.app}});
            } else {
              openChild({...b, app: b.app || cur.app}, cur);
            }
          };

          const altBtn = el('button', 'console-branch-pop-alt', preferSidePane ? '主窗' : '侧栏');
          altBtn.type = 'button';
          altBtn.title = preferSidePane ? '切换到主对话窗口查看' : '在右侧副窗格并排打开';
          altBtn.onclick = ev => {
            ev.stopPropagation();
            closeSheet(branchesMenu.id);
            if (preferSidePane) {
              openConv({...b, app: b.app || cur.app, parent: b.parent || cur.id, parent_title: cur.title});
            } else {
              openSideChatTab({parentConv: {...cur}, sideConv: {...b, app: b.app || cur.app}});
            }
          };

          row.append(mainBtn, altBtn);
          sec.append(row);
        }
        branchesMenuBox.append(sec);
      }
    }

    const foot = el('div', 'console-branches-foot');
    const newSideAction = el('button', 'console-branch-foot-btn', '+ 新建侧边提问');
    newSideAction.type = 'button';
    newSideAction.onclick = () => {
      closeSheet(branchesMenu.id);
      openSideChatTab({parentConv: {...cur}, forceNew: true});
    };
    foot.append(newSideAction);

    if (typeof window.canForkNow === 'function' && window.canForkNow(cur)) {
      const newForkAction = el('button', 'console-branch-foot-btn is-fork', '⑂ 从当前进度分叉…');
      newForkAction.type = 'button';
      newForkAction.onclick = () => {
        closeSheet(branchesMenu.id);
        if (['claude', 'codex'].includes(cur.app)) {
          openSideChatTab({parentConv: {...cur}, forceNew: true, initialMode: 'fork'});
        } else {
          window.openForkSheet?.();
        }
      };
      foot.append(newForkAction);
    }
    branchesMenuBox.append(foot);

    openSheet(branchesMenu.id, anchorEl && !anchorEl.hidden ? anchorEl : sideChatTopBtn);
  }

  branchesTopBtn.onclick = () => openConsoleBranchesPopover(branchesTopBtn);

  const baseOpenBranchesSheet = window.openBranchesSheet;
  window.openBranchesSheet = function () {
    if (isDesktop()) {
      openConsoleBranchesPopover(!branchesTopBtn.hidden ? branchesTopBtn : sideChatTopBtn);
      return;
    }
    return baseOpenBranchesSheet?.apply(this, arguments);
  };

  function syncActiveHeader() {
    root.dataset.hasCur = cur ? '1' : '0';
    if ($('convOpenBtn') && isDesktop()) $('convOpenBtn').hidden = true;
    if (!cur) {
      branchesTopBtn.hidden = true;
      return;
    }
    agentPill.innerHTML = Agents.icon(cur.app) + '<span>' + esc(Agents.name(cur.app)) + '</span><span class="cv-agent-caret">' + icon('chevronDown') + '</span>';
    syncBranchesTopPill();
    syncActiveMetaLine();
    window.consoleGlass?.sync();
    if (root.dataset.consoleDesign === 'mono') window.consoleMonoShell?.sync?.();
    window.consoleWall?.sync();
  }

  const cvMetaNode = $('cvMeta');
  let rewritingMeta = false;
  if (cvMetaNode) {
    new MutationObserver(() => {
      if (!isDesktop() || !cur || rewritingMeta) return;
      rewritingMeta = true;
      try { syncActiveMetaLine(); } finally { rewritingMeta = false; }
    }).observe(cvMetaNode, {childList: true, characterData: true, subtree: true});
  }

  // The computer selector already displays the device name.
  const statusNode = $('serviceStatus');
  let rewritingStatus = false;
  function formatDesktopServiceStatus() {
    if (!isDesktop() || !statusNode || rewritingStatus) return;
    const name = window.MACHINE?.name;
    if (!name) return;
    const firstText = [...statusNode.childNodes].find(n => n.nodeType === Node.TEXT_NODE);
    if (firstText && firstText.nodeValue === '已连接' + name) {
      rewritingStatus = true;
      firstText.nodeValue = '本机服务在线';
      rewritingStatus = false;
    }
  }
  if (statusNode) {
    new MutationObserver(formatDesktopServiceStatus).observe(statusNode, {childList: true, characterData: true, subtree: true});
  }

  function syncActiveRowHighlight() {
    const activeKey = cur && root.dataset.consoleStage !== 'new' ? (cur.app + ':' + cur.id) : '';
    document.querySelectorAll('#convList .conv.is-current, .nav-tree .tree-row.is-current').forEach(n => {
      n.classList.remove('is-current');
      n.removeAttribute('aria-current');
    });
    if (!activeKey) return;
    document.querySelectorAll(`#convList .conv[data-key="${CSS.escape(activeKey)}"]`).forEach(n => {
      n.classList.add('is-current');
      n.setAttribute('aria-current', 'page');
    });
    document.querySelectorAll(`.nav-tree .tree-row[data-id="${CSS.escape(activeKey)}"]`).forEach(n => {
      n.classList.add('is-current');
      n.setAttribute('aria-current', 'page');
    });
  }

  // ==================== Group Create/Edit & Hierarchical Dock Dialogs ====================
  let groupDialog = null;
  function ensureGroupDialog() {
    if (groupDialog) return groupDialog;
    const d = el('dialog', 'console-dialog');
    d.id = 'consoleGroupDialog';
    d.setAttribute('aria-label', '自定义分组设置');
    d.addEventListener('click', e => { if (e.target === d) d.close(); });
    document.body.append(d);
    groupDialog = d;
    return d;
  }

  function openGroupDialog(existingGroup = null, initialConv = null) {
    const d = ensureGroupDialog();
    d.replaceChildren();
    let pickedColor = existingGroup?.color || 'blue';

    const head = el('div', 'console-dialog-head');
    head.append(el('b', '', existingGroup ? '编辑分组' : '新建自定义分组'));
    const closeBtn = el('button', 'console-mini-btn');
    closeBtn.type = 'button';
    closeBtn.innerHTML = icon('close');
    closeBtn.setAttribute('aria-label', '关闭');
    closeBtn.onclick = () => d.close();
    head.append(closeBtn);

    const body = el('div', 'console-dialog-body');

    const nameField = el('div');
    nameField.append(el('label', 'console-field-label', '分组名称'));
    const nameInput = el('input', 'console-dialog-input');
    nameInput.id = 'consoleGroupNameInput';
    nameInput.type = 'text';
    nameInput.maxLength = 60;
    nameInput.placeholder = '例如：遥应中控台开发、医疗翻译核查';
    nameInput.value = existingGroup?.name || (initialConv?.folder || '');
    nameField.append(nameInput);

    const colorField = el('div');
    colorField.append(el('span', 'console-field-label', '标识颜色'));
    const colorRow = el('div', 'console-color-picks');
    const syncColorBtns = () => {
      colorRow.querySelectorAll('button').forEach(b => b.setAttribute('aria-checked', String(b.dataset.color === pickedColor)));
    };
    for (const [cid, hex, cname] of GROUP_COLORS) {
      const cb = el('button', 'console-color-btn');
      cb.type = 'button';
      cb.dataset.color = cid;
      cb.title = cname;
      cb.setAttribute('role', 'radio');
      cb.setAttribute('aria-label', cname);
      const swatch = el('span');
      swatch.style.background = hex;
      cb.append(swatch);
      cb.onclick = () => { pickedColor = cid; syncColorBtns(); };
      colorRow.append(cb);
    }
    syncColorBtns();
    colorField.append(colorRow);

    const folderField = el('div');
    folderField.append(el('label', 'console-field-label', '默认项目目录（可选，点分组 + 时自动填入）'));
    const folderInput = el('input', 'console-dialog-input');
    folderInput.id = 'consoleGroupFolderInput';
    folderInput.type = 'text';
    folderInput.placeholder = '例如：D:\\Projects\\my-app';
    folderInput.value = existingGroup?.folder || initialConv?.cwd || currentFolderForNew() || '';
    folderField.append(folderInput);

    body.append(nameField, colorField, folderField);

    const foot = el('div', 'console-dialog-foot');
    const cancelBtn = el('button', 'tp-button', '取消');
    cancelBtn.type = 'button';
    cancelBtn.onclick = () => d.close();
    const saveBtn = el('button', 'tp-button primary', existingGroup ? '保存' : '创建分组');
    saveBtn.id = 'consoleGroupSaveBtn';
    saveBtn.type = 'button';

    const submit = async () => {
      const name = nameInput.value.trim();
      if (!name) { toast('请输入分组名称', true); nameInput.focus(); return; }
      saveBtn.disabled = true;
      const folder = folderInput.value.trim();
      let res;
      if (existingGroup) {
        res = await mutateLayout({
          action: 'rename_group',
          group_id: existingGroup.id,
          name,
          color: pickedColor,
          folder,
        }, '分组已更新');
      } else {
        const initKey = initialConv ? (initialConv.app + ':' + initialConv.id) : '';
        res = await mutateLayout({
          action: 'create_group',
          name,
          color: pickedColor,
          folder,
          ...(initKey ? {items: [initKey], metas: {[initKey]: convMetaFor(initialConv)}} : {}),
        }, initKey ? '已创建分组并挂靠对话' : '已创建分组「' + name + '」');
      }
      saveBtn.disabled = false;
      if (res.ok) d.close();
    };

    saveBtn.onclick = submit;
    nameInput.addEventListener('keydown', e => {
      if (e.key === 'Enter' && !e.isComposing) { e.preventDefault(); submit(); }
    });
    folderInput.addEventListener('keydown', e => {
      if (e.key === 'Enter' && !e.isComposing) { e.preventDefault(); submit(); }
    });

    foot.append(cancelBtn, saveBtn);
    d.append(head, body, foot);
    if (!d.open) d.showModal();
    requestAnimationFrame(() => { nameInput.focus(); nameInput.select(); });
  }

  let dockDialog = null;
  function openDockParentDialog(childConv) {
    if (!dockDialog) {
      dockDialog = el('dialog', 'console-dialog');
      dockDialog.id = 'consoleDockDialog';
      dockDialog.setAttribute('aria-label', '选择要挂靠的主对话');
      dockDialog.addEventListener('click', e => { if (e.target === dockDialog) dockDialog.close(); });
      document.body.append(dockDialog);
    }
    const d = dockDialog;
    d.replaceChildren();
    const childKey = childConv.app + ':' + childConv.id;

    const head = el('div', 'console-dialog-head');
    head.append(el('b', '', '挂靠为子对话'));
    const closeBtn = el('button', 'console-mini-btn');
    closeBtn.type = 'button';
    closeBtn.innerHTML = icon('close');
    closeBtn.onclick = () => d.close();
    head.append(closeBtn);

    const body = el('div', 'console-dialog-body');
    const filterInput = el('input', 'console-dialog-input');
    filterInput.type = 'search';
    filterInput.placeholder = '搜索目标主对话标题…';
    const listBox = el('div', 'console-parent-list');

    const liveMap = buildLiveConvMap();
    const candidates = [];
    const seen = new Set([childKey]);
    // Exclude descendants of childKey to prevent cycles
    const isDescendant = k => {
      let curP = layout.docked?.[k];
      let guard = 0;
      while (curP && guard++ < 8) {
        if (curP === childKey) return true;
        curP = layout.docked?.[curP];
      }
      return false;
    };
    for (const [k, item] of liveMap.entries()) {
      if (seen.has(k) || item.group || layout.docked?.[k] || isDescendant(k)) continue;
      seen.add(k);
      candidates.push(item);
    }
    for (const [k, meta] of Object.entries(layout.meta_cache || {})) {
      if (seen.has(k) || layout.docked?.[k] || isDescendant(k)) continue;
      seen.add(k);
      candidates.push(resolveConvByKey(k, liveMap));
    }

    function paintCandidates(q = '') {
      listBox.replaceChildren();
      const needle = q.trim().toLowerCase();
      const hits = candidates.filter(c => c && (!needle || (c.title || '').toLowerCase().includes(needle) || (c.folder || '').toLowerCase().includes(needle)));
      if (!hits.length) {
        listBox.append(el('div', 'hint', '没有匹配的主对话'));
        return;
      }
      for (const p of hits.slice(0, 40)) {
        const pKey = p.app + ':' + p.id;
        const btn = el('button', 'console-parent-option');
        btn.type = 'button';
        btn.insertAdjacentHTML('afterbegin', Agents.icon(p.app));
        btn.append(el('span', '', p.title || '无标题对话'));
        if (p.folder) btn.append(el('small', '', p.folder));
        btn.onclick = async () => {
          convFolds.add(pKey);
          dockCollapsed.delete(pKey);
          saveDockCollapsed();
          try { localStorage.setItem('lbr_conv_folds', JSON.stringify([...convFolds].slice(-200))); } catch (e) {}
          const res = await mutateLayout({
            action: 'move_item',
            key: childKey,
            target_kind: 'parent',
            target_id: pKey,
            meta: convMetaFor(childConv),
            parent_meta: convMetaFor(p),
          }, '已挂靠到「' + (p.title || '').slice(0, 16) + '」下');
          if (res.ok) d.close();
        };
        listBox.append(btn);
      }
    }

    filterInput.addEventListener('input', () => paintCandidates(filterInput.value));
    paintCandidates('');
    body.append(filterInput, listBox);
    d.append(head, body);
    if (!d.open) d.showModal();
    requestAnimationFrame(() => filterInput.focus());
  }

  // ==================== Row & Group Context Popover Menus ====================
  function addMenuButton(container, label, onClick, {pressed = null, danger = false} = {}) {
    const b = el('button', danger ? 'console-menu-danger' : '', label);
    b.type = 'button';
    if (pressed !== null) b.setAttribute('aria-pressed', String(!!pressed));
    b.onclick = () => {
      dismissOverlays();
      onClick();
    };
    container.append(b);
    return b;
  }

  function openConvRowMenu(c, anchorNode) {
    const key = c.app + ':' + c.id;
    const isPinned = (layout.pinned || []).includes(key);
    const curGroup = groupForConvKey(key);
    const curParent = layout.docked?.[key] || '';

    rowMenuBox.replaceChildren();

    if (window.consoleWall) addMenuButton(rowMenuBox, consoleWall.has(c) ? '定位到分屏' : '加入分屏（最多 6 个）', () => consoleWall.add(c));
    addMenuButton(rowMenuBox, '在右侧副窗格并排打开', () => {
      openSideChatTab({parentConv: cur ? {...cur} : null, sideConv: {...c}});
    });
    const conversationId = String(c.id ?? '');
    if (conversationId && !c.group) {
      const copy = addMenuButton(rowMenuBox, '复制对话 ID', () =>
        window.readingUI.copyText(conversationId, () => toast('已复制对话 ID')));
      copy.title = 'Copy conversation ID';
    }
    rowMenuBox.append(el('div', 'agent-switch-divider'));

    addMenuButton(rowMenuBox, isPinned ? '取消置顶' : '置顶对话', () => {
      if (isPinned) mutateLayout({action: 'unpin_item', key}, '已取消置顶');
      else mutateLayout({action: 'move_item', key, target_kind: 'pinned', index: 0, meta: convMetaFor(c)}, '已置顶');
    });

    if ((layout.groups || []).length) {
      rowMenuBox.append(el('div', 'agent-switch-divider'));
      rowMenuBox.append(el('div', 'console-menu-head', '移入自定义分组'));
      for (const g of layout.groups) {
        const inThis = curGroup?.id === g.id;
        addMenuButton(rowMenuBox, g.name, () => {
          if (inThis) mutateLayout({action: 'move_item', key, target_kind: 'ungrouped'}, '已移出分组');
          else mutateLayout({action: 'move_item', key, target_kind: 'group', target_id: g.id, meta: convMetaFor(c)}, '已移入「' + g.name + '」');
        }, {pressed: inThis});
      }
    }

    addMenuButton(rowMenuBox, '+ 新建分组并移入…', () => openGroupDialog(null, c));

    rowMenuBox.append(el('div', 'agent-switch-divider'));
    addMenuButton(rowMenuBox, '挂靠到另一条主对话下…', () => openDockParentDialog(c));

    if (curParent) {
      addMenuButton(rowMenuBox, '解除当前层级挂靠', () => {
        mutateLayout({action: 'undock_item', key}, '已解除挂靠');
      });
    } else if (curGroup) {
      addMenuButton(rowMenuBox, '移出「' + curGroup.name + '」', () => {
        mutateLayout({action: 'move_item', key, target_kind: 'ungrouped'}, '已移回默认列表');
      });
    }

    if (c.cwd || c.folder) {
      rowMenuBox.append(el('div', 'agent-switch-divider'));
      addMenuButton(rowMenuBox, '在此目录新建对话', () => {
        openSameDirNew(c.app, false, curGroup?.id || '', c.cwd || '');
      });
    }

    openSheet(rowMenu.id, anchorNode);
  }

  // Project rows are re-created when the tree refreshes. Use the clicked
  // row's conversation, including branches, rather than the active chat.
  function projectConversationMenu(e) {
    const row = e.target.closest?.('.tree-row[data-id]');
    const target = row?._consoleConversation;
    if (!isDesktop() || !target?.id || target.group) return;
    e.preventDefault();
    openConvRowMenu(target, row);
  }
  projectHost.addEventListener('contextmenu', projectConversationMenu);
  projectHost.addEventListener('keydown', e => {
    if (e.key === 'ContextMenu' || (e.shiftKey && e.key === 'F10')) projectConversationMenu(e);
  });

  function openGroupHeaderMenu(g, anchorNode) {
    groupMenuBox.replaceChildren();
    addMenuButton(groupMenuBox, '在此分组新建对话', () => {
      openSameDirNew(cur?.app || Agents.ids()[0], false, g.id, g.folder || '');
    });
    addMenuButton(groupMenuBox, '编辑名称、颜色与目录…', () => openGroupDialog(g));

    groupMenuBox.append(el('div', 'agent-switch-divider'));
    groupMenuBox.append(el('div', 'console-menu-head', '组内排序方式'));
    addMenuButton(groupMenuBox, '手动拖动顺序', () => {
      mutateLayout({action: 'set_group_sort', group_id: g.id, sort: 'manual'});
    }, {pressed: (g.sort || 'manual') === 'manual'});
    addMenuButton(groupMenuBox, '按最近活动时间', () => {
      mutateLayout({action: 'set_group_sort', group_id: g.id, sort: 'updated'});
    }, {pressed: g.sort === 'updated'});

    const idx = (layout.groups || []).findIndex(x => x.id === g.id);
    if ((layout.groups || []).length > 1) {
      groupMenuBox.append(el('div', 'agent-switch-divider'));
      if (idx > 0) {
        addMenuButton(groupMenuBox, '上移分组', () => {
          const ids = layout.groups.map(x => x.id);
          [ids[idx - 1], ids[idx]] = [ids[idx], ids[idx - 1]];
          mutateLayout({action: 'reorder_groups', group_ids: ids});
        });
      }
      if (idx >= 0 && idx < layout.groups.length - 1) {
        addMenuButton(groupMenuBox, '下移分组', () => {
          const ids = layout.groups.map(x => x.id);
          [ids[idx], ids[idx + 1]] = [ids[idx + 1], ids[idx]];
          mutateLayout({action: 'reorder_groups', group_ids: ids});
        });
      }
    }

    groupMenuBox.append(el('div', 'agent-switch-divider'));
    addMenuButton(groupMenuBox, '解散分组（保留全部对话）', async () => {
      if (await askConfirm('确定解散分组「' + g.name + '」吗？组内的对话不会被删除，只会回到默认列表。')) {
        mutateLayout({action: 'delete_group', group_id: g.id}, '已解散分组');
      }
    }, {danger: true});

    openSheet(groupMenu.id, anchorNode);
  }

  // ==================== 3-Tier Desktop Sidebar Conversation List Renderer ====================
  const MULTI_APPS_KEY = 'lbr_console_apps';
  let selectedApps = new Set();

  function allInstalledAppIds() {
    return Agents.list().map(a => a.id);
  }

  function loadSavedMultiApps() {
    const installed = new Set(allInstalledAppIds());
    try {
      const raw = (localStorage.getItem(MULTI_APPS_KEY) || convApp || 'all').trim();
      if (!raw || raw === 'all') {
        selectedApps.clear();
      } else {
        const valid = raw.split(',').map(s => s.trim()).filter(s => installed.has(s));
        if (!valid.length || valid.length >= installed.size) selectedApps.clear();
        else selectedApps = new Set(valid);
      }
    } catch (e) {
      selectedApps.clear();
    }
  }
  loadSavedMultiApps();

  function applyMultiAppSelection(reload = true) {
    const installed = allInstalledAppIds();
    if (!selectedApps.size || selectedApps.size >= installed.length) {
      selectedApps.clear();
      convApp = 'all';
    } else {
      convApp = installed.filter(id => selectedApps.has(id)).join(',');
    }
    try {
      localStorage.setItem(MULTI_APPS_KEY, convApp);
      localStorage.setItem('lbr_conv_app', convApp.includes(',') ? 'all' : convApp);
    } catch (e) {}

    document.querySelectorAll('.chip[data-app]').forEach(btn => {
      const id = btn.dataset.app;
      const on = id === 'all' ? convApp === 'all' : (convApp !== 'all' && selectedApps.has(id));
      btn.classList.toggle('on', on);
      btn.setAttribute('aria-pressed', String(on));
    });

    if (reload) {
      renderConvs();
      if (window.readingUI) readingUI.loadList(false, true);
      else loadConvs();
    }
  }

  const baseSetConvApp = window.setConvApp;
  window.setConvApp = function (a) {
    if (!isDesktop()) return baseSetConvApp.call(this, a);
    if (!a || a === 'all') {
      selectedApps.clear();
    } else {
      const installed = new Set(allInstalledAppIds());
      const parts = String(a).split(',').map(s => s.trim()).filter(s => installed.has(s));
      selectedApps = parts.length && parts.length < installed.size ? new Set(parts) : new Set();
    }
    applyMultiAppSelection(true);
  };

  function wireMultiSelectChips(chipsBox) {
    if (!chipsBox || chipsBox._consoleMultiWired) return;
    chipsBox._consoleMultiWired = true;
    for (const chip of chipsBox.querySelectorAll('.chip[data-app]:not([data-app="all"])')) {
      chip.title = Agents.name(chip.dataset.app);
      chip.setAttribute('aria-label', chip.title);
      chip.insertAdjacentHTML('afterbegin', Agents.icon(chip.dataset.app));
    }
    chipsBox.addEventListener('click', e => {
      if (!isDesktop()) return;
      const chip = e.target.closest('.chip[data-app]');
      if (!chip) return;
      e.preventDefault();
      e.stopImmediatePropagation();
      const appId = chip.dataset.app;
      const installed = allInstalledAppIds();
      if (appId === 'all' || installed.length < 2) {
        selectedApps.clear();
      } else if (e.altKey) {
        // Alt+Click: 1-click exclude this single agent (select all others)
        selectedApps = new Set(installed.filter(id => id !== appId));
      } else if (convApp === 'all') {
        selectedApps = new Set([appId]);
      } else {
        if (selectedApps.has(appId)) selectedApps.delete(appId);
        else selectedApps.add(appId);
        if (!selectedApps.size || selectedApps.size >= installed.length) selectedApps.clear();
      }
      applyMultiAppSelection(true);
    }, true);

    chipsBox.addEventListener('contextmenu', e => {
      if (!isDesktop()) return;
      const chip = e.target.closest('.chip[data-app]');
      if (!chip || chip.dataset.app === 'all') return;
      const installed = allInstalledAppIds();
      if (installed.length < 2) return;
      e.preventDefault();
      // Right-click on an agent chip: select all other agents except this one!
      selectedApps = new Set(installed.filter(id => id !== chip.dataset.app));
      applyMultiAppSelection(true);
      toast('已排除 ' + Agents.name(chip.dataset.app) + '，显示其余 ' + selectedApps.size + ' 家');
    });
  }

  function matchesAppFilter(c) {
    if (!convApp || convApp === 'all') return true;
    return convApp.split(',').includes(c.app);
  }

  function buildDesktopConvRow(c, {zone = 'ungrouped', groupId = '', parentConv = null, manualChild = false, branchSummary = null, onToggleBranches = null} = {}) {
    const key = c.app + ':' + c.id;
    const isChild = !!parentConv;
    const isLive = c.status === 'running' || c.status === 'waiting';
    const row = el('div', 'conv console-conv-row' + (isChild ? ' is-child conv-child' : c.group ? ' conv-group' : '') + (isLive ? ' is-live' : ''));
    row.dataset.key = key;
    row.dataset.zone = zone;
    row.tabIndex = 0;
    row.setAttribute('aria-label', [Agents.name(c.app), c.title, isLive && (c.status === 'waiting' ? '等待处理' : '运行中')].filter(Boolean).join('，'));
    rowPreviews.set(row, c);
    if (groupId) row.dataset.groupId = groupId;
    if (manualChild) row.dataset.manualDocked = '1';

    // Left Column: Crisp Brand Icon Avatar + Live Status Dot
    const avatar = el('span', 'console-row-avatar');
    avatar.title = Agents.name(c.app);
    avatar.insertAdjacentHTML('afterbegin', Agents.icon(c.app));
    if (isLive) {
      const dot = el('span', 'console-avatar-dot' + (c.status === 'waiting' ? ' waiting' : ''));
      avatar.append(dot);
    }

    // Right Column: Title + Time/Menu, Status/Folder + Unified Branch Pill, Calm Preview
    const body = el('div', 'console-row-main');
    const l1 = el('div', 'c1');
    if (isChild) {
      const effectiveKind = manualChild && !c.kind ? 'manual' : (c.kind || 'side_chat');
      const kindMeta = CHILD_KIND_META[effectiveKind] || CHILD_KIND_META.side_chat;
      l1.append(el('span', 'console-child-tag ' + kindMeta.cls, kindMeta.tag));
    }
    l1.append(el('span', 'ct', c.title || '无标题对话'));
    const singleLine = root.dataset.consoleSkin === 'glass' && root.dataset.consoleSummary !== '1';
    if (singleLine && c.status === 'waiting') l1.append(el('span', 'console-meta-status waiting', '待处理'));
    else if (c.updated && !(singleLine && branchSummary)) {
      const time = ago(c.updated);
      l1.append(el('span', 'cm', singleLine && /^\d{2}-\d{2} /.test(time) ? time.slice(0,5) : time));
    }

    if (isChild && !c.group && c.kind !== 'subagent') {
      const sideOpenBtn = el('button', 'console-row-sideopen');
      sideOpenBtn.type = 'button';
      sideOpenBtn.innerHTML = SIDECHAT_SVG;
      sideOpenBtn.title = '在右侧副窗格并排打开';
      sideOpenBtn.setAttribute('aria-label', '在右侧副窗格并排打开');
      sideOpenBtn.onclick = e => {
        e.stopPropagation();
        openSideChatTab({parentConv: parentConv || (cur ? {...cur} : null), sideConv: {...c}});
      };
      l1.append(sideOpenBtn);
    }

    if (!c.group) {
      const moreBtn = el('button', 'console-row-more');
      moreBtn.type = 'button';
      moreBtn.innerHTML = MORE_SVG;
      moreBtn.title = '分组与挂靠选项';
      moreBtn.setAttribute('aria-label', '分组与挂靠选项');
      moreBtn.onclick = e => {
        e.stopPropagation();
        openConvRowMenu(c, moreBtn);
      };
      l1.append(moreBtn);
    }

    if (!isChild) {
      const l2 = el('div', 'c2');
      if (c.status === 'running') {
        l2.append(el('span', 'console-meta-status running', '运行中'));
      } else if (c.status === 'waiting') {
        l2.append(el('span', 'console-meta-status waiting', '等待处理'));
      }

      let metaLabel = '';
      if (c.group) metaLabel = (c.child_count || 0) + ' 个' + (c.child_running ? ' · ' + c.child_running + ' 个运行中' : '');
      else if (c.folder) metaLabel = c.folder;
      else metaLabel = Agents.name(c.app);

      if (metaLabel) {
        if (l2.childNodes.length) l2.append(document.createTextNode(' · '));
        l2.append(el('span', 'console-meta-folder', metaLabel));
      }

      if (branchSummary && branchSummary.total > 0 && onToggleBranches) {
        const pill = el('button', 'console-dock-pill console-branch-pill' + (branchSummary.open ? ' is-open' : '') + (branchSummary.running > 0 ? ' has-running' : ''));
        pill.type = 'button';
        pill.setAttribute('aria-expanded', String(!!branchSummary.open));
        pill.title = (branchSummary.open ? '收起' : '展开') + branchSummary.label;
        if (branchSummary.running > 0) {
          pill.append(el('span', 'console-branch-pill-dot'));
        }
        const caret=el('span','console-branch-caret');
        caret.innerHTML='<svg width="12" height="12" viewBox="0 0 12 12" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M4.25 2.5 7.75 6l-3.5 3.5"/></svg>';
        pill.append(caret,el('span','',branchSummary.total+(singleLine?'':' '+branchSummary.noun)));
        pill.onclick = e => {
          e.stopPropagation();
          onToggleBranches();
        };
        if (singleLine) {
          l1.append(pill);
        } else l2.append(pill);
      }

      body.append(l1);
      if (!singleLine || c.group) body.append(l2);
      if (c.preview && (root.dataset.consoleSkin !== 'glass' || root.dataset.consoleSummary === '1')) {
        body.append(el('div', 'c3', c.preview));
      }
    } else {
      body.append(l1);
      if (!singleLine && (c.status === 'running' || c.status === 'waiting')) {
        const l2 = el('div', 'c2');
        l2.append(el('span', 'console-meta-status ' + (c.status === 'waiting' ? 'waiting' : 'running'), c.status === 'waiting' ? '等待处理' : '运行中'));
        body.append(l2);
      }
    }

    row.append(avatar, body);

    const activate = ev => {
      if (Date.now() < suppressClickUntil) return;
      if (c.group) { toggleFold(c); return; }
      // Shift+Click on any conversation, or clicking a side_chat child of the active main conversation, opens side-by-side in right pane!
      if (ev?.shiftKey || (c.kind === 'side_chat' && parentConv && cur && parentConv.app === cur.app && parentConv.id === cur.id)) {
        openSideChatTab({parentConv: parentConv || (cur ? {...cur} : null), sideConv: {...c}});
        return;
      }
      if (isChild && !manualChild) openChild(c, parentConv);
      else if (c.kind && !manualChild) openChild(c, null);
      else openConv(c);
    };
    row.addEventListener('keydown', ev => {
      if (ev.target !== row || ev.isComposing || ev.repeat) return;
      if (ev.key === 'Enter' || ev.key === ' ') { ev.preventDefault(); activate(ev); }
    });
    row.addEventListener('click', ev => {
      if (ev.target.closest('button, a, input')) return;
      activate(ev);
    });

    if (!c.group) {
      const showMenu = e => {
        e.preventDefault();
        openConvRowMenu(c, row.querySelector('.console-row-more') || row);
      };
      row.addEventListener('contextmenu', showMenu);
      row.addEventListener('keydown', e => {
        if (e.key === 'ContextMenu' || (e.shiftKey && e.key === 'F10')) showMenu(e);
      });
    }

    return row;
  }

  function appendConversationWithChildren(container, c, {zone, groupId = '', dockedChildrenMap, liveMap, depth = 0}) {
    const key = c.app + ':' + c.id;
    const unifiedKids = depth < 3 ? collectBranchesForConv(c, liveMap, dockedChildrenMap) : [];
    const totalCount = Math.max(unifiedKids.length, depth < 3 ? (Number(c.child_count) || 0) : 0);
    const hasManualDocked = unifiedKids.some(ch => ch.manualDocked);
    const activeChildInside = !!(cur && unifiedKids.some(ch => ch.app === cur.app && ch.id === cur.id));
    const isExpanded = convFolds.has(key) || ((activeChildInside || hasManualDocked) && !dockCollapsed.has(key));
    const runningCount = Math.max(
      Number(c.child_running) || 0,
      unifiedKids.filter(ch => ch.status === 'running' || ch.status === 'waiting').length
    );
    const allSub = unifiedKids.length > 0 && unifiedKids.every(ch => ch.kind === 'subagent' || ch.kind === 'delegated' || ch.kind === 'side_session');
    const noun = allSub ? '子任务' : '支线';

    const toggleUnifiedBranches = totalCount > 0 ? () => {
      if (isExpanded) {
        convFolds.delete(key);
        dockCollapsed.add(key);
      } else {
        convFolds.add(key);
        dockCollapsed.delete(key);
      }
      saveDockCollapsed();
      try { localStorage.setItem('lbr_conv_folds', JSON.stringify([...convFolds].slice(-200))); } catch (e) {}
      renderConvs();
    } : null;

    const row = buildDesktopConvRow(c, {
      zone,
      groupId,
      branchSummary: totalCount > 0 ? {
        total: totalCount,
        running: runningCount,
        open: isExpanded,
        noun,
        label: totalCount + ' 条关联' + noun,
      } : null,
      onToggleBranches: toggleUnifiedBranches,
    });
    if (c.group) row.setAttribute('aria-expanded', String(convFolds.has(convKey(c))));
    container.append(row);

    if (totalCount > 0 && isExpanded) {
      const rail = el('div', 'console-children-rail');
      for (const ch of unifiedKids) {
        const isManual = !!ch.manualDocked;
        const childRow = buildDesktopConvRow(ch, {
          zone: isManual ? 'child' : 'auto-child',
          groupId,
          parentConv: c,
          manualChild: isManual,
        });
        rail.append(childRow);
        if (isManual && depth < 2) {
          const grandKeys = dockedChildrenMap.get(ch.app + ':' + ch.id) || [];
          if (grandKeys.length) {
            const subRail = el('div', 'console-children-rail');
            for (const gk of grandKeys) {
              const gc = resolveConvByKey(gk, liveMap);
              if (gc) subRail.append(buildDesktopConvRow(gc, {zone: 'child', groupId, parentConv: ch, manualChild: true}));
            }
            if (subRail.childNodes.length) rail.append(subRail);
          }
        }
      }
      if ((c.child_count || 0) > unifiedKids.length) {
        const more = el('button', 'console-children-more', '再显示 ' + Math.min(50, c.child_count - unifiedKids.length) + ' 条');
        more.type = 'button';
        more.dataset.key = 'more:' + key;
        more.onclick = () => moreChildren(c);
        rail.append(more);
      }
      if (rail.childNodes.length) container.append(rail);
    }
  }

  function sortGroupItems(keys, sortMode, liveMap) {
    const resolved = keys.map(k => ({key: k, conv: resolveConvByKey(k, liveMap)})).filter(x => x.conv);
    if (sortMode === 'updated') {
      resolved.sort((a, b) => (Number(b.conv.updated) || 0) - (Number(a.conv.updated) || 0));
    }
    return resolved.map(x => x.conv);
  }

  const baseRenderConvs = window.renderConvs;
  // The recent list can span many pages. Keep ordinary rows (and their focus)
  // across status-only polls, rebuilding the less common branch trees as needed.
  const rowSignatures = new WeakMap();
  function reconcileList(box, rows) {
    let cursor = box.firstChild;
    for (const node of rows) {
      if (node === cursor) cursor = cursor.nextSibling;
      else box.insertBefore(node, cursor);
    }
    while (cursor) {
      const next = cursor.nextSibling;
      cursor.remove();
      cursor = next;
    }
  }

  function renderDesktopConvs() {
    if (dragState) {
      pendingRenderAfterDrag = true;
      return;
    }
    const box = $('convList');
    if (!box) return;

    const liveMap = buildLiveConvMap();
    syncReferencedMetas(liveMap);

    const searchInput = document.querySelector('.conversation-search input');
    const isSearching = !!(searchInput && searchInput.value.trim());

    // Build reverse map: parentKey -> [childKey, ...]
    const dockedChildrenMap = new Map();
    const dockedChildSet = new Set();
    for (const [ck, pk] of Object.entries(layout.docked || {})) {
      dockedChildSet.add(ck);
      if (!dockedChildrenMap.has(pk)) dockedChildrenMap.set(pk, []);
      dockedChildrenMap.get(pk).push(ck);
    }

    const frag = document.createDocumentFragment();
    const claimedTopLevel = new Set(dockedChildSet);

    if (!isSearching) {
      // 1) Pinned Section
      const pinnedKeys = (layout.pinned || []).filter(k => !dockedChildSet.has(k));
      pinnedKeys.forEach(k => claimedTopLevel.add(k));
      const pinnedConvs = sortGroupItems(pinnedKeys, layout.pinned_sort || 'manual', liveMap).filter(matchesAppFilter);

      if (pinnedConvs.length > 0) {
        const sec = el('div', 'console-section' + (layout.pinned_collapsed ? ' is-collapsed' : ''));
        sec.dataset.sec = 'pinned';
        const head = el('div', 'console-sec-head');
        head.dataset.sec = 'pinned';
        const pinIcon = el('span');
        pinIcon.innerHTML = PIN_SVG;
        head.append(
          pinIcon,
          el('span', 'console-group-title', '置顶'),
          el('span', 'console-group-count', String(pinnedConvs.length))
        );
        const chev = el('span', 'console-group-chev');
        chev.innerHTML = CHEV_DOWN_SVG;
        head.append(chev);
        head.onclick = () => mutateLayout({action: 'toggle_group', group_id: '__pinned__'});
        const body = el('div', 'console-group-body');
        if (!layout.pinned_collapsed) for (const c of pinnedConvs) {
          appendConversationWithChildren(body, c, {zone: 'pinned', dockedChildrenMap, liveMap});
        }
        sec.append(head, body);
        frag.append(sec);
      }

      // 2) Custom Groups Section
      for (const g of layout.groups || []) {
        (g.items || []).forEach(k => claimedTopLevel.add(k));
        const groupConvsAll = sortGroupItems(g.items || [], g.sort || 'manual', liveMap);
        const groupConvs = groupConvsAll.filter(matchesAppFilter);

        const sec = el('div', 'console-section console-custom-group' + (g.collapsed ? ' is-collapsed' : ''));
        sec.dataset.groupId = g.id;

        const head = el('div', 'console-group-head');
        head.dataset.groupId = g.id;

        const grip = el('span', 'console-group-grip');
        grip.innerHTML = GRIP_SVG;
        grip.title = '上下拖动调整分组顺序';

        const dot = el('span', 'console-group-dot');
        dot.dataset.color = g.color || 'blue';

        const title = el('span', 'console-group-title', g.name);
        const count = el('span', 'console-group-count', String(groupConvs.length));

        head.append(grip, dot, title);

        const hasWaiting = groupConvsAll.some(c => c.status === 'waiting');
        const hasRunning = groupConvsAll.some(c => c.status === 'running');
        if (hasWaiting || hasRunning) {
          const liveDot = el('span', 'console-group-live' + (hasWaiting ? ' waiting' : ''));
          liveDot.title = hasWaiting ? '组内有待处理对话' : '组内有运行中对话';
          head.append(liveDot);
        }

        head.append(count);

        const actions = el('span', 'console-group-actions');
        const addBtn = el('button', 'console-mini-btn');
        addBtn.type = 'button';
        addBtn.innerHTML = PLUS_SVG;
        addBtn.title = '在「' + g.name + '」新建对话';
        addBtn.setAttribute('aria-label', '在「' + g.name + '」新建对话');
        addBtn.onclick = e => {
          e.stopPropagation();
          openSameDirNew(cur?.app || Agents.ids()[0], false, g.id, g.folder || '');
        };

        const moreBtn = el('button', 'console-mini-btn');
        moreBtn.type = 'button';
        moreBtn.innerHTML = MORE_SVG;
        moreBtn.title = '分组菜单';
        moreBtn.setAttribute('aria-label', '分组菜单');
        moreBtn.onclick = e => {
          e.stopPropagation();
          openGroupHeaderMenu(g, moreBtn);
        };

        actions.append(addBtn, moreBtn);
        const chev = el('span', 'console-group-chev');
        chev.innerHTML = CHEV_DOWN_SVG;
        head.append(actions, chev);

        head.onclick = () => {
          if (Date.now() < suppressClickUntil) return;
          mutateLayout({action: 'toggle_group', group_id: g.id, collapsed: !g.collapsed});
        };
        head.addEventListener('contextmenu', e => {
          e.preventDefault();
          openGroupHeaderMenu(g, moreBtn);
        });

        const body = el('div', 'console-group-body');
        if (!g.collapsed && !groupConvs.length) {
          const filterLabel = convApp === 'all' ? '' : convApp.split(',').map(id => Agents.name(id)).join(' / ');
          body.append(el('div', 'console-group-empty', convApp === 'all' ? '把任意助手的对话拖进来挂靠，或点右上角 + 新建' : '这个分组下暂无 ' + filterLabel + ' 对话'));
        } else {
          if (!g.collapsed) for (const c of groupConvs) {
            appendConversationWithChildren(body, c, {zone: 'group', groupId: g.id, dockedChildrenMap, liveMap});
          }
        }

        sec.append(head, body);
        frag.append(sec);
      }

      // Subtle "+ 新建自定义分组" bar when user hasn't made any group yet
      if (!(layout.groups || []).length) {
        const newGrpBar = el('button', 'console-new-group-drop');
        newGrpBar.type = 'button';
        newGrpBar.dataset.dropNewGroup = '1';
        newGrpBar.textContent = '+ 新建分组';
        newGrpBar.onclick = () => openGroupDialog(null);
        frag.append(newGrpBar);
      }
    }

    // 3) Default / Ungrouped Conversation Stream
    const baseList = window.interactionUI?.list(convItems) || convItems || [];
    const remaining = isSearching
      ? baseList
      : baseList.filter(c => !claimedTopLevel.has(c.app + ':' + c.id));

    const hasOrganizedSections = !isSearching && ((layout.pinned || []).length > 0 || (layout.groups || []).length > 0);
    if (hasOrganizedSections) {
      const streamHead = el('div', 'console-sec-head');
      streamHead.dataset.sec = 'ungrouped';
      streamHead.append(
        el('span', 'console-group-title', '其他对话'),
        el('span', 'console-group-count', String(remaining.length))
      );
      frag.append(streamHead);
    }

    const nextRows = Array.from(frag.childNodes);
    const reusable = new Map();
    for (const row of box.children) {
      if (rowSignatures.has(row)) reusable.set(row.dataset.key, row);
    }
    if (!remaining.length && !hasOrganizedSections) {
      nextRows.push(el('div', 'hint', NO_APPS || '没有匹配的对话。'));
    } else {
      let previousGroup = null;
      for (const c of remaining) {
        const heading = window.interactionUI?.groupName(c);
        if (heading && heading !== previousGroup) {
          nextRows.push(el('h3', 'display-group', heading));
          previousGroup = heading;
        }
        const key = convKey(c);
        if (c.group || c.child_count || c.children?.length || c.branches?.length ||
            dockedChildrenMap.has(key) || convMoreKids.get(key)?.length) {
          const tree = document.createDocumentFragment();
          appendConversationWithChildren(tree, c, {zone: 'ungrouped', dockedChildrenMap, liveMap});
          nextRows.push(...tree.childNodes);
          continue;
        }
        const sig = JSON.stringify([c, root.dataset.consoleSkin, root.dataset.consoleSummary, c.updated && ago(c.updated)]);
        let row = reusable.get(key);
        if (!row || rowSignatures.get(row) !== sig) {
          row = buildDesktopConvRow(c);
          rowSignatures.set(row, sig);
        }
        nextRows.push(row);
      }
    }

    const focusedKey = box.contains(document.activeElement) && document.activeElement.closest('.console-conv-row')?.dataset.key;
    hideRowPreview();
    reconcileList(box, nextRows);
    if (root.dataset.consoleDesign === 'mono') window.consoleMonoShell?.sync?.();
    if (focusedKey) box.querySelector('.conv[data-key="' + CSS.escape(focusedKey) + '"]')?.focus({preventScroll:true});
    if ($('convHint')) $('convHint').textContent = '';
    syncActiveRowHighlight();
  }

  window.renderConvs = function () {
    if (isDesktop()) return renderDesktopConvs();
    return baseRenderConvs.apply(this, arguments);
  };

  // ==================== Apply Manual Project Ordering in "按项目" View ====================
  let applyingProjOrder = false;
  function applyProjectOrderToTree() {
    if (applyingProjOrder || !(layout.project_order || []).length) return;
    const navTree = projectHost.querySelector('.nav-tree') || document.querySelector('.nav-tree');
    if (!navTree) return;
    const orderIdx = new Map(layout.project_order.map((k, i) => [k, i]));
    applyingProjOrder = true;
    try {
      navTree.querySelectorAll('.tree-group[data-key^="app:"] > .tree-kids > .tree-kids-in').forEach(container => {
        const projNodes = [...container.querySelectorAll(':scope > .tree-group[data-key^="p:"]')];
        if (projNodes.length < 2) return;
        const sorted = [...projNodes].sort((a, b) => {
          const ia = orderIdx.has(a.dataset.key) ? orderIdx.get(a.dataset.key) : 99999;
          const ib = orderIdx.has(b.dataset.key) ? orderIdx.get(b.dataset.key) : 99999;
          return ia - ib;
        });
        let changed = false;
        for (let i = 0; i < projNodes.length; i++) {
          if (projNodes[i] !== sorted[i]) { changed = true; break; }
        }
        if (changed) sorted.forEach(n => container.append(n));
      });
    } finally {
      applyingProjOrder = false;
    }
  }

  // ==================== Smooth Pointer-Event Drag-and-Drop Engine ====================
  const dropLine = el('div', 'console-drop-line');
  document.body.append(dropLine);

  function clearDropVisuals() {
    dropLine.style.display = 'none';
    document.querySelectorAll('.is-drop-parent, .is-drop-over').forEach(n => {
      n.classList.remove('is-drop-parent', 'is-drop-over');
    });
  }

  function isDescendantOf(candidateKey, sourceKey) {
    let curP = layout.docked?.[candidateKey];
    let guard = 0;
    while (curP && guard++ < 10) {
      if (curP === sourceKey) return true;
      curP = layout.docked?.[curP];
    }
    return false;
  }

  sidebar.addEventListener('pointerdown', e => {
    if (!isDesktop() || e.button !== 0) return;
    if (e.target.closest('button, input, textarea, select, a, .console-dock-pill, .console-row-more, .tree-add, .tree-branch-toggle')) return;

    const projectRow=e.target.closest('.tree-row[data-id]');
    const convRow = projectRow || e.target.closest('.console-conv-row[data-key]');
    const groupHead = !convRow ? e.target.closest('.console-group-head[data-group-id]') : null;
    const projHead = (!convRow && !groupHead && sidebarView === 'projects') ? e.target.closest('.tree-group[data-key^="p:"] > .tree-proj') : null;

    if (!convRow && !groupHead && !projHead) return;
    if (convRow?.classList.contains('conv-group')) return;
    const splitOnly=!!projectRow || convRow?.dataset.zone === 'auto-child';

    const startX = e.clientX, startY = e.clientY;
    let started = false;
    let ghost = null;
    let dropTarget = null;
    let hoverExpandTimer = 0;
    let hoverExpandGroupId = '';
    let autoScrollFrame = 0;
    let lastClientY = startY;

    const kind = convRow ? 'conv' : groupHead ? 'group' : 'project';
    const sourceNode = convRow || (groupHead ? groupHead.closest('.console-section') : projHead.closest('.tree-group'));
    const sourceKey = convRow ? (convRow.dataset.key || convRow.dataset.id) : groupHead ? groupHead.dataset.groupId : projHead.closest('.tree-group').dataset.key;

    const draggedConversation = convRow && (rowPreviews.get(convRow) || convRow._consoleConversation ||
      resolveConvByKey(sourceKey,buildLiveConvMap()));
    function stopHoverExpand() {
      clearTimeout(hoverExpandTimer);
      hoverExpandTimer = 0;
      hoverExpandGroupId = '';
    }

    function startDrag() {
      started = true;
      dragState = {kind, sourceKey};
      sourceNode.classList.add('is-dragging-source');
      ghost = el('div', 'console-drag-ghost');
      const top = el('div', 'console-drag-ghost-top');
      if (kind === 'conv') {
        const appId = sourceKey.split(':')[0];
        top.insertAdjacentHTML('afterbegin', Agents.icon(appId));
        top.append(el('span', 'console-drag-ghost-title', draggedConversation?.title || '对话'));
      } else if (kind === 'group') {
        top.append(el('span', 'console-drag-ghost-title', '分组：' + (groupHead.querySelector('.console-group-title')?.textContent || '')));
      } else {
        top.append(el('span', 'console-drag-ghost-title', '项目：' + (projHead.querySelector('.tree-name')?.textContent || '')));
      }
      const hint = el('div', 'console-drag-ghost-hint', '拖动以调整位置或挂靠');
      ghost.append(top, hint);
      ghost._hint = hint;
      document.body.append(ghost);

      const autoScrollTick = () => {
        if (!dragState) return;
        const rect = sideScroll.getBoundingClientRect();
        if (lastClientY < rect.top + 38 && lastClientY > rect.top - 20) {
          sideScroll.scrollTop -= 7;
        } else if (lastClientY > rect.bottom - 38 && lastClientY < rect.bottom + 20) {
          sideScroll.scrollTop += 7;
        }
        autoScrollFrame = requestAnimationFrame(autoScrollTick);
      };
      autoScrollFrame = requestAnimationFrame(autoScrollTick);
    }

    function updateDropTarget(clientX, clientY) {
      clearDropVisuals();
      dropTarget = null;
      if (!ghost) return;
      ghost.style.transform = `translate3d(${Math.min(window.innerWidth - 260, clientX + 14)}px, ${Math.min(window.innerHeight - 64, clientY + 10)}px, 0)`;

      const hit = document.elementFromPoint(clientX, clientY);
      if (draggedConversation && hit && main.contains(hit)) {
        stopHoverExpand();
        const result = window.consoleWall?.display(draggedConversation,clientX,clientY);
        if (result) {
          ghost._hint.textContent = result.hint;
          if (!result.blocked) dropTarget={type:'wall',slot:result.slot};
          return;
        }
      }
      window.consoleWall?.clear();
      if (splitOnly || !hit || !sidebar.contains(hit)) {
        ghost._hint.textContent = '松开取消移动';
        stopHoverExpand();
        return;
      }

      if (kind === 'group') {
        const overSec = hit.closest('.console-custom-group[data-group-id]');
        if (!overSec || overSec.dataset.groupId === sourceKey) {
          ghost._hint.textContent = '上下拖动调整分组顺序';
          return;
        }
        const r = overSec.getBoundingClientRect();
        const before = clientY < r.top + r.height / 2;
        dropLine.style.display = 'block';
        dropLine.style.left = (r.left + 8) + 'px';
        dropLine.style.width = (r.width - 16) + 'px';
        dropLine.style.top = (before ? r.top - 1 : r.bottom - 1) + 'px';
        dropTarget = {type: 'reorder-group', targetGroupId: overSec.dataset.groupId, before};
        ghost._hint.textContent = (before ? '排在「' : '排在「') + (overSec.querySelector('.console-group-title')?.textContent || '') + (before ? '」前面' : '」后面');
        return;
      }

      if (kind === 'project') {
        const overProj = hit.closest('.tree-group[data-key^="p:"]');
        const parentContainer = sourceNode.parentElement;
        if (!overProj || overProj === sourceNode || overProj.parentElement !== parentContainer) {
          ghost._hint.textContent = '在同一来源下拖动调整项目顺序';
          return;
        }
        const r = overProj.getBoundingClientRect();
        const before = clientY < r.top + r.height / 2;
        dropLine.style.display = 'block';
        dropLine.style.left = (r.left + 12) + 'px';
        dropLine.style.width = (r.width - 20) + 'px';
        dropLine.style.top = (before ? r.top - 1 : r.bottom - 1) + 'px';
        dropTarget = {type: 'reorder-project', targetKey: overProj.dataset.key, container: parentContainer, before};
        ghost._hint.textContent = '排到「' + (overProj.querySelector('.tree-name')?.textContent || '') + '」' + (before ? '前' : '后');
        return;
      }

      // kind === 'conv'
      const overNewGrp = hit.closest('[data-drop-new-group="1"]');
      if (overNewGrp) {
        overNewGrp.classList.add('is-drop-over');
        dropTarget = {type: 'new-group'};
        ghost._hint.textContent = '新建分组并挂靠这条对话';
        stopHoverExpand();
        return;
      }

      const overGroupHead = hit.closest('.console-group-head[data-group-id]');
      if (overGroupHead) {
        const gid = overGroupHead.dataset.groupId;
        overGroupHead.classList.add('is-drop-over');
        const gName = overGroupHead.querySelector('.console-group-title')?.textContent || '分组';
        dropTarget = {type: 'into-group', groupId: gid, index: 0, label: gName};
        ghost._hint.textContent = '放入分组「' + gName + '」';
        const sec = overGroupHead.closest('.console-section');
        if (sec?.classList.contains('is-collapsed') && hoverExpandGroupId !== gid) {
          stopHoverExpand();
          hoverExpandGroupId = gid;
          hoverExpandTimer = setTimeout(() => {
            mutateLayout({action: 'toggle_group', group_id: gid, collapsed: false});
          }, 450);
        }
        return;
      }
      stopHoverExpand();

      const overEmptyGroup = hit.closest('.console-group-empty');
      if (overEmptyGroup) {
        const sec = overEmptyGroup.closest('.console-custom-group[data-group-id]');
        if (sec) {
          const gid = sec.dataset.groupId;
          const head = sec.querySelector('.console-group-head');
          head?.classList.add('is-drop-over');
          const gName = sec.querySelector('.console-group-title')?.textContent || '分组';
          dropTarget = {type: 'into-group', groupId: gid, index: 0, label: gName};
          ghost._hint.textContent = '放入分组「' + gName + '」';
          return;
        }
      }

      const overSecHead = hit.closest('.console-sec-head[data-sec]');
      if (overSecHead) {
        const secType = overSecHead.dataset.sec;
        overSecHead.classList.add('is-drop-over');
        if (secType === 'pinned') {
          dropTarget = {type: 'into-pinned', index: 0};
          ghost._hint.textContent = '移入置顶区';
        } else {
          dropTarget = {type: 'into-ungrouped'};
          ghost._hint.textContent = '移出分组，放回默认列表';
        }
        return;
      }

      const overRow = hit.closest('.console-conv-row[data-key]');
      if (overRow && overRow.dataset.key !== sourceKey && !overRow.classList.contains('conv-group') && overRow.dataset.zone !== 'auto-child') {
        const targetKey = overRow.dataset.key;
        const r = overRow.getBoundingClientRect();
        const ratio = (clientY - r.top) / Math.max(1, r.height);
        const targetZone = overRow.dataset.zone || 'ungrouped';
        const targetGroupId = overRow.dataset.groupId || '';
        const targetTitle = overRow.querySelector('.ct')?.textContent || '该对话';

        // Middle 44% on non-child rows -> dock hierarchically under targetKey!
        if (ratio >= 0.28 && ratio <= 0.72 && targetZone !== 'child' && !isDescendantOf(targetKey, sourceKey)) {
          overRow.classList.add('is-drop-parent');
          dropTarget = {type: 'dock-parent', parentKey: targetKey, parentTitle: targetTitle};
          ghost._hint.textContent = '↳ 挂靠到「' + targetTitle.slice(0, 15) + '」下';
          return;
        }

        const before = ratio < 0.5;
        if (targetZone === 'group' && targetGroupId) {
          dropLine.style.display = 'block';
          dropLine.style.left = (r.left + 8) + 'px';
          dropLine.style.width = (r.width - 12) + 'px';
          dropLine.style.top = (before ? r.top - 1 : r.bottom + 1) + 'px';
          dropTarget = {type: 'insert-group', groupId: targetGroupId, targetKey, before};
          const g = (layout.groups || []).find(x => x.id === targetGroupId);
          ghost._hint.textContent = '排入「' + (g?.name || '分组') + '」此位置';
          return;
        }

        if (targetZone === 'pinned') {
          dropLine.style.display = 'block';
          dropLine.style.left = (r.left + 8) + 'px';
          dropLine.style.width = (r.width - 12) + 'px';
          dropLine.style.top = (before ? r.top - 1 : r.bottom + 1) + 'px';
          dropTarget = {type: 'insert-pinned', targetKey, before};
          ghost._hint.textContent = '调整置顶顺序';
          return;
        }

        if (targetZone === 'ungrouped' && convRow.dataset.zone !== 'ungrouped') {
          dropLine.style.display = 'block';
          dropLine.style.left = (r.left + 8) + 'px';
          dropLine.style.width = (r.width - 12) + 'px';
          dropLine.style.top = (before ? r.top - 1 : r.bottom + 1) + 'px';
          dropTarget = {type: 'into-ungrouped'};
          ghost._hint.textContent = '移出挂靠，放回默认列表';
          return;
        }

        // Two ungrouped rows: middle or edge can dock under target if hovering row
        if (targetZone === 'ungrouped' && convRow.dataset.zone === 'ungrouped' && !isDescendantOf(targetKey, sourceKey)) {
          overRow.classList.add('is-drop-parent');
          dropTarget = {type: 'dock-parent', parentKey: targetKey, parentTitle: targetTitle};
          ghost._hint.textContent = '↳ 挂靠到「' + targetTitle.slice(0, 15) + '」下（或拖进上方分组手动排序）';
          return;
        }
      }
    }

    function finishDrag(cancelled = false) {
      window.removeEventListener('pointermove', onMove, true);
      window.removeEventListener('pointerup', onUp, true);
      window.removeEventListener('pointercancel', onCancel, true);
      window.removeEventListener('keydown', onKey, true);
      stopHoverExpand();
      cancelAnimationFrame(autoScrollFrame);
      window.consoleWall?.clear();
      clearDropVisuals();
      sourceNode.classList.remove('is-dragging-source');
      if (ghost) { ghost.remove(); ghost = null; }

      const wasStarted = started;
      const chosen = !cancelled ? dropTarget : null;
      dragState = null;

      if (wasStarted) {
        suppressClickUntil = Date.now() + 180;
        if (chosen) commitDrop(chosen);
        else if (pendingRenderAfterDrag) {
          pendingRenderAfterDrag = false;
          renderConvs();
        }
      }
      pendingRenderAfterDrag = false;
    }

    async function commitDrop(chosen) {
      const liveMap = buildLiveConvMap();
      if (chosen.type === 'wall') { window.consoleWall?.add(draggedConversation,chosen.slot); return; }
      if (chosen.type === 'reorder-group') {
        const ids = (layout.groups || []).map(g => g.id).filter(id => id !== sourceKey);
        const at = ids.indexOf(chosen.targetGroupId);
        const pos = at < 0 ? ids.length : (chosen.before ? at : at + 1);
        ids.splice(pos, 0, sourceKey);
        await mutateLayout({action: 'reorder_groups', group_ids: ids});
        return;
      }

      if (chosen.type === 'reorder-project') {
        const siblings = [...chosen.container.querySelectorAll(':scope > .tree-group[data-key^="p:"]')].map(n => n.dataset.key).filter(k => k !== sourceKey);
        const at = siblings.indexOf(chosen.targetKey);
        const pos = at < 0 ? siblings.length : (chosen.before ? at : at + 1);
        siblings.splice(pos, 0, sourceKey);
        // Merge with other apps' project order
        const siblingSet = new Set(siblings);
        const nextOrder = [...(layout.project_order || []).filter(k => !siblingSet.has(k)), ...siblings];
        await mutateLayout({action: 'reorder_projects', project_order: nextOrder});
        return;
      }

      const srcConv = resolveConvByKey(sourceKey, liveMap);
      if (chosen.type === 'new-group') {
        openGroupDialog(null, srcConv);
        return;
      }
      if (chosen.type === 'into-group') {
        await mutateLayout({
          action: 'move_item',
          key: sourceKey,
          target_kind: 'group',
          target_id: chosen.groupId,
          index: chosen.index ?? 0,
          meta: convMetaFor(srcConv),
        }, '已归入「' + chosen.label + '」');
        return;
      }
      if (chosen.type === 'insert-group') {
        const g = (layout.groups || []).find(x => x.id === chosen.groupId);
        const list = (g?.items || []).filter(k => k !== sourceKey);
        const at = list.indexOf(chosen.targetKey);
        const index = at < 0 ? list.length : (chosen.before ? at : at + 1);
        await mutateLayout({
          action: 'move_item',
          key: sourceKey,
          target_kind: 'group',
          target_id: chosen.groupId,
          index,
          meta: convMetaFor(srcConv),
        });
        return;
      }
      if (chosen.type === 'into-pinned' || chosen.type === 'insert-pinned') {
        const list = (layout.pinned || []).filter(k => k !== sourceKey);
        let index = 0;
        if (chosen.type === 'insert-pinned') {
          const at = list.indexOf(chosen.targetKey);
          index = at < 0 ? list.length : (chosen.before ? at : at + 1);
        }
        await mutateLayout({
          action: 'move_item',
          key: sourceKey,
          target_kind: 'pinned',
          index,
          meta: convMetaFor(srcConv),
        });
        return;
      }
      if (chosen.type === 'dock-parent') {
        const pConv = resolveConvByKey(chosen.parentKey, liveMap);
        dockCollapsed.delete(chosen.parentKey);
        saveDockCollapsed();
        await mutateLayout({
          action: 'move_item',
          key: sourceKey,
          target_kind: 'parent',
          target_id: chosen.parentKey,
          meta: convMetaFor(srcConv),
          parent_meta: convMetaFor(pConv),
        }, '已挂靠到「' + (chosen.parentTitle || '').slice(0, 14) + '」下');
        return;
      }
      if (chosen.type === 'into-ungrouped') {
        await mutateLayout({
          action: 'move_item',
          key: sourceKey,
          target_kind: 'ungrouped',
        }, '已移回默认列表');
      }
    }

    const onMove = ev => {
      lastClientY = ev.clientY;
      if (!started) {
        if (Math.hypot(ev.clientX - startX, ev.clientY - startY) < 6) return;
        startDrag();
      }
      ev.preventDefault();
      updateDropTarget(ev.clientX, ev.clientY);
    };
    const onUp = () => finishDrag(false);
    const onCancel = () => finishDrag(true);
    const onKey = ev => {
      if (ev.key === 'Escape' && started) {
        ev.preventDefault();
        ev.stopPropagation();
        finishDrag(true);
      }
    };

    window.addEventListener('pointermove', onMove, {capture: true, passive: false});
    window.addEventListener('pointerup', onUp, true);
    window.addEventListener('pointercancel', onCancel, true);
    window.addEventListener('keydown', onKey, true);
  });

  // ==================== Sidebar View Switching & Stage Management ====================
  function applySidebarView(next) {
    sidebarView = next === 'projects' ? 'projects' : 'recent';
    try { localStorage.setItem(SIDEBAR_VIEW_KEY, sidebarView); } catch (e) {}
    btnRecent.setAttribute('aria-checked', String(sidebarView === 'recent'));
    btnProjects.setAttribute('aria-checked', String(sidebarView === 'projects'));
    filterStack.hidden = sidebarView !== 'recent';
    const homeSec = document.querySelector('section.conversation-home');
    if (homeSec) homeSec.hidden = sidebarView !== 'recent';
    projectHost.hidden = sidebarView !== 'projects';
    if (isDesktop() && sidebarView === 'projects') {
      const navTree = document.querySelector('.nav-tree');
      if (navTree && navTree.parentElement !== projectHost) projectHost.append(navTree);
      Promise.resolve(window.sidebarUI?.load?.(false)).then(applyProjectOrderToTree);
    }
    syncActiveRowHighlight();
  }

  btnRecent.onclick = () => applySidebarView('recent');
  btnProjects.onclick = () => applySidebarView('projects');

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
  const selSideBtn = el('button', 'console-sel-sidechat');
  const copySelection = el('button', '', '复制');
  selSideBtn.id = 'consoleSelSideChatBtn';
  selSideBtn.type = copySelection.type = 'button';
  selSideBtn.innerHTML = SIDECHAT_SVG + '<span>侧边追问</span>';
  selectionBar.append(copySelection, selSideBtn);
  selectionBar.hidden = true;
  document.body.append(selectionBar);
  let selectedText = '', selectedSource = null, selectionFrame;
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
    const host = $('cvMsgs');
    if (!host.contains(range.commonAncestorContainer)) return;
    const text = sel.toString().trim();
    if (!text) return;
    const rect = range.getBoundingClientRect();
    const bounds = host.getBoundingClientRect();
    if (rect.bottom < bounds.top || rect.top > bounds.bottom || !rect.width) return;
    selectionBar.hidden = false;
    const w = selectionBar.offsetWidth, h = selectionBar.offsetHeight;
    const left = Math.max(0, bounds.left) + 8;
    const right = Math.min(innerWidth, bounds.right) - w - 8;
    const top = rect.top - h - 8 >= bounds.top ? rect.top - h - 8 : rect.bottom + 8;
    if (left > right || top + h > Math.min(innerHeight, bounds.bottom)) return hideSelection();
    selectedText = text;
    selectedSource = cur;
    selectionBar.style.left = Math.min(right, Math.max(left, rect.left + (rect.width - w) / 2)) + 'px';
    selectionBar.style.top = top + 'px';
  }
  selectionBar.onmousedown = e => e.preventDefault();
  selSideBtn.onclick = () => {
    if (cur !== selectedSource || !selectedText) return hideSelection();
    const quoteText = selectedText;
    hideSelection();
    window.getSelection()?.removeAllRanges();
    openSideChatTab({parentConv: {...cur}, quoteText, forceNew: true});
  };
  copySelection.onclick = async () => {
    if (cur !== selectedSource || !selectedText) return hideSelection();
    try { await navigator.clipboard.writeText(selectedText); }
    catch { toast('请按 Ctrl+C 复制选中的文字', true); }
    hideSelection();
  };
  $('cvMsgs').addEventListener('mouseup', e => {
    if (e.button === 0) selectionFrame = requestAnimationFrame(updateSelectionPill);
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

  function applySavedWidth() {
    let w = root.dataset.consoleDesign === 'mono' ? 272 : root.dataset.consoleSkin === 'classic' ? 364 : DEFAULT_W;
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
      formatDesktopServiceStatus();
    }

    if (convView) {
      const cvTop = convView.querySelector('.cv-top');
      const cvTitle = cvTop?.querySelector('.cv-title');
      const moreBtn = cvTop?.querySelector('button[aria-label="对话菜单"]');
      if (cvTop && cvTitle && !agentPill.isConnected) cvTop.insertBefore(agentPill, cvTitle);
      if (cvTop && !cvTools.isConnected) {
        cvTools.replaceChildren(branchesTopBtn, sideChatTopBtn, previewDirTopBtn, sameDirNewBtn);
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
    };
    resizer.addEventListener('pointermove', onMove);
    resizer.addEventListener('pointerup', onUp);
    resizer.addEventListener('pointercancel', onUp);
  });

  // ---- Hook openConv & closeConv so switching chats updates stage & active row highlight cleanly
  const baseOpenConv = window.openConv;
  window.openConv = function (c, fromHistory = false) {
    hideSelection();
    if (isDesktop() && window.consoleWall?.focusExisting(c)) return;
    const res = baseOpenConv.call(this, c, fromHistory);
    if (cur && projectKey(cur) && !cur.kind && !window.newChatUI?.isPreview(cur)) {
      visited.set(cur.app + ':' + projectKey(cur), {...cur});
      if (visited.size > 80) visited.delete(visited.keys().next().value);
    }
    if (isDesktop() && cur) {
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
    const files = items.length ? items.filter(item => !folders.includes(item)).map(item => item.getAsFile()).filter(Boolean)
      : [...e.dataTransfer.files];
    if (folders.length) toast('文件夹请通过「添加文件夹」选择');
    if (!files.length && !folders.length) return toast('未能读取拖入的文件', true);
    receiveFiles(zone, files);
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

  window.consoleUI = {
    isDesktop,
    openNewStage,
    showChatStage,
    syncActiveHeader,
    syncActiveRowHighlight,
    openGroupDialog,
    getLayout: () => layout,
    mutateLayout,
    onConversationActivated() {
      if (!isDesktop()) return;
      if (pendingNewGroupId && cur && cur.app && cur.id && !window.newChatUI?.isPreview?.(cur)) {
        const gid = pendingNewGroupId;
        pendingNewGroupId = '';
        syncNewGroupTargetBadge();
        mutateLayout({
          action: 'move_item',
          key: cur.app + ':' + cur.id,
          target_kind: 'group',
          target_id: gid,
          index: 0,
          meta: convMetaFor(cur),
        });
      }
      showChatStage();
      window.readingUI?.loadList?.(false, true);
    },
  };

  syncLayoutMode();
}

if (window.pageParts) pageParts.initialize('consoleUI', ['newChatUI', 'navigationUI', 'readingUI', 'interactionUI'], initializeConsoleUI);
else initializeConsoleUI();
