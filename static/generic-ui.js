/* 通用的批准 / 回答卡片（第二批设计第三节）。
 * 卡片布局不是 codex.v1 / claude.v1 / deepseek.v1 的助手，控制态（GET /api/agents/<id>/state）里的
 * questions 每一项画一张卡：批准卡（kind: approval）和提问卡（kind: question），答复走
 * POST /api/agents/<id>/answer。只画自己画的东西（#cvOpts 里 owner 为 generic 的节点），
 * 不碰三家画在同一处的卡片。样式复用 codex-ui.js 的 .codex-card / .card-title / .option-card /
 * .card-actions，颜色一律用现有变量，不新增颜色。已选、已填的答案只留在内存里。
 */
(() => {
  'use strict';

  const DETAIL_LINES = 12;       // detail 超过 12 行折叠
  // 主窗、侧边对话和分屏各自保留卡片及草稿，刷新和提交只影响所在窗格。
  function makeView(box, refresh) {
    return {box, refresh, drafts: new Map(), wrap: null, painted: '', current: ''};
  }
  const main = makeView(null, me => window.genericAgentUI?.refresh(me, true));

  const uid = () => [...crypto.getRandomValues(new Uint8Array(16))].map(v => v.toString(16).padStart(2, '0')).join('');
  const chatKeyOf = me => me.app + ':' + me.id;

  const desktop = () => document.documentElement.dataset.console === '1';
  const localHint = text => desktop()
    ? text.replace(/请在电脑上(?:处理|回答)/g, '当前无法直接提交，请在原窗口处理')
    : text;

  function store(me, view) {
    const drafts = view.drafts;
    const key = chatKeyOf(me);
    let st = drafts.get(key);
    if (!st) { st = { view, labels: {}, text: {}, busy: '', error: '' }; drafts.set(key, st); }
    return st;
  }

  // 卡片标题：title，没有就用第一题的 header，再没有就用「<助手名> 等你批准 / 有问题要问你」。
  function titleOf(me, card) {
    if (typeof card.title === 'string' && card.title.trim()) return card.title.trim();
    const first = (card.questions || [])[0] || {};
    if (typeof first.header === 'string' && first.header.trim()) return first.header.trim();
    return Agents.name(me.app) + (card.kind === 'approval' ? ' 等你批准' : ' 有问题要问你');
  }

  // 此刻能不能答：批准看 approve、提问看 answer；过时的卡片也灰掉。
  function whyBlocked(me, card, control) {
    const cap = card.kind === 'approval' ? 'approve' : 'answer';
    if (!Agents.canNow(me.app, cap, control)) return localHint(Agents.noteNow(me.app, cap, control) || '请在电脑上处理');
    const expires = Number(card.expires_at || 0);
    if (expires > 0 && Date.now() > expires) return localHint('已过时，请在电脑上处理');
    return '';
  }

  // 一问的答案：点了选项就是选项文字，写了字就是写的字（写字会清掉已点的选项）。
  function answerOf(st, q) {
    const labels = st.labels[q.id] || [];
    if (labels.length) return labels.slice();
    const text = String(st.text[q.id] || '').trim();
    return text ? [text] : [];
  }

  const glass = () => desktop() && document.documentElement.dataset.consoleSkin === 'glass';

  function cardTitle(me, card, state) {
    const title = el('div', 'card-title', titleOf(me, card));
    if (glass()) title.insertAdjacentHTML('beforeend', Agents.icon(me.app));
    title.append(state);
    return title;
  }

  function writeOption(choices, field, question) {
    const toggle = el('button', 'gc-write', '自己填写');
    toggle.type = 'button';
    toggle.disabled = field.disabled;
    toggle.setAttribute('aria-label', question + '，自己填写');
    function reveal(open) {
      field.hidden = !open;
      toggle.setAttribute('aria-expanded', String(open));
    }
    reveal(!!field.value);
    toggle.onclick = () => {
      reveal(field.hidden || !!field.value);
      if (!field.hidden) field.focus();
    };
    field.addEventListener('keydown', event => {
      if (event.key === 'Escape' && !event.isComposing && !field.value) {
        event.stopPropagation();
        reveal(false);
        toggle.focus();
      }
    });
    choices.append(toggle);
    return () => reveal(false);
  }

  function clear(view = main) {
    view.wrap?.remove();
    view.wrap = null;
    view.painted = view.current = '';
  }

  function detailBlock(card) {
    if (typeof card.detail !== 'string' || !card.detail) return null;
    const lines = card.detail.split('\n');
    const box = el('div', 'gc-detail');
    let open = false;
    const more = el('button', 'gc-more');
    more.type = 'button';
    const label = () => (open ? '收起' : '展开全部 ' + lines.length + ' 行');
    function draw() {
      box.textContent = open ? lines.join('\n') : lines.slice(0, DETAIL_LINES).join('\n');
      box.classList.toggle('gc-open', open);
      more.textContent = label();
    }
    if (lines.length <= DETAIL_LINES) { draw(); return { box, more: null }; }
    more.onclick = () => { open = !open; draw(); };
    draw();
    return { box, more };
  }

  async function submit(me, control, card, st) {
    if (st.busy || whyBlocked(me, card, control)) return;
    const answers = {};
    for (const q of card.questions || []) answers[String(q.id)] = answerOf(st, q);
    st.busy = '正在提交…';
    st.error = '';
    paint(me, control, true, st.view);
    const body = { id: me.id, request_id: uid(), question_id: card.id, answers };
    if (card.answer_revision) body.answer_revision = card.answer_revision;
    try {
      const result = await api('/api/agents/' + encodeURIComponent(me.app) + '/answer', body);
      st.busy = '';
      for (const q of card.questions) { delete st.labels[q.id]; delete st.text[q.id]; }
      if (st.view.current !== chatKeyOf(me)) return;
      toast((result && result.text) || '已提交');
      paint(me, {...control, questions: control.questions.filter(c => c.id !== card.id)}, true, st.view);
      await st.view.refresh(me);
    } catch (e) {
      // 失败：原因写在卡片下面，已选、已填的内容不动。
      st.busy = '';
      if (st.view.current !== chatKeyOf(me)) return;
      st.error = (e && e.message) || '没有提交成功';
      paint(me, control, true, st.view);
    }
  }

  function paintApproval(me, control, card, st) {
    const wrap = el('div', 'codex-card');
    wrap.append(cardTitle(me, card, el('span', 'card-state', '等你批准')));
    const detail = detailBlock(card);
    if (detail) { wrap.append(detail.box); if (detail.more) wrap.append(detail.more); }
    const q = (card.questions || [])[0] || {};
    if (q.question) wrap.append(el('div', 'gc-question', q.question));
    const why = whyBlocked(me, card, control);
    const busy = !!st.busy;
    const actions = el('div', 'card-actions');
    for (const option of q.options || []) {
      const label = String((option && option.label) || '');
      if (!label) continue;
      const b = el('button', '', busy ? '正在提交…' : label);
      b.type = 'button';
      b.disabled = busy || !!why;
      b.onclick = () => {
        st.labels[q.id] = [label];
        st.text[q.id] = '';
        submit(me, control, card, st);
      };
      actions.append(b);
    }
    wrap.append(actions);
    if (why) wrap.append(el('div', 'gc-note', why));
    if (st.error) wrap.append(el('div', 'gc-note gc-error', st.error));
    return wrap;
  }

  function paintQuestion(me, control, card, st, direct) {
    const wrap = el('div', 'codex-card');
    const heading = titleOf(me, card);
    const progress = el('span', 'card-state', '等你回答');
    progress.setAttribute('aria-live', 'polite');
    wrap.append(cardTitle(me, card, progress));
    const content = glass() && !direct ? el('div', 'gc-body') : wrap;
    if (content !== wrap) wrap.append(content);
    const detail = detailBlock(card);
    if (detail) { content.append(detail.box); if (detail.more) content.append(detail.more); }
    const why = whyBlocked(me, card, control);
    const busy = !!st.busy;
    const update = () => {
      const count = card.questions.filter(q => answerOf(st, q).length).length;
      const go = wrap.querySelector('.gc-submit');
      if (go) go.disabled = busy || !!why || count !== card.questions.length;
      if (glass() && card.questions.length > 1) {
        const label = '已答 ' + count + ' / ' + card.questions.length;
        if (progress.textContent !== label) progress.textContent = label;
      }
    };
    for (const q of card.questions || []) {
      const block = el('div', 'gc-q');
      // 标题已经用了第一题的 header 时不再重复一遍。
      if (q.header && q.header !== q.question && q.header !== heading) block.append(el('div', 'gc-head', q.header));
      const prompt = el('b', '', q.question || '');
      const multiple = !!q.isMultiple;
      if (multiple) prompt.append(el('small', 'gc-head', ' · 可多选'));
      block.append(prompt);
      const choices = el('div', 'gc-options');
      let closeWrite;
      const chosen = st.labels[q.id] || [];
      const typed = String(st.text[q.id] || '');
      for (const option of q.options || []) {
        const label = String((option && option.label) || '');
        if (!label) continue;
        const row = el('button', 'option-card gc-choice');
        row.type = 'button';
        row.value = label;
        row.setAttribute('role', multiple ? 'checkbox' : 'radio');
        row.setAttribute('aria-checked', String(!typed && chosen.includes(label)));
        row.append(el('span', 'choice-dot'));
        const caption = el('span', '');
        caption.append(el('b', '', label));
        if (option.description) caption.append(el('small', '', String(option.description)));
        row.append(caption);
        row.disabled = busy || !!why;
        row.onclick = () => {
          if (direct) {
            // 只有一题、单选、没有手写、不是密码题时，点选项直接提交。
            st.labels[q.id] = [label];
            st.text[q.id] = '';
            submit(me, control, card, st);
            return;
          }
          const now = st.labels[q.id] || [];
          st.labels[q.id] = multiple ? (now.includes(label) ? now.filter(v => v !== label) : now.concat([label])) : [label];
          st.text[q.id] = '';
          for (const optionRow of block.querySelectorAll('.gc-choice')) {
            const selected = st.labels[q.id].includes(optionRow.value);
            optionRow.setAttribute('aria-checked', String(selected));
          }
          const field = block.querySelector('.gc-other');
          if (field) field.value = '';
          closeWrite?.();
          update();
        };
        choices.append(row);
      }
      if (choices.childElementCount) block.append(choices);
      if (!direct && (q.isOther === true || q.isSecret === true)) {
        const field = el(q.isSecret ? 'input' : 'textarea', 'gc-other');
        if (q.isSecret) field.type = 'password';
        else field.rows = 1;
        field.placeholder = q.isSecret ? '写下答案（只用于这一次提交）' : '也可以自己填写';
        field.setAttribute('aria-label', (q.question || '答案') + '：自己填写');
        field.value = typed;
        field.disabled = busy || !!why;
        field.addEventListener('input', () => {
          const value = field.value;
          if ((st.text[q.id] || '') === value) return;
          st.text[q.id] = value;
          if (value.trim()) {
            st.labels[q.id] = [];
            for (const row of block.querySelectorAll('.gc-choice')) row.setAttribute('aria-checked', 'false');
          }
          update();
        });
        if (glass() && choices.childElementCount && !q.isSecret) {
          field.placeholder = '填写你的回答';
          closeWrite = writeOption(choices, field, q.question || '答案');
        }
        block.append(field);
      }
      if (!direct && !(q.isOther === true || q.isSecret === true) && !(q.options || []).length) {
        block.append(el('div', 'gc-note', localHint('这一题没有可选的答案，请在电脑上回答。')));
      }
      content.append(block);
    }
    if (!direct) {
      const actions = el('div', 'card-actions');
      const go = el('button', 'big gc-submit', busy ? '提交中…' : '提交');
      go.type = 'button';
      if (glass() && !busy) go.textContent = '提交回答';
      go.onclick = () => submit(me, control, card, st);
      actions.append(go);
      wrap.append(actions);
      update();
    }
    if (why) wrap.append(el('div', 'gc-note', why));
    if (st.error) wrap.append(el('div', 'gc-note gc-error', st.error));
    return wrap;
  }

  let choiceKey = '', choiceBox = null, choiceGeneration = 0;
  const choiceSheets = [];
  function removeChoiceNodes() {
    for (const sheet of choiceSheets.splice(0)) {
      closeSheet(sheet.id);
      sheet.remove();
    }
    choiceBox?.remove();
    choiceBox = null;
  }

  function clearChoices() {
    $('genericAddBtn').hidden = false;
    choiceGeneration++;
    choiceKey = '';
    removeChoiceNodes();
  }

  async function choiceRequest(path, body) {
    const headers = {'X-Teleply-Protocol':'2'};
    const options = {headers};
    if (body) {
      headers['Content-Type'] = 'application/json';
      options.method = 'POST';
      options.body = JSON.stringify(body);
    }
    const reply = await fetch(path, options);
    if (reply.status === 404) return null;
    if (reply.status === 401) showSessionExpired();
    const result = await reply.json();
    if (!reply.ok) throw new Error(result.error || '读取对话设置失败');
    return result;
  }

  function permissionLabel(item) {
    if (!item?.source) {
      const raw = item?.current_label || item?.default_label || '默认权限';
      return desktop() && /^跟电脑(?:上的)?设置/.test(raw) ? '跟随全局' : raw;
    }
    if (!item.effective_label) return '全局权限未确认';
    return item.source === 'global' && item.freshness === 'stale'
      ? item.effective_label + '（上次读取）' : item.effective_label;
  }

  function globalPermissionOption(item) {
    const risk = item.global_value === 'turbo' || !item.global_value || item.freshness !== 'fresh';
    return {value: '', name: '跟随全局', confirm: risk,
      description: risk ? '全局设置可能允许运行命令、修改文件而不询问。' : '全局权限变更后，此对话也随之变更。'};
  }

  async function showChoices(me, control) {
    const settings = control?.capabilities_now?.settings ?? Agents.settings(me.app);
    const kinds = ['model', 'permission'].filter(kind => settings.includes(kind));
    const tools = $('genericComposerTools');
    const attachments = control?.capabilities_now?.attachments ?? Agents.can(me.app, 'attachments');
    $('genericAddBtn').hidden = !attachments;
    tools.hidden = !attachments && !choiceBox?.childElementCount;
    const key = chatKeyOf(me) + '|' + kinds.join(',');
    if (choiceKey === key) return;
    clearChoices();
    $('genericAddBtn').hidden = !attachments;
    tools.hidden = !attachments;
    choiceKey = key;
    if (!kinds.length) return;
    const generation = choiceGeneration;
    const path = '/api/agents/' + encodeURIComponent(me.app);
    function draw(choices) {
      if (generation !== choiceGeneration) return;
      removeChoiceNodes();
      choiceBox = el('div', 'generic-choice-tools');

      function chip(kind, title, label, rows) {
        const btn = el('button', 'composer-chip');
        btn.type = 'button';
        btn.dataset.choiceKind = kind;
        btn.setAttribute('aria-label', title);
        btn.setAttribute('aria-haspopup', 'dialog');
        btn.append(el('span', 'composer-label', label));
        const sheet = el('div', 'sheet popover');
        sheet.id = 'generic-choice-' + kind;
        sheet.setAttribute('aria-label', title);
        const box = el('div', 'box');
        const list = el('div', 'sh-body');
        for (const row of rows) {
          const option = el('button', 'option-card', (row.selected ? '✓ ' : '') + row.name);
          option.type = 'button';
          if (desktop() && row.description) option.title = row.description;
          option.setAttribute('aria-pressed', String(!!row.selected));
          option.onclick = async () => {
            closeSheet(sheet.id);
            if (row.confirm && !await askConfirm(row.name+'？'+(row.description || ''))) return;
            if (generation !== choiceGeneration) return;
            choiceBox.querySelectorAll('button').forEach(node => node.disabled = true);
            try {
              const result = await choiceRequest(path+'/choose', {
                id: me.id, kind: kind === 'effort' ? 'model' : kind,
                value: row.value, effort: row.effort, confirmed: row.confirm === true
              });
              if (generation !== choiceGeneration) return;
              if (!result) { removeChoiceNodes(); return; }
              draw(result.choices);
              const message = kind === 'permission' && result.choices.permission?.source
                ? '已切换为' + permissionLabel(result.choices.permission) + '，下一条消息起生效' : result.message;
              toast(message);
            } catch (error) {
              if (generation !== choiceGeneration) return;
              toast(error.message, true);
              choiceBox.querySelectorAll('button').forEach(node => node.disabled = false);
            }
          };
          list.append(option);
        }
        if (desktop() && kind === 'permission' && choices.permission?.source) {
          const meta = choices.permission;
          const globalName = meta.options?.find(o => o.value === meta.global_value)?.name;
          const label = globalName ? (meta.freshness === 'fresh' ? '全局 · ' : '上次读取 · ') + globalName : '全局权限未确认';
          list.prepend(el('small', 'console-permission-source', label));
        }
        box.append(list);
        sheet.append(box);
        document.body.append(sheet);
        choiceSheets.push(sheet);
        btn.onclick = () => openSheet(sheet.id, btn);
        choiceBox.append(btn);
      }

      for (const kind of kinds) {
        const item = choices[kind];
        if (!item) continue;
        const title = kind === 'model' ? '模型' : '权限';
        const defaultLabel = desktop() ? '默认' + title : '跟电脑设置';
        const inherited = !(item.overridden ?? item.current);
        const rows = [{name: defaultLabel, value: '', selected: inherited}];
        if (kind === 'permission') {
          for (const opt of item.options || []) rows.push({...opt, selected: item.current === opt.value});
          if (item.source) rows[0] = {...globalPermissionOption(item), selected: item.source === 'global'};
          chip(kind, title, permissionLabel(item), rows);
          continue;
        }
        const models = item.options || [];
        const shown = models.find(opt => opt.id === (item.current || item.detected));
        const shownEffort = item.current ? item.effort : item.detected_effort;
        for (const opt of models) {
          const effort = opt.efforts?.some(e => e.id === shownEffort) ? shownEffort : opt.default_effort;
          rows.push({name: opt.label, value: opt.id, effort, selected: !inherited && shown === opt});
        }
        chip(kind, title, shown?.label || defaultLabel, rows);
        if (shown?.efforts?.length) {
          const effort = shownEffort || shown.default_effort;
          chip('effort', '推理水平', shown.efforts.find(e => e.id === effort)?.label || '推理水平',
            shown.efforts.map(e => ({name: e.label, value: shown.id, effort: e.id, selected: e.id === effort})));
        }
      }
      if (choiceBox.children.length) {
        tools.hidden = false;
        choiceBox.style.display = 'contents';
        tools.append(choiceBox);
      }
    }
    try {
      const result = await choiceRequest(path+'/choices?id='+encodeURIComponent(me.id));
      if (result) draw(result);
    } catch {
      if (generation === choiceGeneration) choiceKey = '';
    }
  }

  function makeDeck({host, input, isCurrent}) {
    let root, current;
    let deck = [], owner, activeId, refreshCards, hotkey, originalHint, deckSignature;
    const drafts = new Map();
    function restoreHint() {
      if (originalHint !== undefined && input.placeholder.startsWith('写给 ')) {
        input.placeholder = originalHint;
      }
      originalHint = undefined;
    }
    function clearPending() {
      restoreHint();
      root?.remove();
      root = null;
      drafts.clear();
      deck = [];
      deckSignature = undefined;
      hotkey = null;
      activeId = null;
    }
    function show(me, cards, {refresh} = {}) {
      if (!isCurrent(me)) return;
      if (owner !== chatKeyOf(me)) clearPending();
      current = me;
      owner = chatKeyOf(me);
      deck = Array.isArray(cards) ? cards : [];
      if (!deck.length) { clearPending(); return; }
      for (const id of drafts.keys()) if (!deck.some(c => c.id === id)) drafts.delete(id);
      if (!deck.some(c => c.id === activeId)) { restoreHint(); activeId = deck[0].id; }
      refreshCards = refresh;
      const signature = JSON.stringify(deck);
      if (signature === deckSignature && root?.parentNode === host) return;
      deckSignature = signature;
      drawPending(me);
    }
    function handleKey(e) {
      if (root?.parentNode !== host || !isCurrent(current) ||
          e.isComposing || e.keyCode === 229 || $('referenceSuggestions')?.hidden === false) return;
      if (hotkey?.(e)) { e.preventDefault(); e.stopImmediatePropagation(); }
    }
    input.addEventListener('keydown', handleKey, true);
    function drawPending(me) {
      if (!isCurrent(me) || owner !== chatKeyOf(me)) return;
      const index = deck.findIndex(c => c.id === activeId);
      const card = deck[index];
      if (!card) return;
      if (root?.parentNode !== host) {
        root = el('div','pc-host');
        if (host.id === 'cvOpts') root.id = 'pendingCards';
        host.prepend(root);
        root.addEventListener('keydown',handleKey,true);
      }
      root.replaceChildren();
      hotkey = null;
      if (!drafts.has(card.id)) drafts.set(card.id, {page:0, answers:Object.create(null), checked:new Set()});
      const st = drafts.get(card.id);
      const name = Agents.name(me.app);
      const redraw = () => drawPending(me);
      function button(cls, label, action) {
        const b = el('button',cls,label); b.type = 'button'; b.onclick = action;
        return b;
      }
      if (st.collapsed) {
        const verb = {approval:' 在等你批准',question:' 在等你回答',plan_choice:' 的计划，等你决定'};
        root.append(button('pc-collapsed',name + verb[card.kind] + ' · 展开' +
          (deck.length > 1 ? '（共 ' + deck.length + ' 张）' : ''), () => { st.collapsed=false; redraw(); }));
        return;
      }
      const wrap = el('div','pc-card'), head = el('div','pc-head');
      wrap.dataset.kind = card.kind; wrap.setAttribute('role','group'); wrap.setAttribute('aria-label', card.title);
      root.append(wrap); wrap.append(head);
      head.innerHTML = Agents.icon(me.app); head.append(el('strong','pc-title',card.title));
      if (card.progress) head.append(el('span','pc-progress',card.progress));
      function switchCard(delta) {
        restoreHint(); st.freeQuestion=null;
        activeId = deck[(index + delta + deck.length) % deck.length].id; redraw();
      }
      if (deck.length > 1) head.append(button('pc-count',(index+1)+'/'+deck.length+' ›',()=>switchCard(1)));
      let clipped = false;
      for (const [field,tag] of [['body','div'],['detail','pre']]) {
        if (!card[field]) continue;
        const node = el(tag,'pc-'+field,card[field]);
        wrap.append(node);
        node.style.maxHeight = (field==='body' && card.kind==='plan_choice' ? 8 : 6)+'lh';
        if (node.scrollHeight > node.clientHeight) clipped = true;
        if (st.expanded) node.style.maxHeight='none';
      }
      if (clipped) wrap.append(button('pc-expand',st.expanded?'收起':'展开',()=>{st.expanded=!st.expanded;redraw();}));
      if (card.cwd) wrap.append(el('div','pc-cwd','在 '+card.cwd));
      const qs = card.questions || [], q = qs[st.page] || {};
      if (q.header || q.text || qs.length>1) wrap.append(el('div','pc-qhead',
        (qs.length>1?'问题 '+(st.page+1)+'/'+qs.length+' · ':'')+(q.header||q.text||'')));
      const options = el('div','pc-options'); wrap.append(options);
      const numbers = [];
      async function post(payload, written) {
        if (st.busy) return;
        st.busy='正在提交…'; st.error=''; redraw();
        try {
          await api('/api/agents/'+encodeURIComponent(me.app)+'/answer',
            {id:me.id,pending_id:card.id,request_id:uid(),...payload});
          st.busy='已提交，正在核对…';
          if (isCurrent(me) && owner===chatKeyOf(me) && activeId===card.id) {
            if (written !== undefined && input.value===written) clearWritten();
            restoreHint();
          }
          st.freeQuestion=null;
        } catch(e) { st.busy=''; st.error=e.message; }
        redraw();
        if (isCurrent(me) && owner===chatKeyOf(me)) await refreshCards?.();
      }
      function clearWritten() {
        input.value='';
        input.dispatchEvent(new Event('input',{bubbles:true}));
      }
      function answer(keys,text,free=false) {
        if (qs.length>1) {
          st.answers[q.id]={keys,text};
          if (st.page+1<qs.length) {
            if (free) clearWritten();
            restoreHint(); st.freeQuestion=null; st.armed=null; st.checked.clear(); st.page++; redraw(); return;
          }
          post({answers:st.answers},free?text:undefined);
        } else {
          post(q.multi || free ? {option_keys:keys,text} : {option_key:keys[0]},free?text:undefined);
        }
      }
      function row(cls,label,action,numbered) {
        const b=button('pc-option '+cls,'',action);
        b.disabled=!!st.busy; b.onpointerdown=e=>e.preventDefault();
        if (numbered) {
          const num=numbers.length<9 ? numbers.push(action) : '';
          b.append(el('span','pc-num',String(num)));
        }
        b.append(el('span','pc-label',label)); options.append(b); return b;
      }
      for (const o of card.answerable===false ? [] : q.options||[]) {
        const b=row('',o.label,()=>{
          st.freeQuestion=null; restoreHint();
          if (q.multi) {
            if (st.checked.has(o.key)) st.checked.delete(o.key); else st.checked.add(o.key);
          } else if ((o.remembers||o.danger) && st.armed!==o.key) st.armed=o.key;
          else { answer([o.key],''); return; }
          redraw();
        },true);
        if (q.multi) b.children[0].after(el('span','pc-check',st.checked.has(o.key)?'☑':'☐'));
        if (o.danger) b.querySelector('.pc-label').style.color='var(--mono-del)';
        if (o.description) b.append(el('span','pc-desc',o.description));
        if (st.armed===o.key) b.append(el('span','pc-confirm','再按 Enter 确认'));
      }
      if (card.answerable===false || card.free_text_where==='vendor_app' || q.secret) {
        row('pc-vendor','在 '+name+' 里'+(card.answerable===false?'处理':'填写')+' ↗',async()=>{
          try { await api('/api/agents/'+encodeURIComponent(me.app)+'/open',{id:me.id}); }
          catch(e) { st.error=e.message; redraw(); }
        },false);
      } else if (q.allow_free_text && card.free_text_where==='here') {
        row('pc-free','自己写…',()=>{
          st.armed=null; st.checked.clear(); st.freeQuestion=q.id;
          originalHint ??= input.placeholder;
          input.placeholder='写给 '+name+' 的回答，Enter 提交'; input.focus(); redraw();
        },true);
      }
      if (card.answerable!==false && card.nav?.length) {
        const nav=el('div','pc-nav'); wrap.append(nav);
        for (const n of card.nav) {
          const b=button('',n.label,()=>post({option_key:n.key})); b.disabled=!!st.busy; nav.append(b);
        }
      }
      if (st.error) wrap.append(el('div','pc-error',st.error));
      wrap.append(el('div','pc-foot',st.busy || ((numbers.length?'按 1–'+numbers.length+' 选择 · ':'')+
        'Enter 确认 · Esc 收起（不作答）'+(deck.length>1?' · Alt+←/→ 换一张':'')+' · 输入框里有字时用 Alt+数字')));
      hotkey=e=>{
        if (e.ctrlKey||e.metaKey||e.shiftKey) return false;
        if (e.altKey && deck.length>1 && ['ArrowLeft','ArrowRight'].includes(e.key)) switchCard(e.key==='ArrowLeft'?-1:1);
        else if (e.key==='Escape' && !e.altKey) {
          if (st.armed) st.armed=null;
          else if (st.freeQuestion) { st.freeQuestion=null; restoreHint(); }
          else st.collapsed=true;
          redraw();
        } else if (st.busy) return !e.altKey && e.key==='Enter' && !!(st.armed || st.checked.size || st.freeQuestion);
        else if (/^[1-9]$/.test(e.key) && (!input.value||e.altKey) && numbers[+e.key-1]) numbers[+e.key-1]();
        else if (e.key==='Enter' && !e.altKey) {
          if (st.armed) answer([st.armed],'');
          else if (q.multi && st.checked.size) answer(q.options.map(o=>o.key).filter(k=>st.checked.has(k)),'');
          else if (st.freeQuestion && input.value.trim()) answer([],input.value,true);
          else return false;
        } else return false;
        return true;
      };
    }
    return {show, clear:clearPending};
  }
  const mainDeck = makeDeck({host:$('cvOpts'), input:$('cvText'),
    isCurrent:me => desktop() && !!cur && chatKeyOf(me) === chatKeyOf(cur)});
  window.pendingCardsUI = {owns:desktop, show:mainDeck.show, clear:mainDeck.clear,
    mount:({host,input}) => makeDeck({host,input,isCurrent:() => true})};


  function paint(me, control, force, view = main) {
    const box = view.box || $('cvOpts');
    if (!box || !me) return;
    if (!Agents.isGenericLayout(me.app)) { clear(view); if (view === main) clearChoices(); return; }
    if (view === main && pendingCardsUI.owns() && Array.isArray(control?.pending)) {
      clear(view); showChoices(me, control);
      pendingCardsUI.show(me, control?.pending, {refresh: () => main.refresh(me)}); return;
    }
    // Older state responses carry native questions only. An explicit empty
    // pending list, however, means the unified deck was intentionally cleared.
    if (view === main && pendingCardsUI.owns()) pendingCardsUI.clear();
    if (view === main) showChoices(me, control);
    const cards = (Array.isArray(control && control.questions) ? control.questions : [])
      .filter(c => c && c.status === 'pending' && Array.isArray(c.questions) && c.questions.length);
    if (!cards.length) { clear(view); return; }
    const st = store(me, view);
    const sig = JSON.stringify([me.app, me.id, st.busy, st.error,
      cards.map(c => [c.id, c.kind, c.status, c.title, c.detail, c.expires_at, c.answer_revision, c.questions]),
      (control && control.capabilities_now) || null, (control && control.capability_notes) || null]);
    if (!force && view.painted === sig && view.wrap?.isConnected) return;
    const sameChat = view.current === chatKeyOf(me);
    const scroll = sameChat ? box.scrollTop : 0;
    const innerScroll = sameChat && view.wrap?.querySelector('.gc-body')?.scrollTop;
    view.wrap?.remove();
    const wrap = el('div', 'gc-wrap');
    wrap.dataset.owner = 'generic';
    for (const card of cards) {
      const q = (card.questions || [])[0] || {};
      const single = (card.questions || []).length === 1;
      const direct = card.kind !== 'approval' && single && !q.isMultiple && q.isOther !== true && q.isSecret !== true;
      wrap.append(card.kind === 'approval'
        ? paintApproval(me, control, card, st)
        : paintQuestion(me, control, card, st, direct));
    }
    box.append(wrap);
    box.scrollTop = scroll;
    const body = wrap.querySelector('.gc-body');
    if (body && innerScroll) body.scrollTop = innerScroll;
    view.wrap = wrap;
    view.painted = sig;
    view.current = chatKeyOf(me);
  }

  const css = el('style');
  css.id = 'genericCardsStyle';
  css.textContent = [
    '.gc-wrap{margin:6px 0;overflow-wrap:anywhere}',
    '#cvOpts:has(.gc-q){max-height:52dvh;overscroll-behavior:contain}',
    '.gc-wrap .codex-card,.gc-wrap .gc-choice:not([aria-checked=true]),.gc-wrap .gc-other{background:var(--card,var(--bg));color:var(--text)}',
    '.gc-choice[role=checkbox] .choice-dot{border-radius:5px}',
    '.gc-wrap .gc-choice[aria-checked=true]{background:color-mix(in srgb,var(--blue) 10%,transparent);color:var(--text)}',
    '.gc-choice>span:last-child{min-width:0;white-space:pre-wrap}',
    '.gc-detail{font:13px/1.55 ui-monospace,Consolas,monospace;white-space:pre-wrap;overflow-wrap:anywhere;margin:8px 0;padding:8px 10px;border-radius:10px;background:var(--bg);max-height:240px;overflow:hidden}',
    '.gc-detail.gc-open{max-height:none}',
    '.gc-more{border:0;background:transparent;color:var(--blue);padding:6px 0;font-size:13px}',
    '.gc-question{font-size:15px;margin:8px 0}',
    '.gc-wrap .codex-card:has(.gc-q){margin:6px 0;padding:12px}.gc-wrap .card-actions:has(.gc-submit){margin-top:10px}',
    '.gc-q{display:grid;grid-template-columns:minmax(0,1fr);gap:6px;margin:10px 0 0}',
    '.gc-options{display:grid;grid-template-columns:repeat(auto-fit,minmax(min(100%,260px),1fr));gap:8px}',
    '.gc-q .gc-choice{margin:0;min-width:0;padding:9px 12px}.gc-q>b{font-size:15px;font-weight:600;white-space:pre-wrap}',
    '.gc-head{font-size:13px;color:var(--muted);margin:0 0 4px}',
    '.gc-other{width:100%;box-sizing:border-box;min-height:44px;padding:9px 12px;border:1px solid var(--line);border-radius:12px;font:inherit;font-size:15px;background:#fff;color:var(--text);resize:vertical}',
    '.gc-choice{gap:10px;align-items:flex-start}.gc-choice b{font-weight:500}',
    '.gc-note{font-size:13px;color:var(--muted);margin-top:8px}.gc-note.gc-error{color:var(--red)}',
  ].join('');
  document.head.append(css);

  function mount(box, refresh) {
    const view = makeView(box, refresh);
    return {paint: (me, control) => paint(me, control, false, view), clear: () => clear(view)};
  }

  window.genericCards = { paint, mount, permissionLabel, globalPermissionOption, clear() { clear(); clearChoices(); } };
})();
