const byId = id => document.getElementById(id);
const agentCard = document.querySelector('.agent-card');
const rowTemplates = new Map([...agentCard.children].map(row =>
  [row.querySelector('.agent-badge').classList[1], row.cloneNode(true)]));
document.addEventListener('click', event => {
  const button = event.target.closest('button[data-action]');
  if (button) location.href = 'agentremote-action://' + button.dataset.action;
});
const clipUrls = new Map();
function loadClip(video) {
  const name = video.dataset.clip;
  if (!name || video.dataset.loading === '1' || video.dataset.loaded === '1') return;
  if (clipUrls.has(name)) {
    video.src = clipUrls.get(name);
    video.dataset.loaded = '1';
    video.play().catch(() => {});
    return;
  }
  video.dataset.loading = '1';
  fetch('clips/' + name + '.webm')
    .then(res => {
      if (!res.ok) throw new Error(String(res.status));
      return res.arrayBuffer();
    })
    .then(buf => {
      const url = URL.createObjectURL(new Blob([buf], { type: 'video/webm' }));
      clipUrls.set(name, url);
      video.src = url;
      video.dataset.loaded = '1';
      video.play().catch(() => {});
    })
    .catch(() => { video.classList.remove('ready'); })
    .finally(() => { video.dataset.loading = '0'; });
}
for (const video of document.querySelectorAll('video')) {
  const show = () => { if (video.videoWidth > 0) video.classList.add('ready'); };
  video.onloadeddata = show;
  video.onplaying = show;
  video.onerror = () => { video.classList.remove('ready'); };
}
function renderAgents(rows, step) {
  agentCard.replaceChildren();
  for (const agent of rows) {
    const row = (rowTemplates.get(agent.id) || rowTemplates.values().next().value).cloneNode(true);
    if (!rowTemplates.has(agent.id)) {
      row.querySelector('.agent-name').textContent = agent.id;
      row.querySelector('.agent-badge').replaceChildren();
    }
    row.classList.toggle('uninstalled', !agent.found);
    const tag = row.querySelector('.agent-tag');
    tag.className = 'agent-tag ' + (!agent.found ? 'idle' : !agent.ready ? 'warn' : 'ok');
    tag.textContent = !agent.found ? '没找到' : !agent.ready ? '还差一步' : '已接好';
    agentCard.append(row);
  }
  if (step === 3) byId('guideAgents').append(agentCard);
  else byId('statusView').insertBefore(agentCard, byId('mainAction').parentNode);
}
window.render = s => {
  const step = s.step || 0;
  byId('statusView').hidden = !!step || s.page !== 'status';
  byId('settingsView').hidden = !!step || s.page !== 'settings';
  byId('updateView').hidden = !!step || s.page !== 'update';
  byId('guideView').hidden = !step;
  for (const panel of document.querySelectorAll('[data-step]')) {
    panel.hidden = Number(panel.dataset.step) !== step;
    const video = panel.querySelector('video');
    if (!panel.hidden && video) {
      loadClip(video);
      if (video.dataset.loaded === '1') video.play().catch(() => {});
    }
  }
  byId('name').textContent = s.name;
  const hero = document.querySelector('.hero-card');
  hero.classList.toggle('offline', !s.online);
  hero.classList.toggle('warning', ['需要重新绑定','断线重连','连接失败'].includes(s.state));
  document.querySelector('.status-pill span:last-child').textContent = s.state;
  byId('detail').hidden = !s.detail;
  byId('detail').textContent = s.detail;
  const rows = s.agents || [];
  const pending = rows.some(a => a.id === 'codex' && a.pending);
  renderAgents(rows, step);
  document.querySelector('.action-card').hidden = !pending;
  byId('mainAction').hidden = !s.bindVisible && !s.retryVisible;
  byId('mainAction').dataset.action = s.retryVisible ? 'retry' : 'bind';
  byId('mainAction').textContent = s.retryVisible ? '重新连接' : s.rebind ? '重新绑定' : '登录并绑定这台电脑';
  byId('versionValue').textContent = (s.version || '').replace(/^版本 /,'');
  byId('startupSwitch').classList.toggle('on', !!s.startup);
  byId('startupRow').setAttribute('aria-checked', String(!!s.startup));
  byId('boundName').textContent = s.bound ? '✓ '+s.name+' · 已绑定' : (s.detail || '正在打开登录页…');
  byId('boundName').classList.toggle('success', !!s.bound);
  byId('boundNext').hidden = !s.bound;
  byId('hookGuide').hidden = !pending;
  byId('hooksNext').textContent = pending ? '我做好了，下一步' : '下一步';
  byId('phones').hidden = !s.phones;
  byId('copy').textContent = s.copied ? '已复制' : '复制链接';
  byId('feedback').textContent = s.feedback || '';
  byId('updateTitle').textContent = s.updateTitle || '';
  byId('progress').hidden = !s.downloading;
  byId('progress').value = s.percent || 0;
  for (const id of ['download','install','cancelDownload']) byId(id).hidden = !s[id+'Visible'];
  const highlights = s.updateDetails ? (s.updateSummary || '').split('\n').filter(Boolean) : [];
  byId('updateNotes').textContent = s.updateNotes || '';
  byId('releaseHighlights').hidden = !highlights.length;
  byId('updateNotes').hidden = !!highlights.length;
  byId('highlightList').replaceChildren(...highlights.map(text => {
    const item = document.createElement('li');
    item.textContent = text;
    return item;
  }));
  const details = byId('updateDetails');
  const key = s.updateTitle + '\n' + s.updateDetails;
  if (key !== details.dataset.key) details.open = false;
  details.dataset.key = key;
  details.hidden = !s.updateDetails;
  byId('updateFullNotes').style.whiteSpace = 'pre-wrap';
  byId('updateFullNotes').textContent = s.updateDetails || '';
};
