/* Presentation adapter for the desktop console. The glass controller owns
   navigation, assistant switching and drawer geometry. */
(() => {
  const root = document.documentElement;
  const scope = 'html[data-console="1"][data-console-design="mono"]';
  let instance;

  function mount() {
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
    agents.setAttribute('aria-label', '切换助手');
    sidebar.querySelector('.console-view-bar').before(agents);
    // Filtering the existing conversation list and switching assistants are
    // separate actions. Only show the multi-selection chips on demand.
    const filters = sidebar.querySelector('.console-filter-stack');
    const chipList = filters.querySelector('.chips');
    const filter = document.createElement('button');
    filter.type = 'button';
    filter.className = 'mono-filter';
    filter.title = '筛选对话来源';
    filter.setAttribute('aria-label',filter.title);
    filter.innerHTML = '<svg viewBox="0 0 16 16" width="16" height="16" fill="none" stroke="currentColor" stroke-linecap="round" stroke-width="1.4" aria-hidden="true"><path d="M1.5 4h13M4 8h8M6.5 12h3"/></svg>';
    function toggleFilter(open) {
      filters.classList.toggle('show-app-filters',open);
      filter.setAttribute('aria-expanded',String(open));
    }
    toggleFilter(false);
    filter.onclick = () => toggleFilter(filter.getAttribute('aria-expanded') !== 'true');
    filters.querySelector('.console-search-row').append(filter);
    // Keep the original focus target: switchAgent anchors its menu to it.
    const originalParent = strip.parentNode;
    const originalNext = strip.nextSibling;
    agents.append(strip);
    agents.addEventListener('click', event => {
      if (event.target.closest('button') && root.dataset.cgDrawerOpen === '1' &&
          !document.getElementById('agentSwitchMenu')?.offsetWidth) {
        document.querySelector('.cg-shade')?.click();
      }
    });

    const theme = document.createElement('button');
    theme.type = 'button';
    theme.className = 'icon-btn mono-theme';
    theme.innerHTML = '<svg viewBox="0 0 20 20" fill="none" stroke="currentColor" stroke-width="1.4" aria-hidden="true"><circle cx="10" cy="10" r="7"/><path d="M10 3a7 7 0 0 1 0 14Z" fill="currentColor"/></svg>';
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
    split.innerHTML = '<svg aria-hidden="true" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.6"><rect x="3" y="4" width="18" height="16" rx="2"/><path d="M12 4v16"/></svg><span>分屏</span>';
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
      filter.classList.toggle('is-filtered',!!chipList?.querySelector('.chip.on:not([data-app="all"])'));
      const loaded = typeof convItems === 'undefined' ? [] : convItems || [];
      const current = typeof cur === 'undefined' ? null : cur;
      const currentApp = root.dataset.consoleStage === 'new' ? window.newChatUI?.currentApp() : current?.app;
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
      for (const button of strip.children) {
        const id = button.dataset.app;
        const c = counts.get(id);
        const value = c ? [c.running && c.running + ' 运行中', c.waiting && c.waiting + ' 待处理'].filter(Boolean).join(' · ') || c.total + ' 个对话' : '';
        button.dataset.monoStatus = value;
        button.title = [window.Agents?.name(id), c && '已载入 ' + c.total + ' 个对话'].filter(Boolean).join(' · ');
        button.setAttribute('aria-pressed', String(id === currentApp));
      }
      split.hidden = !window.consoleWall || !current;
      split.disabled = !candidates.size;
      split.title = candidates.size ? '选择要并排查看的对话' : '当前列表中没有其他可加入分屏的对话';

    }
    function schedule() {
      if (!frame) frame = requestAnimationFrame(() => { frame = 0; sync(); });
    }
    const observer = new MutationObserver(schedule);
    observer.observe(strip, {childList:true});
    observer.observe(root, {attributes:true, attributeFilter:['data-console-stage']});
    const newApps = document.querySelector('#newSheet .new-apps');
    if (newApps) observer.observe(newApps, {attributes:true, subtree:true, attributeFilter:['aria-checked']});
    instance = {strip, sync, dispose() {
      observer.disconnect();
      cancelAnimationFrame(frame);
      if (strip.parentNode === agents) {
        originalParent.insertBefore(strip, originalNext?.parentNode === originalParent ? originalNext : null);
        for (const button of strip.children) {
          delete button.dataset.monoStatus;
          button.removeAttribute('title');
        }
      }
      toggleFilter(false);
      window.removeEventListener('teleply-theme-change',syncTheme);
      if(picker.classList.contains('is-open'))closeSheet(picker.id);
      [brand, agents, collapse, split, picker, filter, theme].forEach(n => n.remove());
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
