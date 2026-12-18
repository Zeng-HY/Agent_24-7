/* Search by partial name; selections are server-bound and travel with the send snapshot.
   Files and folders on the computer are references too (10-20, files-ui.js): up to 20 besides the 8 others, each a
   chip with 📄/📁; one still going up from the phone holds the send until it is there. */
function initializereferencesUI(){
  const input=$('cvText'),drafts=new Map();let generation=0,timer=null,selectedIndex=-1,pickerTarget=null,pickerPick=null,pickerKind='chat',nextOffset=0,hasMore=false;
  const key=me=>'lbr_references_'+chatKey(me);
  const isFile=v=>v&&(v.kind==='file'||v.kind==='folder');
  function entries(me=cur){if(!me)return [];const k=chatKey(me);if(!drafts.has(k)){let saved=[];try{saved=JSON.parse(localStorage.getItem(key(me))||'[]');}catch(e){}if(!Array.isArray(saved))saved=[];
    for(const v of saved)if(isFile(v)&&v.status==='uploading'){v.status='failed';v.error='上传中断了，点重试';}  // nothing goes up before the page loads
    drafts.set(k,saved);}return drafts.get(k);}
  function save(me){localStorage.setItem(key(me),JSON.stringify(entries(me)));}
  // where files-ui.js puts files from the phone: this conversation's list
  function target(me){return {list:()=>entries(me),changed(progressOnly){if(!progressOnly)try{save(me);}catch(e){toast('文件草稿未能保存，请保持页面打开',true);}refresh(me);},params:{app:me.app,id:me.id}};}
  function removeRef(me,ref){drafts.set(chatKey(me),entries(me).filter(v=>v!==ref));window.filesUI?.discard(ref);try{save(me);}catch(e){toast('引用草稿未能保存',true);}refresh(me);updateSendButton();}
  const style=el('style');style.textContent=`.reference-chips{display:flex;flex-wrap:wrap;gap:8px;padding:4px;max-height:120px;overflow:auto}.reference-chip{display:flex;align-items:center;gap:4px;border:1px solid var(--line);background:#eef2ff;border-radius:999px;max-width:100%;color:var(--blue);font-size:13px;padding-left:10px}.reference-chip span{overflow:hidden;text-overflow:ellipsis;white-space:nowrap;min-width:0}.reference-chip button{border:0;color:inherit;background:transparent;min-width:44px;min-height:44px;padding:8px}.reference-suggestions{max-height:230px;overflow:auto;border:1px solid var(--line);border-radius:20px;background:white;margin-bottom:8px;box-shadow:0 3px 12px rgba(0,0,0,.05)}.reference-result{width:100%;display:block;text-align:left;border:0;border-bottom:1px solid var(--line);background:transparent;border-radius:0;padding:12px 16px;font-size:14px;font-weight:500;min-height:44px;overflow-wrap:anywhere}.reference-result:last-child{border-bottom:0}.reference-result small{display:-webkit-box;-webkit-line-clamp:2;-webkit-box-orient:vertical;overflow:hidden;color:var(--muted);font-size:12px;font-weight:400;margin-top:4px;line-height:1.5}.reference-result[aria-selected=true]{background:#eef2ff;color:var(--blue)}.reference-result:focus-visible{outline:2px solid var(--blue);outline-offset:-3px}.reference-empty{padding:12px 16px;color:var(--muted);font-size:13px}.reference-search{width:100%;font:inherit;font-size:16px;border:1px solid var(--line);border-radius:16px;padding:12px;background:var(--bg)}.reference-caption{font-size:12px;color:var(--muted);line-height:1.5}#referencePicker .sh-body{gap:8px}#referenceResults{min-height:0;overflow:auto}#claudeComposerTools .composer-chip{padding:8px 4px}#claudeReferenceAdd{flex:none}#referencePicker .box{max-height:min(80dvh,620px)}`;document.head.append(style);
  const chips=el('div','reference-chips');chips.id='referenceChips';chips.hidden=true;input.before(chips);
  const panel=el('div','sheet');panel.id='referencePicker';panel.setAttribute('aria-label','查找对话或技能');panel.innerHTML='<div class="box"><div class="sh-head"><b></b><button class="icon-btn" aria-label="关闭查找">'+icon('close')+'</button></div><div class="sh-body"><input class="reference-search" id="referenceSearch" type="search" aria-label="搜索对话或技能" placeholder="输入部分名称或关键词"><div class="reference-caption" id="referenceCaption"></div><div id="referenceResults"></div><button id="referenceMore" hidden>加载更多</button></div></div>';document.body.append(panel);panel.querySelector('button').onclick=()=>closeSheet(panel.id);panel.onclick=e=>{if(e.target===panel)closeSheet(panel.id);};
  const menu=el('div','sheet popover');menu.id='referenceMenu';menu.innerHTML='<div class="box"><div class="sh-head"><b>添加引用</b><button class="icon-btn" aria-label="关闭">'+icon('close')+'</button></div><div class="sh-body"></div></div>';document.body.append(menu);menu.querySelector('button').onclick=()=>closeSheet(menu.id);menu.onclick=e=>{if(e.target===menu)closeSheet(menu.id);};
  for(const [kind,title] of [['chat','引用对话'],['skill','使用技能']])for(const parent of [menu.querySelector('.sh-body'),$('attachmentMenu').querySelector('.sh-body')]){const b=el('button','menu-row',title);b.dataset.referenceKind=kind;b.onclick=()=>{dismissOverlays();if(desktop())insertTrigger(input,kind==='chat'?'@':'$');else openPicker(kind);};parent.append(b);}
  const add=el('button','icon-btn');add.id='claudeReferenceAdd';add.innerHTML=icon('plus');add.setAttribute('aria-label','添加图片、文件、对话或技能');add.onclick=()=>codexUI.openAttachments(add);$('claudeComposerTools').prepend(add);
  function identity(v){
    if(v.kind==='handback')return 'handback:'+v.app+':'+v.id+':'+v.mode;
    return v.kind==='quote'?'quote:'+(v.source?.app||'')+':'+(v.source?.id||'')+':'+v.text:v.kind+':'+v.app+':'+v.id;}
  // A conversation picked from the sidebar menu (「引用到当前草稿」), same limits as picking it with @ (12-14 U2-A glue).
  function addChat(me,item){
    if(!me||!item?.app||item.id==null)return false;
    if(item.app===me.app&&String(item.id)===String(me.id))return false;
    const ref={kind:'chat',app:item.app,id:String(item.id),title:item.title||Agents.name(item.app),folder:item.folder||'',updated:item.updated||0,carry:'smart'};
    const all=entries(me);
    if(all.some(v=>identity(v)===identity(ref))){toast('已经在草稿里');return false;}
    if(all.filter(v=>!isFile(v)).length>=8||all.filter(v=>v.kind==='chat').length>=3){toast('最多引用 8 项，其中对话最多 3 段',true);return false;}
    all.push(ref);
    try{save(me);}catch(e){all.pop();toast('引用未能保存，请释放浏览器存储空间',true);return false;}
    refresh(me);fillSize(me,ref,'smart');return true;
  }
  function addHandback(me,result){
    const source=result?.ref;
    if(!me || source?.kind!=='handback')return false;
    const ref={kind:'handback',app:source.app,id:String(source.id),mode:source.mode,
      ...(source.selection?{selection:source.selection}:{}),title:result.label,chars:result.chars||0};
    const all=entries(me);
    if(all.some(v=>identity(v)===identity(ref))){toast('已经在草稿里');return false;}
    if(all.filter(v=>v.kind==='handback').length>=3){toast('一条消息最多带 3 条交回结论',true);return false;}
    if(all.filter(v=>!isFile(v)).length>=8){toast('最多引用 8 项，其中对话最多 3 段',true);return false;}
    all.push(ref);
    try{save(me);}catch(e){all.pop();toast('引用未能保存，请释放浏览器存储空间',true);return false;}
    refresh(me);
    return true;
  }
  // Hand a child's conclusion back into the parent's draft, then show the parent with the caret in its input.
  // Shared by the side chat header, the 挂靠 panel and the ↳ rows in the main thread.
  async function handback(from,to,mode='smart',selection=''){
    const result=await api('/api/console/handback',{from:{app:from.app,id:String(from.id)},to:{app:to.app,id:String(to.id)},
      mode,...(mode==='selection'?{selection}:{})});
    if(!addHandback(to,result))return false;
    if(cur?.app!==to.app || String(cur?.id)!==String(to.id)){
      await openConv(await api('/api/chat?app='+to.app+'&id='+encodeURIComponent(to.id)));
    }
    $('cvText').focus();
    return true;
  }
  function addQuote(me,{text,source}){
    text=String(text??'').trim();
    if(!me||!text||typeof source?.app!=='string'||!source.app||typeof source.id!=='string'||!source.id)return false;
    const all=entries(me),ref={kind:'quote',text,source:{app:source.app,id:source.id}};
    if(source.title)ref.source.title=source.title;
    if(all.filter(v=>v.kind==='quote').length>=3){toast('一条消息最多带 3 段引文',true);return false;}
    if(all.some(v=>identity(v)===identity(ref))){toast('已经引用过这一段');return false;}
    if(all.filter(v=>!isFile(v)).length>=8){toast('最多引用 8 项，其中对话最多 3 段',true);return false;}
    all.push(ref);
    try{save(me);}catch(e){all.pop();toast('引用未能保存，请释放浏览器存储空间',true);return false;}
    refresh(me);
    return true;
  }
  function paint(me,chips){
    const focusedKey=chips.contains(document.activeElement)?document.activeElement.dataset.key:null;
    const linkedFocus = !!document.activeElement?.closest?.('#linkedChipWrap');
    chips.replaceChildren();
    const linked = chips.id === 'referenceChips' ? window.linkedUI?.chip?.(me) : null;
    if (linked) {
      chips.append(linked);
      if (linkedFocus) linked.querySelector('.linked-chip')?.focus({preventScroll:true});
    }
    let total=0;for(const ref of entries(me)){
      if(desktop() && ref.kind==='chat'){
        const chip=el('div','reference-chip'), main=el('button','reference-chip-main'), remove=el('button','reference-chip-remove','×');
        chip.dataset.kind='chat';
        main.dataset.key=identity(ref);
        main.setAttribute('aria-haspopup','menu');
        main.textContent='['+Agents.name(ref.app)+'] '+ref.title+' · '+labels[ref.carry||'smart']+' '+sizeText(size(ref),true)+' ▾';
        main.onclick=()=>openCarry(me,ref,chips,main);
        remove.setAttribute('aria-label','移除引用 '+ref.title);
        remove.onclick=()=>removeRef(me,ref);
        chip.append(main,remove);chips.append(chip);total+=size(ref)||0;continue;
      }
      if(ref.kind==='quote')total+=Math.min(ref.text.length,2000);
      if(isFile(ref)&&window.filesUI){chips.append(filesUI.chip(ref,{remove:()=>removeRef(me,ref),retry:()=>filesUI.retry(ref,target(me))}));continue;}
      const chip=el('div','reference-chip'),label=el('span','',(ref.kind==='skill'?'$':'@')+(ref.name||ref.title));label.title=(ref.name||ref.title)+' · '+(ref.scope||ref.folder||ref.app);const remove=el('button','','×');remove.setAttribute('aria-label','移除引用 '+(ref.name||ref.title));if(ref.kind==='handback'){
        chip.dataset.kind='handback';
        label.textContent=ref.title+' · '+sizeText(ref.chars);
        chip.title=label.title='发送时附上这段结论';
        total+=ref.chars;
      }else if(ref.kind==='quote'){
        const compact=ref.text.replace(/\s+/gu,' ');
        label.textContent='“'+compact.slice(0,24)+(compact.length>24?'…':'')+'”'+(ref.text.length>2000?' · 只带首尾':'');
        label.title='引文 · 来自 '+(ref.source.title||Agents.name(ref.source.app));
        remove.setAttribute('aria-label','移除引文');
      }
      remove.onclick=()=>removeRef(me,ref);chip.append(label,remove);chips.append(chip);}
    if(desktop() && entries(me).some(v=>['chat','quote','handback'].includes(v.kind))){
      const sum=el('span','reference-total','引用'+sizeText(total));sum.title='约 '+Math.round(total*2/3)+' 个 token';chips.append(sum);
    }
    chips.hidden=!entries(me).length&&!linked;
    if(focusedKey)Array.from(chips.querySelectorAll('.reference-chip-main')).find(b=>b.dataset.key===focusedKey)?.focus({preventScroll:true});
    updateSendButton();}
  function select(ref,me,token=null){if(!cur||chatKey(cur)!==chatKey(me)||workspaceUI.composing)return;
    const all=entries(me);if(all.some(v=>identity(v)===identity(ref))){toast('已经选过这一项');return;}if(all.filter(v=>!isFile(v)).length>=8||(ref.kind==='chat'&&all.filter(v=>v.kind==='chat').length>=3)){toast('最多引用 8 项，其中对话最多 3 段',true);return;}
    if(token&&(input.value.slice(token.start,token.end)!==token.text||input.selectionStart!==token.end)){hide();return;}
    all.push(ref);try{save(me);}catch(e){all.pop();toast('引用未能保存，请释放浏览器存储空间',true);return;}
    if(token){input.setRangeText('',token.start,token.end,'end');input.dispatchEvent(new Event('input',{bubbles:true}));}
    hide();refresh(me);if(overlays.some(o=>o.id===panel.id))closeSheet(panel.id);input.focus({preventScroll:true});autoGrow();}
  function row(ref,me,token,index){const b=el('button','reference-result');b.textContent=(ref.kind==='skill'?'$':'@')+(ref.name||ref.title);const label=({child:({side_chat:'侧问',fork:'分叉',manual:'挂靠',delegated:'派出',subagent:'子代理'}[ref.rel_kind]||'挂靠'),parent:'上级',sibling:'同级',group:'同分组',folder:'同文件夹'})[ref.relation];const meta=ref.kind==='skill'?(ref.scope+' · '+ref.description):((label?label+' · ':'')+Agents.name(ref.app)+' · '+(ref.folder||'无目录')+' · '+ago(ref.updated)+' · '+ref.id.slice(-6));b.append(el('small','',meta));b.setAttribute('role','option');b.setAttribute('aria-selected',String(index===selectedIndex));if(index!=null)b.id='reference-option-'+index;b.onpointerdown=e=>e.preventDefault();b.onclick=()=>{
      if(pickerPick&&b.closest('#referencePicker')){
        const callback=pickerPick;closeSheet(panel.id);callback(ref);
      }else select(ref,me,token);
    };return b;}
  async function search(me,kind,query,offset=0){return api('/api/composer/references?app='+me.app+'&id='+encodeURIComponent(me.id)+'&kind='+kind+'&query='+encodeURIComponent(query)+'&offset='+offset+(kind==='chat'&&document.documentElement.dataset.console==='1'?'&rank=relation':''));}
  const desktop=()=>document.documentElement.dataset.console==='1';
  const AGENT_ID_RE=/^[a-z][a-z0-9_-]{0,31}$/;
  const norm=v=>String(v??'').normalize('NFKC').toLowerCase();
  const compact=v=>norm(v).replace(/[\s_\-/]+/gu,'');
  const sameOwner=(a,b)=>(!a&&!b)||(Boolean(a&&b)&&a.app===b.app&&String(a.id)===String(b.id));
  function matchesQuery(query,values){
    const raw=norm(query).trim();
    if(!raw)return true;
    const flat=compact(raw),hayRaw=values.map(norm).join(' '),hayFlat=compact(hayRaw);
    if(hayRaw.includes(raw)||(flat&&hayFlat.includes(flat)))return true;
    const terms=raw.split(/\s+/u).filter(Boolean);
    return terms.length>1&&terms.every(t=>{const tf=compact(t);return hayRaw.includes(t)||(tf&&hayFlat.includes(tf));});
  }
  function titleRanges(title,query){
    const raw=norm(query).trim();
    if(!raw||!title)return [];
    const chars=Array.from(String(title)),lower=chars.map(c=>c.normalize('NFKC').toLowerCase()).join('');
    const idx=lower.indexOf(raw);
    if(idx<0)return [];
    let cp=0,u16=0;
    while(cp<chars.length&&u16<idx){u16+=chars[cp].normalize('NFKC').toLowerCase().length;cp++;}
    let endCp=cp,endU16=u16;
    while(endCp<chars.length&&endU16<idx+raw.length){endU16+=chars[endCp].normalize('NFKC').toLowerCase().length;endCp++;}
    return endCp>cp?[[cp,endCp]]:[];
  }
  function validChatRef(ref,me){
    if(!ref||typeof ref!=='object'||ref.kind!=='chat')return false;
    const app=typeof ref.app==='string'?ref.app.trim():'',id=typeof ref.id==='string'?ref.id.trim():'';
    if(!app||!AGENT_ID_RE.test(app)||!id||id.startsWith('new:'))return false;
    if(ref.group||ref.readable===false||ref.archived||window.newChatUI?.isPreview?.({app,id}))return false;
    if(me&&app===me.app&&id===String(me.id))return false;
    return true;
  }
  function validSkillRef(ref,me){
    if(!ref||typeof ref!=='object'||ref.kind!=='skill')return false;
    if(typeof ref.app!=='string'||!AGENT_ID_RE.test(ref.app.trim()))return false;
    if(typeof ref.id!=='string'||!ref.id.trim())return false;
    if(typeof ref.name!=='string'||!ref.name.trim())return false;
    if(typeof ref.version!=='string'||!ref.version.trim())return false;
    if(me&&ref.app.trim()!==me.app)return false;
    return true;
  }
  function normalizeChatRef(ref,carry){
    const app=ref.app.trim(),id=ref.id.trim(),folder=typeof ref.folder==='string'?ref.folder:'';
    const updated=Number.isFinite(ref.updated)?ref.updated:0;
    const last=Number.isFinite(ref.last_activity)?ref.last_activity:updated;
    const clean={kind:'chat',app,id,title:String(ref.title||'').trim()||Agents.name(app),folder,description:folder,updated,last_activity:last};
    if(typeof ref.status==='string'&&ref.status)clean.status=ref.status;
    if(typeof ref.relation==='string'&&ref.relation)clean.relation=ref.relation;
    if(typeof ref.rel_kind==='string'&&ref.rel_kind)clean.rel_kind=ref.rel_kind;
    if(Number.isFinite(ref.tier))clean.tier=ref.tier;
    if(Number.isFinite(ref.digest_chars))clean.digest_chars=ref.digest_chars;
    if(Number.isFinite(ref.full_chars))clean.full_chars=ref.full_chars;
    if(carry)clean.carry=carry;
    return clean;
  }
  function normalizeSkillRef(ref){
    return {kind:'skill',id:ref.id.trim(),app:ref.app.trim(),name:ref.name.trim(),
      description:typeof ref.description==='string'?ref.description:'',
      scope:typeof ref.scope==='string'?ref.scope:'',version:ref.version.trim()};
  }
  function provisionalChats(me,query){
    if(!me||!me.app||me.id==null)return [];
    const seen=new Map(),blocked=new Set(),visited=new WeakSet();
    const record=(raw,fallbackApp,openedAt=0)=>{
      if(!raw||typeof raw!=='object')return;
      const app=typeof raw.app==='string'&&raw.app.trim()?raw.app.trim():(fallbackApp||'');
      const id=typeof raw.id==='string'?raw.id.trim():(Number.isInteger(raw.id)?String(raw.id):'');
      if(!app||!AGENT_ID_RE.test(app)||!id)return;
      const k=app+':'+id;
      if(raw.group||raw.readable===false||raw.archived||id.startsWith('new:')||window.newChatUI?.isPreview?.({app,id})){
        blocked.add(k);seen.delete(k);return;
      }
      if((app===me.app&&id===String(me.id))||blocked.has(k))return;
      const prev=seen.get(k);
      const updated=Number.isFinite(raw.updated)?raw.updated:(prev?.updated||0);
      const last=Number.isFinite(raw.last_activity)?raw.last_activity:(updated||prev?.last_activity||0);
      seen.set(k,{
        kind:'chat',app,id,
        title:String(raw.title||'').trim()||prev?.title||'',
        folder:typeof raw.folder==='string'&&raw.folder?raw.folder:(prev?.folder||''),
        updated:Math.max(updated,prev?.updated||0),
        last_activity:Math.max(last,prev?.last_activity||0),
        status:typeof raw.status==='string'&&raw.status?raw.status:(prev?.status||''),
        _opened:Math.max(Number.isFinite(openedAt)?openedAt:0,prev?._opened||0),
      });
    };
    const walk=(rows,fallbackApp)=>{
      if(!Array.isArray(rows))return;
      for(const item of rows){
        if(!item||typeof item!=='object'||visited.has(item))continue;
        visited.add(item);
        const app=typeof item.app==='string'&&item.app.trim()?item.app.trim():fallbackApp;
        record(item,app,0);
        if(Array.isArray(item.children))walk(item.children,app);
      }
    };
    if(typeof convItems!=='undefined')walk(convItems,'');
    let recents=[];
    try{recents=window.deskMemory?.recent?.()||[];}catch{}
    for(const item of Array.isArray(recents)?recents:[]){
      if(!item||typeof item!=='object')continue;
      const opened=Number.isFinite(item.openedAt)?item.openedAt:0;
      record({...item,updated:Number.isFinite(item.updated)?item.updated:opened},'',opened);
    }
    const rawQ=norm(query).trim(),flatQ=compact(rawQ),hits=[];
    for(const row of seen.values()){
      const title=row.title||Agents.name(row.app);
      const appName=Agents.name(row.app);
      if(!matchesQuery(query,[title,row.folder,row.app,appName,row.id.slice(0,6),row.id.slice(-6)]))continue;
      let score=1;
      if(rawQ){
        const nt=norm(title),ct=compact(title);
        if(nt.startsWith(rawQ)||(flatQ&&ct.startsWith(flatQ)))score=3;
        else if(nt.includes(rawQ)||(flatQ&&ct.includes(flatQ)))score=2;
      }
      const ref=normalizeChatRef({...row,title});
      const ranges=rawQ?titleRanges(ref.title,query):[];
      if(ranges.length)ref.match_ranges=ranges;
      hits.push({ref,score,opened:row._opened,activity:ref.last_activity||ref.updated||0});
    }
    hits.sort((a,b)=>(b.score-a.score)||((b.opened>0)-(a.opened>0))||(b.opened-a.opened)||(b.activity-a.activity)||a.ref.id.localeCompare(b.ref.id));
    return hits.slice(0,20).map(h=>h.ref);
  }
  function rowKey(s,item){
    if(!item)return '';
    if(s.kind==='slash'){
      if(item.skillRef&&validSkillRef(item.skillRef))return 'slash:skill:'+identity(item.skillRef);
      return 'slash:'+(item.run?'local:':'remote:')+(item.name||item.text||'');
    }
    return identity(item);
  }
  const SLASH_CACHE_TTL_MS=30000, SLASH_SKILL_MAX_PAGES=20;
  const mobileSlashCache=new Map(), mobileSlashInFlight=new Map();
  let mobileSlashActiveKey='';
  const normalizeSlashDir=dir=>String(dir||'').trim().replaceAll('/','\\').replace(/\\+$/,'').toLowerCase();
  const oneLineSlashText=(text,limit=160)=>{const s=String(text||'').replace(/\s+/g,' ').trim();return s.length<=limit?s:s.slice(0,limit-1)+'…';};
  function isRealSkillRow(row){
    if(!row||typeof row!=='object')return false;
    if(row.kind!==undefined&&row.kind!=='skill')return false;
    return typeof row.name==='string'&&row.name.trim().length>0;
  }
  function skillToSlashItem(app,row){
    const name=row.name.trim(),prefix=app==='codex'?'$':'/';
    return {name,text:prefix+name,title:'',detail:oneLineSlashText(row.description),scope:row.scope||'本地技能',skillRef:row};
  }
  function normalizeCommandItem(row){
    if(!row||typeof row!=='object')return null;
    const rawName=typeof row.name==='string'?row.name.trim().replace(/^[/\$]+/,''):'';
    const rawText=typeof row.text==='string'?row.text.trim():'';
    const text=rawText||(rawName?'/'+rawName:'');
    const name=rawName||text.replace(/^[/\$]+/,'');
    if(!name||!text)return null;
    return {...row,name,text,title:typeof row.title==='string'?row.title:'',
      detail:typeof row.detail==='string'?row.detail:oneLineSlashText(row.description),
      scope:typeof row.scope==='string'?row.scope:''};
  }
  function mergeSlashCatalog(app,commandRows,skillRows){
    const merged=[],byText=new Map();
    for(const raw of commandRows||[]){
      const item=normalizeCommandItem(raw);if(!item)continue;
      const key=item.text.toLowerCase();if(byText.has(key))continue;
      byText.set(key,item);merged.push(item);
    }
    for(const raw of skillRows||[]){
      if(!isRealSkillRow(raw))continue;
      const item=skillToSlashItem(app,raw),key=item.text.toLowerCase(),existing=byText.get(key);
      if(existing){
        if(!existing.skillRef&&existing.scope!=='内置命令'){
          existing.skillRef=raw;
          if(!existing.detail&&item.detail)existing.detail=item.detail;
          if(!existing.scope&&item.scope)existing.scope=item.scope;
        }
        continue;
      }
      byText.set(key,item);merged.push(item);
    }
    return merged;
  }
  async function fetchAllMobileSkills(me){
    let collected=[],offset=0,scanId='',didReset=false,ok=false;
    for(let page=0;page<SLASH_SKILL_MAX_PAGES;page++){
      let res;
      try{
        const p=new URLSearchParams({app:me.app,id:me.id,kind:'skill',query:'',offset:String(offset)});
        if(scanId&&offset>0)p.set('scan_id',scanId);
        res=await api('/api/composer/references?'+p);
      }catch{break;}
      if(!res||typeof res!=='object')break;
      ok=true;
      const raw=Array.isArray(res.items)?res.items:[];
      if(res.page_reset){if(didReset)break;didReset=true;collected=[];}
      if(typeof res.scan_id==='string'&&res.scan_id)scanId=res.scan_id;
      for(const row of raw)if(isRealSkillRow(row)&&validSkillRef(row,me))collected.push(row);
      if(!res.has_more||raw.length===0)break;
      const nextOffset=Number.isFinite(Number(res.next_offset))?Number(res.next_offset):(offset+raw.length);
      if(nextOffset<=0||(!res.page_reset&&nextOffset<=offset))break;
      offset=nextOffset;
    }
    return {ok,rows:collected};
  }
  async function mobileSlashCatalog(input){
    if(desktop())return [];
    const me=controllers.get(input)?.owner?.()||(cur&&!window.newChatUI?.isPreview?.(cur)?cur:null);
    if(!me||!me.app||!me.id)return [];
    const cacheKey=me.app+':'+me.id+':'+normalizeSlashDir(me.cwd||'');
    if(mobileSlashActiveKey&&mobileSlashActiveKey!==cacheKey){
      mobileSlashCache.delete(mobileSlashActiveKey);mobileSlashInFlight.delete(mobileSlashActiveKey);
    }
    mobileSlashActiveKey=cacheKey;
    const cached=mobileSlashCache.get(cacheKey);
    if(cached&&Date.now()-cached.at<SLASH_CACHE_TTL_MS)return cached.items;
    if(mobileSlashInFlight.has(cacheKey))return mobileSlashInFlight.get(cacheKey);
    const work=(async()=>{
      const cmdPromise=api('/api/composer/commands?app='+encodeURIComponent(me.app)+'&id='+encodeURIComponent(me.id))
        .then(res=>({ok:true,rows:Array.isArray(res?.items)?res.items:[]}))
        .catch(()=>({ok:false,rows:[]}));
      const [cmdRes,skillRes]=await Promise.all([cmdPromise,fetchAllMobileSkills(me)]);
      const items=mergeSlashCatalog(me.app,cmdRes.rows,skillRes.rows);
      if(cmdRes.ok&&skillRes.ok&&mobileSlashActiveKey===cacheKey){
        mobileSlashCache.set(cacheKey,{at:Date.now(),items});
      }
      return items;
    })();
    mobileSlashInFlight.set(cacheKey,work);
    try{return await work;}finally{if(mobileSlashInFlight.get(cacheKey)===work)mobileSlashInFlight.delete(cacheKey);}
  }
  function invalidateSlashCache(){mobileSlashCache.clear();mobileSlashInFlight.clear();mobileSlashActiveKey='';}
  const commands=new Map(), controllers=new Map(), labels={smart:'摘要',full:'全文',position:'只给位置',selection:'选中的一段'};
  let slashSource=mobileSlashCatalog, active=null, menuState=null, lastPointer=null;
  document.addEventListener('pointermove',e=>{lastPointer={x:e.clientX,y:e.clientY};},true);
  const popup=el('div','reference-popup'), list=el('div','reference-list'), preview=el('div','reference-preview'), foot=el('div','reference-foot');
  const carryMenu=el('div','reference-carry-menu');
  popup.id='referenceSuggestions';list.setAttribute('role','listbox');
  carryMenu.id='referenceCarryMenu';carryMenu.setAttribute('role','menu');
  popup.hidden=carryMenu.hidden=true;popup.append(list,preview,foot);
  ((!desktop()&&$('convView'))||document.body).append(popup,carryMenu);
  style.textContent+=`
    #referenceSuggestions.reference-popup,#referenceCarryMenu{position:fixed;z-index:10000;border:1px solid var(--mono-mbd,#ccd0d5);border-radius:8px;background:var(--mono-menu,#fff);box-shadow:var(--mono-sh,0 4px 16px #0002);color:var(--mono-tx2,#34383d);font-family:inherit;line-height:1.4;font-size:13px;overflow:hidden;box-sizing:border-box}
    #referenceSuggestions:not([hidden]){display:grid;grid-template-columns:minmax(0,1fr) auto}
    .reference-list,.reference-preview{max-height:352px;overflow:auto}
    .reference-preview{width:240px;box-sizing:border-box;padding:10px;font-size:12px}
    .reference-preview strong{font-size:13px}
    .reference-list.is-slash{padding:5px;box-sizing:border-box;scrollbar-width:thin}
    .reference-list.is-split{display:grid;grid-template-columns:minmax(182px,33%) minmax(0,1fr);padding:0;overflow:hidden}
    .reference-list.is-split .slash-group{overflow:auto;min-width:0;max-height:inherit;scrollbar-width:thin;box-sizing:border-box;padding:5px}
    .reference-list.is-split .slash-group+.slash-group{border-left:1px solid var(--mono-mbd,#e1e3e5)}
    .reference-list.is-slash .reference-tier{height:27px;font-weight:500}
    .reference-list.is-slash .reference-row{height:34px;border-radius:6px;gap:10px;cursor:pointer}
    .reference-list.is-slash .slash-name{flex:none;max-width:52%;font-weight:550;color:var(--mono-tx,var(--text))}
    .reference-list.is-slash .slash-hint{color:var(--mono-tx2,var(--text));min-width:0}
    .reference-list.is-slash .slash-badge{margin-left:auto;flex:none;max-width:24%;font-size:11px;color:var(--mono-tx3,var(--muted))}
    .reference-list.is-slash .slash-skill{border-top:1px solid var(--mono-mbd,#e1e3e5);padding-top:4px;margin-top:4px}
    .reference-popup:has(.is-slash) .reference-foot{border-top:1px solid var(--mono-mbd,#e1e3e5);height:32px;padding:0 13px}
    .reference-preview p{white-space:pre-line;overflow:hidden}
    .reference-row,.reference-more,.reference-tier,.reference-foot{box-sizing:border-box;padding:0 8px;display:flex;align-items:center;gap:6px;height:32px;white-space:nowrap}
    .reference-row span{overflow:hidden;text-overflow:ellipsis}
    .reference-row svg,.reference-row img{width:16px;height:16px}
    .reference-tier,.reference-foot,.reference-row-tag,.reference-row-time,.reference-row-status,.reference-total{color:var(--mono-tx3,#676c74);font-size:12px}
    .reference-tier{height:24px}
    .reference-foot{grid-column:1/-1;height:28px}
    .reference-row-time{margin-left:auto}
    .reference-row:hover,.reference-more:hover,#referenceCarryMenu button:hover{background:var(--mono-mh,#f3f4f6)}
    .reference-popup [aria-selected=true],#referenceCarryMenu button:focus{background:var(--mono-act,#e3eafa)}
    .reference-popup [aria-disabled=true]{opacity:.65}
    #referenceCarryMenu button{display:block;width:100%;height:30px;text-align:left;padding:0 10px;border:0;background:transparent;color:inherit;font-size:13px}
    .reference-chip[data-kind=chat] button{min-width:0;min-height:0;padding:4px}
    html[data-console="1"] .reference-chip button{min-width:0;min-height:0;padding:4px 6px}
    html[data-console="1"][data-theme=dark] .reference-chip button{background:transparent}
    .reference-total{align-self:center}
    html:not([data-console="1"]) #referenceSuggestions.reference-popup{border-radius:16px;border-color:var(--line,#e1e4ea);background:var(--card,#fff);color:var(--text,#1d2330);box-shadow:var(--shadow,0 8px 32px rgba(29,35,48,.12))}
    html:not([data-console="1"]) .reference-list.is-slash .reference-row{min-height:44px;height:auto;padding:8px 12px;border-radius:10px}
    html:not([data-console="1"]) .reference-list.is-slash .reference-tier{height:28px;padding:0 12px;color:var(--muted,#6b7280)}
    html:not([data-console="1"]) .reference-popup:has(.is-slash) .reference-foot{border-top-color:var(--line,#e1e4ea);color:var(--muted,#6b7280)}
    html:not([data-console="1"]) .reference-list.is-slash .slash-skill{border-top-color:var(--line,#e1e4ea)}
    :root[data-theme=dark]:not([data-console="1"]) #referenceSuggestions.reference-popup{background:var(--card,#141414);border-color:var(--line,#333);color:var(--text,#eee)}
    :root[data-theme=dark]:not([data-console="1"]) .reference-popup [aria-selected=true]{background:#17253b;color:#b1cdff}
    :root[data-theme=dark]:not([data-console="1"]) .reference-row:hover{background:#292929}
  `;
  function size(r,mode=r.carry||'smart'){
    return ({smart:r.digest_chars,full:r.full_chars,position:60,selection:r.selection?.length})[mode];
  }
  function sizeText(n,warn=false){
    if(!Number.isFinite(n))return '…';
    const value=n<1000?n:n<10000?Number((n/1000).toFixed(1))+'k':Math.round(n/1000)+'k';
    return '约 '+value+' 字'+(warn&&n>10000?'，很长，建议用摘要':warn&&n>2000?'，较长':'');
  }
  function refresh(me){
    for(const c of controllers.values())if(me && c.owner() && chatKey(c.owner())===chatKey(me)){c.paint();c.onChange?.();}
  }
  function digest(r,mode,cached=false){
    return api('/api/console/digest?'+new URLSearchParams({app:r.app,id:r.id,mode,...(cached?{cache_only:'1'}:{})}));
  }
  const pending=new WeakMap();
  async function fillSize(me,r,mode){
    if(Number.isFinite(size(r,mode)))return;
    const jobs=pending.get(r)||new Set();pending.set(r,jobs);
    if(jobs.has(mode))return;
    jobs.add(mode);
    try{
      const {chars}=await digest(r,mode);
      if(Number.isFinite(chars)&&entries(me).includes(r)){
        r[mode==='full'?'full_chars':'digest_chars']=chars;save(me);refresh(me);
        if(menuState?.ref===r)for(const b of carryMenu.children)b.textContent=menuLabel(r,b.dataset.mode);
      }
    }catch{}finally{jobs.delete(mode);}
  }
  function menuLabel(r,m){return ({position:'只给位置',smart:'智能摘要（默认）',full:'全文',selection:'只带选中的那段'})[m]+' · '+sizeText(size(r,m));}
  function closeCarry(focus=false){
    if(focus && menuState)Array.from(menuState.chips.querySelectorAll('.reference-chip-main')).find(b=>b.dataset.key===identity(menuState.ref))?.focus();
    carryMenu.hidden=true;menuState=null;
  }
  function openCarry(me,ref,chips,button){
    hide();menuState={ref,chips};carryMenu.replaceChildren();
    for(const mode of [...(ref.carry==='selection'?['selection']:[]),'position','smart','full']){
      const b=el('button','',menuLabel(ref,mode));b.dataset.mode=mode;b.setAttribute('role','menuitemradio');b.setAttribute('aria-checked',String(mode===(ref.carry||'smart')));
      b.onclick=()=>{ref.carry=mode;save(me);refresh(me);if(mode==='smart'||mode==='full')fillSize(me,ref,mode);closeCarry(true);};
      carryMenu.append(b);
    }
    carryMenu.hidden=false;const rect=button.getBoundingClientRect();
    carryMenu.style.left=Math.min(rect.left,innerWidth-carryMenu.offsetWidth)+'px';
    carryMenu.style.top=(rect.bottom+carryMenu.offsetHeight<=innerHeight?rect.bottom:rect.top-carryMenu.offsetHeight)+'px';
    carryMenu.querySelector('[aria-checked=true]').focus();fillSize(me,ref,'full');
  }
  carryMenu.onkeydown=e=>{
    const buttons=Array.from(carryMenu.children),i=buttons.indexOf(e.target);
    if(e.key==='Escape')closeCarry(true);
    else if(['ArrowDown','ArrowUp'].includes(e.key))buttons[(i+buttons.length+(e.key==='ArrowDown'?1:-1))%buttons.length].focus();
    else return;
    e.preventDefault();e.stopImmediatePropagation();
  };
  function hide(){
    if(active){clearTimeout(active.timer);clearTimeout(active.previewTimer);clearTimeout(active.hintTimer);active.input.removeAttribute('aria-activedescendant');}
    active=null;popup.hidden=true;list.replaceChildren();
  }
  function insertTrigger(input,ch){
    input.focus();const pos=input.selectionStart,before=input.value.slice(0,pos);
    input.setRangeText((before&&!/[\s\p{P}]$/u.test(before)?' ':'')+ch,pos,pos,'end');
    input.dispatchEvent(new Event('input',{bubbles:true}));
  }
  const headings=['','挂靠在这条对话下','上级和同级','同组、同文件夹','其他对话'];
  function position(s){
    // On mobile, remote.html's syncInert() marks direct body children outside #convView inert while a chat is open.
    if(!desktop()){
      const host=s.input?.closest?.('#convView')||document.body;
      if(popup.parentNode!==host)host.append(popup);
      if(popup.inert)popup.inert=false;
    }
    // The preview column needs a wide input: in the right-pane side chat or a narrow split tile the list keeps to the input's width instead of covering the next pane.
    const r=s.anchor.getBoundingClientRect(),wide=desktop()&&innerWidth>=1200&&r.width>=480;
    const slash=s.kind==='slash';
    const split=slash && r.width>=560 && innerWidth>=620 && s.sections?.filter(v=>v[1].length).length===2;
    preview.hidden=!wide||s.kind!=='chat';
    list.classList.toggle('is-slash',slash);list.classList.toggle('is-split',!!split);
    list.style.maxHeight=slash?Math.max(90,Math.min(desktop()?370:320,r.top-(desktop()?54:64)))+'px':'';
    const width=split?Math.min(680,r.width):!preview.hidden?680:desktop()?Math.min(440,Math.max(280,r.width),innerWidth):Math.min(440,Math.max(240,r.width),innerWidth-16);
    popup.style.width=width+'px';
    popup.style.left=(desktop()?Math.max(0,Math.min(r.left,innerWidth-width)):Math.max(8,Math.min(r.left,innerWidth-width-8)))+'px';
    popup.style.bottom=innerHeight-r.top+8+'px';
  }
  function highlight(s,i){
    s.index=i;clearTimeout(s.previewTimer);preview.replaceChildren();
    s.rows.forEach(({node,item},j)=>{
      node.setAttribute('aria-selected',String(j===i));
      node.querySelector('.reference-row-carry')?.remove();
      if(j===i && item?.kind==='chat')node.append(el('span','reference-row-carry',labels[s.modes.get(identity(item))||'smart']+' ⇥'));
    });
    const row=s.rows[i];if(!row)return;
    s.input.setAttribute('aria-activedescendant',row.node.id);row.node.scrollIntoView({block:'nearest'});
    const r=row.item;if(preview.hidden||r?.kind!=='chat')return;
    preview.append(el('strong','',r.title),el('div','',Agents.name(r.app)+' · '+(r.folder||'无目录')+' · '+ago(r.last_activity||r.updated)));
    s.previewTimer=setTimeout(async()=>{
      const k=identity(r);if(!s.cache.has(k))s.cache.set(k,digest(r,'smart',true).catch(()=>null));
      const d=await s.cache.get(k);if(active!==s||s.rows[s.index]!==row)return;
      preview.append(el('p','',!d?'读不到摘要':d.text==null?'还没有摘要，发送时会生成':d.text.split('\n').slice(0,10).join('\n')));
      if(d?.text!=null)preview.append(el('div','','摘要约 '+d.chars+' 字'));
    },150);
  }
  function render(s,previous){
    list.replaceChildren();s.rows=[];s.more=new Set();position(s);
    const origin=lastPointer?{...lastPointer}:null;
    let group=list;
    const heading=name=>group.append(el('div','reference-tier',name));
    function add(item,tier,more){
      const node=el('div',more?'reference-more':'reference-row'),i=s.rows.length;
      node.id='reference-option-'+i;node.setAttribute('role','option');
      let disabled='';
      if(more){node.textContent='还有 '+more+' 条 ›';s.more.add(tier);}
      else if(item.kind==='chat'){
        node.insertAdjacentHTML('afterbegin',Agents.icon(item.app));
        const title=el('span','reference-row-title'),chars=Array.from(item.title||'');
        let start=0;
        for(const [a,b] of item.match_ranges||[]){title.append(chars.slice(start,a).join(''),el('b','',chars.slice(a,b).join('')));start=b;}
        title.append(chars.slice(start).join(''));node.append(title);
        const tag=item.relation==='child'?({side_chat:'侧问',fork:'分叉',manual:'拖入',subagent:'子代理',delegated:'派出'}[item.rel_kind]||'挂靠'):({parent:'上级',sibling:'同级',group:'同组',folder:'同文件夹'}[item.relation]);
        if(tag)node.append(el('span','reference-row-tag',tag));
        const status={running:'● 运行中',waiting:'● 等你处理'}[item.status];
        if(status)node.append(el('span','reference-row-status',status));
        const chats=entries(s.me).filter(v=>v.kind==='chat'),checked=chats.some(v=>identity(v)===identity(item));
        if(checked)disabled='已经在草稿里';else if(chats.length>=3)disabled='这条消息已经引用了 3 条对话';
        node.append(el('span','reference-row-time',disabled&&!checked?'最多 3 条':ago(item.last_activity||item.updated)));
        if(checked)node.append('✓');
      }else if(s.kind==='skill')node.append(el('span','','$'+item.name),el('span','',item.scope),el('span','',item.description));
      else{
        const name=item.text||'/'+item.name;
        const hint=item.title||item.detail||'';
        node.append(el('span','slash-name',name),el('span','slash-hint',hint));
        if(item.scope&&item.scope!=='内置命令')node.append(el('span','slash-badge',item.scope));
        node.title=[name,item.title,item.detail,item.scope].filter(Boolean).join(' · ');
      }
      if(disabled)node.setAttribute('aria-disabled','true');
      s.rows.push({node,item,tier,more,disabled});
      node.onpointermove=e=>{
        if(origin&&e.clientX===origin.x&&e.clientY===origin.y)return;
        s.userMoved=true;if(s.index!==i)highlight(s,i);
      };
      node.onpointerdown=e=>e.preventDefault();node.onclick=()=>choose(s,s.rows[i]);
      group.append(node);
    }
    if(s.kind==='slash'){
      const sections=(s.sections||[]).filter(v=>v[1].length);
      if(!list.classList.contains('is-split')&&sections.length>1)sections.reverse();
      for(const [name,items] of sections){
        group=el('div','slash-group');list.append(group);heading(name);
        let skill=false;
        for(const item of items){
          if(!skill && (item.skillRef||item.scope==='技能')){
            skill=true;
            if(group.childElementCount>1)group.append(el('div','reference-tier slash-skill','技能'));
          }
          add(item);
        }
      }
    }else if(desktop()&&s.kind==='chat'&&s.data?.tiers?.length){
      for(const {tier,count} of s.data.tiers)if(count){
        heading(headings[tier]);const rows=s.items.filter(v=>v.tier===tier).slice(0,s.expanded.has(tier)?Infinity:5);
        rows.forEach(v=>add(v,tier));if(count>rows.length)add(null,tier,count-rows.length);
      }
    }else (s.items||[]).forEach(v=>add(v));
    popup.hidden=!s.rows.length;
    foot.textContent=desktop()
      ?(s.kind==='slash'?'↑↓ 选择　Enter 或 Tab 确定　Esc 关闭':'↑↓ 选择　Enter 确定　Tab '+(s.kind==='chat'?'切换带入方式　→ 展开':'确定')+'　Esc 关闭')
      :(s.kind==='slash'?'点选命令或技能':'点选即可引用');
    const prevKey=previous?rowKey(s,previous):'';
    const prev=prevKey?s.rows.findIndex(r=>r.item&&rowKey(s,r.item)===prevKey):-1;
    highlight(s,prev>=0?prev:Math.max(0,s.rows.findIndex(r=>!r.disabled)));
  }
  async function expand(s,tier){
    if(s.busy)return;
    const info=s.data?.tiers?.find(t=>t.tier===tier);if(!info)return;
    s.busy=true;s.expanded.add(tier);
    const previous=s.rows[s.index]?.item,count=info.count;
    try{
      for(let pages=1;pages<5&&s.data.has_more&&s.items.filter(r=>r.tier===tier).length<count;pages++){
        const page=await search(s.me,s.kind,s.query,s.data.next_offset);
        if(active!==s)return;
        const seen=new Set(s.items.map(identity));for(const v of page.items)if(!seen.has(identity(v))){seen.add(identity(v));s.items.push(v);}
        Object.assign(s.data,{next_offset:page.next_offset,has_more:page.has_more});
      }
    }catch{}finally{s.busy=false;if(active===s)render(s,previous);}
  }
  function attachSkillRef(s,rawRef,start,end){
    const {input,me}=s;
    if(!me||!validSkillRef(rawRef,me)){hide();return;}
    const ref=normalizeSkillRef(rawRef),all=entries(me);
    if(all.some(v=>identity(v)===identity(ref))){toast('已经选过这一项');return;}
    if(all.filter(v=>!isFile(v)).length>=8){toast('最多引用 8 项，其中对话最多 3 段',true);return;}
    all.push(ref);try{save(me);}catch{all.pop();toast('引用未能保存，请释放浏览器存储空间',true);return;}
    input.setRangeText('',start,end,'end');input.dispatchEvent(new Event('input',{bubbles:true}));hide();refresh(me);
  }
  function choose(s,row){
    if(row.more){expand(s,row.tier);return;}
    if(row.disabled){
      const normal=s.hint||foot.textContent;s.hint=normal;foot.textContent=row.disabled;
      clearTimeout(s.hintTimer);s.hintTimer=setTimeout(()=>foot.textContent=normal,2000);return;
    }
    const {input,me,kind}=s,r=row.item;
    if(active!==s||s.controller.isComposing?.()||workspaceUI.composing||!sameOwner(s.controller.owner(),me)||input.value.slice(s.start,s.end)!==s.token){hide();return;}
    if(kind==='slash'){
      const end=s.end+(input.value.slice(s.end).match(/^\s*/)[0].length);
      if(me&&r.skillRef!=null){attachSkillRef(s,r.skillRef,0,end);return;}
      if(!desktop()&&me&&window.codexUI?.handleMobileSlashPick?.(me,r,input,0,end)){hide();return;}
      input.setRangeText(r.run?'':(r.text||'/'+r.name)+' ',0,end,'end');
      input.dispatchEvent(new Event('input',{bubbles:true}));hide();r.run?.(input);return;
    }
    if(kind==='skill'){attachSkillRef(s,r,s.start,s.end);return;}
    if(!validChatRef(r,me)){hide();return;}
    const all=entries(me);
    if(all.some(v=>identity(v)===identity(r))){toast('已经选过这一项');return;}
    if(all.filter(v=>!isFile(v)).length>=8 || all.filter(v=>v.kind==='chat').length>=3){toast('最多引用 8 项，其中对话最多 3 段',true);return;}
    const ref=normalizeChatRef(r,s.modes.get(identity(r))||'smart');
    all.push(ref);try{save(me);}catch{all.pop();toast('引用未能保存，请释放浏览器存储空间',true);return;}
    input.setRangeText('',s.start,s.end,'end');input.dispatchEvent(new Event('input',{bubbles:true}));hide();refresh(me);
    fillSize(me,ref,'smart');if(ref.carry==='full')fillSize(me,ref,'full');
  }
  function attach(input,opts={}){
    if(controllers.has(input))return controllers.get(input).api;
    const owner=opts.owner,kinds=opts.kinds||['chat','skill','slash'],chips=opts.chips||el('div','reference-chips');
    if(!opts.chips)input.before(chips);
    const events=new AbortController(),listen=(name,fn,capture=false)=>input.addEventListener(name,fn,{capture,signal:events.signal});
    let escaped='',composing=false;
    const close=()=>{if(active?.input===input)hide();};
    const controller={owner,onChange:opts.onChange,paint:()=>paint(owner(),chips),isComposing:()=>composing};
    const ctl={snapshot:()=>window.referencesUI.snapshot(owner()),count:()=>entries(owner()).length,
      clear:()=>{if(owner())window.referencesUI.clear(owner());},restore:refs=>{if(owner())window.referencesUI.restore(owner(),refs);},
      addQuote:q=>addQuote(owner(),q),paint:controller.paint,close,isOpen:()=>active?.input===input&&!popup.hidden,
      destroy(){close();if(menuState?.chips===chips)closeCarry();events.abort();controllers.delete(input);if(!opts.chips)chips.remove();}};
    controller.api=ctl;controllers.set(input,controller);ctl.paint();
    const isAlive=s=>active===s&&!composing&&!workspaceUI.composing&&document.activeElement===input&&sameOwner(owner(),s.me);
    function detect(){
      const pos=input.selectionStart,me=owner(),value=input.value;
      if(composing||workspaceUI.composing||input.selectionEnd!==pos||overlays.length){close();return;}
      const ref=value.slice(0,pos).match(/(?:^|[\s\p{P}])([@$])([^\s@$]{0,60})$/u);
      const slash=(desktop()||!!me)&&!value.includes('\n')&&value.match(/^\/([\p{L}\p{N}_:.-]{0,60})(?:\s|$)/u);
      let kind,query,start,end;
      if(ref&&me){kind=ref[1]==='@'?'chat':'skill';query=ref[2];end=pos;start=end-query.length-1;}
      else if(slash&&pos<=1+slash[1].length){kind='slash';query=slash[1];start=0;end=query.length+1;}
      if(!kinds.includes(kind)){escaped='';close();return;}
      const token=value.slice(start,end),signature=start+':'+token;
      if(signature===escaped)return;
      if(active?.input===input && active.signature===signature && sameOwner(active.me,me))return;
      escaped='';hide();
      const s={input,me:me&&{...me},controller,start,end,token,signature,kind,query,userMoved:false,provisional:false,
        anchor:opts.anchor||input.closest('.cv-row,.new-composer')||input,modes:new Map(),cache:new Map(),expanded:new Set()};
      active=s;
      if(kind==='slash'){
        const slashMatch=v=>matchesQuery(query,[v.name,v.title,v.detail,v.text,v.skillRef?.name,v.skillRef?.description]);
        const local=[...commands.values()].filter(v=>v.when(input)&&slashMatch(v));
        s.sections=local.length?[['遥应',local]]:[];
        if(local.length&&isAlive(s))render(s);
        Promise.resolve().then(()=>(opts.slash||slashSource)(input)).then(raw=>{
          if(!isAlive(s))return;
          const remote=(Array.isArray(raw)?raw:[]).filter(v=>{
            if(!v||typeof v!=='object')return false;
            if(s.me&&v.skillRef!=null&&!validSkillRef(v.skillRef,s.me))return false;
            return slashMatch(v);
          }).slice(0,24);
          const heading=Agents.name(opts.app?.()||s.me?.app||window.newChatUI?.currentApp?.()||Agents.ids()[0])+' 的命令和技能';
          s.sections=[['遥应',local],[heading,remote]];
          render(s,s.userMoved?s.rows?.[s.index]?.item:null);
        }).catch(()=>{if(isAlive(s)&&!local.length)hide();});
        return;
      }
      if(kind==='chat'){
        const provisional=provisionalChats(me,query);
        if(provisional.length&&isAlive(s)){
          s.provisional=true;
          s.data={items:provisional};
          s.items=provisional;
          render(s);
        }
      }
      const runSearch=async()=>{
        try{
          const data=await search(me,kind,query);
          if(!isAlive(s))return;
          const prev=s.userMoved?s.rows?.[s.index]?.item:null;
          s.provisional=false;
          s.data=data||{items:[]};
          s.items=Array.isArray(s.data.items)?s.data.items:[];
          render(s,prev);
        }catch{if(active===s)hide();}
      };
      if(!query)runSearch();
      else s.timer=setTimeout(runSearch,80);
    }
    listen('input',e=>{if(!e.isComposing)detect();});listen('click',detect);
    listen('compositionstart',()=>{composing=true;close();});listen('compositionend',()=>{composing=false;queueMicrotask(()=>{if(document.activeElement===input && controllers.get(input)===controller)detect();});});
    listen('blur',()=>setTimeout(()=>{if(document.activeElement!==input&&!popup.contains(document.activeElement))close();},150));
    listen('keydown',e=>{
      if(!ctl.isOpen()||composing||workspaceUI.composing||e.isComposing||e.keyCode===229||e.ctrlKey||e.metaKey||e.shiftKey||e.altKey)return;
      const s=active,row=s.rows[s.index];if(!row)return;
      switch(e.key){
        case 'Escape':escaped=s.signature;close();break;
        case 'ArrowUp':case 'ArrowDown':s.userMoved=true;highlight(s,(s.index+s.rows.length+(e.key==='ArrowDown'?1:-1))%s.rows.length);break;
        case 'ArrowRight':if(!s.more.has(row.tier))return;expand(s,row.tier);break;
        case 'Tab':
          if(row.more)break;
          if(s.kind==='chat'){s.userMoved=true;const k=identity(row.item);s.modes.set(k,({smart:'full',full:'position',position:'smart'})[s.modes.get(k)||'smart']);highlight(s,s.index);break;}
        case 'Enter':choose(s,row);break;
        default:return;
      }
      e.preventDefault();e.stopImmediatePropagation();
    },true);
    return ctl;
  }
  document.addEventListener('pointerdown',e=>{
    if(active&&e.target!==active.input&&!popup.contains(e.target))hide();
    if(menuState&&!carryMenu.contains(e.target))closeCarry();
  });
  addEventListener('resize',()=>{if(active&&!popup.hidden)position(active);});
  if(window.visualViewport){
    visualViewport.addEventListener('resize',()=>{if(active&&!popup.hidden)position(active);});
    visualViewport.addEventListener('scroll',()=>{if(active&&!popup.hidden)position(active);});
  }
  async function loadPicker(more=false){if(!pickerTarget)return;const me=pickerTarget,kind=pickerKind,version=++generation,query=$('referenceSearch').value.trim(),results=$('referenceResults');$('referenceMore').disabled=true;
    try{const result=await search(me,kind,query,more?nextOffset:0);if(version!==generation||pickerTarget!==me)return;if(!more)results.replaceChildren();for(const v of result.items)results.append(row(v,me,null,null));if(!more&&!result.items.length)results.append(el('div','reference-empty','没有匹配项，试试其他关键词'));nextOffset=result.next_offset;hasMore=result.has_more;$('referenceMore').hidden=!hasMore;}catch(e){if(version===generation)results.replaceChildren(el('div','reference-empty',e.message));}finally{$('referenceMore').disabled=false;}}
  function openPicker(kind){pickerPick=null;if(!cur)return;hide();pickerTarget={...cur};pickerKind=kind;panel.querySelector('b').textContent=kind==='chat'?'引用对话':'使用技能';$('referenceSearch').value='';$('referenceResults').textContent='正在读取…';$('referenceCaption').textContent=kind==='chat'?'选择准确对话，随消息附带最近公开摘要。不会向该对话发送消息。':'按名称或说明搜索当前客户端的本地技能，例如：中文、翻译、表格。';$('referenceMore').hidden=true;openSheet(panel.id);loadPicker();}
  $('referenceSearch').addEventListener('input',e=>{if(e.isComposing)return;clearTimeout(timer);timer=setTimeout(()=>loadPicker(),180);});$('referenceSearch').addEventListener('compositionend',()=>loadPicker());$('referenceMore').onclick=()=>loadPicker(true);
  function pickChat(title,onPick){
    openPicker('chat');pickerPick=onPick;panel.querySelector('b').textContent=title;
    $('referenceCaption').textContent='选择对话后，引文会放进它的草稿。';
  }
  window.referencesUI={repaint(){main.paint();},attach,insertTrigger,addChat,addHandback,handback,setSlashSource(fn){slashSource=fn;},invalidateSlashCache,registerCommand(cmd){commands.set(cmd.name,cmd);},addQuote,pickChat,onOpen(){hide();closeCarry();invalidateSlashCache();main.paint();},onClose(){hide();closeCarry();invalidateSlashCache();pickerTarget=null;pickerPick=null;},onSheetClose(id){if(id===panel.id){generation++;pickerTarget=null;pickerPick=null;}},
    count(){return entries().length;},snapshot(me=cur){return entries(me).filter(v=>!(isFile(v)&&v.status)).map(v=>({...v}));},
    clear(me){drafts.set(chatKey(me),[]);try{save(me);}catch(e){}refresh(me);},
    restore(me,refs){if(entries(me).length)throw Error('当前已有引用，请先处理');drafts.set(chatKey(me),(refs||[]).map(v=>({...v})));save(me);refresh(me);},openPicker,
    // files (files-ui.js): ones picked on the computer, ones from the phone to send up, and how many are attached
    addFiles(me,refs){const all=entries(me);let full=false;
      for(const ref of refs){if(all.some(v=>isFile(v)&&v.path&&v.path.toLowerCase()===String(ref.path).toLowerCase()))continue;if(all.filter(isFile).length>=filesUI.MAX_FILES){full=true;break;}all.push({...ref});}
      if(full)toast('一条消息最多附 '+filesUI.MAX_FILES+' 个文件或文件夹',true);try{save(me);}catch(e){toast('文件草稿未能保存，请保持页面打开',true);}refresh(me);},
    uploadFiles(me,files){window.filesUI?.upload(files,target(me));},
    fileCount(me=cur,withPending=false){return entries(me).filter(v=>isFile(v)&&(withPending||!v.status)).length;},
    pendingCount(me=cur){return entries(me).filter(v=>isFile(v)&&v.status).length;}};
  const main=attach(input,{owner:()=>cur&&!window.newChatUI?.isPreview?.(cur)?cur:null,chips});
  dispatchEvent(new CustomEvent('teleply-references-ready'));
}
if(window.pageParts)pageParts.initialize('referencesUI',['claudeUI'],initializereferencesUI);else initializereferencesUI();
