  window.deskMemory = (() => {
    const prefix = 'lbr_desk_memory_v1_';
    const maxRecent = 200;
    const maxAlias = 48;
    const fallback = new Map();
    let aliasIndex;
    let titleGroups;
    let editor;

    function read(name, defaultValue) {
      let raw = fallback.get(name);
      if (raw === undefined) {
        try { raw = localStorage.getItem(prefix + name); } catch {}
      }
      try { return JSON.parse(raw) ?? defaultValue; } catch { return defaultValue; }
    }

    function write(name, value) {
      const raw = JSON.stringify(value);
      try {
        localStorage.setItem(prefix + name, raw);
        fallback.delete(name);
      } catch { fallback.set(name, raw); }
      titleGroups = null;
      if (name === 'aliases') aliasIndex = null;
    }

    function metadata(c) {
      if (typeof c?.app !== 'string' || !c.app.trim() ||
          typeof c.id !== 'string' || !c.id.trim()) return null;
      return {app: c.app, id: c.id, title: typeof c.title === 'string' ? c.title : '',
        folder: typeof c.folder === 'string' ? c.folder : ''};
    }

    const same = (a, b) => a.app === b?.app && a.id === b?.id;
    let shortTitles = read('enabled', true) !== false;
    const enabled = () => shortTitles;
    function rows(name) {
      const value = read(name, []);
      return Array.isArray(value) ? value.filter(c => metadata(c)) : [];
    }
    function aliases() {
      return rows('aliases').filter(c => typeof c.alias === 'string' && c.alias.trim());
    }
    const keyFor = c => c?.app + ':' + c?.id;
    function alias(c) {
      if (!aliasIndex) {
        aliasIndex = new Map(aliases().map(row => [keyFor(row), row.alias]));
        queueMicrotask(() => { aliasIndex = null; });
      }
      return aliasIndex.get(keyFor(c)) || '';
    }
    function recent() {
      return rows('recent').filter(c => Number.isFinite(c.openedAt))
        .sort((a, b) => b.openedAt - a.openedAt).slice(0, maxRecent);
    }
    function visit(c) {
      const meta = metadata(c);
      if (!meta) return;
      const history = recent().filter(row => !same(row, c));
      history.unshift({...meta, openedAt: Date.now()});
      write('recent', history.slice(0, maxRecent));
    }

    function shorten(raw) {
      if (raw.length < 22) return raw;
      const lines = raw.trim().replace(/[^\S\r\n]+/gu, ' ');
      const brief = lines.split(/\s+位置\s+(?=只在|工作树|[a-z]:[\\/])/iu)[0];
      if (brief !== lines && brief.length > 4) return brief;
      const lead = /^(?:请(?:帮我|接着|继续)?|麻烦(?:帮我)?|能否帮我|能不能帮我|我们继续做|帮我(?:看看|看一下)?|继续做|接着)[\s，,：:]*/u;
      const stripped = lines.replace(lead, '').replace(/^(?:昨天|上次|之前|刚才)(?:的)?(?:这|那)[份个条张]/u, '');
      if (stripped === lines && !/^(?:把|看看|检查|修复|更新|整理|核对|分析|实现|继续|对比|编写|完成|比较|处理|测试|Review\b|Fix\b|Update\b)/iu.test(lines)) return raw;
      const clean = stripped.replace(/\s+/gu, ' ').trim();
      const parts = stripped.split(/[，,；;。！？\n]|\.\s+/u).map(s => s.trim()).filter(Boolean);
      const topic = parts[0];
      if (!topic || topic.length < 3 || topic.length > 42) return clean || raw;
      // Keep complete clauses containing filenames, identifiers or numbers.
      const details = parts.slice(1).filter(s => /\d|[\/\\]|[\p{L}\d_-]+\.[a-z0-9]+\b/iu.test(s));
      const candidate = [topic, ...details].join(' · ');
      return candidate.length <= 52 && candidate.length < clean.length ? candidate : clean;
    }

    function groups() {
      if (titleGroups) return titleGroups;
      // Reuse the index for all rows in this render, including paged-out visits.
      const groups = new Map();
      const known = new Map(recent().map(c => [keyFor(c), c]));
      for (const [key, c] of buildLiveConvMap()) known.set(key, c);

      for (const c of known.values()) {
        const label = alias(c) || shorten(c.title || '');
        if (!groups.has(label)) groups.set(label, []);
        groups.get(label).push(c);
      }
      titleGroups = groups;
      queueMicrotask(() => { titleGroups = null; });
      return groups;
    }

    function title(c) {
      const raw = c?.title || '无标题对话';
      if (!enabled()) return raw;
      const manual = alias(c);
      if (manual) return manual;
      const label = shorten(raw);
      if (label === raw) return raw;
      const peers = groups().get(label) || [];
      if (!peers.some(p => !same(p, c))) return label;
      const detail = raw.split(/[，,；;。！？\n]/u).slice(1).map(s => s.trim()).find(s =>
        s.length >= 2 && s.length <= 24 && !label.includes(s) &&
        peers.every(p => same(p, c) || !p.title?.includes(s)));
      if (detail) {
        // For near-identical requests the distinctive clause should fit before the ellipsis.
        const part = detail.replace(/^(?:把|请|帮我|想让|麻烦|昨天那份)/u, '')
          .replace(/^(.{4,13}?)(?:想再|能不能|可不可以|需要再|请帮我).+$/u, '$1');
        return label.length + part.length > 19 && !/[a-z0-9]/i.test(label)
          ? part + ' · ' + label : label + ' · ' + part;
      }
      if (peers.some(p => !same(p, c) && p.title === raw)) {
        const others = peers.filter(p => !same(p, c));
        for (const field of ['folder', 'app']) {
          if (c[field] && others.every(p => p[field] !== c[field])) return label + ' · ' + c[field];
        }
        return label + ' · ' + c.id.slice(-6);
      }
      return raw;
    }

    function edit(c) {
      const meta = metadata(c);
      if (!meta) return;
      editor?.close();
      const dialog = el('dialog', 'console-dialog');
      editor = dialog;
      dialog.setAttribute('aria-label', '修改本地短标题');
      const head = el('div', 'console-dialog-head');
      head.append(el('b', '', '修改本地短标题'));
      const body = el('div', 'console-dialog-body');
      const original = el('div', '', meta.title || '无标题对话');
      original.style.cssText = 'max-height:20vh;overflow:auto;overflow-wrap:anywhere';
      const field = el('input', 'console-dialog-input');
      field.setAttribute('aria-label', '本地短标题');
      field.maxLength = maxAlias;
      field.value = alias(c);
      field.placeholder = '留空恢复默认标题';
      body.append(el('span', 'console-field-label', '原始标题'), original,
        el('span', 'console-field-label', '本地短标题'), field);
      const foot = el('div', 'console-dialog-foot');
      const clear = el('button', 'tp-button', '清除');
      clear.onclick = () => { field.value = ''; field.focus(); };
      const cancel = el('button', 'tp-button', '取消');
      cancel.onclick = () => dialog.close();
      const save = el('button', 'tp-button primary', '保存');
      save.onclick = () => {
        const entries = aliases().filter(row => !same(row, meta));
        const value = field.value.trim();
        if (value) entries.push({...meta, alias: value});
        write('aliases', entries);
        dialog.close();
        window.renderConvs?.();
        window.consoleUI?.syncActiveHeader?.();
      };
      field.onkeydown = e => {
        if (e.key === 'Enter' && !e.isComposing) { e.preventDefault(); save.click(); }
      };
      dialog.addEventListener('close', () => {
        dialog.remove();
        if (editor === dialog) editor = null;
      }, {once: true});
      foot.append(clear, cancel, save);
      dialog.append(head, body, foot);
      document.body.append(dialog);
      dialog.showModal();
      field.focus();
      field.select();
    }

    return {title, alias, aliases, edit, enabled, visit, recent,
      setEnabled(value) { shortTitles = Boolean(value); write('enabled', shortTitles); window.renderConvs?.(); window.consoleUI?.syncActiveHeader?.(); }};
  })();

  const footActions = el('div', 'console-foot-actions');
  const refreshBtn = el('button', 'icon-btn');
  refreshBtn.type = 'button';
  refreshBtn.setAttribute('aria-label', '刷新对话列表');
  refreshBtn.title = '刷新对话列表';
  refreshBtn.innerHTML = REFRESH_SVG;
  refreshBtn.onclick = () => {
    window.readingUI ? readingUI.loadList(false, true) : loadConvs();
    window.sidebarUI?.load?.(true);
    fetchLayout();
    toast('已刷新列表');
  };
  const consoleSettingsBtn = el('button', 'icon-btn');
  consoleSettingsBtn.type = 'button';
  consoleSettingsBtn.setAttribute('aria-label', '设置');
  consoleSettingsBtn.title = '设置';
  consoleSettingsBtn.innerHTML = icon('settings');
  consoleSettingsBtn.onclick = () => window.consoleSettings ? window.consoleSettings.toggle() : openSheet('settingsSheet');
  footActions.append(refreshBtn, consoleSettingsBtn);

  // Target group badge inside #newSheet .sh-head
  const newGroupTargetBadge = el('span', 'console-new-group-target');
  newGroupTargetBadge.hidden = true;

  function syncNewGroupTargetBadge() {
    const grp = pendingNewGroupId ? (layout.groups || []).find(g => g.id === pendingNewGroupId) : null;
    if (!grp) {
      pendingNewGroupId = '';
      newGroupTargetBadge.hidden = true;
      newGroupTargetBadge.replaceChildren();
      return;
    }
    newGroupTargetBadge.hidden = false;
    const clearBtn = el('button', '', '×');
    clearBtn.type = 'button';
    clearBtn.title = '取消自动归组';
    clearBtn.setAttribute('aria-label', '取消自动归组');
    clearBtn.onclick = () => {
      pendingNewGroupId = '';
      syncNewGroupTargetBadge();
    };
    newGroupTargetBadge.replaceChildren(
      el('span', '', '归入「' + grp.name + '」'),
      clearBtn
    );
  }

  // ---- Active conversation header enhancements: Agent Switcher Pill & Quick Toolbar
