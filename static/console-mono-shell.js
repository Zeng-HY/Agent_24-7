/* Presentation adapter for the desktop console. The glass controller owns
   navigation, assistant switching and drawer geometry. */
(() => {
  const root = document.documentElement;
  const scope = 'html[data-console="1"][data-console-design="mono"]';
  let instance;

  let shellHooks = {};
  let waitingExpanded = false;
  let failedExpanded = false;
  function conversationTitle(items, target) {
    for (const item of items) {
      if (item.app === target.app && item.id === target.id && item.title) return item.title;
      if (item.children) {
        const title = conversationTitle(item.children, target);
        if (title) return title;
      }
    }
  }
  function preview(value, limit) {
    const chars = Array.from(value);
    return chars.length > limit ? chars.slice(0,limit).join('')+'…' : value;
  }
  function mount(hooks) {
    if (hooks && typeof hooks === 'object') shellHooks = hooks;
    if (!root.matches(scope)) return destroy();
    const sidebar = document.getElementById('consoleSidebar');
    const strip = document.getElementById('consoleAgentStrip');
    if (instance && instance.strip === strip) return instance.sync();
    destroy();
    const heading = sidebar?.querySelector('.app-heading');
    const navigation = document.querySelector('#consoleMain .cg-navigation');
    if (!strip || !heading || !navigation) return;

    const brand = document.createElement('span');
    brand.className = 'mono-brand-name';
    brand.append('遥应');
    const english = document.createElement('small');
    english.textContent = 'Teleply';
    brand.append(english);
    heading.prepend(brand);

    const collapse = document.createElement('button');
    collapse.type = 'button';
    collapse.className = 'console-head-btn mono-collapse';
    collapse.innerHTML = navigation.innerHTML;
    collapse.title = '收起导航';
    collapse.setAttribute('aria-label', collapse.title);
    collapse.setAttribute('aria-controls', sidebar.id);
    collapse.onclick = () => {
      if (root.dataset.cgDrawer === '1') document.querySelector('.cg-shade')?.click();
      else navigation.click();
      navigation.focus();
    };
    sidebar.querySelector('.console-head-actions')?.prepend(collapse);

    const agents = document.createElement('nav');
    agents.className = 'mono-agents';
    agents.setAttribute('aria-label', '按助手筛选');
    sidebar.querySelector('.console-view-bar').before(agents);
    const waiting = el('section','mono-waiting');
    waiting.setAttribute('aria-label','等你处理');
    agents.before(waiting);
    const more = el('button','console-head-btn');
    more.id = 'consoleViewMoreBtn';
    more.title = '视图和分组';
    more.setAttribute('aria-label', more.title);
    more.setAttribute('aria-haspopup','menu');
    more.innerHTML = Icons.svg('ellipsis',{size:16});
    sidebar.querySelector('.console-head-actions').append(more);
    const menu = el('div','sheet popover');
    menu.id = 'monoViewMenu';
    menu.setAttribute('aria-label',more.title);
    const menuBox = el('div','box');
    menu.append(menuBox);
    document.body.append(menu);
    const agentMenu = el('div','sheet popover');
    agentMenu.id = 'monoAgentMenu';
    agentMenu.setAttribute('aria-label','助手筛选');
    const agentBox = el('div','box');
    agentMenu.append(agentBox);
    document.body.append(agentMenu);
    function selectedAgents() {
      return !convApp || convApp === 'all' ? [] : convApp.split(',');
    }
    function applyAgents(ids) {
      const order = Agents.list().map(a => a.id);
      const next = order.filter(x => ids.includes(x));
      window.setConvApp(!next.length || next.length >= order.length ? 'all' : next.join(','));
    }
    function openAgentMenu(id, anchor) {
      agentBox.replaceChildren();
      const name = Agents.name(id);
      const selected = selectedAgents();
      function option(label, icon, disabled, action) {
        const button = el('button');
        button.append(Icons.el(icon,{size:16}), el('span','menu-label',label));
        button.disabled = disabled;
        button.onclick = () => { closeSheet(agentMenu.id); action(); };
        agentBox.append(button);
      }
      option('只看 '+name,'check',convApp === id,() => applyAgents([id]));
      // Take it out of what is on screen now: from [Codex, Claude], 不看 Claude leaves Codex alone
      // instead of bringing back every other agent. With only this one shown there is nothing to take out.
      option('不看 '+name,'x',convApp === id || (selected.length > 0 && !selected.includes(id)),
        () => applyAgents((selected.length ? selected : Agents.list().map(a => a.id)).filter(x => x !== id)));
      option('显示全部','list-checks',convApp === 'all',() => window.setConvApp('all'));
      openSheet(agentMenu.id, anchor);
    }
    function item(label, icon, action, pressed) {
      const button = el('button');
      button.append(Icons.el(icon,{size:16}), el('span','menu-label',label));
      if (pressed !== undefined) button.setAttribute('aria-pressed',String(pressed));
      button.onclick = () => { closeSheet(menu.id); action(); };
      menuBox.append(button);
    }
    const divider = () => menuBox.append(el('div','agent-switch-divider'));
    more.onclick = () => {
      const views = sidebar.querySelectorAll('.console-view-switch button');
      const summary = root.dataset.consoleSummary === '1';
      const compact = root.dataset.consoleRows === 'compact';
      menuBox.replaceChildren(el('div','console-menu-head','视图'));
      item('按分组看','menu',()=>shellHooks.applySidebarView?.('recent'),views[0]?.getAttribute('aria-checked') === 'true');
      item('按文件夹看','folder',()=>shellHooks.applySidebarView?.('projects'),views[1]?.getAttribute('aria-checked') === 'true');
      divider();
      item('显示摘要行','message-square-text',()=>{
        const value = summary ? '0' : '1';
        root.dataset.consoleSummary = value;
        try {localStorage.setItem('teleply.console.summary',value);} catch {}
        const input = document.querySelector('input[name=consoleSummary]');
        if (input) input.checked = !summary;
        renderConvs();
      },summary);
      item('紧凑行高','sheet',()=>window.consoleDevice?.setRowHeight(compact ? 32 : 28),compact);
      divider();
      item('新建分组…','folder-plus',()=>window.consoleUI.openGroupDialog(null));
      if (typeof window.consoleUI?.collapseAllGroups === 'function')
        item('全部折叠','chevron-right',()=>window.consoleUI.collapseAllGroups());
      divider();
      item('列表排序和筛选…','list-filter',()=>window.listDisplayUI?.open(more));
      openSheet(menu.id,more);
    };
    let agentSignature;
    const theme = document.createElement('button');
    theme.type = 'button';
    theme.className = 'icon-btn mono-theme';
    theme.innerHTML = Icons.svg('sun-moon', {size: null});
    function syncTheme() {
      theme.title = root.dataset.theme === 'dark' ? '切换浅色' : '切换深色';
      theme.setAttribute('aria-label',theme.title);
    }
    syncTheme();
    theme.onclick = () => window.TeleplyTheme.set(root.dataset.theme === 'dark' ? 'light' : 'dark');
    window.addEventListener('teleply-theme-change',syncTheme);
    sidebar.querySelector('.console-foot-actions')?.prepend(theme);
    const split = document.createElement('button');
    split.type='button';
    split.setAttribute('aria-label','分屏');
    split.setAttribute('aria-haspopup','dialog');
    split.className = 'mono-split';
    split.title = '选择要并排查看的对话';
    split.innerHTML = Icons.svg('columns-2', {size: null}) + '<span>分屏</span>';
    const picker = el('div','sheet popover');
    picker.id='monoSplitPicker';
    picker.setAttribute('aria-label',split.title);
    const box=el('div','box'), search=el('input'), rows=el('div','mono-split-list');
    search.type='search';
    search.placeholder='搜索已载入的对话';
    search.setAttribute('aria-label',search.placeholder);
    box.append(search,rows);
    picker.append(box);
    document.body.append(picker);
    let candidates = new Map();
    function drawCandidates(){
      const query=search.value.trim().toLowerCase();
      const fragment=document.createDocumentFragment();
      for(const c of candidates.values()){
        const title=c.title || '无标题对话', appName=Agents.name(c.app);
        if(![title,appName,c.folder||''].join(' ').toLowerCase().includes(query))continue;
        const b=el('button','mono-split-item');
        b.type='button';
        b.title=[title,appName,c.cwd||c.folder].filter(Boolean).join(' · ');
        b.innerHTML=Agents.icon(c.app);
        b.append(el('span','',title));
        b.onclick=()=>{closeSheet(picker.id);window.consoleWall?.add(c);};
        fragment.append(b);
      }
      if(!fragment.childElementCount)fragment.append(el('p','hint','没有匹配的对话'));
      rows.replaceChildren(fragment);
    }
    search.oninput=drawCandidates;
    search.onkeydown=e=>{
      if(e.key==='Enter' && !e.isComposing && e.keyCode!==229){
        e.preventDefault();rows.querySelector('button')?.click();
      }
    };
    split.onclick=()=>{
      search.value='';drawCandidates();
      openSheet(picker.id,split);
      requestAnimationFrame(()=>{if(picker.classList.contains('is-open'))search.focus({preventScroll:true});});
    };
    document.querySelector('#convView .cv-console-tools')?.append(split);
    let frame;
    function sync() {
      const loaded = typeof convItems === 'undefined' ? [] : convItems || [];
      const current = typeof cur === 'undefined' ? null : cur;
      candidates = new Map();
      const counts = new Map();
      for (const item of loaded) {
        if (!item?.app || !item.id || item.group) continue;
        const count = counts.get(item.app) || {total:0, running:0, waiting:0};
        count.total++;
        if (item.status === 'running') count.running++;
        if (item.status === 'waiting') count.waiting++;
        counts.set(item.app, count);
        if (item.id !== current?.id || item.app !== current?.app) candidates.set(item.app + ':' + item.id, item);
      }
      const apps = Agents.list();
      const signature = JSON.stringify([convApp,apps.map(({id})=>[id,Agents.name(id),counts.get(id)])]);
      if (signature !== agentSignature) {
        agentSignature = signature;
        agents.replaceChildren(...apps.map(({id})=>{
          const {running,waiting,total} = counts.get(id) || {running:0,waiting:0,total:0};
          const name = Agents.name(id);
          const button = el('button','mono-agent');
          button.dataset.app = id;
          button.innerHTML = Agents.icon(id);
          const count = el('span','mono-agent-count',String(running));
          count.hidden = !running;
          button.append(count);
          button.title = [name,running && running+' 个运行中',waiting && waiting+' 个等你处理','已载入 '+total+' 个对话','点一下加入或移出筛选，右键可只看或不看它'].filter(Boolean).join(' · ');
          button.setAttribute('aria-label',name);
          button.setAttribute('aria-pressed',String(selectedAgents().includes(id)));
          button.onclick = () => {
            const now = selectedAgents();
            applyAgents(!now.length ? [id] : now.includes(id) ? now.filter(x => x !== id) : [...now, id]);
          };
          button.oncontextmenu = e => { e.preventDefault(); openAgentMenu(id, button); };
          button.onkeydown = e => {
            if (e.key === 'ContextMenu' || (e.shiftKey && e.key === 'F10')) {
              e.preventDefault();
              openAgentMenu(id, button);
            }
          };
          return button;
        }));
      }
      agents.hidden = apps.length < 2; // One agent: a one-button filter changes nothing.
      const pending = loaded.filter(c=>!c.group && c.status === 'waiting').sort((a,b)=>b.updated-a.updated);
      const failed = window.workspaceUI?.failures?.() || [];
      waiting.hidden = !pending.length && !failed.length;
      waiting.replaceChildren(el('div','mono-waiting-head','等你处理 · '+(pending.length+failed.length)));
      for (const [index,item] of failed.slice(0,failedExpanded ? failed.length : 3).entries()) {
        const container = el('div','mono-waiting-item mono-waiting-failed');
        container.dataset.rid = item.rid;
        const row = el('button','mono-waiting-row');
        const title = item.title || conversationTitle(loaded,item) || '找不到原对话';
        const message = item.text.replace(/\s+/g,' ').trim();
        const chars = Array.from(item.text);
        const date = new Date(item.started);
        const when = date.toDateString() === new Date().toDateString()
          ? date.toTimeString().slice(0,5) : (date.getMonth()+1)+'月'+date.getDate()+'日';
        row.title = title+'：'+chars.slice(0,80).join('');
        row.setAttribute('aria-label','没发出去的消息，在「'+title+'」：'+chars.slice(0,40).join(''));
        row.append(el('span','mono-waiting-mark','!'));
        row.insertAdjacentHTML('beforeend',Agents.icon(item.app));
        row.append(el('span','mono-waiting-title',preview(message,16)||'（只有图片或附件）'),
          el('span','mono-waiting-when',when),el('span','mono-waiting-conv','没发出去 · '+preview(title,12)));
        row.onclick = async () => {
          const r = await window.workspaceUI.focusFailure(item.rid);
          if (r === 'no_chat') toast('打不开原对话。这条可以点 × 清掉',true);
          if (r === 'no_bubble') toast('在原对话里没找到这条消息。这条可以点 × 清掉',true);
        };
        const dismiss = el('button','mono-waiting-dismiss','×');
        dismiss.type = 'button';
        dismiss.title = '清掉这条';
        dismiss.setAttribute('aria-label',dismiss.title);
        dismiss.onclick = () => window.workspaceUI.dismissRid(item.rid);
        row.onkeydown = e => {
          if (e.isComposing || !['Delete','Backspace'].includes(e.key)) return;
          e.preventDefault();
          dismiss.onclick();
          const neighbor = failed[index+1] || failed[index-1];
          requestAnimationFrame(() => {
            const button = neighbor && waiting.querySelector('[data-rid="'+CSS.escape(neighbor.rid)+'"] .mono-waiting-row');
            (button || document.getElementById('cvText')).focus();
          });
        };
        container.append(row,dismiss);
        waiting.append(container);
      }
      if (!failedExpanded && failed.length > 3) {
        const more = el('button','mono-waiting-more','还有 '+(failed.length-3)+' 条没发出去');
        more.onclick = () => {failedExpanded = true; sync();};
        waiting.append(more);
      }
      for (const c of pending.slice(0,waitingExpanded ? pending.length : 4)) {
        const row = el('button','mono-waiting-row');
        row.dataset.key = c.app+':'+c.id;
        row.innerHTML = Agents.icon(c.app);
        row.append(el('span','mono-waiting-title',c.title || '无标题对话'),el('span','mono-waiting-when',ago(c.updated)));
        row.onclick = () => {
          window.openConv(c);
          // The pending card's number keys listen on the main input: land there so 1-9 answer at once.
          document.getElementById('cvText')?.focus({preventScroll:true});
        };
        waiting.append(row);
      }
      if (!waitingExpanded && pending.length > 4) {
        const expand = el('button','mono-waiting-more','还有 '+(pending.length-4)+' 条');
        expand.onclick = () => {waitingExpanded = true; sync();};
        waiting.append(expand);
      }
      split.hidden = !window.consoleWall || !current;
      split.disabled = !candidates.size;
      split.title = candidates.size ? '选择要并排查看的对话' : '当前列表中没有其他可加入分屏的对话';

    }
    function schedule() {
      if (!frame) frame = requestAnimationFrame(() => { frame = 0; sync(); });
    }
    window.addEventListener("teleply-outbox-changed",schedule);
    const observer = new MutationObserver(schedule);
    observer.observe(strip, {childList:true});
    observer.observe(root, {attributes:true, attributeFilter:['data-console-stage']});
    const newApps = document.querySelector('#newSheet .new-apps');
    if (newApps) observer.observe(newApps, {attributes:true, subtree:true, attributeFilter:['aria-checked']});
    instance = {strip, sync, dispose() {
      window.removeEventListener("teleply-outbox-changed",schedule);
      observer.disconnect();
      cancelAnimationFrame(frame);
      if (agentMenu.classList.contains('is-open')) closeSheet(agentMenu.id);
      if (menu.classList.contains('is-open')) closeSheet(menu.id);
      window.removeEventListener('teleply-theme-change',syncTheme);
      if(picker.classList.contains('is-open'))closeSheet(picker.id);
      [brand, agents, collapse, split, picker, more, menu, agentMenu, waiting, theme].forEach(n => n.remove());
    }};
    sync();
  }
  function destroy() { instance?.dispose(); instance = null; }
  window.consoleMonoShell = {mount, sync() {
    if (!root.matches(scope)) destroy();
    else if (instance?.strip && instance.strip === document.getElementById('consoleAgentStrip')) instance.sync();
    else mount();
  }, destroy};
})();
