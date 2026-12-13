/* Only explicitly registered desktop settings appear in the console. */
(() => {
  const root=document.documentElement;
  let native=false, clientLink=null;
  const panes=new Map();
  const sections=[
    ['appearance','外观','M2 4h20v14H2zM7 22h10M12 18v4'],
    ['chat','对话','M3 4h18v13H9l-6 4zM7 9h10M7 13h6'],
    ['voice','语音','M9 6a3 3 0 0 1 6 0v6a3 3 0 0 1-6 0zM5 11a7 7 0 0 0 14 0M12 18v4'],
    ['diagnostics','诊断','M2 12h5l3-8 4 16 3-8h5']
  ];
  function nativeReady(){
    if(root.dataset.console!=='1'||root.dataset.embedded!=='1')return;
    native=true;
    root.dataset.nativeSettings='1';
    root.dataset.nativePicker='1';
    if(clientLink)clientLink.hidden=false;
  }
  function prepare(){
    const sheet=$('settingsSheet'),body=$('settingsBody');
    const rail=el('nav','desk-settings-nav');
    rail.setAttribute('aria-label','设置分类');
    const tabs=el('div','desk-tabs');
    tabs.setAttribute('role','tablist');
    tabs.setAttribute('aria-orientation','vertical');
    rail.append(tabs);
    const buttons=[];
    for(const [key,title,path] of sections){
      const b=el('button','desk-tab');
      b.type='button';
      b.setAttribute('role','tab');
      b.id='desk-tab-'+key;
      b.innerHTML='<svg viewBox="0 0 24 24" aria-hidden="true"><path d="'+path+'"/></svg>';
      b.append(el('span','',title));
      const pane=el('div','desk-settings-panel');
      pane.id='desk-page-'+key;
      pane.setAttribute('role','tabpanel');
      pane.setAttribute('aria-labelledby',b.id);
      b.setAttribute('aria-controls',pane.id);
      pane.append(el('h2','',title),el('div','desk-settings-content'));
      b.onclick=()=>select(b);
      b.hidden=true;
      panes.set(key,pane);buttons.push(b);tabs.append(b);body.append(pane);
    }
    function select(active){
      for(const b of buttons){
        const chosen=b===active;
        b.setAttribute('aria-selected',String(chosen));b.tabIndex=chosen?0:-1;
        $(b.getAttribute('aria-controls')).hidden=!chosen;
      }
      body.scrollTop=0;
    }
    tabs.onkeydown=e=>{
      if(!['ArrowUp','ArrowDown','ArrowLeft','ArrowRight','Home','End'].includes(e.key))return;
      const visible=buttons.filter(b=>!b.hidden);
      const i=visible.indexOf(document.activeElement);
      if(i===-1)return;
      e.preventDefault();
      const delta=['ArrowLeft','ArrowUp'].includes(e.key)?-1:1;
      const b=e.key==='Home'?visible[0]:e.key==='End'?visible.at(-1):visible[(i+delta+visible.length)%visible.length];
      select(b);b.focus();
    };
    clientLink=el('a','desk-client-link','客户端与账号');
    clientLink.href='agentremote-action://client-settings';
    clientLink.hidden=!native;
    clientLink.title='账号、开机启动、更新与绑定';
    clientLink.append(el('span','','↗'));
    clientLink.onclick=()=>closeSheet(sheet.id);
    rail.append(clientLink);
    sheet.querySelector('.box').insertBefore(rail,body);
    sheet.classList.add('desk-settings');
    select(buttons[0]);
  }
  function section(key){
    const pane=panes.get(key);
    $(pane.getAttribute('aria-labelledby')).hidden=false;
    return pane.lastElementChild;
  }
  function toggle(){
    if(root.dataset.console!=='1')return;
    if(overlays.at(-1)?.id==='settingsSheet'){closeSheet('settingsSheet');return;}
    if(document.querySelector('dialog[open]') || overlays.at(-1)?.id==='confirmSheet')return;
    if(overlays.length && $(overlays.at(-1).id)?.classList.contains('popover'))closeSheet(overlays.at(-1).id);
    openSheet('settingsSheet');
  }
  document.addEventListener('keydown',e=>{
    if(!e.isComposing&&!e.defaultPrevented&&e.ctrlKey&&!e.shiftKey&&!e.altKey&&e.key===','){
      e.preventDefault();toggle();
    }
  });
  function prepareAddMenu(id){
    const menu=$(id);
    for(const row of menu.querySelectorAll('[data-reference-kind="skill"]')){
      row.hidden=!cur || !(Agents.isLegacy(cur.app)?Agents.cardLayout(cur.app)!=='deepseek.v1':Agents.can(cur.app,'skills'));
    }
    for(const b of menu.querySelectorAll('.menu-row')){
      if(b.querySelector('svg'))continue;
      const key=({pickPhoneFiles:'file',newPhoneFiles:'file',pickPcFiles:'folder',newPcFiles:'folder',
        newChatRef:'chat',newSkillRef:'bookmark'})[b.id] ||
        ({chat:'chat',skill:'bookmark'})[b.dataset.referenceKind];
      if(key)b.insertAdjacentHTML('afterbegin',icon(key));
    }
  }
  prepare();
  window.consoleSettings={section,toggle,nativeReady,prepareAddMenu};
})();
