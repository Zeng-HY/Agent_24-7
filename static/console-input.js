(() => {
  const desktop = () => document.documentElement.dataset.console === '1';
  const composing = new WeakSet();
  document.addEventListener('compositionstart', e => composing.add(e.target), true);
  document.addEventListener('compositionend', e => composing.delete(e.target), true);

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

  let checking = false;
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
    if (window.referencesUI?.pendingCount(me) || window.codexUI?.blocked())
      return {reason: '请先检查附件状态'};
    return decision(me.app, controlStateFor(me), requested);
  }
  async function main(requested) {
    if (checking || sending || !cur || window.newChatUI?.isPreview(cur) || window.workspaceUI?.composing) return;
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
    checking = true;
    try {
      await verify(me, action);
      if (cur !== me || draft !== $('cvText').value || composing.has($('cvText')) ||
          draftVersion !== window.workspaceUI?.version || before !== attachments() || hasCandidate(false)) return;
      const current = mainAction(requested);
      if (current.mode !== action.mode || current.turn !== action.turn)
        return toast(current.reason || '当前轮次已变化，请重新确认', true);
      return await sendConv(action.mode, action);
    } catch (e) { toast(e.message, true); }
    finally { checking = false; }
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
    if (field && !field.disabled && !action.reason) {
      if (action.mode === 'steer') field.placeholder = queued.reason ? 'Enter 插话，Shift+Enter 换行' : 'Enter 插话，Ctrl+Enter 排队，Shift+Enter 换行';
      else if (field.placeholder.startsWith('Enter 插话')) field.placeholder = '输入消息…';
    }
    if (queue) {
      queue.hidden = !!queued.reason;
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
  window.consoleInput = {desktop, decision, verify, main, primary, paint, key, restoreRejected};
  updateSendButton();
})();
