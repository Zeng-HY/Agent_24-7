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
