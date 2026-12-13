(() => {
  const settings = window.consoleSettings?.section('chat') || $('settingsBody');
  const group = el('div','setting-group');
  function toggle(label) {
    const row = el('label','setting-row');
    const input = document.createElement('input');
    input.type = 'checkbox';
    input.setAttribute('switch','');
    input.className = 'setting-switch' + ('switch' in input ? '' : ' drawn');
    row.append(el('span','',label),input);
    group.append(row);
    return input;
  }
  const local = toggle('将跨助手指挥的对话折叠到主对话下');
  local.checked = !!delegationQuery();
  local.onchange = () => {
    try {
      localStorage.setItem('lbr_group_delegated',local.checked ? '1' : '0');
      refreshDelegations();
    } catch (e) { local.checked = !!delegationQuery(); toast(e.message,true); }
  };
  const infer = toggle('自动从记录识别第三方调度器');
  infer.disabled = true;
  async function sync(write) {
    const enabled = infer.checked;
    infer.disabled = true;
    try {
      const result = await api('/api/settings/delegation',write ? {delegation_infer:enabled} : undefined);
      infer.checked = result.delegation_infer === true;
      infer.disabled = false;
    } catch (e) {
      if (write) { infer.checked = !enabled; infer.disabled = false; }
      toast(e.message,true);
    }
  }
  infer.onchange = () => sync(true);
  window.delegationUI = {loadSettings: () => sync(false)};
  if ($('settingsSheet').classList.contains('is-open')) sync(false);
  settings.append(el('div','setting-title','跨助手归类'),group,
    el('div','setting-note','开启后会尝试从近期工具输出里识别外部脚本拉起的对话；如有误归类可随时移出到顶层'));
})();
