/* VEXELBOX — shared visual purpose flow, ticker and related-tools mesh */
(function () {
  if (window.__jbEnhance) return;
  window.__jbEnhance = true;

  var page = location.pathname.split('/').pop() || 'index.html';
  if (page === '' || page === '/') page = 'index.html';

  var flows = {
    'magic-editor.html': ['📷 Any image', '✏️ Text / draw', '▭ Whiteout & shapes', '⬇ PNG / JPG / WebP'],
    'pdf-editor.html': ['📄 Any PDF', '✏️ Text / draw', '▭ Whiteout & pages', '⬇ Save PDF'],
    'pdf-studio.html': ['📄 PDFs & images', '🗂 Merge / split / order', '🗜 Compress or protect', '⬇ Download'],
    'video-background-remover.html': ['🎬 Video clip', '✂ AI person cutout', '🖼 New background', '⬇ Record & download'],
    'compress-image.html': ['📷 Photo', '🎯 Target KB', '🗜 Compress', '⬇ Download'],
    'convert-image.html': ['📷 JPG / PNG / WebP', '⚙ Choose format', '🔄 Convert', '⬇ Download'],
    'remove-background.html': ['📷 Photo', '✂ AI cutout', '🫥 Transparent PNG', '⬇ Download'],
    'passport-photo.html': ['📷 Photo', '📐 Size + background', '🧾 A4 sheet', '⬇ Download'],
    'remove-metadata.html': ['📷 Photo', '🔍 Inspect tags', '🧹 Clean & verify', '⬇ Download'],
    'image-to-pdf.html': ['🖼 Photos', '↕ Order pages', '📄 PDF', '⬇ Download'],
    'merge-split-pdf.html': ['📄 PDFs', '✂ Merge / split', '👁 Preview', '⬇ Download'],
    'compress-pdf.html': ['📄 PDF', '🎚 Quality', '🗜 Compress', '⬇ Download'],
    'pdf-word-converter.html': ['📝 DOCX', '⇄ Convert', '👁 Preview', '⬇ PDF / DOCX'],
    'invoice-generator.html': ['🧾 Details', '➕ Items', '👁 A4 preview', '⬇ PDF'],
    'video-tools.html': ['🎬 Video', '⚙ Preset', '📉 Compress / 🎧 MP3', '⬇ Download'],
    'screen-recorder.html': ['🎥 Mode', '⏺ Record', '✂️ Cut / Crop / Blur', '⬇ Export'],
    'qr-code-generator.html': ['💬 Message', '🔒 Encrypt', '🔳 QR / code / link', '📲 Share'],
    'secret-chat.html': ['🔑 Room', '💬 AES-256 chat', '🔐 Vault', '💾 Local only'],
    'signature-maker.html': ['✍ Draw', '🫥 Transparent', '🖼 PNG', '⬇ Download'],
    'ringtone-maker.html': ['🎵 Audio', '✂ Trim + voice', '▶ Preview', '⬇ WAV'],
    'sticker-lab.html': ['📷 Photo', '✂ Cutout + caption', '🧩 Sticker', '⬇ Export']
  };

  var tools = {
    'secret-chat.html': ['P2P Chat, File Drop & Screen', 'AirDrop, screen share + vault', '💬'],
    'magic-editor.html': ['Image Editor', 'Add text, draw, whiteout & export', '🪄'],
    'pdf-editor.html': ['PDF Editor', 'Text, whiteout, draw & save', '📝'],
    'video-background-remover.html': ['Video Background Remover', 'AI cutout & new background', '🎬'],
    'compress-image.html': ['Compress Image', 'Exact KB for forms', '🗜️'],
    'convert-image.html': ['Convert Image', 'JPG, PNG, WebP', '🔄'],
    'remove-background.html': ['Remove Background', 'Transparent PNG', '✂️'],
    'passport-photo.html': ['Passport Photo', 'A4 print sheet', '🪪'],
    'remove-metadata.html': ['Metadata Inspector', 'EXIF, GPS, C2PA', '🧹'],
    'image-to-pdf.html': ['Image to PDF', 'Photos into one PDF', '🖼️'],
    'merge-split-pdf.html': ['Merge / Split PDF', 'Join or extract pages', '📄'],
    'compress-pdf.html': ['Compress PDF', 'Shrink for portals', '📉'],
    'pdf-word-converter.html': ['Word ↔ PDF', 'DOCX and PDF converter', '📝'],
    'invoice-generator.html': ['Invoice Maker', 'A4 invoice PDF', '🧾'],
    'video-tools.html': ['Video Compressor & MP3', 'Shrink video, extract audio', '🎬'],
    'screen-recorder.html': ['Screen & Cam Recorder', 'Record + timeline cutter, crop and blur', '🎥'],
    'qr-code-generator.html': ['QR & Secure Code', 'Encrypted magic links', '🔳'],
    'secret-chat.html': ['Secret Chat & Vault', 'P2P chat + local vault', '💬'],
    'signature-maker.html': ['Signature Maker', 'Transparent PNG', '🖊️'],
    'ringtone-maker.html': ['Ringtone Maker', 'Cut audio, change voice', '🎵'],
    'sticker-lab.html': ['Sticker Lab', 'Stickers, memes, roasts', '🧩']
  };

  var related = {
    'magic-editor.html': ['remove-background.html', 'video-background-remover.html', 'pdf-editor.html', 'sticker-lab.html'],
    'pdf-editor.html': ['pdf-studio.html', 'image-to-pdf.html', 'merge-split-pdf.html', 'signature-maker.html'],
    'video-background-remover.html': ['remove-background.html', 'video-tools.html', 'screen-recorder.html', 'magic-editor.html'],
    'compress-image.html': ['convert-image.html', 'remove-background.html', 'passport-photo.html', 'magic-editor.html'],
    'convert-image.html': ['compress-image.html', 'remove-background.html', 'image-to-pdf.html', 'magic-editor.html'],
    'remove-background.html': ['passport-photo.html', 'magic-editor.html', 'compress-image.html', 'sticker-lab.html'],
    'passport-photo.html': ['remove-background.html', 'compress-image.html', 'remove-metadata.html', 'image-to-pdf.html'],
    'remove-metadata.html': ['magic-editor.html', 'compress-image.html', 'convert-image.html', 'secret-chat.html'],
    'image-to-pdf.html': ['merge-split-pdf.html', 'compress-pdf.html', 'compress-image.html', 'signature-maker.html'],
    'merge-split-pdf.html': ['compress-pdf.html', 'image-to-pdf.html', 'signature-maker.html', 'qr-code-generator.html'],
    'compress-pdf.html': ['merge-split-pdf.html', 'image-to-pdf.html', 'signature-maker.html', 'secret-chat.html'],
    'pdf-word-converter.html': ['image-to-pdf.html', 'merge-split-pdf.html', 'compress-pdf.html', 'signature-maker.html'],
    'invoice-generator.html': ['image-to-pdf.html', 'pdf-word-converter.html', 'signature-maker.html', 'compress-pdf.html'],
    'video-tools.html': ['ringtone-maker.html', 'screen-recorder.html', 'compress-pdf.html', 'secret-chat.html'],
    'screen-recorder.html': ['video-tools.html', 'ringtone-maker.html', 'secret-chat.html', 'qr-code-generator.html'],
    'qr-code-generator.html': ['secret-chat.html', 'magic-editor.html', 'compress-image.html', 'sticker-lab.html'],
    'secret-chat.html': ['qr-code-generator.html', 'remove-metadata.html', 'signature-maker.html', 'magic-editor.html'],
    'signature-maker.html': ['image-to-pdf.html', 'merge-split-pdf.html', 'magic-editor.html', 'qr-code-generator.html'],
    'ringtone-maker.html': ['qr-code-generator.html', 'secret-chat.html', 'sticker-lab.html', 'compress-pdf.html'],
    'sticker-lab.html': ['magic-editor.html', 'remove-background.html', 'compress-image.html', 'qr-code-generator.html']
  };

  function css() {
    if (document.getElementById('jbEnhanceCss')) return;
    var s = document.createElement('style');
    s.id = 'jbEnhanceCss';
    s.textContent =
      '.jb-flow{display:flex;flex-wrap:wrap;align-items:center;gap:8px;margin-top:14px}' +
      '.jb-flow-step{font-size:10.5px;font-weight:700;letter-spacing:.04em;padding:7px 11px;border:1.5px solid var(--border,var(--line,#262633));border-radius:999px;background:var(--bg2,var(--card2,#191924));color:var(--text,var(--cream,#F4F1E8))}' +
      '.jb-flow-arrow{color:var(--accent,var(--vermilion,#E0402A));font-weight:700}' +
      '.jb-related{max-width:1180px;margin:34px auto 0;padding:22px 22px 8px;border-top:2px solid var(--line,var(--border,#D8CCB8))}' +
      '.jb-related h2{font-family:var(--disp,"Anton",sans-serif);font-weight:400;font-size:22px;margin-bottom:14px;color:var(--text,var(--cream,#F4F1E8))}' +
      '.jb-related-grid{display:grid;grid-template-columns:repeat(4,minmax(0,1fr));gap:12px}' +
      '@media(max-width:860px){.jb-related-grid{grid-template-columns:repeat(2,minmax(0,1fr))}}' +
      '@media(max-width:520px){.jb-related-grid{grid-template-columns:1fr}}' +
      '.jb-related .card{background:var(--panel,var(--card,#13131C));border:1.5px solid var(--line,var(--border,#D8CCB8));border-radius:16px;padding:16px;display:flex;flex-direction:column;gap:8px;text-decoration:none;color:var(--text,var(--cream,#F4F1E8));box-shadow:0 1px 2px rgba(20,17,16,.05);transition:transform .28s cubic-bezier(.2,.8,.2,1),box-shadow .28s ease,border-color .28s ease}' +
      '.jb-related .card:hover{transform:translateY(-4px);box-shadow:0 16px 32px rgba(20,17,16,.13);border-color:var(--accent,var(--vermilion,#E0402A))}' +
      '.jb-related .ico{width:38px;height:38px;border-radius:10px;display:grid;place-items:center;background:var(--bg2,var(--card2,#F5EDDF));border:1.5px solid var(--line,var(--border,#D8CCB8));font-size:20px;line-height:1;transition:transform .28s cubic-bezier(.2,.8,.2,1)}' +
      '.jb-related .card:hover .ico{transform:scale(1.07)}' +
      '.jb-related .card h3{font-family:var(--disp,"Anton",sans-serif);font-weight:400;font-size:15px;letter-spacing:.02em}' +
      '.jb-related .card p{font-size:11px;line-height:1.5;color:var(--sub,var(--mute,#8A8A99))}' +
      '.jb-related .go{font-size:10px;font-weight:700;letter-spacing:.08em;text-transform:uppercase;color:var(--accent,var(--vermilion,#E0402A));margin-top:auto}' +
      '.jb-related .card:hover .go{letter-spacing:.12em}';
    document.head.appendChild(s);
  }

  function addFlow() {
    var head = document.querySelector('.toolhead');
    if (!head || head.querySelector('.jb-flow')) return;
    var labels = flows[page];
    if (!labels) return;
    var box = document.createElement('div');
    box.className = 'jb-flow';
    box.setAttribute('aria-hidden', 'true');
    labels.forEach(function (label, i) {
      if (i) {
        var arrow = document.createElement('span');
        arrow.className = 'jb-flow-arrow';
        arrow.textContent = '→';
        box.appendChild(arrow);
      }
      var step = document.createElement('span');
      step.className = 'jb-flow-step';
      step.textContent = label;
      box.appendChild(step);
    });
    var lead = head.querySelector('.lead');
    if (lead && lead.parentNode === head) head.insertBefore(box, lead.nextSibling);
    else head.appendChild(box);
  }

  var PILL_TAGS = [
    '🔒 100% Private & Local',
    '⚡ Zero Uploads',
    '🪄 AI Magic Photo Editor',
    '💬 Live P2P File Drop',
    '🧾 Instant CSV Invoices',
    '✂️ Human BG Remover',
    '🎥 Screen + Facecam Recorder',
    '🔳 AES-256 Encrypted QR'
  ];

  function addTicker() {
    if (page !== 'index.html') return;
    if (document.querySelector('.jb-pill-strip')) return;
    if (!document.getElementById('jbPillCritical')) {
      var critical = document.createElement('style');
      critical.id = 'jbPillCritical';
      critical.textContent =
        '.jb-pill-track{animation:jbPillMove 45s linear infinite!important}' +
        '@keyframes jbPillMove{from{transform:translateX(0)}to{transform:translateX(-50%)}}' +
        '.jb-pill-strip:hover .jb-pill-track,.jb-pill-strip:focus-within .jb-pill-track{animation-play-state:paused!important}' +
        '.jb-pill{transition:transform .2s ease,border-color .2s ease,box-shadow .2s ease,background .2s ease}' +
        '.jb-pill:hover{transform:translateY(-2px) scale(1.03);border-color:var(--accent);background:var(--panel2);box-shadow:0 10px 22px rgba(224,64,42,.16)}';
      document.head.appendChild(critical);
    }
    var anchor = document.querySelector('.hero') || document.querySelector('header');
    if (!anchor) return;
    var strip = document.createElement('div');
    strip.className = 'jb-pill-strip';
    strip.setAttribute('role', 'region');
    strip.setAttribute('aria-label', 'VexelBox highlights');
    var track = document.createElement('div');
    track.className = 'jb-pill-track';
    for (var k = 0; k < 2; k++) {
      var group = document.createElement('div');
      group.className = 'jb-pill-group';
      if (k) group.setAttribute('aria-hidden', 'true');
      PILL_TAGS.forEach(function (tag) {
        var pill = document.createElement('span');
        pill.className = 'jb-pill';
        pill.textContent = tag;
        group.appendChild(pill);
      });
      track.appendChild(group);
    }
    strip.appendChild(track);
    anchor.parentNode.insertBefore(strip, anchor.nextSibling);
  }

  function addRelated() {
    if (document.querySelector('.jb-related')) return;
    var ids = related[page];
    if (!ids) return;
    var footer = document.querySelector('footer');
    if (!footer) return;
    var section = document.createElement('section');
    section.className = 'jb-related';
    section.setAttribute('aria-label', 'Related tools');
    var h = document.createElement('h2');
    h.textContent = 'Related tools & next steps';
    section.appendChild(h);
    var grid = document.createElement('div');
    grid.className = 'jb-related-grid';
    ids.forEach(function (id) {
      var t = tools[id];
      if (!t) return;
      var a = document.createElement('a');
      a.className = 'card';
      a.href = './' + id;
      var ico = document.createElement('div'); ico.className = 'ico'; ico.textContent = t[2];
      var h3 = document.createElement('h3'); h3.textContent = t[0];
      var p = document.createElement('p'); p.textContent = t[1];
      var go = document.createElement('span'); go.className = 'go'; go.textContent = 'Open tool →';
      a.appendChild(ico); a.appendChild(h3); a.appendChild(p); a.appendChild(go);
      grid.appendChild(a);
    });
    section.appendChild(grid);
    footer.parentNode.insertBefore(section, footer);
  }

  function closeFaqs() {
    document.querySelectorAll('.faq details, .jb-faq details').forEach(function (d) {
      d.open = false;
    });
  }

  function addReveals() {
    if (!('IntersectionObserver' in window)) return;
    if (window.matchMedia && window.matchMedia('(prefers-reduced-motion: reduce)').matches) return;
    var seen = [];
    var targets = [];
    function queue(el, delay) {
      if (!el || seen.indexOf(el) !== -1) return;
      seen.push(el); targets.push({ el: el, delay: delay || 0 });
    }
    if (page === 'index.html') {
      document.querySelectorAll('.sec-head').forEach(function (el) { queue(el, 0); });
      document.querySelectorAll('.grid').forEach(function (grid) {
        var cols = 4;
        try { cols = getComputedStyle(grid).gridTemplateColumns.split(' ').filter(Boolean).length || 4; } catch (e) {}
        Array.prototype.forEach.call(grid.querySelectorAll('.card'), function (el, i) {
          queue(el, (i % cols) * 60);
        });
      });
      document.querySelectorAll('.sec .prose, .sec .faq').forEach(function (el) { queue(el, 0); });
    } else {
      document.querySelectorAll('.prose, .faq, .jb-related').forEach(function (el) { queue(el, 0); });
    }
    if (!targets.length) return;
    targets.forEach(function (item) {
      item.el.classList.add('reveal');
      if (item.delay) item.el.style.transitionDelay = item.delay + 'ms';
    });
    var io = new IntersectionObserver(function (entries) {
      entries.forEach(function (entry) {
        if (entry.isIntersecting) markIn(entry.target);
      });
    }, { threshold: 0.12, rootMargin: '0px 0px -8% 0px' });
    function markIn(el) {
      if (!el || el.classList.contains('in')) return;
      el.classList.add('in');
      if (el.style.transitionDelay) {
        setTimeout(function () { el.style.transitionDelay = '0ms'; }, 900);
      }
      io.unobserve(el);
    }
    function revealInView() {
      var vh = window.innerHeight || document.documentElement.clientHeight;
      targets.forEach(function (item) {
        if (item.el.classList.contains('in')) return;
        var r = item.el.getBoundingClientRect();
        if (r.top < vh * 0.92 && r.bottom > 0) markIn(item.el);
      });
    }
    window.__jbRevealIO = io;
    targets.forEach(function (item) { io.observe(item.el); });
    window.addEventListener('scroll', revealInView, { passive: true });
    window.addEventListener('resize', revealInView);
    revealInView();
    setTimeout(revealInView, 350);
  }

  function run() {
    css();
    addFlow();
    addTicker();
    addRelated();
    closeFaqs();
    addReveals();
  }
  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', run);
  else run();
})();
