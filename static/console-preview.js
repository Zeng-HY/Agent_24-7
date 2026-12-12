(() => {
  'use strict';
  const panels = new WeakMap();
  const node = (tag, cls, value) => {
    const el = document.createElement(tag);
    if (cls) el.className = cls;
    if (value != null) el.textContent = value;
    return el;
  };
  function button(parent, title, action) {
    const b = node('button', '', title);
    b.type = 'button';
    b.onclick = action;
    parent.append(b);
    return b;
  }
  function search(parent, label) {
    const input = node('input');
    input.type = 'search';
    input.placeholder = label;
    input.setAttribute('aria-label', label);
    parent.append(input);
    return input;
  }
  const stripLine = path => path.replace(/#L\d+$/i, '');
  const base = path => stripLine(path).split(/[\\/]/).filter(Boolean).pop();
  function parentDir(path) {
    const clean = path.replace(/[\\/]+$/, '');
    if (!clean) return path;
    const i = Math.max(clean.lastIndexOf('/'), clean.lastIndexOf('\\'));
    if (i < 0) return /^[A-Za-z]:$/.test(clean) ? path : '.';
    if (/^[/\\]{2}[^/\\]+[/\\][^/\\]+$/.test(clean)) return path;
    return clean.slice(0, i + (i === 0 || /^[A-Za-z]:$/.test(clean.slice(0,i)) ? 1 : 0));
  }
  function isPreviewableHref(value) {
    if (typeof value !== 'string') return false;
    const path = value.trim();
    if (!path || /[\x00-\x1f]/.test(path) || /^[#?]|^\/\//.test(path)) return false;
    return /^file:\/\//i.test(path) || /^[a-z]:[\\/]/i.test(path) || !/^[a-z][\w+.-]*:/i.test(path);
  }
  function formatSize(n) {
    if (n == null || !Number.isFinite(+n)) return '';
    return n >= 1048576 ? (n / 1048576).toFixed(1) + ' MB' : +(n / 1024).toFixed(1) + ' KB';
  }
  function format(m) {
    const ext = (m.ext || base(m.name || m.path || '')?.split('.').pop() || '').replace(/^\./,'').toLowerCase();
    if (m.view === 'folder' || m.kind === 'folder') return 'folder';
    if (m.preview === 'pdf' || /^(pdf|docx?|xlsx?|pptx?)$/.test(ext)) return 'pdf';
    if (/^(md|mdown|markdown)$/.test(ext) || /\.md\.resolved(?:\.\d+)?$/i.test(m.name||'')) return 'markdown';
    if (/^html?$/.test(ext)) return 'html';
    if (/^(csv|tsv)$/.test(ext)) return 'table';
    if (/^(png|jpe?g|gif|svg|webp|bmp|avif|ico)$/.test(ext)) return 'image';
    if (ext === 'zip') return 'archive';
    return m.view || m.kind || 'text';
  }
  async function postJsonAbortable(url, body, signal) {
    const r = await fetch(url, {
      method: 'POST',
      headers: {'Content-Type': 'application/json', 'X-Teleply-Protocol': '2'},
      body: JSON.stringify(body || {}),
      signal,
    });
    let j = null;
    try { j = await r.json(); } catch {}
    if (!r.ok) throw Error((j && (j.error || j.text)) || ('HTTP ' + r.status));
    return j;
  }
  async function fetchBinaryBlob(args, signal) {
    const r = await fetch('/api/console/preview-binary', {
      method: 'POST',
      headers: {'Content-Type': 'application/json', 'X-Teleply-Protocol': '2'},
      body: JSON.stringify(args || {}),
      signal,
    });
    if (!r.ok) {
      let j = null;
      try { j = await r.json(); } catch {}
      throw Error((j && (j.error || j.text)) || ('HTTP ' + r.status));
    }
    return await r.blob();
  }
  async function fetchPreview(req, signal) {
    const {target, file} = req;
    const args = file ? {app:target?.app, id:target?.id, file_id:file.id, href:file.path || '',
      cwd:target?.cwd || '', line:req.line || file.line} : {literal:!!req.literal,href:req.href || req.path || '', cwd:req.cwd || target?.cwd || '', line:req.line || null};
    let meta;
    try {
      meta = await postJsonAbortable('/api/console/preview-local', {...args, defer_binary: true}, signal);
      if (!meta || meta.ok === false) throw Error(meta?.error || '本地预览不可用');
    } catch (error) {
      if (signal?.aborted) throw error;
      if (!file || !window.artifactPreview?.adapter || signal.aborted) throw error;
      const a = window.artifactPreview.adapter(target,file);
      const m = {...file, ...await a.meta(signal)};
      const type = format(m);
      if (type === 'archive') return {...m, ...await a.zip(signal)};
      if (type === 'pdf' || type === 'image') {
        const get = type === 'pdf' && m.preview === 'pdf' ? a.pdf : a.bytes;
        return {...m, bytes:await get(signal,64 << 20)};
      }
      if (['markdown','html','code','table','text','svg'].includes(type)) {
        try {
          const data = await a.text(signal);
          if (typeof data.text !== 'string') throw Error('未取得文本');
          return {...m, ...data};
        }
        catch (e) {
          if (signal.aborted) throw e;
          return {...m, text:window.artifactPreview.decode(await a.bytes(signal,3 << 20))};
        }
      }
      return m;
    }
    meta = {...file, ...meta};
    if (meta.binary_stream && !meta.b64 && !meta.blob && !signal.aborted) {
      meta.blob = await fetchBinaryBlob({...args, want_pdf: format(meta) === 'pdf'}, signal);
    } else if (format(meta) === 'pdf' && !meta.b64 && !meta.blob && !signal.aborted) {
      const converted = await postJsonAbortable('/api/console/preview-local', {...args, want_pdf: true}, signal);
      if (!converted?.b64 && !converted?.binary_stream) throw Error(converted?.error || '未取得 PDF 预览');
      Object.assign(meta, converted);
      if (meta.binary_stream && !meta.b64 && !signal.aborted) {
        meta.blob = await fetchBinaryBlob({...args, want_pdf: true}, signal);
      }
    }
    return meta;
  }

  let scriptLoad;
  function highlightLibrary() {
    let link = document.getElementById('code-theme');
    if (!link) {
      link = node('link');
      link.id = 'code-theme';
      link.rel = 'stylesheet';
      document.head.append(link);
    }
    const sync = () => { link.href = '/highlight/code-' + (document.documentElement.dataset.theme === 'dark' ? 'dark' : 'light') + '.css?v=11.12.0'; };
    if (!link.dataset.cprev) {
      link.dataset.cprev = '1';
      sync();
      window.addEventListener('teleply-theme-change',sync);
    }
    if (window.hljs) return Promise.resolve(window.hljs);
    if (!scriptLoad) scriptLoad = new Promise(resolve => {
      const script = node('script');
      script.src = '/highlight/highlight.min.js?v=11.12.0';
      script.onload = () => resolve(window.hljs);
      script.onerror = () => { script.remove(); scriptLoad = null; resolve(null); };
      document.head.append(script);
    });
    return scriptLoad;
  }
  function codePage(body,m,line) {
    const tools = node('div','cprev-tools'), list = node('div','cprev-lines');
    const input = search(tools,'查找文本'), count = node('output');
    const strings = m.text.split(/\r\n?|\n/);
    let hits = [], hitSet = new Set(), index = -1;

    // Virtual scrolling for large files (> 2000 lines): keeps DOM under ~100 rows even for 100k+ line logs.
    if (strings.length > 2000) {
      const ROW_H = 22, OVERSCAN = 18;
      list.style.position = 'relative';
      const spacer = node('div','cprev-virtual-spacer');
      spacer.style.height = (strings.length * ROW_H) + 'px';
      spacer.style.position = 'relative';
      const viewport = node('div','cprev-virtual-window');
      viewport.style.position = 'absolute';
      viewport.style.left = '0';
      viewport.style.right = '0';
      spacer.append(viewport);
      list.append(spacer);

      let lastRange = '';
      function renderWindow(force = false) {
        const scrollTop = list.scrollTop || 0;
        const viewH = list.clientHeight || 640;
        const start = Math.max(0, Math.floor(scrollTop / ROW_H) - OVERSCAN);
        const end = Math.min(strings.length, Math.ceil((scrollTop + viewH) / ROW_H) + OVERSCAN);
        const key = start + ':' + end;
        if (!force && key === lastRange) return;
        lastRange = key;
        viewport.style.top = (start * ROW_H) + 'px';
        const frag = document.createDocumentFragment();
        for (let i = start; i < end; i++) {
          const row = node('div','cprev-line');
          row.style.height = ROW_H + 'px';
          row.style.overflow = 'hidden';
          if (hitSet.has(i)) row.classList.add('hit');
          if (i === line - 1) row.classList.add('selected');
          row.append(node('span','cprev-number',i+1),node('code','',strings[i]));
          frag.append(row);
        }
        viewport.replaceChildren(frag);
      }
      function jumpVirtual(i) {
        if (!hits.length) return;
        index = (i + hits.length) % hits.length;
        list.scrollTop = Math.max(0, hits[index] * ROW_H - (list.clientHeight || 400) / 2);
        renderWindow(true);
        count.textContent = (index+1) + ' / ' + hits.length;
      }
      button(tools,'↑',()=>jumpVirtual(index < 0 ? hits.length-1 : index-1));
      button(tools,'↓',()=>jumpVirtual(index+1));
      tools.append(count);
      body.append(tools,list);
      let raf = 0;
      list.addEventListener('scroll', () => {
        if (!raf) raf = requestAnimationFrame(() => { raf = 0; renderWindow(false); });
      }, {passive: true});
      input.oninput = () => {
        hits = []; index = -1;
        const q = input.value.toLowerCase();
        if (q) {
          for (let i = 0; i < strings.length; i++) {
            if (strings[i].toLowerCase().includes(q)) hits.push(i);
          }
        }
        hitSet = new Set(hits);
        count.textContent = q ? hits.length + ' 行' : '';
        renderWindow(true);
      };
      input.onkeydown = e => { if (e.key === 'Enter') jumpVirtual(e.shiftKey && index < 0 ? hits.length-1 : index+(e.shiftKey?-1:1)); };
      renderWindow(true);
      if (line >= 1 && line <= strings.length) {
        requestAnimationFrame(() => {
          if (!list.isConnected) return;
          list.scrollTop = Math.max(0, (line - 1) * ROW_H - (list.clientHeight || 400) / 2);
          renderWindow(true);
        });
      }
      return;
    }

    function jump(i) {
      if (!hits.length) return;
      index = (i + hits.length) % hits.length;
      rows[hits[index]].scrollIntoView({block:'center',behavior:'smooth'});
      count.textContent = (index+1) + ' / ' + hits.length;
    }
    button(tools,'↑',()=>jump(index < 0 ? hits.length-1 : index-1));
    button(tools,'↓',()=>jump(index+1));
    tools.append(count);
    const wrap = button(tools,'自动换行',()=>wrap.setAttribute('aria-pressed',String(list.classList.toggle('wrap'))));
    list.classList.add('wrap');
    wrap.setAttribute('aria-pressed','true');
    const rows = strings.map((s,i) => {
      const row = node('div','cprev-line');
      row.append(node('span','cprev-number',i+1),node('code','',s));
      list.append(row);
      return row;
    });
    body.append(tools,list);
    input.oninput = () => {
      hits = []; index = -1;
      const q = input.value.toLowerCase();
      rows.forEach((r,i)=>{
        const hit = Boolean(q && strings[i].toLowerCase().includes(q));
        r.classList.toggle('hit',hit);
        if (hit) hits.push(i);
      });
      count.textContent = q ? hits.length + ' 行' : '';
    };
    input.onkeydown = e => { if (e.key === 'Enter') jump(e.shiftKey && index < 0 ? hits.length-1 : index+(e.shiftKey?-1:1)); };
    if (rows[line-1]) {
      rows[line-1].classList.add('selected');
      requestAnimationFrame(()=>{ if (list.isConnected) rows[line-1].scrollIntoView({block:'center',behavior:'smooth'}); });
    }
    const lang = m.lang || (m.ext || m.name?.split('.').pop() || '').replace(/^\./,'');
    if (lang && m.text.length <= 200*1024 && window.DOMPurify) highlightLibrary().then(lib=>{
      if (!list.isConnected || !lib?.getLanguage(lang)) return;
      // Keep token spans across lines while retaining selectable, numbered rows.
      const tokens = window.DOMPurify.sanitize(lib.highlight(m.text,{language:lang}).value,
        {RETURN_DOM_FRAGMENT:true, ALLOWED_TAGS:['span'], ALLOWED_ATTR:['class']});
      const walker = document.createTreeWalker(tokens,NodeFilter.SHOW_TEXT);
      let i = 0;
      rows.forEach(r=>r.lastChild.replaceChildren());
      while (walker.nextNode()) {
        const t = walker.currentNode;
        const classes = [];
        for (let p=t.parentElement;p;p=p.parentElement) classes.push(...p.classList);
        t.data.split(/\r\n?|\n/).forEach((part,j)=>{
          if (j) i++;
          if (part) rows[i]?.lastChild.append(node('span',classes.join(' '),part));
        });
      }
    });
  }
  function parseTable(text, sep) {
    const rows = [];
    let row = [], cell = '', quoted = false;
    for (let i=0;i<text.length;i++) {
      const c = text[i];
      if (c === '"' && quoted && text[i+1] === '"') { cell += c; i++; }
      else if (c === '"' && (quoted || !cell)) quoted = !quoted;
      else if (!quoted && c === sep) { row.push(cell); cell=''; }
      else if (!quoted && /[\r\n]/.test(c)) {
        if (c === '\r' && text[i+1] === '\n') i++;
        row.push(cell); rows.push(row); row=[]; cell='';
      } else cell += c;
    }
    if (cell || row.length || text.endsWith('"')) { row.push(cell); rows.push(row); }
    return rows;
  }
  function tablePage(body,m) {
    const tools = node('div','cprev-tools'), scroll = node('div','cprev-scroll'), table = node('table');
    const input = search(tools,'筛选表格');
    const rows = parseTable(m.text,/tsv$/i.test(m.ext || m.name) ? '\t' : ',');
    const head = table.createTHead().insertRow(), tbody = table.createTBody();
    (rows.shift() || []).forEach(v=>head.append(node('th','',v)));
    for (const cells of rows) {
      const row = tbody.insertRow();
      cells.forEach(v=>row.append(node('td','',v)));
    }
    input.oninput = ()=>Array.from(tbody.rows).forEach((r,i)=>{ r.hidden = !rows[i].some(v=>v.toLowerCase().includes(input.value.toLowerCase())); });
    scroll.append(table); body.append(tools,scroll);
  }
  function imagePage(body,url,name) {
    const tools = node('div','cprev-tools'), stage = node('div','cprev-image'), img = node('img');
    let scale = 1, x = 0, y = 0, fit = true, drag;
    function paint() {
      const s = fit ? Math.min(stage.clientWidth/img.naturalWidth, stage.clientHeight/img.naturalHeight,1) : scale;
      if (!Number.isFinite(s)) return;
      scale = s;
      img.style.transform = 'translate(-50%,-50%) translate('+x+'px,'+y+'px) scale('+s+')';
    }
    function zoom(s) { fit = false; scale = Math.max(.02,Math.min(16,s)); paint(); }
    button(tools,'适应',()=>{fit=true; x=y=0; paint();});
    button(tools,'100%',()=>{x=y=0; zoom(1);});
    button(tools,'−',()=>zoom(scale/1.25));
    button(tools,'+',()=>zoom(scale*1.25));
    stage.onwheel = e=>{ e.preventDefault(); zoom(scale*(e.deltaY<0?1.12:1/1.12)); };
    stage.onpointerdown = e=>{stage.setPointerCapture(e.pointerId); drag=[e.clientX-x,e.clientY-y];};
    stage.onpointermove = e=>{ if (drag) {x=e.clientX-drag[0]; y=e.clientY-drag[1]; paint();} };
    stage.onlostpointercapture = ()=>{drag=null;};
    img.alt=name; img.draggable=false; img.onload=paint;
    img.onerror=()=>stage.replaceChildren(node('p','','图片无法显示'));
    img.src=url;
    body.append(tools,stage); stage.append(img);
    const resize = new ResizeObserver(paint);
    resize.observe(stage);
    return ()=>resize.disconnect();
  }
  function listing(body,m,folder,navigate,owner) {
    const tools=node('div','cprev-tools'), list=node('div','cprev-scroll');
    const input=search(tools,folder?'筛选文件和文件夹':'筛选压缩包内容');
    for (const entry of m.entries || []) {
      const dir=entry.is_dir ?? entry.dir;
      const row=node(folder?'button':'div','cprev-entry');
      const time=entry.modified;
      row.append(node('span','cprev-entry-kind',dir?'目录':'文件'),node('span','cprev-entry-name',entry.name),
        node('small','',dir?'':formatSize(entry.size)),node('small','',typeof time==='number'?new Date(time*(time<1e12?1000:1)).toLocaleString():time));
      if (folder) {
        row.type='button';
        row.onclick=()=>navigate(entry.path || entry.name,m.path,entry.name,!!entry.path);
        window.consoleFileMenu?.bind(row,{origin:'preview',owner,href:entry.path||entry.name,cwd:m.path,literal:!!entry.path});
      }
      list.append(row);
    }
    const empty=node('p','cprev-note');
    function filter() {
      let visible=0;
      for (const r of list.children) {
        r.hidden=!r.children[1].textContent.toLowerCase().includes(input.value.toLowerCase());
        if (!r.hidden) visible++;
      }
      empty.textContent=input.value?'没有匹配项':'目录为空';
      empty.hidden=!!visible;
    }
    input.oninput=filter; filter();
    body.append(tools,list,empty);
  }
  // Resolve image links against the document, never against the web server.
  const raster = /\.(?:png|jpe?g|webp|gif|bmp|avif|ico|svg)$/i;
  async function localPicture(href, cwd, signal) {
    if (!isPreviewableHref(href) || !raster.test(href)) throw Error('不支持此图片路径');
    const blob = await fetchBinaryBlob({href, cwd, want_pdf:false}, signal);
    if (!blob.size || !/^image\//i.test(blob.type)) throw Error('不是图片');
    return blob;
  }
  function dataURL(blob) {
    return new Promise((resolve, reject) => {
      const reader = new FileReader();
      reader.onload = () => resolve(reader.result);
      reader.onerror = () => reject(reader.error);
      reader.readAsDataURL(blob);
    });
  }
  let htmlFonts;
  async function htmlReadingView(frame, text, cwd, signal) {
    // Sandboxed srcdoc cannot inherit the outer document's fonts or relative paths.
    htmlFonts ||= Promise.all(['normal','italic'].map(async style => {
      const response = await fetch('/fonts/source-serif-4-latin-' + style + '.woff2');
      if (!response.ok) throw Error('字体加载失败');
      const src = await dataURL(await response.blob());
      return '@font-face{font-family:"Source Serif 4";font-style:'+style+';font-weight:200 900;src:url("'+src+'") format("woff2")}';
    })).then(rows=>rows.join('')).catch(()=>{htmlFonts=null;return '';});
    const safe = window.DOMPurify.sanitize(text,{
      RETURN_DOM_FRAGMENT:true,
      ALLOWED_TAGS:['main','article','section','div','header','footer','aside','span','p','b','strong','i','em','li','ol','ul','h1','h2','h3','h4','h5','h6','s','small','mark','table','tbody','thead','tfoot','tr','th','td','caption','figure','figcaption','img','code','pre','kbd','blockquote','details','summary','hr','br','sub','sup','dl','dt','dd'],
      ALLOWED_ATTR:['src','alt','title','colspan','rowspan','start','open','dir','lang'],
      ALLOW_DATA_ATTR:false
    });
    const images = [...safe.querySelectorAll('img')];
    // Only inline local images into the isolated frame. Never load a web URL as a file.
    let total=0;
    for (const img of images) {
      if (signal.aborted || !frame.isConnected) return;
      const src=img.getAttribute('src') || '';
      if (/^data:image\/(?:png|jpeg|gif|webp);base64,/i.test(src)) continue;
      img.removeAttribute('src');
      try {
        if (total >= 32<<20) throw Error('图片合计过大');
        const blob=await localPicture(src,cwd,signal);
        total+=blob.size;
        if(total>32<<20)throw Error('图片合计过大');
        img.src=await dataURL(blob);
      } catch {img.replaceWith(node('span','',img.alt || '图片不可用'));}
    }
    const content=document.createElement('template');
    content.content.append(safe);
    const fonts=await htmlFonts;
    if(signal.aborted || !frame.isConnected)return;
    frame.srcdoc='<meta charset="utf-8"><meta http-equiv="Content-Security-Policy" content="default-src \'none\'; img-src data:; font-src data:; style-src \'unsafe-inline\'; form-action \'none\'"><style>'+
      fonts+'body{margin:16px;color:'+(document.documentElement.dataset.theme==='dark'?'#eee':'#202632')+';font:16px/1.72 "Source Serif 4","Microsoft YaHei UI",sans-serif;overflow-wrap:anywhere}'+
      'ul,ol{padding-left:1.5em}h1,h2,h3{line-height:1.35}img{max-width:100%;height:auto}figure{margin:1em 0}pre,blockquote{margin:1em 0;border-left:3px solid #829ad0;padding:.5em .9em;white-space:pre-wrap}code,kbd,pre{font-family:Consolas,monospace;font-size:.92em;overflow-wrap:anywhere}table{display:block;overflow:auto;border-collapse:collapse}td,th{border:1px solid #8893a74d;padding:5px 9px}</style>'+content.innerHTML;
  }

  // Only visible pictures allocate blobs. Disposing a tab or replacing a reply
  // releases both the pending request and its object URLs.
  function attachImages(container, target, cwd, files=[], navigate) {
    const urls = [], cancel = new AbortController();
    const links = [...container.querySelectorAll('.local-image[data-result-key]')];
    if (!links.length) return () => {};
    const observer = new IntersectionObserver(entries => {
      for (const entry of entries) {
        if (!entry.isIntersecting) continue;
        const a=entry.target, img=a.querySelector('img'), caption=a.querySelector('span');
        observer.unobserve(a);
        if(!img)continue;
        const href=a.dataset.resultKey || '';
        const fail=()=>{img.removeAttribute('src'); if(caption)caption.textContent=img.alt ? '图片不可用 · '+img.alt : '图片不可用';};
        img.onerror=fail;
        img.onload=()=>{if(caption)caption.hidden=true;};
        const file=files.find(f=>f.id && f.path && f.path===href);
        if (file && target?.id) {
          img.src='/api/file'+(file.thumb?'/thumb':'')+'?'+new URLSearchParams({app:target.app,id:target.id,file:file.id,w:1280});
        } else localPicture(href,cwd,cancel.signal).then(blob=>{
          if(cancel.signal.aborted || !a.isConnected)return;
          const url=URL.createObjectURL(blob); urls.push(url); img.src=url;
        }).catch(fail);
      }
    },{rootMargin:'200px'});
    for (const a of links) {
      const href=a.dataset.resultKey;
      a.href='#';
      a.onclick=e=>{
        e.preventDefault();e.stopPropagation();
        if(navigate)navigate(href,cwd,base(href));
        else window.consoleAuxUI?.openPreview({target,href,cwd,title:base(href)});
      };
      window.consoleFileMenu?.bind(a,{origin:navigate?'preview':'sidechat',owner:target,href,cwd});
      observer.observe(a);
    }
    return ()=>{observer.disconnect();cancel.abort();urls.forEach(url=>URL.revokeObjectURL(url));};
  }

  function openInContainer(containerEl, req, hooks = {}) {
    panels.get(containerEl)?.destroy();
    const root=node('section','cprev'), bar=node('div','cprev-toolbar'), body=node('div','cprev-body');
    root.append(bar,body); containerEl.replaceChildren(root);
    const history=[];
    let current=req, abort, url, disposeView, title='', dead=false;
    function cleanup() {
      disposeView?.(); disposeView=null;
      if (url) URL.revokeObjectURL(url);
      url=null;
    }
    function navigate(href,cwd,name,literal=false) {
      if (!isPreviewableHref(href)) return;
      const next={href:literal?href:stripLine(href), literal,cwd, name, target:current.target,line:Number(/#L(\d+)$/i.exec(href)?.[1]) || null};
      history.push(current); current=next;
      refresh(); hooks.onNavigateFile?.({href,cwd,name});
    }
    function back() { current=history.pop(); refresh(); }
    async function refresh() {
      if (dead) return;
      abort?.abort(); abort=new AbortController();
      const signal=abort.signal, request=current;
      cleanup();
      let path=request.file?.path || request.href || request.path || '';
      const cwd=request.cwd || request.target?.cwd || '';
      title=request.file?.name || request.name || base(path) || path || '文件预览';
      bar.replaceChildren();
      if (history.length) button(bar,'‹ 返回上个文件',back);
      const tag=node('span','cprev-kind','文件'), label=node('strong','cprev-title',title), detail=node('small');
      label.title=path;label.tabIndex=0;
      const menuTarget={origin:'preview',owner:{...request.target},file:request.file,href:path,cwd,literal:request.literal,line:request.line};
      containerEl._consoleFileTarget=menuTarget;
      window.consoleFileMenu?.bind(label,menuTarget);
      bar.append(tag,label,detail);
      const native = mode=>async()=>{
        try {
          const r=await window.api('/api/console/open-local',{app:request.target?.app,id:request.target?.id,file_id:request.file?.id,href:path,literal:!!menuTarget.literal,cwd,mode});
          if (r?.ok===false) throw Error(r.error || '操作失败');
        } catch(e) { if (!signal.aborted) detail.textContent=e.message; }
      };
      const open=button(bar,'本机打开',native('open'));
      button(bar,'定位',native('reveal'));
      body.replaceChildren(node('p','cprev-note','正在读取…'));
      hooks.onTitle?.(title,path);
      try {
        const m=await fetchPreview(request,signal);
        if (signal.aborted) return;
        path=m.path || path;
        if (m.path) Object.assign(menuTarget,{href:m.path,literal:true});
        title=m.name || title; label.textContent=title; label.title=path;
        hooks.onTitle?.(title,path);
        if (signal.aborted) return;
        const type=format(m), line=Number(String(request.line || request.file?.line || m.line || /#L(\d+)$/i.exec(request.href || request.path || path)?.[1] || '').replace(/^#?L/i,''));
        tag.textContent=({markdown:'Markdown',folder:'目录',table:'表格',image:'图片',archive:'压缩包',code:'代码',text:'文本',pdf:'PDF',html:'HTML'})[type] || type;
        detail.textContent=[formatSize(m.size),line?'第 '+line+' 行':'',m.truncated?'部分内容':''].filter(Boolean).join(' · ');
        body.replaceChildren();
        if (typeof m.text==='string') {
          button(bar,'复制',async()=>{
            try { await navigator.clipboard.writeText(m.text); if (!signal.aborted) detail.textContent='已复制'; }
            catch { if (!signal.aborted) detail.textContent='复制失败，请选中文本复制'; }
          });
        }
        if (type==='folder' || type==='archive') {
          if (type==='folder') {
            open.textContent='在资源管理器打开';
            const parent=parentDir(path);
            button(bar,'上级目录',()=>navigate(parent,path,base(parent))).disabled=parent===path;
          }
          listing(body,m,type==='folder',navigate,request.target);
        } else if (type==='pdf' || type==='image' || type==='svg') {
          const svg=type==='svg' || /\.svg$/i.test(title) || /^\.?svg$/i.test(m.ext);
          const mime=type==='pdf'?'application/pdf':svg?'image/svg+xml':/^image\//.test(m.mime)?m.mime:'application/octet-stream';
          if (m.blob instanceof Blob) {
            if (!m.blob.size) throw Error('未取得预览内容');
            if (type==='pdf') {
              const head = new TextDecoder().decode(await m.blob.slice(0,5).arrayBuffer());
              if (head !== '%PDF-') throw Error('文件缺少 PDF 标头');
            }
            url = URL.createObjectURL(m.blob.type === mime ? m.blob : new Blob([m.blob], {type: mime}));
          } else {
            let bytes=m.bytes;
            if (!bytes && m.b64) bytes=Uint8Array.from(atob(m.b64),c=>c.charCodeAt(0));
            if (svg && m.text!=null) bytes=new TextEncoder().encode(m.text);
            if (!bytes?.byteLength) throw Error('未取得预览内容');
            if (type==='pdf' && new TextDecoder().decode(bytes.slice(0,5))!=='%PDF-') throw Error('文件缺少 PDF 标头');
            url=URL.createObjectURL(new Blob([bytes],{type:mime}));
          }
          if (type==='pdf') {
            const frame=node('iframe','cprev-frame'); frame.title=title; frame.src=url; body.append(frame);
          } else disposeView=imagePage(body,url,title);
        } else if (typeof m.text!=='string') {
          body.append(node('p','cprev-note','此文件可在本机打开'));
        } else if (type==='table') tablePage(body,m);
        else if (type==='markdown' || type==='html') {
          const switcher=node('div','cprev-switch');
          bar.insertBefore(switcher,open);
          const read=button(switcher,'阅读视图',()=>show(false)), src=button(switcher,'查看源码',()=>show(true));
          function show(source) {
            disposeView?.(); disposeView=null;
            read.setAttribute('aria-pressed',String(!source)); src.setAttribute('aria-pressed',String(source));
            body.replaceChildren();
            if (source) return codePage(body,m,line);
            if (type==='html') {
              const frame=node('iframe','cprev-frame');
              frame.title=title; frame.setAttribute('sandbox',''); frame.referrerPolicy='no-referrer';
              body.append(frame);
              const view = new AbortController();
              disposeView = () => view.abort();
              htmlReadingView(frame, m.text, parentDir(path), view.signal).catch(err=>{
                if (!view.signal.aborted) frame.replaceWith(node('p','cprev-note',err.message));
              });
              return;
            }
            const article=node('article','cprev-markdown reply-text');
            article.innerHTML=window.renderMarkdown(m.text,true);
            disposeView = attachImages(article,request.target,parentDir(path),[],navigate);
            for (const a of article.querySelectorAll('a:not(.local-image)')) {
              const href=a.dataset.fileHref || a.dataset.resultKey || a.getAttribute('href');
              if (!isPreviewableHref(href)) continue;
              window.consoleFileMenu?.bind(a,{origin:'preview',owner:request.target,href,cwd:parentDir(path)});
              a.href='#';
              a.onclick=e=>{
                e.preventDefault(); e.stopPropagation();
                const local=href;
                const parent=parentDir(path);
                const absolute=/^(?:file:\/\/|[a-z]:[\\/]|[\\/])/i.test(parent);
                const directory=parent==='.' ? cwd : absolute || !cwd ? parent : cwd+'/'+parent;
                navigate(local,directory,base(local));
              };
            }
            body.append(article);
          }
          show(false);
        } else codePage(body,m,line);
      } catch (e) {
        if (!signal.aborted) body.replaceChildren(node('p','cprev-note',e.message || '预览失败'));
      }
    }
    const controller={refresh,getTitle:()=>title,destroy(){
      if (dead) return;
      dead=true; abort?.abort(); cleanup(); root.remove(); panels.delete(containerEl);
    }};
    panels.set(containerEl,controller); refresh();
    return controller;
  }
  function tabMenu(event){
    const tab=event.target.closest?.('.console-aux-tab');
    if(!tab)return;
    const index=[...tab.parentNode.children].indexOf(tab);
    const panel=tab.closest('#consoleAuxPane')?.querySelector('.console-aux-body')?.children[index];
    if(panel?._consoleFileTarget)window.consoleFileMenu?.open(event,{...panel._consoleFileTarget,anchor:tab,
      closeTab:()=>tab.querySelector('.console-aux-tab-close')?.click()});
  }
  document.addEventListener('contextmenu',tabMenu);
  document.addEventListener('keydown',e=>{if(e.key==='ContextMenu'||(e.shiftKey&&e.key==='F10'))tabMenu(e);});
  window.consolePreviewUI={openInContainer,isPreviewableHref,attachImages};
})();
