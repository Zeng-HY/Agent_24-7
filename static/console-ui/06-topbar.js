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
    if (window.relayUI) {
      relayUI.fillMenu(agentMenuBox, () => closeSheet(agentMenu.id));
      openSheet(agentMenu.id, agentPill);
      return;
    }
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
    if (cur.folder && cur.folder !== grp?.name) bits.push(cur.folder);
    // The transcript can still say running after the control stream has published a question.
    const pending = $('cvOpts')?.querySelector('.gc-wrap, .pc-card, .pc-collapsed') &&
      window.genericAgentUI?.lastControl?.(cur)?.questions?.find?.(card => card?.status === 'pending');
    if (pending) bits.push(pending.kind === 'approval' ? '等待批准' : '等待回答');
    else if (cur.status === 'waiting') bits.push('等待你处理');
    else if (cur.status === 'running' && root.dataset.consoleDesign !== 'mono') bits.push('● 运行中');
    else if (cur.status === 'unknown') bits.push('状态不明');
    const nextText = bits.join(' · ') || Agents.name(cur.app);
    if (metaNode.textContent !== nextText) metaNode.textContent = nextText;
  }

  const CHILD_KIND_META = {
    side_chat: {tag: '侧问', cls: 'kind-side', group: 'side'},
    fork: {tag: '分叉', cls: 'kind-fork', group: 'fork'},
    delegated: {tag: '派出', cls: 'kind-delegated', group: 'sub'},
    side_session: {tag: '子代理', cls: 'kind-sub', group: 'sub'},
    subagent: {tag: '子代理', cls: 'kind-sub', group: 'sub'},
    manual: {tag: '拖入', cls: 'kind-dock', group: 'side'},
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
    branchesTopBtn.title = '挂靠在这条对话下的侧问、分叉、子代理和拖入的对话';
    branchesTopBtn.setAttribute('aria-label', '查看挂靠的对话');
    branchesTopBtn.hidden = false;
    branchesTopBtn.innerHTML =
      FORK_BRANCH_SVG +
      '<span>挂靠 ' + total + '</span>' +
      (hasRunning || window.linkedUI?.hasFresh?.(cur) ? '<span class="cv-branch-live-dot"></span>' : '') +
      '<span class="cv-agent-caret" aria-hidden="true">' + Icons.svg('chevron-down', {size: null}) + '</span>';
  }

  document.addEventListener('teleply-linked-changed', syncBranchesTopPill);

  function openConsoleBranchesPopover(anchorEl = branchesTopBtn, focusFirst = false, refreshOnly = false) {
    if (!cur) return;
    branchesMenuBox.replaceChildren();
    const items = collectBranchesForConv(cur);

    const groups = [
      ['side', '侧问和拖入', items.filter(b => (CHILD_KIND_META[b.kind]?.group || 'side') === 'side')],
      ['fork', '分叉', items.filter(b => CHILD_KIND_META[b.kind]?.group === 'fork')],
      ['sub', '子代理和派出', items.filter(b => CHILD_KIND_META[b.kind]?.group === 'sub')],
    ].filter(([, , list]) => list.length > 0);

    if (!groups.length) {
      branchesMenuBox.append(el('div', 'console-branches-empty', '这条对话还没有挂靠'));
    } else {
      for (const [gid, heading, list] of groups) {
        const sec = el('div', 'console-branch-group');
        sec.append(el('div', 'console-menu-head', heading + '（' + list.length + '）'));
        for (const b of list) {
          const meta = CHILD_KIND_META[b.kind] || CHILD_KIND_META.side_chat;
          const row = el('div', 'console-branch-pop-row');

          const app = b.app || cur.app;
          const key = app + ':' + b.id;
          row.dataset.key = key;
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

          const actions = el('span', 'console-branch-actions');
          const act = (name, text, run) => {
            const btn = el('button', 'console-branch-act', text);
            btn.type = 'button';
            btn.dataset.act = name;
            btn.onclick = ev => {
              ev.stopPropagation();
              closeSheet(branchesMenu.id);
              run();
            };
            actions.append(btn);
          };
          if (preferSidePane) {
            act('main', '在主区打开', () => openConv({...b, app, parent: b.parent || cur.id, parent_title: cur.title}));
          } else {
            act('side', '在右栏打开', () => openSideChatTab({parentConv: {...cur}, sideConv: {...b, app}}));
          }
          if (b.status !== 'running') {
            act('handback', '交回结论', () => {
              const to = {...cur};
              window.referencesUI.handback({app, id: b.id}, to, 'smart').catch(err => toast('交回没成功：' + err.message, true));
            });
          }
          if (layout.docked?.[key]) {
            act('undock', '解除挂靠', () => mutateLayout({action: 'undock_item', key}, '已解除挂靠'));
          }
          if (window.linkedUI?.items(cur).some(r => r.app + ':' + r.id === key)) {
            const check = el('input', 'linked-check');
            check.type = 'checkbox';
            check.title = '下一条消息附带它';
            check.setAttribute('aria-label', '下一条消息附带 ' + (b.title || b.id));
            check.checked = linkedUI.isChecked(cur, key);
            check.onchange = () => linkedUI.toggle(cur, key, check.checked);
            row.append(check);
          }
          row.append(mainBtn, actions);
          sec.append(row);
        }
        branchesMenuBox.append(sec);
      }
    }

    const parent = buildLiveConvMap().get(convKey(cur)) || cur;
    const loaded = (parent.children || []).length + (convMoreKids.get(convKey(parent)) || []).length;
    if (parent.child_count > loaded) {
      const more = el('button', 'console-branch-foot-btn', '再显示 ' + Math.min(parent.child_count-loaded,50) + ' 条挂靠');
      more.type = 'button';
      more.onclick = async () => {
        more.disabled = true;
        const scroll = branchesMenuBox.scrollTop;
        await moreChildren(parent);
        if (!more.isConnected || !cur || convKey(cur)!==convKey(parent) || branchesMenu.hidden) return;
        openConsoleBranchesPopover(anchorEl,false,true);
        branchesMenuBox.scrollTop = scroll;
      };
      branchesMenuBox.append(more);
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
    branchesMenuBox.append(foot, el('div', 'console-branches-hint', 'Alt+S 新建侧问 · Alt+L 选下一条附带哪些'));

    if(!refreshOnly) openSheet(branchesMenu.id, anchorEl && !anchorEl.hidden ? anchorEl : sideChatTopBtn);
    if (focusFirst) requestAnimationFrame(() => branchesMenuBox.querySelector(branchFocusSelector)?.focus());
  }

  const branchFocusSelector = '.console-branch-pop-main, .console-branch-foot-btn';
  branchesTopBtn.onclick = e => openConsoleBranchesPopover(branchesTopBtn, e.detail === 0);
  branchesMenu.addEventListener('keydown', e => {
    if (e.isComposing || e.altKey || e.ctrlKey || e.metaKey) return;
    const mains = [...branchesMenuBox.querySelectorAll(branchFocusSelector)];
    const row = e.target.closest('.console-branch-pop-row');
    const main = row?.querySelector('.console-branch-pop-main');
    const action = e.target.matches('.console-branch-act');
    const index = mains.indexOf(action ? main : e.target);
    let next;
    if (e.target === branchesMenu) {
      if (['Home', 'ArrowDown'].includes(e.key)) next = mains[0];
      if (['End', 'ArrowUp'].includes(e.key)) next = mains.at(-1);
    } else if (index >= 0) {
      switch (e.key) {
        case 'ArrowDown': next = mains[(index + 1) % mains.length]; break;
        case 'ArrowUp': next = mains[(index + mains.length - 1) % mains.length]; break;
        case 'Home': if (!action) next = mains[0]; break;
        case 'End': if (!action) next = mains.at(-1); break;
        case 'ArrowRight':
          next = action ? e.target.nextElementSibling : row?.querySelector('.console-branch-act');
          break;
        case 'ArrowLeft': if (action) next = e.target.previousElementSibling || main; break;
      }
    }
    if (next) {
      e.preventDefault();
      next.focus();
    }
  });

  const baseOpenBranchesSheet = window.openBranchesSheet;
  window.openBranchesSheet = function () {
    if (isDesktop()) {
      openConsoleBranchesPopover(!branchesTopBtn.hidden ? branchesTopBtn : sideChatTopBtn, true);
      return;
    }
    return baseOpenBranchesSheet?.apply(this, arguments);
  };

  function syncActiveHeader() {
    root.dataset.hasCur = cur ? '1' : '0';
    window.interactionUI?.syncWorking?.();
    if ($('convOpenBtn') && isDesktop()) $('convOpenBtn').hidden = true;
    if (!cur) {
      branchesTopBtn.hidden = true;
      return;
    }
    if (!window.newChatUI?.isPreview?.(cur)) {
      const heading = $('cvTitle');
      const original = cur.title || '';
      const text = root.dataset.consoleDesign === 'mono' ? window.deskMemory?.title?.(cur) || original : original;
      if (heading.textContent !== text) heading.textContent = text;
      heading.title = text === original ? '' : original;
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

