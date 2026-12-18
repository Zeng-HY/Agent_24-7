(() => {
  // The 停止当前轮 button in a conversation's title bar (or desktop composer), shown while a turn runs.
  // Also coordinates per-conversation stop state, deduplication, honest confirmation feedback, and retry.
  let control=null;
  const stops=new Map(),controls=new Map();
  const POLL_MS=1000,MAX_POLLS=15;
  const stop=el('button','stop-turn');stop.type='button';stop.hidden=true;stop.setAttribute('aria-label','停止当前轮');stop.title='停止这一轮';document.querySelector('.cv-top .cv-title').after(stop);window.navigationUI?.tapTick?.(stop);
  const statusBar=el('div','stop-status');statusBar.id='stopStatusBar';statusBar.hidden=true;statusBar.setAttribute('role','status');statusBar.setAttribute('aria-live','polite');
  const statusText=el('span','stop-status-text');
  const retryBtn=el('button','stop-status-retry','重试');retryBtn.type='button';retryBtn.hidden=true;
  statusBar.append(statusText,retryBtn);
  document.querySelector?.('.cv-row')?.before?.(statusBar);
  const style=el('style');style.textContent='.stop-turn{position:relative;display:inline-flex;align-items:center;justify-content:center;flex:none;width:40px;height:40px;padding:0;border:0;border-radius:999px;background:#fff1f2;color:var(--red);cursor:pointer}.stop-turn[hidden]{display:none}.stop-turn::before{content:"";display:block;width:13px;height:13px;border-radius:3px;background:currentColor}.stop-turn:disabled{opacity:.45;cursor:default}.stop-turn[data-stop-state="stopping"],.stop-turn[data-stop-state="waiting"]{opacity:.78;cursor:progress;box-shadow:0 0 0 2px color-mix(in srgb,currentColor 26%,transparent)}.stop-turn[data-stop-state="failed"],.stop-turn[data-stop-state="timeout"]{opacity:1;box-shadow:0 0 0 2px color-mix(in srgb,var(--red,#dc2626) 40%,transparent)}.stop-status{display:flex;align-items:center;justify-content:space-between;gap:8px;margin:0 0 6px;padding:6px 12px;border-radius:12px;background:var(--bg,#f5f6f8);border:1px solid var(--line,#e5e7eb);color:var(--muted,#52525b);font-size:12px;line-height:1.45}.stop-status[hidden]{display:none}.stop-status-text{flex:1;min-width:0;overflow-wrap:anywhere}.stop-status[data-state="stopping"],.stop-status[data-state="waiting"]{color:var(--text,#18181b)}.stop-status[data-state="failed"],.stop-status[data-state="timeout"]{color:var(--red,#b91c1c);border-color:color-mix(in srgb,var(--red,#dc2626) 28%,var(--line,#e5e7eb));background:color-mix(in srgb,var(--red,#dc2626) 6%,var(--card,#fff))}.stop-status-retry{flex:none;min-height:26px;padding:2px 10px;border:1px solid currentColor;border-radius:999px;background:transparent;color:inherit;font-size:12px;font-weight:500;cursor:pointer}.stop-status-retry:disabled{opacity:.45;cursor:default}';document.head.append(style);

  const isActive=me=>!!me&&!!cur&&cur.app===me.app&&cur.id===me.id;
  const isInFlight=entry=>!!entry&&(entry.phase==='requesting'||entry.phase==='waiting');
  function turnKeyOf(data){
    if(!data)return '';
    const direct=data.active_turn_id||data.turn_id||data.modes_now?.turn||data.turn_anchor||'';
    if(direct)return String(direct);
    if(data.stop_revision)return 'rev:'+String(data.stop_revision);
    if(data.turn_started)return 'started:'+String(data.turn_started);
    return 'active';
  }
  function makeOpId(){return [...crypto.getRandomValues(new Uint8Array(16))].map(v=>v.toString(16).padStart(2,'0')).join('');}
  function clearTimer(entry){if(entry&&entry.timer!=null){clearTimeout(entry.timer);entry.timer=null;}}
  function activeButtonFor(me){
    if(!isActive(me))return null;
    const layout=Agents.cardLayout(me.app);
    if(layout==='codex.v1'||Agents.isGenericLayout(me.app))return stop;
    if(layout==='deepseek.v1')return document.getElementById?.('deepseekStop')||null;
    const all=[...(document.querySelectorAll?.('#convView .stop-turn')||[])];
    return all.find(btn=>btn!==stop&&btn.id!=='deepseekStop')||all.find(btn=>!btn.hidden)||null;
  }
  function latestState(me,fallback=null){
    if(fallback)return fallback;
    if(typeof controlStateFor==='function')return controlStateFor(me)||controls.get(chatKey(me))||null;
    return controls.get(chatKey(me))||control||null;
  }
  function applyButtonState(button,entry,isActivityStop){
    if(!button)return;
    const busy=isInFlight(entry);
    const hadState=!!button.dataset?.stopState;
    if(isActivityStop||entry||hadState){
      button.disabled=busy;
      button.setAttribute('aria-busy',busy?'true':'false');
    }
    if(button.dataset)button.dataset.stopState=entry?(entry.phase==='requesting'?'stopping':entry.phase):'';
    if(entry?.phase==='requesting'){
      button.title='正在停止这一轮…';
      button.setAttribute('aria-label','正在停止这一轮');
    }else if(entry?.phase==='waiting'){
      button.title='已发送停止请求，正在等待确认';
      button.setAttribute('aria-label','已发送停止请求，正在等待确认');
    }else if(entry?.phase==='failed'||entry?.phase==='timeout'){
      button.title='重试停止这一轮';
      button.setAttribute('aria-label','重试停止这一轮');
    }else if(isActivityStop||hadState){
      button.title='停止这一轮';
      button.setAttribute('aria-label',isActivityStop?'停止当前轮':'停止这一轮');
    }
  }
  function syncUI(me,data=null,button=null){
    if(!me||!isActive(me)){
      statusBar.hidden=true;
      retryBtn.hidden=true;
      statusText.textContent='';
      if(statusBar.dataset)statusBar.dataset.state='';
      return;
    }
    const key=chatKey(me),entry=stops.get(key)||null;
    const target=button||activeButtonFor(me);
    applyButtonState(target,entry,target===stop);
    if(!entry){
      statusBar.hidden=true;
      retryBtn.hidden=true;
      statusText.textContent='';
      if(statusBar.dataset)statusBar.dataset.state='';
      return;
    }
    statusBar.hidden=false;
    if(statusBar.dataset)statusBar.dataset.state=entry.phase==='requesting'?'stopping':entry.phase;
    statusText.textContent=entry.message||'';
    retryBtn.hidden=!entry.retryable;
    retryBtn.disabled=isInFlight(entry);
  }
  function waitingMessage(result,app){
    const raw=typeof result?.text==='string'?result.text.trim():'';
    const isPendingCopy=/请求|等待|发送/.test(raw)&&!/当前轮已停止|已停止|已停下|该轮已结束|当前轮已结束/.test(raw);
    if(raw&&isPendingCopy)return raw;
    if(Agents.cardLayout(app)==='deepseek.v1')return '已发送停止请求，正在等待确认（排队消息仍保留）';
    return '已发送停止请求，正在等待确认…';
  }
  function isConfirmedByReceipt(result){
    if(!result||typeof result!=='object')return false;
    if(result.ended===true)return true;
    if(result.state&&typeof result.state==='object'&&result.state.running===false)return true;
    return false;
  }
  function checkConfirmedByState(entry,me,data){
    if(!entry||!data||entry.phase==='requesting')return null;
    const isCodex=Agents.cardLayout(me.app)==='codex.v1';
    if(isCodex&&Array.isArray(data.recent_turns)&&entry.turn&&entry.turn!=='active'){
      const old=data.recent_turns.find(t=>t&&t.id===entry.turn);
      if(old&&old.status&&old.status!=='inProgress'){
        return entry.phase==='failed'?'':(old.status==='interrupted'?'当前轮已停止':'该轮已结束');
      }
    }
    if(data.available!==false&&data.running===false){
      return entry.phase==='failed'?'':'当前轮已停止';
    }
    const nowTurn=turnKeyOf(data);
    if(data.running&&entry.turn&&entry.turn!=='active'&&nowTurn&&nowTurn!=='active'&&nowTurn!==entry.turn){
      return entry.phase==='failed'?'':'上一轮已结束';
    }
    return null;
  }
  async function refreshProvider(me){
    if(!me)return null;
    const layout=Agents.cardLayout(me.app);
    try{
      if(layout==='codex.v1')return await window.codexUI?.refresh?.(me,true);
      if(layout==='claude.v1')return await window.claudeUI?.refresh?.(me,true);
      if(layout==='deepseek.v1')return await window.deepseekUI?.refresh?.(me);
      if(Agents.isGenericLayout(me.app))return await window.genericAgentUI?.refresh?.(me,true);
    }catch{}
    return null;
  }
  function confirmStopped(me,entry,message){
    clearTimer(entry);
    if(stops.get(entry.key)===entry)stops.delete(entry.key);
    if(isActive(me)){
      syncUI(me);
      if(message)toast(message);
      window.updateSendButton?.();
      window.listTouched?.();
      try{Promise.resolve(window.loadConv?.(true)).catch(()=>{});}catch{}
    }
  }
  function schedulePoll(me,entry){
    if(!entry||entry.phase!=='waiting'||entry.timer!=null||!isActive(me))return;
    entry.timer=setTimeout(async()=>{
      entry.timer=null;
      const current=stops.get(entry.key);
      if(current!==entry||current.phase!=='waiting'||!isActive(me))return;
      if(entry.polls>=MAX_POLLS){
        entry.phase='timeout';
        entry.retryable=true;
        entry.message='已发送停止请求，但尚未确认停止；可重试';
        syncUI(me);
        window.updateSendButton?.();
        return;
      }
      entry.polls+=1;
      await refreshProvider(me);
      const after=stops.get(entry.key);
      if(after===entry&&after.phase==='waiting'&&isActive(me))schedulePoll(me,entry);
    },POLL_MS);
  }
  function buildStopRequest(me,data,operationId){
    const layout=Agents.cardLayout(me.app);
    if(layout==='codex.v1'){
      const expected=data?.active_turn_id||data?.turn_id||data?.modes_now?.turn||'';
      if(!expected)return null;
      return {url:'/api/codex/stop',body:{id:me.id,turn_id:expected,operation_id:operationId}};
    }
    if(layout==='claude.v1'){
      const token=data?.stop_token||'';
      if(!token&&!data?.backend_managed)return {error:'当前缺少停止令牌，请刷新后重试'};
      return {url:'/api/agents/claude/stop',body:{id:me.id,...(token?{token}:{})}};
    }
    if(layout==='deepseek.v1'){
      const expected=data?.turn_id||data?.active_turn_id||data?.modes_now?.turn||'';
      if(!expected)return {error:'当前没有可核实的运行轮次，请刷新后重试'};
      return {url:'/api/deepseek/stop',body:{id:me.id,expected_turn:expected}};
    }
    if(Agents.isGenericLayout(me.app)){
      const expected=data?.turn_id||data?.active_turn_id||data?.modes_now?.turn||(me.app==='antigravity'&&data?.turn_started)||'';
      return {url:'/api/agents/'+encodeURIComponent(me.app)+'/stop',body:{id:me.id,...(expected?{expected_turn:expected}:{})}};
    }
    return null;
  }
  function observeControl(me,data){
    if(!me||!data)return;
    const key=chatKey(me);
    controls.set(key,data);
    const entry=stops.get(key);
    if(entry){
      const confirmed=checkConfirmedByState(entry,me,data);
      if(confirmed!==null){
        confirmStopped(me,entry,confirmed);
        return;
      }
      if(entry.phase==='waiting'&&isActive(me))schedulePoll(me,entry);
    }
  }
  async function requestStop(me,data=null,button=null){
    if(!me||!isActive(me))return;
    const key=chatKey(me);
    const snap=latestState(me,data);
    if(!snap||snap.available===false||!snap.running||!Agents.canNow(me.app,'stop',snap))return;
    const turn=turnKeyOf(snap);
    const existing=stops.get(key);
    if(existing&&existing.turn===turn&&isInFlight(existing)){
      syncUI(me,snap,button);
      return;
    }
    clearTimer(existing);
    const operationId=makeOpId();
    const req=buildStopRequest(me,snap,operationId);
    if(!req)return;
    if(req.error){
      const failed={key,app:me.app,id:me.id,turn,operationId,phase:'failed',message:'停止未执行：'+req.error,timer:null,polls:0,retryable:true};
      stops.set(key,failed);
      syncUI(me,snap,button);
      toast(req.error,true);
      window.updateSendButton?.();
      await refreshProvider(me);
      return;
    }
    const entry={key,app:me.app,id:me.id,turn,operationId,phase:'requesting',message:'正在停止这一轮…',timer:null,polls:0,retryable:false};
    stops.set(key,entry);
    syncUI(me,snap,button);
    window.updateSendButton?.();
    try{
      const r=await api(req.url,req.body);
      if(stops.get(key)!==entry)return;
      if(r&&r.ok===false)throw new Error(r.error||r.text||'停止请求失败');
      if(isConfirmedByReceipt(r)){
        confirmStopped(me,entry,r.text||'当前轮已停止');
        await refreshProvider(me);
        return;
      }
      entry.phase='waiting';
      entry.message=waitingMessage(r,me.app);
      entry.retryable=false;
      if(isActive(me)){
        syncUI(me,snap,button);
        window.updateSendButton?.();
      }
      await refreshProvider(me);
      const after=stops.get(key);
      if(after===entry&&after.phase==='waiting'&&isActive(me))schedulePoll(me,entry);
    }catch(e){
      if(stops.get(key)!==entry)return;
      clearTimer(entry);
      const errMsg=e?.message||'请求失败';
      entry.phase='failed';
      entry.retryable=true;
      entry.message='停止结果未确认：'+errMsg;
      if(isActive(me)){
        syncUI(me,snap,button);
        toast('停止结果未确认：'+errMsg,true);
        window.updateSendButton?.();
      }
      await refreshProvider(me);
    }
  }
  retryBtn.onclick=e=>{
    e?.preventDefault?.();
    e?.stopPropagation?.();
    if(!cur)return;
    return requestStop(cur,latestState(cur),activeButtonFor(cur));
  };
  function onControl(me,data){
    window.interactionUI?.control(me,data);
    const isCodex=Agents.cardLayout(me?.app)==='codex.v1';
    const isGeneric=Agents.isGenericLayout(me?.app);
    if(!me)return;
    observeControl(me,data);
    if(!isActive(me)||(!isCodex&&!isGeneric))return;
    control=data;
    if(!Agents.canNow(me.app,'stop',data)){stop.hidden=true;syncUI(me,data,stop);return;}
    stop.hidden=isCodex?(!data.available||!data.running||!data.active_turn_id):(data.available===false||!data.running);
    syncUI(me,data,stop);
    stop.onclick=()=>requestStop(me,data,stop);
  }
  function syncControl(me,data){
    if(!me||!isActive(me)){syncUI(null);return;}
    if(data)observeControl(me,data);
    syncUI(me,data);
  }
  function onOpen(me){
    stop.hidden=true;
    applyButtonState(stop,null,true);
    for(const btn of document.querySelectorAll?.('#convView .stop-turn')||[]){
      if(btn!==stop)applyButtonState(btn,null,false);
    }
    for(const entry of stops.values())if(!me||entry.key!==chatKey(me))clearTimer(entry);
    syncUI(me);
  }
  window.activityUI={
    onControl,
    syncControl,
    requestStop,
    isStopping:me=>!!me&&isInFlight(stops.get(chatKey(me))),
    stopState:me=>{const e=me?stops.get(chatKey(me)):null;return e?{phase:e.phase,turn:e.turn,message:e.message,retryable:e.retryable}:null;},
    onMode(){},
    onOpen,
  };
})();
