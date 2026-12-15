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
  const REFRESH_SVG = Icons.svg('refresh-cw', {size: null, cls: 'icon'});
  const PLUS_SVG = Icons.svg('plus', {size: null, cls: 'icon'});
  const FOLDER_PLUS_SVG = Icons.svg('folder-plus', {size: null});
  const SEARCH_SVG = Icons.svg('search', {size: null, cls: 'console-search-icon'});
  const CHEV_DOWN_SVG = Icons.svg('chevron-down', {size: null});
  const MORE_SVG = Icons.svg('ellipsis', {size: null});
  const GRIP_SVG = Icons.svg('grip-vertical', {size: null});
  const PIN_SVG = Icons.svg('pin', {size: 13});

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
      chains: [],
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
    next = {...next};
    delete next.undo_token;
    delete next.undone;
    delete next.rows;
    const createdId = next.created_group_id;
    layout = {
      ...defaultLayout(),
      ...next,
      groups: Array.isArray(next.groups) ? next.groups : [],
      pinned: Array.isArray(next.pinned) ? next.pinned : [],
      chains: Array.isArray(next.chains) ? next.chains : [],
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

  let seenLayoutRevision = null;
  window.consoleLayoutRevision = rev => {
    if (!Number.isInteger(rev)) return;
    if (seenLayoutRevision === null) { seenLayoutRevision = rev; return; }
    if (rev === seenLayoutRevision) return;
    if (document.activeElement?.closest?.('#consoleSidebar input, #consoleSidebar textarea')) return;
    seenLayoutRevision = rev;
    fetchLayout();
  };

  const UNDO_BAR_MS = 6000, UNDO_DONE_MS = 2000, UNDO_FAIL_MS = 3000;
  const UNDO_BAR_ACTIONS = new Set(['move_item', 'unpin_item', 'undock_item', 'delete_group',
    'reorder_groups', 'reorder_projects', 'create_group']);
  let undoBar, undoLabel, undoButton, undoKey, undoFocus, undoRun, undoTimer;

  function runUndo() {
    if (!undoRun) return;
    const run = undoRun;
    undoRun = null;
    undoButton.disabled = true;
    run();
  }

  function hideUndoBar() {
    clearTimeout(undoTimer);
    undoRun = null;
    if (undoBar) undoBar.hidden = true;
  }

  function showUndoBar(text, run, ms = UNDO_BAR_MS) {
    clearTimeout(undoTimer);
    if (!undoBar) {
      const style = document.createElement('style');
      style.id = 'consoleUndoStyle';
      style.textContent = '.console-undo-bar{position:fixed;left:16px;bottom:16px;z-index:2147483000;display:flex;align-items:center;gap:10px;height:36px;padding:0 6px 0 12px;border-radius:8px;background:#2b2d31;color:#f3f4f6;font-size:13px;box-shadow:0 4px 16px rgba(0,0,0,.18)}.console-undo-bar[hidden]{display:none}[data-theme=dark] .console-undo-bar{background:#3a3d42}.console-undo-btn{border:0;background:none;color:inherit;font:inherit;font-weight:600;cursor:pointer;padding:4px 8px;border-radius:6px}.console-undo-btn:hover{background:rgba(255,255,255,.12)}.console-undo-btn:focus-visible{outline:2px solid #8ab4f8}.console-undo-btn[hidden],.console-undo-key[hidden]{display:none}.console-undo-key{color:#9ca3af;font-size:12px;padding-right:6px}';
      document.head.append(style);
      undoBar = document.createElement('div');
      undoBar.id = 'consoleUndoBar';
      undoBar.className = 'console-undo-bar';
      undoBar.hidden = true;
      undoBar.setAttribute('role', 'status');
      undoBar.setAttribute('aria-live', 'polite');
      undoBar.innerHTML = '<span class="console-undo-text"></span><button type="button" class="console-undo-btn" aria-keyshortcuts="Control+Z">撤销</button><span class="console-undo-key">Ctrl+Z</span>';
      [undoLabel, undoButton, undoKey] = undoBar.children;
      undoButton.onclick = runUndo;
      document.body.append(undoBar);
    }
    undoLabel.textContent = text;
    undoButton.hidden = undoKey.hidden = typeof run !== 'function';
    undoButton.disabled = false;
    undoRun = run;
    undoFocus = {el: document.activeElement, value: document.activeElement?.value};
    undoBar.hidden = false;
    undoTimer = setTimeout(hideUndoBar, ms);
  }

  function noteUndoBar(text, ms) {
    showUndoBar(text, null, ms);
  }

  window.consoleUndo = {show: showUndoBar, note: noteUndoBar, hide: hideUndoBar};
  document.addEventListener('keydown', e => {
    if (!undoRun || undoBar.hidden || e.defaultPrevented || e.isComposing) return;
    if (!(e.ctrlKey || e.metaKey) || e.shiftKey || e.altKey || e.key.toLowerCase() !== 'z') return;
    const a = document.activeElement;
    if ((a?.matches('input,textarea,select') || a?.isContentEditable) &&
        (a !== undoFocus.el || a.value !== undoFocus.value)) return;
    e.preventDefault();
    runUndo();
  });

  function undoText(payload, silentToast) {
    const {action, target_kind, target_id} = payload;
    if (!UNDO_BAR_ACTIONS.has(action)) return '';
    if (action === 'create_group' && !(Array.isArray(payload.items) && payload.items.length)) return '';
    if (silentToast) return silentToast;
    if (action === 'move_item') {
      const group = layout.groups.find(g => g.id === target_id);
      return {group: '已移入「' + (group?.name || '分组') + '」', pinned: '已置顶',
        ungrouped: '已移出分组', parent: '已挂到「' + (layout.meta_cache[target_id]?.title || '另一条对话') + '」下'}[target_kind] || '';
    }
    return {unpin_item: '已取消置顶', undock_item: '已解除挂靠', delete_group: '已解散分组',
      reorder_groups: '已调整分组顺序', reorder_projects: '已调整项目顺序',
      create_group: '已新建分组「' + payload.name + '」'}[action];
  }

  async function undoLayout(token) {
    try {
      cacheLayoutLocally(await api('/api/console/layout/undo', {undo_token: token}));
      if (isDesktop()) {
        renderConvs();
        applyProjectOrderToTree();
        syncActiveHeader();
      }
      noteUndoBar('已撤销', UNDO_DONE_MS);
    } catch (e) {
      noteUndoBar(e.message || '撤销失败', UNDO_FAIL_MS);
    }
  }

  const DEVICE_ID_KEY = 'lbr_console_device_id', DEVICE_SAVE_MS = 800;
  const DEVICE_FIELDS = ['left_width', 'right_width', 'view', 'theme', 'row_height'];
  const ROWS_KEY = 'teleply.console.rows';
  root.dataset.consoleRows = 'standard';
  try {
    if (localStorage.getItem(ROWS_KEY) === '28') root.dataset.consoleRows = 'compact';
  } catch {}

  function applyRowHeight(h) {
    root.dataset.consoleRows = h === 28 ? 'compact' : 'standard';
    try { localStorage.setItem(ROWS_KEY, String(h)); } catch {}
  }
  let deviceState = {}, devicePending = {}, deviceTimer = 0, deviceLoaded = false, deviceStarted = false;

  function deviceId() {
    if (['127.0.0.1', 'localhost', '[::1]'].includes(location.hostname)) return 'desktop';
    let id = localStorage.getItem(DEVICE_ID_KEY);
    if (!/^web_[0-9a-f]{12}$/.test(id)) {
      const bytes = crypto.getRandomValues(new Uint8Array(6));
      id = 'web_' + Array.from(bytes, b => b.toString(16).padStart(2, '0')).join('');
      localStorage.setItem(DEVICE_ID_KEY, id);
    }
    return id;
  }

  function saveDeviceLayout(changes) {
    if (!isDesktop() || !deviceLoaded) return;
    for (const [k, v] of Object.entries(changes)) {
      if (JSON.stringify(deviceState[k]) === JSON.stringify(v)) continue;
      devicePending[k] = deviceState[k] = v;
    }
    if (Object.keys(devicePending).length) {
      clearTimeout(deviceTimer);
      deviceTimer = setTimeout(flushDeviceLayout, DEVICE_SAVE_MS);
    }
  }

  async function flushDeviceLayout() {
    const changes = devicePending;
    devicePending = {};
    try { await api('/api/console/layout/device', {device: deviceId(), layout: changes}); } catch (e) {}
  }

  const validWidth = (w, min, max) => Number.isInteger(w) && w >= min && w <= max;
  const validTheme = theme => ['system', 'light', 'dark'].includes(theme);
  const validView = view => ['recent', 'projects'].includes(view);

  function localDeviceValues() {
    const values = {};
    const left = Number(localStorage.getItem(SIDEBAR_W_KEY));
    const right = Number(localStorage.getItem(AUX_W_KEY));
    const view = localStorage.getItem(SIDEBAR_VIEW_KEY);
    const theme = localStorage.getItem('teleply.theme.v1');
    if (validWidth(left, MIN_W, MAX_W)) values.left_width = left;
    if (validWidth(right, AUX_MIN_W, AUX_MAX_W)) values.right_width = right;
    if (validView(view)) values.view = view;
    const rows = Number(localStorage.getItem(ROWS_KEY));
    if ([28, 32].includes(rows)) values.row_height = rows;
    if (validTheme(theme)) values.theme = theme;
    return values;
  }

  async function loadDeviceLayout() {
    if (!isDesktop() || deviceStarted) return;
    deviceStarted = true;
    let saved;
    try {
      saved = (await api('/api/console/layout/device?device=' + encodeURIComponent(deviceId()))).layout || {};
    } catch (e) {
      deviceLoaded = true;
      return;
    }
    deviceState = {...saved};
    const {left_width, right_width, view, theme} = saved;
    if (validWidth(left_width, MIN_W, MAX_W)) {
      localStorage.setItem(SIDEBAR_W_KEY, left_width);
      root.style.setProperty('--console-sidebar-w', left_width + 'px');
    }
    if (validWidth(right_width, AUX_MIN_W, AUX_MAX_W)) {
      localStorage.setItem(AUX_W_KEY, right_width);
      root.style.setProperty('--console-aux-w', right_width + 'px');
    }
    if (validView(view) && view !== sidebarView) applySidebarView(view);
    if (validTheme(theme) && theme !== window.TeleplyTheme?.get()) window.TeleplyTheme?.set(theme);
    if ([28, 32].includes(saved.row_height)) applyRowHeight(saved.row_height);
    deviceLoaded = true;
    const local = localDeviceValues();
    const missing = {};
    for (const k of DEVICE_FIELDS) {
      if (saved[k] === undefined && local[k] !== undefined) missing[k] = local[k];
    }
    saveDeviceLayout(missing);
  }

  addEventListener('teleply-theme-change', e => saveDeviceLayout({theme: e.detail?.mode}));
  window.consoleDevice = {id: deviceId, get: k => deviceState[k], save: saveDeviceLayout,
    setRowHeight(h) {
      if (![28, 32].includes(h)) return;
      applyRowHeight(h);
      saveDeviceLayout({row_height: h});
    }
  };


  async function mutateLayout(payload, silentToast = '') {
    try {
      const updated = await api('/api/console/layout', payload);
      const createdId = cacheLayoutLocally(updated);
      if (isDesktop()) {
        renderConvs();
        applyProjectOrderToTree();
        syncActiveHeader();
      }
      const token = updated?.undo_token;
      const text = token ? undoText(payload, silentToast) : '';
      if (text) showUndoBar(text, () => undoLayout(token));
      else if (silentToast) toast(silentToast);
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
