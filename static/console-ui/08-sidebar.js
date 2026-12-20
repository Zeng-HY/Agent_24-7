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
    head.append(el('b', '', existingGroup ? '编辑分组' : '新建分组'));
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
    const nameError = el('div', 'console-field-error', '请输入分组名称，或选一个文件夹');
    nameError.id = 'consoleGroupNameError';
    nameError.hidden = true;
    nameInput.oninput = () => { nameError.hidden = true; };
    nameField.append(nameInput, nameError);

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
    folderField.append(el('label', 'console-field-label', '文件夹（可选）'));
    const folderInput = el('input', 'console-dialog-input');
    folderInput.id = 'consoleGroupFolderInput';
    folderInput.type = 'text';
    folderInput.placeholder = '例如：D:\\Projects\\my-app';
    folderInput.value = existingGroup?.folder || initialConv?.cwd || currentFolderForNew() || '';
    const folderRow = el('div', 'console-folder-row');
    folderRow.append(folderInput);
    if (window.filesUI?.hasPicker?.()) {
      const pickBtn = el('button', 'tp-button', '选择文件夹…');
      pickBtn.id = 'consoleGroupFolderPick';
      pickBtn.type = 'button';
      pickBtn.onclick = () => filesUI.pickNative('folder', folderInput.value.trim(), () => d.open,
        entries => {
          const path = entries?.[0]?.path;
          if (path) {
            folderInput.value = path;
            folderInput.dispatchEvent(new Event('input'));
          }
          folderInput.focus();
        },
        'group-dialog', () => { pickBtn.disabled = !!filesUI.picking?.('group-dialog'); });
      folderRow.append(pickBtn);
    }
    folderField.append(folderRow);

    const checkRow = el('label', 'console-check-row');
    const check = el('input');
    check.type = 'checkbox';
    check.id = 'consoleGroupDefaultFolder';
    check.checked = existingGroup?.default_folder_for_new !== false;
    check.disabled = !folderInput.value.trim();
    folderInput.oninput = () => {
      if (check.disabled && folderInput.value.trim() && !existingGroup) check.checked = true;
      check.disabled = !folderInput.value.trim();
    };
    checkRow.append(check, '在这个分组里新建对话时，默认用这个文件夹');
    const agentField = el('label', 'console-field-label', '默认助手');
    const agent = el('select', 'console-dialog-input');
    agent.id = 'consoleGroupDefaultAgent';
    agent.add(new Option('跟随上次', ''));
    for (const a of Agents.list().filter(a => Agents.can(a.id, 'new'))) {
      agent.add(new Option(Agents.name(a.id), a.id));
    }
    agent.value = existingGroup?.default_agent || '';
    agentField.append(agent);
    const note = el('div', 'console-dialog-note', '分组只存在遥应里，不会移动或改动各家软件里的对话');
    note.style.cssText = 'font-size:12px;color:var(--muted,gray)';
    body.append(nameField, colorField, folderField, checkRow, agentField, note);

    const foot = el('div', 'console-dialog-foot');
    const cancelBtn = el('button', 'tp-button', '取消');
    cancelBtn.type = 'button';
    cancelBtn.onclick = () => d.close();
    const saveBtn = el('button', 'tp-button primary', existingGroup ? '保存' : '创建分组');
    saveBtn.id = 'consoleGroupSaveBtn';
    saveBtn.type = 'button';

    const submit = async () => {
      if (saveBtn.disabled) return;
      const folder = folderInput.value.trim();
      const name = nameInput.value.trim() || folder.replace(/[\\/]+$/, '').split(/[\\/]/).pop();
      if (!name) {
        nameError.hidden = false;
        nameInput.focus();
        return;
      }
      saveBtn.disabled = true;
      const folderDefault = folder ? {default_folder_for_new: check.checked} : {};
      let res;
      if (existingGroup) {
        res = await mutateLayout({
          action: 'rename_group',
          group_id: existingGroup.id,
          name,
          color: pickedColor,
          folder,
        }, '分组已更新');
        if (res.ok && (agent.value !== (existingGroup.default_agent || '') ||
            (folder && check.checked !== (existingGroup.default_folder_for_new !== false)))) {
          res = await mutateLayout({action: 'set_group_defaults', group_id: existingGroup.id,
            default_agent: agent.value, ...folderDefault});
        }
      } else {
        const initKey = initialConv ? (initialConv.app + ':' + initialConv.id) : '';
        res = await mutateLayout({
          action: 'create_group',
          name,
          color: pickedColor,
          folder,
          ...folderDefault,
          ...(agent.value ? {default_agent: agent.value} : {}),
          ...(initKey ? {items: [initKey], metas: {[initKey]: convMetaFor(initialConv)}} : {}),
        }, initKey ? '已创建分组并挂靠对话' : '已创建分组「' + name + '」');
      }
      saveBtn.disabled = false;
      if (res.ok) {
        d.close();
        if (!existingGroup && monoList()) selectDeskView('groups');
      }
    };

    saveBtn.onclick = submit;
    nameInput.addEventListener('keydown', e => {
      if (e.key === 'Enter' && !e.isComposing) { e.preventDefault(); submit(); }
    });
    [folderInput, agent].forEach(field => field.addEventListener('keydown', e => {
      if (e.key === 'Enter' && !e.isComposing) { e.preventDefault(); submit(); }
    }));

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
  function addMenuButton(container, label, onClick, {pressed = null, danger = false, icon = ''} = {}) {
    const b = el('button', danger ? 'console-menu-danger' : '', label);
    if (icon) b.replaceChildren(Icons.el(icon, {size: 16}), el('span', 'menu-label', label));
    b.type = 'button';
    if (pressed !== null) b.setAttribute('aria-pressed', String(!!pressed));
    b.onclick = () => {
      dismissOverlays();
      onClick();
    };
    container.append(b);
    return b;
  }

  function openConvRowMenu(c, anchorNode, {open} = {}) {
    const key = c.app + ':' + c.id;
    const target = c.chain ? c.chain.latest : c;
    const inChain = chainByKey.has(key);
    const isPinned = (layout.pinned || []).includes(key);
    const curGroup = groupForConvKey(key);
    const curParent = layout.docked?.[key] || '';

    rowMenuBox.replaceChildren();

    const curKey = cur ? cur.app + ':' + cur.id : '';
    addMenuButton(rowMenuBox, c.chain ? '打开最新一段' : '打开', () => open ? open() : window.openConv({...c}), {icon: 'message-square'});
    if (c.chain) addMenuButton(rowMenuBox, chainIsOpen(c.chain) ? '收起各段' : '展开各段', () => toggleChain(c.chain), {icon: 'chevron-right'});
    addMenuButton(rowMenuBox, '在右栏打开', () => {
      openSideChatTab({parentConv: cur ? {...cur} : null, sideConv: {...target}});
    }, {icon: 'panel-right-open'});
    if (window.consoleWall) addMenuButton(rowMenuBox, consoleWall.has(target) ? '定位到分屏' : '加入分屏', () => consoleWall.add(target), {icon: 'columns-2'});
    rowMenuBox.append(el('div', 'agent-switch-divider'));
    if (cur && key !== curKey && typeof window.referencesUI?.addChat === 'function') {
      addMenuButton(rowMenuBox, '引用到当前草稿', () => referencesUI.addChat(cur, target), {icon: 'message-square-quote'});
    }
    if (!inChain && cur && key !== curKey && curParent !== curKey && !layout.docked?.[curKey] && !isDescendantOf(curKey, key)) {
      addMenuButton(rowMenuBox, '挂到当前对话下', () => mutateLayout({action: 'move_item', key,
        target_kind: 'parent', target_id: curKey, meta: convMetaFor(c), parent_meta: convMetaFor(cur)}), {icon: 'git-branch'});
    }
    if (!inChain) addMenuButton(rowMenuBox, '挂到另一条对话下…', () => openDockParentDialog(c), {icon: 'link'});

    if (curParent) {
      addMenuButton(rowMenuBox, '解除挂靠', () => {
        mutateLayout({action: 'undock_item', key}, '已解除挂靠');
      }, {icon: 'unlink'});
    }
    if (monoList() && window.deskMemory?.edit) {
      addMenuButton(rowMenuBox, '修改本地短标题', () => window.deskMemory?.edit?.(target), {icon: 'pencil'});
    }
    if (Agents.can(c.app, 'rename') && !c.chain && !c.kind) {
      addMenuButton(rowMenuBox, '重命名', () => startConvRename(c, anchorNode.closest('.conv') ||
        document.querySelector('#convList .conv[data-key="' + CSS.escape(key) + '"]')), {icon: 'pencil'});
    }
    rowMenuBox.append(el('div', 'agent-switch-divider'));
    addMenuButton(rowMenuBox, isPinned ? '取消置顶' : '置顶', () => {
      if (isPinned) mutateLayout({action: 'unpin_item', key}, '已取消置顶');
      else mutateLayout({action: 'move_item', key, target_kind: 'pinned', index: 0, meta: convMetaFor(c)}, '已置顶');
    }, {icon: isPinned ? 'pin-off' : 'pin'});

    if ((layout.groups || []).length) {
      rowMenuBox.append(el('div', 'console-menu-head', '移到分组'));
      for (const g of layout.groups) {
        const inThis = curGroup?.id === g.id;
        addMenuButton(rowMenuBox, g.name, () => {
          if (inThis) mutateLayout({action: 'move_item', key, target_kind: 'ungrouped'}, '已移出分组');
          else mutateLayout({action: 'move_item', key, target_kind: 'group', target_id: g.id, meta: convMetaFor(c)}, '已移入「' + g.name + '」');
        }, {pressed: inThis, icon: 'folder-input'});
      }
    }

    addMenuButton(rowMenuBox, '新建分组…', () => openGroupDialog(null, c), {icon: 'folder-plus'});

    rowMenuBox.append(el('div', 'agent-switch-divider'));
    if (Agents.can(c.app, 'open')) {
      addMenuButton(rowMenuBox, '在 ' + Agents.name(c.app) + ' 里打开', () =>
        api('/api/agents/' + encodeURIComponent(c.app) + '/open', {id: c.id})
          .catch(e => toast(e.message || '打不开原软件', true)), {icon: 'external-link'});
    }
    const restore=hiddenInList(convKey(target));
    const visibility=addMenuButton(rowMenuBox, restore?'恢复到列表':'从列表移除', () =>
      restore?restoreToList(convKey(target)):removeFromList(target), {icon:restore?'refresh-cw':'x'});
    visibility.title=restore?'重新在本机侧栏显示':'只隐藏本机侧栏入口，保留原对话和分组';
    const conversationId = String(c.id ?? '');
    if (conversationId && !c.group) {
      const copy = addMenuButton(rowMenuBox, '复制对话 ID', () =>
        window.readingUI.copyText(conversationId, () => toast('已复制对话 ID')), {icon: 'copy'});
      copy.title = 'Copy conversation ID';
    }
    if (c.cwd || c.folder) {
      addMenuButton(rowMenuBox, '在此目录新建对话', () => {
        openSameDirNew(c.app, false, curGroup?.id || '', c.cwd || '');
      }, {icon: 'square-pen'});
    }

    if (curGroup && !curParent) {
      rowMenuBox.append(el('div', 'agent-switch-divider'));
      addMenuButton(rowMenuBox, '移出「' + curGroup.name + '」', () => {
        mutateLayout({action: 'move_item', key, target_kind: 'ungrouped'}, '已移回默认列表');
      }, {icon: 'folder-output'});
    }

    openSheet(rowMenu.id, anchorNode);
  }

  // Project rows are re-created when the tree refreshes. Use the clicked
  // row's conversation, including branches, rather than the active chat.
  function projectConversationMenu(e) {
    const row = e.target.closest?.('.tree-row[data-id]');
    const target = row?._consoleConversation;
    if (!isDesktop()) return;
    if (target?.id && !target.group) {
      e.preventDefault();
      openConvRowMenu(target, row);
      return;
    }
    const projectRow = e.target.closest?.('.tree-proj');
    const p = projectRow?._consoleProject;
    if (!p) return;
    e.preventDefault();
    rowMenuBox.replaceChildren();
    addMenuButton(rowMenuBox, '在这里新建对话', () => window.newChatUI?.open({
      app: p.app, folder: p.folder, projectless: p.projectless, name: p.name,
    }), {icon: 'square-pen'});
    openSheet(rowMenu.id, projectRow);
  }
  projectHost.addEventListener('click', e=>{
    if(Date.now()<suppressClickUntil){e.preventDefault();e.stopImmediatePropagation();}
  },true);
  projectHost.addEventListener('contextmenu', projectConversationMenu);
  projectHost.addEventListener('keydown', e => {
    if (e.key === 'ContextMenu' || (e.shiftKey && e.key === 'F10')) projectConversationMenu(e);
  });

  function groupNewTarget(g) {
    return {
      app: Agents.ids().includes(g.default_agent) ? g.default_agent : cur?.app || Agents.ids()[0],
      folder: g.default_folder_for_new === false ? '' : g.folder || '',
    };
  }

  function groupHead(g) {
    return document.querySelector('.console-group-head[data-group-id="' + CSS.escape(g.id) + '"]');
  }

  async function moveGroup(g, delta) {
    const ids = layout.groups.map(group => group.id);
    const from = ids.indexOf(g.id);
    const to = from + delta;
    if (from < 0 || to < 0 || to >= ids.length) return;
    [ids[from], ids[to]] = [ids[to], ids[from]];
    await mutateLayout({action: 'reorder_groups', group_ids: ids});
    groupHead(g)?.focus();
  }

  function startConvRename(c, row) {
    const label = row?.querySelector('.ct');
    if (!label) return;
    const field = el('input', 'console-conv-rename');
    field.value = c.title || '';
    field.maxLength = 80;
    let finished = false;
    const finish = async save => {
      if (finished) return;
      finished = true;
      const title = field.value.trim();
      field.replaceWith(label);
      if (!save || !title || title === c.title) {
        renderConvs();
        return;
      }
      try {
        const result = await api('/api/chat/rename', {app: c.app, id: c.id, title}, 60000);
        c.title = result.title || title;
        label.textContent = c.title;
        renderConvs();
        toast('已改名');
        window.sidebarUI?.load?.(true);
      } catch (e) {
        toast('没改名：' + e.message, true);
        renderConvs();
      }
    };
    field.onkeydown = e => {
      e.stopPropagation();
      if (!e.isComposing && (e.key === 'Enter' || e.key === 'Escape')) {
        e.preventDefault();
        finish(e.key === 'Enter');
      }
    };
    field.onclick = field.onpointerdown = e => e.stopPropagation();
    field.onblur = () => finish(true);
    label.replaceWith(field);
    field.focus();
    field.select();
  }

  function startGroupRename(g) {
    const title = groupHead(g)?.querySelector('.console-group-title');
    if (!title) return;
    const field = el('input', 'console-group-rename');
    field.value = g.name;
    field.maxLength = 60;
    let finished = false;
    const finish = async save => {
      if (finished) return;
      finished = true;
      const name = field.value.trim();
      if (save && name && name !== g.name) await mutateLayout({action: 'rename_group', group_id: g.id, name});
      if (field.isConnected) renderConvs();
      groupHead(g)?.focus();
    };
    field.onkeydown = e => {
      e.stopPropagation();
      if (!e.isComposing && (e.key === 'Escape' || e.key === 'Enter')) {
        e.preventDefault();
        finish(e.key === 'Enter');
      }
    };
    field.onclick = field.onpointerdown = e => e.stopPropagation();
    field.onblur = () => finish(true);
    title.replaceWith(field);
    field.focus();
    field.select();
  }

  async function collapseAllGroups() {
    for (const g of layout.groups || []) {
      if (!g.collapsed) await mutateLayout({action: 'toggle_group', group_id: g.id, collapsed: true});
    }
    if (layout.pinned?.length && !layout.pinned_collapsed) {
      await mutateLayout({action: 'toggle_group', group_id: '__pinned__', collapsed: true});
    }
  }

  $('convList').addEventListener('contextmenu', e => {
    if (!isDesktop() || e.target.closest('.conv,.console-group-head,.console-sec-head,button,input')) return;
    e.preventDefault();
    rowMenuBox.replaceChildren();
    addMenuButton(rowMenuBox, '新建对话', () => openSameDirNew(cur?.app || Agents.ids()[0], false, ''), {icon: 'square-pen'});
    addMenuButton(rowMenuBox, '新建分组…', () => openGroupDialog(), {icon: 'folder-plus'});
    rowMenuBox.append(el('div', 'console-menu-head', '视图'));
    if (monoList()) addMenuButton(rowMenuBox, '最近活动', () => selectDeskView('opened'), {pressed: deskView() === 'opened', icon: 'clock'});
    addMenuButton(rowMenuBox, '按分组看', () => selectDeskView('groups'), {pressed: deskView() === 'groups', icon: 'menu'});
    addMenuButton(rowMenuBox, '按文件夹看', () => applySidebarView('projects'), {pressed: sidebarView === 'projects', icon: 'folder'});
    addMenuButton(rowMenuBox, '全部折叠', collapseAllGroups, {icon: 'chevron-right'});
    openSheet(rowMenu.id, e.target);
  });

  function openGroupHeaderMenu(g, anchorNode) {
    groupMenuBox.replaceChildren();
    addMenuButton(groupMenuBox, '在这里新建对话', () => {
      const t = groupNewTarget(g);
      openSameDirNew(t.app, false, g.id, t.folder);
    }, {icon: 'square-pen'});
    addMenuButton(groupMenuBox, '重命名', () => startGroupRename(g), {icon: 'pencil'});
    groupMenuBox.append(el('div', 'console-menu-head', '颜色'));
    for (const [cid, hex, name] of GROUP_COLORS) {
      const button = addMenuButton(groupMenuBox, name, () => mutateLayout({action: 'rename_group', group_id: g.id, color: cid}),
        {pressed: cid === (g.color || 'blue'), icon: 'square'});
      button.querySelector('.tp-ico').style.color = hex;
    }
    addMenuButton(groupMenuBox, '文件夹和默认设置…', () => openGroupDialog(g), {icon: 'folder'});

    groupMenuBox.append(el('div', 'agent-switch-divider'));
    groupMenuBox.append(el('div', 'console-menu-head', '组内排序'));
    addMenuButton(groupMenuBox, '手动', () => {
      mutateLayout({action: 'set_group_sort', group_id: g.id, sort: 'manual'});
    }, {pressed: (g.sort || 'manual') === 'manual', icon: 'grip-vertical'});
    addMenuButton(groupMenuBox, '最近活动', () => {
      mutateLayout({action: 'set_group_sort', group_id: g.id, sort: 'updated'});
    }, {pressed: g.sort === 'updated', icon: 'clock'});

    addMenuButton(groupMenuBox, g.collapsed ? '展开' : '折叠', () =>
      mutateLayout({action: 'toggle_group', group_id: g.id, collapsed: !g.collapsed}),
      {icon: g.collapsed ? 'chevron-down' : 'chevron-right'});
    const idx = layout.groups.findIndex(x => x.id === g.id);
    if (idx > 0) addMenuButton(groupMenuBox, '上移', () => moveGroup(g, -1), {icon: 'arrow-up'});
    if (idx >= 0 && idx < layout.groups.length - 1) addMenuButton(groupMenuBox, '下移', () => moveGroup(g, 1), {icon: 'arrow-down'});

    groupMenuBox.append(el('div', 'agent-switch-divider'));
    addMenuButton(groupMenuBox, '解散分组（对话保留）', async () => {
      if (await askConfirm('确定解散分组「' + g.name + '」吗？组内的对话不会被删除，只会回到默认列表。')) {
        mutateLayout({action: 'delete_group', group_id: g.id}, '已解散分组');
      }
    }, {danger: true, icon: 'ungroup'});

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

  const recentViewKey = 'teleply.desk.recentView';
  let recentView = 'opened';
  try { if (localStorage.getItem(recentViewKey) === 'groups') recentView = 'groups'; } catch (_) {}
  const monoList = () => root.dataset.consoleDesign === 'mono';
  const rowTitle = c => (monoList() && window.deskMemory?.title?.(c)) || c.title || '无标题对话';
  function deskView() {
    if (sidebarView === 'projects') return 'projects';
    return monoList() ? recentView : 'groups';
  }
  function selectDeskView(view) {
    if (!['opened', 'groups', 'projects'].includes(view)) return;
    if (monoList() && view !== 'projects') {
      recentView = view;
      try { localStorage.setItem(recentViewKey, view); } catch (_) {}
    }
    applySidebarView(view === 'projects' ? 'projects' : 'recent', true);
  }
  let hasOutsideSelection = false;
  function showVisit(c) {
    if (!monoList() || deskView() !== 'opened' || !c?.id || !matchesAppFilter(c)) return;
    const key = convKey(c);
    // A search hit can be outside the loaded pages. Keep it reachable without
    // turning an ordinary click into activity or retaining a previous search hit.
    if ($('convList')?.querySelector('.conv[data-key="' + CSS.escape(key) + '"]') &&
        !hasOutsideSelection) return;
    renderConvs();
  }
  window.deskViews = {get: deskView, select: selectDeskView, showVisit};

  // Device-local presentation only. Never mutate a source transcript, group
  // membership, pinned IDs or parent links when hiding or sorting ordinary rows.
  const arrangementKey='teleply.sidebar.arrangement.v1';
  const readArrangement=()=>{
    try{
      const value=JSON.parse(localStorage.getItem(arrangementKey)||'{}');
      const orders=Object.entries(value.orders||{}).filter(([,v])=>Array.isArray(v));
      const removed=(value.removed||[]).filter(c=>typeof c?.app==='string' && typeof c.id==='string');
      return {orders:new Map(orders),removed:new Map(removed.map(c=>[convKey(c),c]))};
    }catch{return {orders:new Map(),removed:new Map()};}
  };
  const arrangement=readArrangement();
  const hiddenInList=k=>isDesktop() && arrangement.removed.has(k);
  const orderScope=()=>deskView()==='opened'?'opened':'others';
  const projectKeyForRow=r=>r?.closest('.tree-group[data-key^="p:"]')?.dataset.key;
  function persistArrangement(){
    try{
      localStorage.setItem(arrangementKey,JSON.stringify({
        orders:Object.fromEntries(arrangement.orders),removed:[...arrangement.removed.values()]
      }));
    }catch{return false;}
    return true;
  }
  function refreshArrangement(){
    const saved=persistArrangement();
    renderConvs();
    if(sidebarView==='projects'){window.sidebarUI?.render();applyProjectOrderToTree();}
    if(!saved)toast('本机存储不可用，更改只在当前窗口有效',true);
  }
  function applyOrder(rows,scope){
    const order=arrangement.orders.get(scope);
    if(!order?.length)return rows;
    const ranks=new Map(order.map((k,i)=>[k,i]));
    const compare = (a,b) => (ranks.get(convKey(a))??Infinity) - (ranks.get(convKey(b))??Infinity);
    if (scope !== 'opened') return [...rows].sort(compare);
    // Preserve the order of rows the user arranged. An unseen conversation
    // occupies its own chronological slot instead of falling behind every saved row.
    const arranged = c => ranks.has(convKey(c));
    const known = rows.filter(arranged).sort(compare);
    let index = 0;
    return rows.map(c => arranged(c) ? known[index++] : c);
  }
  function setListOrder(scope,keys){
    if(keys.length)arrangement.orders.set(scope,keys);
    else arrangement.orders.delete(scope);
    refreshArrangement();
  }
  function reorderRows(scope,source,target,before,visible){
    const old=arrangement.orders.get(scope)||[];
    const ids=[...new Set(visible)];
    if(source===target||!ids.includes(source)||!ids.includes(target))return;
    const sorted=ids.filter(k=>k!==source);
    sorted.splice(sorted.indexOf(target)+(before?0:1),0,source);
    if(ids.every((k,i)=>k===sorted[i]))return;
    // Filtering must not disturb the slots occupied by other apps or hidden rows.
    const all=[...new Set([...old,...ids])], included=new Set(ids);
    let i=0;
    setListOrder(scope,all.map(k=>included.has(k)?sorted[i++]:k));
    showUndoBar('已调整列表顺序',()=>{setListOrder(scope,old);hideUndoBar();});
  }
  function resetOrdering(){
    const old=new Map(arrangement.orders);
    arrangement.orders.clear();
    refreshArrangement();
    showUndoBar('已恢复自动排序',()=>{arrangement.orders=old;refreshArrangement();hideUndoBar();});
  }
  function ordinaryKeys(){
    return [...$('convList').querySelectorAll(':scope > .console-conv-row[data-zone="ungrouped"]:not(.conv-group)')].map(r=>r.dataset.key);
  }
  function removeFromList(c){
    const name=rowTitle(c),key=convKey(c);
    if(hiddenInList(key))return;
    arrangement.removed.set(key,{app:c.app,id:c.id,title:c.title||name,folder:c.folder||''});
    refreshArrangement();
    showUndoBar('已从列表移除，对话仍保留',()=>{restoreToList(key);hideUndoBar();},7000);
  }
  function restoreToList(key){
    arrangement.removed.delete(key);
    refreshArrangement();
  }
  function showRemoved(){
    const dialog=el('dialog','console-dialog desk-removed-dialog');
    const heading=el('div','console-dialog-head');
    dialog.setAttribute('aria-label','已移除的对话');
    const close=el('button','icon-btn');
    close.type='button';close.setAttribute('aria-label','关闭');close.append(Icons.el('x'));
    close.onclick=()=>dialog.close();
    heading.append(el('b','','已移除的对话'),close);
    const body=el('div','console-dialog-body');
    const note=el('p','setting-note','只对这台电脑的侧栏隐藏。原对话、分组和挂靠仍然保留。');
    const input=el('input','console-dialog-input');
    input.type='search';input.placeholder='查找已移除的对话';input.setAttribute('aria-label',input.placeholder);
    const rows=el('div','desk-removed-list');
    const draw=()=>{
      const needle=input.value.trim().toLowerCase();
      rows.replaceChildren();
      for(const [key,c] of [...arrangement.removed].reverse()){
        const label=rowTitle(c);
        if(![label,c.title,c.folder,Agents.name(c.app)].join(' ').toLowerCase().includes(needle))continue;
        const row=el('div','desk-removed-item'),name=el('span','',label);
        name.title=c.title;
        row.insertAdjacentHTML('afterbegin',Agents.icon(c.app));
        const restore=el('button','tp-button','恢复');
        restore.onclick=()=>{
          restoreToList(key);hideUndoBar();draw();
          if(!arrangement.removed.size)dialog.close();else input.focus();
        };
        row.append(name,restore);rows.append(row);
      }
      if(!rows.childElementCount)rows.append(el('p','hint',needle?'没有匹配的对话':'没有已移除的对话'));
    };
    input.oninput=draw;draw();body.append(note,input,rows);dialog.append(heading,body);
    dialog.addEventListener('close',()=>dialog.remove(),{once:true});
    document.body.append(dialog);dialog.showModal();input.focus();
  }
  window.deskArrangement={hidden:hiddenInList,applyOrder,showRemoved,resetOrdering,
    removed:()=>[...arrangement.removed.values()],manual:()=>!!arrangement.orders.size};


  function hiddenOpenedChild(c, visibleKeys) {
    return visibleKeys && (visibleKeys.has(convKey(c)) || !matchesAppFilter(c) ||
      window.interactionUI?.list?.([c]).length === 0);
  }

  function buildDesktopConvRow(c, {zone = 'ungrouped', groupId = '', parentConv = null, manualChild = false, chainSegment = false, branchSummary = null, onToggleBranches = null} = {}) {
    const key = c.app + ':' + c.id;
    const isChild = !!parentConv;
    const isLive = c.status === 'running' || c.status === 'waiting';
    const row = el('div', 'conv console-conv-row' + (isChild ? ' is-child conv-child' : c.group ? ' conv-group' : '') + (isLive ? ' is-live' : ''));
    row.dataset.key = key;
    row.dataset.zone = zone;
    if (c.chain) { row.classList.add('console-chain-row'); row.dataset.chainId = c.chain.chain_id; }
    row.tabIndex = 0;
    row.setAttribute('aria-label', [c.chain && ('接力链 ' + c.chain.segs.length + ' 段'), Agents.name(c.app), rowTitle(c), isLive && (c.status === 'waiting' ? '等待处理' : '运行中')].filter(Boolean).join('，'));
    rowPreviews.set(row, c);
    if (groupId) row.dataset.groupId = groupId;
    if (manualChild) row.dataset.manualDocked = '1';

    // Left Column: Crisp Brand Icon Avatar + Live Status Dot
    const avatar = el('span', 'console-row-avatar');
    if (c.chain) {
      const apps = chainApps(c.chain);
      avatar.classList.add('console-chain-avatar');
      avatar.title = apps.map(a => Agents.name(a)).join(' → ');
      avatar.innerHTML = '<span class="console-chain-icons" aria-hidden="true">' + apps.map(a => Agents.icon(a)).join('<span class="console-chain-sep">›</span>') + '</span>';
    } else {
      avatar.title = Agents.name(c.app);
      avatar.insertAdjacentHTML('afterbegin', Agents.icon(c.app));
    }
    let statusDot;
    if (isLive) {
      const dot = el('span', 'console-avatar-dot' + (c.status === 'waiting' ? ' waiting' : ''));
      dot.title = c.status === 'waiting' ? '等待处理' : '运行中';
      if (monoList()) statusDot = dot;
      else avatar.append(dot);
    }

    // Right Column: Title + Time/Menu, Status/Folder + Unified Branch Pill, Calm Preview
    const body = el('div', 'console-row-main');
    const l1 = el('div', 'c1');
    if (chainSegment) {
      l1.append(el('span', 'console-child-tag kind-relay', '接力'));
    } else if (isChild) {
      const effectiveKind = manualChild && !c.kind ? 'manual' : (c.kind || 'side_chat');
      const kindMeta = CHILD_KIND_META[effectiveKind] || CHILD_KIND_META.side_chat;
      l1.append(el('span', 'console-child-tag ' + kindMeta.cls, kindMeta.tag));
    }
    const title = el('span', 'ct', rowTitle(c));
    if (monoList() && root.dataset.consoleSummary === '1') title.title = c.title || '';
    l1.append(title);
    if (statusDot) l1.append(statusDot);
    const singleLine = root.dataset.consoleSkin === 'glass' && root.dataset.consoleSummary !== '1';
    if (!monoList() && singleLine && c.status === 'waiting') l1.append(el('span', 'console-meta-status waiting', '待处理'));
    else if (!monoList() && c.updated && !(singleLine && (branchSummary || c.chain))) {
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
        openConvRowMenu(c, moreBtn, {open: () => activate(null)});
      };
      l1.append(moreBtn);
    }

    if (!isChild) {
      const l2 = el('div', 'c2');
      if (!monoList() && c.status === 'running') {
        l2.append(el('span', 'console-meta-status running', '运行中'));
      } else if (!monoList() && c.status === 'waiting') {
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

      if (c.chain) {
        const open = chainIsOpen(c.chain);
        const pill = el('button', 'console-dock-pill console-chain-pill' + (open ? ' is-open' : ''));
        pill.type = 'button';
        pill.setAttribute('aria-expanded', String(open));
        pill.title = open ? '收起各段' : '展开各段';
        const caret = el('span', 'console-chain-caret');
        caret.innerHTML = Icons.svg('chevron-right', {size: 12});
        pill.append(caret, el('span', '', c.chain.segs.length + ' 段'));
        pill.onclick = e => { e.stopPropagation(); toggleChain(c.chain); };
        if (singleLine) l1.append(pill); else l2.append(pill);
      }
      if (branchSummary && branchSummary.total > 0) {
        const pill = el(onToggleBranches ? 'button' : 'span', 'console-dock-pill console-branch-pill' + (branchSummary.open ? ' is-open' : '') + (branchSummary.running > 0 ? ' has-running' : ''));
        if (onToggleBranches) {
          pill.type = 'button';
          pill.setAttribute('aria-expanded', String(!!branchSummary.open));
        }
        pill.title = (onToggleBranches ? (branchSummary.open ? '收起' : '展开') : '') + branchSummary.label;
        if (branchSummary.running > 0) {
          pill.append(el('span', 'console-branch-pill-dot'));
        }
        const caret=el('span','console-branch-caret');
        caret.innerHTML=Icons.svg('chevron-right', {size: 12});
        if (onToggleBranches) pill.append(caret);
        pill.append(el('span', '', branchSummary.total + (singleLine ? '' : ' ' + branchSummary.noun)));
        if (!branchSummary.open) {
          const states = [];
          if (branchSummary.runningOnly) states.push(branchSummary.runningOnly + ' 运行中');
          if (branchSummary.waiting) states.push(branchSummary.waiting + ' 在等你');
          if (states.length) {
            const suffix = ' · ' + states.join(' · ');
            pill.append(el('span', 'console-branch-state', suffix));
            pill.title += suffix;
          }
        }
        if (onToggleBranches) pill.onclick = e => {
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
      if (!singleLine && !monoList() && (c.status === 'running' || c.status === 'waiting')) {
        const l2 = el('div', 'c2');
        l2.append(el('span', 'console-meta-status ' + (c.status === 'waiting' ? 'waiting' : 'running'), c.status === 'waiting' ? '等待处理' : '运行中'));
        body.append(l2);
      }
    }

    row.append(avatar, body);

    const activate = ev => {
      if (Date.now() < suppressClickUntil) return;
      if (c.group) { toggleFold(c); return; }
      if (c.chain) {
        if (ev?.shiftKey) openSideChatTab({parentConv: cur ? {...cur} : null, sideConv: {...c.chain.latest}});
        else openConv(c.chain.latest);
        return;
      }
      if (chainSegment) {
        if (ev?.shiftKey) openSideChatTab({parentConv: cur ? {...cur} : null, sideConv: {...c}});
        else openConv(c);
        return;
      }
      // Shift+Click on any conversation, or clicking a side_chat child of the active main conversation, opens side-by-side in right pane!
      if (ev?.shiftKey || (c.kind === 'side_chat' && parentConv && cur && parentConv.app === cur.app && parentConv.id === cur.id)) {
        openSideChatTab({parentConv: parentConv || (cur ? {...cur} : null), sideConv: {...c}});
        return;
      }
      if (isChild && !manualChild) openChild(c, parentConv);
      else if (c.kind && !manualChild) openChild(c, null);
      else openConv(c);
    };
    row.addEventListener('keydown', async ev => {
      if (ev.target !== row || ev.isComposing || ev.repeat) return;
      if (ev.key === 'F2' && Agents.can(c.app, 'rename') && !c.chain && !c.kind) {
        ev.preventDefault();
        startConvRename(c, row);
        return;
      }
      if (c.chain && !ev.altKey && !ev.ctrlKey && !ev.shiftKey && !ev.metaKey && (ev.key === 'ArrowRight' || ev.key === 'ArrowLeft')) {
        if ((ev.key === 'ArrowRight') !== chainIsOpen(c.chain)) { ev.preventDefault(); toggleChain(c.chain); }
        return;
      }
      if (ev.altKey && ['ArrowUp', 'ArrowDown'].includes(ev.key)) {
        if(zone==='ungrouped' && !$('convList').querySelector('.console-conv-rename')){
          ev.preventDefault();
          const keys=ordinaryKeys(),at=keys.indexOf(key),up=ev.key==='ArrowUp';
          const other=keys[at+(up?-1:1)];
          if(other && at>=0)reorderRows(orderScope(),key,other,up,keys);
          $('convList').querySelector('.conv[data-key="'+CSS.escape(key)+'"]')?.focus({preventScroll:true});
          return;
        }
        const group = zone === 'group' && layout.groups.find(g => g.id === groupId);
        const items = zone === 'pinned' && (layout.pinned_sort || 'manual') === 'manual' ? layout.pinned :
          group && (group.sort || 'manual') === 'manual' ? group.items : null;
        if (!items) return;
        ev.preventDefault();
        const from = items.indexOf(key);
        const index = from + (ev.key === 'ArrowUp' ? -1 : 1);
        if (from < 0 || index < 0 || index >= items.length) return;
        await mutateLayout({action: 'move_item', key, target_kind: zone, ...(group ? {target_id: groupId} : {}),
          index, meta: convMetaFor(c)});
        document.querySelector('#convList .conv[data-key="' + CSS.escape(key) + '"]')?.focus();
      }
      if (ev.key === 'Enter' || ev.key === ' ') { ev.preventDefault(); activate(ev); }
    });
    row.addEventListener('click', ev => {
      if (ev.target.closest('button, a, input')) return;
      activate(ev);
    });

    if (!c.group) {
      const showMenu = e => {
        e.preventDefault();
        openConvRowMenu(c, row.querySelector('.console-row-more') || row, {open: () => activate(null)});
      };
      row.addEventListener('contextmenu', showMenu);
      row.addEventListener('keydown', e => {
        if (e.key === 'ContextMenu' || (e.shiftKey && e.key === 'F10')) showMenu(e);
      });
    }

    return row;
  }

  const dockShowAll = new Set();
  const CHAIN_OPEN_KEY = 'lbr_console_chain_open';
  const chainOpen = new Set((() => { try { return JSON.parse(localStorage.getItem(CHAIN_OPEN_KEY) || '[]'); } catch (e) { return []; } })());
  const chainShut = new Set();
  let chainByKey = new Map();
  function saveChainOpen() { try { localStorage.setItem(CHAIN_OPEN_KEY, JSON.stringify([...chainOpen].slice(-200))); } catch (e) {} }
  function buildChainIndex(liveMap) {
    const index = new Map();
    for (const ch of layout.chains || []) {
      // resolveConvByKey returns a placeholder for any well-formed key; count only segments the list or the meta cache knows.
      const segs = (ch.keys || []).filter(k => !hiddenInList(k) && !index.has(k) && (liveMap.has(k) || !!layout.meta_cache?.[k])).map(k => resolveConvByKey(k, liveMap)).filter(Boolean);
      if (segs.length < 2) continue;
      const latest = segs.find(s => s.app + ':' + s.id === ch.latest) || segs[segs.length - 1];
      const view = {chain_id: ch.chain_id, keys: segs.map(s => s.app + ':' + s.id), segs, latest};
      for (const k of view.keys) index.set(k, view);
    }
    return index;
  }
  function chainApps(view) {
    const apps = view.segs.map(s => s.app);
    if (view.latest !== view.segs[view.segs.length - 1]) apps.push(view.latest.app);
    return apps.filter((a, i) => i === 0 || a !== apps[i - 1]).slice(-3);
  }
  function chainIsOpen(view) {
    const curKey = cur ? cur.app + ':' + cur.id : '';
    const onOlder = !!curKey && curKey !== view.latest.app + ':' + view.latest.id && view.keys.includes(curKey);
    return chainOpen.has(view.chain_id) || (onOlder && !chainShut.has(view.chain_id));
  }
  function toggleChain(view) {
    if (chainIsOpen(view)) { chainOpen.delete(view.chain_id); chainShut.add(view.chain_id); }
    else { chainOpen.add(view.chain_id); chainShut.delete(view.chain_id); }
    saveChainOpen();
    renderConvs();
  }
  function foldChains(convs, seen) {
    const out = [];
    for (const c of convs) {
      const view = chainByKey.get(c.app + ':' + c.id);
      if (!view) { out.push(c); continue; }
      if (seen.has(view.chain_id)) continue;
      seen.add(view.chain_id);
      out.push({...view.latest, chain: view});
    }
    return out;
  }

  function appendConversationWithChildren(container, c, {zone, groupId = '', dockedChildrenMap, liveMap, depth = 0, visibleKeys = null}) {
    const key = c.app + ':' + c.id;
    const kidPairs = [];
    let removedKids=0;
    if (depth < 3) {
      const seenKids = new Set();
      for (const owner of c.chain ? c.chain.segs : [c]) {
        for (const ch of collectBranchesForConv(owner, liveMap, dockedChildrenMap)) {
          const k = ch.app + ':' + ch.id;
          if (hiddenInList(k)) {removedKids++;continue;}
          if (seenKids.has(k) || (!visibleKeys && chainByKey.has(k))) continue;
          seenKids.add(k);
          kidPairs.push([ch, owner]);
        }
      }
    }
    const unifiedKids = kidPairs.map(p => p[0]);
    const totalCount = Math.max(unifiedKids.length, depth < 3 ? (Number(c.child_count) || 0)-removedKids : 0);
    const hasManualDocked = unifiedKids.some(ch => ch.manualDocked);
    const activeChildInside = !!(cur && unifiedKids.some(ch =>
      convKey(ch) === convKey(cur) || (monoList() && layout.docked?.[convKey(cur)] === convKey(ch))));
    const autoExpand = (activeChildInside && !visibleKeys) || (hasManualDocked && !monoList());
    const isExpanded = convFolds.has(key) || (autoExpand && !dockCollapsed.has(key));
    // Do not repeat a child already shown as a top-level entry.
    const availableKids = visibleKeys ? kidPairs.filter(([ch]) => !hiddenOpenedChild(ch, visibleKeys)) : kidPairs;
    // The activity tab also shows the second level of locally docked chats
    // when expanded. Keep its control visible while one of them is working.
    const activity = new Map(unifiedKids.map(ch => [convKey(ch), ch.status]));
    if (visibleKeys) {
      for (const [child] of availableKids) {
        if (!child.manualDocked) continue;
        for (const id of dockedChildrenMap.get(convKey(child)) || []) {
          const grandchild = liveMap.get(id);
          if (grandchild && !hiddenInList(id) && !hiddenOpenedChild(grandchild, visibleKeys)) {
            activity.set(id, grandchild.status);
          }
        }
      }
    }
    const states = [...activity.values()];
    const runningOnly = states.filter(status => status === 'running').length;
    const waiting = states.filter(status => status === 'waiting').length;
    const runningCount = Math.max(Number(c.child_running) || 0, runningOnly + waiting);
    const noun = '挂靠';

    const toggleUnifiedBranches = (availableKids.length || totalCount > unifiedKids.length) ? () => {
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
        runningOnly,
        waiting,
        open: isExpanded,
        noun,
        label: totalCount + ' 条' + noun,
      } : null,
      onToggleBranches: toggleUnifiedBranches,
    });
    if (c.group) row.setAttribute('aria-expanded', String(convFolds.has(convKey(c))));
    container.append(row);
    if (c.chain && chainIsOpen(c.chain)) {
      const segRail = el('div', 'console-children-rail console-chain-rail');
      for (const seg of c.chain.segs) {
        if (seg === c.chain.latest) continue;
        segRail.append(buildDesktopConvRow(seg, {zone: 'chain', groupId, parentConv: c.chain.latest, chainSegment: true}));
      }
      if (segRail.childNodes.length) container.append(segRail);
    }

    if (totalCount > 0 && isExpanded) {
      const rail = el('div', 'console-children-rail');
      const revealCurrent = !visibleKeys && monoList() && activeChildInside;
      const limited = availableKids.length > 3 && !dockShowAll.has(key) && !revealCurrent;
      for (const [ch, owner] of limited ? availableKids.slice(0, 3) : availableKids) {
        if (visibleKeys?.has(convKey(ch))) continue;
        visibleKeys?.add(convKey(ch));
        const isManual = !!ch.manualDocked;
        const childRow = buildDesktopConvRow(ch, {
          zone: isManual ? 'child' : 'auto-child',
          groupId,
          parentConv: owner,
          manualChild: isManual,
        });
        rail.append(childRow);
        if (isManual && depth < 2) {
          const grandKeys = dockedChildrenMap.get(ch.app + ':' + ch.id) || [];
          if (grandKeys.length) {
            const subRail = el('div', 'console-children-rail');
            for (const gk of grandKeys) {
              const gc = resolveConvByKey(gk, liveMap);
              if (!gc || hiddenInList(gk) || hiddenOpenedChild(gc, visibleKeys)) continue;
              visibleKeys?.add(gk);
              subRail.append(buildDesktopConvRow(gc, {zone: 'child', groupId, parentConv: ch, manualChild: true}));
            }
            if (subRail.childNodes.length) rail.append(subRail);
          }
        }
      }
      if (limited) {
        const more = el('button', 'console-children-more', '还有 ' + (availableKids.length - 3) + ' 条挂靠 ›');
        more.type = 'button';
        more.onclick = () => { dockShowAll.add(key); renderConvs(); };
        rail.append(more);
      } else if ((c.child_count || 0) > unifiedKids.length) {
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
    const resolved = keys.filter(k=>!hiddenInList(k)).map(k => ({key: k, conv: resolveConvByKey(k, liveMap)})).filter(x => x.conv);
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

  // 'opened' is the persisted view ID. Rank by the agent feed on every refresh.
  // Local visits are still used by Ctrl+K and to resolve off-page pins/manual rows.
  function activityRows(liveMap, baseList, headings) {
    const pins = new Set(layout.pinned || []);
    const order = arrangement.orders.get('opened') || [];
    const saved = new Map();
    if (pins.size || order.length) {
      for (const c of window.deskMemory?.recent?.() || []) saved.set(convKey(c), c);
    }
    const rows = new Map();
    function add(c) {
      if (!c || !matchesAppFilter(c)) return;
      const key = convKey(c);
      if (!hiddenInList(key) && !rows.has(key)) rows.set(key, c);
    }
    for (const key of pins) add(liveMap.get(key) || saved.get(key) || resolveConvByKey(key, liveMap));
    baseList.forEach(add);
    for (const key of order) add(liveMap.get(key) || saved.get(key));
    const current = cur && !cur.group && !window.newChatUI?.isPreview?.(cur) ? convKey(cur) : null;
    const outside = current && !rows.has(current);
    hasOutsideSelection = !!outside;
    if (outside) add(liveMap.get(current) || cur);

    const candidates = [...rows.values()];
    const filtered = window.interactionUI?.list(candidates) || candidates;
    const allowed = new Set(filtered.map(convKey));
    const pinRows = [];
    for (const key of pins) {
      if (!allowed.has(key)) continue;
      headings.set(key, '置顶');
      pinRows.push(rows.get(key));
    }

    // A docked child's activity belongs to its parent while it is nested. The
    // server already does this for delegated children, but not local arrangements.
    const field = window.interactionUI?.sortField?.() || 'updated';
    const times = new Map(filtered.map(c => [convKey(c), Number(c[field]) || 0]));
    const nested = key => key !== current && !pins.has(key) && allowed.has(layout.docked?.[key]);
    const ordinary = filtered.filter(c => {
      const key = convKey(c);
      if (!nested(key)) return !pins.has(key);
      if (field === 'updated') {
        // A child can be two levels deep. Propagate to the visible ancestor
        // regardless of the order in which the rows arrived.
        let parent = layout.docked[key];
        if (nested(parent)) parent = layout.docked[parent];
        times.set(parent, Math.max(times.get(parent), times.get(key)));
      }
      return false;
    });
    const stamp = c => times.get(convKey(c));
    ordinary.sort((a, b) => stamp(b) - stamp(a) || convKey(a).localeCompare(convKey(b)));

    const today = new Date();
    today.setHours(0, 0, 0, 0);
    const yesterday = new Date(today);
    yesterday.setDate(yesterday.getDate() - 1);
    for (const c of ordinary) {
      const t = stamp(c);
      const key = convKey(c);
      headings.set(key, t >= today ? '今天' : t >= yesterday ? '昨天' : '更早');
      if (outside && key === current && !t) headings.set(key, '当前对话');
    }
    return [...pinRows, ...ordinary];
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
    chainByKey = !isSearching && (!convApp || convApp === 'all') ? buildChainIndex(liveMap) : new Map();
    const opened = !isSearching && deskView() === 'opened';
    box.classList.toggle('desk-opened', opened);
    const chainSeen = new Set();

    // Build reverse map: parentKey -> [childKey, ...]
    const dockedChildrenMap = new Map();
    const dockedChildSet = new Set();
    for (const [ck, pk] of Object.entries(layout.docked || {})) {
      if(hiddenInList(pk))continue;
      dockedChildSet.add(ck);
      if (!dockedChildrenMap.has(pk)) dockedChildrenMap.set(pk, []);
      dockedChildrenMap.get(pk).push(ck);
    }

    const frag = document.createDocumentFragment();
    const claimedTopLevel = new Set(dockedChildSet);

    if (!isSearching && !opened) {
      // 1) Pinned Section
      const pinnedKeys = (layout.pinned || []).filter(k => !dockedChildSet.has(k));
      pinnedKeys.forEach(k => claimedTopLevel.add(k));
      const pinnedConvs = foldChains(sortGroupItems(pinnedKeys, layout.pinned_sort || 'manual', liveMap).filter(matchesAppFilter), chainSeen);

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
        const groupConvs = foldChains(groupConvsAll.filter(matchesAppFilter), chainSeen);

        const sec = el('div', 'console-section console-custom-group' + (g.collapsed ? ' is-collapsed' : ''));
        sec.dataset.groupId = g.id;

        const head = el('div', 'console-group-head');
        head.dataset.groupId = g.id;
        head.tabIndex = 0;
        head.onkeydown = e => {
          if (e.target !== head) return;
          if (e.key === 'F2') startGroupRename(g);
          else if (e.key === 'Enter' || e.key === ' ') head.click();
          else if (e.key === 'ContextMenu' || (e.shiftKey && e.key === 'F10')) openGroupHeaderMenu(g, moreBtn);
          else if (e.altKey && ['ArrowUp', 'ArrowDown'].includes(e.key)) moveGroup(g, e.key === 'ArrowUp' ? -1 : 1);
          else return;
          e.preventDefault();
        };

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
          const t = groupNewTarget(g);
          openSameDirNew(t.app, false, g.id, t.folder);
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
    // Hide only the selected entry. Disconnected visible children can still open as ordinary rows.
    let sourceRows=convItems||[];
    if(!isSearching && arrangement.removed.size){
      const entries=new Map();
      const keep=c=>{
        if(hiddenInList(convKey(c))){
          for(const child of c.children||[])keep(child);
        }else entries.set(convKey(c),c);
      };
      sourceRows.forEach(keep);
      for(const [child,parent] of Object.entries(layout.docked||{})){
        if(hiddenInList(parent) && !hiddenInList(child) && !entries.has(child)){
          const c=liveMap.get(child)||layout.meta_cache?.[child];
          if(c && matchesAppFilter(c))keep(c);
        }
      }
      sourceRows=[...entries.values()];
    }
    const baseList = opened ? sourceRows : (window.interactionUI?.list(sourceRows) || sourceRows);
    const headings = new Map();
    let remaining = opened ? activityRows(liveMap, baseList, headings) : isSearching
      ? baseList
      : foldChains(baseList.filter(c => !claimedTopLevel.has(c.app + ':' + c.id)), chainSeen);

    const manual = !isSearching && arrangement.orders.has(orderScope());
    if(manual){
      const isPin=c=>headings.get(convKey(c))==='置顶';
      const pinned=remaining.filter(isPin);
      const normal=applyOrder(remaining.filter(c=>!isPin(c)),orderScope());
      if(opened)for(const c of normal)headings.set(convKey(c),'手动排序');
      remaining=[...pinned,...normal];
    }
    const hasOrganizedSections = !opened && !isSearching && ((layout.pinned || []).length > 0 || (layout.groups || []).length > 0);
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
      const visibleKeys = opened ? new Set(remaining.map(convKey)) : null;
      let previousGroup = null;
      for (const c of remaining) {
        const heading = opened ? headings.get(convKey(c)) : manual ? '' : window.interactionUI?.groupName(c);
        if (heading && heading !== previousGroup) {
          const header = el('h3', 'display-group', heading);
          if (opened && heading === '置顶') {
            header.classList.add('console-sec-head');
            header.dataset.sec = 'pinned';
          }
          nextRows.push(header);
          previousGroup = heading;
        }
        const key = convKey(c);
        const zone = opened && heading === '置顶' ? 'pinned' : 'ungrouped';
        if (c.chain || c.group || c.child_count || c.children?.length || c.branches?.length ||
            dockedChildrenMap.has(key) || convMoreKids.get(key)?.length) {
          const tree = document.createDocumentFragment();
          appendConversationWithChildren(tree, c, {zone, dockedChildrenMap, liveMap, visibleKeys});
          nextRows.push(...tree.childNodes);
          continue;
        }
        const sig = JSON.stringify([c, zone, rowTitle(c), root.dataset.consoleDesign, root.dataset.consoleSkin, root.dataset.consoleSummary, c.updated && ago(c.updated)]);
        let row = reusable.get(key);
        if (!row || rowSignatures.get(row) !== sig) {
          row = buildDesktopConvRow(c, {zone});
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

  // Opening from search or another panel can select a folded child without a list poll.
  new MutationObserver(() => {
    if (!cur || root.dataset.consoleStage !== 'chat' || !monoList() || deskView() !== 'groups') return;
    const key = convKey(cur);
    if (layout.docked?.[key] && !$('convList')?.querySelector('.conv[data-key="' + CSS.escape(key) + '"]')) {
      renderConvs();
    }
  }).observe(root, {attributes: true, attributeFilter: ['data-console-stage']});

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
    delete document.documentElement.dataset.consoleDrop;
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
    const splitOnly=convRow?.dataset.zone === 'auto-child';
    let wantsDock=e.shiftKey;

    const startX = e.clientX, startY = e.clientY;
    let started = false;
    let ghost = null;
    let dropTarget = null;
    let hoverExpandTimer = 0;
    let hoverExpandGroupId = '';
    let autoScrollFrame = 0;
    let lastClientY = startY;
    let lastClientX = startX;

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

    function refuse(text) {
      ghost._hint.textContent = text;
      ghost.classList.add('is-refused');
      document.documentElement.dataset.consoleDrop = 'refused';
    }

    function startDrag() {
      started = true;
      dragState = {kind, sourceKey};
      sourceNode.classList.add('is-dragging-source');
      if (kind === 'conv') document.documentElement.dataset.consoleDrag = 'conv';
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
      const hint = el('div', 'console-drag-ghost-hint', '上下拖动排序，按住 Shift 挂靠');
      ghost.append(top, hint);
      ghost._hint = hint;
      document.body.append(ghost);

      const autoScrollTick = () => {
        if (!dragState) return;
        const rect = sideScroll.getBoundingClientRect();
        const nearX = lastClientX >= rect.left - 20 && lastClientX <= rect.right + 20;
        if (nearX && lastClientY < rect.top + 38 && lastClientY > rect.top - 20) {
          sideScroll.scrollTop -= 7;
        } else if (nearX && lastClientY > rect.bottom - 38 && lastClientY < rect.bottom + 20) {
          sideScroll.scrollTop += 7;
        }
        autoScrollFrame = requestAnimationFrame(autoScrollTick);
      };
      autoScrollFrame = requestAnimationFrame(autoScrollTick);
    }

    function placeLine(row,targetKey,scope,y,keys){
      const r=row.getBoundingClientRect(),source=keys.indexOf(sourceKey),target=keys.indexOf(targetKey);
      const ratio=(y-r.top)/Math.max(1,r.height);
      const before=Math.abs(ratio-.5)<.08 ? source>target : ratio<.5;
      dropLine.style.display='block';
      dropLine.style.left=(r.left+8)+'px';dropLine.style.width=(r.width-12)+'px';
      dropLine.style.top=(before?r.top-1:r.bottom+1)+'px';
      dropTarget={type:'list-order',scope,targetKey,before,keys};
      ghost._hint.textContent=before?'松手后：排在这条之前':'松手后：排在这条之后';
    }
    function updateDropTarget(clientX, clientY) {
      clearDropVisuals();
      dropTarget = null;
      if (!ghost) return;
      ghost.classList.remove('is-refused');
      ghost.style.transform = `translate3d(${Math.min(window.innerWidth - 260, clientX + 14)}px, ${Math.min(window.innerHeight - 64, clientY + 10)}px, 0)`;

      const hit = document.elementFromPoint(clientX, clientY);
      if (draggedConversation) {
        const same = cur && cur.app === draggedConversation.app && String(cur.id) === String(draggedConversation.id);
        if (hit?.closest('#convView .cv-bottom')) {
          stopHoverExpand();
          window.consoleWall?.clear();
          if (!cur) refuse('这里不能放：先打开一条对话');
          else if (same) refuse('这里不能放：不能引用自己');
          else {
            document.documentElement.dataset.consoleDrop = 'composer';
            dropTarget = {type: 'compose'};
            ghost._hint.textContent = '松手后：@ 引用到草稿';
          }
          return;
        }
        if (hit?.closest('#consoleAuxPane')) {
          stopHoverExpand();
          window.consoleWall?.clear();
          if (same) refuse('这里不能放：这条已经在主区开着');
          else {
            document.documentElement.dataset.consoleDrop = 'aux';
            dropTarget = {type: 'aux'};
            ghost._hint.textContent = '松手后：在右栏打开';
          }
          return;
        }
      }
      if (draggedConversation && hit && main.contains(hit)) {
        stopHoverExpand();
        const result = window.consoleWall?.display(draggedConversation,clientX,clientY);
        if (result) {
          if (result.blocked) refuse(result.hint);
          else {
            ghost._hint.textContent = result.hint;
            dropTarget = {type:'wall',slot:result.slot};
          }
          return;
        }
      }
      window.consoleWall?.clear();
      if (splitOnly || !hit || !sidebar.contains(hit)) {
        if (kind === 'conv') refuse('这里不能放，松开取消');
        else ghost._hint.textContent = '松开取消移动';
        stopHoverExpand();
        return;
      }

      if(projectRow){
        const target=hit.closest('.tree-item[data-id]'),scope=projectKeyForRow(projectRow);
        if(!projectRow.matches('.tree-item')||!scope||!target||projectKeyForRow(target)!==scope||target===projectRow){
          refuse('在同一个文件夹内拖动排序');return;
        }
        const keys=[...target.closest('.tree-group').querySelectorAll('.tree-item[data-id]')].map(r=>r.dataset.id);
        placeLine(target,target.dataset.id,scope,clientY,keys);return;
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
        ghost._hint.textContent = '松手后：新建分组，把它放进去';
        stopHoverExpand();
        return;
      }

      const overGroupHead = hit.closest('.console-group-head[data-group-id]');
      if (overGroupHead) {
        const gid = overGroupHead.dataset.groupId;
        overGroupHead.classList.add('is-drop-over');
        const gName = overGroupHead.querySelector('.console-group-title')?.textContent || '分组';
        dropTarget = {type: 'into-group', groupId: gid, index: 0, label: gName};
        ghost._hint.textContent = '松手后：放入分组「' + gName + '」';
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
          ghost._hint.textContent = '松手后：放入分组「' + gName + '」';
          return;
        }
      }

      const overSecHead = hit.closest('.console-sec-head[data-sec]');
      if (overSecHead) {
        const secType = overSecHead.dataset.sec;
        overSecHead.classList.add('is-drop-over');
        if (secType === 'ungrouped' && convRow.dataset.zone === 'ungrouped') {
          const first=$('convList').querySelector(':scope > .conv[data-zone="ungrouped"]:not(.conv-group)');
          if(first && first.dataset.key!==sourceKey)placeLine(first,first.dataset.key,orderScope(),0,ordinaryKeys());
          return;
        }
        if (secType === 'pinned') {
          dropTarget = {type: 'into-pinned', index: 0};
          ghost._hint.textContent = '松手后：移入置顶区';
        } else {
          dropTarget = {type: 'into-ungrouped'};
          ghost._hint.textContent = '松手后：移出分组，放回默认列表';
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

        // Reordering is the default. A modifier or the existing menu is required to change parentage.
        if (wantsDock && targetZone !== 'child' && !isDescendantOf(targetKey, sourceKey)) {
          overRow.classList.add('is-drop-parent');
          dropTarget = {type: 'dock-parent', parentKey: targetKey, parentTitle: targetTitle};
          ghost._hint.textContent = '松手后：↳ 挂靠到「' + targetTitle.slice(0, 15) + '」下';
          return;
        }

        if(targetZone==='ungrouped' && convRow.dataset.zone==='ungrouped'){
          placeLine(overRow,targetKey,orderScope(),clientY,ordinaryKeys());
          return;
        }
        const before = Math.abs(ratio-.5)<.08 ?
          !!(overRow.compareDocumentPosition(convRow)&Node.DOCUMENT_POSITION_FOLLOWING) : ratio<.5;
        if (targetZone === 'group' && targetGroupId) {
          dropLine.style.display = 'block';
          dropLine.style.left = (r.left + 8) + 'px';
          dropLine.style.width = (r.width - 12) + 'px';
          dropLine.style.top = (before ? r.top - 1 : r.bottom + 1) + 'px';
          dropTarget = {type: 'insert-group', groupId: targetGroupId, targetKey, before};
          const g = (layout.groups || []).find(x => x.id === targetGroupId);
          ghost._hint.textContent = '松手后：排入「' + (g?.name || '分组') + '」这个位置';
          return;
        }

        if (targetZone === 'pinned') {
          dropLine.style.display = 'block';
          dropLine.style.left = (r.left + 8) + 'px';
          dropLine.style.width = (r.width - 12) + 'px';
          dropLine.style.top = (before ? r.top - 1 : r.bottom + 1) + 'px';
          dropTarget = {type: 'insert-pinned', targetKey, before};
          ghost._hint.textContent = '松手后：调整置顶顺序';
          return;
        }

        if (targetZone === 'ungrouped' && convRow.dataset.zone !== 'ungrouped') {
          dropLine.style.display = 'block';
          dropLine.style.left = (r.left + 8) + 'px';
          dropLine.style.width = (r.width - 12) + 'px';
          dropLine.style.top = (before ? r.top - 1 : r.bottom + 1) + 'px';
          dropTarget = {type: 'into-ungrouped'};
          ghost._hint.textContent = '松手后：移出挂靠，放回默认列表';
          return;
        }

      }
      if (overRow?.dataset.key === sourceKey) ghost._hint.textContent = '上下拖动排序，按住 Shift 挂靠';
      else refuse('这里不能放');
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
      delete document.documentElement.dataset.consoleDrag;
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
      if(chosen.type==='list-order'){
        reorderRows(chosen.scope,sourceKey,chosen.targetKey,chosen.before,chosen.keys);
        return;
      }
      const liveMap = buildLiveConvMap();
      if (chosen.type === 'wall') { window.consoleWall?.add(draggedConversation,chosen.slot); return; }
      if (chosen.type === 'compose') {
        window.referencesUI?.addChat(cur, draggedConversation);
        $('cvText')?.focus();
        return;
      }
      if (chosen.type === 'aux') {
        openSideChatTab({parentConv: cur ? {...cur} : null, sideConv: {...draggedConversation}});
        return;
      }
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
      wantsDock=ev.shiftKey;
      lastClientY = ev.clientY;
      lastClientX = ev.clientX;
      if (!started) {
        if (Math.hypot(ev.clientX - startX, ev.clientY - startY) < 6) return;
        startDrag();
      }
      ev.preventDefault();
      updateDropTarget(ev.clientX, ev.clientY);
    };
    const onUp = ev => {
      if(started && (wantsDock!==ev.shiftKey || ev.clientY!==lastClientY || ev.clientX!==lastClientX)){
        wantsDock=ev.shiftKey;
        updateDropTarget(ev.clientX,ev.clientY);
      }
      finishDrag(false);
    };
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
  function applySidebarView(next, refresh = false) {
    const previous = sidebarView;
    sidebarView = next === 'projects' ? 'projects' : 'recent';
    try { localStorage.setItem(SIDEBAR_VIEW_KEY, sidebarView); } catch (e) {}
    saveDeviceLayout({view: sidebarView});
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
    if (refresh || (monoList() && previous !== sidebarView && sidebarView === 'recent')) renderConvs();
    else if (monoList()) window.consoleMonoShell?.sync?.();
    syncActiveRowHighlight();
  }

  btnRecent.onclick = () => applySidebarView('recent');
  btnProjects.onclick = () => applySidebarView('projects');
