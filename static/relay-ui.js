(() => {
  if (document.documentElement.dataset.console !== '1') return;
  const chains = new Map();
  const key = c => c && c.app + ':' + c.id;
  const endpoint = ({app,id}) => ({app,id});
  const fmt = n => n < 1000 ? String(n) : (n / 1000).toFixed(1) + 'k';
  const rid = () => crypto.randomUUID().replace(/-/g, '');
  const name = app => Agents.name(app);
  const index = (chain,c) => chain?.segments?.findLastIndex(s => key(s) === key(c)) ?? -1;
  const chat = c => api('/api/chat?app=' + c.app + '&id=' + encodeURIComponent(c.id));
  let active, generation = 0;
  function host(id, cls, before) {
    if ($(id)) return $(id);
    const node = el('div', cls);
    node.id = id;
    node.hidden = true;
    $(before).before(node);
    return node;
  }
  function button(label, cls, click) {
    const b = el('button', cls, label);
    b.type = 'button';
    b.onclick = click;
    return b;
  }
  function fillMenu(box, close) {
    const chain = chains.get(key(cur));
    const prev = chain?.segments?.[index(chain,cur)-1];
    function item(app,title,detail,run,disabled) {
      const b = button('', 'agent-switch-item', () => { close(); run(); });
      b.disabled = !!disabled;
      b.insertAdjacentHTML('afterbegin', Agents.icon(app));
      const labels = el('span','agent-switch-text');
      labels.append(el('strong','',title), el('small','',detail));
      b.append(labels);
      box.append(b);
    }
    if (prev) item(prev.app,'回到 '+name(prev.app)+' 原对话接着做',prev.missing?'原对话找不到了':prev.title,()=>openBack(prev),prev.missing);
    for (const {id} of Agents.list()) {
      if (id !== cur.app && Agents.can(id,'new')) item(id,'换成 '+name(id)+' 接着做','新对话建在 '+name(id)+' 里，原对话不动',()=>openCard(id));
    }
    box.append(el('div','relay-menu-hint','只换模型？用输入框里的模型菜单'));
  }
  function closeCard() {
    active = null;
    if ($('relayCard')) $('relayCard').hidden = true;
  }
  function draft(text) {
    $('cvText').value = text;
    saveDraft(); autoGrow(); updateSendButton();
  }
  function card(app,prev) {
    const box = host('relayCard','relay-card','cvOpts');
    const from = endpoint(cur), ownerKey = key(from);
    const state = {ownerKey, busy:false};
    active = state;
    box.replaceChildren();
    box.hidden = false;
    const title = el('strong','',prev?'回到 '+name(app)+' 原对话接着做':'交给 '+name(app)+' 接着做');
    title.insertAdjacentHTML('afterbegin',Agents.icon(app));
    box.append(title);
    const size = el('span','relay-size'), folder = el('span','relay-folder');
    const url = '/api/console/relay' + (prev?'/back':'');
    const body = prev ? {from,to:endpoint(prev),chain_id:chains.get(ownerKey)?.chain_id} : {from,to_app:app,carry:'smart'};
    let sequence = 0, when = 'wait';
    const running = !prev && (controlStateFor(cur)?.running || cur.status === 'running');
    function choices(label,cls,options,change) {
      const row = el('div','relay-row',label);
      for (const [i,[value,text]] of options.entries()) {
        const b = button(text,cls,()=>{
          for (const other of row.querySelectorAll('button')) other.setAttribute('aria-pressed',String(other === b));
          change(value);
        });
        b.setAttribute('aria-pressed',String(!i));
        row.append(b);
      }
      box.append(row);
      return row;
    }
    async function preview() {
      const seq = ++sequence;
      size.textContent = '正在估算…';
      try {
        const r = await api(url,{...body,dry_run:true});
        if (seq !== sequence) return;
        size.textContent = (prev?'会附上 '+name(from.app)+' 这段的进展，':'')+'约 '+fmt(r.chars)+' 字';
        folder.textContent = r.projectless?'不选文件夹':(r.folder || '').split(/[\\/]/).filter(Boolean).pop() || '';
      } catch { if (seq === sequence) size.textContent = '估算失败'; }
    }
    if (prev) box.append(el('small','',prev.title),size);
    else {
      choices('带上：','relay-carry',[['smart','智能交接摘要'],['full','全文'],['position','只给位置']],v=>{ body.carry=v; preview(); }).append(size);
      const row = el('div','relay-row','文件夹：');
      row.append(folder); box.append(row);
      if (running) choices('原对话还在跑：','relay-when',[['wait','等它跑完再交接'],['parallel','同时进行']],v=>{when=v;}).append(el('span','relay-warn','两家可能改同一个文件'));
      box.append(el('div','relay-note','原对话留在 '+name(from.app)+' 里不动，新对话建在 '+name(app)+' 里。输入框里的话会作为第一句发过去；空着就发「请先读交接内容，再接着做」。'));
      if (window.codexUI?.attachmentCount?.() || window.referencesUI?.count?.()) box.append(el('div','relay-note','图片和引用标签不会带过去，留在原对话的草稿里。'));
    }
    const status = el('div','relay-status');
    const cancel = button('取消 Esc','tp-button',closeCard);
    const send = button('交接并发送 Enter','tp-button primary',submit);
    const actions = el('div','relay-actions');
    actions.append(cancel,send); box.append(status,actions);
    state.submit = submit;
    // The first sentence is typed in the main input, so the caret goes there; Enter hands over, Esc closes.
    $('cvText')?.focus({preventScroll:true});
    preview();
    let lastPayload, requestId;
    async function submit() {
      if (state.busy || key(cur) !== ownerKey) return;
      state.busy = true;
      const buttons = [...box.querySelectorAll('button')];
      buttons.forEach(b=>b.disabled=true);
      const original = $('cvText').value;
      const payload = {...body,first_text:original.trim(),...(running?{when_running:when}:{})};
      const signature = JSON.stringify(payload);
      if (signature !== lastPayload) requestId = rid();
      lastPayload = signature;
      const request_id = requestId;
      status.textContent = '正在交接…';
      try {
        let r = await api(url,{...payload,request_id});
        const deadline = Date.now()+900000;
        while (!prev && r.state !== 'done') {
          if (r.state === 'failed') {
            lastPayload = null;
            throw Error(r.message || '创建失败');
          }
          if (Date.now() >= deadline) throw Error('等待交接超时');
          if (r.state === 'waiting') {
            status.textContent = '等 '+name(from.app)+' 这一轮跑完就交接…';
            cancel.textContent = '放到后台'; cancel.disabled = false;
          }
          await new Promise(resolve=>setTimeout(resolve,1500));
          r = await api(url+'?request_id='+request_id);
        }
        const target = prev || r.new;
        chains.delete(ownerKey); chains.delete(key(target));
        if (key(cur) === ownerKey) {
          const dest = await chat(target);
          if (key(cur) === ownerKey) {
            if ($('cvText').value === original) draft('');
            openConv(dest);
            if (prev) {
              const existing = $('cvText').value;
              draft(r.text+(existing?'\n\n'+existing:''));
              if (existing) toast('交接内容已放进草稿，检查后按 Enter 发送');
              else await window.consoleInput?.main();
            }
            if (active === state) closeCard();
            return;
          }
        }
        toast('已交给 '+name(app)+' 接着做');
      } catch (err) {
        status.textContent = '交接没成功：'+err.message;
        state.busy=false;
        buttons.forEach(b=>b.disabled=false);
        cancel.textContent='取消 Esc';
      }
    }
  }
  function openCard(app) { card(app,null); }
  function openBack(prev) { card(prev.app,prev); }
  async function onOpen(conv) {
    const seq = ++generation;
    if (active?.ownerKey !== key(conv)) closeCard();
    const strip = host('relayStrip','relay-strip','cvMsgs');
    strip.hidden=true; strip.replaceChildren();
    if (window.newChatUI?.isPreview?.(conv)) return;
    let chain;
    try { chain=await api('/api/console/chain?app='+conv.app+'&id='+encodeURIComponent(conv.id)); } catch { return; }
    if (seq !== generation || key(cur) !== key(conv)) return;
    chains.set(key(conv),chain);
    const i=index(chain,conv);
    if (!chain?.chain_id || chain.segments.length < 2 || i < 0) return;
    const segments=chain.segments;
    function link(s,label) {
      const b=button(label,'',async()=>{
        try { const dest=await chat(s); if (seq === generation) openConv(dest); }
        catch (err) { toast(err.message); }
      });
      b.disabled=!!s.missing;
      return b;
    }
    const title=s=>s.missing?'（找不到了）':s.title;
    if (i>0) {
      const p=segments[i-1], h=segments[i].handoff;
      const row=el('div','','接力自 '+name(p.app)+'『'+title(p)+'』 · 交接 '+fmt(h.chars)+' 字 · ');
      row.insertAdjacentHTML('afterbegin',Agents.icon(p.app));
      const pre=el('pre','relay-handoff-text',h.text);
      pre.hidden=true;
      row.append(button('查看交接内容 ›','',()=>{pre.hidden=!pre.hidden;}),link(p,'打开原对话'));
      strip.append(row,pre);
    }
    if (i+1<segments.length) {
      const n=segments[i+1], row=el('div','','已交给 '+name(n.app)+' 接着做 →『'+title(n)+'』');
      row.append(link(n,'打开')); strip.append(row);
    }
    for (const p of chain.pending || []) {
      if (key(p.from)===key(conv) && ['waiting','creating'].includes(p.state)) strip.append(el('div','','正在交给 '+name(p.to_app)+'：'+(p.state==='waiting'?'等这一轮跑完':'正在新建')));
    }
    strip.hidden=false;
  }
  document.addEventListener('keydown',e=>{
    if (!active || (e.target !== $('cvText') && !$('relayCard').contains(e.target)) || e.isComposing || e.keyCode===229 || $('referenceSuggestions')?.getClientRects().length) return;
    if (e.key==='Enter' && !e.shiftKey && !e.altKey) {
      if (e.target.closest?.('button')) return; // Enter on a focused button (取消, 全文…) does what that button says.
      active.submit();
    }
    else if (e.key==='Escape') closeCard();
    else return;
    e.preventDefault(); e.stopImmediatePropagation();
  },true);
  window.relayUI={fillMenu,openCard,openBack,onOpen,isOpen:()=>!!active};
})();
