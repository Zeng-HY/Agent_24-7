
  const headActions = el('div', 'console-head-actions');
  const newGroupHeadBtn = el('button', 'console-head-btn');
  newGroupHeadBtn.id = 'consoleNewGroupBtn';
  newGroupHeadBtn.type = 'button';
  newGroupHeadBtn.innerHTML = FOLDER_PLUS_SVG;
  newGroupHeadBtn.title = '新建自定义分组';
  newGroupHeadBtn.setAttribute('aria-label', '新建自定义分组');
  newGroupHeadBtn.onclick = () => openGroupDialog(null);

  const viewBar = el('div', 'console-view-bar');
  const viewSwitch = el('div', 'console-view-switch');
  viewSwitch.setAttribute('role', 'radiogroup');
  viewSwitch.setAttribute('aria-label', '侧栏视图');
  const btnRecent = el('button', '', '最近对话');
  const btnProjects = el('button', '', '按项目');
  btnRecent.type = btnProjects.type = 'button';
  btnRecent.setAttribute('role', 'radio');
  btnProjects.setAttribute('role', 'radio');
  viewSwitch.append(btnRecent, btnProjects);
  viewBar.append(viewSwitch);

  const filterStack = el('div', 'console-filter-stack');
  const searchRow = el('div', 'console-search-row');
  const searchWrap = el('div', 'console-search-wrap');
  const searchKbd = el('span', 'console-search-kbd', 'Ctrl K');
  searchWrap.insertAdjacentHTML('afterbegin', SEARCH_SVG);
  searchRow.append(searchWrap);
  filterStack.append(searchRow);

  const sideScroll = el('div', 'console-side-scroll');
  const projectHost = el('div', 'console-project-host');
  projectHost.hidden = true;

  const sideFoot = el('div', 'console-side-foot');
