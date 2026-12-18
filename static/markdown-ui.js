/* Pinned, local parser + sanitizer + offline KaTeX math & GitHub callout alerts.
 * Never trust HTML attributes from a reply; math is rendered from plain-text slots after DOMPurify sanitization.
 */
(() => {
  const parser = window.markdownit({html: true, breaks: false, linkify: false});
  const local = value => { try { return /^[A-Za-z]:[\\/]/.test(decodeURIComponent(value)); } catch { return false; } };
  const validate = parser.validateLink.bind(parser);
  parser.validateLink = url => local(url) || /^file:/i.test(url || '') || validate(url);
  const escape = parser.utils.escapeHtml;

  // One panel contract for fenced text and public tool command/result details.
  const panelStates = new WeakMap();
  function panelHTML(raw, label, key) {
    const prose = /^(?:文本|text|plain|plaintext|txt|markdown|md|prompt)$/i.test(label);
    return '<div class="code-wrap' + (prose && document.documentElement.dataset.console === '1' ? ' prose-fence' : '') + '" data-panel-key="' + escape(key) + '"><div class="code-head"><span>' + escape(label) + '</span><button class="code-lines" type="button" aria-pressed="false">保持原始行</button><button type="button" class="code-copy" data-copy-fragment="' + escape(JSON.stringify(raw)) + '">复制原文</button></div><pre tabindex="0" aria-label="' + escape(label) + '内容"><code>' + escape(raw) + '</code></pre></div>';
  }
  const panelKey = (n, root) => {
    const scope = n.closest('[data-panel-scope],[data-message-id]');
    return JSON.stringify([scope && root.contains(scope) ? scope.dataset.panelScope || scope.dataset.messageId || '' : '', n.dataset.panelKey]);
  };
  function capturePanels(root) {
    const saved = new Map(panelStates.get(root) || []);
    for (const n of root.querySelectorAll('.code-wrap')) {
      const pre = n.querySelector('pre'), key = panelKey(n, root), old = saved.get(key);
      saved.set(key, {original: n.classList.contains('original-lines'), top: pre.getClientRects().length ? pre.scrollTop : old?.top || 0, left: pre.getClientRects().length ? pre.scrollLeft : old?.left || 0});
    }
    panelStates.set(root, saved);
    return saved;
  }
  function setLinesLabel(button,original){
    const label=original?'自动换行':'保持原始行';
    button.setAttribute('aria-pressed',String(original));
    if(document.documentElement.dataset.consoleDesign==='mono' && button.closest('.activity-item')){
      button.title=label;button.setAttribute('aria-label',label);
      if(!button.querySelector('svg'))button.innerHTML='<svg width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M3 6h18M3 12h14a3 3 0 0 1 0 6h-5m2.5-2.5L12 18l2.5 2.5M3 18h4"/></svg>';
    }else button.textContent=label;
  }
  function restorePanels(root, saved = panelStates.get(root) || new Map()) {
    const current = new Map();
    for (const n of root.querySelectorAll('.code-wrap')) {
      const pre = n.querySelector('pre'), key = panelKey(n, root), value = saved.get(key) || {original: false, top: 0, left: 0};
      current.set(key, value);
      n.classList.toggle('original-lines', value.original);
      const button = n.querySelector('.code-lines');
      setLinesLabel(button,value.original);
      if (pre.getClientRects().length) { pre.scrollTop = value.top; pre.scrollLeft = value.left; }
      n._panelRoot = root;
      if (!pre._panelScrollBound) {
        pre._panelScrollBound = true;
        pre.addEventListener('scroll', () => {
          if (!root.contains(n) || !pre.getClientRects().length) return;
          const state = panelStates.get(root);
          state?.set(key, {original: n.classList.contains('original-lines'), top: pre.scrollTop, left: pre.scrollLeft});
        }, {passive: true});
      }
    }
    panelStates.set(root, current);
  }
  window.codePanels = {
    capture: capturePanels,
    restore: restorePanels,
    create(raw, label, key) {
      const template = document.createElement('template');
      template.innerHTML = panelHTML(String(raw), label, key);
      return template.content.firstElementChild;
    },
  };

  const reference = (token, env) => { const index = env.referenceIndex++; return 'data-result-index="' + index + '"'; };
  parser.renderer.rules.html_block = parser.renderer.rules.html_inline = (tokens, i, options, env) =>
    tokens[i].content.replace(/<(script|style)\b[^>]*>[\s\S]*?<\/\1\s*>/gi, '').replace(/<[^>]*>/g, tag => {
      if (/^<\/?(?:details|summary)\s*>$/i.test(tag)) return tag;
      if (document.documentElement.dataset.console !== '1' || !/^<img\s/i.test(tag)) return '';
      // Extract only the two text attributes, never copy style, events or srcset.
      const attr=name=>tag.match(new RegExp('\\s'+name+'\\s*=\\s*(?:"([^"]*)"|\\x27([^\\x27]*)\\x27|([^\\s>]+))','i'))?.slice(1).find(Boolean)||'';
      const src=attr('src');
      if (!src || /^(?:https?:|\/\/)/i.test(src)) return escape(attr('alt'));
      return parser.renderer.rules.image([{attrGet:()=>src,content:attr('alt')}],0,options,env);
    });

  parser.renderer.rules.link_open = (tokens, i, options, env) => {
    const token = tokens[i], href = token.attrGet('href') || '';
    if (local(href)) return '<a href="#" data-result-key="' + escape(href) + '" ' + reference(token, env) + '>';
    if (/^https?:\/\//i.test(href)) {
      try {
        const url = new URL(href);
        if (!url.username && !url.password) return '<a href="' + escape(url.href) + '" target="_blank" rel="noopener noreferrer">';
      } catch {}
    }
    if (!href || href.startsWith('#') || href.startsWith('//') || /^(?:mailto|tel|sms):/i.test(href) ||
        (/^[A-Za-z][A-Za-z0-9+.-]*:/.test(href) && !/^file:/i.test(href))) return '<a>';
    return '<a data-file-href="' + escape(href) + '">';
  };

  parser.renderer.rules.image = (tokens, i, options, env) => {
    const token = tokens[i], src = token.attrGet('src') || '', alt = escape(token.content);
    const desktopImage = document.documentElement.dataset.console === '1' && src &&
      !/^(?:#|\/\/|\\\\)/.test(src) && (!/^[a-z][\w+.-]*:/i.test(src) || /^file:/i.test(src));
    if (local(src) || desktopImage) return '<a href="#" class="local-image" data-result-key="' + escape(src) + '" ' + reference(token, env) + '><img loading="lazy" alt="' + alt + '"><span>读取图片</span></a>';
    if (/^https:\/\//i.test(src)) return '<img loading="lazy" referrerpolicy="no-referrer" src="' + escape(src) + '" alt="' + alt + '">';
    return alt;
  };
  parser.renderer.rules.code_inline = (tokens, i) => '<code>' + escape(tokens[i].content) + '</code>';
  parser.renderer.rules.fence = parser.renderer.rules.code_block = (tokens, i, options, env) => {
    const t = tokens[i], raw = t.content, language = t.info.trim().split(/\s+/)[0];
    return panelHTML(raw, language || '文本', 'code-' + env.codeIndex++);
  };
  parser.renderer.rules.table_open = () => '<div class="table-scroll"><table>';
  parser.renderer.rules.table_close = () => '</table></div>';

  // ---- Safe LaTeX Math Tokenization (protects fenced code, inline code, escaped \$, and $100 currency)
  const TOKEN_PREFIX = 'TPMATHSLOT';
  const TOKEN_RE = /TPMATHSLOT(\d+)END/g;
  // What may stand in front of a display formula or a code fence on its line: indent, quote marks, one list marker.
  const LINE_PREFIX = /^[ \t]*(?:>[ \t]?)*[ \t]*(?:(?:[-*+]|\d{1,9}[.)])[ \t]+)?/;
  const QUOTE_PREFIX = /^[ \t]*(?:>[ \t]?)+/;

  // The content test every formula must pass: something in it has to look like maths.
  function mathLike(tex) {
    const t = tex.trim();
    if (!t || t.includes('`')) return false;
    if (/\\[A-Za-z]/.test(t) || /[\^_=+\-<>|0-9]/.test(t) || /^[A-Za-zα-ωΑ-Ω][0-9']*$/.test(t)) return true;
    // Plain letters count only in a short bracket, factorial or fraction form: f(x), (a, b), n!, a/b.
    // Running text between two marks ("or so") and a Makefile path ("(OBJ)/") are not that.
    return t.length <= 40 && /^[A-Za-z(][A-Za-z0-9()\[\],.!\/*' ]*$/.test(t) && /[()!\/]/.test(t) &&
      !/[A-Za-z]{4,}/.test(t) && !/\/$/.test(t) && !/[A-Za-z] +[A-Za-z]/.test(t) &&
      (t.match(/\(/g) || []).length === (t.match(/\)/g) || []).length;
  }

  function extractMath(src) {
    if (!src || (!src.includes('$') && !src.includes('\\(') && !src.includes('\\['))) {
      return {text: src, slots: []};
    }
    const slots = [];
    // block: a display formula on a line with nothing in front (and not a table row) becomes its own paragraph;
    // any other formula stays exactly where it was typed, so lists, quotes and tables keep their shape.
    const put = (tex, display, block, raw) => {
      const id = slots.length;
      slots.push({tex, display, block, raw});
      return block ? `\n\n${TOKEN_PREFIX}${id}END\n\n` : `${TOKEN_PREFIX}${id}END`;
    };
    const n = src.length;
    const lineStartOf = i => src.lastIndexOf('\n', i - 1) + 1;
    const lineEndOf = i => { const e = src.indexOf('\n', i); return e < 0 ? n : e; };
    const fenceOpen = line => {
      const m = line.slice(line.match(LINE_PREFIX)[0].length).match(/^(`{3,}|~{3,})(.*)$/);
      if (!m || (m[1][0] === '`' && m[2].includes('`'))) return null;
      return {ch: m[1][0], len: m[1].length};
    };
    const fenceClose = (line, f) => {
      const m = line.match(/^[ \t>]*(`{3,}|~{3,})[ \t]*$/);
      return !!m && m[1][0] === f.ch && m[1].length >= f.len;
    };
    // A display formula from a (after the opening mark) to b (before the closing mark); null when a rule is broken.
    const displayTex = (a, b, prefix, maxLines) => {
      const body = src.slice(a, b);
      if (body.includes('`')) return null;
      const lines = body.split('\n');
      if (maxLines && lines.length > maxLines) return null;
      for (let k = 1; k < lines.length - 1; k++) {
        if (/^[ \t>]*$/.test(lines[k]) || fenceOpen(lines[k])) return null;
      }
      if (prefix.includes('>')) for (let k = 1; k < lines.length; k++) lines[k] = lines[k].replace(QUOTE_PREFIX, '');
      const tex = lines.join('\n').trim();
      return tex.length <= 4000 && mathLike(tex) ? tex : null;
    };

    let out = '';
    let i = 0;

    while (i < n) {
      // 1) Fenced code block (``` or ~~~), checked at every line start; copied through its closing fence untouched
      if (i === 0 || src[i - 1] === '\n') {
        const le = lineEndOf(i);
        const fence = fenceOpen(src.slice(i, le));
        if (fence) {
          let j = le < n ? le + 1 : n, end = n;
          while (j < n) {
            const e = lineEndOf(j);
            if (fenceClose(src.slice(j, e), fence)) { end = e < n ? e + 1 : n; break; }
            j = e < n ? e + 1 : n;
          }
          out += src.slice(i, end);
          i = end;
          continue;
        }
      }

      // 2) Inline code span (`...`)
      if (src[i] === '`') {
        let ticks = 1;
        while (i + ticks < n && src[i + ticks] === '`') ticks++;
        const delim = '`'.repeat(ticks);
        const closeAt = src.indexOf(delim, i + ticks);
        if (closeAt >= 0) {
          out += src.slice(i, closeAt + ticks);
          i = closeAt + ticks;
          continue;
        }
        out += delim;
        i += ticks;
        continue;
      }

      // 3) Escaped dollar \$ -> HTML entity so markdown-it renders literal $
      if (src[i] === '\\' && i + 1 < n && src[i + 1] === '$') {
        out += '&#36;';
        i += 2;
        continue;
      }

      // 4) Display math \[ ... \]: \[ first on its line (after the prefix), \] last on its line
      if (src[i] === '\\' && src[i + 1] === '[') {
        const head = src.slice(lineStartOf(i), i);
        const closeAt = src.indexOf('\\]', i + 2);
        if (head.match(LINE_PREFIX)[0].length === head.length && closeAt >= 0 &&
            /^[ \t]*$/.test(src.slice(closeAt + 2, lineEndOf(closeAt)))) {
          const tex = displayTex(i + 2, closeAt, head, 60);
          if (tex) {
            out += put(tex, true, head === '', src.slice(i, closeAt + 2));
            i = closeAt + 2;
            continue;
          }
        }
      }

      // 5) Inline math \( ... \) on one line
      if (src[i] === '\\' && src[i + 1] === '(') {
        const prev = i > 0 ? src[i - 1] : '';
        const closeAt = src.indexOf('\\)', i + 2);
        if (!/[A-Za-z0-9_\\]/.test(prev) && closeAt >= 0 && closeAt < lineEndOf(i)) {
          const tex = src.slice(i + 2, closeAt).trim();
          if (mathLike(tex)) {
            out += put(tex, false, false, src.slice(i, closeAt + 2));
            i = closeAt + 2;
            continue;
          }
        }
      }

      // 6) Display math $$ ... $$ inside one paragraph; a pair that is no formula stays as typed
      if (src[i] === '$' && src[i + 1] === '$') {
        const closeAt = src.indexOf('$$', i + 2);
        if (closeAt > i + 2) {
          const ls = lineStartOf(i);
          const line = src.slice(ls, lineEndOf(i));
          const prefix = line.match(LINE_PREFIX)[0];
          const tex = displayTex(i + 2, closeAt, prefix, 0);
          if (tex) {
            out += put(tex, true, prefix === '' && line[0] !== '|', src.slice(i, closeAt + 2));
            i = closeAt + 2;
            continue;
          }
        }
        out += '$$';
        i += 2;
        continue;
      }

      // 7) Single-dollar inline math $ ... $ on one line
      if (src[i] === '$') {
        const prevCh = i > 0 ? src[i - 1] : '';
        const nextCh = i + 1 < n ? src[i + 1] : '';
        if (!/[A-Za-z0-9$\\]/.test(prevCh) && nextCh && !/\s/.test(nextCh)) {
          let j = i + 1;
          let found = -1;
          while (j < n) {
            const ch = src[j];
            if (ch === '\n' || ch === '`') break;
            if (ch === '\\') { j += 2; continue; }
            if (ch === '$') {
              const beforeClose = src[j - 1];
              const afterClose = j + 1 < n ? src[j + 1] : '';
              if (!/\s/.test(beforeClose) && beforeClose !== '\\' && !/[A-Za-z0-9$({]/.test(afterClose)) found = j;
              break;
            }
            j++;
          }
          if (found > i + 1) {
            const inner = src.slice(i + 1, found);
            if (inner.length <= 300 && mathLike(inner)) {
              out += put(inner, false, false, src.slice(i, found + 1));
              i = found + 1;
              continue;
            }
          }
        }
      }

      out += src[i];
      i++;
    }

    return {text: out, slots};
  }

  const ALERT_TYPES = {
    NOTE: ['note', '说明'],
    TIP: ['tip', '提示'],
    IMPORTANT: ['important', '重点'],
    WARNING: ['warning', '注意'],
    CAUTION: ['caution', '风险提示'],
  };

  let katexLoading = false, katexFailedAt = -Infinity, katexStylesheet;

  function redrawMath() {
    for (const node of document.querySelectorAll('.tp-math-inline[data-tp-tex], .tp-math-block[data-tp-tex]')) {
      try {
        node.innerHTML = window.katex.renderToString(node.dataset.tpTex, {
          displayMode: node.classList.contains('tp-math-block'), throwOnError: false, strict: false, trust: false,
        });
        node.removeAttribute('data-tp-tex');
      } catch { /* Keep the readable formula. */ }
    }
  }

  function ensureKatex() {
    if (window.katex || katexLoading || Date.now() - katexFailedAt < 10000) return;
    katexLoading = true;
    const version = (document.querySelector('script[src*="markdown-ui.js"]')?.getAttribute('src') || '').split('?v=')[1] || '';
    const suffix = version ? '?v=' + version : '';
    if (!katexStylesheet) {
      katexStylesheet = document.createElement('link');
      katexStylesheet.rel = 'stylesheet';
      katexStylesheet.href = '/katex/katex.min.css' + suffix;
      document.head.append(katexStylesheet);
    }
    const script = document.createElement('script');
    script.src = '/katex/katex.min.js' + suffix;
    script.async = false;
    script.onload = () => {
      katexLoading = false;
      redrawMath();
      setTimeout(redrawMath, 500);
    };
    script.onerror = () => {
      katexFailedAt = Date.now();
      katexLoading = false;
      script.remove();
    };
    document.head.append(script);
  }

  function hydrateRichNodes(html, slots) {
    if (!slots.length && !html.includes('[!')) return html;
    const tpl = document.createElement('template');
    tpl.innerHTML = html;

    // 1) Upgrade GitHub-style alert blockquotes (> [!NOTE] ...)
    for (const bq of tpl.content.querySelectorAll('blockquote')) {
      const firstP = bq.firstElementChild;
      if (!firstP || firstP.tagName !== 'P') continue;
      const firstNode = firstP.firstChild;
      if (!firstNode || firstNode.nodeType !== Node.TEXT_NODE) continue;
      const m = firstNode.nodeValue.match(/^\s*\[!(NOTE|TIP|IMPORTANT|WARNING|CAUTION)\][ \t]*\n?/i);
      if (!m) continue;
      const info = ALERT_TYPES[m[1].toUpperCase()];
      if (!info) continue;
      firstNode.nodeValue = firstNode.nodeValue.slice(m[0].length);
      if (firstP.firstChild === firstNode && !firstNode.nodeValue && firstP.childNodes[1]?.tagName === 'BR') {
        firstP.childNodes[1].remove();
      }
      if (!firstP.textContent.trim() && !firstP.children.length) firstP.remove();
      bq.classList.add('tp-callout', 'tp-callout-' + info[0]);
      const head = document.createElement('div');
      head.className = 'tp-callout-title';
      head.textContent = info[1];
      bq.prepend(head);
    }

    // 2) Hydrate KaTeX math slots safely into sanitized text nodes (skipping <code> / <pre>)
    if (slots.length) {
      // A placeholder that was not turned into a formula goes back to what was typed (code, attribute values).
      const restore = value => value.replace(TOKEN_RE, (m, id) => slots[Number(id)]?.raw ?? m);
      for (const node of tpl.content.querySelectorAll('*')) {
        for (const attr of [...node.attributes]) {
          if (attr.value.includes(TOKEN_PREFIX)) attr.value = restore(attr.value);
        }
      }
      const walker = document.createTreeWalker(tpl.content, NodeFilter.SHOW_TEXT, {
        acceptNode(node) {
          if (!node.nodeValue || !node.nodeValue.includes(TOKEN_PREFIX)) return NodeFilter.FILTER_REJECT;
          return NodeFilter.FILTER_ACCEPT;
        },
      });
      const targets = [];
      while (walker.nextNode()) targets.push(walker.currentNode);

      for (const textNode of targets) {
        if (textNode.parentElement?.closest('code, pre, .code-wrap')) {
          textNode.nodeValue = restore(textNode.nodeValue);
          continue;
        }
        const raw = textNode.nodeValue;
        TOKEN_RE.lastIndex = 0;
        let last = 0;
        let match;
        const frag = document.createDocumentFragment();
        while ((match = TOKEN_RE.exec(raw)) !== null) {
          if (match.index > last) frag.append(document.createTextNode(raw.slice(last, match.index)));
          const slot = slots[Number(match[1])];
          if (slot) {
            const holder = document.createElement(slot.block ? 'div' : 'span');
            holder.className = slot.display ? 'tp-math-block' : 'tp-math-inline';
            if (slot.display && !slot.block) holder.style.display = 'block';
            if (window.katex && typeof window.katex.renderToString === 'function') {
              try {
                holder.innerHTML = window.katex.renderToString(slot.tex, {
                  displayMode: slot.display,
                  throwOnError: false,
                  strict: false,
                  trust: false,
                });
              } catch {
                holder.textContent = slot.tex;
              }
            } else {
              const fallback = document.createElement('code');
              fallback.textContent = slot.tex;
              holder.append(fallback);
              holder.dataset.tpTex = slot.tex;
              ensureKatex();
            }
            frag.append(holder);
          } else {
            frag.append(document.createTextNode(match[0]));
          }
          last = match.index + match[0].length;
        }
        if (last < raw.length) frag.append(document.createTextNode(raw.slice(last)));
        const parentP = textNode.parentElement;
        textNode.replaceWith(frag);
        // Unwrap display math if it was the sole child of a <p>
        if (parentP && parentP.tagName === 'P' && parentP.childNodes.length === 1 &&
            parentP.firstElementChild?.classList?.contains('tp-math-block')) {
          parentP.replaceWith(parentP.firstElementChild);
        }
      }
    }

    return tpl.innerHTML;
  }

  window.extractMarkdownMath = extractMath;
  window.renderMarkdown = (text, copyable = false) => {
    const {text: prepared, slots} = extractMath(String(text));
    const sanitized = DOMPurify.sanitize(parser.render(prepared, {referenceIndex: 0, codeIndex: 0, copyable}), {
      ALLOWED_TAGS: ['p', 'br', 'h1', 'h2', 'h3', 'h4', 'h5', 'h6', 'ul', 'ol', 'li', 'blockquote', 'strong', 'em', 's', 'hr', 'pre', 'code', 'table', 'thead', 'tbody', 'tr', 'th', 'td', 'a', 'img', 'details', 'summary', 'div', 'span', 'button'],
      ALLOWED_ATTR: ['href', 'src', 'alt', 'title', 'target', 'rel', 'loading', 'referrerpolicy', 'class', 'type', 'start', 'tabindex', 'aria-label', 'aria-pressed', 'data-panel-key', 'data-result-index', 'data-result-key', 'data-file-href', 'data-copy-fragment'],
      ADD_URI_SAFE_ATTR: ['data-result-key', 'data-file-href'],
      ALLOW_DATA_ATTR: false,
    });
    return hydrateRichNodes(sanitized, slots);
  };

  window.updateMarkdown = (node, text, copyable = true) => {
    const details = [...node.querySelectorAll('details')].map(n => ({label: n.querySelector('summary')?.textContent, open: n.open}));
    const code = capturePanels(node);
    const images = new Map([...node.querySelectorAll('.local-image')].map(n => [n.dataset.resultIndex + ':' + n.dataset.resultKey, n]));
    node.innerHTML = window.renderMarkdown(text, copyable);
    for (const image of node.querySelectorAll('.local-image')) {
      const old = images.get(image.dataset.resultIndex + ':' + image.dataset.resultKey);
      if (old) image.replaceWith(old);
    }
    [...node.querySelectorAll('details')].forEach((n, i) => {
      if (details[i]?.label === n.querySelector('summary')?.textContent) n.open = details[i].open;
    });
    restorePanels(node, code);
  };

  document.addEventListener('click', event => {
    const button = event.target.closest('.code-lines');
    if (!button) return;
    const wrap = button.closest('.code-wrap');
    wrap.classList.toggle('original-lines');
    wrap.querySelector('pre').scrollLeft = 0;
    const original = wrap.classList.contains('original-lines');
    setLinesLabel(button,original);
    if (wrap._panelRoot) capturePanels(wrap._panelRoot);
  });
})();
