(() => {
  if (document.documentElement.dataset.console !== '1') return;
  const state = new Map(), expanded = new Set();
  const KIND = {side_chat:'侧问', fork:'分叉', side_session:'子代理', subagent:'子代理', delegated:'派出', manual:'拖入', relay:'接力'};
  const STATUS = {running:'运行中', waiting:'等你处理', failed:'出错', error:'出错', idle:'空闲', done:'已完成', completed:'已完成'};
  const fmt = n => n < 1000 ? String(n) : (n / 1000).toFixed(1) + 'k';
  const keyOf = r => r.app + ':' + r.id;
  const split = k => ({app:k.slice(0,k.indexOf(':')), id:k.slice(k.indexOf(':')+1)});
  const wrap = el('span','linked-chip-wrap');
  wrap.id = 'linkedChipWrap';
  let menu, box, owner, peek;
  function entry(conv) {
    const key = chatKey(conv);
    if (!state.has(key)) state.set(key,{sel:null, mode:'manifest', data:null, settings:null, seq:0, at:0});
    return state.get(key);
  }
  const items = c => state.get(chatKey(c))?.data?.items || [];
  const checked = c => entry(c).sel ?? (entry(c).data?.text ? items(c).map(keyOf) : []);
  const isChecked = (c,k) => checked(c).includes(k);
  const on = c => entry(c).sel === null ? !!entry(c).data?.text : !!entry(c).sel.length;
  function repaint(c) {
    window.referencesUI?.repaint?.();
    if (menu?.classList.contains('is-open') && chatKey(owner) === chatKey(c)) draw();
  }
  async function refresh(c, force=false) {
    if (!c || window.newChatUI?.isPreview?.(c)) return;
    const s = entry(c);
    if (!force && Date.now()-s.at < 15000) return;
    s.at = Date.now();
    const seq = ++s.seq, target = new URLSearchParams({app:c.app,id:c.id});
    const query = new URLSearchParams(target);
    if (s.sel?.length) query.set('linked',s.sel.join(','));
    if (s.mode === 'digest') query.set('mode','digest');
    try {
      const [data,settings] = await Promise.all([api('/api/console/linked-preview?'+query),
        s.settings || api('/api/console/linked-settings?'+target)]);
      if (seq !== s.seq) return;
      if (s.sel?.length === 0) Object.assign(data,{text:null,chars:0,tokens_est:0});
      Object.assign(s,{data,settings});
      repaint(c);
      document.dispatchEvent(new CustomEvent('teleply-linked-changed'));
    } catch {}
  }
  function update(c, changes) {
    Object.assign(entry(c),changes);
    repaint(c);
    refresh(c,true);
  }
  function toggle(c,k,yes) {
    const keys = new Set(checked(c));
    if (yes) keys.add(k); else keys.delete(k);
    update(c,{sel:[...keys]});
  }
  function chip(c) {
    if (!c || window.newChatUI?.isPreview?.(c) || !items(c).length) return null;
    const active = on(c), btn = wrap.querySelector('.linked-chip') || el('button','linked-chip');
    btn.classList.toggle('is-on',active);
    btn.type = 'button';
    btn.setAttribute('aria-haspopup','menu');
    btn.innerHTML = Icons.svg('link',{size:null});
    btn.append(active ? '附带挂靠 '+checked(c).length+' · 约 '+fmt(entry(c).data.chars)+' 字 ▾' : '附带挂靠 0/'+items(c).length+' ▾');
    btn.title = active ? '下一条消息会附带这些挂靠的清单（Alt+L 修改）' : '这次不附带挂靠（Alt+L 选择）';
    btn.onclick = openMenu;
    const hint = el('span','linked-hint','要带上挂靠吗？Alt+L');
    hint.hidden = active || !/挂靠|侧问|子对话|子代理|子任务|结合|汇总/.test($('cvText').value);
    wrap.replaceChildren(btn,hint);
    return wrap;
  }
  function control(type,key,value,change) {
    const input = el('input');
    Object.assign(input,{type,checked:value,onchange:()=>change(input.checked)});
    input.dataset.key = key;
    return input;
  }
  function draw() {
    const c = owner, s = entry(c), focus = document.activeElement?.dataset.key;
    box.replaceChildren(el('div','console-menu-head','下一条消息附带这些挂靠'));
    for (const r of items(c)) {
      const row = el('label','linked-row'), key = keyOf(r);
      row.append(control('checkbox',key,isChecked(c,key),yes=>toggle(c,key,yes)));
      row.insertAdjacentHTML('beforeend',Agents.icon(r.app));
      const words = el('span','linked-row-text');
      const detail = el('small','',[KIND[r.rel_kind] || '挂靠', STATUS[r.status]].filter(Boolean).join(' · '));
      if (r.fresh) detail.append(el('span','linked-fresh',' · 新进展'));
      words.append(el('strong','',r.title),detail);
      row.append(words);
      box.append(row);
    }
    const modes = el('div','linked-modes');
    for (const [mode,label] of [['manifest','只给清单，需要细节时助手自己去读摘要（默认）'],['digest','把摘要正文放进消息']]) {
      const row = el('label');
      const radio = control('radio','mode-'+mode,s.mode===mode,()=>update(c,{mode}));
      radio.name = 'linkedMode';
      row.append(radio,label);
      modes.append(row);
    }
    const auto = el('label','linked-auto');
    const input = control('checkbox','auto',s.settings?.default && !s.settings.off,async yes=>{
      input.disabled = true;
      try {
        s.settings = await api('/api/console/linked-settings',{app:c.app,id:c.id,off:!yes});
        await refresh(c,true);
      } catch (err) { toast(err.message,true); }
      if (owner===c) draw();
    });
    input.disabled = !s.settings?.default;
    if (input.disabled) auto.title = '自动附带在全局设置里关着';
    auto.append(input,'有新进展时自动附带（这条对话）');
    const preview = el('button','linked-peek','看看 '+Agents.name(c.app)+' 会收到什么 ›');
    preview.type = 'button';
    preview.dataset.key = 'peek';
    preview.onclick = ()=>{peek=!peek; draw();};
    const pre = el('pre','linked-peek-text',s.data?.text || '这次不附带。');
    pre.hidden = !peek;
    const foot = el('div','linked-foot'), none = el('button','tp-button','不附带');
    none.type = 'button';
    none.dataset.key = 'none';
    none.onclick = ()=>update(c,{sel:[]});
    foot.append(el('span','',on(c)?'约 '+fmt(s.data.chars)+' 字':'这次不附带'),none);
    box.append(modes,auto,preview,pre,foot);
    if (menu.classList.contains('is-open')) fitOverlays();
    if (focus) box.querySelector('[data-key="'+CSS.escape(focus)+'"]')?.focus({preventScroll:true});
  }
  function openMenu() {
    if (!cur || !items(cur).length) return toast('这条对话还没有挂靠');
    if (!menu) {
      menu = el('div','sheet popover');
      menu.id = 'linkedMenu';
      menu.setAttribute('aria-label','附带挂靠');
      box = el('div','box tp-menu linked-menu-box');
      menu.append(box);
      document.body.append(menu);
      box.onkeydown = e=>{
        // Enter on a focused button presses it; anywhere else it closes the menu.
        if (e.key==='Enter' && !e.target.closest('button')) {
          e.preventDefault(); e.stopPropagation();
          closeSheet(menu.id); $('cvText').focus();
        } else if (['ArrowUp','ArrowDown'].includes(e.key)) {
          e.preventDefault();
          const controls = [...box.querySelectorAll('input:enabled,button:enabled')];
          controls[(controls.indexOf(document.activeElement)+(e.key==='ArrowUp'?-1:1)+controls.length)%controls.length].focus();
        }
      };
    }
    owner = cur; peek = false;
    draw();
    openSheet(menu.id,wrap.querySelector('.linked-chip') || $('cvText'));
    requestAnimationFrame(()=>{if (menu.classList.contains('is-open')) box.querySelector('input')?.focus();});
    refresh(cur,true);
  }
  const labels = {'接力交接':'附带了交接内容','你离开期间':'附带了你离开期间的进展','侧边提问':'附带了主对话的背景','交回结论':'附带了侧问交回的结论','引用':'附带了引用的内容'};
  function decorate(node,m) {
    if (m.role!=='user' || !Array.isArray(m.teleply_context)) return;
    m.teleply_context.forEach(({kind,body},i)=>{
      if (kind!=='挂靠清单' && !Object.hasOwn(labels,kind)) return;
      const count = body.match(/（共 (\d+) 个/)?.[1] ?? (body.match(/^\d+\. /gm)||[]).length;
      const line = el('button','teleply-context-line',kind==='挂靠清单'?'附带了 '+count+' 个挂靠的清单':labels[kind]+' · 约 '+fmt(body.length)+' 字');
      line.type = 'button';
      const key = (m.id || '')+':'+i, pre = el('pre','teleply-context-text',body);
      function sync() {pre.hidden=!expanded.has(key); line.setAttribute('aria-expanded',String(!pre.hidden));}
      line.onclick = ev=>{ev.stopPropagation(); if (pre.hidden) expanded.add(key); else expanded.delete(key); sync();};
      sync(); node.append(line,pre);
    });
  }
  window.linkedUI = {onOpen:c=>refresh(c),refresh,chip,items,isChecked,toggle,openMenu,decorate,
    hasFresh:c=>items(c).some(r=>r.fresh),sent:c=>update(c,{sel:null,mode:'manifest',at:0}),
    bodyFor(c) {
      const s = state.get(chatKey(c)), body = {};
      if (s?.sel != null) body.linked = s.sel.map(split);
      if (s?.mode==='digest') body.linked_mode = 'digest';
      return body;
    }};
  document.addEventListener('focusin',e=>{if(e.target.id==='cvText' && cur) refresh(cur);});
  document.addEventListener('input',e=>{if(e.target.id==='cvText' && cur) chip(cur);});
})();
