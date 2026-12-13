/* The primary conversation stays mounted. Other tiles share the SideChat reader
   but use bounded polling so six EventSources cannot starve the loopback origin. */
(() => {
  'use strict';
  const MAX = 6;
  const key = c => c && c.app + ':' + c.id;
  const tiles = [];
  const drafts = new Map();
  let host, grid, primary, active, zoomed, preview, moving, marker, undoTimer, undo;
  const byKey = c => tiles.find(t => key(t.conv) === key(c));
  const title = c => c.title || Agents.name(c.app);
  const create = (tag, cls, text) => {
    const n=document.createElement(tag); n.className=cls;
    if (text) n.textContent=text;
    return n;
  };
  function button(parent, text, label, click) {
    const b=create('button','cw-btn',text);
    b.type='button';b.title=label;b.setAttribute('aria-label',label);
    b.onclick=click;parent.append(b);return b;
  }
  function updateTitle(t) {
    const label=title(t.conv);
    t.name.textContent=label;t.name.title=label;
    t.status.textContent=({running:'运行中',waiting:'待处理'})[t.conv.status] || '';
    t.card.dataset.state=t.conv.status || '';
    t.card.dataset.chat=key(t.conv);
    t.card.setAttribute('aria-label',Agents.name(t.conv.app)+' · '+label);
  }
  function activate(t, focus=false) {
    if (!t) return;
    if (zoomed && zoomed!==t) {zoomed=t; layout();}
    active=t;
    for (const x of tiles) x.card.classList.toggle('cw-active',x===active);
    if(focus){
      t.card.scrollIntoView({block:'nearest',inline:'nearest'});
      (t.isMain ? document.getElementById('cvText') : t.card.querySelector('textarea'))?.focus({preventScroll:true});
    }
  }
  function layout() {
    grid.dataset.count=tiles.length;
    grid.classList.toggle('cw-zoom',!!zoomed);
    tiles.forEach((t,i)=>{
      t.card.style.gridArea='p'+(i+1);
      t.card.style.setProperty('--cw-order',i);
      t.index.textContent=i+1;
      t.card.hidden=!!zoomed && zoomed!==t;
      t.controller?.setVisible(!t.card.hidden && !grid.hidden);
      const label=zoomed===t?'还原':'放大';
      t.enlarge.textContent=zoomed===t?'⤡':'⤢';
      t.enlarge.title=label;t.enlarge.setAttribute('aria-label',label);
    });
    if(!active || !tiles.includes(active))active=primary;
    activate(zoomed || active);
    if(!primary.card.hidden && !grid.hidden)window.autoGrow?.();
  }
  function swap(a,b) {
    if(a===b || a<0 || b<0 || !tiles[a] || !tiles[b])return;
    [tiles[a],tiles[b]]=[tiles[b],tiles[a]];
    layout();
  }
  function makeTile(c,isMain=false) {
    const card=create('div','cw-tile'), head=create('div','cw-head'), body=create('div','cw-body');
    const index=create('span','cw-number'), name=create('strong','cw-name'), status=create('span','cw-status');
    const t={card,head,body,index,name,status,conv:{...c},isMain};
    card.setAttribute('role','region');
    head.append(index);
    head.insertAdjacentHTML('beforeend',Agents.icon(c.app));
    head.append(name,status);
    if(isMain) {
      card.classList.add('cw-main');
      button(head,'单窗','退出分屏',()=>exit());
    } else {
      const refresh=button(head,'','刷新对话',()=>t.controller?.refresh());
      refresh.classList.add('cw-refresh');
      refresh.innerHTML='<svg width="14" height="14" viewBox="0 0 20 20" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M16.5 8A6.8 6.8 0 1 0 16 13M16.5 3.5V8h-4.4"/></svg>';
    }
    function zoom(){zoomed=zoomed===t?null:t;active=t;layout();}
    t.enlarge=button(head,'⤢','放大',zoom);
    button(head,'×','移出分屏，不停止对话',()=>remove(t));
    head.ondblclick=e=>{if(!e.target.closest('button'))zoom();};
    head.onpointerdown=e=>{
      if(e.button!==0 || e.target.closest('button') || zoomed)return;
      const startX=e.clientX,startY=e.clientY;
      function move(ev) {
        if(!moving && Math.hypot(ev.clientX-startX,ev.clientY-startY)<6)return;
        moving=t;
        ev.preventDefault();
        display(c,ev.clientX,ev.clientY);
      }
      function end(ev) {
        const slot=preview?.slot;
        window.removeEventListener('pointermove',move,true);
        window.removeEventListener('pointerup',end,true);
        window.removeEventListener('pointercancel',end,true);
        window.removeEventListener('blur',end);
        window.removeEventListener('keydown',escape,true);
        const dragged=moving===t;
        moving=null; clear();
        if(dragged && ev?.type==='pointerup'){
          if(document.elementFromPoint(ev.clientX,ev.clientY)?.closest('#consoleSidebar'))remove(t);
          else if(slot!=null)swap(tiles.indexOf(t),slot);
        }
      }
      function escape(ev){if(ev.key==='Escape')end(ev);}
      window.addEventListener('pointermove',move,true);
      window.addEventListener('pointerup',end,true);
      window.addEventListener('pointercancel',end,true);
      window.addEventListener('blur',end);
      window.addEventListener('keydown',escape,true);
    };
    card.addEventListener('focusin',()=>activate(t));
    card.addEventListener('pointerdown',e=>{
      const guarded = active!==t && e.target.closest('.cside-send,.cside-queue,.cside-stop,#cvBtn,#cvQueueBtn,.stop-turn,#cvOpts button,.cside-cards button,.queue-row button');
      t.guard=!!guarded;activate(t);
    },true);
    card.addEventListener('click',e=>{
      if(t.guard && e.detail){t.guard=false;e.preventDefault();e.stopImmediatePropagation();toast('已选中此对话，再点一次执行');}
    },true);
    card.append(head,body);grid.append(card);updateTitle(t);
    if(isMain)body.append(document.getElementById('convView'));
    else {
      const draft=drafts.get(key(c));
      t.controller=window.consoleSideChatUI.mount(body,{
        draftSettings:draft?.settings,
        sideConv:{...c},monitor:true,delay:Math.min(tiles.length*100,500),
        onTitleChange(label,state){t.conv.title=label;t.conv.status=state;updateTitle(t);}
      });
      if(draft){
        t.controller.setDraftIfEmpty(draft.text);
        t.controller.restoreFiles(draft.files);
      }
      drafts.delete(key(c));
    }
    return t;
  }
  function dispose(t) {
    if(t.controller){
      if(t.controller.hasDraft){
        drafts.set(key(t.conv), {text:t.controller.getDraft(),files:t.controller.draftFiles(),settings:t.controller.draftSettings()});
      }
      t.controller.destroy();
    }
    t.card.remove();
  }
  function exit() {
    if(!grid)return;
    if(tiles.some(t=>t.controller?.busy))return toast('请稍候，分屏中还有消息在发送');
    zoomed=null;clear();
    marker.replaceWith(document.getElementById('convView'));
    for(const t of tiles)dispose(t);
    tiles.length=0; grid.remove();
    grid=primary=active=null;
    delete document.documentElement.dataset.consoleWall;
    window.autoGrow?.();
    window.consoleGlass?.sync();
  }
  function remove(t) {
    if(!tiles.includes(t))return;
    if(tiles.length===2 && tiles.some(x=>x.controller?.busy))return toast('请先等待发送完成');
    if(t.isMain) {
      const next=tiles.find(x=>!x.isMain && !x.controller.hasDraft && !x.controller.busy);
      if(!next || sending)return toast('请先处理其他窗口中的草稿或发送任务');
      const c=next.conv;
      dispose(next);tiles.splice(tiles.indexOf(next),1);
      zoomed=null;
      if(tiles.length===1)exit();else layout();
      window.openConv(c);
      return;
    }
    if(t.controller.busy)return toast('此窗口正在发送，请稍后移出');
    const slot=tiles.indexOf(t), old=t.conv;
    tiles.splice(slot,1);dispose(t);zoomed=null;
    if(tiles.length===1)exit();else layout();
    undo?.remove();clearTimeout(undoTimer);
    undo=create('div','cw-undo','已移出分屏');
    button(undo,'撤销','撤销移出',()=>{undo.remove();add(old,slot);});
    document.body.append(undo);
    undoTimer=setTimeout(()=>undo.remove(),5000);
  }
  function mount() {
    host=document.getElementById('consoleMain');
    grid=create('div','cw-grid');grid.id='consoleWall';
    marker=document.createComment('main conversation');
    document.getElementById('convView').before(marker);
    host.append(grid);
    document.documentElement.dataset.consoleWall='1';
    primary=makeTile(cur,true);tiles.push(primary);
  }
  function add(c,slot) {
    clear();
    if(!c?.id || !c.app || !window.consoleSideChatUI)return;
    if(!cur || document.documentElement.dataset.consoleStage==='new'){
      if(cur && key(c)!==key(cur))window.consoleUI.showChatStage();
      else {window.openConv(c); return;}
    }
    const existing=byKey(c);
    if(existing) {
      if(Number.isInteger(slot))swap(tiles.indexOf(existing),slot);
      activate(existing,true);return;
    }
    if(key(c)===key(cur))return;
    if(tiles.length>=MAX)return toast('已打开 6 个对话，请先移出一个');
    if(!grid)mount();
    zoomed=null;
    const t=makeTile(c);
    tiles.splice(slot??tiles.length,0,t);
    active=t;layout();
  }
  function clear() {preview?.el.remove();preview=null;}
  function display(c,x,y) {
    const main=document.getElementById('consoleMain');
    const bounds=main.getBoundingClientRect();
    if(!c?.id || x<bounds.left || x>bounds.right || y<bounds.top || y>bounds.bottom ||
       document.elementFromPoint(x,y)?.closest('#consoleAuxPane')){clear();return null;}
    const list=grid?tiles.map(t=>t.conv):cur?[cur]:[];
    const from=list.findIndex(v=>key(v)===key(c));
    const n=list.length+(from<0?1:0);
    if(n>MAX){clear();return {blocked:true,hint:'已达 6 个对话，请先移出一个'};}
    if(!preview || preview.n!==n) {
      clear();
      const el=create('div','cw-grid cw-preview');
      el.dataset.count=n;
      for(let i=0;i<n;i++) {
        const box=create('div','cw-outline');box.style.gridArea='p'+(i+1);el.append(box);
      }
      main.append(el);preview={el,n};
    }
    let best=Infinity,slot=0;
    Array.from(preview.el.children).forEach((box,i)=>{
      const r=box.getBoundingClientRect();
      const distance=Math.hypot(Math.max(0,r.left-x,x-r.right),Math.max(0,r.top-y,y-r.bottom));
      if(distance<best){best=distance;slot=i;}
    });
    if(slot!==preview.slot){
      preview.slot=slot;
      if(from>=0)[list[from],list[slot]]=[list[slot],list[from]];else list.splice(slot,0,c);
      Array.from(preview.el.children).forEach((box,i)=>{
        box.classList.toggle('cw-chosen',i===slot);
        box.textContent=(i+1)+'  '+title(list[i]);
      });
    }
    return {slot,hint:from>=0?'交换到第 '+(slot+1)+' 格':'松开并排查看 · '+n+' 个对话'};
  }
  function sync() {
    if(!grid)return;
    grid.hidden=document.documentElement.dataset.consoleStage!=='chat';
    if(!grid.hidden && cur){
      if(key(primary.conv)!==key(cur)) {
        zoomed=null;active=primary;layout();
        const icon=primary.head.querySelector('.mark,.mark-img');
        icon?.remove();primary.name.insertAdjacentHTML('beforebegin',Agents.icon(cur.app));
      }
      primary.conv={...cur};updateTitle(primary);
    }
    for(const t of tiles)t.controller?.setVisible(!grid.hidden && !t.card.hidden);
  }
  function focusExisting(c) {
    const existing=byKey(c);
    if(!existing || existing===primary)return false;
    if(grid.hidden)window.consoleUI.showChatStage();
    activate(existing,true);
    return true;
  }
  document.addEventListener('keydown',e=>{
    if(!grid || grid.hidden || e.isComposing || e.defaultPrevented || overlays.length)return;
    if(e.ctrlKey&&!e.altKey&&!e.shiftKey&&/^[1-6]$/.test(e.key)){
      const t=tiles[Number(e.key)-1];
      if(t){e.preventDefault();activate(t,true);}
    }else if(e.key==='Escape'&&zoomed){zoomed=null;layout();}
  });
  window.consoleWall={add,exit,sync,display,clear,focusExisting,
    has:c=>!!byKey(c),count:()=>tiles.length};
})();
