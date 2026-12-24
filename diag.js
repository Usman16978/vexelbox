/* VexelBox diagnostics logger (mobile-friendly): records device/GPU info + app events,
 * auto-uploads small batches to the VexelAssist relay /diag endpoint (serverless), and
 * exposes a floating "Diag <ID>" panel with Copy / Download / Send now. */
(function () {
  if (window.VXDiag) return;
  const ENDPOINT = 'https://vexelassist-relay.vexelbox-assist.workers.dev/diag';
  const SK = 'vxdiag_report_id';
  let id = '';
  try { id = sessionStorage.getItem(SK) || ''; } catch (e) {}
  if (!id) {
    id = 'D-' + Math.random().toString(36).slice(2, 8).toUpperCase();
    try { sessionStorage.setItem(SK, id); } catch (e) {}
  }
  const t0 = performance.now();
  const buf = [];
  let sentCount = 0, timer = 0, sending = false, lastSendErr = '';
  const meta = document.querySelector('meta[name="vexelbox-build"]');
  const device = {
    ua: navigator.userAgent || '',
    platform: navigator.platform || '',
    lang: navigator.language || '',
    cores: navigator.hardwareConcurrency || 0,
    memoryGB: navigator.deviceMemory || 0,
    screen: (typeof screen !== 'undefined' && screen.width && screen.height) ? (screen.width + 'x' + screen.height + '@' + (window.devicePixelRatio || 1)) : '',
    viewport: window.innerWidth + 'x' + window.innerHeight,
    touch: navigator.maxTouchPoints || 0,
    coi: (typeof crossOriginIsolated !== 'undefined') ? crossOriginIsolated : false,
    online: navigator.onLine,
    conn: (navigator.connection && (navigator.connection.effectiveType || navigator.connection.type)) || '',
    dnt: navigator.doNotTrack || '',
    page: location.pathname + location.hash,
    build: meta ? meta.content : '',
    uaData: {},
    webgl: '',
    gpu: null
  };
  try {
    const c = document.createElement('canvas');
    const gl = c.getContext('webgl2') || c.getContext('webgl');
    if (gl) {
      const ext = gl.getExtension('WEBGL_debug_renderer_info');
      device.webgl = ext ? (gl.getParameter(ext.UNMASKED_VENDOR_WEBGL) + ' | ' + gl.getParameter(ext.UNMASKED_RENDERER_WEBGL)) : (gl.getParameter(gl.RENDERER) || '');
    }
  } catch (e) {}
  function stamp() { return Math.round(performance.now() - t0); }
  function safeExtra(v) {
    if (v === undefined) return undefined;
    try { const s = JSON.stringify(v); return (s && s.length <= 900) ? JSON.parse(s) : String(s).slice(0, 880) + '…'; } catch (e) { return String(v).slice(0, 400); }
  }
  function schedule() { if (timer) return; timer = setTimeout(() => { timer = 0; flush(); }, 550); }
  function payload(events) {
    return JSON.stringify({ id: id, page: device.page, build: device.build, device: device, events: events });
  }
  function flush() {
    if (sending || sentCount >= buf.length) return;
    const batch = buf.slice(sentCount);
    sending = true;
    try {
      fetch(ENDPOINT, { method: 'POST', headers: { 'Content-Type': 'text/plain;charset=UTF-8' }, body: payload(batch), keepalive: true })
        .then((r) => {
          sending = false;
          if (r && r.ok) { sentCount += batch.length; lastSendErr = ''; }
          else lastSendErr = 'HTTP ' + (r ? r.status : '?');
          if (sentCount < buf.length) schedule();
        })
        .catch((e) => { sending = false; lastSendErr = String((e && e.message) || e).slice(0, 100); });
    } catch (e) { sending = false; lastSendErr = String(e).slice(0, 100); }
  }
  function add(tag, msg, extra) {
    const ev = { t: stamp(), tag: String(tag || '').slice(0, 36), msg: String(msg == null ? '' : msg).slice(0, 700) };
    const x = safeExtra(extra);
    if (x !== undefined) ev.extra = x;
    buf.push(ev);
    if (buf.length > 520) { const drop = buf.length - 520; buf.splice(0, drop); sentCount = Math.max(0, sentCount - drop); }
    schedule();
    render();
  }
  try {
    const oe = console.error, ow = console.warn;
    console.error = function () { try { add('console.error', Array.prototype.map.call(arguments, String).join(' ')); } catch (e) {} return oe.apply(console, arguments); };
    console.warn = function () { try { add('console.warn', Array.prototype.map.call(arguments, String).join(' ')); } catch (e) {} return ow.apply(console, arguments); };
  } catch (e) {}
  window.addEventListener('error', function (e) {
    add('window.error', (e.message || 'error') + ' @' + (e.filename || '') + ':' + (e.lineno || 0) + ':' + (e.colno || 0));
  });
  window.addEventListener('unhandledrejection', function (e) {
    const r = e.reason;
    add('unhandledrejection', (r && (r.message || r)) ? String(r.message || r) : String(r));
  });
  document.addEventListener('visibilitychange', function () { add('visibility', document.visibilityState); });
  window.addEventListener('pagehide', function () {
    try {
      if (sentCount < buf.length && navigator.sendBeacon) {
        navigator.sendBeacon(ENDPOINT, new Blob([payload(buf.slice(sentCount))], { type: 'text/plain;charset=UTF-8' }));
      }
    } catch (e) {}
  });
  (async function gatherDevice() {
    try {
      if (navigator.userAgentData) {
        const b = navigator.userAgentData.brands || [];
        device.uaData.brands = b.map((x) => x.brand + ':' + x.version).join(',');
        device.uaData.mobile = !!navigator.userAgentData.mobile;
        if (navigator.userAgentData.getHighEntropyValues) {
          const h = await navigator.userAgentData.getHighEntropyValues(['model', 'platformVersion', 'architecture', 'bitness']);
          device.uaData.model = h.model || '';
          device.uaData.platformVersion = h.platformVersion || '';
          device.uaData.architecture = h.architecture || '';
          device.uaData.bitness = h.bitness || '';
          device.model = h.model || '';
          device.platformVersion = h.platformVersion || '';
          device.arch = h.architecture || '';
        }
      }
    } catch (e) {}
    try {
      if (navigator.gpu && navigator.gpu.requestAdapter) {
        let ad = null;
        try { ad = await navigator.gpu.requestAdapter({ powerPreference: 'high-performance' }); } catch (e) {}
        if (!ad) { try { ad = await navigator.gpu.requestAdapter(); } catch (e) {} }
        if (ad) {
          let info = {};
          try { info = ad.info || (ad.requestAdapterInfo ? await ad.requestAdapterInfo() : {}) || {}; } catch (e) {}
          const feats = [];
          try { if (ad.features && ad.features.forEach) ad.features.forEach((f) => feats.push(f)); } catch (e) {}
          const lim = {};
          try {
            const l = ad.limits || {};
            ['maxTextureDimension2D', 'maxStorageBufferBindingSize', 'maxBufferSize', 'maxComputeWorkgroupStorageSize', 'maxComputeWorkgroupsPerDimension', 'maxComputeInvocationsPerWorkgroup'].forEach((k) => { if (l[k] !== undefined) lim[k] = l[k]; });
          } catch (e) {}
          device.gpu = { vendor: String(info.vendor || ''), architecture: String(info.architecture || ''), device: String(info.device || ''), description: String(info.description || ''), fallback: !!ad.isFallbackAdapter, features: feats, limits: lim };
        } else {
          device.gpu = { adapter: null };
        }
      } else {
        device.gpu = { unsupported: true };
      }
    } catch (e) { device.gpu = { error: String((e && e.message) || e) }; }
    add('device', 'device-info', device);
  })();
  let panel = null, pre = null, fab = null;
  function getText() {
    const lines = [];
    lines.push('VexelBox Diagnostic Report ID: ' + id);
    lines.push('Page: ' + device.page + ' | Build: ' + device.build);
    lines.push('Device: ' + JSON.stringify(device));
    buf.forEach((e) => {
      let s = '[' + e.t + 'ms] ' + e.tag + ': ' + e.msg;
      if (e.extra !== undefined) { try { s += ' ' + JSON.stringify(e.extra); } catch (x) {} }
      lines.push(s);
    });
    if (lastSendErr) lines.push('Last upload error: ' + lastSendErr);
    return lines.join('\n');
  }
  function render() { if (!pre) return; try { pre.textContent = getText(); pre.scrollTop = pre.scrollHeight; } catch (e) {} }
  function download() {
    try {
      const b = new Blob([getText()], { type: 'text/plain' });
      const a = document.createElement('a');
      a.href = URL.createObjectURL(b); a.download = 'vexelbox-diag-' + id + '.txt';
      document.body.appendChild(a); a.click();
      setTimeout(() => { try { URL.revokeObjectURL(a.href); a.remove(); } catch (e) {} }, 2000);
    } catch (e) {}
  }
  function copy() {
    try {
      const t = getText();
      if (navigator.clipboard && navigator.clipboard.writeText) navigator.clipboard.writeText(t).then(() => add('diag', 'log copied')).catch(() => {});
      else { const ta = document.createElement('textarea'); ta.value = t; document.body.appendChild(ta); ta.select(); document.execCommand('copy'); ta.remove(); }
    } catch (e) {}
  }
  function mountUI() {
    if (fab || !document.body) return;
    fab = document.createElement('button');
    fab.type = 'button';
    fab.textContent = 'Diag ' + id;
    fab.title = 'Diagnostics log for this page';
    fab.style.cssText = 'position:fixed;left:8px;bottom:8px;z-index:99998;font:700 11px/1.2 system-ui,sans-serif;color:#fff;background:#1F7A6B;border:0;border-radius:999px;padding:7px 10px;box-shadow:0 4px 14px rgba(0,0,0,.3);cursor:pointer;opacity:.9';
    fab.onclick = function () {
      if (panel) { panel.remove(); panel = null; pre = null; return; }
      panel = document.createElement('div');
      panel.style.cssText = 'position:fixed;inset:8px;z-index:99999;background:#101413;color:#e8f0ec;border-radius:12px;padding:9px;display:flex;flex-direction:column;gap:8px;font:11px/1.4 ui-monospace,SFMono-Regular,Menlo,monospace;box-shadow:0 10px 44px rgba(0,0,0,.65)';
      const bar = document.createElement('div');
      bar.style.cssText = 'display:flex;gap:6px;flex-wrap:wrap;align-items:center';
      const title = document.createElement('b');
      title.textContent = 'Diagnostics · ' + id;
      title.style.cssText = 'font:700 12px system-ui;margin-right:auto';
      bar.appendChild(title);
      function btn(txt, bg, fn) {
        const b = document.createElement('button'); b.type = 'button'; b.textContent = txt;
        b.style.cssText = 'border:0;border-radius:8px;padding:7px 9px;font:700 11px system-ui;cursor:pointer;color:#fff;background:' + bg;
        b.onclick = fn; return b;
      }
      bar.appendChild(btn('Send now', '#E0402A', function () { lastSendErr = ''; flush(); add('diag', 'manual send'); }));
      bar.appendChild(btn('Copy', '#3A342E', copy));
      bar.appendChild(btn('Download', '#3A342E', download));
      bar.appendChild(btn('Close', '#444', function () { panel.remove(); panel = null; pre = null; }));
      panel.appendChild(bar);
      pre = document.createElement('pre');
      pre.style.cssText = 'flex:1;overflow:auto;white-space:pre-wrap;word-break:break-word;margin:0;background:#0b0e0d;border-radius:8px;padding:8px;-webkit-user-select:text;user-select:text';
      panel.appendChild(pre);
      document.body.appendChild(panel);
      render();
    };
    document.body.appendChild(fab);
  }
  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', mountUI); else mountUI();
  window.VXDiag = { id: id, add: add, flush: flush, getText: getText, download: download, copy: copy, device: device, events: buf };
})();
