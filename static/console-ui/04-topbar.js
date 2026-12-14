  const agentPill = el('button', 'cv-agent-pill');
  agentPill.id = 'cvAgentSwitch';
  agentPill.type = 'button';
  agentPill.title = '在此目录新建对话';
  agentPill.setAttribute('aria-label', '切换助手');

  const agentMenu = el('div', 'sheet popover');
  agentMenu.id = 'agentSwitchMenu';
  agentMenu.setAttribute('aria-label', '切换助手');
  const agentMenuBox = el('div', 'box tp-menu');
  agentMenu.append(agentMenuBox);
  document.body.append(agentMenu);

  const rowMenu = el('div', 'sheet popover');
  rowMenu.id = 'consoleRowMenu';
  rowMenu.setAttribute('aria-label', '对话规整与挂靠菜单');
  const rowMenuBox = el('div', 'box tp-menu');
  rowMenu.append(rowMenuBox);
  document.body.append(rowMenu);

  const groupMenu = el('div', 'sheet popover');
  groupMenu.id = 'consoleGroupMenu';
  groupMenu.setAttribute('aria-label', '分组管理菜单');
  const groupMenuBox = el('div', 'box tp-menu');
  groupMenu.append(groupMenuBox);
  document.body.append(groupMenu);

  const branchesMenu = el('div', 'sheet popover');
  branchesMenu.id = 'consoleBranchesPopover';
  branchesMenu.setAttribute('aria-label', '侧边与分叉支线');
  const branchesMenuBox = el('div', 'box tp-menu console-branches-popover-box');
  branchesMenu.append(branchesMenuBox);
  document.body.append(branchesMenu);

  const cvTools = el('div', 'tp-toolbar cv-console-tools');
  const SIDECHAT_SVG = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.9" stroke-linecap="round" stroke-linejoin="round"><rect x="3" y="4" width="18" height="16" rx="3"/><path d="M14 4v16"/><path d="M7 9h4M7 13h3"/></svg>';
  const FOLDER_DOC_SVG = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.9" stroke-linecap="round" stroke-linejoin="round"><path d="M3 7a2 2 0 0 1 2-2h4l2 2h8a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2z"/></svg>';
  const FORK_BRANCH_SVG = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.9" stroke-linecap="round" stroke-linejoin="round"><circle cx="6" cy="6" r="2.5"/><circle cx="18" cy="7" r="2.5"/><circle cx="6" cy="18" r="2.5"/><path d="M6 8.5v7M18 9.5c0 4.5-12 2.5-12 6"/></svg>';

  const branchesTopBtn = el('button', 'cv-branches-pill');
  branchesTopBtn.id = 'cvBranchesPill';
  branchesTopBtn.type = 'button';
  branchesTopBtn.hidden = true;
  branchesTopBtn.title = '查看这条对话关联的侧边提问、上下文分叉与子任务';
  branchesTopBtn.setAttribute('aria-label', '查看侧边与分叉支线');

  const sideChatTopBtn = el('button', 'cv-sidechat-btn');
  sideChatTopBtn.id = 'cvOpenSideChat';
  sideChatTopBtn.type = 'button';
  sideChatTopBtn.innerHTML = SIDECHAT_SVG + '<span>侧边对话</span>';
  sideChatTopBtn.title = '在右侧并排开启原生或跨助手侧边对话 (Alt+S)';
  sideChatTopBtn.setAttribute('aria-label', '打开侧边对话');
  sideChatTopBtn.onclick = () => {
    const sel = (window.getSelection?.()?.toString() || '').trim();
    openSideChatTab({parentConv: cur ? {...cur} : null, quoteText: sel});
  };

  const previewDirTopBtn = el('button', 'tp-icon-button');
  previewDirTopBtn.id = 'cvPreviewProjectDir';
  previewDirTopBtn.type = 'button';
  previewDirTopBtn.innerHTML = FOLDER_DOC_SVG;
  previewDirTopBtn.title = '在右侧预览当前项目目录与文件 (Alt+P)';
  previewDirTopBtn.setAttribute('aria-label', '在右侧预览项目目录');
  previewDirTopBtn.onclick = () => {
    const folder = currentFolderForNew();
    if (!folder) {
      toast('当前对话没有关联本地工作目录', true);
      return;
    }
    openPreviewTab({
      target: cur ? {...cur} : null,
      href: folder,
      cwd: folder,
      title: folder.split(/[\\/]/).filter(Boolean).pop() || folder,
    });
  };

  const sameDirNewBtn = el('button', 'tp-icon-button');
  sameDirNewBtn.type = 'button';
  sameDirNewBtn.innerHTML = PLUS_SVG;
  sameDirNewBtn.title = '在当前目录新建对话 (Alt+N)';
  sameDirNewBtn.setAttribute('aria-label', '在当前目录新建对话');
