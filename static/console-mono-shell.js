/* Presentation adapter for the desktop console. The glass controller owns
   navigation, assistant switching and drawer geometry. */
(() => {
  const root = document.documentElement;
  const scope = 'html[data-console="1"][data-console-design="mono"]';
  let instance;

  let shellHooks = {};
  function visitRows(items, visit) {
    for (const c of items) {
      if (!c.group && c.app && c.id) visit(c.app + ':' + c.id, c);
      if (c.children) visitRows(c.children, visit);
    }
  }
  function updateWaiting(map, key, row) {
    if (row.status === 'waiting') map.set(key, row);
    else map.delete(key);
  }
  async function readWaiting(active) {
    const pending = new Map(), cursors = new Set();
    let cursor = '';
    do {
      const query = new URLSearchParams({app:'all', status:'waiting', flat:'1', limit:'100'});
      if (cursor) query.set('cursor',cursor);
      const page = await api('/api/chats?' + query, null, 20000);
      if (!active()) return;
      for (const c of page.items) {
        if (c.app && c.id && !c.group && c.status === 'waiting') pending.set(c.app+':'+c.id,c);
      }
      if (!page.has_more) break;
      cursor = page.next_cursor;
      if (!cursor || cursors.has(cursor)) throw Error('待办分页不完整');
      cursors.add(cursor);
    } while (cursor);
    return pending;
  }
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
    function navButton(label, icon, action, shortcut) {
      const button = el('button', 'mono-nav-button');
      button.type = 'button';
      button.append(Icons.el(icon, {size:16}), el('span','',label));
      if (shortcut) button.append(el('kbd','',shortcut));
      button.onclick = action;
      return button;
    }
    const nav = el('nav','mono-nav');
    nav.setAttribute('aria-label','对话导航');
    const newChat = sidebar.querySelector('header [aria-label="新建对话"]');
    nav.append(navButton('新对话','square-pen',()=>newChat?.click(),'Alt N'));
    const searchButton = navButton('搜索对话','search',()=>{
      if (window.deskFind?.open) return window.deskFind.open();
      if (getView() === 'projects') selectView('groups');
      const input = sidebar.querySelector('.conversation-search input');
      input?.focus();
      input?.select();
    },'Ctrl K');
    nav.append(searchButton);
    const panel = el('div','sheet popover');
    panel.id = 'monoWaitingPanel';
    panel.setAttribute('aria-label','等我处理');
    const waiting = el('div','box mono-waiting');
    panel.append(waiting);
    document.body.append(panel);
    const inbox = navButton('等我处理','list-checks',()=>{
      refreshWaiting(true);
      sync();
      openSheet(panel.id,inbox);
    });
    inbox.setAttribute('aria-haspopup','dialog');
    inbox.setAttribute('aria-controls',panel.id);
    const badge = el('span','mono-pending-count','0');
    const failedLabel = el('small','mono-failed-label','没发出去');
    failedLabel.hidden = true;
    inbox.append(failedLabel,badge);
    nav.append(inbox);
    const tabs = el('div','mono-view-tabs');
    const opened = el('button','','最近打开'), groups = el('button','','分组');
    function getView() {
      return window.deskViews?.get?.() ||
        (sidebar.querySelector('.console-view-switch button:last-child')?.getAttribute('aria-checked') === 'true' ? 'projects' : 'groups');
    }
    function selectView(view) {
      if (window.deskViews?.select) window.deskViews.select(view);
      else shellHooks.applySidebarView?.(view === 'projects' ? 'projects' : 'recent');
      schedule();
    }
    opened.onclick = () => selectView('opened');
    groups.onclick = () => selectView('groups');
    const filters = el('button','mono-filter-toggle');
    filters.title = '按助手筛选';
    filters.setAttribute('aria-label',filters.title);
    filters.append(Icons.el('list-filter',{size:16}));
    let showAgents = false;
    filters.onclick = () => { showAgents = !showAgents; sync(); };
    tabs.append(opened,groups,filters);
    agents.before(nav,tabs);
    const clear = el('button','mono-agent-clear','清除');
    clear.title = '清除助手筛选';
    clear.onclick = () => { showAgents = false; window.setConvApp('all'); };
    let waitingExpanded = false, failedExpanded = false;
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
      const view = getView();
      const summary = root.dataset.consoleSummary === '1';
      const compact = root.dataset.consoleRows === 'compact';
      menuBox.replaceChildren(el('div','console-menu-head','视图'));
      item('按分组看','menu',()=>selectView('groups'),view === 'groups');
      item('按文件夹看','folder',()=>selectView('projects'),view === 'projects');
      divider();
      item('显示摘要行','message-square-text',()=>{
        const value = summary ? '0' : '1';
        root.dataset.consoleSummary = value;
        try {localStorage.setItem('teleply.console.summary',value);} catch {}
        const input = document.querySelector('input[name=consoleSummary]');
        if (input) input.checked = !summary;
        renderConvs();
      },summary);
      const shortTitles = window.deskMemory?.enabled?.();
      item('本地短标题','pencil',()=>window.deskMemory?.setEnabled?.(!shortTitles),!!shortTitles);
      menuBox.lastElementChild.disabled = !window.deskMemory?.setEnabled;
      item('紧凑行高','sheet',()=>window.consoleDevice?.setRowHeight(compact ? 32 : 28),compact);
      divider();
      item('新建分组…','folder-plus',()=>window.consoleUI.openGroupDialog(null));
      if (typeof window.consoleUI?.collapseAllGroups === 'function')
        item('全部折叠','chevron-right',()=>window.consoleUI.collapseAllGroups());
      divider();
      item('列表排序和筛选…','list-filter',()=>window.listDisplayUI?.open(more));
      if(window.deskArrangement?.manual())item('恢复自动排序','refresh-cw',()=>window.deskArrangement.resetOrdering());
      const removed=window.deskArrangement?.removed().length;
      if(removed)item('已移除的对话 · '+removed,'messages-square',()=>window.deskArrangement.showRemoved());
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
    let frame, disposed = false, partial = false, complete = false, lastAttempt = 0;
    let known = new Map(), seen = new Map(), duringRequest = null, waitingSignature;
    async function refreshWaiting(userOpened = false) {
      if (disposed || duringRequest || document.hidden ||
          (!userOpened && window.workspaceUI?.canPoll?.() === false) ||
          Date.now() - lastAttempt < (userOpened ? 10000 : 60000)) return;
      duringRequest = new Map();
      lastAttempt = Date.now();
      try {
        const result = await readWaiting(()=>!disposed);
        if (disposed) return;
        // A reply can arrive after the list has already observed an answer or
        // another waiting turn. Apply changes observed during this request last.
        const loaded = typeof convItems === 'undefined' ? [] : convItems || [];
        visitRows(loaded,(key,row)=>{
          if (result.has(key) && row.updated > result.get(key).updated) updateWaiting(result,key,row);
        });
        duringRequest.forEach((row,key)=>updateWaiting(result,key,row));
        known = result;
        partial = false;
        complete = true;
      } catch {
        partial = true;
      } finally {
        duringRequest = null;
        if (!disposed) schedule();
      }
    }
    function refreshInBackground() { refreshWaiting(); }
    function refreshOnTimer() {
      refreshTimer = setTimeout(refreshOnTimer,60000);
      refreshInBackground();
    }
    let refreshTimer = setTimeout(refreshOnTimer,1000);
    document.addEventListener('visibilitychange', refreshInBackground);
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
      const filtered = selectedAgents().length > 0;
      filters.hidden = apps.length < 2 && !filtered;
      agents.hidden = filters.hidden || (!showAgents && !filtered);
      agents.classList.toggle('selected-only',filtered && !showAgents);
      filters.setAttribute('aria-expanded', String(showAgents && !filters.hidden));
      clear.hidden = !filtered;
      if (clear.parentNode !== agents) agents.append(clear);
      opened.disabled = !window.deskViews?.select;
      const view = getView();
      opened.setAttribute('aria-pressed',String(view === 'opened'));
      groups.setAttribute('aria-pressed',String(view === 'groups'));
      split.hidden = !window.consoleWall || !current;
      split.disabled = !candidates.size;
      split.title = candidates.size ? '选择要并排查看的对话' : '当前列表中没有其他可加入分屏的对话';
      syncWaiting(loaded);
    }
    function pendingTitle(c) { return window.deskMemory?.title?.(c) || c.title || '无标题对话'; }
    function syncWaiting(loaded) {
      const visible = new Map();
      visitRows(loaded,(key,row)=>{
        const state = JSON.stringify([row.status,row.updated,row.title]);
        visible.set(key,state);
        if (seen.get(key) === state) return;
        updateWaiting(known,key,row);
        duringRequest?.set(key,row);
      });
      seen = visible;
      const pending = [...known.values()].sort((a,b)=>b.updated-a.updated);
      const failed = [...new Map((window.workspaceUI?.failures?.() || []).map(f=>[f.rid,f])).values()];
      badge.textContent = String(pending.length + failed.length);
      badge.hidden = !pending.length && !failed.length;
      failedLabel.hidden = !failed.length;
      inbox.classList.toggle('has-failure', !!failed.length);
      inbox.title = failed.length ? failed.length+' 条消息没发出去' : '等我处理';
      inbox.setAttribute('aria-label','等我处理 '+badge.textContent+(failed.length ? '，'+inbox.title : ''));
      const signatureRows = JSON.stringify([pending.map(c=>[c.app,c.id,pendingTitle(c),c.updated]),failed,
        failed.map(f=>f.title || conversationTitle(loaded,f)),partial,complete,waitingExpanded,failedExpanded,
        Math.floor(Date.now()/60000)]);
      if (signatureRows === waitingSignature) return;
      waitingSignature = signatureRows;
      const focus = waiting.contains(document.activeElement) ? document.activeElement : null;
      const focusKey = focus?.closest('[data-rid]')?.dataset.rid;
      const activeKey = focus?.dataset.key;
      waiting.replaceChildren(el('div','mono-waiting-head','等我处理 · '+badge.textContent));
      if (partial) waiting.append(el('p','hint','全来源待办暂时无法更新，显示已知记录'));
      else if (!complete) waiting.append(el('p','hint','正在核对全来源待办…'));
      else if (!failed.length && !pending.length) waiting.append(el('p','hint','当前没有待处理事项'));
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
          closeSheet(panel.id);
          const r = await window.workspaceUI.focusFailure(item.rid);
          if (r === 'no_chat') toast('打不开原对话。这条可以点 × 清掉',true);
          if (r === 'no_bubble') toast('在原对话里没找到这条消息。这条可以点 × 清掉',true);
        };
        const dismiss = el('button','mono-waiting-dismiss','×');
        dismiss.type = 'button';
        dismiss.title = '清掉这条';
        dismiss.setAttribute('aria-label',dismiss.title);
        dismiss.onclick = () => {
          closeSheet(panel.id);
          window.workspaceUI.dismissRid(item.rid);
        };
        row.onkeydown = e => {
          if (e.isComposing || !['Delete','Backspace'].includes(e.key)) return;
          e.preventDefault();
          window.workspaceUI.dismissRid(item.rid);
          const neighbor = failed[index+1] || failed[index-1];
          requestAnimationFrame(() => {
            const button = neighbor && waiting.querySelector('[data-rid="'+CSS.escape(neighbor.rid)+'"] .mono-waiting-row');
            const next = button || waiting.querySelector('button');
            if (next) next.focus();
            else {
              closeSheet(panel.id);
              (document.getElementById('cvText')?.offsetParent ? document.getElementById('cvText') : inbox).focus();
            }
          });
        };
        container.append(row,dismiss);
        waiting.append(container);
      }
      if (!failedExpanded && failed.length > 3) {
        const more = el('button','mono-waiting-more','还有 '+(failed.length-3)+' 条没发出去');
        more.onclick = () => {
          failedExpanded = true;
          sync();
          waiting.querySelectorAll('.mono-waiting-failed .mono-waiting-row')[3]?.focus();
        };
        waiting.append(more);
      }
      for (const c of pending.slice(0,waitingExpanded ? pending.length : 4)) {
        const row = el('button','mono-waiting-row');
        row.dataset.key = c.app+':'+c.id;
        row.innerHTML = Agents.icon(c.app);
        row.append(el('span','mono-waiting-title',pendingTitle(c)),el('span','mono-waiting-when',ago(c.updated)));
        row.onclick = () => {
          closeSheet(panel.id);
          window.openConv(c);
          // The pending card's number keys listen on the main input: land there so 1-9 answer at once.
          document.getElementById('cvText')?.focus({preventScroll:true});
        };
        waiting.append(row);
      }
      if (!waitingExpanded && pending.length > 4) {
        const expand = el('button','mono-waiting-more','还有 '+(pending.length-4)+' 条');
        expand.onclick = () => {
          waitingExpanded = true;
          sync();
          waiting.querySelectorAll('.mono-waiting-row[data-key]')[4]?.focus();
        };
        waiting.append(expand);
      }
      if (focusKey) {
        const row = waiting.querySelector('[data-rid="'+CSS.escape(focusKey)+'"]');
        (row?.querySelector(focus.matches('.mono-waiting-dismiss') ? '.mono-waiting-dismiss' : '.mono-waiting-row') ||
          waiting.querySelector('button') || panel).focus();
      } else if (activeKey && focus.matches('.mono-waiting-row')) {
        (waiting.querySelector('[data-key="'+CSS.escape(activeKey)+'"]') || panel).focus();
      }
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
      disposed = true;
      clearTimeout(refreshTimer);
      document.removeEventListener("visibilitychange",refreshInBackground);
      closeSheet(panel.id);
      observer.disconnect();
      cancelAnimationFrame(frame);
      if (agentMenu.classList.contains('is-open')) closeSheet(agentMenu.id);
      if (menu.classList.contains('is-open')) closeSheet(menu.id);
      window.removeEventListener('teleply-theme-change',syncTheme);
      if(picker.classList.contains('is-open'))closeSheet(picker.id);
      [brand, agents, collapse, split, picker, more, menu, agentMenu, nav, tabs, panel, theme].forEach(n => n.remove());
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
