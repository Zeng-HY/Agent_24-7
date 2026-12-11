(() => {
  // The 停止当前轮 button in a Codex conversation's title bar, shown while a turn runs (codex-ui.js reports the turn).
  // Until 10-12 this file also built the 任务 page (待处理 / 运行中 / 已完成 / 待核对), its sidebar entry and the summary
  // bar over the conversation list; the sidebar now lists conversations by project instead (sidebar-ui.js).
  let control=null;const stopping=new Map();
  const stop=el('button','stop-turn');stop.type='button';stop.hidden=true;stop.setAttribute('aria-label','停止当前轮');stop.title='停止这一轮';document.querySelector('.cv-top .cv-title').after(stop);window.navigationUI?.tapTick?.(stop);
  const style=el('style');style.textContent='.stop-turn{position:relative;display:inline-flex;align-items:center;justify-content:center;flex:none;width:40px;height:40px;padding:0;border:0;border-radius:999px;background:#fff1f2;color:var(--red);cursor:pointer}.stop-turn[hidden]{display:none}.stop-turn::before{content:"";display:block;width:13px;height:13px;border-radius:3px;background:currentColor}.stop-turn:disabled{opacity:.45;cursor:default}';document.head.append(style);
  function onControl(me,data){
    window.interactionUI?.control(me,data);
    const isCodex=Agents.cardLayout(me?.app)==='codex.v1';
    const isGeneric=Agents.isGenericLayout(me?.app);
    if(!cur||cur.app!==me?.app||cur.id!==me?.id||(!isCodex&&!isGeneric))return;
    control=data;
    if(isCodex){
      if(!Agents.canNow(me.app,'stop',data)){stop.hidden=true;return;}
      const wait=stopping.get(me.id);
      if(wait){const old=(data.recent_turns||[]).find(t=>t.id===wait);if(old&&old.status!=='inProgress'){stopping.delete(me.id);toast(old.status==='interrupted'?'当前轮已停止':'该轮已结束');}}
      stop.hidden=!data.available||!data.running||!data.active_turn_id;stop.disabled=stopping.has(me.id);stop.setAttribute('aria-busy',stop.disabled?'true':'false');
      const expected=data.active_turn_id;
      stop.onclick=async()=>{if(!cur||cur.id!==me.id||!expected)return;stopping.set(me.id,expected);stop.disabled=true;stop.setAttribute('aria-busy','true');
        const operation=[...crypto.getRandomValues(new Uint8Array(16))].map(v=>v.toString(16).padStart(2,'0')).join('');
        try{const r=await api('/api/codex/stop',{id:me.id,turn_id:expected,operation_id:operation});if(r.ended){stopping.delete(me.id);toast(r.text);}await codexUI.refresh(me,true);}
        catch(e){stopping.delete(me.id);stop.disabled=false;stop.setAttribute('aria-busy','false');toast('停止结果未确认：'+e.message,true);await codexUI.refresh(me,true);}
      };
      return;
    }
    if(!Agents.canNow(me.app,'stop',data)){stop.hidden=true;return;}
    const key=chatKey(me);
    stop.hidden=data.available===false||!data.running;
    stop.disabled=stopping.has(key);stop.setAttribute('aria-busy',stop.disabled?'true':'false');
    stop.onclick=async()=>{if(!cur||chatKey(cur)!==key)return;stopping.set(key,true);stop.disabled=true;stop.setAttribute('aria-busy','true');
      try{const r=await api('/api/agents/'+encodeURIComponent(me.app)+'/stop',{id:me.id,...(data.turn_id?{expected_turn:data.turn_id}:{})});stopping.delete(key);toast(r.text||'当前轮已停止');await window.genericAgentUI?.refresh(me,true);await loadConv(true);}
      catch(e){stopping.delete(key);stop.disabled=false;stop.setAttribute('aria-busy','false');toast('停止结果未确认：'+e.message,true);await window.genericAgentUI?.refresh(me,true);}
    };
  }
  window.activityUI={onControl,onMode(){},onOpen(){stop.hidden=true;}};
})();
