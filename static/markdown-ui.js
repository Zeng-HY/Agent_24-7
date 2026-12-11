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
    return '<div class="code-wrap" data-panel-key="' + escape(key) + '"><div class="code-head"><span>' + escape(label) + '</span><button class="code-lines" type="button" aria-pressed="false">保持原始行</button><button type="button" class="code-copy" data-copy-fragment="' + escape(JSON.stringify(raw)) + '">复制原文</button></div><pre tabindex="0" aria-label="' + escape(label) + '内容"><code>' + escape(raw) + '</code></pre></div>';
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
  function restorePanels(root, saved = panelStates.get(root) || new Map()) {
    const current = new Map();
    for (const n of root.querySelectorAll('.code-wrap')) {
      const pre = n.querySelector('pre'), key = panelKey(n, root), value = saved.get(key) || {original: false, top: 0, left: 0};
      current.set(key, value);
      n.classList.toggle('original-lines', value.original);
      const button = n.querySelector('.code-lines');
      button.textContent = value.original ? '自动换行' : '保持原始行';
      button.setAttribute('aria-pressed', String(value.original));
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
  parser.renderer.rules.html_block = parser.renderer.rules.html_inline = (tokens, i) =>
    tokens[i].content.replace(/<(script|style)\b[^>]*>[\s\S]*?<\/\1\s*>/gi, '').replace(/<[^>]*>/g, tag => /^<\/?(?:details|summary)\s*>$/i.test(tag) ? tag : '');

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
    if (local(src)) return '<a href="#" class="local-image" data-result-key="' + escape(src) + '" ' + reference(token, env) + '><img loading="lazy" alt="' + alt + '"><span>读取图片</span></a>';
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

  function extractMath(src) {
    if (!src || (!src.includes('$') && !src.includes('\\(') && !src.includes('\\['))) {
      return {text: src, slots: []};
    }
    const slots = [];
    const put = (tex, display) => {
      const id = slots.length;
      slots.push({tex, display});
      return display ? `\n\n${TOKEN_PREFIX}${id}END\n\n` : `${TOKEN_PREFIX}${id}END`;
    };

    let out = '';
    let i = 0;
    const n = src.length;

    while (i < n) {
      // 1) Fenced code block at start of line (``` or ~~~)
      if ((i === 0 || src[i - 1] === '\n') && /^[ \t]{0,3}(`{3,}|~{3,})/.test(src.slice(i, i + 12))) {
        const m = src.slice(i).match(/^[ \t]{0,3}(`{3,}|~{3,})/);
        if (m) {
          const fence = m[1];
          const ch = fence[0];
          const len = fence.length;
          const lineEnd = src.indexOf('\n', i);
          if (lineEnd < 0) { out += src.slice(i); break; }
          let j = lineEnd + 1;
          let closedEnd = n;
          while (j < n) {
            const nextNl = src.indexOf('\n', j);
            const endLine = nextNl < 0 ? n : nextNl;
            const line = src.slice(j, endLine);
            const cm = line.match(/^[ \t]{0,3}(`{3,}|~{3,})[ \t]*$/);
            if (cm && cm[1][0] === ch && cm[1].length >= len) {
              closedEnd = nextNl < 0 ? n : nextNl + 1;
              break;
            }
            if (nextNl < 0) break;
            j = nextNl + 1;
          }
          out += src.slice(i, closedEnd);
          i = closedEnd;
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

      // 4) Display math \[ ... \]
      if (src[i] === '\\' && src[i + 1] === '[') {
        const closeAt = src.indexOf('\\]', i + 2);
        if (closeAt > i + 2) {
          const tex = src.slice(i + 2, closeAt).trim();
          if (tex) {
            out += put(tex, true);
            i = closeAt + 2;
            continue;
          }
        }
      }

      // 5) Inline math \( ... \)
      if (src[i] === '\\' && src[i + 1] === '(') {
        const closeAt = src.indexOf('\\)', i + 2);
        if (closeAt > i + 2 && !src.slice(i + 2, closeAt).includes('\n\n')) {
          const tex = src.slice(i + 2, closeAt).trim();
          if (tex) {
            out += put(tex, false);
            i = closeAt + 2;
            continue;
          }
        }
      }

      // 6) Display math $$ ... $$
      if (src[i] === '$' && src[i + 1] === '$') {
        const closeAt = src.indexOf('$$', i + 2);
        if (closeAt > i + 2) {
          const tex = src.slice(i + 2, closeAt).trim();
          if (tex) {
            out += put(tex, true);
            i = closeAt + 2;
            continue;
          }
        }
      }

      // 7) Single-dollar inline math $ ... $
      if (src[i] === '$' && src[i + 1] !== '$') {
        const prevCh = i > 0 ? src[i - 1] : '';
        const nextCh = i + 1 < n ? src[i + 1] : '';
        // Do not open inline math if preceded by alphanumeric/dollar or followed by whitespace
        if (!/[0-9A-Za-z$]/.test(prevCh) && nextCh && !/\s/.test(nextCh)) {
          let j = i + 1;
          let found = -1;
          while (j < n) {
            const ch = src[j];
            if (ch === '\n' || ch === '`') break;
            if (ch === '\\') { j += 2; continue; }
            if (ch === '$') {
              const beforeClose = src[j - 1];
              const afterClose = j + 1 < n ? src[j + 1] : '';
              if (!/\s/.test(beforeClose) && !/[0-9]/.test(afterClose)) {
                found = j;
              }
              break;
            }
            j++;
          }
          if (found > i + 1 || (found === i + 2 && /[A-Za-zα-ωΑ-Ω]/.test(src[i + 1]))) {
            const inner = src.slice(i + 1, found);
            // Skip plain currency lookalikes such as "$100" when another $ occurred on the line
            if (!/^\d+(?:[.,]\d+)*$/.test(inner)) {
              out += put(inner, false);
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
      const walker = document.createTreeWalker(tpl.content, NodeFilter.SHOW_TEXT, {
        acceptNode(node) {
          if (!node.nodeValue || !node.nodeValue.includes(TOKEN_PREFIX)) return NodeFilter.FILTER_REJECT;
          const p = node.parentElement;
          if (p && p.closest('code, pre, .code-wrap')) return NodeFilter.FILTER_REJECT;
          return NodeFilter.FILTER_ACCEPT;
        },
      });
      const targets = [];
      while (walker.nextNode()) targets.push(walker.currentNode);

      for (const textNode of targets) {
        const raw = textNode.nodeValue;
        TOKEN_RE.lastIndex = 0;
        let last = 0;
        let match;
        const frag = document.createDocumentFragment();
        while ((match = TOKEN_RE.exec(raw)) !== null) {
          if (match.index > last) frag.append(document.createTextNode(raw.slice(last, match.index)));
          const slot = slots[Number(match[1])];
          if (slot) {
            const holder = document.createElement(slot.display ? 'div' : 'span');
            holder.className = slot.display ? 'tp-math-block' : 'tp-math-inline';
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
    const original = wrap.classList.contains('original-lines');
    button.textContent = original ? '自动换行' : '保持原始行';
    button.setAttribute('aria-pressed', String(original));
    if (wrap._panelRoot) capturePanels(wrap._panelRoot);
  });
})();
