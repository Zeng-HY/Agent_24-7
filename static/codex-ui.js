/* Codex composer controls. All effects go through authenticated, narrow endpoints. */
(() => {
  const drafts = new Map(), states = new Map(), requests = new Map();
  let modelEdit = null;
  const uid = () => [...crypto.getRandomValues(new Uint8Array(16))].map(v=>v.toString(16).padStart(2,'0')).join('');
  const same = (a,b) => JSON.stringify(a) === JSON.stringify(b);
  const canonicalSettings = value => value ? {...value,service_tier:(!value.service_tier||value.service_tier==='default')?null:value.service_tier==='fast'?'priority':value.service_tier} : null;
  const isCodex = me => Agents.cardLayout(me?.app) === 'codex.v1';
  const active = me => cur?.app === me.app && cur.id === me.id;
  const current = () => cur && (isCodex(cur) || Agents.can(cur.app, 'attachments')) ? cur : null;
  const storageKey = id => 'lbr_codex_draft_'+id;
  const localGet = (key,fallback) => { try { return JSON.parse(localStorage.getItem(key)) ?? fallback; } catch(e) { return fallback; } };
  function draft(me) {
    // Image drafts and model settings belong to one assistant and conversation.
    const id=chatKey(me);
    if (!drafts.has(id)) {
      let saved=localGet(storageKey(id),null);
      if(!saved){
        const previous=storageKey(me.id);
        saved=localGet(previous,null);
        if(saved){
          try{
            localStorage.setItem(storageKey(id),JSON.stringify(saved));
            localStorage.removeItem(previous);
          }catch{} // keep the old copy if the new one could not be written
        }else saved={};
      }
      drafts.set(id,{settings:canonicalSettings(saved.settings),base:canonicalSettings(saved.base),images:(saved.images||[]).map(v=>({...v,status:v.meta?'ready':'failed',error:v.meta?'':'图片尚未上传，请重试'}))});
    }
    return drafts.get(id);
  }
  function save(me) {
    const id=chatKey(me),d=draft(me);
    // pc: a picture picked on the computer (files-ui.js), read in again from there when its upload has to be redone
    try {localStorage.setItem(storageKey(id),JSON.stringify({settings:d.settings,base:d.base,images:d.images.map(v=>({localId:v.localId,name:v.name,size:v.size,meta:v.meta||null,...(v.pc?{pc:v.pc}:{})}))}));} catch(e) {toast('浏览器未能保存草稿，请保持页面打开',true);}
  }
  const css=document.createElement('style');
  css.textContent=`
    .cv-row{flex-direction:column;align-items:stretch}.composer-tools{position:absolute;left:8px;bottom:6px;right:58px;display:flex;gap:4px;align-items:center;height:44px}
    .composer-tools .icon-btn{display:flex;align-items:center;justify-content:center;flex:none;width:44px;height:44px;min-height:44px;padding:10px;line-height:1}
    .composer-chip{display:inline-flex;align-items:center;justify-content:center;gap:7px;height:44px;line-height:20px;border:0;background:transparent;border-radius:999px;padding:0 8px;min-height:44px;font-size:12px;font-weight:500;white-space:nowrap;overflow:hidden;text-overflow:ellipsis;max-width:150px}
    .composer-label{display:block;min-width:0;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}.composer-chip::after{content:'';flex:none;width:5px;height:5px;border:solid var(--muted);border-width:0 1.5px 1.5px 0;transform:translateY(-2px) rotate(45deg)}#modeChoice{flex-shrink:0}#modelChoice{min-width:0;flex-shrink:1}
    .composer-chip.is-plan{color:var(--blue);background:#eef2ff}.attachment-previews{display:flex;gap:12px;overflow-x:auto;padding:8px 4px;min-height:88px}
    .attachment-tile{position:relative;flex:none;width:76px;min-height:84px}.attachment-tile img{width:72px;height:64px;object-fit:cover;border-radius:12px;background:#fff;border:1px solid var(--line)}
    .attachment-tile .remove-image{position:absolute;top:-6px;right:-6px;min-width:44px;min-height:44px;border:0;background:transparent;padding:8px;color:var(--text)}
    .remove-image span{display:flex;align-items:center;justify-content:center;width:24px;height:24px;background:white;border:1px solid var(--line);border-radius:50%}
    .attachment-tile small{font-size:11px;color:var(--muted);display:block;max-width:76px;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
    .attachment-tile .retry-image{font-size:11px;padding:2px 4px;min-height:28px;width:76px;color:var(--red)}.attachment-open{padding:0;border:0;background:transparent;min-height:64px}
    .codex-card{margin:20px 0;padding:16px;border:1px solid var(--line);border-radius:20px;background:#fff;box-shadow:0 2px 12px rgba(29,35,48,.025);font-size:15px;line-height:1.6}
    .card-title{display:flex;align-items:center;justify-content:space-between;gap:8px;font-size:16px;font-weight:600;margin:0 0 12px}.card-state{font-size:12px;color:var(--muted);font-weight:400}
    .option-card{display:flex;align-items:flex-start;gap:10px;width:100%;padding:12px;border:1px solid var(--line);border-radius:14px;text-align:left;font-weight:400;margin:8px 0;background:#fff;font-size:14px}
    .option-card[aria-checked=true]{border-color:var(--blue);background:#eef2ff}.option-card .choice-dot{width:18px;height:18px;border:1px solid var(--line);border-radius:50%;flex:none;margin-top:3px}
    .option-card[aria-checked=true] .choice-dot{border:5px solid var(--blue)}.option-card small{font-size:12px;color:var(--muted);display:block;margin-top:4px}
    .card-actions{display:flex;gap:8px;flex-wrap:wrap;margin-top:16px}.card-actions button{font-size:14px;font-weight:500;padding:10px 16px;border-radius:999px}.card-note{font-size:13px;color:var(--muted);margin-top:8px;white-space:pre-wrap}.card-note.error{color:var(--red)}
    .plan-preview{max-height:240px;overflow:hidden;position:relative;font-size:14px;white-space:pre-wrap}.plan-preview.expanded{max-height:none}.plan-read{border:0;background:transparent;color:var(--blue);padding:8px 0;font-size:13px;font-weight:400}
    html:not([data-console="1"]) .plan-preview{white-space:normal;line-height:1.65;margin-top:8px;overflow-wrap:anywhere}
    html:not([data-console="1"]) .plan-preview :is(ol,ul){padding-inline-start:22px;margin:8px 0}
    html:not([data-console="1"]) .plan-preview :is(li,p){margin:4px 0}
    .plan-preview pre{overflow:auto;white-space:pre;font-size:12px;background:var(--bg);padding:8px;border-radius:8px}.sent-images{display:flex;gap:8px;flex-wrap:wrap;margin:8px 0}.sent-images button{padding:0;overflow:hidden;border:0;background:transparent;border-radius:14px}.sent-images img{display:block;width:110px;height:100px;object-fit:cover;border-radius:14px}.image-history{margin-left:auto;max-width:88%}.image-history .hint{text-align:right;font-size:11px}
    .codex-control-note{display:flex;align-items:center;gap:8px;font-size:12px;color:var(--muted);padding:0 8px}.codex-control-note span{flex:1;max-height:40px;overflow:auto}.codex-control-note button{border:0;background:transparent;color:var(--blue);font-size:12px;padding:6px;flex:none}
    .model-list-row{display:flex;align-items:center;justify-content:space-between;gap:12px;width:100%;border:0;background:transparent;text-align:left;padding:12px;font-size:15px;font-weight:500;border-radius:14px}.model-list-row[aria-checked=true]{background:#eef2ff;color:var(--blue)}
    .effort-choices{display:flex;flex-wrap:wrap;gap:8px}.effort-choices button{font-size:13px;font-weight:400;padding:8px 12px;border-radius:999px}.effort-choices button[aria-checked=true]{background:#eef2ff;border-color:var(--blue);color:var(--blue)}
    #imagePreviewSheet .box{height:auto;background:#fff}#imagePreviewSheet img{width:100%;max-height:70dvh;object-fit:contain}.settings-notice{font-size:12px;color:var(--muted);line-height:1.6;margin:0}.setting-heading{font-size:14px;font-weight:600;margin:8px 0}
    .run-bar{display:flex;align-items:center;gap:8px;min-height:36px;padding:0 4px 4px 12px}.run-hint{flex:1;min-width:0;font-size:12px;color:var(--muted);white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
    .run-queue{flex:none;min-height:36px;padding:6px 10px;border:0;border-radius:999px;background:transparent;color:var(--blue);font-size:13px;font-weight:500}.run-queue:active{background:#e8ecf7}.run-queue:disabled{color:var(--muted);opacity:.55}
    @media(max-width:370px){.composer-chip{font-size:11px;padding:8px 5px;max-width:135px}.composer-tools{gap:0}.codex-card{padding:12px}}
    html[data-console="1"] .codex-mode-gear,html[data-console="1"] #codexModePills,html[data-console="1"] #codexStatusStrip{display:none!important}
    .effort-inf{font-size:15px;line-height:1;font-weight:600;margin-right:2px}
    html:not([data-console="1"]) #modeChoice{gap:5px}
    html:not([data-console="1"]) #modeChoice .codex-mode-gear{display:inline-flex;align-items:center;justify-content:center;flex:none;line-height:1}
    html:not([data-console="1"]) #modeChoice.is-gear-only{width:40px;padding:0;color:var(--muted)}
    html:not([data-console="1"]) #modeChoice.is-gear-only::after,html:not([data-console="1"]) #modeChoice.is-gear-only .composer-label{display:none}
    html:not([data-console="1"]) #modeChoice.is-managed{color:var(--blue);background:#eef2ff}
    html:not([data-console="1"]) #modeChoice.is-compacting{color:var(--blue)}
    html:not([data-console="1"]) #modelChoice.is-persistent{color:var(--blue)}
    html:not([data-console="1"]) #codexModePills{display:flex;flex-wrap:wrap;gap:6px;padding:2px 4px 6px}
    html:not([data-console="1"]) .codex-mode-pill{display:inline-flex;align-items:center;gap:4px;min-height:28px;padding:0 4px 0 10px;border-radius:999px;font-size:12px;font-weight:500;background:#eef2ff;color:var(--blue);border:1px solid rgba(37,99,235,.18);max-width:100%}
    html:not([data-console="1"]) .codex-mode-pill>span{overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
    html:not([data-console="1"]) .codex-mode-pill>button{flex:none;border:0;background:transparent;color:inherit;min-width:28px;min-height:28px;padding:0;border-radius:999px;font-size:15px;line-height:1;font-weight:400}
    html:not([data-console="1"]) #codexStatusStrip{display:flex;align-items:center;gap:8px;margin:0 0 6px;padding:7px 12px;border-radius:14px;background:var(--bg,#f4f5f7);border:1px solid var(--line,#e1e4ea);font-size:12.5px;line-height:1.45;color:var(--text)}
    html:not([data-console="1"]) #codexStatusStrip.is-warn{background:#fff7ed;border-color:#fed7aa;color:#92400e}
    html:not([data-console="1"]) #codexStatusStrip.is-ok{background:#f0fdf4;border-color:#bbf7d0;color:#166534}
    html:not([data-console="1"]) .codex-status-text{flex:1;min-width:0;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
    html:not([data-console="1"]) #codexStatusStrip.is-wrap .codex-status-text{white-space:normal;overflow-wrap:anywhere}
    html:not([data-console="1"]) .codex-status-btn{flex:none;border:0;background:transparent;color:var(--blue);font-size:12.5px;font-weight:600;min-height:30px;padding:4px 8px;border-radius:999px}
    html:not([data-console="1"]) .codex-status-dismiss{flex:none;border:0;background:transparent;color:inherit;opacity:.7;min-width:30px;min-height:30px;padding:0;border-radius:999px;font-size:16px;line-height:1}
    html:not([data-console="1"]) .codex-mini-ring{position:relative;display:inline-flex;align-items:center;justify-content:center;flex:none;width:24px;height:24px;border-radius:50%;background:conic-gradient(var(--muted) calc(var(--p,0) * 1%),var(--line) 0)}
    html:not([data-console="1"]) .codex-mini-ring.is-warn{background:conic-gradient(var(--amber) calc(var(--p,0) * 1%),var(--line) 0)}
    html:not([data-console="1"]) .codex-mini-ring.is-empty{background:var(--line)}
    html:not([data-console="1"]) .codex-mini-ring>span{position:absolute;inset:3px;border-radius:50%;background:var(--card,#fff);display:flex;align-items:center;justify-content:center;font:600 8px/1 -apple-system,sans-serif;color:var(--muted)}
    html:not([data-console="1"]) #ctxRing.is-compacting i,html:not([data-console="1"]) .codex-mini-ring.is-compacting{background:conic-gradient(var(--blue) 0 30%,var(--line) 30% 100%);animation:codexCompactSpin .95s linear infinite}
    html:not([data-console="1"]) #ctxRing.is-compacting span{color:var(--blue)}
    @keyframes codexCompactSpin{to{transform:rotate(360deg)}}
    @media(prefers-reduced-motion:reduce){html:not([data-console="1"]) #ctxRing.is-compacting i,html:not([data-console="1"]) .codex-mini-ring.is-compacting{animation:none}}
    #codexMobileSheet.popover .box{width:min(332px,calc(100vw - 24px));max-height:calc(var(--overlay-height,100dvh) - 96px);border-radius:20px}
    #codexMobileSheet .sh-head{padding:10px 14px}
    #codexMobileSheet .sh-head b{font-size:15px}
    #codexMobileSheet .sh-body{padding:10px 12px 12px;gap:10px}
    .cmp-sec{display:flex;flex-direction:column;gap:6px}
    .cmp-sec+.cmp-sec{border-top:1px solid var(--line);padding-top:10px}
    .cmp-head{display:flex;align-items:center;justify-content:space-between;gap:8px;font-size:12px;font-weight:600;color:var(--muted);padding:0 2px}
    .cmp-row{display:flex;align-items:center;gap:10px;width:100%;min-height:46px;padding:8px 10px;border:1px solid var(--line);border-radius:14px;background:var(--card,#fff);color:var(--text);text-align:left;font-size:14px;font-weight:500}
    .cmp-row[aria-checked=true]{border-color:var(--blue);background:#eef2ff;color:var(--blue)}
    .cmp-row:disabled{opacity:.5}
    .cmp-row-text{flex:1;min-width:0}
    .cmp-row-text strong{display:block;font-size:14px;font-weight:600;line-height:1.35}
    .cmp-row-text small{display:block;font-size:12px;font-weight:400;color:var(--muted);line-height:1.4;margin-top:2px}
    .cmp-row[aria-checked=true] .cmp-row-text small{color:inherit;opacity:.85}
    .cmp-badge{flex:none;min-width:24px;height:24px;border-radius:999px;display:inline-flex;align-items:center;justify-content:center;font-size:13px;font-weight:600;background:var(--bg);color:var(--muted)}
    .cmp-row[aria-checked=true] .cmp-badge{background:rgba(37,99,235,.14);color:var(--blue)}
    .cmp-check{flex:none;width:18px;height:18px;border-radius:50%;border:1.5px solid var(--line);box-sizing:border-box}
    .cmp-row[aria-checked=true] .cmp-check{border:5px solid var(--blue)}
    .cmp-goal-card{padding:10px;border:1px solid var(--line);border-radius:14px;background:var(--bg);display:flex;flex-direction:column;gap:8px}
    .cmp-goal-state{display:flex;align-items:center;gap:6px;font-size:12px;color:var(--muted)}
    .cmp-goal-tag{display:inline-block;padding:1px 7px;border-radius:999px;font-size:11px;font-weight:600;background:#eef2ff;color:var(--blue)}
    .cmp-goal-tag.is-paused{background:#fff7ed;color:#b45309}
    .cmp-goal-tag.is-complete{background:#f0fdf4;color:#15803d}
    .cmp-goal-obj{font-size:13.5px;line-height:1.45;color:var(--text);word-break:break-word}
    .cmp-goal-actions{display:flex;flex-wrap:wrap;gap:6px}
    .cmp-goal-actions button{min-height:34px;padding:5px 11px;border-radius:999px;font-size:12.5px;font-weight:500}
    .cmp-goal-form{display:flex;gap:6px;align-items:center}
    .cmp-goal-form input{flex:1;min-width:0;min-height:38px;padding:7px 10px;border:1px solid var(--line);border-radius:12px;background:var(--card,#fff);color:var(--text);font:inherit;font-size:14px}
    .cmp-goal-form button{flex:none;min-height:38px;padding:6px 12px;border-radius:12px;font-size:13px;font-weight:600}
    .cmp-compact-card{display:flex;align-items:center;gap:10px;padding:10px;border:1px solid var(--line);border-radius:14px;background:var(--bg)}
    .cmp-compact-info{flex:1;min-width:0}
    .cmp-compact-info strong{display:block;font-size:13.5px;font-weight:600}
    .cmp-compact-info small{display:block;font-size:12px;color:var(--muted);line-height:1.4;margin-top:2px;overflow-wrap:anywhere}
    .cmp-compact-info small.is-warn{color:var(--amber)}
    .cmp-compact-info small.is-ok{color:var(--green)}
    .cmp-compact-btn{flex:none;min-height:36px;padding:6px 12px;border-radius:999px;font-size:13px;font-weight:500}
    :root[data-theme=dark]:not([data-console="1"]) .codex-mode-pill,:root[data-theme=dark]:not([data-console="1"]) #modeChoice.is-managed,:root[data-theme=dark]:not([data-console="1"]) .cmp-row[aria-checked=true]{background:#17253b;color:#b1cdff;border-color:#8ab4ff}
    :root[data-theme=dark]:not([data-console="1"]) #codexStatusStrip{background:#1e1e1e;border-color:#444;color:#eee}
    :root[data-theme=dark]:not([data-console="1"]) #codexStatusStrip.is-warn{background:#302513;border-color:#927144;color:#efbd6a}
    :root[data-theme=dark]:not([data-console="1"]) #codexStatusStrip.is-ok{background:#142b20;border-color:#619779;color:#8ce2af}
    :root[data-theme=dark]:not([data-console="1"]) .cmp-goal-card,:root[data-theme=dark]:not([data-console="1"]) .cmp-compact-card{background:#141414;border-color:#3a3a3a}
    :root[data-theme=dark]:not([data-console="1"]) .codex-mini-ring>span{background:#141414}
  `;
  document.head.append(css);
  const attachmentErrors=el('div','attachment-errors');attachmentErrors.id='attachmentErrors';attachmentErrors.hidden=true;attachmentErrors.setAttribute('role','status');attachmentErrors.setAttribute('aria-live','polite');$('attachmentPreviews').after(attachmentErrors);
  const errorStyle=el('style');errorStyle.textContent='.attachment-errors{font-size:13px;line-height:1.5;color:var(--red);white-space:pre-wrap;overflow-wrap:anywhere;max-height:120px;overflow-y:auto;padding:4px}.attachment-errors p{margin:4px 0}';document.head.append(errorStyle);
  const controlNote=el('div','codex-control-note');controlNote.id='codexControlNote';controlNote.hidden=true;controlNote.append(el('span',''));
  const connectButton=el('button','','电脑上打开');connectButton.onclick=async()=>{const me=current();if(!me)return;await openOnPC();if(active(me))await refresh(me,true);};controlNote.append(connectButton);$('runtimeBar').before(controlNote);
  function sheet(id,title,contents,popover=false) {
    const n=el('div','sheet'+(popover?' popover':''));n.id=id;n.setAttribute('aria-label',title);
    n.innerHTML='<div class="box"><div class="sh-head"><b></b><button class="icon-btn" aria-label="关闭">'+icon('close')+'</button></div><div class="sh-body"></div></div>';
    n.querySelector('b').textContent=title;n.querySelector('button').onclick=()=>closeSheet(id);n.querySelector('.sh-body').innerHTML=contents;
    n.addEventListener('click',e=>{if(e.target===n)closeSheet(id);});document.body.append(n);return n;
  }
  sheet('attachmentMenu','添加图片','<button class="menu-row" id="takePhoto">拍照</button><button class="menu-row" id="choosePhoto">从相册选择</button>',true);
  sheet('modelSheet','模型与推理强度','<div id="modelRows" role="radiogroup" aria-label="模型"></div><div class="setting-heading">推理强度</div><div id="effortRows" class="effort-choices" role="radiogroup" aria-label="推理强度"></div><div class="setting-heading">速度</div><div id="speedRows" class="effort-choices" role="radiogroup" aria-label="速度"></div><p id="speedNotice" class="settings-notice"></p><p id="modelNotice" class="settings-notice"></p><button class="big" id="applyModel">下条消息使用</button>');
  sheet('modeSheet','对话模式','<div id="modeRows" role="radiogroup"></div><p class="settings-notice">选择将在下条消息发送时生效，不会修改正在运行的任务。</p>');
  const mobileSheet=sheet('codexMobileSheet','任务操作','',true);mobileSheet.classList.add('codex-mobile-panel');
  sheet('imagePreviewSheet','查看图片','<img id="fullImage" alt="图片预览">');
  const photo=el('input'),camera=el('input');
  for(const input of [photo,camera]){input.type='file';input.accept='image/*';input.hidden=true;document.body.append(input);input.addEventListener('change',()=>{addFiles([...input.files],input.targetConversation||current());input.value='';input.targetConversation=null;});}
  photo.multiple=true;camera.setAttribute('capture','environment');
  $('takePhoto').onclick=()=>{camera.targetConversation=current();closeSheet('attachmentMenu');camera.click();};
  $('choosePhoto').onclick=()=>{photo.targetConversation=current();closeSheet('attachmentMenu');photo.click();};
  // IndexedDB retains selected files across reloads, including interrupted uploads.
  let dbPromise=null;
  function filesDB(){return dbPromise ||= new Promise((resolve,reject)=>{const req=indexedDB.open('agent-remote-image-drafts',1);req.onupgradeneeded=()=>req.result.createObjectStore('files');req.onsuccess=()=>resolve(req.result);req.onerror=()=>reject(req.error);});}
  async function fileStore(op,key,value){const db=await filesDB();return new Promise((resolve,reject)=>{const tx=db.transaction('files',op==='get'?'readonly':'readwrite');const req=op==='put'?tx.objectStore('files').put(value,key):tx.objectStore('files')[op](key);let result;req.onsuccess=()=>{result=req.result;};tx.oncomplete=()=>resolve(result);tx.onerror=()=>reject(tx.error);});}
  function previewImage(meta){
    const panel=$('imagePreviewSheet'), img=$('fullImage');
    img.src=meta.url || meta.thumbnail || '';
    img.alt=meta.name||'图片预览';
    panel.querySelector('b').textContent=meta.name||'查看图片';
    if(document.documentElement.dataset.console==='1'){
      panel.classList.add('dialog-sheet');
      panel.onclick=e=>{if(!e.target.closest('img,button'))closeSheet(panel.id);};
    }
    openSheet(panel.id);
  }
  // The queue is visible only after sending; the ordinary send button queues during a running turn.
  const codexQueue=el('div','queue-strip');codexQueue.id='codexQueue';codexQueue.hidden=true;
  const codexStatusStrip=el('div','');codexStatusStrip.id='codexStatusStrip';codexStatusStrip.hidden=true;codexStatusStrip.setAttribute('role','status');codexStatusStrip.setAttribute('aria-live','polite');
  document.querySelector('.cv-row').before(codexQueue,codexStatusStrip);
  const codexModePills=el('div','');codexModePills.id='codexModePills';codexModePills.hidden=true;
  $('cvText').before(codexModePills);
  const modeGear=el('span','codex-mode-gear');modeGear.setAttribute('aria-hidden','true');modeGear.innerHTML=window.Icons?.svg?Icons.svg('settings',{size:16}):'⚙';
  $('modeChoice')?.prepend(modeGear);
  const isDesktop=()=>document.documentElement.dataset.console==='1';
  const fetchedCommands=new Map(),commandFetches=new Map(),commandOps=new Map(),compactNotices=new Map(),compactRequests=new Map(),goalQueries=new Map(),goalDrafts=new Map();
  const COMMAND_CACHE_TTL_MS=30000;
  function validDefaultEffort(model){
    const efforts=Array.isArray(model?.efforts)?model.efforts.filter(e=>e!=='persistent'):[];
    if(model?.default_effort&&model.default_effort!=='persistent'&&efforts.includes(model.default_effort))return model.default_effort;
    if(efforts.includes('high'))return 'high';
    if(efforts.includes('medium'))return 'medium';
    return efforts[0]||(model?.default_effort&&model.default_effort!=='persistent'?model.default_effort:'high');
  }
  function rawMobileActions(s){
    const ma=s?.mobile_actions??s?.raw?.mobile_actions;
    return ma&&typeof ma==='object'&&!Array.isArray(ma)?ma:null;
  }
  function ensureCodexCommands(me){
    if(isDesktop()||!isCodex(me))return;
    const key=chatKey(me),cached=fetchedCommands.get(key);
    if(cached&&Date.now()-cached.at<COMMAND_CACHE_TTL_MS)return;
    if(commandFetches.has(key))return;
    const task=(async()=>{
      try{
        const res=await api('/api/composer/commands?app=codex&id='+encodeURIComponent(me.id));
        const names=new Set((Array.isArray(res?.items)?res.items:[]).map(v=>String(v?.name||'').trim().replace(/^\/+/,'').toLowerCase()).filter(Boolean));
        fetchedCommands.set(key,{at:Date.now(),names,ok:true});
      }catch{
        if(!fetchedCommands.has(key))fetchedCommands.set(key,{at:Date.now(),names:new Set(),ok:false});
      }finally{
        commandFetches.delete(key);
        if(active(me)&&!isDesktop()){paintComposer();refreshMobilePanel();}
      }
    })();
    commandFetches.set(key,task);
  }
  function mobileCaps(me,s){
    const key=me?chatKey(me):'',ma=rawMobileActions(s),d=me?draft(me):null;
    const selected=d?.settings||s?.settings||{};
    const model=s?.catalog?.models?.find(m=>m.id===selected?.model)||null;
    const modelSupportsPersistent=Array.isArray(model?.efforts)&&model.efforts.includes('persistent');
    const settingsCaps=me?Agents.settingsNow(me.app,s):[];
    const canModeSetting=settingsCaps.includes('mode');
    const commands=ma
      ?new Set(Array.isArray(ma.commands)?ma.commands.map(c=>String(c||'').trim().replace(/^\/+/,'').toLowerCase()).filter(Boolean):[])
      :(fetchedCommands.get(key)?.names||new Set());
    const canCompact=commands.has('compact');
    const canPlan=ma?(commands.has('plan')||(s?.route==='legacy'&&canModeSetting)):(commands.has('plan')||canModeSetting);
    const canGoalCmd=commands.has('goal');
    const canPersistentCmd=commands.has('persistent');
    const canManaged=ma?.managed===true;
    const mergeGoalPersistent=modelSupportsPersistent&&canPersistentCmd;
    const showGoalManager=canGoalCmd&&!mergeGoalPersistent;
    const goalKnown=ma?ma.goal_known===true:false;
    const goal=ma&&ma.goal&&typeof ma.goal==='object'?ma.goal:null;
    const queried=!goalKnown?(goalQueries.get(key)||null):null;
    const effectiveGoal=goalKnown?goal:(queried?.hasGoal?{objective:queried.objective,status:queried.status||'',queried:true}:null);
    const hasMenu=!!(canCompact||canPlan||mergeGoalPersistent||showGoalManager||canManaged);
    return {ma,commands,selected,model,modelSupportsPersistent,canModeSetting,canCompact,canPlan,canGoalCmd,canPersistentCmd,canManaged,mergeGoalPersistent,showGoalManager,goalKnown,goal,queried,effectiveGoal,hasMenu};
  }
  function runtimePercent(){
    const r=typeof lastRuntime!=='undefined'?lastRuntime:null;
    return r?.context_state==='available'&&Number.isFinite(r.percent)?Math.max(0,Math.min(100,Math.round(r.percent))):null;
  }
  function isCompactingNow(me,s){
    if(!me||!isCodex(me))return false;
    const key=chatKey(me),op=commandOps.get(key);
    return !!(s?.compacting||(op?.kind==='compact'&&op.state==='sending'));
  }
  function syncContextRing(me,s){
    const ring=$('ctxRing');
    if(!ring||isDesktop())return;
    const activeCodex=!!me&&isCodex(me)&&active(me);
    const compacting=activeCodex&&isCompactingNow(me,s);
    ring.classList.toggle('is-compacting',compacting);
    const span=ring.querySelector('span');
    if(compacting){
      ring.hidden=false;
      if(span)span.textContent='压';
      ring.setAttribute('aria-label','正在压缩上下文');
      return;
    }
    const pct=runtimePercent();
    ring.hidden=pct===null;
    if(pct!==null){
      ring.style.setProperty('--p',pct);
      if(span)span.textContent=pct;
      ring.classList.toggle('warn',pct>=80);
      ring.setAttribute('aria-label','上下文已用约 '+pct+'%，查看会话状态');
    }
  }
  if(typeof window.renderRuntime==='function'&&!window.renderRuntime.__codexPocketWrapped){
    const baseRenderRuntime=window.renderRuntime;
    const wrappedRenderRuntime=function(runtime){
      const out=baseRenderRuntime.apply(this,arguments);
      if(!isDesktop()&&cur&&isCodex(cur)){
        syncContextRing(cur,states.get(chatKey(cur)));
        refreshMobilePanel();
      }
      return out;
    };
    wrappedRenderRuntime.__codexPocketWrapped=true;
    window.renderRuntime=wrappedRenderRuntime;
  }
  function makeMiniRing(pct,compacting){
    const ring=el('span','codex-mini-ring'+(compacting?' is-compacting':pct===null?' is-empty':pct>=80?' is-warn':''));
    ring.setAttribute('aria-hidden','true');
    if(!compacting&&pct!==null)ring.style.setProperty('--p',pct);
    ring.append(el('span','',compacting?'压':pct===null?'—':String(pct)));
    return ring;
  }
  function goalStatusLabel(status){
    return ({active:'进行中',paused:'已暂停',complete:'已完成'})[status]||'已设定';
  }
  function renderModePills(me,s,caps){
    if(isDesktop()||!me||!isCodex(me)||!s?.available){
      codexModePills.hidden=true;codexModePills.replaceChildren();codexModePills.dataset.sig='';return;
    }
    const settings=caps.selected,items=[];
    if(caps.canPlan&&settings?.mode==='plan'){
      items.push({id:'plan',label:'计划模式',aria:'取消计划模式',clear:()=>{chooseSettings(me,{mode:'default'});toast('已取消计划模式');}});
    }
    if(caps.mergeGoalPersistent&&settings?.effort==='persistent'){
      items.push({id:'persistent',label:'∞ 持续模式',aria:'退出持续模式',clear:()=>{chooseSettings(me,{effort:validDefaultEffort(caps.model),mode:'default'});toast('已退出持续模式');}});
    }
    if(caps.canManaged&&settings?.managed&&settings?.mode!=='plan'){
      items.push({id:'managed',label:'后台执行',aria:'取消后台执行',clear:()=>{chooseSettings(me,{managed:false});toast('已取消后台执行');}});
    }
    const sig=JSON.stringify([chatKey(me),items.map(v=>v.id),sending]);
    if(codexModePills.dataset.sig===sig)return;
    codexModePills.dataset.sig=sig;
    codexModePills.replaceChildren();
    codexModePills.hidden=!items.length;
    for(const item of items){
      const pill=el('span','codex-mode-pill is-'+item.id);pill.dataset.pill=item.id;
      const x=el('button','','×');x.type='button';x.disabled=sending;x.setAttribute('aria-label',item.aria);
      x.onclick=item.clear;
      pill.append(el('span','',item.label),x);
      codexModePills.append(pill);
    }
  }
  function renderStatusStrip(me,s,caps){
    if(isDesktop()||!me||!isCodex(me)){
      codexStatusStrip.hidden=true;codexStatusStrip.replaceChildren();codexStatusStrip.dataset.sig='';return;
    }
    const key=chatKey(me),op=commandOps.get(key),notice=compactNotices.get(key),pendingCompact=compactRequests.get(key);
    const pct=runtimePercent();
    let kind='',text='',cls='',wrap=false,actionLabel='',actionFn=null,dismissFn=null,showRing=false,ringSpin=false;
    if(s?.compacting||(op?.kind==='compact'&&op.state==='sending')){
      kind='compacting';text=op?.state==='sending'?'正在请求压缩上下文…':'正在压缩上下文…';showRing=true;ringSpin=true;
    }else if(op?.state==='unconfirmed'){
      kind='unconfirmed';text=op.note;cls='is-warn';wrap=true;actionLabel='核对状态';actionFn=()=>verifyCommandReceipt(me);
    }else if(notice&&!notice.dismissed){
      kind='notice:'+notice.noticeId;text=notice.text;cls=notice.failed?'is-warn':'is-ok';wrap=!!notice.failed;
      dismissFn=()=>{notice.dismissed=true;renderStatusStrip(me,states.get(key),mobileCaps(me,states.get(key)));};
    }else if(pendingCompact&&!s?.compacting&&Date.now()-pendingCompact.started<8000){
      kind='compact-req';text='已请求压缩，正在等待电脑确认…';showRing=true;ringSpin=true;
    }else if(s?.running&&s.managed){
      kind='managed-run';text='本轮正在后台执行';
    }else if(caps.showGoalManager&&caps.effectiveGoal?.objective){
      kind='goal';
      const st=caps.effectiveGoal.status?('（'+goalStatusLabel(caps.effectiveGoal.status)+'）'):'';
      text='目标'+st+'：'+caps.effectiveGoal.objective;
      actionLabel='管理';actionFn=()=>openModes();
    }
    const sig=JSON.stringify([key,kind,text,cls,pct,!!s?.running]);
    if(codexStatusStrip.dataset.sig===sig)return;
    codexStatusStrip.dataset.sig=sig;
    codexStatusStrip.replaceChildren();
    codexStatusStrip.className=[cls,wrap?'is-wrap':''].filter(Boolean).join(' ');
    codexStatusStrip.hidden=!kind;
    if(!kind)return;
    codexStatusStrip.dataset.kind=kind.split(':')[0];
    if(showRing)codexStatusStrip.append(makeMiniRing(pct,ringSpin));
    codexStatusStrip.append(el('span','codex-status-text',text));
    if(actionLabel&&actionFn){
      const btn=el('button','codex-status-btn',actionLabel);btn.type='button';btn.onclick=actionFn;codexStatusStrip.append(btn);
    }
    if(dismissFn){
      const x=el('button','codex-status-dismiss','×');x.type='button';x.setAttribute('aria-label','关闭提示');x.onclick=dismissFn;codexStatusStrip.append(x);
    }
  }
  const fileRefs=me=>window.referencesUI?.fileCount(me)||0,filesGoingUp=me=>window.referencesUI?.pendingCount(me)||0;
  async function queueAction(message,action){
    const me=current(),s=states.get(chatKey(me));if(!isCodex(me)||!Agents.canNow(me.app,'queue',s))return false;
    const key='lbr_queue_action_'+me.id+':'+message.id+':'+action;
    let body=localGet(key,null)||{id:me.id,message_id:message.id,action,expected_turn:s?.active_turn_id,request_id:uid()};
    try{localStorage.setItem(key,JSON.stringify(body));const result=await api('/api/codex/queue-action',body);toast(result.text||'已处理');await refresh(me,true);await workspaceUI.pollReceipts();return true;}
    catch(e){toast('结果待核对：'+e.message,true);await refresh(me,true);return false;}
  }
  function paintQueue(me,s){
    const codex=isCodex(me)&&Agents.canNow(me?.app,'queue',s),native=codex?(s?.queued||[]).filter(q=>!window.workspaceUI?.delivered(q.id)):[],local=codex?window.workspaceUI?.pendingQueue(me)||[]:[],rows=[...native,...local.filter(q=>!native.some(n=>n.id===q.id))];
    if(isCodex(me)&&!window.consoleInput?.desktop())$('cvBtn').setAttribute('aria-label',s?.running?'发送并排队':'发送');
    // rebuilt only when it changes (this runs on every refresh): a tap on a button in it is not lost
    const sig=JSON.stringify([rows.map(q=>[q.id,q.text,q.status,!!q.local]),!!s?.running]);if(codexQueue.dataset.sig===sig)return;codexQueue.dataset.sig=sig;
    codexQueue.replaceChildren();codexQueue.hidden=!rows.length;
    for(const q of rows){const row=el('div','queue-row'+(q.status==='queued'?'':' waiting'));row.append(el('p','',q.text));
      const now=el('button','','立即补充'),x=el('button','queue-x','⋯');now.type=x.type='button';
      now.disabled=q.local||q.status!=='queued'||!s?.running;now.setAttribute('aria-label','把这条消息立即补充给这一轮');now.onclick=()=>queueAction(q,'promote');
      x.disabled=q.local||q.status!=='queued';x.setAttribute('aria-label','待发送消息操作');x.onclick=()=>workspaceUI.queueMenu(me,q,()=>queueAction(q,'cancel'));
      row.append(now,x);window.navigationUI?.tapTick?.(now);window.navigationUI?.tapTick?.(x);codexQueue.append(row);}
  }
  const monoControls=()=>document.documentElement.dataset.consoleDesign==='mono';
  const strengthButton=el('button','composer-chip');
  strengthButton.id='codexEffortChoice';
  strengthButton.hidden=true;
  strengthButton.type='button';
  strengthButton.setAttribute('aria-label','推理强度与速度');
  strengthButton.setAttribute('aria-haspopup','dialog');
  const strengthLabel=el('span','composer-label');
  strengthButton.append(strengthLabel);
  strengthButton.onclick=()=>openModels(true);
  $('modelChoice').after(strengthButton);
  function paintComposer(){
    const me=current();$('codexComposerTools').hidden=!isCodex(me);$('attachmentPreviews').hidden=true;attachmentErrors.hidden=true;controlNote.hidden=true;
    paintQueue(me,states.get(chatKey(me)));
    if(!isCodex(me)){
      codexModePills.hidden=true;codexStatusStrip.hidden=true;
      if(!isDesktop())syncContextRing(null,null);
    }
    if(!me)return;
    const d=draft(me),s=states.get(chatKey(me)),settings=d.settings||s?.settings;
    const onDesktop=isDesktop();
    const away=isCodex(me) && !!s && !s.available;
    const modelObj=s?.catalog?.models?.find(m=>m.id===settings?.model);
    const modelName=modelObj?.name || modelLabel(settings?.model);
    const separate=monoControls() && !away && !!settings && !!modelObj?.efforts?.length;
    const caps=!onDesktop&&isCodex(me)?mobileCaps(me,s):null;
    const persistentActive=!onDesktop&&!!caps?.mergeGoalPersistent&&settings?.effort==='persistent';
    const strength=persistentActive?'∞':(EFFORT[settings?.effort]||settings?.effort||'默认');
    strengthButton.hidden=!separate;
    strengthButton.disabled=sending || !s?.available;
    strengthLabel.textContent=strength;
    $('modelChoice').querySelector('.composer-label').textContent=away ? (onDesktop?'重试读取':'电脑上打开') : settings ? modelName+(separate?'':' · '+strength) : '模型';
    $('modelChoice').classList.toggle('is-persistent',persistentActive);
    $('modelChoice').setAttribute('aria-label',persistentActive?('模型 '+modelName+'，持续模式 Persistent'):'选择模型与推理强度');
    const canMode=Agents.settingsNow(me.app,s).includes('mode');
    const modeBtn=$('modeChoice'),modeLabel=modeBtn.querySelector('.composer-label');
    $('modelChoice').classList.toggle('is-away',away);
    if(onDesktop){
      modeBtn.hidden=away||!canMode;
      modeLabel.textContent=modeNames[modeKey(settings)];
      modeBtn.classList.toggle('is-plan',settings?.mode==='plan');
      modeBtn.classList.remove('is-gear-only','is-managed','is-compacting');
      modeBtn.disabled=sending || !s?.available || !canMode;
      modeBtn.setAttribute('aria-label','选择模式');
      $('cvText').placeholder=canMode&&settings?.mode==='plan'?'说明需要规划或调整的内容…':'输入消息…';
    }else if(isCodex(me)){
      const hasMenu=!!caps?.hasMenu,compacting=isCompactingNow(me,s);
      const isPlan=!!caps?.canPlan&&settings?.mode==='plan';
      const isManaged=!!caps?.canManaged&&!!settings?.managed&&!isPlan;
      modeBtn.hidden=away||!hasMenu;
      modeBtn.disabled=sending||!s?.available||!hasMenu;
      modeBtn.classList.toggle('is-plan',isPlan);
      modeBtn.classList.toggle('is-managed',isManaged);
      modeBtn.classList.toggle('is-compacting',compacting);
      const shortText=compacting?'压缩中':isPlan?'计划':isManaged?'后台':'';
      modeLabel.textContent=shortText;
      modeBtn.classList.toggle('is-gear-only',!shortText);
      modeBtn.setAttribute('aria-haspopup','dialog');
      modeBtn.setAttribute('aria-label',shortText?('任务操作与模式：'+shortText):'任务操作与模式');
      $('cvText').placeholder=isPlan?'说明需要规划或调整的内容…':'输入消息…';
      renderModePills(me,s,caps);
      renderStatusStrip(me,s,caps);
      syncContextRing(me,s);
    }else{
      modeBtn.hidden=true;
    }
    $('modelChoice').disabled=sending || (!away && !s?.available);$('addImageBtn').disabled=sending;
    const box=$('attachmentPreviews');box.innerHTML='';box.hidden=!d.images.length;
    for(const image of d.images){
      const tile=el('div','attachment-tile'),open=el('button','attachment-open');open.type='button';open.setAttribute('aria-label','预览 '+image.name);
      const img=el('img');img.alt=image.name;img.src=image.meta?.thumbnail||image.localUrl||'';open.append(img);open.onclick=()=>previewImage(image.meta||{url:image.localUrl,name:image.name});tile.append(open);
      const remove=el('button','remove-image');remove.innerHTML='<span>×</span>';remove.setAttribute('aria-label','移除 '+image.name);remove.disabled=sending;remove.onclick=()=>removeImage(me,image.localId);tile.append(remove);
      if(!onDesktop || image.status!=='ready')tile.append(el('small','',image.status==='uploading'?'上传中…':image.status==='ready'?'待发送':image.error||'上传失败'));
      if(image.status==='failed'){const retry=el('button','retry-image','重试上传');retry.onclick=()=>uploadImage(me,image);tile.append(retry);}box.append(tile);
    }
    const failures=new Map();d.images.forEach((image,index)=>{if(image.status==='failed'){const text=image.error||'上传失败';if(!failures.has(text))failures.set(text,[]);failures.get(text).push(index+1);}});
    const errors=[...failures].map(([text,indices])=>'第 '+indices.join('、')+' 张：'+text),errorSig=JSON.stringify(errors);attachmentErrors.hidden=!errors.length;
    if(attachmentErrors.dataset.sig!==errorSig){attachmentErrors.replaceChildren(...errors.map(text=>el('p','',text)));attachmentErrors.dataset.sig=errorSig;}
    if(d.settings){$('runtimeScope').textContent='上次实际记录 · 已选择下轮设置';}
    updateSendButton();
  }
  async function addFiles(files,me){
    if(!me||sending)return;const d=draft(me);
    if(d.images.length+files.length>5){toast('每条消息最多 5 张图片',true);return;}
    if(files.some(f=>f.size>20*1024*1024)||d.images.reduce((n,v)=>n+v.size,0)+files.reduce((n,f)=>n+f.size,0)>50*1024*1024){toast('单张最多 20 MB，合计最多 50 MB',true);return;}
    for(const f of files){const image={localId:uid(),name:f.name||'照片',size:f.size,file:f,localUrl:URL.createObjectURL(f),status:'uploading'};d.images.push(image);save(me);paintComposer();try{await fileStore('put',image.localId,f);}catch(e){toast('图片草稿无法持久保存，请保持页面打开',true);}await uploadImage(me,image);}
  }
  async function uploadImage(me,image){
    if(image.inflight)return;image.inflight=true;image.status='uploading';if(active(me))paintComposer();
    try{
      if(image.pc&&!image.file){  // a picture on the computer: read in again from where it is
        const data=await api('/api/files/image',{ref:image.pc,app:me.app,id:me.id},30000);
        if(!draft(me).images.includes(image)){await api('/api/codex/remove-attachment',{id:me.id,attachment:data.id});return;}
        image.meta=data;image.status='ready';image.error='';return;
      }
      const file=image.file||await fileStore('get',image.localId);if(!file)throw Error('图片草稿不存在，请重新选择');
      image.file=file;if(!image.localUrl)image.localUrl=URL.createObjectURL(file);
      const uploadUrl=Agents.isLegacy(me.app)?'/api/codex/upload?app='+encodeURIComponent(me.app)+'&id='+encodeURIComponent(me.id)+'&name='+encodeURIComponent(image.name):'/api/agents/'+encodeURIComponent(me.app)+'/upload?id='+encodeURIComponent(me.id)+'&name='+encodeURIComponent(image.name);
      const response=await fetch(uploadUrl,{method:'POST',headers:{'Content-Type':file.type||'application/octet-stream','X-Teleply-Protocol':'2'},body:file});
      const data=await response.json();if(!response.ok)throw Error(data.error||'上传失败');
      if(!draft(me).images.includes(image)){if(Agents.isLegacy(me.app))await api('/api/codex/remove-attachment',{id:me.id,attachment:data.id});return;}
      image.meta=data;image.status='ready';image.error='';
    }catch(e){image.status='failed';image.error=e.message;}
    finally{image.inflight=false;save(me);if(active(me))paintComposer();}
  }
  async function removeImage(me,id){const d=draft(me),image=d.images.find(v=>v.localId===id);d.images=d.images.filter(v=>v.localId!==id);save(me);paintComposer();if(image?.localUrl)URL.revokeObjectURL(image.localUrl);fileStore('delete',id).catch(()=>{});if(image?.meta&&Agents.isLegacy(me.app))try{await api('/api/codex/remove-attachment',{id:me.id,attachment:image.meta.id});}catch(e){toast('已从草稿移除；电脑临时文件将过期清理',true);}}
  async function refresh(me,force=false){
    if(window.newChatUI?.isPreview(me))return;
    if(!isCodex(me) || (!force && window.workspaceUI && !workspaceUI.canPoll()))return;if(requests.has(me.id)){if(!force)return requests.get(me.id);await requests.get(me.id);}
    const task=(async()=>{try{
      const data=await api('/api/codex/state?id='+encodeURIComponent(me.id)+(force?'&fresh=1':''));
      await applyState(me,data);}
      catch(e){states.set(chatKey(me),{available:false,reason:e.message});if(active(me)){paintComposer();refreshMobilePanel();}}finally{requests.delete(me.id);}})();requests.set(me.id,task);return task;
  }
  async function applyState(me,data){
    if(!isCodex(me)||!data)return;
    const key=chatKey(me),prev=states.get(key);
    let compactEnded=false;
    if(data.compacting){
      compactNotices.delete(key);
      compactRequests.set(key,{...(compactRequests.get(key)||{}),sawCompacting:true});
      const op=commandOps.get(key);
      if(op?.kind==='compact'&&op.state==='unconfirmed')commandOps.delete(key);
    }
    if(data.native_notice && nativeNotices.get(key)!==data.native_notice_id){
      nativeNotices.set(key,data.native_notice_id);
      compactRequests.delete(key);
      compactNotices.set(key,{text:data.native_notice,failed:!!data.native_failed,noticeId:data.native_notice_id,dismissed:false});
      if(prev?.compacting&&!data.compacting)compactEnded=true;
      if(active(me))toast(data.native_notice,!!data.native_failed);
    }else if(prev?.compacting&&!data.compacting&&!data.native_notice){
      compactRequests.delete(key);
      compactNotices.set(key,{text:'上下文压缩已结束',failed:false,noticeId:'compact-end:'+Date.now(),dismissed:false});
      compactEnded=true;
    }
    if(rawMobileActions(data)?.goal_known===true)goalQueries.delete(key);
    states.set(key,data);window.activityUI?.onControl(me,data);
    if(!isDesktop()&&data.available&&!rawMobileActions(data))ensureCodexCommands(me);
    if(active(me)){window.updateConvBranchUI?.();updateSendButton();}
      const pending=pendingSends.get(key);
      if(pending?.request_id && pending.state==='unconfirmed'){
        try{const receipt=await api('/api/codex/receipt?id='+encodeURIComponent(me.id)+'&request_id='+encodeURIComponent(pending.request_id));if(receipt.state==='accepted')settleReceipt(me,pending,receipt.result);}catch(e){}
      }
      if(active(me) && !document.hidden && !window.workspaceUI?.composing && states.get(key)===data){
        if(data.available && typeof data.running==='boolean'){me.status=data.running?'running':'idle';$('cvMeta').textContent=Agents.name(me.app)+(me.folder?' · '+me.folder:'')+' · '+STATUS[me.status];}
        if(data.compacting&&typeof boostUntil==='number')boostUntil=Math.max(boostUntil,Date.now()+30000);
        paintComposer();refreshMobilePanel();renderMsgs(currentMessages);renderAsk(me,data);
        if(compactEnded)Promise.resolve(loadConv(true)).catch(()=>{});
      }
  }
  const nativeNotices = new Map();
  function parseCodexSlash(raw){
    const m=String(raw||'').trim().match(/^\/(compact|plan|persistent|goal)(?:\s+([\s\S]*))?$/i);
    return m?{cmd:'/'+m[1].toLowerCase(),name:m[1].toLowerCase(),arg:(m[2]||'').trim()}:null;
  }
  function selectSlashMode(me, raw) {
    if (!isCodex(me) || !/^\/(plan|persistent|goal)$/.test(raw)) return false;
    const s = states.get(chatKey(me));
    if (!isDesktop()) {
      if (!s?.available) return false;
      const caps = mobileCaps(me, s);
      if (raw === '/goal' && !caps.mergeGoalPersistent) return false;
      if (raw === '/plan' && !caps.canPlan) {
        toast('当前会话不支持计划模式。',true);
        return true;
      }
      if (raw === '/persistent' && !caps.canPersistentCmd) {
        toast('当前会话不支持 Persistent。',true);
        return true;
      }
      if (raw !== '/plan' && !caps.modelSupportsPersistent) {
        toast('当前模型不支持 Persistent，请先选择支持此模式的模型。',true);
        return true;
      }
      if (s.running || s.compacting) { toast('请等本轮结束再切换模式。',true); return true; }
      const plan = raw === '/plan';
      const values = plan ? {mode:'plan',managed:false} : {mode:'default',effort:'persistent',managed:false};
      if (plan && caps.selected.effort==='persistent') values.effort=validDefaultEffort(caps.model);
      chooseSettings(me, values);
      const field=$('cvText');
      field.value=''; saveDraft(); autoGrow(); updateSendButton(); field.focus();
      toast(plan?'已选计划模式，输入要规划的任务':'已选 Persistent，输入要持续推进的任务');
      return true;
    }
    if (!s?.available || !Agents.settingsNow(me.app,s).includes('mode')) return false;
    const selected = draft(me).settings || s.settings;
    const model = s.catalog?.models?.find(m => m.id === selected?.model);
    const supports = model?.efforts?.includes('persistent');
    if (raw === '/goal' && !supports) return false;
    if (raw !== '/plan' && !supports) {
      toast('当前模型不支持 Persistent，请先选择支持此模式的模型。',true);
      return true;
    }
    if (s.running) { toast('请等本轮结束再切换模式。',true); return true; }
    const plan = raw === '/plan';
    const values = plan ? {mode:'plan'} : {mode:'default',effort:'persistent',managed:false};
    if (plan && selected.effort==='persistent') values.effort=validDefaultEffort(model);
    chooseSettings(me, values);
    const field=$('cvText');
    field.value=''; saveDraft(); autoGrow(); updateSendButton(); field.focus();
    toast(plan?'已选计划模式，输入要规划的任务':'已选 Persistent，输入要持续推进的任务');
    return true;
  }
  function sameSettings(a,b){
    if(!a||!b)return !a&&!b;
    return (a.model??null)===(b.model??null)&&(a.effort??null)===(b.effort??null)&&(a.mode??'default')===(b.mode??'default')&&(a.service_tier??null)===(b.service_tier??null)&&!!a.managed===!!b.managed;
  }
  function chooseSettings(me,values){
    const d=draft(me),s=states.get(chatKey(me));if(!s?.available)return;
    const base=canonicalSettings({...s.settings}),next=canonicalSettings({...(d.settings||s.settings),...values});
    if(!isDesktop()&&sameSettings(next,base)){d.base=null;d.settings=null;}
    else{d.base=base;d.settings=next;}
    save(me);paintComposer();if(!isDesktop())refreshMobilePanel();hideNote();
  }
  function modelList(){return states.get(chatKey(current()))?.catalog?.models||[];}
  function showModels(strength) {
    const panel=$('modelSheet');
    const levels=monoControls() && strength===true && !strengthButton.hidden;
    panel.toggleAttribute('data-strength',levels);
    panel.querySelector('.sh-head b').textContent=monoControls()?(levels?'推理与速度':'模型'):'模型与推理强度';
    renderModels();
    openSheet('modelSheet',levels?strengthButton:null);
  }
  function finishModelPick() {
    renderModels();
    if(monoControls()&&!$('applyModel').disabled&&current()) {
      chooseSettings(cur,modelEdit);
      closeSheet('modelSheet');
    }
  }
  function renderModels(){
    const onDesktop=isDesktop(),caps=!onDesktop&&cur?mobileCaps(cur,states.get(chatKey(cur))):null;
    const rows=$('modelRows');rows.innerHTML='';for(const m of modelList()){
      const b=el('button','model-list-row');b.setAttribute('role','radio');b.setAttribute('aria-checked',String(modelEdit.model===m.id));b.append(el('span','',m.name));if(modelEdit.model===m.id){const mark=el('span');mark.innerHTML=icon('check');b.append(mark);}
      b.onclick=()=>{
        modelEdit.model=m.id;
        if(!(m.service_tiers||[]).some(t=>t.id===modelEdit.service_tier))modelEdit.service_tier=null;
        const allowed=(m.efforts||[]).filter(v=>onDesktop||v!=='persistent'||caps?.canPersistentCmd);
        if(!allowed.includes(modelEdit.effort))modelEdit.effort=validDefaultEffort(m);
        finishModelPick();
      };
      rows.append(b);
    }
    const efforts=$('effortRows');efforts.innerHTML='';const m=modelList().find(m=>m.id===modelEdit.model);
    const effortValues=(m?.efforts||[]).filter(v=>onDesktop||v!=='persistent'||caps?.canPersistentCmd||modelEdit.effort===v);
    for(const value of effortValues){
      const b=el('button');
      if(!onDesktop&&value==='persistent'){
        b.dataset.effort='persistent';
        b.setAttribute('aria-label','持续模式 Persistent');
        b.append(el('span','effort-inf','∞'),document.createTextNode(' Persistent'));
      }else{
        b.textContent=EFFORT[value]||value;
      }
      b.setAttribute('role','radio');b.setAttribute('aria-checked',String(modelEdit.effort===value));
      b.onclick=()=>{modelEdit.effort=value;if(value==='persistent'){modelEdit.mode='default';modelEdit.managed=false;}finishModelPick();};
      efforts.append(b);
    }
    const speeds=$('speedRows');speeds.replaceChildren();
    for(const tier of [{id:null,name:'标准'},...(m?.service_tiers||[])]){const b=el('button','',tier.name);b.setAttribute('role','radio');b.setAttribute('aria-checked',String((modelEdit.service_tier??null)===tier.id));b.onclick=()=>{modelEdit.service_tier=tier.id;finishModelPick();};speeds.append(b);}
    $('speedNotice').textContent=m?.service_tiers?.find(t=>t.id===modelEdit.service_tier)?.description||'速度与推理强度分别设置。Fast 模式可能增加用量。';
    $('applyModel').disabled=!m||!m.efforts.includes(modelEdit.effort);$('modelNotice').textContent=monoControls()?(modelList().length?'下条消息生效':'暂时读不到模型列表'):'使用桌面最近的模型目录。目录更新时间：'+stamp(states.get(chatKey(cur))?.catalog?.updated_at)+'。设置在下条消息发送时生效。';
  }
  $('applyModel').onclick=()=>{
    if(!current())return;
    const next={...modelEdit};
    if(next.effort==='persistent'){next.mode='default';next.managed=false;}
    chooseSettings(cur,next);closeSheet('modelSheet');toast('已选择下条消息的模型与推理强度');
  };
  async function openModels(strength=false){const me=current();if(!me)return;const onDesktop=document.documentElement.dataset.console==='1';if(me.app==='codex'&&states.get(chatKey(me))?.available===false){if(!onDesktop){await openOnPC();if(active(me))await refresh(me,true);return;}await refresh(me,true);const retryState=states.get(chatKey(me));if(!active(me))return;if(!retryState?.available){showNote(retryState?.reason||'Codex 状态暂时无法读取，请稍后重试','warn');return;}modelEdit={...(draft(me).settings||retryState.settings)};showModels(strength);return;}await refresh(me,true);const s=states.get(chatKey(me));if(!active(me)||!s?.available)return;modelEdit={...(draft(me).settings||s.settings)};showModels(strength);}
  function modeKey(settings) {
    if(settings?.mode==='plan')return 'plan';
    if(settings?.effort==='persistent')return 'persistent';
    return settings?.managed?'managed':'default';
  }
  const modeNames={default:'普通执行',plan:'计划模式',persistent:'持续模式',managed:'后台执行'};
  function mobilePanelOpen(){return overlays.some(o=>o.id==='codexMobileSheet');}
  function refreshMobilePanel(){
    if(isDesktop()||!mobilePanelOpen())return;
    renderMobilePanel(false);
  }
  function markCompactRequested(key,op){
    // The terminal notification can arrive before the HTTP acknowledgement.
    if(nativeNotices.get(key)!==op.previousNotice)return;
    compactNotices.delete(key);
    compactRequests.set(key,{request_id:op.request_id,started:Date.now(),sawCompacting:false});
  }
  async function verifyCommandReceipt(me){
    const target=me?{app:me.app,id:me.id}:current();
    if(!target||!isCodex(target))return;
    const key=chatKey(target),op=commandOps.get(key);
    if(!op||op.state!=='unconfirmed'||op.checking)return;
    op.checking=true;
    if(active(target)){paintComposer();refreshMobilePanel();}
    try{
      const receipt=await api('/api/codex/receipt?id='+encodeURIComponent(target.id)+'&request_id='+encodeURIComponent(op.request_id));
      if(receipt?.state==='accepted'){
        const note=receipt.result?.text||(op.kind==='compact'?'已开始压缩':'已执行');
        commandOps.delete(key);
        if(op.kind==='compact')markCompactRequested(key,op);
        if(active(target))toast(note);
      }else if(['unknown','rejected'].includes(receipt?.state)){
        commandOps.delete(key);
        if(active(target))toast('电脑未收到上次操作，可重新操作');
      }else if(active(target)){
        toast('仍未确认结果，请稍后再核对；不会自动重发',true);
      }
    }catch(e){
      if(active(target))toast('核对失败：'+e.message+'；不会自动重发',true);
    }finally{
      op.checking=false;
      await refresh(target,true);
      if(active(target)){paintComposer();refreshMobilePanel();}
    }
  }
  function applyGoalCommandFeedback(key,commandText,note,caps){
    if(commandText==='/goal clear'){
      goalQueries.set(key,{text:note||'已清除目标',hasGoal:false,objective:'',status:'',at:Date.now()});
    }else if(commandText==='/goal pause'){
      goalQueries.set(key,{text:note||'已暂停目标',hasGoal:true,objective:caps?.effectiveGoal?.objective||'',status:'paused',at:Date.now()});
    }else if(commandText==='/goal resume'){
      goalQueries.set(key,{text:note||'已恢复目标',hasGoal:true,objective:caps?.effectiveGoal?.objective||'',status:'active',at:Date.now()});
    }else if(commandText==='/goal status'){
      const s=String(note||'').trim();
      if(s.startsWith('当前目标：')){
        goalQueries.set(key,{text:s,hasGoal:true,objective:s.slice('当前目标：'.length).trim(),status:'',at:Date.now()});
      }else if(s.includes('没有目标')){
        goalQueries.set(key,{text:s,hasGoal:false,objective:'',status:'',at:Date.now()});
      }else{
        goalQueries.set(key,{text:s||'已读取目标状态',hasGoal:null,objective:'',status:'',at:Date.now()});
      }
    }
  }
  async function sendCodexCommand(me,commandText,opts={}){
    if(!me||!isCodex(me))return {ok:false};
    const target={app:me.app,id:me.id},key=chatKey(target),s=states.get(key);
    if(!s?.available){if(active(target))toast(s?.reason||'Codex 控制连接不可用',true);return {ok:false};}
    if(s.running||s.compacting){if(active(target))toast('请等当前轮次结束后再操作',true);return {ok:false};}
    const caps=mobileCaps(target,s);
    if(commandText==='/compact'&&!caps.canCompact){if(active(target))toast('当前会话不支持压缩上下文',true);return {ok:false};}
    if(commandText.startsWith('/goal')&&!caps.canGoalCmd){if(active(target))toast('当前会话不支持目标操作',true);return {ok:false};}
    const existing=commandOps.get(key);
    if(existing?.state==='sending')return {ok:false};
    if(existing?.state==='unconfirmed'){
      if(active(target))toast('上次操作结果尚未确认，请先点「核对状态」，不会自动重发',true);
      return {ok:false};
    }
    const rid=uid();
    const kind=commandText==='/compact'?'compact':'goal';
    const body={id:target.id,request_id:rid,text:commandText,intent:'auto',attachments:[],references:[]};
    const op={key,id:target.id,kind,previousNotice:nativeNotices.get(key),command:commandText,request_id:rid,state:'sending',note:kind==='compact'?'正在请求压缩上下文…':'正在执行目标命令…',started:Date.now(),checking:false};
    commandOps.set(key,op);
    if(active(target)){paintComposer();refreshMobilePanel();}
    try{
      const result=await api('/api/codex/send',body);
      if(!result||result.ok===false||result.accepted===false)throw Object.assign(Error(result?.error||result?.text||'命令未执行'),{notSubmitted:result?.not_submitted!==false});
      const note=result.text||(kind==='compact'?'已开始压缩':'已执行');
      commandOps.delete(key);
      if(opts.fromComposer&&active(target)&&$('cvText').value===opts.rawInput){
        $('cvText').value='';saveDraft();autoGrow();updateSendButton();
      }
      if(kind==='compact'){
        markCompactRequested(key,op);
        if(typeof boostUntil==='number')boostUntil=Math.max(boostUntil,Date.now()+45000);
      }else{
        applyGoalCommandFeedback(key,commandText,note,caps);
      }
      if(active(target)&&result.intent==='command')toast(note);
      await refresh(target,true);
      if(active(target))schedulePoll();
      return {ok:true,result};
    }catch(e){
      let receipt=null;
      try{receipt=await api('/api/codex/receipt?id='+encodeURIComponent(target.id)+'&request_id='+encodeURIComponent(rid));}catch{}
      if(receipt?.state==='accepted'){
        const note=receipt.result?.text||(kind==='compact'?'已开始压缩':'已执行');
        commandOps.delete(key);
        if(opts.fromComposer&&active(target)&&$('cvText').value===opts.rawInput){
          $('cvText').value='';saveDraft();autoGrow();updateSendButton();
        }
        if(kind==='compact'){
          markCompactRequested(key,op);
          if(typeof boostUntil==='number')boostUntil=Math.max(boostUntil,Date.now()+45000);
        }else{
          applyGoalCommandFeedback(key,commandText,note,caps);
        }
        if(active(target))toast(note);
        await refresh(target,true);
        if(active(target))schedulePoll();
        return {ok:true,result:receipt.result};
      }
      if(e?.notSubmitted||['unknown','rejected'].includes(receipt?.state)){
        commandOps.delete(key);
        if(active(target))toast('未执行：'+(e?.message||'命令被拒绝'),true);
        await refresh(target,true);
        return {ok:false};
      }
      op.state='unconfirmed';
      op.note=(kind==='compact'?'压缩结果未确认':'操作结果未确认')+'：'+(e?.message||'连接异常')+'。请核对状态，不会自动重发。';
      if(active(target))toast(op.note,true);
      return {ok:false,unconfirmed:true};
    }finally{
      if(active(target)){paintComposer();refreshMobilePanel();}
    }
  }
  async function confirmAndCompact(me,opts={}){
    if(!me||!isCodex(me))return false;
    const target={app:me.app,id:me.id},key=chatKey(target),s=states.get(key);
    if(!s?.available){if(active(target))toast(s?.reason||'Codex 控制连接不可用',true);return false;}
    const caps=mobileCaps(target,s);
    if(!caps.canCompact){if(active(target))toast('当前会话不支持压缩上下文',true);return false;}
    if(s.running||s.compacting){if(active(target))toast('请等当前轮次结束后再压缩',true);return false;}
    const existing=commandOps.get(key);
    if(existing?.state==='sending')return false;
    if(existing?.state==='unconfirmed'){if(active(target))toast('上次压缩结果尚未确认，请先点「核对状态」，不会自动重发',true);return false;}
    if(mobilePanelOpen())closeSheet('codexMobileSheet');
    const pct=runtimePercent();
    const promptText=(pct!==null?('当前上下文约 '+pct+'%。\n'):'')+'确认压缩当前对话上下文？\n较早的对话会整理成摘要，当前草稿、图片和引用不会被清空。';
    if(!(await askConfirm(promptText)))return false;
    if(!active(target))return false;
    const res=await sendCodexCommand(target,'/compact',opts);
    return !!res.ok;
  }
  async function sendGoalTask(me,objective){
    const clean=String(objective||'').trim();
    if(!me||!isCodex(me)||!clean||sending||window.workspaceUI?.composing)return false;
    if(['clear','pause','resume','status'].includes(clean.toLowerCase())){toast('请填写具体目标。要管理现有目标，请用上方按钮。',true);return false;}
    const target={app:me.app,id:me.id},key=chatKey(target),s=states.get(key),d=draft(target);
    if(!s?.available){toast(s?.reason||'Codex 控制连接不可用',true);return false;}
    if(s.running||s.compacting){toast('请等当前轮次结束后再设定目标',true);return false;}
    const caps=mobileCaps(target,s);
    if(!caps.showGoalManager){toast('当前模型或路由不支持独立 Goal 目标',true);return false;}
    if(commandOps.get(key)?.state==='unconfirmed'){toast('上次操作结果尚未确认，请先核对状态',true);return false;}
    const previous=pendingSends.get(key);
    if(previous?.state==='unconfirmed'&&!(await askConfirm('上一条消息的结果尚未确认，再次发送可能重复。仍要发送吗？')))return false;
    if(!active(target))return false;
    const rid=uid(),settings={...(d.settings||s.settings),mode:'default'},base=d.base||s.settings;
    const fullText='/goal '+clean;
    const ticket={text:fullText,started:Date.now(),state:'sending',note:'正在发送目标给 Codex…',request_id:rid,originalText:fullText,draftSettings:null};
    const body={id:target.id,request_id:rid,text:fullText,attachments:[],references:[],settings,expected_settings:base,intent:'auto',expected_turn:null};
    ticket.submission={text:fullText,attachments:[],settings,plan_id:null,references:[]};
    try{workspaceUI.capture(target,ticket,{transport:'codex',body,images:[],settings,base,originalText:fullText,plan:true,references:[]});}catch(e){toast(e.message,true);return false;}
    if(mobilePanelOpen())closeSheet('codexMobileSheet');
    pendingSends.set(key,ticket);persistPending();sending=true;paintComposer();showNote(ticket.note);renderMsgs(currentMessages);
    try{
      const result=await api('/api/codex/send',body);if(!result.accepted)throw Error(result.text||'Codex 尚未确认接收');
      ticket.commandOnly=result.intent==='command';
      ticket.state=result.delivery_state==='queued'?'queued':'delivered';ticket.note=result.text||'已交给 Codex';
      goalDrafts.delete(key);
      window.listTouched?.();
      if(active(target))showNote(ticket.note,'ok');
      return true;
    }catch(e){
      let receipt=null;try{receipt=await api('/api/codex/receipt?id='+encodeURIComponent(target.id)+'&request_id='+rid);}catch{}
      if(['accepted','queued','cancelled'].includes(receipt?.state)){
        ticket.state=receipt.state==='accepted'?'delivered':receipt.state;ticket.note=receipt.result?.text||'已交给 Codex';
        goalDrafts.delete(key);
        if(active(target))showNote(ticket.note,'ok');
      }else{
        ticket.state=e.notSubmitted||['unknown','rejected'].includes(receipt?.state)?'rejected':'unconfirmed';
        ticket.note=ticket.state==='rejected'?'未发送：'+e.message:'尚未确认送达；会继续按请求编号核对，不会自动重发。';
        if(active(target))showNote(ticket.note,ticket.state==='rejected'?'bad':'warn');
      }
      return false;
    }finally{
      persistPending();window.workspaceUI?.update(target,ticket);sending=false;updateSendButton();
      if(active(target)){paintComposer();await loadConv(true);await refresh(target,true);schedulePoll();}
    }
  }
  function renderMobilePanel(forceRebuild=false){
    const me=current(),s=me?states.get(chatKey(me)):null;
    if(!me||!isCodex(me)||!s?.available)return;
    const body=mobileSheet.querySelector('.sh-body');
    if(!forceRebuild&&document.activeElement?.id==='codexGoalInput'&&mobileSheet.contains(document.activeElement))return;
    const key=chatKey(me),caps=mobileCaps(me,s),settings=caps.selected,busy=!!(s.running||s.compacting||sending);
    const op=commandOps.get(key),notice=compactNotices.get(key),pct=runtimePercent();
    body.replaceChildren();
    if(caps.canPlan||caps.mergeGoalPersistent||caps.canManaged){
      const sec=el('div','cmp-sec');
      const head=el('div','cmp-head');head.append(el('span','','下条消息设置'));
      if(s.running)head.append(el('span','',s.managed?'本轮后台执行中':'本轮运行中'));
      sec.append(head);
      if(caps.canPlan){
        const on=settings?.mode==='plan';
        const row=el('button','cmp-row');row.type='button';row.dataset.action='plan';row.setAttribute('role','switch');row.setAttribute('aria-checked',String(on));
        row.disabled=busy&&!on;
        const txt=el('span','cmp-row-text');txt.append(el('strong','','计划模式'),el('small','',on?'已开启，点按取消':'先出方案，确认后执行'));
        row.append(txt,el('span','cmp-check'));
        row.onclick=()=>{
          if(on){chooseSettings(me,{mode:'default'});closeSheet('codexMobileSheet');toast('已取消计划模式');}
          else{
            const change={mode:'plan',managed:false};
            if(settings?.effort==='persistent')change.effort=validDefaultEffort(caps.model);
            chooseSettings(me,change);closeSheet('codexMobileSheet');toast('下条消息使用计划模式');
          }
        };
        sec.append(row);
      }
      if(caps.mergeGoalPersistent){
        const on=settings?.effort==='persistent';
        const row=el('button','cmp-row');row.type='button';row.dataset.action='persistent';row.setAttribute('role','switch');row.setAttribute('aria-checked',String(on));
        row.disabled=busy&&!on;
        const txt=el('span','cmp-row-text');txt.append(el('strong','','持续模式 Persistent'),el('small','',on?'已开启 · 再次点击退回模型默认档':'持续推进目标，可能增加用量'));
        row.append(el('span','cmp-badge','∞'),txt,el('span','cmp-check'));
        row.onclick=()=>{
          if(on){chooseSettings(me,{effort:validDefaultEffort(caps.model),mode:'default'});closeSheet('codexMobileSheet');toast('已退出持续模式');}
          else{chooseSettings(me,{effort:'persistent',mode:'default',managed:false});closeSheet('codexMobileSheet');toast('下条消息使用持续模式');}
        };
        sec.append(row);
      }
      if(caps.canManaged){
        const on=!!settings?.managed&&settings?.mode!=='plan';
        const row=el('button','cmp-row');row.type='button';row.dataset.action='managed';row.setAttribute('role','switch');row.setAttribute('aria-checked',String(on));
        row.disabled=busy&&!on;
        const txt=el('span','cmp-row-text');txt.append(el('strong','','后台执行'),el('small','',on?'已开启 · 下一轮由遥应后台托管，再次点击取消':'由遥应运行下一轮，可直接中断'));
        row.append(txt,el('span','cmp-check'));
        row.onclick=()=>{
          if(on){chooseSettings(me,{managed:false});closeSheet('codexMobileSheet');toast('已取消后台执行');}
          else{
            const change={managed:true,mode:'default'};
            if(settings?.effort==='persistent')change.effort=validDefaultEffort(caps.model);
            chooseSettings(me,change);closeSheet('codexMobileSheet');toast('下条消息使用后台执行');
          }
        };
        sec.append(row);
      }
      body.append(sec);
    }
    if(caps.showGoalManager){
      const sec=el('div','cmp-sec');sec.dataset.section='goal';
      sec.append(el('div','cmp-head','长任务目标'));
      const card=el('div','cmp-goal-card');
      const goal=caps.effectiveGoal,cmdBusy=op?.state==='sending'||op?.state==='unconfirmed';
      const stateRow=el('div','cmp-goal-state');
      if(goal&&goal.objective){
        const tag=el('span','cmp-goal-tag'+(goal.status?' is-'+goal.status:''),goalStatusLabel(goal.status));
        stateRow.append(tag,el('span','',caps.goalKnown?'电脑回传状态':'最近查询结果'));
        card.append(stateRow,el('div','cmp-goal-obj',goal.objective));
      }else if(caps.goalKnown){
        stateRow.append(el('span','','当前没有目标'));card.append(stateRow);
      }else if(caps.queried?.text){
        stateRow.append(el('span','',caps.queried.text));card.append(stateRow);
      }else{
        stateRow.append(el('span','','目标状态未知，可按需查看'));card.append(stateRow);
      }
      const actions=el('div','cmp-goal-actions');
      const addAction=(label,cmd,actName)=>{
        const b=el('button','',label);b.type='button';b.dataset.action=actName;
        b.disabled=busy||cmdBusy;
        b.onclick=()=>sendCodexCommand(me,cmd);
        actions.append(b);
      };
      addAction('查看目标','/goal status','goal-status');
      if(goal&&goal.objective&&!s.running&&!s.compacting){
        if(goal.status!=='paused'&&goal.status!=='complete')addAction('暂停目标','/goal pause','goal-pause');
        if(goal.status==='paused'||!goal.status)addAction('恢复目标','/goal resume','goal-resume');
        addAction('清除目标','/goal clear','goal-clear');
      }
      card.append(actions);
      const form=el('div','cmp-goal-form');
      const input=el('input');input.type='text';input.id='codexGoalInput';input.placeholder='输入目标任务（/goal）…';input.setAttribute('aria-label','输入长任务目标');
      input.value=goalDrafts.get(key)??goal?.objective??'';
      input.disabled=busy;
      const submit=el('button','big',goal?.objective?'更新目标':'开始目标');submit.type='button';submit.id='codexGoalSubmit';
      submit.disabled=busy||!input.value.trim();
      input.oninput=()=>{goalDrafts.set(key,input.value);submit.disabled=busy||!input.value.trim();};
      input.onkeydown=e=>{if(e.key==='Enter'&&!e.isComposing&&!submit.disabled){e.preventDefault();submit.click();}};
      submit.onclick=()=>sendGoalTask(me,input.value);
      form.append(input,submit);
      card.append(form);
      if(s.running||s.compacting)card.append(el('p','settings-notice','本轮进行中，空闲后可管理或设定目标。'));
      sec.append(card);
      body.append(sec);
    }
    if(caps.canCompact){
      const sec=el('div','cmp-sec');sec.dataset.section='compact';
      sec.append(el('div','cmp-head','上下文压缩'));
      const compacting=isCompactingNow(me,s),unconfirmed=op?.kind==='compact'&&op.state==='unconfirmed';
      const card=el('div','cmp-compact-card');
      card.append(makeMiniRing(pct,compacting));
      const info=el('div','cmp-compact-info');
      info.append(el('strong','',pct!==null?('上下文已用约 '+pct+'%'):'上下文用量暂不可用'));
      let subText='保留当前草稿和附件',subCls='';
      if(compacting){subText=op?.state==='sending'?'正在发送压缩请求…':'正在压缩上下文…';}
      else if(unconfirmed){subText='压缩结果未确认，请先核对状态（不会自动重发）';subCls='is-warn';}
      else if(notice&&!notice.dismissed){subText=notice.text;subCls=notice.failed?'is-warn':'is-ok';}
      else if(s.running){subText='请等当前轮次结束后再压缩';}
      info.append(el('small',subCls,subText));
      card.append(info);
      if(unconfirmed){
        const check=el('button','cmp-compact-btn','核对状态');check.type='button';check.dataset.action='compact-verify';
        check.disabled=!!op?.checking;check.onclick=()=>verifyCommandReceipt(me);
        card.append(check);
      }else{
        const btn=el('button','cmp-compact-btn',compacting?'压缩中…':'压缩');btn.type='button';btn.dataset.action='compact';
        btn.disabled=busy||op?.state==='sending'||op?.state==='unconfirmed';
        btn.onclick=()=>confirmAndCompact(me);
        card.append(btn);
      }
      sec.append(card);
      body.append(sec);
    }
    if(mobilePanelOpen()&&typeof fitOverlays==='function')fitOverlays();
  }
  function handleMobileSlashPick(me,item,input,start,end){
    if(isDesktop()||!isCodex(me)||!item)return false;
    const name=String(item.name||'').trim().replace(/^\/+/,'').toLowerCase();
    if(!['compact','plan','persistent','goal'].includes(name))return false;
    const s=states.get(chatKey(me));
    if(!s?.available){toast(s?.reason||'Codex 控制连接不可用',true);return true;}
    const caps=mobileCaps(me,s);
    const removeToken=()=>{
      input.setRangeText('',start,end,'end');
      input.dispatchEvent(new Event('input',{bubbles:true}));
      saveDraft();autoGrow();updateSendButton();
    };
    if(name==='compact'){
      if(!caps.canCompact){toast('当前会话不支持压缩上下文',true);return true;}
      removeToken();
      confirmAndCompact(me);
      return true;
    }
    if(name==='plan'){
      if(!caps.canPlan){toast('当前会话不支持计划模式',true);return true;}
      if(s.running||s.compacting){toast('请等本轮结束再切换模式',true);return true;}
      const change={mode:'plan',managed:false};
      if(caps.selected?.effort==='persistent')change.effort=validDefaultEffort(caps.model);
      chooseSettings(me,change);
      removeToken();input.focus();
      toast('已选计划模式，输入要规划的任务');
      return true;
    }
    if(name==='persistent'||(name==='goal'&&caps.mergeGoalPersistent)){
      if(!caps.canPersistentCmd){toast('当前会话不支持 Persistent',true);return true;}
      if(!caps.modelSupportsPersistent){toast('当前模型不支持 Persistent，请先选择支持此模式的模型。',true);return true;}
      if(s.running||s.compacting){toast('请等本轮结束再切换模式',true);return true;}
      chooseSettings(me,{mode:'default',effort:'persistent',managed:false});
      removeToken();input.focus();
      toast('已选 Persistent，输入要持续推进的任务');
      return true;
    }
    if(name==='goal'){
      if(!caps.canGoalCmd){toast('当前会话不支持 /goal',true);return true;}
      return false;
    }
    return false;
  }
  function openModes(){
    const me=current(),s=states.get(chatKey(me));
    if(!isDesktop()){
      if(!me||!isCodex(me)||!s?.available)return;
      const caps=mobileCaps(me,s);
      if(!caps.hasMenu)return;
      renderMobilePanel(true);
      openSheet('codexMobileSheet',$('modeChoice'));
      return;
    }
    if(!s?.available||!Agents.settingsNow(me.app,s).includes('mode'))return;
    const selected=draft(me).settings||s.settings,box=$('modeRows');
    const model=modelList().find(m=>m.id===selected.model);
    const rows=[['default','按当前模型和权限完成任务。'],['plan','先分析和制定计划，确认后再开始执行。']];
    if(s.route==='apptools'){
      if(model?.efforts?.includes('persistent'))rows.push(['persistent','Persistent · 持续推进长任务，可能增加用量。']);
      rows.push(['managed','由遥应在后台运行下一轮，可直接中断。请保持遥应运行。']);
    }
    box.replaceChildren();
    for(const [value,description] of rows){
      const b=el('button','option-card');
      b.setAttribute('role','radio');
      b.setAttribute('aria-checked',String(modeKey(selected)===value));
      b.append(el('span','choice-dot'));
      const text=el('span','',modeNames[value]);text.append(el('small','',description));b.append(text);
      b.onclick=()=>{
        const change={mode:value==='plan'?'plan':'default'};
        if(s.route==='apptools')change.managed=value==='managed';
        if(value==='persistent')change.effort='persistent';
        else if(selected.effort==='persistent')change.effort=validDefaultEffort(model);
        chooseSettings(me,change);closeSheet('modeSheet');toast('下条消息使用'+modeNames[value]);
      };
      box.append(b);
    }
    openSheet('modeSheet');
  }

  function hasChanges(me){const d=draft(me),s=states.get(chatKey(me));return d.images.length>0||!!d.settings||!!window.referencesUI?.count();}
  function settleReceipt(me,ticket,result){
    ticket.state='delivered';ticket.note='已确认送达';persistPending();workspaceUI?.update(me,ticket);
    if(active(me)){if(ticket.state==='queued'||window.consoleInput?.desktop())hideNote();else showNote(ticket.note,'ok');}
  }
  function openPlanBranch(me,id){
    if(!id||!active(me))return;
    window.sidebarUI?.load?.(true);
    openConv({app:me.app,id,title:me.title||'计划执行分支',folder:me.folder||'',cwd:me.cwd||'',
      kind:'fork',parent:me.id,parent_title:me.title||'',updated:Date.now()});
  }
  async function retryPlan(me,planId,branch=false){
    if(!me||!isCodex(me)||!active(me)||!planId||sending)return false;
    // The outbox has just fetched fresh state. A branch dialog can stay open indefinitely.
    if(branch)await refresh(me,true);
    if(!active(me)||sending)return false;
    const state=states.get(chatKey(me));
    if(!state?.available||state.running||!state.plan?.ready||state.plan.id!==planId){
      toast(state?.reason||'原计划已变更、正在执行或已经提交，请核对最新对话。',true);
      return false;
    }
    return send(planId,'auto',null,branch);
  }
  async function send(planId=null,intent='auto',action=null,branch=false){
    const me=current();if(!me||sending||window.workspaceUI?.composing)return;const d=draft(me);
    const s=states.get(chatKey(me));
    const originalText=$('cvText').value,text=planId?'请执行这份计划。':originalText.trim();
    if(!planId&&!isDesktop()&&isCodex(me)){
      const parsed=parseCodexSlash(text);
      if(parsed){
        if(!s?.available){showNote(s?.reason||'Codex 控制连接不可用','bad');return;}
        const caps=mobileCaps(me,s);
        if(parsed.name==='compact'){
          if(parsed.arg){toast('Codex 的 /compact 不接受参数，请单独发送。',true);return;}
          if(!caps.canCompact){toast('当前会话不支持 /compact',true);return;}
          await confirmAndCompact(me,{fromComposer:true,rawInput:originalText});
          return;
        }
        if(parsed.name==='goal'){
          const sub=parsed.arg.toLowerCase();
          if(['status','pause','resume','clear'].includes(sub)||(!parsed.arg&&!caps.mergeGoalPersistent)){
            if(!caps.canGoalCmd){toast('当前会话不支持 /goal',true);return;}
            await sendCodexCommand(me,'/goal '+(sub||'status'),{fromComposer:true,rawInput:originalText});
            return;
          }
        }
        if(!parsed.arg&&selectSlashMode(me,parsed.cmd))return;
        if(parsed.arg){
          if(parsed.name==='plan'&&!caps.canPlan){toast('当前会话不支持 /plan',true);return;}
          if(parsed.name==='persistent'&&!caps.canPersistentCmd){toast('当前会话不支持 /persistent',true);return;}
          if(parsed.name==='persistent'&&!caps.modelSupportsPersistent){toast('当前模型不支持 Persistent，请先选择支持此模式的模型。',true);return;}
          if(parsed.name==='goal'&&!caps.canGoalCmd){toast('当前会话不支持 /goal',true);return;}
          if(s.running||s.compacting){toast('请等当前轮次结束后再执行命令。',true);return;}
        }
      }
    }
    if(intent==='auto'&&s?.running&&!planId)intent=s.managed?'steer':'queue';if(!s?.available){showNote(s?.reason||'Codex 控制连接不可用','bad');return;}
    if(s.running&&intent!=='queue'&&d.settings){showNote('新模型设置需要排队；草稿已保留','warn');return;}
    if(!planId&&d.images.some(v=>v.status!=='ready')){showNote('请先完成图片上传','warn');return;}
    if(!planId&&filesGoingUp(me)){showNote('文件还在传到电脑，传完再发；没传上的点「重试」或去掉','warn');return;}
    if(!text&&!d.images.length&&!(!planId&&fileRefs(me)))return;saveDraft();
    if(!planId && selectSlashMode(me,text))return;
    const previous=pendingSends.get(chatKey(me));
    if(planId&&previous?.state==='unconfirmed'){
      toast('上一条消息仍待核对，暂不重复提交计划。',true);return false;
    }
    if(previous?.state==='unconfirmed' && !(await askConfirm('上一条消息的结果尚未确认，再次发送可能重复。仍要发送吗？')))return;
    if(!active(me)||sending)return false;
    const rid=uid(),settings={...(d.settings||s.settings)},base=d.base||s.settings;
    if(planId)settings.mode='default';
    else if(!isDesktop()&&isCodex(me)){
      const parsed=parseCodexSlash(text);
      if(parsed?.arg){
        const caps=mobileCaps(me,s);
        if(parsed.name==='plan'){
          settings.mode='plan';settings.managed=false;
          if(settings.effort==='persistent')settings.effort=validDefaultEffort(caps.model);
        }else if(parsed.name==='persistent'||(parsed.name==='goal'&&caps.mergeGoalPersistent)){
          settings.mode='default';settings.effort='persistent';settings.managed=false;
        }else if(parsed.name==='goal'){
          settings.mode='default';
        }
      }
    }
    let offerBranch=false,branchId=null;
    const imageIds=planId?[]:d.images.map(v=>v.meta.id),ticket={text:text||(d.images.length?d.images.length+' 张图片':'附带的文件'),started:Date.now(),state:'sending',note:'正在发送给 Codex…',request_id:rid,originalText:planId?'':originalText,draftSettings:!planId&&d.settings?{...d.settings}:null};
    const sentImages=planId?[]:d.images.map(v=>({localId:v.localId,name:v.name,size:v.size,meta:v.meta,...(v.pc?{pc:v.pc}:{})}));
    const body={id:me.id,request_id:rid,text,attachments:imageIds,settings,expected_settings:base,intent:intent==="send"?"auto":intent,...(action?{desktop_intent:action.mode}:{}),expected_turn:action?action.turn:(s.running?s.active_turn_id:null)};if(planId){
      body.plan_id=planId;
      if(branch)body.plan_branch=true;
    }
    const references=planId?[]:window.referencesUI?.snapshot(me)||[];if(references.length)body.references=references;
    ticket.submission={text,attachments:imageIds,settings,plan_id:planId,references};
    let captured, version;
    try{captured=workspaceUI.capture(me,ticket,{transport:'codex',body,images:sentImages,settings,base,originalText:planId?'':originalText,plan:!!planId,references});}catch(e){toast(e.message,true);return;}
    version=workspaceUI.version;
    if(!planId){d.images=[];d.settings=null;d.base=null;}
    save(me);pendingSends.set(chatKey(me),ticket);persistPending();sending=true;paintComposer();if(intent!=='queue')showNote(ticket.note);else hideNote();renderMsgs(currentMessages);
    try{
      const result=await api('/api/codex/send',body);if(!result.accepted)throw Error(result.text||'Codex 尚未确认接收');
      branchId=result.branch_id;
      ticket.commandOnly=!!branchId||result.intent==='command';
      ticket.state=result.delivery_state==='queued'?'queued':'delivered';ticket.note=result.text||'已交给 Codex';
      window.listTouched?.();
      // Preserve the live composer. The accepted send is independent of its new draft.
      if(active(me)){if(ticket.state==='queued'||window.consoleInput?.desktop())hideNote();else showNote(ticket.note,'ok');}
    }catch(e){
      let receipt=null;try{receipt=await api('/api/codex/receipt?id='+encodeURIComponent(me.id)+'&request_id='+rid);}catch(ignore){}
      if(['accepted','queued','cancelled'].includes(receipt?.state)){
        branchId=receipt.result?.branch_id;
        ticket.commandOnly=!!branchId;
        ticket.state=receipt.state==='accepted'?'delivered':receipt.state;ticket.note=receipt.result?.text||'已交给 Codex';if(active(me)){if(ticket.state==='queued'||window.consoleInput?.desktop())hideNote();else showNote(ticket.note,'ok');}
      }else{
        ticket.state=e.notSubmitted||receipt?.state==='rejected'||(!planId&&receipt?.state==='unknown')?'rejected':'unconfirmed';
        offerBranch=!!planId&&!branch&&e.code==='plan_needs_branch'&&ticket.state==='rejected';
        ticket.note=ticket.state==='rejected'?(planId?'':'未发送：')+e.message:'尚未确认送达，会继续按请求编号核对，不会自动重发。';
        if(active(me)){
          if(planId&&isDesktop())hideNote();
          else showNote(ticket.note,ticket.state==='rejected'?'bad':'warn');
        }
      }
      if(action && e.notSubmitted && ticket.state==="rejected") await window.consoleInput.restoreRejected(me,captured,version);
    }finally{persistPending();window.workspaceUI?.update(me,ticket);sending=false;updateSendButton();if(active(me)){paintComposer();await loadConv(true);await refresh(me,true);schedulePoll();}}
    if(!active(me))return false;
    if(branchId){openPlanBranch(me,branchId);return true;}
    if(offerBranch&&await askConfirm('原 Codex 客户端还持有这份计划，无法切换执行模式。要在同一工作目录新建分叉并执行吗？分叉会保留对话上下文，原对话和草稿保持不变。')){
      return retryPlan(me,planId,true);
    }
    return ticket.state==='delivered';
  }
  const normalize = text => String(text||'').replace(/\s/g,'');
  function observations(){return states.get(chatKey(current()))||{};}
  function renderImages(node,images){
    // A text-only outbox entry can still have images: [] after reconciliation.
    if (!images?.length) return;
    const box=el('div','sent-images');for(const meta of images){const b=el('button');b.setAttribute('aria-label','查看 '+meta.name);const img=el('img');img.src=meta.thumbnail;img.alt=meta.name;img.loading='lazy';b.append(img);b.onclick=()=>previewImage(meta);box.append(b);}node.append(box);}
  const questionExpanded=new Map();
  function renderCard(node,custom){
    node.innerHTML='';node.className='codex-card';
    if(custom.type==='images'){node.className='image-history';renderImages(node,custom.post.images);node.append(el('div','hint',custom.post.status==='accepted'?'已发送图片':'图片发送结果待确认'));return;}
    if(custom.type==='answer'){
      const card=custom.card,key=chatKey(cur)+':'+card.id;const detail=el('details','question-history');detail.open=questionExpanded.get(key)||false;const questionTitle=card.questions[0]?.question||'问题';detail.append(el('summary','',(card.status==='answered'?'已答 · ':'待回答 · ')+questionTitle.slice(0,32)+(questionTitle.length>32?'…':'')));detail.addEventListener('toggle',()=>questionExpanded.set(key,detail.open));node.append(detail);node=detail;
      for(const q of card.questions){const a=card.answers?.[q.id];node.append(el('p','',q.question||''),el('b','',q.isSecret?'（已填写）':(Array.isArray(a)?a:a?.answers||[]).join('、')));}
      if(card.desktop_dismiss){const d=card.desktop_dismiss,reasons={unsubmitted_draft:'存在未提交修改',answer_not_rendered:'桌面答案尚未同步',editing:'正在编辑',window_not_visible:'窗口不可见',window_not_foreground:'目标窗口不在前台',no_matching_window:'目标对话当前不可见',disabled:'自动收起未启用',version_unverified:'桌面版本尚未验证',answer_superseded:'已有更新的答案',title_not_unique:'对话标题不唯一',unsupported_question:'此类问题不自动收起',draft_unreadable:'无法确认草稿状态',service_restarted:'服务已重启，未重复操作'};const text={pending:'桌面卡片：正在核对',closed:'桌面卡片已收起',not_present:'桌面卡片已不存在',unconfirmed:'桌面收起结果待核对'}[d.status]||'桌面卡片保留：'+(reasons[d.reason]||'未满足自动收起条件');node.append(el('div','card-note',text));}
      if(card.editable){const edit=el('button','','修改答案');edit.onclick=()=>{const me=current();if(!me)return;sentCards.delete(card.id);ask={me,card,sel:askLoad(me,card),page:0,busy:null,error:'',editing:true};for(const q of card.questions){const vals=card.answers?.[q.id]||[];ask.sel[q.id]={labels:vals,other:!vals.every(v=>(q.options||[]).some(o=>o.label===v)),text:vals.join('、')};}openAsk();};node.append(edit);}return;
    }
    if(custom.type==='plan'){
      if(custom.plan.branch_id){
        const me=current(),button=el('button','','查看执行分支');
        button.onclick=()=>openPlanBranch(me,custom.plan.branch_id);
        node.append(el('div','card-title','已在分叉中提交计划'),button);
      }
      if(!custom.plan.ready){
        const plan=custom.plan,key=chatKey(cur)+':plan:'+plan.id,detail=el('details','plan-history');detail.open=questionExpanded.get(key)||false;
        detail.append(el('summary','','历史计划'));const text=el('div','reply-text');text.innerHTML=md(plan.text,true);detail.append(text);detail.addEventListener('toggle',()=>questionExpanded.set(key,detail.open));node.className='historical-plan';node.append(detail);return;
      }
      const p=custom.plan;const title=el('div','card-title','计划');title.append(el('span','card-state',p.ready?'待确认':'历史计划'));node.append(title);
      const preview=el('div','plan-preview');preview.innerHTML=md(p.text);node.append(preview);const read=el('button','plan-read','展开完整计划');read.onclick=()=>{preview.classList.toggle('expanded');read.textContent=preview.classList.contains('expanded')?'收起计划':'展开完整计划';};node.append(read);
      if(!isDesktop())requestAnimationFrame(()=>{if(preview.isConnected&&!preview.classList.contains('expanded'))read.hidden=preview.scrollHeight<=preview.clientHeight+2;});
      const actions=el('div','card-actions'),run=el('button','big','执行计划'),edit=el('button','','继续修改');run.disabled=!p.ready||sending;edit.disabled=!p.ready||sending;
      run.onclick=()=>send(p.id);edit.onclick=()=>{const me=current();if(!me)return;if(Agents.settingsNow(me.app,states.get(chatKey(me))).includes('mode')){
        const currentSettings=draft(me).settings||states.get(chatKey(me))?.settings;
        const levels=modelList().find(m=>m.id===currentSettings?.model);
        chooseSettings(me,{mode:'plan',managed:false,...(currentSettings?.effort==='persistent'?{effort:validDefaultEffort(levels)}:{})});
      }$('cvText').focus();$('cvText').placeholder='写下需要调整的地方…';};actions.append(run,edit);node.append(actions);
      if(!p.ready)node.append(el('div','card-note','这份计划已进入后续对话，或当前任务尚未结束。'));return;
    }
  }
  // Codex asking (request_user_input) shows like Claude's (claude-ui.js; the user's pick, 10-11): a one-line strip above
  // the message box, and a sheet with one question at a time, each choice with its description. It used to be a form in
  // the conversation (10-12). Choices only update drafts; all answers require an explicit submit.
  // Picks are kept per question (lbr_question_…), secrets excepted.
  const askCss=el('style');askCss.textContent=[
    '#codexAskSheet .sh-body{gap:10px}.ask-head{font-size:13px;color:var(--muted);font-weight:500;margin-bottom:-4px}.ask-other{font:inherit;font-size:16px;width:100%;min-height:96px;padding:10px 12px;border:1px solid var(--line);border-radius:14px;resize:vertical;flex:none}.ask-review{display:flex;flex-direction:column;gap:8px}.ask-review button{display:block;width:100%;min-height:56px;margin:0;padding:12px 14px;border:1px solid var(--line);border-radius:14px;background:#fff;text-align:left;font-weight:400}.ask-review small{display:block;font-size:13px;color:var(--muted);margin-bottom:4px;line-height:1.5}.ask-review b{display:block;font-size:15px;font-weight:600;line-height:1.5;white-space:pre-wrap}',
    'html[data-console="1"] #convView #cvOpts:has(> .codex-approval-host){width:min(calc(100% - 24px),740px);max-height:none;padding:0;margin-inline:auto}',
    '.codex-approval-host{width:100%;box-sizing:border-box}',
    'html[data-console="1"] .codex-approval-host .codex-approval-card,.codex-approval-card{width:100%;box-sizing:border-box;border:1px solid var(--mono-bd2,var(--line,#e1e4ea));border-radius:var(--tp-r-md,12px) var(--tp-r-md,12px) 0 0;background:var(--mono-sf,var(--card,#fff));color:var(--mono-tx,var(--text,#1d2330));padding:10px 12px;font-size:13px;line-height:1.5;max-height:46vh;overflow:auto}',
    '.codex-approval-head{display:flex;align-items:center;gap:6px;flex-wrap:wrap;margin-bottom:8px}',
    '.codex-approval-head svg{width:16px;height:16px;flex:none}',
    '.codex-approval-head .pc-title{font-size:13.5px;font-weight:600;min-width:0;overflow-wrap:anywhere}',
    '.codex-approval-badge{display:inline-flex;align-items:center;padding:1px 8px;border-radius:999px;font-size:11.5px;font-weight:600;line-height:1.5;white-space:nowrap;background:var(--mono-act,var(--bg,#f4f5f7));color:var(--mono-tx2,var(--muted,#6b7280))}',
    '.codex-approval-badge.is-pending{background:color-mix(in srgb,var(--mono-wait,var(--amber,#d97706)) 14%,transparent);color:var(--mono-wait,var(--amber,#b45309))}',
    '.codex-approval-badge.is-vendor{background:color-mix(in srgb,var(--mono-tx2,var(--muted,#6b7280)) 14%,transparent);color:var(--mono-tx2,var(--muted,#6b7280))}',
    '.codex-approval-badge.is-submitted{background:color-mix(in srgb,var(--mono-add,var(--green,#16a34a)) 14%,transparent);color:var(--mono-add,var(--green,#15803d))}',
    '.codex-approval-badge.is-expired,.codex-approval-badge.is-unconfirmed{background:color-mix(in srgb,var(--mono-del,var(--red,#dc2626)) 14%,transparent);color:var(--mono-del,var(--red,#dc2626))}',
    '.codex-approval-head-right{margin-left:auto;display:inline-flex;align-items:center;gap:4px;flex:none}',
    'html[data-console="1"] .codex-approval-host button{cursor:pointer;font-family:inherit;min-height:32px;padding:5px 12px;border-radius:var(--tp-r-xs,8px);font-size:13px;font-weight:500;line-height:1.35;border:1px solid var(--mono-bd2,var(--line,#dcdde0));background:var(--mono-in,var(--card,#fff));color:var(--mono-tx,var(--text,#202124));box-shadow:none}',
    'html[data-console="1"] .codex-approval-host button:disabled{opacity:.5;cursor:not-allowed}',
    'html[data-console="1"] .codex-approval-host button:enabled:hover{background:var(--mono-hov,#f0f1f2)}',
    'html[data-console="1"] .codex-approval-host .codex-approval-collapse,html[data-console="1"] .codex-approval-host .pc-count,html[data-console="1"] .codex-approval-host .codex-approval-expand{min-height:26px;padding:2px 8px;font-size:12px;border:0;background:transparent;color:var(--mono-tx2,var(--muted,#6b7280))}',
    'html[data-console="1"] .codex-approval-host .pc-collapsed{display:flex;align-items:center;justify-content:space-between;width:100%;min-height:34px;height:auto;padding:6px 12px;border:1px solid var(--mono-bd2,var(--line,#dcdde0));border-radius:var(--tp-r-md,10px) var(--tp-r-md,10px) 0 0;background:var(--mono-sf,var(--card,#fff));color:var(--mono-tx,var(--text,#202124));text-align:left}',
    '.codex-approval-details{display:flex;flex-direction:column;gap:6px;margin:0 0 8px}',
    '.codex-approval-row{display:flex;align-items:baseline;gap:8px;min-width:0;font-size:12.5px;line-height:1.5}',
    '.codex-approval-block{display:flex;flex-direction:column;gap:4px;min-width:0}',
    '.codex-approval-label{flex:none;font-size:12px;font-weight:600;color:var(--mono-tx2,var(--muted,#6b7280))}',
    '.codex-approval-value{min-width:0;color:var(--mono-tx,var(--text,#1d2330));white-space:pre-wrap;overflow-wrap:anywhere}',
    '.codex-approval-path{min-width:0;padding:1px 6px;border-radius:6px;background:var(--mono-code,var(--bg,#f4f5f7));color:var(--mono-tx,var(--text,#1d2330));font:12px/1.5 var(--mono-monospace,ui-monospace,Consolas,monospace);overflow-wrap:anywhere;word-break:break-word}',
    '.codex-approval-code{margin:0;padding:8px 10px;border-radius:8px;border:1px solid var(--mono-bd,var(--line,#e1e4ea));background:var(--mono-code,var(--bg,#f4f5f7));color:var(--mono-tx,var(--text,#1d2330));font:12.5px/1.55 var(--mono-monospace,ui-monospace,Consolas,monospace);white-space:pre-wrap;overflow-wrap:anywhere;word-break:break-word;max-height:9.5em;overflow:auto}',
    '.codex-approval-code.is-expanded{max-height:none}',
    '.codex-approval-files{list-style:none;margin:0;padding:6px 8px;border-radius:8px;border:1px solid var(--mono-bd,var(--line,#e1e4ea));background:var(--mono-code,var(--bg,#f4f5f7));display:flex;flex-direction:column;gap:3px;max-height:10em;overflow:auto}',
    '.codex-approval-files.is-expanded{max-height:none}',
    '.codex-approval-files li{min-width:0;font:12px/1.45 var(--mono-monospace,ui-monospace,Consolas,monospace);color:var(--mono-tx,var(--text,#1d2330));overflow-wrap:anywhere}',
    '.codex-approval-note{font-size:12.5px;line-height:1.5;color:var(--mono-tx2,var(--muted,#6b7280));margin:6px 0;white-space:pre-wrap;overflow-wrap:anywhere}',
    '.codex-approval-note.is-error{color:var(--mono-del,var(--red,#dc2626))}',
    '.codex-approval-note.is-ok{color:var(--mono-add,var(--green,#16a34a))}',
    '.codex-approval-actions{display:flex;align-items:center;gap:8px;flex-wrap:wrap;margin-top:8px}',
    'html[data-console="1"] .codex-approval-host .codex-approval-btn.is-deny:enabled:hover{border-color:var(--mono-del,var(--red,#dc2626));color:var(--mono-del,var(--red,#dc2626))}',
    'html[data-console="1"] .codex-approval-host .codex-approval-btn.is-allow:enabled:hover{border-color:var(--mono-acc,var(--blue,#2563eb));color:var(--mono-acc,var(--blue,#2563eb))}',
    '.codex-approval-foot{margin-top:6px;font-size:12px;color:var(--mono-tx3,var(--muted,#6b7280))}',
    '#codexAskSheet .codex-approval-details{margin-bottom:4px}',
    '#codexAskSheet .codex-approval-expand{align-self:flex-start;min-height:32px;padding:4px 8px;border:0;background:transparent;color:var(--blue);font-size:13px;font-weight:500}'
  ].join('');document.head.append(askCss);
  const askSheet=el('div','sheet');askSheet.id='codexAskSheet';askSheet.setAttribute('aria-label','Codex 在等你选');
  askSheet.innerHTML='<div class="box"><div class="sh-head"><b>Codex 在等你选</b><span class="ask-progress"></span><button class="icon-btn" aria-label="关闭">'+icon('close')+'</button></div><div class="sh-body"></div></div>';
  document.body.append(askSheet);askSheet.querySelector('.sh-head button').onclick=()=>closeSheet(askSheet.id);askSheet.onclick=e=>{if(e.target===askSheet)closeSheet(askSheet.id);};
  let ask=null;const sentCards=new Map(),askOpen=()=>overlays.some(o=>o.id===askSheet.id); // sentCards: answered here, still listed by Codex -> its conversation
  const approvalStates=new Map(),completedApprovals=new Set(),expiredApprovals=new Set();
  let desktopApprovalActiveId=null;
  const APPROVAL_DETAIL_LINES=6,APPROVAL_FILES_PREVIEW=6;
  function rememberApprovalKey(set,key){
    set.add(key);
    if(set.size>120)set.delete(set.values().next().value);
  }
  function isPendingApprovalRow(row){
    if(!row||typeof row!=='object'||!row.id)return false;
    if(row.kind!=='approval')return false;
    if(row.answers&&typeof row.answers==='object'&&Object.keys(row.answers).length)return false;
    return !row.status||row.status==='pending';
  }
  function approvalChoicesOf(row){
    const rawChoices=Array.isArray(row.choices)&&row.choices.length
      ?row.choices
      :(Array.isArray(row.questions?.[0]?.options)?row.questions[0].options:[]);
    const allowLabels=new Set(['允许一次','accept','allow']);
    const denyLabels=new Set(['拒绝','decline','deny']);
    let allow=null,deny=null;
    for(const opt of rawChoices){
      if(!opt||typeof opt!=='object')continue;
      const label=String(opt.label||'').trim();
      const oid=String(opt.id||'').trim().toLowerCase();
      if(!allow&&(oid==='accept'||oid==='allow'||allowLabels.has(label))){
        allow={decision:'accept',label:label||'允许一次',value:label||'允许一次'};
      }else if(!deny&&(oid==='decline'||oid==='deny'||denyLabels.has(label))){
        deny={decision:'decline',label:label||'拒绝',value:label||'拒绝'};
      }else if(!deny&&(oid==='cancel'||label==='取消本轮')){
        deny={decision:'cancel',label:'取消本轮',value:'取消本轮'};
      }
    }
    return {allow,deny,questionId:String(row.questions?.[0]?.id||'decision')};
  }
  function normalizeApproval(row,data){
    const id=String(row.id);
    const requestId=String(row.request_id??'');
    const revision=typeof row.answer_revision==='string'?row.answer_revision:'';
    const source=id.startsWith('server:')?'session':(requestId==='desktop-approval'||requestId==='desktop-question'?'desktop':'hooks');
    const approvalType=String(row.approval_type||'').trim().toLowerCase();
    const rawCmd=Array.isArray(row.command)
      ?row.command.filter(v=>typeof v==='string'||typeof v==='number').map(String).join(' ').trim()
      :String(row.command||'').replace(/\r\n/g,'\n').trim();
    let cwd=String(row.cwd||'').trim();
    const reason=String(row.reason||'').replace(/\r\n/g,'\n').trim();
    const fileSet=new Set(),files=[];
    if(Array.isArray(row.files)){
      for(const f of row.files){
        const p=typeof f==='string'?f.trim():(f&&typeof f==='object'?String(f.path||f.file||f.name||'').trim():'');
        if(p&&!fileSet.has(p)){fileSet.add(p);files.push(p);}
      }
    }
    let grantRoot=String(row.grantRoot||row.grant_root||'').trim();
    const rawQuestion=String(row.question||row.questions?.[0]?.question||'').replace(/\r\n/g,'\n').trim();
    if(rawQuestion){
      for(const line of rawQuestion.split('\n')){
        const trimmed=line.trim();
        if(!cwd&&trimmed.startsWith('工作目录 '))cwd=trimmed.slice('工作目录 '.length).trim();
        if(!grantRoot&&(source==='session'||approvalType==='file')&&trimmed.startsWith('目录 '))grantRoot=trimmed.slice('目录 '.length).trim();
      }
    }
    let extraNote='';
    if(rawQuestion&&rawQuestion!==rawCmd&&rawQuestion!==reason&&!(files.length&&rawQuestion===files.join('\n'))){
      let rest=rawQuestion;
      if(reason){
        if(rest===reason)rest='';
        else if(rest.startsWith(reason+'\n'))rest=rest.slice(reason.length+1).trimStart();
      }
      if(rawCmd){
        if(rest===rawCmd)rest='';
        else if(rest.startsWith(rawCmd+'\n'))rest=rest.slice(rawCmd.length+1).trimStart();
        else if(rest.includes('\n'+rawCmd+'\n'))rest=rest.replace('\n'+rawCmd+'\n','\n');
        else if(rest.endsWith('\n'+rawCmd))rest=rest.slice(0,rest.length-rawCmd.length-1);
      }
      const hasStructured=!!(reason||rawCmd||cwd||files.length||grantRoot);
      const kept=[];
      for(const line of rest.split('\n')){
        const t=line.trim();
        if(cwd&&t==='工作目录 '+cwd)continue;
        if(grantRoot&&t==='目录 '+grantRoot)continue;
        if(files.length&&fileSet.has(t))continue;
        if(hasStructured&&(t==='允许这次命令吗？'||t==='允许修改文件吗？'))continue;
        if((files.length||grantRoot)&&t==='Codex 想修改这些文件')continue;
        kept.push(line);
      }
      extraNote=kept.join('\n').replace(/^\n+|\n+$/g,'');
    }
    const rawHeader=String(row.title||row.questions?.[0]?.header||'').trim();
    let title='';
    if(requestId==='desktop-question')title='Codex 在原客户端等你回答';
    else if(requestId==='desktop-approval')title='Codex 在原客户端等你批准';
    else if(rawHeader&&rawHeader!=='确认操作')title=rawHeader;
    else if(approvalType==='command')title='Codex 想运行命令';
    else if(approvalType==='file')title='Codex 想改文件';
    else if(approvalType==='tool')title='Codex 想调用工具';
    else if(approvalType==='other')title='Codex 在原客户端等你处理';
    else title=rawHeader||'Codex 请求批准';
    const choices=approvalChoicesOf(row);
    const rawExp=Number(row.expires_at||0);
    const expiresAt=rawExp>0?(rawExp<1e12?rawExp*1000:rawExp):0;
    const expiredByTime=expiresAt>0&&Date.now()>expiresAt;
    const desktopOnly=row.answerable===false||requestId==='desktop-approval'||requestId==='desktop-question'||approvalType==='other'||(!choices.allow&&!choices.deny);
    const capBlocked=data?.capabilities_now?.approve===false&&source!=='session';
    const answerable=!desktopOnly&&!capBlocked&&!expiredByTime;
    let vendorReason='';
    if(!answerable){
      if(expiredByTime)vendorReason='这条审批已过期，无法在此提交，请在 Codex 客户端核对最新状态。';
      else if(capBlocked)vendorReason=Agents.noteNow(cur?.app||'codex','approve',data)||data?.hook_notice||extraNote||'当前无法在遥应里直接批准，请在电脑上的 Codex 客户端处理。';
      else vendorReason=extraNote||data?.hook_notice||'这种请求当前只能在电脑上的 Codex 客户端处理。';
      if(vendorReason&&extraNote===vendorReason)extraNote='';
    }
    const fingerprint=JSON.stringify([id,requestId,revision,approvalType,rawCmd,cwd,reason,files,grantRoot,extraNote,answerable,choices.allow?.value||'',choices.deny?.value||'']);
    return {row,id,requestId,revision,source,approvalType,title,command:rawCmd,cwd,reason,files,grantRoot,extraNote,choices,questionId:choices.questionId,expiresAt,expiredByTime,answerable,vendorReason,fingerprint};
  }
  function approvalLedgerKey(me,id){return chatKey(me)+'::'+id;}
  function approvalDoneKey(me,id,revision){return chatKey(me)+'::'+id+'::'+(revision||'');}
  function approvalStateFor(me,info){
    const key=approvalLedgerKey(me,info.id),doneKey=approvalDoneKey(me,info.id,info.revision);
    let entry=approvalStates.get(key);
    if(!entry||(entry.state!=='submitting'&&(entry.revision!==info.revision||entry.fingerprint!==info.fingerprint))){
      entry={
        chatKey:chatKey(me),cardId:info.id,revision:info.revision,fingerprint:info.fingerprint,
        state:'idle',decision:'',choiceLabel:'',requestId:'',message:'',
        expanded:false,collapsed:false,opening:false,checking:false,
      };
      approvalStates.set(key,entry);
    }
    if(entry.state==='idle'){
      if(completedApprovals.has(doneKey)){
        entry.state='submitted';
        entry.message=entry.message||'该审批已提交，等待 Codex 同步状态…';
      }else if(expiredApprovals.has(doneKey)||info.expiredByTime){
        entry.state='expired';
        entry.message=entry.message||'该审批已失效或已过期，未提交。请刷新核对。';
      }
    }
    return entry;
  }
  function pruneApprovalStates(me,activeInfos){
    const prefix=chatKey(me)+'::',activeIds=new Set(activeInfos.map(v=>v.id));
    for(const [k,entry] of approvalStates){
      if(k.startsWith(prefix)&&!activeIds.has(entry.cardId)&&entry.state!=='submitting'){
        approvalStates.delete(k);
      }
    }
  }
  function clearDesktopApprovals(){
    const host=$('codexApprovalCards');
    if(host)host.remove();
  }
  function buildApprovalDetailsNode(info,expanded,onToggleExpand){
    const box=el('div','codex-approval-details');
    let hasLong=false;
    if(info.reason){
      const row=el('div','codex-approval-row');row.dataset.field='reason';
      row.append(el('span','codex-approval-label','原因'),el('span','codex-approval-value',info.reason));
      box.append(row);
    }
    if(info.command){
      const block=el('div','codex-approval-block');block.dataset.field='command';
      block.append(el('span','codex-approval-label','命令'));
      const pre=el('pre','codex-approval-code'+(expanded?' is-expanded':''),info.command);
      if(info.command.split('\n').length>APPROVAL_DETAIL_LINES||info.command.length>360)hasLong=true;
      block.append(pre);
      box.append(block);
    }
    if(info.cwd){
      const row=el('div','codex-approval-row');row.dataset.field='cwd';
      row.append(el('span','codex-approval-label','工作目录'),el('code','codex-approval-path',info.cwd));
      box.append(row);
    }
    if(info.files.length){
      const block=el('div','codex-approval-block');block.dataset.field='files';
      block.append(el('span','codex-approval-label','涉及文件（'+info.files.length+'）'));
      const list=el('ul','codex-approval-files'+(expanded?' is-expanded':''));
      const shown=expanded?info.files:info.files.slice(0,APPROVAL_FILES_PREVIEW);
      for(const f of shown){const li=el('li');li.append(el('code','',f));list.append(li);}
      if(!expanded&&info.files.length>APPROVAL_FILES_PREVIEW){
        hasLong=true;
        list.append(el('li','','…还有 '+(info.files.length-APPROVAL_FILES_PREVIEW)+' 个文件'));
      }else if(info.files.length>APPROVAL_FILES_PREVIEW){
        hasLong=true;
      }
      block.append(list);
      box.append(block);
    }
    if(info.grantRoot){
      const row=el('div','codex-approval-row');row.dataset.field='grant_root';
      row.append(el('span','codex-approval-label','授权目录'),el('code','codex-approval-path',info.grantRoot));
      box.append(row);
    }
    if(info.extraNote){
      const block=el('div','codex-approval-block');block.dataset.field='detail';
      if(info.command||info.files.length||info.cwd||info.reason)block.append(el('span','codex-approval-label','详情'));
      const pre=el('pre','codex-approval-code'+(expanded?' is-expanded':''),info.extraNote);
      if(info.extraNote.split('\n').length>APPROVAL_DETAIL_LINES||info.extraNote.length>360)hasLong=true;
      block.append(pre);
      box.append(block);
    }
    if(hasLong&&typeof onToggleExpand==='function'){
      const toggle=el('button','codex-approval-expand',expanded?'收起完整内容':'展开完整内容');
      toggle.type='button';
      toggle.onclick=onToggleExpand;
      box.append(toggle);
    }
    return box.childElementCount?box:null;
  }
  async function openApprovalInCodex(me,entry){
    if(!me||entry?.opening)return;
    if(entry)entry.opening=true;
    if(active(me))renderAsk(me,states.get(chatKey(me)));
    try{
      if(isDesktop()){
        const res=await api('/api/agents/codex/open',{id:me.id});
        if(active(me))toast(res?.text||'已在电脑上切到该 Codex 对话');
      }else{
        await openOnPC();
      }
    }catch(e){
      if(entry)entry.message=e?.message||'无法打开原客户端，请手动切到 Codex 处理';
      if(active(me))toast(e?.message||'无法打开 Codex',true);
    }finally{
      if(entry)entry.opening=false;
      if(active(me))await refresh(me,true);
    }
  }
  async function refreshApprovalState(me,entry){
    if(!me||entry?.checking)return;
    if(entry)entry.checking=true;
    if(active(me))renderAsk(me,states.get(chatKey(me)));
    let receiptState='';
    try{
      if(entry&&entry.state==='unconfirmed'&&entry.requestId){
        try{
          const receipt=await api('/api/codex/receipt?id='+encodeURIComponent(me.id)+'&request_id='+encodeURIComponent(entry.requestId));
          receiptState=String(receipt?.state||'');
          if(receiptState==='accepted'){
            entry.state='submitted';
            entry.message=receipt.result?.text||'电脑已确认收到该审批结果。';
            rememberApprovalKey(completedApprovals,approvalDoneKey(me,entry.cardId,entry.revision));
          }else if(receiptState==='dispatching'){
            entry.message='上次提交仍在电脑端确认中，不会重复发送。';
          }
        }catch{}
      }
      await refresh(me,true);
      if(entry&&entry.state==='unconfirmed'){
        const freshState=states.get(chatKey(me));
        const stillLive=freshState?.available&&(freshState.questions||[]).some(q=>isPendingApprovalRow(q)&&String(q.id)===entry.cardId);
        if(stillLive&&receiptState!=='accepted'&&receiptState!=='dispatching'){
          entry.state='idle';
          entry.requestId='';
          entry.decision='';
          entry.message=receiptState==='rejected'?'经核对上次操作未送达，可重新确认。':'已刷新核对，该审批仍在等待处理，请重新确认后再操作。';
        }
      }
    }finally{
      if(entry)entry.checking=false;
      if(active(me))renderAsk(me,states.get(chatKey(me)));
    }
  }
  async function submitApproval(me,info,choice){
    if(!me||!info||!choice||!active(me))return;
    const entry=approvalStateFor(me,info);
    const doneKey=approvalDoneKey(me,info.id,info.revision);
    if(entry.state!=='idle'||completedApprovals.has(doneKey)||expiredApprovals.has(doneKey))return;
    const liveState=states.get(chatKey(me));
    const liveRow=(liveState?.questions||[]).find(q=>isPendingApprovalRow(q)&&String(q.id)===info.id);
    const liveInfo=liveRow?normalizeApproval(liveRow,liveState):null;
    if(!liveInfo){
      entry.state='expired';
      entry.message='该审批已失效或已处理，未提交。请刷新核对。';
      rememberApprovalKey(expiredApprovals,doneKey);
      renderAsk(me,liveState);
      return;
    }
    if(!liveInfo.answerable){
      entry.state='expired';
      entry.message=liveInfo.vendorReason||'当前只能在原客户端处理，未提交。';
      rememberApprovalKey(expiredApprovals,doneKey);
      renderAsk(me,liveState);
      return;
    }
    if(liveInfo.revision!==info.revision||liveInfo.fingerprint!==info.fingerprint){
      entry.state='expired';
      entry.message='审批内容已变化，未提交，请核对最新内容。';
      rememberApprovalKey(expiredApprovals,doneKey);
      renderAsk(me,liveState);
      return;
    }
    const rid=uid();
    entry.state='submitting';
    entry.decision=choice.decision;
    entry.choiceLabel=choice.label;
    entry.requestId=rid;
    entry.message='正在提交「'+choice.label+'」…';
    renderAsk(me,liveState);
    const payload={
      id:me.id,
      request_id:rid,
      question_id:info.id,
      answers:{[info.questionId]:[choice.value]},
    };
    if(info.revision)payload.answer_revision=info.revision;
    if(info.row.turn_id)payload.turn_id=info.row.turn_id;
    try{
      const result=await api('/api/codex/answer',payload);
      if(!result||result.ok===false||result.delivery_state==='rejected'){
        const err=new Error(result?.text||result?.error||'审批未提交，请刷新核对');
        err.status=409;err.rejectedByServer=true;
        throw err;
      }
      entry.state='submitted';
      entry.message=result.text||(choice.decision==='accept'?'已允许本次操作，等待 Codex 继续…':'已拒绝本次操作，等待 Codex 确认…');
      rememberApprovalKey(completedApprovals,doneKey);
      sentCards.set(info.id,me.id);
      if(active(me)){
        toast(result.text||(choice.decision==='accept'?'已允许本次操作':'已拒绝本次操作'));
        renderAsk(me,states.get(chatKey(me)));
        await refresh(me,true);
      }
    }catch(e){
      const status=Number(e?.status||0);
      const msg=String(e?.message||'连接异常');
      const isExpired=!!e?.rejectedByServer||status===404||status===409||status===410||e?.code==='hooks_not_trusted'||/已回答|已失效|已变化|过期|不存在|原软件|电脑上/.test(msg);
      if(isExpired||(status===400&&e?.notSubmitted)){
        entry.state='expired';
        entry.message=isExpired?msg:('未提交：'+msg);
        rememberApprovalKey(expiredApprovals,doneKey);
      }else{
        entry.state='unconfirmed';
        entry.message='提交结果未确认（'+msg+'），已阻止重复提交。请先刷新核对当前状态。';
      }
      if(active(me)){
        toast(entry.message,true);
        renderAsk(me,states.get(chatKey(me)));
        if(isExpired)refresh(me,true);
      }
    }
  }
  function renderDesktopApprovals(me,data,infos){
    const box=$('cvOpts');
    if(!box||!infos.length){clearDesktopApprovals();return;}
    pruneApprovalStates(me,infos);
    if(!infos.some(v=>v.id===desktopApprovalActiveId))desktopApprovalActiveId=infos[0].id;
    const index=Math.max(0,infos.findIndex(v=>v.id===desktopApprovalActiveId));
    const info=infos[index];
    const entry=approvalStateFor(me,info);
    let host=$('codexApprovalCards');
    const sig=JSON.stringify([
      chatKey(me),info.fingerprint,index,infos.length,
      entry.state,entry.decision,entry.message,entry.collapsed,entry.expanded,entry.opening,entry.checking
    ]);
    if(host&&host.parentNode===box&&host.dataset.sig===sig)return;
    if(!host||host.parentNode!==box){
      host?.remove();
      host=el('div','codex-approval-host');
      host.id='codexApprovalCards';
      box.prepend(host);
    }
    host.dataset.sig=sig;
    host.replaceChildren();
    if(entry.collapsed){
      const bar=el('button','pc-collapsed');
      bar.type='button';
      bar.dataset.codexApprovalCollapsed='1';
      const label=info.answerable?'Codex 在等你批准 · 展开':'Codex 在原客户端等待处理 · 展开';
      bar.textContent=label+(infos.length>1?'（共 '+infos.length+' 项）':'');
      bar.onclick=()=>{entry.collapsed=false;renderDesktopApprovals(me,data,infos);};
      host.append(bar);
      return;
    }
    const card=el('div','codex-approval-card pc-card');
    card.setAttribute('role','group');
    card.setAttribute('aria-label',info.title);
    card.dataset.codexApproval='1';
    card.dataset.cardId=info.id;
    card.dataset.source=info.source;
    card.dataset.approvalType=info.approvalType||'other';
    card.dataset.answerable=String(info.answerable);
    card.dataset.state=info.answerable?entry.state:'vendor_only';
    const head=el('div','pc-head codex-approval-head');
    head.innerHTML=Agents.icon(me.app);
    head.append(el('strong','pc-title',info.title));
    const badgeInfo=!info.answerable
      ?['is-vendor','仅原客户端可操作']
      :entry.state==='submitting'?['is-pending','提交中…']
      :entry.state==='submitted'?['is-submitted','已提交']
      :entry.state==='expired'?['is-expired','已失效']
      :entry.state==='unconfirmed'?['is-unconfirmed','结果待核对']
      :['is-pending','待批准'];
    head.append(el('span','codex-approval-badge '+badgeInfo[0],badgeInfo[1]));
    const right=el('span','codex-approval-head-right');
    if(infos.length>1){
      const count=el('button','pc-count',(index+1)+'/'+infos.length+' ›');
      count.type='button';
      count.onclick=()=>{desktopApprovalActiveId=infos[(index+1)%infos.length].id;renderDesktopApprovals(me,data,infos);};
      right.append(count);
    }
    const collapse=el('button','codex-approval-collapse','收起');
    collapse.type='button';
    collapse.setAttribute('aria-label','收起审批卡片（不作答）');
    collapse.onclick=()=>{entry.collapsed=true;renderDesktopApprovals(me,data,infos);};
    right.append(collapse);
    head.append(right);
    card.append(head);
    const details=buildApprovalDetailsNode(info,entry.expanded,()=>{entry.expanded=!entry.expanded;renderDesktopApprovals(me,data,infos);});
    if(details)card.append(details);
    const noteText=entry.message||(!info.answerable?info.vendorReason:'');
    if(noteText){
      const noteCls='codex-approval-note'+(entry.state==='expired'||entry.state==='unconfirmed'?' is-error':entry.state==='submitted'?' is-ok':'');
      const note=el('div',noteCls,noteText);
      note.setAttribute('role','status');
      note.setAttribute('aria-live','polite');
      card.append(note);
    }
    const actions=el('div','codex-approval-actions');
    if(info.answerable){
      const locked=entry.state!=='idle';
      if(info.choices.deny){
        const denyBtn=el('button','codex-approval-btn is-deny',entry.state==='submitting'&&entry.decision===info.choices.deny.decision?'正在提交…':info.choices.deny.label);
        denyBtn.type='button';
        denyBtn.dataset.decision=info.choices.deny.decision;
        denyBtn.disabled=locked;
        denyBtn.onclick=()=>submitApproval(me,info,info.choices.deny);
        actions.append(denyBtn);
      }
      if(info.choices.allow){
        const allowBtn=el('button','codex-approval-btn is-allow',entry.state==='submitting'&&entry.decision==='accept'?'正在提交…':info.choices.allow.label);
        allowBtn.type='button';
        allowBtn.dataset.decision='accept';
        allowBtn.disabled=locked;
        allowBtn.onclick=()=>submitApproval(me,info,info.choices.allow);
        actions.append(allowBtn);
      }
      if(entry.state==='expired'||entry.state==='unconfirmed'||entry.state==='submitted'){
        const refBtn=el('button','codex-approval-btn is-refresh',entry.checking?'刷新中…':'刷新状态');
        refBtn.type='button';
        refBtn.dataset.action='refresh';
        refBtn.disabled=entry.checking;
        refBtn.onclick=()=>refreshApprovalState(me,entry);
        actions.append(refBtn);
      }
    }else{
      const openBtn=el('button','codex-approval-btn is-vendor',entry.opening?'正在打开…':'在 Codex 里处理 ↗');
      openBtn.type='button';
      openBtn.dataset.action='open-vendor';
      openBtn.disabled=entry.opening;
      openBtn.onclick=()=>openApprovalInCodex(me,entry);
      const refBtn=el('button','codex-approval-btn is-refresh',entry.checking?'刷新中…':'刷新状态');
      refBtn.type='button';
      refBtn.dataset.action='refresh';
      refBtn.disabled=entry.checking;
      refBtn.onclick=()=>refreshApprovalState(me,entry);
      actions.append(openBtn,refBtn);
    }
    card.append(actions);
    const footText=!info.answerable
      ?'当前无法在遥应里直接批准或拒绝，请切到 Codex 原客户端处理。'
      :entry.state==='submitting'?'正在提交审批结果，请稍候…'
      :entry.state==='submitted'?'已提交审批结果，重复点击不会再次放行。'
      :entry.state==='expired'?'该审批已失效，不会放行；请刷新确认最新状态。'
      :entry.state==='unconfirmed'?'结果未确认，已阻止重复提交；请先刷新核对。'
      :'请核对命令与目录后再点击操作，不会默认批准。';
    card.append(el('div','pc-foot codex-approval-foot',footText));
    card.addEventListener('keydown',e=>{
      if(e.key==='Escape'&&!e.isComposing){
        e.preventDefault();
        entry.collapsed=true;
        renderDesktopApprovals(me,data,infos);
      }
    });
    host.append(card);
  }
  const askKey=(me,card)=>'lbr_question_'+me.id+':'+card.id;
  function askLoad(me,card){
    const sel={};
    const isApproval=card?.kind==='approval';
    const saved=isApproval?{}:localGet(askKey(me,card),{});
    for(const q of card.questions||[]){const v=saved[q.id]||{};sel[q.id]={labels:isApproval?[]:(Array.isArray(v.labels)?v.labels:[]),other:!isApproval&&!!v.other,text:isApproval||q.isSecret?'':String(v.text||'')};}
    return sel;
  }
  function askSave(){if(!ask||ask.card?.kind==='approval')return;const saved={};for(const q of ask.card.questions||[])if(!q.isSecret)saved[q.id]=ask.sel[q.id];try{localStorage.setItem(askKey(ask.me,ask.card),JSON.stringify(saved));}catch(e){}}
  function answerOf(q){const v=ask.sel[q.id];return v?(v.other?(v.text.trim()?[v.text.trim()]:[]):v.labels):[];}
  const answered=q=>answerOf(q).length>0;
  function renderAsk(me,data){
    if(window.pendingCardsUI?.owns()){
      ask=null; $('cvOpts').querySelector('.codex-ask')?.remove();
      if(askOpen())closeSheet(askSheet.id);
      const approvals=(data?.questions||[]).filter(isPendingApprovalRow).map(row=>normalizeApproval(row,data));
      if(approvals.length){
        renderDesktopApprovals(me,data,approvals);
        const rest=Array.isArray(data?.pending)?data.pending.filter(c=>c&&c.kind!=='approval'):[];
        pendingCardsUI.show(me,rest,{refresh:()=>refresh(me,true)});
        return;
      }
      clearDesktopApprovals();
      pruneApprovalStates(me,[]);
      pendingCardsUI.show(me,data?.pending,{refresh:()=>refresh(me,true)}); return;
    }
    clearDesktopApprovals();
    const box=$('cvOpts'),pending=(data?.questions||[]).filter(q=>isPendingApprovalRow(q)||(q?.status==='pending'&&q.questions?.length)),card=pending[0];
    for(const [id,tid] of sentCards)if(tid===me.id&&!pending.some(q=>q.id===id))sentCards.delete(id);
    if(!card){if(ask?.editing&&ask.me.id===me.id){const latest=data?.questions?.find(q=>q.id===ask.card.id&&q.editable);if(latest){ask.card=latest;return;}}if(ask?.me.id===me.id){ask=null;if(askOpen())closeSheet(askSheet.id);}if(box.querySelector('.codex-ask'))box.replaceChildren();return;}
    const isApproval=card.kind==='approval';
    const info=isApproval?normalizeApproval(card,data):null;
    const qs=card.questions||[];
    const fresh=!ask||ask.me.id!==me.id||ask.card.id!==card.id||(isApproval&&ask.info?.fingerprint!==info.fingerprint),n=qs.length;
    if(ask?.editing&&askOpen())return;
    if(fresh){ask={me,card,info,sel:askLoad(me,card),page:0,busy:null,error:'',expanded:false};const first=isApproval?0:qs.findIndex(q=>!answered(q));ask.page=first<0?(n>1?n:0):first;}
    else if(isApproval){ask.info=info;ask.card=card;}
    const sent=sentCards.has(card.id)||(isApproval&&completedApprovals.has(approvalDoneKey(me,info.id,info.revision)));
    const q=qs[0]||{};
    const what=sent?'答案已提交，等 Codex 接着做'
      :isApproval?(info.answerable?info.title:(info.title+' · 仅原客户端'))
      :String(q.header||q.question||'Codex 在等你选').split('\n')[0]+(n>1?'（'+n+' 个问题）':'');
    const goLabel=sent?'刷新 ›':(isApproval&&!info.answerable?'查看 ›':'去选择 ›');
    const sig=JSON.stringify([me.id,card.id,what,goLabel]);
    if(box.dataset.askSig!==sig||!box.querySelector('.codex-ask')){
      const pill=el('button','optbox ask-pill codex-ask');pill.type='button';pill.setAttribute('aria-label','Codex 在等你选，打开选项');
      pill.append(el('span','ask-dot'),el('span','ask-text',what),el('span','ask-go',goLabel));
      pill.onclick=sent?()=>refresh(me,true):openAsk;box.dataset.askSig=sig;box.replaceChildren(pill);}
    if(fresh&&askOpen())paintAsk();
  }
  function openAsk(){if(!ask||sentCards.has(ask.card.id))return;paintAsk();if(!askOpen())openSheet(askSheet.id);}
  function paintAsk(){
    const body=askSheet.querySelector('.sh-body');body.replaceChildren();if(!ask)return;
    if(ask.card?.kind==='approval'){
      const info=ask.info||normalizeApproval(ask.card,states.get(chatKey(ask.me)));
      ask.info=info;
      askSheet.querySelector('.sh-head b').textContent=info.title;
      askSheet.querySelector('.ask-progress').textContent=info.answerable?'待批准':'仅原客户端';
      const details=buildApprovalDetailsNode(info,!!ask.expanded,()=>{ask.expanded=!ask.expanded;paintAsk();});
      if(details)body.append(details);
      if(!info.answerable){
        body.append(el('p','card-note',info.vendorReason||'这条审批只能在电脑上的 Codex 客户端处理。'));
        if(ask.error)body.append(el('p','card-note error',ask.error));
        const bar=el('div','card-actions ask-nav');
        const openBtn=el('button','big','电脑上打开');openBtn.type='button';openBtn.onclick=()=>openApprovalInCodex(ask.me,null);
        const refBtn=el('button','','刷新状态');refBtn.type='button';refBtn.onclick=()=>refresh(ask.me,true);
        bar.append(refBtn,openBtn);body.append(bar);
        return;
      }
      const q=(ask.card.questions&&ask.card.questions[0])||{id:info.questionId,options:[info.choices.allow,info.choices.deny].filter(Boolean).map(c=>({label:c.value})),isOther:false};
      if(!ask.sel[q.id])ask.sel[q.id]={labels:[],other:false,text:''};
      const v=ask.sel[q.id],busy=!!ask.busy;
      for(const o of q.options||[]){
        const row=el('button','option-card ask-choice'),cap=el('span','ask-caption');row.type='button';row.setAttribute('role','radio');row.setAttribute('aria-checked',String(!v.other&&v.labels.includes(o.label)));
        cap.append(el('b','',o.label));if(o.description)cap.append(el('small','',o.description));row.append(el('span','choice-dot'),cap);row.disabled=busy;
        if(ask.busy===o.label){row.classList.add('is-choosing');cap.append(el('small','ask-status','正在提交…'));}
        row.onclick=()=>pickChoice(q,o.label);window.navigationUI?.tapTick?.(row);body.append(row);
      }
      if(ask.error)body.append(el('p','card-note error',ask.error));
      const bar=el('div','card-actions ask-nav');
      const b=el('button','big ask-next',ask.busy?'提交中…':'提交答案');b.type='button';b.disabled=busy||!answered(q);b.onclick=()=>advance(q);window.navigationUI?.tapTick?.(b);bar.append(b);
      body.append(bar);
      return;
    }
    askSheet.querySelector('.sh-head b').textContent='Codex 在等你选';
    const qs=ask.card.questions,n=qs.length,busy=!!ask.busy;
    askSheet.querySelector('.ask-progress').textContent=n>1?(ask.page<n?(ask.page+1)+'/'+n:'核对'):'';
    if(ask.page>=n){paintReview(body);return;}
    const q=qs[ask.page],v=ask.sel[q.id],multi=!!q.isMultiple;
    if(q.header&&q.header!==q.question)body.append(el('div','ask-head',q.header));
    body.append(el('div','ask-title',q.question||''));
    const choice=(label,description,on,act,status)=>{
      const row=el('button','option-card ask-choice'),cap=el('span','ask-caption');row.type='button';row.setAttribute('role',multi?'checkbox':'radio');row.setAttribute('aria-checked',String(on));
      cap.append(el('b','',label));if(description)cap.append(el('small','',description));row.append(el('span','choice-dot'),cap);row.disabled=busy;
      if(status){row.classList.add('is-choosing');cap.append(el('small','ask-status',status));}
      row.onclick=act;window.navigationUI?.tapTick?.(row);body.append(row);};
    for(const o of q.options||[])choice(o.label,o.description,!v.other&&v.labels.includes(o.label),()=>pickChoice(q,o.label),ask.busy===o.label?'正在提交…':'');
    if(q.isOther!==false){
      choice('自行填写','',v.other,()=>{if(ask.busy)return;v.other=true;v.labels=[];askSave();paintAsk();askSheet.querySelector('.ask-other')?.focus();},'');
      if(v.other){const field=el(q.isSecret?'input':'textarea','ask-other');if(q.isSecret)field.type='password';field.placeholder='写下你的答案';field.setAttribute('aria-label',(q.question||'')+'：自行填写');field.value=v.text;field.disabled=busy;
        field.addEventListener('input',()=>{v.text=field.value;askSave();const next=askSheet.querySelector('.ask-next');if(next)next.disabled=!answered(q);});body.append(field);}
    }
    if(!(q.options||[]).length&&q.isOther===false)body.append(el('p','hint','这一题没有可选的答案，请在电脑上回答。'));
    if(ask.error)body.append(el('p','card-note error',ask.error));
    const bar=el('div','card-actions ask-nav');
    if(ask.page>0){const b=el('button','','上一题');b.type='button';b.disabled=busy;b.onclick=()=>{ask.page--;ask.error='';paintAsk();};window.navigationUI?.tapTick?.(b);bar.append(b);}
    {const b=el('button','big ask-next',n===1?(ask.busy?'提交中…':'提交答案'):ask.page===n-1?'完成':'下一题');b.type='button';b.disabled=busy||!answered(q);b.onclick=()=>advance(q);window.navigationUI?.tapTick?.(b);bar.append(b);}
    if(bar.children.length)body.append(bar);
  }
  function paintReview(body){
    const qs=ask.card.questions,busy=!!ask.busy;body.append(el('div','ask-title','核对一下答案，没问题就提交给 Codex。'));
    const list=el('div','ask-review');
    qs.forEach((q,i)=>{const b=el('button');b.type='button';b.disabled=busy;const v=ask.sel[q.id];
      b.append(el('small','',(i+1)+'. '+(q.header||q.question||'')),el('b','',q.isSecret&&v.other?'（已填写）':answerOf(q).join('、')||'还没回答'));
      b.onclick=()=>{ask.page=i;ask.error='';paintAsk();};list.append(b);});
    body.append(list);if(ask.error)body.append(el('p','card-note error',ask.error));
    const bar=el('div','card-actions ask-nav'),back=el('button','','上一题'),go=el('button','big',busy?'提交中…':'提交答案');back.type=go.type='button';back.disabled=busy;go.disabled=busy||!qs.every(answered);
    back.onclick=()=>{ask.page=qs.length-1;ask.error='';paintAsk();};go.onclick=()=>submit('submit');
    for(const b of [back,go])window.navigationUI?.tapTick?.(b);bar.append(back,go);body.append(bar);
  }
  function pickChoice(q,label){
    if(!ask||ask.busy)return;window.navigationUI?.haptic?.();const v=ask.sel[q.id];v.other=false; // Android; the iPhone ticks from the switch under the finger
    if(q.isMultiple){v.labels=v.labels.includes(label)?v.labels.filter(x=>x!==label):[...v.labels,label];askSave();paintAsk();return;}
    v.labels=[label];askSave();paintAsk();
  }
  function advance(q){
    if(!ask||ask.busy||!answered(q))return;const qs=ask.card.questions||[q],n=qs.length;ask.error='';
    if(n===1){submit(q.isMultiple||ask.sel[q.id].other?'submit':ask.sel[q.id].labels[0]);return;}
    let next=qs.findIndex((x,i)=>i>ask.page&&!answered(x));if(next<0)next=qs.findIndex(x=>!answered(x));
    ask.page=next<0?n:next;paintAsk();
  }
  async function submit(marker){
    if(!ask||ask.busy)return;const {me,card}=ask,isApproval=card.kind==='approval',qs=(card.questions&&card.questions.length)?card.questions:(isApproval?[{id:ask.info?.questionId||'decision'}]:[]),answers={};
    for(const [i,q] of qs.entries()){const vals=answerOf(q);if(!vals.length){ask.page=i;ask.error='这一题还没回答';paintAsk();return;}answers[String(q.id)]=vals;}
    if(isApproval){
      const info=ask.info||normalizeApproval(card,states.get(chatKey(me)));
      const doneKey=approvalDoneKey(me,info.id,info.revision);
      if(completedApprovals.has(doneKey)||expiredApprovals.has(doneKey)){
        ask.error='该审批已处理或已失效，请刷新查看。';paintAsk();return;
      }
      const liveState=states.get(chatKey(me));
      const liveRow=(liveState?.questions||[]).find(q=>isPendingApprovalRow(q)&&String(q.id)===info.id);
      const liveInfo=liveRow?normalizeApproval(liveRow,liveState):null;
      if(!liveInfo||!liveInfo.answerable||liveInfo.revision!==info.revision||liveInfo.fingerprint!==info.fingerprint){
        rememberApprovalKey(expiredApprovals,doneKey);
        ask.error='审批已失效或已变化，未提交，请刷新查看。';paintAsk();return;
      }
    }
    ask.busy=marker;ask.error='';paintAsk();
    const attemptKey=askKey(me,card)+':attempt';let attempt=localGet(attemptKey,null),error=null;
    try{
      if(attempt){
        const receipt=await api('/api/codex/receipt?id='+encodeURIComponent(me.id)+'&request_id='+attempt.request_id);
        if(receipt.state==='accepted'){if(ask)ask.busy=null;localStorage.removeItem(attemptKey);sentCards.set(card.id,me.id);if(isApproval)rememberApprovalKey(completedApprovals,approvalDoneKey(me,card.id,card.answer_revision||''));if(askOpen())closeSheet(askSheet.id);await refresh(me,true);return;}
        if(!['unknown','rejected'].includes(receipt.state))throw Error('上次答复仍待核对，请稍后核对；不会重复发送');
        if(receipt.state==='unknown'&&attempt.answers&&!same(attempt.answers,answers))throw Error('上次答复还未确认，请先核对原答复');
        if(receipt.state==='rejected')attempt=null;
      }
      attempt=attempt||{id:me.id,question_id:card.id,request_id:uid(),answers,...(card.answer_revision?{answer_revision:card.answer_revision}:{})};
      if(!attempt.answers)attempt.answers=answers;
      const savedAttempt=qs.some(q=>q.isSecret)?{...attempt,answers:undefined}:attempt;
      localStorage.setItem(attemptKey,JSON.stringify(savedAttempt));
      const result=await api('/api/codex/answer',attempt);if(!result||result.ok===false||result.delivery_state==='rejected')throw Object.assign(Error(result?.text||result?.error||'答复未提交'),{status:409,notSubmitted:true});
      localStorage.removeItem(attemptKey);
    }catch(e){error=e;if(e.notSubmitted){localStorage.removeItem(attemptKey);const fresh=states.get(chatKey(me))?.questions?.find(q=>q.id===card.id);if(fresh&&!isApproval)card.answer_revision=fresh.answer_revision;}}
    if(ask?.card.id!==card.id)return;ask.busy=null;
    if(error){
      if(isApproval&&([404,409,410].includes(Number(error.status||0))||/已回答|已失效|已变化|过期/.test(String(error.message||'')))){
        rememberApprovalKey(expiredApprovals,approvalDoneKey(me,card.id,card.answer_revision||''));
      }
      ask.error='提交结果未确认：'+error.message+'。请先刷新查看，不会重复提交。';paintAsk();if(active(me))refresh(me,true);return;
    }
    sentCards.set(card.id,me.id);if(isApproval)rememberApprovalKey(completedApprovals,approvalDoneKey(me,card.id,card.answer_revision||''));try{localStorage.removeItem(askKey(me,card));}catch(e){}
    const only=qs.length===1&&!qs[0].isSecret;toast(only?'已选：'+answers[String(qs[0].id)].join('、'):'答案已提交给 Codex');
    if(askOpen())closeSheet(askSheet.id);if(active(me)){renderAsk(me,states.get(chatKey(me)));await refresh(me,true);}
  }
  const showPendingBase=window.showPending; // the bar under the title opens the sheet too
  window.showPending=()=>{if(ask&&cur?.app==='codex'&&cur.id===ask.me.id)openAsk();else showPendingBase?.();};
  async function onOpen(me){
    clearDesktopApprovals();
    desktopApprovalActiveId=null;
    if(ask&&ask.me.id!==me.id){ask=null;if(askOpen())closeSheet(askSheet.id);}
    if(mobilePanelOpen())closeSheet('codexMobileSheet');
    $('codexComposerTools').hidden=!isCodex(me);$('attachmentPreviews').hidden=true;attachmentErrors.hidden=true;controlNote.hidden=true;
    codexModePills.hidden=true;codexModePills.dataset.sig='';codexStatusStrip.hidden=true;codexStatusStrip.dataset.sig='';
    if(!isDesktop())syncContextRing(isCodex(me)?me:null,isCodex(me)?states.get(chatKey(me)):null);
    if(!isCodex(me)&&!Agents.can(me.app,'attachments'))return;
    const d=draft(me);paintComposer();
    for(const image of d.images)if(!image.meta&&!image.localUrl)try{const f=await fileStore('get',image.localId);if(f){image.file=f;image.localUrl=URL.createObjectURL(f);}}catch(e){}
    const ready=d.images.filter(v=>v.meta);if(ready.length&&Agents.isLegacy(me.app))try{const data=await api('/api/codex/attachments?id='+encodeURIComponent(me.id)+'&ids='+ready.map(v=>v.meta.id).join(','));const valid=new Map(data.items.map(v=>[v.id,v]));for(const image of ready)if(!valid.has(image.meta.id)){image.meta=null;image.status='failed';image.error='图片已过期，请重试或重新选择';}save(me);}catch(e){}
    if(active(me))paintComposer();if(isCodex(me))await refresh(me,true);
  }
  window.codexUI={retryPlan,selectSlashMode,handleMobileSlashPick,confirmAndCompact,sendCodexCommand,verifyCommandReceipt,paintComposer,previewImage,onOpen,applyState,lastControl(me){return me&&states.get(chatKey(me))||null;},setClaudeImages(me,images){states.set(chatKey(me),{images});},saveCurrentDraft(){if(current())save(cur);},
    async restoreSubmission(item){const d=draft(item);d.images=(item.images||[]).map(v=>({...v,status:'ready'}));d.settings=canonicalSettings(item.settings);d.base=canonicalSettings(item.base);save(item);if(active(item))await onOpen(cur);},
    onClose(){if(current())save(cur);clearDesktopApprovals();desktopApprovalActiveId=null;ask=null;if(askOpen())closeSheet(askSheet.id);if(mobilePanelOpen())closeSheet('codexMobileSheet');codexModePills.hidden=true;codexStatusStrip.hidden=true;if(!isDesktop())syncContextRing(null,null);},refresh,observations,renderCard,renderImages,openModels,openModes,
    openAttachments(anchor){if(current())openSheet('attachmentMenu',anchor);},
    imageSnapshot(me=cur){return draft(me).images.map(v=>({localId:v.localId,name:v.name,size:v.size,meta:v.meta,...(v.pc?{pc:v.pc}:{})}));},
    clearImages(me){draft(me).images=[];save(me);if(active(me))paintComposer();},
    // pictures and attached files (files-ui.js): either is enough to send
    attachmentCount(){return current()?draft(cur).images.length+fileRefs(cur):0;},
    // A running thread's images/settings cannot be submitted, but let Send explain why instead of looking frozen.
    blocked(){if(!current())return false;return draft(cur).images.some(v=>v.status!=='ready')||filesGoingUp(cur)>0;},
    shouldSendEnhanced(){return isCodex(current());},send,
    // files-ui.js: photos among the files picked on the phone; a picture on the computer the service read in (pc: where it is)
    addPhotos(me,files){return addFiles(files,me);},photoRoom(me){return 5-draft(me).images.length;},
    addImported(me,meta,pc){const d=draft(me);if(d.images.length>=5)return false;d.images.push({localId:uid(),name:meta.name||pc.name,size:meta.original_size||pc.size||0,meta,pc,status:'ready',error:''});save(me);if(active(me))paintComposer();updateSendButton();return true;}};
  // Match keyboard navigation used by existing sheet controls.
  document.addEventListener('keydown',e=>{const top=overlays.at(-1)?.id;if(!['modelSheet','modeSheet','claudeSettingSheet'].includes(top)||!['ArrowUp','ArrowDown','ArrowLeft','ArrowRight'].includes(e.key))return;const group=document.activeElement.closest('[role=radiogroup]');if(!group)return;const rows=[...group.querySelectorAll('[role=radio]:not(:disabled)')],i=rows.indexOf(document.activeElement);if(i<0)return;e.preventDefault();rows[(i+(['ArrowDown','ArrowRight'].includes(e.key)?1:-1)+rows.length)%rows.length].focus();});
  updateSendButton();
})();
