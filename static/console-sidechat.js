(() => {
  'use strict';

  const commandsCache = new Map();
  function cached(cache, url) {
    if (!cache.has(url)) cache.set(url, window.api(url).catch(error => {
      cache.delete(url);
      throw error;
    }));
    return cache.get(url);
  }
  function node(tag, cls, text) {
    const el = document.createElement(tag);
    if (cls) el.className = cls;
    if (text != null) el.textContent = text;
    return el;
  }
  function button(label, action, cls) {
    const el = node('button', cls, label);
    el.type = 'button';
    el.onclick = action;
    return el;
  }
    const enc = encodeURIComponent;
  const hasVal = v => v !== '' && v !== null && v !== undefined;
  const EFFORT_ZH = {off: '关', none: '无', minimal: '最低', low: '低', medium: '中', high: '高', xhigh: '极高', max: '最高', ultra: 'Ultra', persistent: 'Persistent'};
  const CARET_SVG = Icons.svg('chevron-down', {size: null, cls: 'cside-caret'});
  const CHECK_SVG = Icons.svg('check', {size: null, cls: 'cside-check'});
  const KIND_LABELS = {side_chat: '侧问', fork: '分叉', side_session: '子代理', delegated: '派出', manual: '拖入'};

  function mount(containerEl, options = {}) {
    const agents = window.Agents;
    const parent = options.parentConv && {...options.parentConv};
    let conv = options.sideConv && {...options.sideConv};
    const available = agents.list().filter(agent => agents.can(agent.id, 'new'));
    const preferred = parent?.app || agents.ids()[0];
    let app = conv?.app || (available.some(a => a.id === preferred) ? preferred : available[0]?.id);
    let quote = options.quoteText || '', mode = options.initialMode || '', picked = {}, carry = 'smart', carrySeq = 0;
    let updateSelection = null;
    let sideRuntime = null;
    let createId = '', createSig = '', control = null, unconfirmed = null;
    const expanded = new Map();
    const expanding = new Set();
    async function readFull(m, row) {
      if (!m.id || expanding.has(m.id) || m.streaming || !conv) return;
      expanding.add(m.id);
      const owner=conv;
      try {
        const full=await window.api('/api/chat/message?app='+enc(owner.app)+'&id='+enc(owner.id)+'&message='+enc(m.id));
        if (dead || owner!==conv || !row.isConnected || full.id!==m.id || full.truncated || typeof full.text!=='string')return;
        expanded.set(m.id,full);
        records=records.map(v=>v.id===m.id?{...v,...full,truncated:false}:v);
        paint();
      } catch { /* The explicit expand action remains available. */ }
      finally{expanding.delete(m.id);}
    }
    const visibleMessages=new IntersectionObserver(entries=>{
      for(const entry of entries) if(entry.isIntersecting){
        visibleMessages.unobserve(entry.target);
        if(entry.target.isConnected)readFull(entry.target._short,entry.target);
      }
    },{rootMargin:'140px'});
    function releaseRow(row) {
      visibleMessages.unobserve(row);
      row._disposeImages?.();
    }
    let dead = false, busy = false, source, timer, boost = 0;
    let handingBack=false, handbackNote='', noteTimer;
    let loading, queued = false, records = [], lastTitle, lastStatus;
    let openPop = null, isVisible = true, dirty = false, lastRefreshAt = 0, liveSettingsSeq = 0;
    let codexLiveSettings = null, codexBaseSettings = null, codexEdited = false;
    let settingsSignature = '', settingsLoading = false, lastSettingsAt = 0;
    const wall = !!options.monitor;

    const root = node('section', 'cside');
    const header = node('header', 'cside-header');
    const setup = node('div', 'cside-setup');
    const quoteBox = node('div', 'cside-quote');
    const pane = node('div', 'cside-pane');
    const msgs = node('div', 'cside-msgs');
    function syncSource() {
      if (conv?.app && conv.id) Object.assign(msgs.dataset, {app:conv.app, id:conv.id, title:conv.title || ''});
      else for (const key of ['app','id','title']) delete msgs.dataset[key];
    }
    syncSource();
    const latest = button('↓ 最新回复', bottom, 'cside-latest');
    const historyTools=node('div','history-tools cside-history');
    const history=window.readingUI.historyPager(msgs,loadOlder);
    historyTools.append(history.btn);
    msgs.tabIndex=0;
    let beforeCursor=null;
    function setHistory(page){
      beforeCursor=page.has_more && page.next_cursor || null;
      history.btn.hidden=!beforeCursor;
    }
    function withExpanded(m){
      const full=expanded.get(m.id);
      return full && m.truncated && !m.streaming && full.text.startsWith(m.text) && full.text.length>=(m.length||0)
        ? {...m,...full,truncated:false} : m;
    }
    async function loadOlder(valid){
      if(dead || !conv || !beforeCursor)return false;
      const owner=conv,before=beforeCursor;
      const page=await window.readingUI.previousPage(owner,before);
      if(!valid() || dead || owner!==conv || beforeCursor!==before)return false;
      // A newer, already expanded tail wins over any overlapping older row.
      const known=new Set(records.map(m=>m.id));
      const incoming=(page.messages||[]).filter(m=>!known.has(m.id));
      const top=msgs.getBoundingClientRect().top;
      const anchor=Array.from(msgs.children).find(n=>n.getBoundingClientRect().bottom>top);
      const y=anchor?.getBoundingClientRect().top;
      const oldHeight=msgs.scrollHeight, oldScroll=msgs.scrollTop;
      setHistory(page);
      if(incoming.length){
        records=window.messageProjection.merge(records,incoming.map(withExpanded),true);
        paint(true);
      }
      if(anchor?.isConnected)msgs.scrollTop+=anchor.getBoundingClientRect().top-y;
      else msgs.scrollTop=oldScroll+msgs.scrollHeight-oldHeight;
      return !!beforeCursor;
    }
    const composer = node('div', 'cside-composer');
    const refChips = node('div', 'reference-chips cside-refs');
    const input = node('textarea');
    input.rows = 1;
    input.placeholder = '输入侧边问题…';
    input.setAttribute('aria-label', wall ? '输入消息' : '侧边对话消息');
    const composerFoot = node('div', 'cside-composer-foot');
    const settingsBar = node('div', 'cside-settings');
    settingsBar.setAttribute('role','group');
    settingsBar.setAttribute('aria-label','当前对话设置');
    const send = button('发送', () => submit(null), 'cside-send');
    const queueBtn = button('排队', () => submit('queue'), 'cside-queue');
    queueBtn.title = '排队 (Ctrl+Enter)';
    queueBtn.hidden = true;
    const stop = button('停止', interrupt, 'cside-stop');
    stop.title='停止当前轮';
    const controls = node('div', 'cside-actions');
    controls.append(stop, queueBtn, send);
    const meter = !wall && window.usageMeter?.attach ? window.usageMeter.attach({app: () => app || '', runtime: () => conv ? sideRuntime : null}) : null;
    if (meter) controls.prepend(meter.button);
    // Each side tab owns its own pictures. No references to the main draft.
    const photos = [], documents = [], previews = node('div','cside-photos');
    const chooser = node('input');
    chooser.type='file'; chooser.multiple=true; if(!wall)chooser.accept='image/*'; chooser.hidden=true;
    const add=button('',()=>chooser.click(),'cside-add');
    const addLabel=wall?'添加图片或文件':'添加图片';
    add.title=addLabel; add.setAttribute('aria-label',add.title);
    add.innerHTML=icon('plus');
    const notice=node('div','cside-notice');
    notice.setAttribute('role','status');
    let draftId='';
    const submissions=new Map();
    composerFoot.append(add,settingsBar,controls);
    composer.append(chooser,previews,refChips,input,notice,composerFoot);
    pane.append(historyTools,msgs,latest);
    const cards = node('div', 'cside-cards');
    const deck = window.pendingCardsUI?.mount?.({host:cards, input});
    const nativeCards = window.genericCards?.mount?.(cards, refresh);
    let refs = null;
    function attachRefs() {
      refs = window.referencesUI.attach(input, {
        owner: () => conv ? {app, id:conv.id, title:conv.title || '', folder:conv.folder || '', cwd:conv.cwd || ''} : null,
        kinds:['chat','skill','slash'], chips:refChips, anchor:composer, app:() => app,
        slash:() => cached(commandsCache, '/api/composer/commands?app=' + enc(app) +
          (conv ? '&id=' + enc(conv.id) : '')).then(data => data.items || [])
      });
    }
    if (window.referencesUI) attachRefs();
    else addEventListener('teleply-references-ready', attachRefs, {once:true});
    root.append(header, setup, pane, cards, quoteBox, composer);
    containerEl.append(root);
    latest.hidden = stop.hidden = true;

    function closePop() {
      if (!openPop) return;
      openPop.pop.hidden = true;
      openPop.btn.setAttribute('aria-expanded', 'false');
      openPop = null;
    }

    function onDocPointerDown(e) {
      if (openPop && !openPop.wrap.contains(e.target)) {
        closePop();
      }
    }
    document.addEventListener('pointerdown', onDocPointerDown, true);

    function fail(err) { if (!dead) window.toast?.(err.message || String(err), true); }
    function acceptsPhotos(){
      if(!app)return false;
      if(conv)return agents.canNow(app,'attachments',control);
      return mode!=='fork' && (app==='claude' || ['codex','deepseek'].includes(app)||agents.can(app,'new_attachments'));
    }
    function discard(photo){
      URL.revokeObjectURL(photo.url);
      if(conv && photo.id && agents.isLegacy(app)){
        window.filesUI?.discardImage(conv.id,photo);
      }
    }
    function renderPhotos(){
      previews.replaceChildren();
      for(const doc of documents){
        const tile=node('div','cside-document');
        tile.title=doc.file.name;
        tile.innerHTML=icon('file');
        const remove=button('×',()=>{
          if(busy)return;
          const i=documents.indexOf(doc);if(i<0)return;
          documents.splice(i,1);
          if(doc.ref&&!unconfirmed)window.filesUI?.discard(doc.ref);
          renderPhotos();input.focus();
        },'cside-remove');
        remove.setAttribute('aria-label','移除 '+doc.file.name);
        tile.append(node('span','',doc.file.name),remove);previews.append(tile);
      }
      for(const photo of photos){
        const tile=node('div','cside-photo');
        const show=button('',()=>window.codexUI?.previewImage(photo),'cside-thumb');
        const img=node('img'); img.src=photo.url;img.alt=photo.name;
        show.append(img);show.setAttribute('aria-label','预览 '+photo.name);
        const remove=button('×',()=>{
          if(busy)return;
          const i=photos.indexOf(photo);if(i<0)return;
          photos.splice(i,1);discard(photo);
          if(!photos.length && (!conv || !input.value && !documents.length && !quote))draftId='';
          renderPhotos();input.focus();
        },'cside-remove');
        remove.setAttribute('aria-label','移除 '+photo.name);
        tile.append(show,remove);previews.append(tile);
      }
      syncAction();
    }
    function addPhotos(files){
      if(dead||busy)return;
      if(!acceptsPhotos())return fail(Error('当前会话无法添加图片'));
      const all=Array.from(files);
      if(!all.length)return;
      const items=all.filter(f=>f.type.startsWith('image/'));
      const docs=all.filter(f=>!f.type.startsWith('image/'));
      if(docs.length&&!wall)return fail(Error('这里目前仅支持图片'));
      if(documents.length+docs.length>10)return fail(Error('每条消息最多 10 个文件'));
      if(docs.some(f=>!f.size||f.size>100*1024*1024))return fail(Error('请选择非空且不超过 100 MB 的文件'));
      if(photos.length+items.length>5)return fail(Error('每条消息最多 5 张图片'));
      if(items.some(f=>f.size>20*1024*1024)||
         photos.reduce((n,p)=>n+p.file.size,0)+items.reduce((n,f)=>n+f.size,0)>50*1024*1024)
        return fail(Error('单张最多 20 MB，合计最多 50 MB'));
      for(const file of docs)documents.push({file});
      for(const file of items)photos.push({file,name:file.name||'图片',url:URL.createObjectURL(file)});
      renderPhotos();input.focus();
    }
    chooser.onchange=()=>{addPhotos(chooser.files);chooser.value='';};
    input.onpaste=e=>{
      const data=e.clipboardData;
      if(!data?.files.length || !wall && data.getData('text/plain') && ![...data.files].some(f=>f.type.startsWith('image/')))return;
      e.preventDefault();addPhotos(data.files);
    };
    root.addEventListener('dragover',e=>{
      if(!e.dataTransfer?.types.includes('Files'))return;
      e.preventDefault();e.stopPropagation();
      const can=acceptsPhotos()&&!busy;
      e.dataTransfer.dropEffect=can?'copy':'none';
      composer.classList.toggle('composer-drop-target',can);
    });
    root.addEventListener('dragleave',e=>{
      if(!root.contains(e.relatedTarget))composer.classList.remove('composer-drop-target');
    });
    root.addEventListener('drop',e=>{
      composer.classList.remove('composer-drop-target');
      if(!e.dataTransfer?.types.includes('Files'))return;
      e.preventDefault();e.stopPropagation();addPhotos(e.dataTransfer.files);
    });
    async function uploadDocuments(){
      if(!documents.length)return [];
      if(!wall || !conv || !acceptsPhotos())throw Error('当前会话不支持文件');
      for(const doc of documents){
        if(dead)throw Error('分屏已关闭');
        if(!doc.ref)doc.ref=await window.filesUI.uploadForConversation(doc.file,conv);
      }
      return documents.map(doc=>doc.ref);
    }
    async function uploadPhotos(){
      if(!photos.length)return [];
      if(!acceptsPhotos())throw Error('当前会话不支持图片，请移除后再发');
      if(!conv && !draftId)draftId=(await window.api('/api/chat/new/draft',{})).request_id;
      if(!conv && !draftId)throw Error('未能创建图片草稿');
      const legacy=!conv || agents.isLegacy(app);
      const route=legacy?'/api/codex/upload':'/api/agents/'+enc(app)+'/upload';
      for(const photo of photos){
        if(dead)throw Error('侧聊已关闭');
        if(photo.id)continue;
        const query=new URLSearchParams(conv?{app,id:conv.id}:{draft:draftId});
        query.set('name',photo.name);
        const response=await fetch(route+'?'+query,{method:'POST',body:photo.file,
          headers:{'Content-Type':photo.file.type||'application/octet-stream','X-Teleply-Protocol':'2'}});
        const result=await response.json();
        if(!response.ok||!result.id)throw Error(result.error||'未能添加图片');
        photo.id=result.id;
      }
      return photos.map(p=>p.id);
    }
    function switchingBlocked(){
      if(photos.length)fail(Error('请先发送或移除这条侧聊中的图片'));
      return busy || !!photos.length;
    }
    let composing=false;
    function syncAction(){
      const running=!!conv && !!control?.running && agents.canNow(app,'stop',control);
      const canStop=running && (app!=='claude'||!!control.stop_token) &&
        (app!=='codex'||!!(control.active_turn_id||control.turn_id)) && (app!=='deepseek'||!!(control.turn_id||control.active_turn_id));
      const content=!!(input.value.trim()||photos.length||documents.length);
      const draft=!!(content||quote||composing);
      const supportsImages=acceptsPhotos();
      add.hidden=false;
      add.disabled=busy || !supportsImages || (!wall && photos.length>=5);
      add.title=!supportsImages ? (agents.noteNow?.(app,'attachments',control)||'当前会话暂不支持图片') :
        !wall && photos.length>=5?'每条消息最多 5 张图片':addLabel;
      previews.inert=busy;
      stop.hidden=!canStop || draft || busy;
      send.hidden=!stop.hidden;
      send.disabled=busy || composing || !app || !content || !!((photos.length||documents.length)&&!supportsImages);
      const steer=control?.modes_now ? control.modes_now.enter==='steer' : control?.running && agents.modesNow(app,control).includes('steer');
      const label=busy?'提交中…':steer?'插话':'发送';
      // Whitespace inside the SVG must not replace the pressed icon on textarea blur.
      if(send.textContent.trimEnd()!==label || !send.hasAttribute('aria-label')){
        send.textContent=label;
        send.setAttribute('aria-label',label);
        if(!busy)send.insertAdjacentHTML('beforeend',icon('send'));
        send.classList.toggle('cside-round',!busy);
      }
      send.title=send.textContent;
      notice.textContent=handbackNote || ((photos.length||documents.length) && !supportsImages ? add.title : '');
      queueBtn.hidden=!conv || !draft || busy;
      queueBtn.disabled=busy || composing || !content;
    }
    function sizeInput() {
      syncAction();
      input.style.height = 'auto';
      const rawH = input.scrollHeight;
      const maxH = wall ? 88 : 148;
      input.style.height = Math.min(maxH, rawH) + 'px';
      input.style.overflowY = rawH > maxH ? 'auto' : 'hidden';
    }
    function bottom() {
      msgs.scrollTop = msgs.scrollHeight;
      latest.hidden = true;
    }
    function nearBottom() { return atMessageEnd(msgs,55); }
    msgs.onscroll = () => { if (nearBottom()) latest.hidden = true; };

    function drawQuote() {
      syncAction();
      if (!conv) updateSelection?.();
      quoteBox.replaceChildren();
      quoteBox.hidden = !quote;
      if (!quote) return;
      const details = node('details');
      details.append(node('summary', '', '引用摘录 · ' + quote.replace(/\s+/g, ' ').slice(0, 42)), node('blockquote', '', quote));
      const remove = button('×', () => { quote = ''; drawQuote(); }, 'cside-quote-rm');
      remove.setAttribute('aria-label', '移除引用');
      remove.disabled = busy;
      quoteBox.append(details, remove);
    }

    function brand(el, id) {
      el.insertAdjacentHTML('afterbegin', agents.icon(id));
    }

    function makeCapsuleDropdown(prefixLabel, items, initialValue, onPick) {
      const wrap = node('div', 'cside-picker');
      const btn = node('button', 'cside-picker-btn');
      btn.type = 'button';
      btn.setAttribute('aria-haspopup', 'listbox');
      const kind=prefixLabel ? '推理强度' : (settingsBar.querySelector('.cside-picker') ? '模式或权限' : '模型');
      wrap.dataset.setting=kind;
      btn.title=kind;
      btn.setAttribute('aria-expanded', 'false');
      const pop = node('div', 'cside-pop');
      pop.setAttribute('role', 'listbox');
      pop.hidden = true;
      let currentVal = items.some(it => it.value === initialValue) ? initialValue : (items[0]?.value ?? '');

      function syncLabel() {
        const hit = items.find(it => it.value === currentVal) || items[0];
        const txt = hit ? hit.buttonLabel || hit.label : '默认';
        btn.replaceChildren();
        btn.setAttribute('aria-label',kind+' · '+txt);
        btn.title=kind+' · '+txt;
        if (prefixLabel && !wall) btn.append(node('span', 'cside-picker-prefix', prefixLabel));
        btn.append(node('span', 'cside-picker-val', txt));
        btn.insertAdjacentHTML('beforeend', CARET_SVG);
      }

      function buildMenu() {
        pop.replaceChildren();
        for (const it of items) {
          const active = it.value === currentVal;
          const opt = node('button', 'cside-pop-item' + (active ? ' is-selected' : ''));
          opt.type = 'button';
          opt.setAttribute('role', 'option');
          opt.title=it.label;
          opt.setAttribute('aria-selected', String(active));
          opt.append(node('span', 'cside-pop-label', it.label));
          if (active) opt.insertAdjacentHTML('beforeend', CHECK_SVG);
          opt.onclick = ev => {
            ev.stopPropagation();
            closePop();
            btn.focus({preventScroll:true});
            if(it.value===currentVal)return;
            currentVal = it.value;
            syncLabel();
            onPick(currentVal);
          };
          pop.append(opt);
        }
      }

      btn.onclick = ev => {
        ev.stopPropagation();
        if (busy) return;
        if (openPop && openPop.btn === btn) {
          closePop();
          return;
        }
        closePop();
        buildMenu();
        pop.hidden = false;
        btn.setAttribute('aria-expanded', 'true');
        openPop = {wrap, btn, pop};
        // Keep the menu inside its own tile, including the rightmost picker
        // in a narrow six-way split. The host clips overflowing content.
        const bounds=root.getBoundingClientRect(), anchor=wrap.getBoundingClientRect();
        pop.style.maxHeight=Math.max(68,Math.min(230,anchor.top-bounds.top-14))+'px';
        pop.style.left=Math.min(0,bounds.right-anchor.left-pop.offsetWidth-7)+'px';
      };

      wrap.onkeydown=e=>{
        if(e.key==='Escape'&&!pop.hidden){
          e.preventDefault();e.stopPropagation();closePop();btn.focus();return;
        }
        if(!['ArrowDown','ArrowUp','Home','End'].includes(e.key))return;
        e.preventDefault();e.stopPropagation();
        if(pop.hidden)btn.click();
        const rows=[...pop.children];
        if(!rows.length || pop.hidden)return;
        const idx=rows.indexOf(document.activeElement);
        const next=e.key==='Home'?0:e.key==='End'?rows.length-1:idx<0?
          Math.max(0,rows.findIndex(r=>r.classList.contains('is-selected'))):
          (idx+(e.key==='ArrowDown'?1:-1)+rows.length)%rows.length;
        rows[next].focus();
      };
      wrap.onfocusout=e=>{if(openPop?.wrap===wrap && e.relatedTarget && !wrap.contains(e.relatedTarget))closePop();};
      syncLabel();
      wrap.append(btn, pop);
      return {wrap, getValue: () => currentVal};
    }

    function collectExistingBranches() {
      const raw = typeof options.getExistingBranches === 'function'
        ? options.getExistingBranches(parent)
        : (options.existingBranches || parent?.branches || []);
      if (!Array.isArray(raw)) return [];
      const seen = new Set();
      return raw.filter(b => {
        if (!b || !b.id) return false;
        const bApp = b.app || parent?.app || app;
        const k = bApp + ':' + b.id;
        if (seen.has(k)) return false;
        seen.add(k);
        return true;
      });
    }

    function switchIntoExisting(branchItem) {
      if (switchingBlocked()) return;
      closePop();
      const targetApp = branchItem.app || parent?.app || app;
      const nextConv = {
        ...branchItem,
        app: targetApp,
        cwd: branchItem.cwd || parent?.cwd || '',
        folder: branchItem.folder || parent?.folder || '',
      };
      if (options.onSwitchBranch?.({...nextConv}) === false) return;
      draftId='';records=[];control=null;sideRuntime=null;
      conv = nextConv; syncSource();
      app = targetApp;
      live();
    }

    function showCarry() {
      return !!parent && mode !== 'fork';
    }

    function startup() {
      closePop();
      pane.hidden = true;
      setup.hidden = false;
      settingsBar.hidden = false;

      const headWrap = node('div', 'cside-head-meta');
      headWrap.append(node('strong', '', parent ? '关联主对话：' + (parent.title || parent.id) : '新建侧边对话'));
      if (parent?.cwd || parent?.folder) {
        headWrap.append(node('small', '', parent.cwd || parent.folder));
      }
      header.replaceChildren(headWrap);

      const card = node('div', 'cside-launch-card');
      const secTitle = node('div', 'cside-sec-label', '选择回答助手');
      const chips = node('div', 'cside-chips');
      for (const agent of available) {
        const chip = button(agents.name(agent.id), () => {
          if (agent.id === app || switchingBlocked()) return;
          app = agent.id;
          mode = '';
          startup();
        }, 'cside-agent-chip');
        brand(chip, agent.id);
        chip.setAttribute('aria-pressed', String(agent.id === app));
        chips.append(chip);
      }
      card.append(secTitle, chips);

      const sameParentAgent = parent && parent.app === app && ['claude', 'codex'].includes(app);
      if (!mode || (mode === 'fork' && !sameParentAgent) || (mode === 'cross_agent' && parent?.app === app)) {
        mode = parent && parent.app !== app ? 'cross_agent' : (options.initialMode === 'fork' && sameParentAgent ? 'fork' : 'side_chat');
      }
      picked = {};

      const hint = node('p', 'cside-mode-hint');
      const carrySection = node('div');
      const segments = node('div', 'cside-seg cside-carry');
      const size = node('small', 'cside-carry-size');
      const fmt = n => n < 1000 ? String(n) : (n / 1000).toFixed(1) + 'k';
      function refreshCarry() {
        const seq = ++carrySeq;
        carrySection.hidden = !showCarry();
        if (!showCarry()) {
          if (mode === 'fork') hint.textContent = '继承主对话完整前文，适合顺着当前思路往另一个方向深挖，不打断主线。';
          else hint.textContent = '开启独立侧边上下文，不干扰左侧主对话。';
          return;
        }
        for (const btn of segments.children) btn.setAttribute('aria-pressed', String(btn.value === carry));
        if (carry === 'selection') {
          hint.textContent = '只带主对话标题和你选中的文字。';
          size.textContent = quote ? '约 ' + fmt(quote.length) + ' 字' : '只带标题';
        } else if (carry === 'full') {
          hint.textContent = '带上主对话最近的原文（最多 1.2 万字）和你选中的文字。';
          size.textContent = '较长，最多 1.2 万字';
        } else {
          hint.textContent = '带上遥应整理的主对话摘要和你选中的文字，' + (parent.app === app ? '侧问' : '别家助手') + '能接上前面在做什么。';
          size.textContent = '约 1.2k 字以内';
          window.api('/api/console/digest?' + new URLSearchParams({app: parent.app, id: parent.id, mode: 'smart', cache_only: '1'}))
            .then(result => {
              if (seq === carrySeq && Number.isFinite(result?.chars)) size.textContent = '约 ' + fmt(result.chars) + ' 字';
            }).catch(() => {});
        }
      }
      if (parent) {
        const label = node('div', 'cside-sec-label', '带入主对话');
        for (const [value, title] of [['selection', quote ? '只带选中的文字' : '只带标题'], ['smart', '智能摘要'], ['full', '全文']]) {
          const btn = button(title, () => { carry = value; refreshCarry(); }, 'cside-seg-btn');
          btn.value = value;
          segments.append(btn);
        }
        updateSelection = () => {
          segments.firstChild.textContent = quote ? '只带选中的文字' : '只带标题';
          if (carry === 'selection' && showCarry()) refreshCarry();
        };
        carrySection.append(label, segments, size);
      }
      if (sameParentAgent) {
        const modeTitle = node('div', 'cside-sec-label', '上下文方式');
        const modes = node('div', 'cside-seg');
        function choose(value) {
          if (busy || (value!==mode && switchingBlocked())) return;
          mode = value;
          syncAction();
          for (const segBtn of modes.children) segBtn.setAttribute('aria-pressed', String(segBtn.value === value));
          refreshCarry();
          input.placeholder = value === 'fork' ? '输入分叉后的下一步问题…' : '输入侧边问题…';
        }
        for (const [value, label] of [['side_chat', '💬 侧边提问'], ['fork', '⑂ 继承前文分叉']]) {
          const segBtn = button(label, () => choose(value), 'cside-seg-btn');
          segBtn.value = value;
          modes.append(segBtn);
        }
        choose(mode);
        card.append(modeTitle, modes);
      } else {
        refreshCarry();
      }
      if (parent) card.append(carrySection);
      card.append(hint);

      const branches = collectExistingBranches();
      const nodes = [card];
      if (branches.length) {
        const brCard = node('div', 'cside-existing-card');
        brCard.append(node('div', 'cside-sec-label', '继续已有支线（' + branches.length + '）'));
        const brList = node('div', 'cside-existing-list');
        for (const b of branches.slice(0, 8)) {
          const bApp = b.app || parent?.app || app;
          const row = node('button', 'cside-existing-item');
          row.type = 'button';
          const tag = node('span', 'cside-kind-badge kind-' + (b.kind || 'side_chat'), KIND_LABELS[b.kind] || '侧问');
          const iconSpan = node('span', 'cside-existing-icon');
          iconSpan.innerHTML = agents.icon(bApp);
          const name = node('span', 'cside-existing-title', b.title || '未命名支线');
          row.append(iconSpan, tag, name);
          if (b.status === 'running') row.append(node('span', 'cside-mini-dot', ''));
          row.onclick = () => switchIntoExisting(b);
          brList.append(row);
        }
        brCard.append(brList);
        nodes.push(brCard);
      }

      setup.replaceChildren(...nodes);
      settingsBar.replaceChildren();
      if (app) loadSettings(settingsBar, app);
      syncAction();
    }

    async function loadSettings(box, forApp) {
      try {
        const data = await window.api('/api/chat/new/options?app=' + enc(forApp));
        if (dead || conv || app !== forApp || !composerFoot.contains(box)) return;
        box.replaceChildren();
        const models = Array.isArray(data.models) ? data.models : [];
        const auto = agents.modelDefault(data);
        let effortWrap = null;

        function rebuildEfforts(modelId) {
          if (effortWrap) { effortWrap.remove(); effortWrap = null; }
          const hit = models.find(m => (m.id ?? m.model_id ?? m.value) === (modelId || auto.id));
          const efforts = hit?.efforts || data.efforts || data.reasoning_efforts || [];
          if (!Array.isArray(efforts) || !efforts.length) { delete picked.effort; return; }
          const opts = [{value: '', label: '默认档位'}];
          for (const item of efforts) {
            const value = typeof item === 'string' || typeof item === 'number' ? item : (item.value ?? item.id ?? item.name);
            if (hasVal(value)) opts.push({value, label: item.label || item.name || EFFORT_ZH[value] || String(value)});
          }
          const rawDef = modelId ? hit?.default_effort : auto.effort ?? data.defaults?.effort ?? data.default_effort;
          const defEff = hasVal(rawDef) ? rawDef : '';
          const initEff = opts.some(o => o.value === defEff) ? defEff : '';
          if (modelId && hasVal(initEff)) picked.effort = initEff; else delete picked.effort;
          const dd = makeCapsuleDropdown('推理', opts, initEff, val => {
            if (!modelId && auto.id) {
              if (hasVal(val)) picked.model = auto.id; else delete picked.model;
            }
            if (hasVal(val)) picked.effort = val; else delete picked.effort;
          });
          box.append(dd.wrap);
          effortWrap = dd.wrap;
        }

        if (models.length) {
          const opts = [{value: '', label: '自动', buttonLabel: auto.label || '默认模型'}];
          for (const item of models) {
            const value = typeof item === 'string' ? item : (item.id ?? item.model_id ?? item.value ?? item.name);
            if (hasVal(value)) opts.push({value, label: item.label || item.name || String(value)});
          }
          const rawDefModel = data.defaults?.model ?? data.default_model;
          const defModel = hasVal(rawDefModel) ? rawDefModel : '';
          const initModel = opts.some(o => o.value === defModel) ? defModel : '';
          if (hasVal(initModel)) picked.model = initModel; else delete picked.model;
          const dd = makeCapsuleDropdown('', opts, initModel, val => {
            if (hasVal(val)) picked.model = val; else delete picked.model;
            rebuildEfforts(val);
          });
          box.append(dd.wrap);
          rebuildEfforts(initModel);
        } else {
          rebuildEfforts('');
        }
      } catch (err) { if (!conv && app === forApp) fail(err); }
    }

    function showHandbackNote(text){
      clearTimeout(noteTimer);
      handbackNote=notice.textContent=text;
      noteTimer=setTimeout(()=>{handbackNote='';if(!dead)syncAction();},5000);
    }
    async function doHandback(mode,selection){
      handingBack=true;
      liveHeader();
      try{await window.referencesUI.handback({app,id:conv.id},parent,mode,selection);}
      catch(err){showHandbackNote('交回没成功：'+err.message);}
      finally{handingBack=false;if(!dead)liveHeader();}
    }
    function openHandbackMenu(){
      const btn=header.querySelector('.cside-handback');
      if(!btn || btn.disabled)return;
      if(openPop?.btn===btn){closePop();return;}
      closePop();
      const wrap=btn.parentElement,pop=wrap.querySelector('.cside-pop'),sel=getSelection();
      const selection=sel?.rangeCount && msgs.contains(sel.getRangeAt(0).commonAncestorContainer)
        ? Array.from(sel.toString().trim()).slice(0,2000).join('') : '';
      const choices=[['smart','交回智能摘要'],['last_reply','交回最后一条回复']];
      if(selection)choices.push(['selection','交回我选中的部分']);
      pop.replaceChildren();
      for(const [mode,label] of choices){
        const item=button(label,()=>{closePop();doHandback(mode,selection);},'cside-pop-item');
        item.setAttribute('role','menuitem');
        pop.append(item);
      }
      pop.onkeydown=e=>{
        if(e.key==='Escape'){e.preventDefault();e.stopPropagation();closePop();btn.focus();return;}
        if(!['ArrowDown','ArrowUp'].includes(e.key))return;
        e.preventDefault();
        const items=[...pop.children],i=items.indexOf(document.activeElement);
        items[(i+items.length+(e.key==='ArrowDown'?1:-1))%items.length].focus();
      };
      openPop={wrap,btn,pop};
      btn.setAttribute('aria-expanded','true');
      pop.hidden=false;
      pop.firstChild.focus();
    }
    function liveHeader() {
      const title = conv.title || '侧边对话', status = conv.status || 'idle', kind = conv.kind || 'side_chat';
      const ready=!!parent && records.some(m=>m.role==='assistant' && m.text?.trim());
      const sig = [title,status,kind,ready,handingBack].join('|');
      if (sig === lastTitle && status === lastStatus) return;
      lastTitle = sig; lastStatus = status;
      const name = node('strong', 'cside-live-title', title);
      brand(name, conv.app);
      const kindBadge = node('span', 'cside-kind-badge kind-' + kind, KIND_LABELS[kind] || '侧问');
      const badge = node('span', 'cside-status', status === 'running' ? '运行中' : status === 'waiting' ? '等待处理' : '就绪');
      badge.classList.toggle('running', status === 'running');
      if(openPop && header.contains(openPop.wrap))closePop();
      header.replaceChildren(name, kindBadge, badge);
      const headBtns = node('div', 'cside-head-btns');
      if(parent){
        const wrap=node('div','cside-handback-wrap'),pop=node('div','cside-pop');
        const btn=button(handingBack?'正在交回…':'把结论交回主对话',openHandbackMenu,'cside-handback');
        btn.disabled=!ready || handingBack;
        btn.title=ready?'把结论交回主对话（Ctrl+Shift+Enter）':'侧问有回复后才能交回';
        btn.setAttribute('aria-keyshortcuts','Control+Shift+Enter');
        btn.setAttribute('aria-haspopup','menu');
        btn.setAttribute('aria-expanded','false');
        btn.onmousedown=e=>e.preventDefault();
        pop.setAttribute('role','menu');
        pop.hidden=true;
        wrap.append(btn,pop);
        headBtns.append(wrap);
      }
      if (options.onPromoteToMain) headBtns.append(button('在主区打开', () => options.onPromoteToMain({...conv}), 'cside-ghost-btn'));
      headBtns.append(button('刷新', refresh, 'cside-ghost-btn'));
      header.append(headBtns);
      if(parent)header.append(node('div','cside-sub',(KIND_LABELS[kind]||'侧问')+' · 挂在『'+(parent.title||parent.id)+'』下'));
      syncAction();
      options.onTitleChange?.(title, status);
    }

    function paint(prepend=false) {
      const follow = nearBottom();
      const visible=[...submissions.values()].filter(item=>item.app===app && item.id===conv?.id);
      const list=[...records,...visible.filter(item=>!records.some(m=>messageProjection.matches(m,item)))];
      // Preserve DOM nodes (selection, open tools, image observers) when
      // history is inserted in front of the current reading position.
      const oldRows = new Map(Array.from(msgs.children,n=>[n._rowKey,n]));
      const toolsAtBoundary = prepend && msgs.firstElementChild?.classList.contains('cside-tools') ?
        msgs.firstElementChild : null;
      let index = 0, changed = false;
      for (let i = 0; i < list.length;) {
        const m = list[i++];
        const tools = [];
        if (m.role === 'tool') {
          tools.push(m);
          while (list[i]?.role === 'tool') tools.push(list[i++]);
        }
        const sent=visible.find(item=>m===item || messageProjection.matches(m,item));
        const signature = JSON.stringify([tools.length ? tools : m,sent?.label,sent?.cancel]);
        const key=sent?'outbox:'+sent.rid:m.role+':'+(m.display_id||m.id||m.source_id||i);
        // A prepend may extend the tool group straddling the page boundary.
        // Keep its open state even when the first tool (and key) changes.
        const old=oldRows.get(key);
        oldRows.delete(key);
        const position=msgs.children[index++];
        if (old?._signature === signature) {
          if(old!==position)msgs.insertBefore(old,position||null);
          continue;
        }
        let row;
        if (tools.length) {
          row = node('details', 'cside-tools');
          row.open = !!old?.open || !!(toolsAtBoundary?.open &&
            tools.some(t=>'tool:'+(t.display_id||t.id||t.source_id)===toolsAtBoundary._rowKey));
          row.append(node('summary', '', '已执行 ' + tools.length + ' 步操作'));
          for (const t of tools) row.append(node('pre', '', t.text || t.command || t.path || t.name || '工具操作'));
        } else if (m.role === 'assistant') {
          row = node('div', 'cside-reply reply-text');
          if (window.renderMarkdown) row.innerHTML = window.renderMarkdown(m.text || '', true);
          else row.textContent = m.text;
          for (const a of row.querySelectorAll('a[data-result-key],a[data-file-href]')) a.setAttribute('href', '#');
          const pictures = (m.files || []).filter(f => f.view==='image' && f.path && f.state!=='missing');
          for (const f of pictures) {
            const existing=[...row.querySelectorAll('.local-image')].some(a=>{
              try {return decodeURIComponent(a.dataset.resultKey).replace(/^file:\/\/\//i,'').replaceAll('\\','/')===f.path.replaceAll('\\','/');}
              catch{return false;}
            });
            if(existing)continue;
            const a=node('a','local-image'),img=node('img');img.alt=f.name||'图片';
            a.dataset.resultKey=f.path;a.append(img,node('span','','读取图片'));row.append(a);
          }
          row._disposeImages=window.consolePreviewUI?.attachImages?.(row,{...conv},conv?.cwd||'',m.files||[]);
        } else row = node('div', m.role === 'user' ? 'cside-user' : 'cside-note', m.text);
        // Carried background (侧边提问 block) shows as one line under the question, like main-thread bubbles.
        if (m.role === 'user') window.linkedUI?.decorate(row, m);
        if (m.role === 'user' && m.images?.length) window.codexUI?.renderImages(row,m.images);
        if(sent){
          if(sent.rejected){
            const restore=()=>{
              if((input.value || photos.length || documents.length || quote) && (draftId!==sent.draftId || input.value!==sent.draft)){fail(Error('请先处理当前草稿'));return false;}
              input.value=sent.draft;quote=sent.quote;draftId=sent.draftId;
              photos.splice(0,photos.length,...sent.photos);documents.splice(0,documents.length,...sent.documents);
              renderPhotos();drawQuote();sizeInput();return true;
            };
            const details=node('details',''),title='没发出去'+(sent.attempts>1?'（第 '+sent.attempts+' 次）':'')+' ›';
            details.append(node('summary','',title),node('div','',sent.label),
              button('重发',()=>{if(restore())submit(sent.requested);}),button('恢复草稿',restore),
              button('移除',()=>{submissions.delete(sent.draftId);paint();}));
            row.append(details);
          }else if(sent.label){
            const note=node('div','delivery-note',sent.label);note.style.cssText='font-size:12px;color:var(--muted)';
            if(sent.cancel)note.append(' · ',button('取回',async()=>{
              try{const res=await window.api('/api/agents/'+enc(sent.app)+'/queue',{id:sent.id,action:'cancel',request_id:sent.rid});
                if(res.ok){sent.cancel=false;sent.label='已取消';paint();}}
              catch(err){fail(Error(({409:'已经送出，取不回了',400:'这一家不支持取回'})[err.status] || err.message));}
            }));
            row.append(note);
          }
        }
        if(m.truncated && !m.streaming && m.id && ['assistant','user'].includes(m.role)){
          row._short=m;
          const last=row.querySelector('.code-wrap:last-child .code-copy');
          if(last)last.disabled=true;
          row.append(button('展开全文',()=>readFull(m,row),'cside-expand'));
          visibleMessages.observe(row);
        }
        row._signature = signature;
        row._rowKey = key;
        msgs.insertBefore(row,position||null);
        if(old){releaseRow(old);old.remove();}
        changed = true;
      }
      for(const old of oldRows.values()){releaseRow(old);old.remove();changed=true;}
      if(prepend)return;
      if (changed && follow) bottom();
      else if (changed) latest.hidden = false;
    }

    msgs.addEventListener('contextmenu', event => {
      const link = event.target.closest('a[data-file-href],a[data-result-key]');
      if (!conv || !link || !window.consoleFileMenu?.open) return;
      event.preventDefault();
      window.consoleFileMenu.open(event, {origin:'sidechat', owner:{app:conv.app,id:conv.id,cwd:conv.cwd||''},
        href:link.dataset.fileHref || link.dataset.resultKey});
    });

    msgs.addEventListener('click', event => {
      const copy = event.target.closest('button.code-copy[data-copy-fragment]');
      if (copy) {
        event.stopPropagation();
        const fragment = JSON.parse(copy.dataset.copyFragment);
        if (navigator.clipboard) navigator.clipboard.writeText(fragment).then(() => { copy.textContent = '已复制'; }, fail);
        else {
          const buffer = node('textarea');
          buffer.value = fragment;
          root.append(buffer);
          buffer.select();
          if (document.execCommand('copy')) copy.textContent = '已复制';
          buffer.remove();
          copy.focus();
        }
        return;
      }
      const link = event.target.closest('a[data-file-href],a[data-result-key]');
      if (!link) return;
      event.preventDefault(); event.stopPropagation();
      const req = {app: conv.app, id: conv.id, cwd: conv.cwd || '', href: link.dataset.fileHref || link.dataset.resultKey, title: link.textContent};
      if (options.onOpenFile) options.onOpenFile(req);
      else window.consoleAuxUI?.openPreview?.(req);
    });

    function refresh() {
      if (dead || !conv) return;
      if (loading) { queued = true; return loading; }
      loading = (async () => {
        do {
          queued = false;
          try {
            const target = conv;
            const limit=window.readingUI.pageSize;
            const readPage=n=>window.api('/api/chat?app='+enc(target.app)+'&id='+enc(target.id)+'&n='+n,null,20000);
            const tailSize=records.length?(wall ? 30 : 60):limit;
            let page=await readPage(tailSize);
            if(dead || conv!==target)return;
            if(tailSize<limit && page.has_more && !records.some(m=>m.id===page.messages?.[0]?.id))
              page=await readPage(limit);
            if (dead || conv !== target) return;
            const needsState = !options.monitor || !control || target.status!==page.status || page.status==='running' || page.status==='waiting' || root.contains(document.activeElement);
            const prefix=agents.isLegacy(target.app)?'/api/':'/api/agents/';
            const state = needsState ? await window.api(prefix + enc(target.app) + '/state?id=' + enc(target.id) + '&silent=1',null,20000).catch(() => null) : control;
            if (dead || conv !== target) return;
            control = state;
            sideRuntime = state?.runtime || page.runtime || null;
            meter?.update();
            if (agents.isGenericLayout(target.app) && !Array.isArray(state?.pending)) {
              deck?.clear();
              nativeCards?.paint(conv, state);
            } else {
              nativeCards?.clear();
              deck?.show(conv, state?.pending, {refresh});
            }
            if(wall)syncTileSettings(target,state);
            syncAction();
            if (!input.placeholder.startsWith('写给 ')) input.placeholder=wall?'输入消息…':control?.modes_now?.enter==='steer'?'补充消息…':'继续追问…';
            lastRefreshAt = Date.now();
            dirty = false;
            const firstLoad=!records.length;
            const incoming=(page.messages||[]).map(withExpanded);
            const overlap=page.has_more && !page.reset && incoming.length ?
              records.findIndex(m=>m.id===incoming[0].id) : -1;
            if(overlap>=0){
              records=records.slice(0,overlap).concat(incoming);
            }else{
              history.reset();
              setHistory(page);
              records=incoming;
            }
            for(const id of expanded.keys())if(!records.some(m=>m.id===id))expanded.delete(id);
            for (const key of ['title', 'status', 'cwd', 'folder', 'kind']) if (page[key]) conv[key] = page[key];
            if (state && agents.isGenericLayout?.(app)) {
              if (state.status) conv.status = state.status;
            }
            liveHeader(); paint();
            if(firstLoad)history.fillSparse(()=>records);
          } catch (err) { fail(err); }
        } while (queued && !dead);
      })().finally(() => { loading = null; });
      return loading;
    }

    // Wall polling already fetched each tile's own state. Avoid another
    // state request per panel or replacing a menu or a pending user choice.
    function syncTileSettings(target,state){
      if(dead || busy || settingsLoading || openPop || codexEdited)return;
      const signature=JSON.stringify([state?.available,state?.settings,state?.capabilities_now?.settings,
        state?.catalog?.models,state?.mode_label,state?.permission_available]);
      if(signature===settingsSignature && (settingsBar.querySelector('.cside-picker') || Date.now()-lastSettingsAt<15000))return;
      settingsSignature=signature;
      lastSettingsAt=Date.now();
      settingsLoading=true;
      loadLiveSettings({...target},state).finally(()=>{
        settingsLoading=false;
        if(dead || !wall || conv!==target || settingsBar.querySelector('.cside-picker'))return;
        const again=button('重试读取',()=>{settingsSignature='';control=null;refresh();},'cside-picker-btn');
        again.title='重新读取此对话的模型和推理设置';
        settingsBar.replaceChildren(again);settingsBar.hidden=false;
      });
    }

    async function loadLiveSettings(target, observed) {
      if (!target?.app || !target?.id || dead) return;
      const seq = ++liveSettingsSeq;
      const stale = () => dead || !conv || conv.app !== target.app || conv.id !== target.id || seq !== liveSettingsSeq;
      try {
        if (target.app === 'codex') {
          const s = observed===undefined ? await window.api('/api/codex/state?id=' + enc(target.id)) : observed;
          if (stale() || codexEdited) return;
          if(!s?.available){settingsBar.replaceChildren();return;}
          const supported=agents.settingsNow('codex',s);
          const saved = options.draftSettings;
          options.draftSettings=null;
          codexBaseSettings = {...(s.settings || {})};
          codexLiveSettings = {...codexBaseSettings};
          if(saved && ['model','effort','mode'].every(k=>saved.base[k]===codexBaseSettings[k])){
            codexLiveSettings={...saved.next};
            codexEdited=true;
          }
          const models = Array.isArray(s.catalog?.models) ? s.catalog.models : [];
          settingsBar.replaceChildren();
          let effortNode = null, modeWrap = null;
          function edit(change) {
            codexLiveSettings={...codexLiveSettings,...change};
            codexEdited=['model','effort','mode'].some(k=>(codexLiveSettings[k]??'')!==(codexBaseSettings[k]??''));
            syncAction();
          }
          function buildCodexEffort(modelId) {
            effortNode?.remove();
            effortNode=null;
            const hit=models.find(m=>m.id===modelId);
            const efforts=Array.isArray(hit?.efforts)?hit.efforts:[];
            if(!efforts.length || !supported.includes('effort'))return;
            const opts=efforts.map(v=>({value:v,label:EFFORT_ZH[v]||String(v)}));
            const actual=codexLiveSettings.effort;
            if(!efforts.includes(actual))opts.unshift({value:actual??'',label:actual||'默认'});
            const dd=makeCapsuleDropdown('推理',opts,actual??'',val=>edit({effort:val||null}));
            if(modeWrap)modeWrap.before(dd.wrap);else settingsBar.append(dd.wrap);
            effortNode=dd.wrap;
          }
          if(models.length && supported.includes('model')){
            const mOpts=models.map(m=>({value:m.id,label:m.name||m.id}));
            const current=codexLiveSettings.model;
            if(!models.some(m=>m.id===current))mOpts.unshift({value:current??'',label:current||'默认模型'});
            const mDd=makeCapsuleDropdown('',mOpts,current??'',val=>{
              if(val===codexLiveSettings.model)return;
              const hit=models.find(m=>m.id===val);
              const effort=val===codexBaseSettings.model ? codexBaseSettings.effort :
                hit?.efforts?.includes(codexLiveSettings.effort) ? codexLiveSettings.effort : hit?.default_effort;
              edit({model:val||null,effort:effort??null});
              buildCodexEffort(val);
            });
            settingsBar.append(mDd.wrap);
          }
          if(supported.includes('mode')){
            modeWrap=makeCapsuleDropdown('',[{value:'default',label:'普通执行'},{value:'plan',label:'计划模式'}],
              codexLiveSettings.mode||'default',val=>edit({mode:val})).wrap;
            settingsBar.append(modeWrap);
          }
          buildCodexEffort(codexLiveSettings.model);
          settingsBar.hidden = !settingsBar.childElementCount;
          return;
        }

        if (target.app === 'claude') {
          const [cat, st] = await Promise.all([
            window.api('/api/claude/catalog', {id: target.id}).catch(() => null),
            observed===undefined ? window.api('/api/claude/state?id=' + enc(target.id)).catch(() => null) : observed,
          ]);
          if (stale() || (!cat && !st)) return;
          settingsBar.replaceChildren();
          if (Array.isArray(cat?.model) && cat.model.length) {
            const curM = cat.model.find(m => m.selected)?.name || cat.model[0].name;
            const mDd = makeCapsuleDropdown('', cat.model.map(m => ({value: m.name, label: m.name})), curM, async val => {
              try {
                await window.api('/api/claude/setting', {id: target.id, kind: 'model', name: val, expected_model: cat.model_id});
                loadLiveSettings(target);
              } catch (err) { fail(err); if(!stale())loadLiveSettings(target); }
            });
            settingsBar.append(mDd.wrap);
          }
          if (Array.isArray(cat?.effort) && cat.effort.length) {
            const first = cat.effort[0];
            if (first.range) {
              const r = first.range, eOpts = [];
              for (let v = r.min; r.step > 0 && v <= r.max && v < r.min + 20 * r.step; v += r.step) {
                eOpts.push({value: v, label: r.labels?.[String(v)] || ('第 ' + (Math.round((v - r.min) / r.step) + 1) + ' 档')});
              }
              if (eOpts.length) {
                const eDd = makeCapsuleDropdown('推理', eOpts, r.value, async val => {
                  try { await window.api('/api/claude/setting', {id: target.id, kind: 'effort', name: first.name, value: val, expected_model: cat.model_id}); }
                  catch (err) { fail(err); if(!stale())loadLiveSettings(target); }
                });
                settingsBar.append(eDd.wrap);
              }
            } else {
              const curE = cat.effort.find(e => e.selected)?.name || cat.effort[0].name;
              const eDd = makeCapsuleDropdown('推理', cat.effort.map(e => ({value: e.name, label: e.name})), curE, async val => {
                try { await window.api('/api/claude/setting', {id: target.id, kind: 'effort', name: val, expected_model: cat.model_id}); }
                catch (err) { fail(err); if(!stale())loadLiveSettings(target); }
              });
              settingsBar.append(eDd.wrap);
            }
          }
          if (Array.isArray(st?.mode_options) && st.mode_options.length) {
            const curWord = String(st.mode_label || st.settings?.mode || '').trim().split(/\s+/)[0].toLowerCase();
            const mOpts = st.mode_options.map(m => {
              const w = String(m.name || '').trim().split(/\s+/)[0];
              return {value: m.name, label: w || m.name, word: w.toLowerCase()};
            });
            const initMode = mOpts.find(o => o.word === curWord)?.value || mOpts[0].value;
            const modeDd = makeCapsuleDropdown('', mOpts, initMode, async val => {
              try { await window.api('/api/claude/setting', {id: target.id, kind: 'mode', name: val}); }
              catch (err) { fail(err); if(!stale())loadLiveSettings(target); }
            });
            settingsBar.append(modeDd.wrap);
          }
          settingsBar.hidden = !settingsBar.childElementCount;
          return;
        }

        if (target.app === 'deepseek') {
          const [st, cat, perms] = await Promise.all([
            observed===undefined ? window.api('/api/deepseek/state?id=' + enc(target.id)).catch(() => null) : observed,
            window.api('/api/deepseek/models').catch(() => null),
            window.api('/api/deepseek/permissions?id=' + enc(target.id)).catch(() => null),
          ]);
          if (stale() || !st?.available) return;
          settingsBar.replaceChildren();
          const flatModels = [];
          for (const g of cat?.groups || []) {
            for (const m of g.models || []) flatModels.push({provider: g.id, ...m});
          }
          if (flatModels.length) {
            const curModel = st.settings?.model || flatModels[0].id;
            const mDd = makeCapsuleDropdown('', flatModels.map(m => ({value: m.id, label: m.name || m.id})), curModel, async val => {
              const hit = flatModels.find(m => m.id === val);
              if (!hit) return;
              const eff = hit.reasoning?.efforts?.[0]?.id;
              try {
                await window.api('/api/deepseek/model', {id: target.id, settings: {provider: hit.provider, model: hit.id, ...(eff ? {reasoningEffort: eff} : {})}});
                loadLiveSettings(target);
              } catch (err) { fail(err); if(!stale())loadLiveSettings(target); }
            });
            settingsBar.append(mDd.wrap);
            const hit = flatModels.find(m => m.id === curModel);
            const efforts = hit?.reasoning?.efforts || [];
            if (efforts.length > 1) {
              const curEff = st.settings?.reasoningEffort || efforts[0].id;
              const eDd = makeCapsuleDropdown('推理', efforts.map(e => ({value: e.id, label: e.name || e.id})), curEff, async val => {
                try { await window.api('/api/deepseek/model', {id: target.id, settings: {provider: hit.provider, model: hit.id, ...(val ? {reasoningEffort: val} : {})}}); }
                catch (err) { fail(err); if(!stale())loadLiveSettings(target); }
              });
              settingsBar.append(eDd.wrap);
            }
          }
          if (Array.isArray(perms?.options) && perms.options.length && st.permission_available !== false) {
            const pDd = makeCapsuleDropdown('', perms.options.map(o => ({value: o.value, label: o.name, confirm: o.confirm, desc: o.description})), perms.current, async val => {
              const opt = perms.options.find(o => o.value === val);
              if (opt?.confirm && window.askConfirm && !(await window.askConfirm('「' + opt.name + '」：' + (opt.desc || '') + '。确定切换吗？'))) {
                loadLiveSettings(target); return;
              }
              try { await window.api('/api/deepseek/permission', {id: target.id, preset: val, confirmed: !!opt?.confirm}); }
              catch (err) { fail(err); if(!stale())loadLiveSettings(target); }
            });
            const trigger = pDd.wrap.querySelector('button');
            if (trigger) {
              const label = trigger.querySelector('span') || trigger;
              label.textContent = window.genericCards?.permissionLabel?.({...perms,current_label:label.textContent}) ?? label.textContent;
            }
            settingsBar.append(pDd.wrap);
          }
          settingsBar.hidden = !settingsBar.childElementCount;
          return;
        }

        const choices = await window.api('/api/agents/' + enc(target.app) + '/choices?id=' + enc(target.id)).catch(() => null);
        if (stale() || !choices) return;
        const paintGeneric = ch => {
          if (stale() || !ch) return;
          settingsBar.replaceChildren();
          if (ch.model?.options?.length) {
            const mList = ch.model.options;
            const inherited = !(ch.model.overridden ?? ch.model.current);
            const mOpts = [{value: '', label: '自动', buttonLabel: mList.find(m => m.id === ch.model.detected)?.label || '默认模型'},
              ...mList.map(m => ({value: m.id, label: m.label}))];
            const curVal = inherited ? '' : (ch.model.current || '');
            const curObj = mList.find(m => m.id === (ch.model.current || ch.model.detected));
            const curEffort = ch.model.current ? ch.model.effort : ch.model.detected_effort;
            const mDd = makeCapsuleDropdown('', mOpts, curVal, async val => {
              const nextObj = mList.find(m => m.id === val);
              const eff = nextObj?.efforts?.some(e => e.id === curEffort) ? curEffort : nextObj?.default_effort;
              try {
                const res = await window.api('/api/agents/' + enc(target.app) + '/choose', {id: target.id, kind: 'model', value: val, effort: val ? eff : undefined});
                if (res?.choices) paintGeneric(res.choices);
              } catch (err) { fail(err); if(!stale())loadLiveSettings(target); }
            });
            settingsBar.append(mDd.wrap);
            if (curObj?.efforts?.length) {
              const curEff = curEffort || curObj.default_effort;
              const eDd = makeCapsuleDropdown('推理', curObj.efforts.map(e => ({value: e.id, label: e.label})), curEff, async val => {
                try {
                  const res = await window.api('/api/agents/' + enc(target.app) + '/choose', {id: target.id, kind: 'model', value: curObj.id, effort: val});
                  if (res?.choices) paintGeneric(res.choices);
                } catch (err) { fail(err); if(!stale())loadLiveSettings(target); }
              });
              settingsBar.append(eDd.wrap);
            }
          }
          if (ch.permission?.options?.length) {
            const inherited = ch.permission.source && window.genericCards?.globalPermissionOption?.(ch.permission);
            const globalChoice = inherited
              ? {value:'', label:inherited.name, desc:inherited.description, confirm:inherited.confirm}
              : {value:'', label:'默认权限'};
            const pOpts = [globalChoice, ...ch.permission.options.map(p => ({value: p.value, label: p.name, confirm: p.confirm, desc: p.description}))];
            const pDd = makeCapsuleDropdown('', pOpts, ch.permission.current || '', async val => {
              const hit = pOpts.find(p => p.value === val);
              if (hit?.confirm && window.askConfirm && !(await window.askConfirm(hit.label + '？' + (hit.desc || '')))) {
                paintGeneric(ch); return;
              }
              try {
                const res = await window.api('/api/agents/' + enc(target.app) + '/choose', {id: target.id, kind: 'permission', value: val, confirmed: !!hit?.confirm});
                if (res?.choices) paintGeneric(res.choices);
              } catch (err) { fail(err); if(!stale())loadLiveSettings(target); }
            });
            const trigger = pDd.wrap.querySelector('button');
            if (trigger) {
              const label = trigger.querySelector('.cside-picker-val') || trigger;
              label.textContent = window.genericCards?.permissionLabel?.(ch.permission) ?? label.textContent;
            }
            settingsBar.append(pDd.wrap);
          }
          settingsBar.hidden = !settingsBar.childElementCount;
        };
        paintGeneric(choices);
      } catch { /* Non-fatal: sending still works even if live settings are temporarily unavailable. */ }
    }

    function live() {
      closePop();
      setup.replaceChildren();
      setup.hidden = true;
      settingsBar.replaceChildren();
      settingsBar.hidden = true;
      codexLiveSettings = null;
      codexBaseSettings = null;
      codexEdited = false;
      control = null;
      queueBtn.hidden = true;
      pane.hidden = false;
      input.placeholder = '继续追问…';
      liveHeader();
      if (dead) return;
      history.reset();beforeCursor=null;
      settingsSignature='';
      if(!wall)loadLiveSettings({...conv});
      source?.close();
      clearInterval(timer);
      if(options.monitor) {
        // EventSource is intentionally reserved for the primary conversation:
        // six SSE connections would starve other HTTP/1 requests on localhost.
        input.placeholder='输入消息…';
        const poll=async()=>{
          if(dead)return;
          if(isVisible && !document.hidden && !busy) await refresh();
          if(dead)return;
          timer=setTimeout(poll, conv.status==='running' || conv.status==='waiting' || root.contains(document.activeElement) ? 3000 : 15000);
        };
        timer=setTimeout(poll, options.delay||0);
        return;
      }
      const onStreamEvent = () => {
        if (dead) return;
        const panel = root.closest('.console-aux-panel');
        const activeTab = isVisible && (!panel || panel.classList.contains('is-active'));
        if (!activeTab || document.hidden) {
          dirty = true;
          return;
        }
        refresh();
      };
      source = new EventSource('/api/events?app=' + enc(app) + '&id=' + enc(conv.id));
      source.onmessage = onStreamEvent;
      source.addEventListener('update', onStreamEvent);
      timer = setInterval(() => {
        if (document.hidden) return;
        const panel = root.closest('.console-aux-panel');
        const activeTab = isVisible && (!panel || panel.classList.contains('is-active'));
        if (!activeTab) return;
        if (source && source.readyState === 1 && Date.now() - lastRefreshAt < 8000) return;
        if (conv.status === 'running' || conv.status === 'waiting' || Date.now() < boost ||
            (!control && root.contains(document.activeElement) && Date.now()-lastRefreshAt>8000)) refresh();
      }, 2400);
      refresh();
    }

    async function interrupt() {
      if (stop.disabled) return;
      stop.disabled = true;
      const target=conv, base = '/api/agents/' + enc(app);
      const expected=control?.active_turn_id || control?.turn_id || control?.turn_anchor || control?.turn_started;
      try {
        const state = await window.api(base + '/state?id=' + enc(target.id) + '&fresh=1');
        if (dead || target!==conv) return;
        const turn=state.active_turn_id||state.turn_id;
        if(!state.running || !agents.canNow(app,'stop',state) ||
           expected!==(turn||state.turn_anchor||state.turn_started)){
          await refresh();
          return fail(Error('当前轮次已变化，请重新确认'));
        }
        const operation_id=Array.from(crypto.getRandomValues(new Uint8Array(16)),b=>b.toString(16).padStart(2,'0')).join('');
        const result = await window.api(base + '/stop', {id: target.id, silent: true, token: state.stop_token, stop_token: state.stop_token, turn_id: turn, expected_turn: turn, operation_id});
        if (result?.ok === false) throw Error(result.error || '停止失败');
        await refresh();
      } catch (err) { fail(err); } finally { stop.disabled = false; }
    }

    async function submit(requested=null) {
      const draft = input.value, text = draft.trim(), originalQuote = quote;
      if ((!text && !photos.length && !documents.length) || composing || busy || !app || dead) return;
      if (conv && unconfirmed?.id === conv.id && unconfirmed.app === app) {
        try {
          const result = await window.api('/api/agents/' + enc(app) + '/receipt?id=' + enc(conv.id) + '&request_id=' + enc(unconfirmed.rid));
          if (!['accepted','queued','delivered','rejected','cancelled'].includes(result.state))
            return fail(Error('上一条消息尚待核对，草稿已保留'));
          unconfirmed = null;
          return fail(Error('上一条消息的状态为 ' + result.state + '，请核对草稿后再提交'));
        } catch { return fail(Error('上一条消息尚待核对，草稿已保留')); }
      }
      const action=window.consoleInput.decision(app,control,requested);
      let submission;
      closePop();
      busy = true; send.disabled = true; setup.inert = true; input.readOnly = true;
      drawQuote();
      try {
        const attachments=await uploadPhotos();
        const references=await uploadDocuments();
        if(dead)return;
        if (!conv) {
          const sig = JSON.stringify([app, mode || 'side_chat', text, quote, parent?.app || '', parent?.id || '', picked, draftId, attachments, carry]);
          if (sig !== createSig) {
            createSig = sig;
            createId = Array.from(crypto.getRandomValues(new Uint8Array(16)), b => b.toString(16).padStart(2, '0')).join('');
          }
          const res = await window.api('/api/console/sidechat/create', {
            parent: parent ? {app: parent.app, id: parent.id, title: parent.title || '', cwd: parent.cwd || '', folder: parent.folder || ''} : null,
            app, mode: mode || 'side_chat', text, quote, settings: {...picked}, request_id: createId,
            ...(showCarry() ? {carry} : {}),
            ...(attachments.length?{draft_id:draftId,attachments}:{})
          });
          if (!res?.ok || !res.id) throw Error(res?.error || '创建侧边对话失败');
          if (dead) return;
          // Asked for the main thread's background but the server attached none (digest read failed): say so.
          if (showCarry() && ['smart','full'].includes(carry) && !res.carry) window.toast?.('没读到主对话摘要，这次只带了标题' + (quote ? '和选中的文字' : ''));
          conv = {...res}; syncSource(); app = res.app;
          boost = Date.now() + 45000;
          options.onCreated?.({...conv});
          if (!dead) live();
        } else {
          const target = conv;
          const wire=await window.consoleInput.verify(target, action);
          if (dead || conv !== target) return;
          const outgoing = quote ? quote.split(/\r?\n/).map(line => '> ' + line).join('\n') + '\n\n' + text : text;
          draftId ||= 'd_'+Date.now().toString(36)+Math.random().toString(36).slice(2,8);
          const prior=submissions.get(draftId);
          submission={role:'user',app,id:conv.id,text:outgoing,draft,quote,photos:[...photos],documents:[...documents],
            draftId,requested,attempts:(prior?.attempts || 0)+1,label:'发送中…'};
          submissions.set(draftId,submission);
          input.value='';paint();
          boost = Date.now() + 45000;
          const sendPayload = {
            id: conv.id,
            request_id: (crypto.randomUUID?.().replace(/-/g, '') || Array.from(crypto.getRandomValues(new Uint8Array(16)), b => b.toString(16).padStart(2, '0')).join('')),
            text: outgoing,
            draft_id:draftId,attachments,references:[...references, ...(refs?.snapshot() || [])],intent:wire.intent,
            ...(wire.turn?{expected_turn:wire.turn}:{}),
            silent: true,
            ...(app === 'codex' && codexLiveSettings && codexEdited ? {settings: {...codexLiveSettings}, expected_settings: {...(codexBaseSettings || codexLiveSettings)}} : {})
          };
          submission.rid=sendPayload.request_id;
          unconfirmed = {app, id:conv.id, rid:sendPayload.request_id};
          const res = await window.api('/api/agents/' + enc(app) + '/send', sendPayload);
          if (res?.ok === false || res?.accepted === false || res?.state === 'failed') throw Object.assign(Error(res.last_error_text || res.error || res.text || '发送失败'),{notSubmitted:true});
          if (dead) return;
          unconfirmed = null;
          if (app === 'codex' && codexLiveSettings && codexEdited) { codexBaseSettings = {...codexLiveSettings}; codexEdited=false; }
          submission.client_id=res.client_id;submission.source_id=res.evidence?.message_id;
          submission.label=res.reason_code || res.delivered_as==='steer'?res.text:'';
          submission.cancel=res.delivered_as==='queued' && ['after_turn','backend_session'].includes(res.reason_code);
          paint(); refresh();
        }
        for(const p of photos)URL.revokeObjectURL(p.url);
        refs?.clear();
        photos.length=0;documents.length=0;draftId='';renderPhotos();
        input.value = '';
        if (quote === originalQuote) quote = '';
      } catch (err) {
        if (err.notSubmitted) unconfirmed = null;
        if (!dead) {
          input.value=draft;
          if(submission){submission.rejected=!!err.notSubmitted;submission.label=err.message;paint();}
          else fail(err);
        }
      } finally {
        busy = false; input.readOnly = false; setup.inert = false; send.disabled = false;
        if (!dead) { sizeInput(); drawQuote(); input.focus(); }
      }
    }

    input.oninput = () => { if(conv && !input.value && !photos.length && !documents.length && !quote)draftId='';sizeInput(); };
    input.oncompositionstart=()=>{composing=true;syncAction();};
    input.oncompositionend=input.onblur=()=>{composing=false;syncAction();};
    input.onkeydown = e => {
      if (e.isComposing || e.keyCode === 229) return;
      if (e.key === 'Escape') {
        if (openPop) { e.preventDefault(); closePop(); return; }
      }
      if(e.key==='Enter' && (e.ctrlKey||e.metaKey) && e.shiftKey){
        e.preventDefault();
        const btn=header.querySelector('.cside-handback');
        if(btn && !btn.disabled)openHandbackMenu();else showHandbackNote('侧问有回复后才能交回');
        return;
      }
      window.consoleInput?.key(e, submit, !!refs?.isOpen());
    };

    drawQuote();
    sizeInput();
    if (conv) live(); else startup();

    return {
      destroy() {
        dead = true;
        meter?.destroy();
        history.reset();
        for(const p of photos)URL.revokeObjectURL(p.url);
        closePop();
        deck?.clear();
        nativeCards?.clear();
        removeEventListener('teleply-references-ready', attachRefs);
        refs?.destroy();
        visibleMessages.disconnect();
        for (const row of msgs.children)releaseRow(row);
        document.removeEventListener('pointerdown', onDocPointerDown, true);
        source?.close();
        clearInterval(timer);
        root.remove();
      },
      setVisible(vis) {
        if (options.monitor && !isVisible && vis) dirty=true;
        isVisible = !!vis;
        if(!vis)closePop();
        if (isVisible && dirty && conv && !dead) {
          dirty = false;
          refresh();
        }
      },
      setQuote(value) { quote = String(value || ''); drawQuote(); },
      getQuote() { return quote; },
      get busy() { return busy; },
      getDraft() { return input.value; },
      get hasDraft() { return !!(input.value || photos.length || documents.length || codexEdited); },
      // File objects belong to this window only. Don't retain object URLs or
      // previously uploaded identifiers when a tile is closed and restored.
      draftFiles() { return [...photos,...documents].map(p=>p.file); },
      draftSettings() {
        return codexEdited?{base:{...codexBaseSettings}, next:{...codexLiveSettings}}:null;
      },
      restoreFiles(files) {
        if(!options.monitor || photos.length || !files?.length)return;
        for(const file of files){
          if(file.type.startsWith('image/'))photos.push({file,name:file.name||'图片',url:URL.createObjectURL(file)});
          else documents.push({file});
        }
        renderPhotos();
      },
      setDraftIfEmpty(value) { if (!input.value.trim() && value) { input.value = String(value); sizeInput(); } },
      setMode(nextMode) { if (!conv && nextMode && !switchingBlocked()) { mode = nextMode; startup(); } },
      getConv() { return conv ? {...conv} : null; },
      refresh() {
        if(wall && !codexEdited) { settingsSignature=''; control=null; }
        return refresh();
      },
      focusInput() { input.focus(); }
    };
  }
  window.consoleSideChatUI = {mount};
})();
