(() => {
  'use strict';

  const theme = 'html[data-console="1"][data-console-design="mono"]';
  const targets = new Map(Object.entries({
    monoViewMenu: '', monoSplitPicker: '', convMenu: '', consoleRowMenu: '', consoleGroupMenu: '', agentSwitchMenu: '',
    newPicker: '#newFolderChoice', newPermissionSheet: '#newPermissionChoice',
    newModelSheet: '#newModelChoice', newStrengthSheet: '#newEffortChoice', modelSheet: '#modelChoice', modeSheet: '#modeChoice',
    claudeSettingSheet: '#claudeComposerTools button',
    deepseekModels: '#deepseekModel', deepseekPermissions: '#deepseekPermission',
    'generic-choice-model': '', 'generic-choice-effort': '', 'generic-choice-permission': '',
    attachmentMenu: '', newAddMenu: '', referenceMenu: '', linkedMenu: ''
  }));
  const narrow = new Set(['monoViewMenu', 'convMenu', 'consoleRowMenu', 'consoleGroupMenu', 'attachmentMenu', 'newAddMenu', 'referenceMenu']);
  const records = new Map();
  let mounted = false;

  function release(node) {
    const state = records.get(node);
    if (!state) return;
    state.resize.disconnect();
    state.visibility.disconnect();
    state.choices.disconnect();
    node.removeEventListener('focusin', state.rememberFocus);
    cancelAnimationFrame(state.frame);
    if (state.addedPopover) {
      node.classList.remove('popover');
      for (const prop of ['left', 'top', 'transform-origin']) state.box.style.removeProperty(prop);
    }
    for (const key of ['--mono-menu-x', '--mono-menu-y', '--mono-menu-height']) state.box.style.removeProperty(key);
    delete node.dataset.monoMenu;
    records.delete(node);
  }

  function position(node, box, anchor, view) {
    const state = records.get(node);
    if (!state || !anchor?.isConnected || !box.offsetWidth) return;
    state.view = view;
    const r = anchor.getBoundingClientRect();
    const margin = 8;
    const above = Math.max(0, r.top - view.top - margin * 2);
    const below = Math.max(0, view.top + view.height - r.bottom - margin * 2);
    const natural = box.scrollHeight + box.offsetHeight - box.clientHeight;
    const preferAbove = !['monoViewMenu', 'convMenu', 'consoleRowMenu', 'consoleGroupMenu'].includes(node.id)
      && r.top > view.top + view.height / 2;
    const up = preferAbove ? above >= natural || above > below : below < natural && above > below;
    const height = Math.min(view.height - margin * 2, Math.max(30, up ? above : below));
    box.style.setProperty('--mono-menu-height', Math.max(1, height) + 'px');
    const x = Math.max(margin, Math.min(r.left - 4, node.clientWidth - box.offsetWidth - margin));
    const wantedY = up ? r.top - view.top - box.offsetHeight - margin : r.bottom - view.top + margin;
    const y = Math.max(margin, Math.min(wantedY, view.height - box.offsetHeight - margin));
    box.style.setProperty('--desk-from',up?'4px':'-4px');
    box.style.setProperty('--mono-menu-x', x + 'px');
    box.style.setProperty('--mono-menu-y', y + 'px');
  }

  function prepare(id, anchor) {
    if (!mounted || !document.documentElement.matches(theme) || !targets.has(id)) return anchor;
    const node = document.getElementById(id);
    const box = node?.querySelector('.box');
    if (!box) return anchor;
    release(node);
    if (id === 'newPicker' && !node.classList.contains('popover')) return anchor;
    const selector = targets.get(id);
    if (!anchor && selector) {
      const choices = [...document.querySelectorAll(selector)].filter(el => el.getClientRects().length);
      anchor = choices.find(el => el.contains(document.activeElement)) || choices[0];
    }
    if (!anchor?.getBoundingClientRect) return anchor;
    const addedPopover = !node.classList.contains('popover');
    node.classList.add('popover');
    node.dataset.monoMenu = narrow.has(id) ? 'narrow' : 'normal';
    const state = {box, addedPopover, view: null, frame: 0};
    function refit() {
      cancelAnimationFrame(state.frame);
      state.frame = requestAnimationFrame(() => {
        if (!node.isConnected) release(node);
        else if (state.view && box.offsetWidth) position(node, box, anchor, state.view);
      });
    }
    state.resize = new ResizeObserver(refit);
    state.resize.observe(box);
    const body = box.querySelector('.sh-body');
    if (body) state.resize.observe(body);
    state.resize.observe(anchor);
    state.visibility = new MutationObserver(() => {
      if (node.style.display === 'none') release(node);
    });
    state.visibility.observe(node, {attributes: true, attributeFilter: ['style']});
    // Model and effort groups are rebuilt by the owning assistant after a pick.
    // Keep keyboard focus on the same choice once the replacement is enabled.
    state.rememberFocus = event => {
      const button = event.target.closest('button');
      state.focused = button;
      if (button) {
        state.group = button.closest('[role="radiogroup"]')?.getAttribute('aria-label');
        state.label = button.textContent.trim();
      }
    };
    node.addEventListener('focusin', state.rememberFocus);
    state.choices = new MutationObserver(() => {
      if (!state.focused || state.focused.isConnected && !state.focused.disabled) return;
      if (document.activeElement !== document.body || node.inert || !node.classList.contains('is-open')) return;
      const next = [...box.querySelectorAll('button:enabled')].find(button =>
        button.getClientRects().length && button.textContent.trim() === state.label &&
        button.closest('[role="radiogroup"]')?.getAttribute('aria-label') === state.group);
      next?.focus({preventScroll: true});
    });
    state.choices.observe(box, {subtree: true, childList: true, attributes: true, attributeFilter: ['disabled']});
    records.set(node, state);
    return anchor;
  }

  function navigate(event) {
    if (event.defaultPrevented || event.isComposing || event.altKey || event.ctrlKey || event.metaKey || event.shiftKey) return;
    if (!['ArrowDown', 'ArrowUp', 'Home', 'End'].includes(event.key)) return;
    const node = event.target.closest?.('[data-mono-menu]');
    if (!records.has(node) || !node.matches(theme + ' .is-open') || node.inert) return;
    const search=event.target.matches('input[type=search]');
    if (search && event.key!=='ArrowDown' && event.key!=='ArrowUp') return;
    if (!search && event.target.matches('input, textarea, select, [contenteditable=true]')) return;
    const rows = [...node.querySelectorAll('button:enabled, input:enabled')].filter(el => el.getClientRects().length);
    if (!rows.length) return;
    const i = rows.indexOf(document.activeElement);
    let next = 0;
    if (event.key === 'End') next = rows.length - 1;
    if (event.key === 'ArrowDown') next = (i + 1) % rows.length;
    if (event.key === 'ArrowUp') next = ((i < 0 ? 0 : i) - 1 + rows.length) % rows.length;
    event.preventDefault();
    rows[next].focus();
  }

  function sync() {
    for (const node of records.keys()) {
      if (!document.documentElement.matches(theme) || !node.isConnected) release(node);
    }
  }
  function mount() {
    mounted = true;
    document.addEventListener('keydown', navigate);
    sync();
  }
  function destroy() {
    mounted = false;
    document.removeEventListener('keydown', navigate);
    for (const node of records.keys()) release(node);
  }
  window.consoleMonoMenus = {mount, sync, destroy, prepare, position};
})();
