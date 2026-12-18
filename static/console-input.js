(() => {
  const desktop = () => document.documentElement.dataset.console === '1';
  const composing = new WeakSet();
  document.addEventListener('compositionstart', e => composing.add(e.target), true);
  document.addEventListener('compositionend', e => composing.delete(e.target), true);
  document.addEventListener('blur', e => composing.delete(e.target), true);

  function decision(app, state, requested) {
    return {intent: requested === 'queue' ? 'after_turn' : 'auto',
      turn: state?.modes_now?.turn || state?.active_turn_id || state?.turn_anchor || state?.turn_id || null};
  }

  async function verify(me, initial) {
    const prefix = Agents.isLegacy?.(me.app) ? '/api/' : '/api/agents/';
    const state = await api(prefix + encodeURIComponent(me.app) + '/state?id=' +
      encodeURIComponent(me.id) + '&fresh=1&silent=1', null, 20000);
    if(me.app==='claude' && state?.session_conflict?.text && !state.running){
      window.claudeUI?.showOwnership?.(me,state);
      throw Error(state.session_conflict.text);
    }
    let intent = initial.intent;
    if (state && !state.modes_now) {
      if (!state.running) intent = 'send';
      else if (me.app === 'antigravity') intent = 'next_invocation';
      else intent = intent === 'after_turn' ? 'queue' : 'steer';
    }
    return {intent, turn: initial.turn || (state?.running ? decision(me.app,state).turn : null)};
  }

  async function restoreRejected(me, item, version) {
    if (!item || !cur || chatKey(cur) !== chatKey(me) || version !== workspaceUI.version ||
        workspaceUI.composing || $('cvText').value || codexUI.attachmentCount() || window.referencesUI?.count()) return;
    workspaceUI.setDraftId(item.draft_id);
    $('cvText').value = item.originalText;
    saveDraft();
    autoGrow();
    if (item.references?.length) referencesUI.restore(me, item.references);
    if(item.images?.length || item.settings)await codexUI.restoreSubmission(item);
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
    if (window.activityUI?.isStopping?.(me))
      return {reason: '正在停止这一轮，请等结果确认后再发送'};
    if (me.app === 'deepseek' && localStorage.getItem('lbr_deepseek_pending_' + me.id))
      return {reason: '请先核对上一条消息'};
    if(requested==='queue' && controlStateFor(me)?.queue_available===false)
      return {reason:'本轮暂不支持排队，可直接插话'};
    if (['sending', 'unconfirmed'].includes(pendingSends.get(chatKey(me))?.state))
      return {reason: '请先核对上一条消息'};
    if (window.filesUI?.picking?.(me) || window.referencesUI?.pendingCount(me) || window.codexUI?.blocked())
      return {reason: '图片还在上传，传完再发'};
    return decision(me.app, controlStateFor(me), requested);
  }
  async function main(requested) {
    if(!cur)return toast('请选择会话',true);
    if (sending || checking.has(cur) || window.newChatUI?.isPreview(cur) || window.workspaceUI?.composing) return;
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
      const wire = await verify(me, action);
      if (cur !== me || draft !== $('cvText').value || composing.has($('cvText')) ||
          draftVersion !== window.workspaceUI?.version || before !== attachments() || hasCandidate(false)) return;
      const current = mainAction(requested);
      if (current.intent !== action.intent)
        return toast(current.reason || '当前轮次已变化，请重新确认', true);
      return await sendConv(wire.intent, wire);
    } catch (e) { toast(e.message, true); }
    finally { checking.delete(me); if (cur===me) updateSendButton(); }
  }

  function paint() {
    const primary = $('cvBtn'), queue = $('cvQueueBtn');
    if (!desktop() || !cur) {
      if (queue) queue.hidden = true;
      window.activityUI?.syncControl?.(null, null);
      return;
    }
    const state = controlStateFor(cur);
    window.activityUI?.syncControl?.(cur, state);
    const action = mainAction(), queued = mainAction('queue');
    const stopping = !!window.activityUI?.isStopping?.(cur);
    if (primary) {
      primary.title = action.reason || (state?.running && ({steer:'回车插话，Ctrl+回车排到本轮结束后',next_invocation:'回车发送，它下一步会读到',queued:'回车排到本轮结束后'})[state.modes_now?.enter]) || '回车发送';
      primary.setAttribute('aria-label', primary.title);
      primary.setAttribute('aria-keyshortcuts','Enter');
    }
    const field = $('cvText');
    // Keep the provider's real stop button (turn ID / ticket), sharing the send slot.
    // A pending upload is a draft too, even before it becomes sendable.
    const draft = !!(field && (field.value.trim() || composing.has(field) || window.workspaceUI?.composing ||
      window.codexUI?.attachmentCount() || window.referencesUI?.count() || window.codexUI?.blocked()));
    const row = primary?.closest('.cv-row');
    const busy = sending || checking.has(cur) || !!window.filesUI?.picking?.(cur);
    const stopMode = (state?.running || stopping) && !draft && !busy && !window.newChatUI?.isPreview(cur);
    if (row) row.dataset.primaryAction = stopMode ? 'stop' : 'send';
    if (primary && busy) primary.disabled = true;
    if (field && !field.disabled && (field.placeholder.startsWith('Enter 插话') ||
        (state?.modes_now?.enter === 'steer' && !field.placeholder.includes('规划')))) field.placeholder='输入消息…';
    if (queue) {
      queue.hidden = !draft || busy || stopping || !!queued.reason || state?.queue_available===false;
      queue.title = '本轮结束后发送 (Ctrl+Enter)';
      queue.setAttribute('aria-keyshortcuts','Control+Enter');
      queue.disabled = (primary ? primary.disabled : false) || stopping || !!queued.reason;
    }
    if (primary) primary.disabled ||= !!action.reason;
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
    if (!desktop()) return;
    if (e.target.closest?.('#newBtn') && (hasCandidate(true) || composing.has($('newText')))) {
      e.preventDefault();
      e.stopImmediatePropagation();
      return;
    }
    const stopBtn = e.target.closest?.('#convView .stop-turn');
    if (stopBtn && window.activityUI?.requestStop) {
      e.preventDefault();
      e.stopImmediatePropagation();
      window.activityUI.requestStop(cur, controlStateFor(cur), stopBtn);
    }
  }, true);
  function primary() { return main(null); }
  window.consoleInput = {desktop, decision, verify, main, primary, paint, key, restoreRejected};
  updateSendButton();
})();
