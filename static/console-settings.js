/* Desktop settings share controls with the workbench. Account changes stay in the native client. */
(() => {
  const root=document.documentElement, panes=new Map(), buttons=[];
  let native=false, binding=null, accountButton, profileMenu, clientLink, filter, noResults;
  const icon=(key,size=17)=>Icons.el(key,{size});
  const mono=()=>root.dataset.consoleDesign==='mono';
  const deviceName=()=>window.MACHINE?.name || '本机';
  const localNameKey='teleply.desktop.localDisplayName';
  let localName='';
  try {localName=(localStorage.getItem(localNameKey)||'').trim().slice(0,24);} catch {}
  const profileName=()=>localName || (native?'账号与设备':'本机与设置');
  const sections=[
    ['device','账号与设备','monitor-smartphone','查看这台电脑的绑定信息和当前版本。'],
    ['appearance','外观','sun-moon','调整中控台的颜色、样式和动态效果。'],
    ['chat','对话','message-square-text','管理对话列表、归档和助手协作。'],
    ['voice','语音','mic','调整语音输入和常用词。'],
    ['diagnostics','诊断','activity','查看本机状态，排查输入和连接问题。'],
    ['keys','键盘快捷键','list-checks','当前中控台支持的快捷键。']
  ];
  const hotkeys=[
    ['查找对话','Ctrl K'],['新建对话','Alt N'],['打开或关闭设置','Ctrl ,'],
    ['返回上一条对话','Alt ←',true],['前进到下一条对话','Alt →',true],
    ['打开侧边对话','Alt S'],['预览项目文件','Alt P'],['选择随消息附带的挂靠','Alt L'],
    ['上移或下移选中的普通对话','Alt ↑/↓'],['将对话挂靠到另一条下','Shift 拖动'],
    ['新建时选择助手','Alt 1–9'],['关闭当前弹层','Esc']
  ];
  function keycaps(combo) {
    const wrap=el('span','desk-keys');
    for(const part of combo.split(' '))wrap.append(el('kbd','',part));
    return wrap;
  }
  function avatar(){
    const circle=el('span','desk-avatar');
    if(localName){
      const initial=Array.from(localName)[0];
      circle.append(el('span','',initial.toUpperCase()));
      circle.setAttribute('aria-hidden','true');
      return circle;
    }
    circle.append(icon('profile'));
    return circle;
  }
  function nativeReady(data){
    if(root.dataset.console!=='1'||root.dataset.embedded!=='1')return;
    native=true;
    root.dataset.nativeSettings='1';
    root.dataset.nativePicker='1';
    setDevice(data);
  }
  function setDevice(data){
    if(data && typeof data.bound==='boolean'){
      const site=({cn:'中国大陆',global:'海外'})[data.site] || '自定义';
      binding={bound:data.bound,site};
    }
    if(clientLink)clientLink.hidden=!native;
    const text=native && binding ? (binding.bound?'已绑定':'未绑定')+' · '+binding.site : '本机模式';
    if(accountButton){
      accountButton.querySelector('.desk-profile-name').textContent=profileName();
      accountButton.setAttribute('aria-label',profileName()+'，'+text);
    }
    if($('deskAccountState'))$('deskAccountState').textContent=text;
    if($('deskManage'))$('deskManage').hidden=!(native && binding?.bound);
    if($('deskClientSettings'))$('deskClientSettings').hidden=!native;
    if($('deskDeviceNote'))$('deskDeviceNote').hidden=native;
    if($('deskDeviceName'))$('deskDeviceName').textContent=deviceName();
  }
  function nativeLink(label,target){
    const link=el('a','desk-native',label);
    link.href='agentremote-action://'+target;
    link.append(icon('external-link',14));
    link.onclick=()=>{closeSheet('deskAccountMenu');closeSheet('settingsSheet');};
    return link;
  }
  function mountAccount(foot,dot,status){
    if(!accountButton){
      accountButton=el('button','desk-profile');
      accountButton.id='deskProfile';
      accountButton.type='button';
      accountButton.setAttribute('aria-haspopup','dialog');
      accountButton.setAttribute('aria-controls','deskAccountMenu');
      const badge=avatar(),text=el('span','desk-profile-text');
      text.append(el('span','desk-profile-name','账号与设备'));
      accountButton.append(badge,text,icon('chevron-down',14));
      profileMenu=el('div','sheet popover');
      profileMenu.id='deskAccountMenu';
      profileMenu.setAttribute('aria-label','账号与设置');
      profileMenu.append(el('div','box'));
      document.body.append(profileMenu);
      accountButton.onclick=()=>{
        const box=profileMenu.firstElementChild;
        const header=el('div','desk-profile-heading');
        const labels=el('div');
        labels.append(el('strong','',localName || deviceName()),el('small','',$('deskAccountState').textContent));
        header.append(avatar(),labels);
        box.replaceChildren(header);
        for(const [id,label,name,keys] of [['device','账号与设备','monitor-smartphone'],['appearance','外观','sun-moon'],
            ['keys','键盘快捷键','list-checks'],['settings','设置','settings','Ctrl ,']]){
          const button=el('button','desk-account-item');
          button.type='button';
          button.append(icon(name),el('span','',label));
          if(keys)button.append(keycaps(keys));
          button.onclick=()=>{closeSheet(profileMenu.id);open(id==='settings'?'appearance':id);};
          box.append(button);
        }
        if(native && binding?.bound)box.append(nativeLink('管理遥应账号','client-account'));
        openSheet(profileMenu.id,accountButton);
      };
      profileMenu.onkeydown=e=>{
        if(!['ArrowUp','ArrowDown','Home','End'].includes(e.key))return;
        const rows=[...profileMenu.querySelectorAll('button,a')];
        const i=rows.indexOf(document.activeElement);
        e.preventDefault();
        const n=e.key==='Home'?0:e.key==='End'?rows.length-1:e.key==='ArrowDown'?(i+1)%rows.length:(i<=0?rows.length:i)-1;
        rows[n]?.focus();
      };
    }
    accountButton.querySelector('.desk-avatar').append(dot);
    accountButton.querySelector('.desk-profile-text').append(status);
    foot.prepend(accountButton);
    setDevice();
  }
  function select(active){
    for(const b of buttons){
      const chosen=b===active;
      b.setAttribute('aria-selected',String(chosen));b.tabIndex=chosen?0:-1;
      $(b.getAttribute('aria-controls')).hidden=!chosen;
    }
    $('settingsBody').scrollTop=0;
  }
  function section(key){
    const pane=panes.get(key);
    const tab=$(pane.getAttribute('aria-labelledby'));
    tab.dataset.available='1';
    tab.hidden=false;
    return pane.lastElementChild;
  }
  function search(){
    const q=filter.value.toLowerCase().replace(/[+\s]+/g,'');
    for(const b of buttons){
      const contents=$(b.getAttribute('aria-controls')).textContent.toLowerCase().replace(/\s+/g,'');
      b.hidden=!b.dataset.available || (!!q && !contents.includes(q));
    }
    const first=buttons.find(b=>!b.hidden);
    noResults.hidden=!!first;
    const active=buttons.find(b=>b.getAttribute('aria-selected')==='true');
    if(!first||active?.hidden||q)select(first);
    else if(!active)select($('desk-tab-appearance'));
  }
  function beforeOpen(){
    if(!filter)return;
    filter.value='';
    $('deskOrderReset').hidden=!window.deskArrangement?.manual();
    setDevice();
    const compact=$('deskCompact'),titles=$('deskLocalTitles');
    if(compact)compact.checked=root.dataset.consoleRows==='compact';
    if(titles)titles.checked=window.deskMemory?.enabled?.()!==false;
    search();
  }
  function open(key){
    if(overlays.some(o=>o.id==='settingsSheet'))return;
    beforeOpen();
    if(key)select($('desk-tab-'+key));
    openSheet('settingsSheet');
  }
  function preference(id,label,desc,apply){
    const row=el('label','console-preference desk-advanced');
    const text=el('span');
    text.append(el('span','',label),el('small','',desc));
    const toggle=el('input');
    toggle.type='checkbox';toggle.id=id;
    toggle.setAttribute('aria-label',label);
    toggle.onchange=()=>apply(toggle.checked);
    row.append(text,toggle);
    return row;
  }
  function prepare(){
    const sheet=$('settingsSheet'),body=$('settingsBody');
    const rail=el('nav','desk-settings-nav');
    rail.setAttribute('aria-label','设置分类');
    const back=el('button','desk-settings-back');
    back.append(icon('arrow-left'),el('span','','返回对话'));
    back.onclick=()=>closeSheet(sheet.id);
    const field=el('label','desk-setting-search');
    filter=el('input');filter.type='search';filter.placeholder='搜索设置';
    filter.setAttribute('aria-label','搜索设置');
    filter.autocomplete='off';
    field.append(icon('search',15),filter);
    filter.oninput=e=>{if(!e.isComposing)search();};
    filter.oncompositionend=search;
    filter.onkeydown=e=>{
      if(e.isComposing)return;
      if(['Enter','ArrowDown'].includes(e.key)){
        e.preventDefault();buttons.find(b=>!b.hidden&&b.tabIndex===0)?.focus();
      }
    };
    noResults=el('div','desk-no-result','没有匹配的设置');
    noResults.hidden=true;noResults.setAttribute('role','status');
    const tabs=el('div','desk-tabs');
    tabs.setAttribute('role','tablist');
    tabs.setAttribute('aria-orientation','vertical');
    rail.append(back,field,tabs,noResults);
    for(const [key,title,name,desc] of sections){
      const b=el('button','desk-tab');
      b.type='button';b.setAttribute('role','tab');b.id='desk-tab-'+key;
      b.append(icon(name),el('span','',title));
      const pane=el('div','desk-settings-panel');
      pane.id='desk-page-'+key;pane.setAttribute('role','tabpanel');
      pane.setAttribute('aria-labelledby',b.id);b.setAttribute('aria-controls',pane.id);
      pane.append(el('h2','',title),el('p','desk-pane-note',desc),el('div','desk-settings-content'));
      b.onclick=()=>select(b);b.hidden=true;
      panes.set(key,pane);buttons.push(b);tabs.append(b);body.append(pane);
    }
    tabs.onkeydown=e=>{
      if(!['ArrowUp','ArrowDown','ArrowLeft','ArrowRight','Home','End'].includes(e.key))return;
      const visible=buttons.filter(b=>!b.hidden);
      const i=visible.indexOf(document.activeElement);if(i===-1)return;
      e.preventDefault();
      const delta=['ArrowLeft','ArrowUp'].includes(e.key)?-1:1;
      const b=e.key==='Home'?visible[0]:e.key==='End'?visible.at(-1):visible[(i+delta+visible.length)%visible.length];
      select(b);b.focus();
    };
    clientLink=nativeLink('客户端设置','client-settings');
    clientLink.classList.add('desk-client-link');clientLink.hidden=!native;
    clientLink.title='开机启动、更新与绑定';
    rail.append(clientLink);
    sheet.querySelector('.box').insertBefore(rail,body);
    sheet.classList.add('desk-settings');
    const device=section('device');
    const identity=el('div','desk-info-row desk-naming');
    const explain=el('label','');
    explain.htmlFor='deskDisplayName';
    explain.append(el('span','','本机显示名'), el('small','','用于左下角菜单，仅保存在本机。'));
    const alias=el('input');alias.maxLength=24;alias.id='deskDisplayName';alias.autocomplete='off';
    alias.placeholder='未设置';alias.value=localName;alias.setAttribute('aria-label','本机显示名');
    alias.onchange=()=>{
      localName=alias.value.trim();alias.value=localName;
      try{
        if(localName)localStorage.setItem(localNameKey,localName);
        else localStorage.removeItem(localNameKey);
      }catch{toast('本机未能保存显示名，本次打开期间有效');}
      if(accountButton){
        const current=accountButton.querySelector('.desk-avatar'),next=avatar();
        const dot=current.querySelector('#serviceDot');
        if(dot)next.append(dot);
        current.replaceWith(next);
      }
      setDevice();
    };
    alias.onkeydown=e=>{if(e.key==='Enter' && !e.isComposing){e.preventDefault();alias.blur();}};
    identity.append(explain,alias);
    device.append(identity);
    for(const [title,id,value] of [['电脑名称','deskDeviceName',deviceName()],['账号绑定','deskAccountState','本机模式'],
      ['遥应版本','deskDeviceVersion',window.MACHINE?.version||'本机版本']]){
      const row=el('div','desk-info-row'),text=el('span','',value);
      text.id=id;row.append(el('span','',title),text);device.append(row);
    }
    const manage=nativeLink('管理遥应账号','client-account');
    manage.id='deskManage';
    const client=nativeLink('开机启动、检查更新与绑定','client-settings');
    client.id='deskClientSettings';
    const note=el('p','setting-note','在遥应桌面客户端里可管理绑定和账号。');
    note.id='deskDeviceNote';device.append(manage,client,note);
    section('chat').append(preference('deskLocalTitles','本地短标题','仅简化这台电脑上的显示，仍可搜索原题。',value=>window.deskMemory?.setEnabled?.(value)),
      preference('deskCompact','紧凑行高','缩小侧栏的对话间距，在同一屏显示更多内容。',value=>window.consoleDevice?.setRowHeight(value?28:32)));
    const removed=el('button','setting-row','已移除的对话');
    removed.id='deskRestoreList';
    removed.type='button';
    removed.append(icon('chevron-right',15));
    removed.onclick=()=>window.deskArrangement?.showRemoved();
    const reset=el('button','setting-row','恢复侧栏自动排序');
    reset.id='deskOrderReset';reset.type='button';
    reset.onclick=()=>{closeSheet(sheet.id);window.deskArrangement?.resetOrdering();};
    section('chat').append(removed,reset);
    const keys=section('keys');
    for(const [name,combo,onlyMono] of hotkeys){
      const row=el('div','desk-info-row'+(onlyMono?' desk-advanced':''));
      row.append(el('span','',name),keycaps(combo));keys.append(row);
    }
    setDevice();select($('desk-tab-appearance'));
  }
  function toggle(){
    if(root.dataset.console!=='1')return;
    if(overlays.at(-1)?.id==='settingsSheet'){closeSheet('settingsSheet');return;}
    if(document.querySelector('dialog[open]') || overlays.at(-1)?.id==='confirmSheet')return;
    if(overlays.length && $(overlays.at(-1).id)?.classList.contains('popover'))closeSheet(overlays.at(-1).id);
    open();
  }
  document.addEventListener('keydown',e=>{
    if(!e.isComposing&&!e.defaultPrevented&&e.ctrlKey&&!e.shiftKey&&!e.altKey&&e.key===','){
      e.preventDefault();toggle();
    }
  });
  // One floating hint per workbench. Native title text is restored when a control loses focus.
  function prepareHints(){
    const known=[
      ['.desk-arrows button:first-child','返回上一条对话','Alt ←'],
      ['.desk-arrows button:last-child','前进到下一条对话','Alt →'],
      ['.mono-nav-button:first-child','新建对话','Alt N'],
      ['.mono-nav-button:nth-child(2)','跨助手查找对话','Ctrl K'],
      ['#linkedChipWrap button','选择随消息附带的挂靠','Alt L'],
      ['#cvOpenSideChat','在右栏开启侧边对话','Alt S'],
      ['#cvPreviewProjectDir','预览项目文件','Alt P'],
      ['#consoleSidebar [aria-label="设置"]','打开设置','Ctrl ,'],
      ['#deskProfile','账号、设置和快捷键'],
      ['#consoleViewMoreBtn','视图、分组与列表选项'],
      ['.mono-filter-toggle','按助手筛选对话'],
      ['.mono-collapse','收起侧栏'],['.cg-navigation','展开侧栏'],
      ['#cvAgentSwitch','在当前目录切换助手'],
      ['#cvBranchesPill','查看挂靠和侧边对话'],
      ['.console-row-more','对话操作与分组'],
      ['.mono-split','选择对话并排查看'],
      ['.desk-settings-back','返回对话','Esc']
    ];
    const hint=el('div','desk-hint');
    hint.id='deskHint';hint.hidden=true;hint.setAttribute('role','tooltip');
    document.body.append(hint);
    let timer,owner,oldTitle,described;
    let lastStrip=null, warmUntil=0;
    const strip=b=>b?.closest('.cv-top,.console-foot-actions,.console-side-foot,.mono-nav,.mono-agents,.console-head-actions,.cv-row,.new-composer,.code-head,.message-actions');
    function leave(){
      if(owner&&!hint.hidden){
        lastStrip=strip(owner);
        warmUntil=performance.now()+450;
      }
      hide();
    }
    function cancel(){
      lastStrip=null;warmUntil=0;hide();
    }
    function hide(){
      clearTimeout(timer);
      if(owner){
        if(oldTitle&&!owner.hasAttribute('title'))owner.title=oldTitle;
        if(owner.getAttribute('aria-describedby')===hint.id){
          if(described)owner.setAttribute('aria-describedby',described);
          else owner.removeAttribute('aria-describedby');
        }
      }
      owner=null;hint.hidden=true;
    }
    function show(e){
      if(!mono()||e.pointerType==='touch'||e.buttons){hide();return;}
      const b=e.target.closest?.('button,a.desk-native');
      if(b && b===owner)return;
      hide();
      if(!b || (e.type==='focusin'&&!b.matches(':focus-visible')) ||
        !b.closest('#consoleSidebar,#convView,#newSheet,#settingsSheet'))return;
      const entry=known.find(([selector])=>b.matches(selector));
      if(!entry && !b.matches('.icon-btn,.tp-icon-button,.code-copy,.code-lines,.mono-theme,.mono-agent,[data-icon],.desk-native,.message-actions button'))return;
      const text=entry?.[1] || b.getAttribute('aria-label') || b.title;
      if(!text||text.length>60)return;
      owner=b;oldTitle=b.getAttribute('title');described=b.getAttribute('aria-describedby');
      if(oldTitle)b.removeAttribute('title');
      const follow=e.type==='pointerover' && lastStrip && lastStrip===strip(b) && performance.now()<warmUntil;
      function reveal(){
        if(!b.isConnected||b.closest('[inert]')||!b.offsetWidth||
          !(b.matches(':hover')||b.matches(':focus-visible'))){hide();return;}
        hint.replaceChildren(el('span','',text));
        if(entry?.[2])hint.append(keycaps(entry[2]));
        if(!described)b.setAttribute('aria-describedby',hint.id);
        hint.hidden=false;
        const r=b.getBoundingClientRect(),w=hint.offsetWidth,h=hint.offsetHeight;
        const y=r.bottom+h+15>innerHeight?r.top-h-7:r.bottom+7;
        hint.style.left=Math.max(8,Math.min(innerWidth-w-8,r.left+(r.width-w)/2))+'px';
        hint.style.top=Math.max(6,y)+'px';
      }
      // Wait for intent once. Scanning neighbors in the same toolbar should
      // not cost a whole tooltip delay for every icon.
      if(follow)reveal();
      else timer=setTimeout(reveal,e.type==='focusin'?260:360);
    }
    document.addEventListener('pointerover',show);
    document.addEventListener('pointerout',e=>{if(owner&&!owner.contains(e.relatedTarget))leave();});
    document.addEventListener('focusin',show);
    document.addEventListener('focusout',e=>{if(owner?.contains(e.target))hide();},true);
    document.addEventListener('scroll',e=>{if(owner && (e.target===document || e.target.contains?.(owner)))cancel();},true);
    for(const type of ['pointerdown','keydown','visibilitychange'])document.addEventListener(type,cancel,true);
    window.addEventListener('blur',cancel);window.addEventListener('resize',cancel);
  }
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
  prepare();prepareHints();
  window.consoleSettings={section,toggle,nativeReady,setDevice,prepareAddMenu,beforeOpen,mountAccount};
})();
