/* Desktop console presentation. Conversation state belongs to console-ui. */
(() => {
  const root = document.documentElement;
  let instance;
  function mount({switchAgent, toggleSidebar}) {
    destroy();
    const main = document.getElementById('consoleMain');
    const top = main?.querySelector('.cv-top');
    if (!top) return;
    const strip = document.createElement('nav');
    strip.id = 'consoleAgentStrip';
    strip.setAttribute('aria-label', '助手切换');
    const toggle = document.createElement('button');
    toggle.type = 'button';
    toggle.className = 'cg-navigation';
    toggle.setAttribute('aria-controls', 'consoleSidebar');
    toggle.innerHTML = '<svg viewBox="0 0 24 24" width="18" height="18" fill="none" stroke="currentColor" stroke-width="1.6"><rect x="3" y="4" width="18" height="16" rx="3"/><path d="M9 4v16"/></svg>';
    const shade = document.createElement('button');
    shade.type = 'button';
    shade.className = 'cg-shade';
    shade.setAttribute('aria-label', '收起导航');
    main.append(toggle);
    top.prepend(strip);
    document.body.append(shade);
    let signature, labelWidth = 0, frame;
    const set = (key, value) => {
      if (root.dataset[key] !== value) root.dataset[key] = value;
    };
    function closeDrawer() {
      delete root.dataset.cgDrawerOpen;
      schedule();
    }
    toggle.onclick = () => {
      if (root.dataset.cgDrawer === '1') set('cgDrawerOpen', '1');
      else toggleSidebar();
      schedule();
    };
    shade.onclick = () => { closeDrawer(); toggle.focus(); };
    function onKey(e) {
      if (e.key === 'Escape' && root.dataset.cgDrawerOpen === '1') shade.click();
    }
    function onSidebarClick(e) {
      if (e.target.closest('.console-conv-row,.tree-row') && root.dataset.cgDrawerOpen === '1') closeDrawer();
    }
    const sidebar = document.getElementById('consoleSidebar');
    sidebar?.addEventListener('click', onSidebarClick);
    document.addEventListener('keydown', onKey);
    function layout() {
      if (root.dataset.consoleSkin !== 'glass') return;
      const css = getComputedStyle(root);
      const left = parseFloat(css.getPropertyValue('--console-sidebar-w')) || 252;
      const drawer = root.clientWidth - left - 16 < 480;
      set('cgDrawer', drawer ? '1' : '0');
      if (!drawer) delete root.dataset.cgDrawerOpen;
      const collapsed = root.dataset.sidebarCollapsed === '1';
      const expanded = drawer ? root.dataset.cgDrawerOpen === '1' : !collapsed;
      toggle.title = expanded ? '收起导航' : '展开导航';
      toggle.setAttribute('aria-label', toggle.title);
      toggle.setAttribute('aria-expanded', String(expanded));
      set('cgAuxOverlay', root.clientWidth - (drawer || collapsed ? 0 : left + 10) - 12 < 880 ? '1' : '0');
      const toolsWidth = top.querySelector('.cv-console-tools')?.offsetWidth || 0;
      const room = top.clientWidth - 2 * (Math.max(46, toolsWidth) + 24);
      const threshold = root.dataset.cgStrip === '1' ? 0 : 12;
      set('cgStrip', labelWidth && room >= labelWidth + threshold ? '1' : '0');
      strip.style.width = Math.min(room, Math.max(460, labelWidth)) + 'px';
    }
    function schedule() {
      cancelAnimationFrame(frame);
      frame = requestAnimationFrame(layout);
    }
    function sync() {
      const agents = window.Agents;
      const apps = agents?.list().filter(a => agents.can(a.id, 'new')) || [];
      const labels = apps.map(a => [a.id, agents.name(a.id)]);
      const next = JSON.stringify(labels);
      if (next !== signature) {
        signature = next;
        const context = document.createElement('canvas').getContext('2d');
        context.font = '600 13px "Segoe UI", "Microsoft YaHei UI", sans-serif';
        labelWidth = labels.length ? Math.ceil(Math.max(...labels.map(([,name]) => context.measureText(name).width + 34)) * labels.length + 10) : 0;
        strip.replaceChildren(...labels.map(([id, name]) => {
          const btn = document.createElement('button');
          btn.type = 'button';
          btn.dataset.app = id;
          btn.insertAdjacentHTML('afterbegin', agents.icon(id));
          btn.append(document.createTextNode(name));
          btn.onclick = () => switchAgent(id);
          return btn;
        }));
        strip.style.setProperty('--cg-count', String(labels.length || 1));
      }
      const selected = typeof cur === 'undefined' ? null : cur?.app;
      const index = labels.findIndex(([id]) => id === selected);
      strip.dataset.selected = String(index >= 0);
      strip.style.setProperty('--cg-index', String(Math.max(0, index)));
      Array.from(strip.children).forEach((btn, i) => btn.setAttribute('aria-pressed', String(i === index)));
      schedule();
    }
    const resize = new ResizeObserver(schedule);
    [root, main, top, top.querySelector('.cv-console-tools')].filter(Boolean).forEach(n => resize.observe(n));
    const observer = new MutationObserver(schedule);
    observer.observe(root, {attributes:true, attributeFilter:['style','data-console-skin','data-sidebar-collapsed','data-console-aux']});
    instance = {sync, dispose() {
      observer.disconnect();
      resize.disconnect();
      cancelAnimationFrame(frame);
      document.removeEventListener('keydown', onKey);
      sidebar?.removeEventListener('click', onSidebarClick);
      [strip, toggle, shade].forEach(n => n.remove());
      ['cgDrawer','cgAuxOverlay','cgDrawerOpen','cgStrip'].forEach(k => delete root.dataset[k]);
    }};
    sync();
  }
  function destroy() { instance?.dispose(); instance = null; }
  window.consoleGlass = {mount, sync() { instance?.sync(); }, destroy};
})();
