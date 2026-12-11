/* VEXELBOX — shared last-image state across tools (session only) */
(function () {
  var KEY = 'jb-last-image';

  function save(dataURL, meta) {
    try {
      sessionStorage.setItem(KEY, JSON.stringify({ url: dataURL, meta: meta || {}, at: Date.now() }));
    } catch (e) {}
  }
  function load() {
    try {
      var s = sessionStorage.getItem(KEY);
      return s ? JSON.parse(s) : null;
    } catch (e) { return null; }
  }
  function clear() {
    try { sessionStorage.removeItem(KEY); } catch (e) {}
  }
  function toDataURL(img, max) {
    var w = img.naturalWidth || img.width;
    var h = img.naturalHeight || img.height;
    var s = Math.min(1, (max || 1200) / Math.max(w, h));
    w = Math.round(w * s);
    h = Math.round(h * s);
    var c = document.createElement('canvas');
    c.width = w; c.height = h;
    var x = c.getContext('2d');
    x.drawImage(img, 0, 0, w, h);
    return c.toDataURL('image/png');
  }
  function toFile(dataURL, name) {
    return fetch(dataURL).then(function (r) { return r.blob(); }).then(function (b) {
      return new File([b], name || 'image.png', { type: b.type || 'image/png' });
    });
  }

  window.JB = { save: save, load: load, clear: clear, toDataURL: toDataURL, toFile: toFile };

  /* Add a "Use last image" button next to the upload area when an image
     was already used in another tool during this browser session. */
  function bindLast() {
    var st = load();
    if (!st || !st.url) return;
    var input = document.getElementById('file');
    if (!input) return;
    if (document.getElementById('useLast') || document.getElementById('jbLastBtn')) return;
    var btn = document.createElement('button');
    btn.type = 'button';
    btn.id = 'jbLastBtn';
    btn.className = 'btn';
    btn.textContent = 'Use last image';
    btn.style.marginTop = '10px';
    btn.onclick = function () {
      btn.disabled = true;
      toFile(st.url, 'last-image.png').then(function (f) {
        try {
          var dt = new DataTransfer();
          dt.items.add(f);
          input.files = dt.files;
        } catch (e) {}
        input.dispatchEvent(new Event('change', { bubbles: true }));
        btn.disabled = false;
      }).catch(function () { btn.disabled = false; });
    };
    var host = document.getElementById('drop') || input;
    host.parentNode.insertBefore(btn, host.nextSibling);
  }

  /* Remember any image chosen on a tool page, so the next tool can reuse it. */
  function track() {
    var input = document.getElementById('file');
    if (!input) return;
    input.addEventListener('change', function () {
      var f = input.files && input.files[0];
      if (!f) return;
      var url = URL.createObjectURL(f);
      var im = new Image();
      im.onload = function () { try { save(toDataURL(im)); } catch (e) {} URL.revokeObjectURL(url); };
      im.onerror = function () { URL.revokeObjectURL(url); };
      im.src = url;
    });
  }

  document.addEventListener('DOMContentLoaded', function () {
    try { bindLast(); track(); } catch (e) {}
  });
})();
