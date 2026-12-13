(() => {
  const desktop = () => document.documentElement.dataset.console === '1';
  const composing = new WeakSet();
  document.addEventListener('compositionstart', e => composing.add(e.target), true);
  document.addEventListener('compositionend', e => composing.delete(e.target), true);
  document.addEventListener('blur', e => composing.delete(e.target), true);

  function decision(app, state, requested) {
    if (!state || state.prompt || state.available === false || ['unknown', 'waiting'].includes(state.status) ||
        typeof state.running !== 'boolean') return {reason: '请先核对当前会话状态'};
    if (app === 'claude' && state.backend_managed && state.running)
      return {reason: '当前后台 Claude 会话不支持指定轮次插话'};
    if (app === 'claude' && requested === 'queue' && state.running && state.hook_queue_available &&
        state.turn_anchor && Agents.modesNow(app,state).includes('steer')) {
      return {mode:'queue',turn:state.turn_anchor};
    }
    if (!state.running && requested === 'queue') return {reason: '当前没有可排队任务'};
    // Some providers can only deliver a normal message at their next invocation.
    // Require an explicit click; neither keyboard shortcut may silently use it.
    if (app === 'antigravity' && state.running && Agents.modesNow(app,state).includes('send')) {
      if (requested === 'next_invocation') return {mode:requested,turn:state.turn_started || null};
      return {reason:'此助手运行时只支持普通发送，请点发送按钮',ordinary:true};
    }
    const mode = requested || (state.running ? 'steer' : 'send');
    if ((mode === 'send') === state.running || !Agents.modesNow(app, state).includes(mode))
      return {reason: '当前会话不支持此发送动作'};
    const turn = state.running && (state.active_turn_id || state.turn_anchor || state.turn_id);
    if (state.running && !turn) return {reason: '请先核对当前运行轮次'};
    return {mode, turn: turn || null};
  }

  async function verify(me, initial) {
    const prefix = Agents.isLegacy?.(me.app) ? '/api/' : '/api/agents/';
    const state = await api(prefix + encodeURIComponent(me.app) + '/state?id=' +
      encodeURIComponent(me.id) + '&fresh=1&silent=1', null, 20000);
    const action = decision(me.app, state, initial.mode);
    if (action.reason || action.turn !== initial.turn)
      throw Error(action.reason || '当前轮次已变化，请重新确认');
    return action;
  }

  async function restoreRejected(me, item, version) {
    if (!item || !cur || chatKey(cur) !== chatKey(me) || version !== workspaceUI.version ||
        workspaceUI.composing || $('cvText').value || codexUI.attachmentCount() || window.referencesUI?.count()) return;
    $('cvText').value = item.originalText;
    saveDraft();
    autoGrow();
    if (item.references?.length) referencesUI.restore(me, item.references);
    await codexUI.restoreSubmission(item);
    updateSendButton();
  }

  const checking = new WeakSet();
  function hasCandidate(fresh) {
    return [fresh ? 'newSuggestions' : 'referenceSuggestions', 'consoleSlashPalette']
      .some(id => $(id) && !$(id).hidden);
  }
  function mainAction(requested) {
    const me = cur;
    if (!me) return {reason: '请选择会话'};
    if (me.app === 'deepseek' && localStorage.getItem('lbr_deepseek_pending_' + me.id))
      return {reason: '请先核对上一条消息'};
    if (['sending', 'unconfirmed'].includes(pendingSends.get(chatKey(me))?.state))
      return {reason: '请先核对上一条消息'};
    if (window.filesUI?.picking?.(me) || window.referencesUI?.pendingCount(me) || window.codexUI?.blocked())
      return {reason: '请先检查附件状态'};
    return decision(me.app, controlStateFor(me), requested);
  }
  async function main(requested) {
    if (sending || !cur || checking.has(cur) || window.newChatUI?.isPreview(cur) || window.workspaceUI?.composing) return;
    if (hasCandidate(false) || composing.has($('cvText'))) return;
    if (!$('cvText').value.trim() && !window.codexUI?.attachmentCount()) return;
    const action = mainAction(requested);
    if (action.reason) return toast(action.reason, true);
    const me = cur, draft = $('cvText').value;
    const draftVersion = window.workspaceUI?.version;
    const attachments = () => JSON.stringify([
      window.codexUI?.imageSnapshot?.(me)?.map(image => image.localId),
      window.referencesUI?.snapshot?.(me)
    ]);
    const before = attachments();
    checking.add(me);
    updateSendButton();
    try {
      await verify(me, action);
      if (cur !== me || draft !== $('cvText').value || composing.has($('cvText')) ||
          draftVersion !== window.workspaceUI?.version || before !== attachments() || hasCandidate(false)) return;
      const current = mainAction(requested);
      if (current.mode !== action.mode || current.turn !== action.turn)
        return toast(current.reason || '当前轮次已变化，请重新确认', true);
      return await sendConv(action.mode, action);
    } catch (e) { toast(e.message, true); }
    finally { checking.delete(me); if (cur===me) updateSendButton(); }
  }

  function paint() {
    const primary = $('cvBtn'), queue = $('cvQueueBtn');
    if (!desktop() || !cur) { if (queue) queue.hidden = true; return; }
    const action = mainAction(), queued = mainAction('queue');
    const label = action.mode === 'steer' ? '插话 (Enter)' : '发送';
    primary.title = action.ordinary ? '普通发送 · 助手下一次调用时读取' : action.reason || label;
    primary.setAttribute('aria-label', primary.title);
    primary.setAttribute('aria-keyshortcuts','Enter');
    const field = $('cvText');
    // Keep the provider's real stop button (turn ID / ticket), sharing the send slot.
    // A pending upload is a draft too, even before it becomes sendable.
    const draft = !!(field.value.trim() || composing.has(field) || window.workspaceUI?.composing ||
      window.codexUI?.attachmentCount() || window.referencesUI?.count() || window.codexUI?.blocked());
    const row = primary.closest('.cv-row');
    const busy = sending || checking.has(cur) || !!window.filesUI?.picking?.(cur);
    const stopMode = controlStateFor(cur)?.running && !draft && !busy && !window.newChatUI?.isPreview(cur);
    if (row) row.dataset.primaryAction = stopMode ? 'stop' : 'send';
    if (busy) primary.disabled=true;
    if (!field.disabled && (field.placeholder.startsWith('Enter 插话') ||
        (action.mode === 'steer' && !field.placeholder.includes('规划')))) field.placeholder='输入消息…';
    if (queue) {
      queue.hidden = !draft || busy || !!queued.reason;
      queue.title = '本轮结束后发送 (Ctrl+Enter)';
      queue.setAttribute('aria-keyshortcuts','Control+Enter');
      queue.disabled = primary.disabled || !!queued.reason;
    }
    primary.disabled ||= !!action.reason && !action.ordinary;
  }

  function key(e, submit, candidate) {
    if (e.key !== 'Enter' || e.defaultPrevented || e.isComposing || composing.has(e.target) ||
        e.keyCode === 229 || e.shiftKey || e.altKey) return;
    e.preventDefault();
    if (e.repeat || candidate) return;
    submit(e.ctrlKey || e.metaKey ? 'queue' : null);
  }
  document.addEventListener('keydown', e => {
    if (!desktop() || !['cvText', 'newText'].includes(e.target.id)) return;
    const fresh = e.target.id === 'newText';
    key(e, request => {
      if (!fresh) return main(request);
      if (request) return toast('当前没有可排队任务', true);
      window.sendNew();
    }, hasCandidate(fresh));
  });
  document.addEventListener('click', e => {
    if (desktop() && e.target.closest?.('#newBtn') && (hasCandidate(true) || composing.has($('newText')))) {
      e.preventDefault();
      e.stopImmediatePropagation();
    }
  }, true);
  function primary() { return main(mainAction().ordinary ? 'next_invocation' : null); }
  // Keep stop available in the conversation menu while the input is occupied.
  const menuStop=el('button','menu-row','停止当前轮');
  menuStop.hidden=true;
  $('convMenu').querySelector('.sh-body').append(menuStop);
  function syncMenuStop() {
    const row=$('cvBtn').closest('.cv-row');
    const stop=row.querySelector('.stop-turn:not([hidden])');
    menuStop.hidden=!stop || row.dataset.primaryAction==='stop' || !controlStateFor(cur)?.running;
    menuStop.disabled=!!stop?.disabled;
    const owner=cur;
    menuStop.onclick=()=>{
      closeSheet('convMenu');
      if (stop?.isConnected && !stop.hidden && cur===owner && controlStateFor(owner)?.running) stop.click();
    };
  }
  window.consoleInput = {desktop, decision, verify, main, primary, paint, key, restoreRejected, syncMenuStop};
  updateSendButton();
})();
