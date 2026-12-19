/* VEXELBOX — shared footer (injected on every page) */
(function () {
  var wrap = document.querySelector('footer .wrap');
  if (!wrap) return;

  /* One footer stylesheet for every page, including pages that do not load style.css. */
  if (!document.getElementById('jbFooterCss')) {
    var fs = document.createElement('style');
    fs.id = 'jbFooterCss';
    fs.textContent =
      ':root{--jb-footer-bg:#F7F7F5;--jb-footer-text:#6B6862;--jb-footer-line:#E2E0DA}' +
      'html[data-theme="dark"]{--jb-footer-bg:#0E0B09;--jb-footer-text:#CFC6B8;--jb-footer-line:#2A241F}' +
      'footer{border-top:3px solid var(--text,#141110);background:var(--jb-footer-bg,#F7F7F5);padding:40px 0 26px;margin-top:36px;font-family:"Space Grotesk",system-ui,sans-serif;transition:background .25s}' +
      'footer .wrap{max-width:1180px;margin:0 auto;padding:0 22px}' +
      '.fgrid{display:grid;grid-template-columns:1.6fr repeat(3,1fr);gap:22px}' +
      '@media(min-width:1101px){.fgrid{grid-template-columns:1.45fr repeat(5,1fr);gap:15px}}' +
      '@media(max-width:980px){.fgrid{grid-template-columns:1fr 1fr}.fbrand{grid-column:1/-1}}' +
      '@media(max-width:600px){footer{padding:22px 0 14px;margin-top:24px}.fgrid{gap:14px 12px}.fbrand{margin-bottom:2px}.fbrand p{display:none}.fcol>summary{margin-bottom:6px}footer a{font-size:11px;margin-bottom:4px;line-height:1.35}.fbottom{margin-top:14px;padding-top:10px;gap:4px 12px;font-size:8.5px}}' +
      '.fcol>summary{list-style:none;cursor:pointer;font-size:9px;letter-spacing:.18em;text-transform:uppercase;color:var(--jb-footer-text,#6E6458);margin-bottom:12px;display:flex;align-items:center;justify-content:space-between;gap:8px}' +
      '.fcol>summary::-webkit-details-marker{display:none}' +
      '.fcol>summary::after{content:"+";font-size:13px;line-height:1;font-weight:700}' +
      '.fcol[open]>summary::after{content:"\u2212"}' +
      '@media(min-width:601px){.fcol>summary::after{display:none}}' +
      'footer a{display:block;font-size:12.5px;margin-bottom:7px;color:var(--jb-footer-text,#6E6458);text-decoration:none}' +
      'footer a:hover{color:var(--accent,#E0402A)}' +
      '.fbottom{display:flex;justify-content:space-between;gap:16px;flex-wrap:wrap;margin-top:28px;padding-top:16px;border-top:2px solid var(--jb-footer-line,#D8CCB8);font-size:10px;letter-spacing:.08em;text-transform:uppercase;color:var(--jb-footer-text,#6E6458)}' +
      '.fbrand b{font-family:var(--disp,var(--display,"Anton",Impact,sans-serif));font-weight:400;font-size:18px;color:var(--text,#141110)}' +
      '.fbrand p{font-size:12px;line-height:1.6;color:var(--jb-footer-text,#6E6458);margin-top:8px;max-width:34ch}' +
      '.flogo{display:flex;align-items:center;gap:8px;margin-bottom:4px}' +
      '.flogo svg{width:30px;height:30px;border-radius:8px;box-shadow:2px 2px 0 var(--text,#141110);flex:none}' +
      '.flogo b{font-family:var(--disp,var(--display,"Anton",Impact,sans-serif));font-weight:400;font-size:17px;letter-spacing:.04em;color:var(--text,#141110)}' +
      '.brand{display:inline-flex;align-items:center;gap:12px;text-decoration:none;flex-shrink:0;min-width:0;color:var(--text,var(--cream,#141110))}' +
      'footer a.brand{display:inline-flex;align-items:center;gap:12px;margin:0;text-decoration:none;color:var(--text,var(--cream,#141110))}' +
      '.brand-mark{width:40px;height:40px;flex:none;color:currentColor}' +
      '.brand-text{display:flex;flex-direction:column;line-height:1;min-width:0}' +
      '.brand-name{font-family:var(--disp,var(--display,"Anton",Impact,sans-serif));font-weight:400;font-size:26px;letter-spacing:.03em;text-transform:uppercase;line-height:1;color:currentColor}' +
      '.brand-tag{font-family:ui-monospace,SFMono-Regular,Menlo,monospace;font-size:9px;font-weight:700;letter-spacing:.12em;line-height:1;margin-top:3px;opacity:.85;white-space:nowrap;color:currentColor}' +
      '.footer-brand{margin-bottom:4px}.footer-brand .brand-mark{width:36px;height:36px}.footer-brand .brand-name{font-size:22px}.footer-brand .brand-tag{font-size:8px}' +
      '@media(max-width:560px){.brand{gap:8px}.brand-mark{width:34px;height:34px}.brand-name{font-size:20px}.brand-tag{font-size:7px;letter-spacing:.08em;max-width:180px;overflow:hidden;text-overflow:ellipsis}}' +
      '@media(max-width:380px){.brand-tag{display:none}}';
    document.head.appendChild(fs);
  }

  function col(title, links) {
    return '<details class="fcol" open><summary>' + title + '</summary>' +
      links.map(function (l) { return '<a href="' + l[1] + '">' + l[0] + '</a>'; }).join('') +
      '</details>';
  }

  var mark = '<svg viewBox="0 0 40 40" width="40" height="40" fill="none" aria-hidden="true" class="brand-mark"><polygon points="20,4 34,12 27,24 20,16" fill="#E0402A"/><polygon points="20,4 34,12 34,28 20,36 6,28 6,12" stroke="currentColor" stroke-width="2.5" stroke-linejoin="miter"/><polyline points="6,12 20,20 34,12" stroke="currentColor" stroke-width="2.5" stroke-linejoin="miter"/><line x1="20" y1="20" x2="20" y2="36" stroke="currentColor" stroke-width="2.5" stroke-linecap="square"/><polyline points="20,4 20,16 27,24 34,12" stroke="currentColor" stroke-width="2.2" stroke-linejoin="miter"/></svg>';

  wrap.innerHTML =
    '<div class="fgrid">' +
      '<div class="fbrand">' +
        '<a class="brand footer-brand" href="./index.html" aria-label="VexelBox Home">' +
          mark +
          '<span class="brand-text"><b class="brand-name">VEXELBOX</b><span class="brand-tag">WORK FAST · CREATE FREE · STAY PRIVATE</span></span>' +
        '</a>' +
        '<p>Private tools for images, video, music, PDFs, P2P files, device access and invoices. Work fast · create free · stay private.</p>' +
      '</div>' +
      col('Create & Share', [
        ['AirDrop Radar', './airdrop.html?v=9'],
        ['P2P Chat & File Drop', './secret-chat.html'],
        ['Spy Vault (Photo)', './spy-vault.html'],
        ['ShadowDrive (Portable .html)', './shadowdrive.html'],
        ['EchoPrint (Acoustic Paper)', './echoprint.html'],
        ['Dual-Angle Print', './echoprint.html#dual'],
        ['Device Access', './device-access.html'],
      ]) +
      col('Image', [
        ['Compress Image', './compress-image.html'],
        ['Convert Image', './convert-image.html'],
        ['Remove Background (Photo & Video)', './remove-background.html'],
        ['Passport Photo', './passport-photo.html'],
        ['Clean Metadata', './remove-metadata.html'],
        ['Image Editor', './image-editor.html'],
        ['4D Living Photo', './living-photo.html']
      ]) +
      col('Music & Video', [
        ['Video Background Remover', './remove-background.html#video'],
        ['Video Studio', './video-tools.html'],
        ['Video Editor & Recorder', './screen-recorder.html'],
        ['Music & Ringtone Studio', './ringtone-maker.html'],
        ['Ringtone Cutter', './ringtone-maker.html#cutter'],
        ['Vocal / Music Split', './ringtone-maker.html#ai'],
        ['Voice + Music', './ringtone-maker.html#secret'],
        ['Reverse & Reveal', './ringtone-maker.html#reverse'],
        ['Personalized Ringtone', './ringtone-maker.html#dj']
      ]) +
      col('PDF Tools', [
        ['PDF Editor', './pdf-editor.html'],
        ['All-in-One PDF Studio', './pdf-studio.html'],
        ['Merge, Split & Protected PDF', './merge-split-pdf.html'],

      ]) +
      col('Utilities', [
        ['Sticker Lab', './sticker-lab.html'],
        ['Virtual Signature', './signature-maker.html'],
        ['Invoice Maker', './invoice-generator.html'],
        ['QR Code Generator', './qr-code-generator.html']
      ]) +
    '</div>' +
    '<div class="fbottom"><span>© 2026 VexelBox</span><span>Free · No login · No upload</span></div>';

  var footerCols = Array.prototype.slice.call(wrap.querySelectorAll('.fcol'));
  var footerWasMobile = null;
  function syncFooterCols(force) {
    var mobile = window.innerWidth <= 600;
    if (!force && mobile === footerWasMobile) return;
    footerWasMobile = mobile;
    footerCols.forEach(function (d) {
      if (mobile) d.removeAttribute('open');
      else d.setAttribute('open', '');
    });
  }
  syncFooterCols(true);
  window.addEventListener('resize', function () { syncFooterCols(false); }, { passive: true });


  if ('serviceWorker' in navigator && location.protocol.indexOf('http') === 0) {
    navigator.serviceWorker.register('./sw.js').then(function (reg) {
      try { reg.update(); } catch (e) {}
    }).catch(function () {});
  }
})();
