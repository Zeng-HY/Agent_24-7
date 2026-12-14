(() => {
  const sheet = $('settingsSheet');
  const settings = window.consoleSettings?.section('chat') || $('settingsBody');
  const group = el('div','setting-group');
  const row = el('label','setting-row');
  const input = document.createElement('input');
  input.type = 'checkbox';
  input.setAttribute('switch','');
  input.className = 'setting-switch' + ('switch' in input ? '' : ' drawn');
  input.disabled = true;
  row.append(el('span','','后台子任务跑完再关 Claude 进程'),input);
  group.append(row);
  settings.append(el('div','setting-title','Claude 后台进程'),group,
    el('div','setting-note','关掉后每一轮结束就关 Claude 进程，后台子任务会跟着停'));

  async function sync(write) {
    const enabled = input.checked;
    input.disabled = true;
    try {
      const result = await api('/api/agents/claude/keeper',write ? {keep_for_subagents:enabled} : undefined);
      input.checked = result.keep_for_subagents === true;
      input.disabled = false;
    } catch (e) {
      if (write) { input.checked = !enabled; input.disabled = false; }
      toast(e.message,true);
    }
  }
  input.onchange = () => sync(true);
  let open = false;
  function onSheetChange() {
    const visible = sheet.classList.contains('is-open');
    if (visible && !open) sync(false);
    open = visible;
  }
  new MutationObserver(onSheetChange).observe(sheet,{attributes:true,attributeFilter:['class']});
  onSheetChange();
})();
