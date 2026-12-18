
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
      // Refocusing a recycled row after a list refresh must not open a stray tooltip.
      if (!row.matches(':hover, :focus-visible')) { hideRowPreview(); return; }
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

