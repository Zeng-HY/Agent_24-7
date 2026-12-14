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
