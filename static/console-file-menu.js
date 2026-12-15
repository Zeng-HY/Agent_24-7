(() => {
  'use strict';
  let active;
  function close(restore=false) {
    if (!active) return;
    const {panel,anchor,observer}=active;
    active=null;
    observer?.disconnect();
    panel.remove();
    if (restore && anchor.isConnected) anchor.focus({preventScroll:true});
  }
  const element=(tag,text)=>Object.assign(document.createElement(tag),{textContent:text});
  const isDesktop=()=>document.documentElement.dataset.console==='1';
  const current=()=>typeof cur==='undefined'?null:cur;
  function open(event,target) {
    if (!isDesktop() || !target) return false;
    const anchor=target.anchor || event.target.closest?.('a,button,[tabindex]') || event.target;
    const owner={...target.owner}, main={...current()};
    const href=String(target.href || target.file?.path || '');
    const web=/^https?:\/\//i.test(href);
    if (!web && !target.file && !target.loadFile && (!href || /^(?:\\\\|\/\/|#|\?)/.test(href) ||
        (/^[a-z][\w+.-]*:/i.test(href) && !/^(?:file:|[a-z]:[\\/])/i.test(href)))) return false;
    event.preventDefault();
    event.stopPropagation();
    close();
    const selection=getSelection();
    const selected=selection?.rangeCount && selection.getRangeAt(0).intersectsNode(anchor)?selection.toString():'';
    const panel=element('div','');
    panel.className='console-file-menu';
    panel.setAttribute('role','menu');
    panel.setAttribute('aria-label',web?'链接操作':'文件操作');
    panel.tabIndex=-1;
    (anchor.closest('dialog[open]') || document.body).append(panel);
    const rect=anchor.getBoundingClientRect();
    const x=event.clientX||rect.left, y=event.clientY||rect.bottom;
    const state=active={panel,anchor,rect};
    const valid=()=>{
      if (active!==state) return false;
      if (anchor.isConnected && anchor.getClientRects().length && !anchor.closest('[inert]') &&
          current()?.id===main?.id && current()?.app===main?.app && (!target.isCurrent || target.isCurrent())) return true;
      close();
      return false;
    };
    // No animation loop while the menu sits idle. Only watch structural changes
    // along this anchor's path (message replacement, tab switch or pane close).
    state.observer=new MutationObserver(()=>{
      valid();
    });
    for (let parent=anchor;parent;parent=parent.parentElement) {
      state.observer.observe(parent,{childList:true,attributes:true,attributeFilter:['class','hidden','inert']});
    }
    function place() {
      panel.style.left=Math.max(8,Math.min(x,innerWidth-panel.offsetWidth-8))+'px';
      panel.style.top=Math.max(8,Math.min(y,innerHeight-panel.offsetHeight-8))+'px';
    }
    function item(label,run,enabled=true,icon='') {
      const button=element('button',label);
      if(icon && window.Icons){
        const caption=element('span',label);
        caption.className='menu-label';
        button.replaceChildren(Icons.el(icon,{size:16}),caption);
      }
      button.title=label;
      button.type='button';button.disabled=!enabled;button.setAttribute('role','menuitem');
      button.onclick=async()=>{
        if (!valid()) {close();return;}
        try {await run();} catch(e){if(valid())status.textContent=e.message;}
      };
      panel.append(button);
    }
    const status=element('small','正在读取文件位置…');
    status.setAttribute('role','status');panel.append(status);place();panel.focus({preventScroll:true});
    async function copy(value) {
      try {await navigator.clipboard.writeText(value);}
      catch {
        if (!valid()) return;
        status.textContent='请按 Ctrl+C 复制';
        const field=element('input','');field.readOnly=true;field.value=value;
        panel.append(field);place();field.focus();field.select();return;
      }
      if(valid()){status.textContent='已复制';setTimeout(()=>{if(active===state)close(true);},650);}
    }
    function finish() {place();panel.querySelector('button:enabled')?.focus({preventScroll:true});}
    (async()=>{
      if(web){
        status.textContent=href;
        item('打开链接',()=>{window.open(href,'_blank','noopener,noreferrer');close();}, true, 'external-link');
        item('复制链接地址',()=>copy(href), true, 'copy');finish();return;
      }
      const file=target.file || await target.loadFile?.();
      if(!valid())return;
      const args={app:owner.app,id:owner.id,cwd:target.cwd??owner.cwd,project:owner.cwd||'',href:href||file?.path,
        file_id:file?.id,literal:!!target.literal};
      const m=await api('/api/console/resolve-local',args);
      if(!valid())return;
      const details=element('details',''),summary=element('summary',m.parent);
      details.append(summary,element('span',m.path));
      panel.prepend(element('strong',m.name),details);
      status.textContent=m.missing?'文件已移动或删除':'';
      const mark=target.literal?null:/(?:#L(\d+)(?:C(\d+))?(?:-L?\d+)?|:(\d+)(?::(\d+))?)$/i.exec(href);
      const line=mark?.[1]||mark?.[3]||file?.line||target.line;
      const col=mark?.[2]||mark?.[4];
      if(selected)item('复制选中文字',()=>copy(selected), true, 'copy');
      item('在右侧预览',()=>{close();window.consoleAuxUI.openPreview({target:owner,file,href:m.path,literal:true,cwd:args.cwd,line:Number(line)||null,title:m.name});},
        !m.missing && !!m.can_preview && !!window.consoleAuxUI?.openPreview, 'panel-right');
      async function native(mode) {
        const result=await api('/api/console/open-local',{...args,mode});
        if(valid()){close(true);toast(result.text);}
      }
      if(m.can_open)item(m.folder?'打开文件夹':m.open_with==='notepad'?'用记事本打开':'用默认应用打开',()=>native('open'),!m.missing, m.folder ? 'folder-open' : m.open_with==='notepad' ? 'file-text' : 'app-window');
      item('在文件资源管理器中显示',()=>native('reveal'),!m.missing, 'folder-open');
      item(m.missing?'复制原路径':'复制路径',()=>copy(m.path), true, 'clipboard-copy');
      if(m.relative)item('复制相对路径',()=>copy(m.relative), true, 'clipboard-copy');
      item(m.folder?'复制文件夹名':'复制文件名',()=>copy(m.name), true, 'clipboard-copy');
      if(line)item('复制带行号的路径',()=>copy(m.path+':'+line+(col?':'+col:'')), true, 'clipboard-copy');
      const canAttach=target.origin!=='sidechat' && owner.id && owner.id===main?.id && owner.app===main?.app;
      item(target.origin==='sidechat'?'侧聊暂不支持文件引用':'添加到草稿 · '+(owner.title||owner.name||owner.id||'当前对话'),
        ()=>{window.referencesUI.addFiles(owner,[m.reference]);close(true);},!!(canAttach && m.reference && window.referencesUI), 'message-square-plus');
      if(target.closeTab)item('关闭标签页',()=>{close();target.closeTab();}, true, 'x');
      finish();
    })().catch(e=>{if(valid()){status.textContent=e.message;place();}});
    panel.addEventListener('toggle',place,true);
    panel.onkeydown=e=>{
      if(e.key==='Escape'){e.preventDefault();e.stopPropagation();close(true);return;}
      if(e.key==='Tab'){close();return;}
      if(!['ArrowDown','ArrowUp','Home','End'].includes(e.key))return;
      e.preventDefault();e.stopPropagation();
      const buttons=[...panel.querySelectorAll('button:enabled')],i=buttons.indexOf(document.activeElement);
      buttons[e.key==='Home'?0:e.key==='End'?buttons.length-1:(i+(e.key==='ArrowDown'?1:-1)+buttons.length)%buttons.length]?.focus();
    };
    return true;
  }
  function bind(anchor,target) {
    const show=e=>open(e,{...target,anchor});
    anchor.addEventListener('contextmenu',show);
    anchor.addEventListener('keydown',e=>{if(e.key==='ContextMenu'||(e.shiftKey&&e.key==='F10'))show(e);});
  }
  function auxiliaryWebLink(e){
    const anchor=e.target.closest?.('.cprev-markdown a[href],.cside-msgs a[href]');
    if(anchor && /^https?:/i.test(anchor.getAttribute('href')))return open(e,{anchor,href:anchor.href});
  }
  document.addEventListener('contextmenu',auxiliaryWebLink);
  document.addEventListener('keydown',e=>{
    if(e.key!=='ContextMenu' && !(e.shiftKey&&e.key==='F10'))return;
    if(auxiliaryWebLink(e))return;
    const anchor=e.target.closest?.('.cside-msgs a[data-result-key],.cside-msgs a[data-file-href]');
    if(isDesktop()&&anchor){
      e.preventDefault();
      anchor.dispatchEvent(new MouseEvent('contextmenu',{bubbles:true,cancelable:true}));
    }
  });
  document.addEventListener('pointerdown',e=>{if(active&&!active.panel.contains(e.target))close();},true);
  document.addEventListener('wheel',e=>{if(active&&!active.panel.contains(e.target))close();},{capture:true,passive:true});
  document.addEventListener('scroll',e=>{
    if(!active||active.panel.contains(e.target))return;
    // Focus can dispatch a queued scroll from before the context menu opened.
    const now=active.anchor.getBoundingClientRect();
    if(now.left!==active.rect.left||now.top!==active.rect.top)close();
  },true);
  addEventListener('blur',()=>close());addEventListener('resize',()=>close());
  window.consoleFileMenu={open,bind,close};
})();
