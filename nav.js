/* VEXELBOX — shared navigation + theme toggle */
(function () {
  var root = document.documentElement;

  /* theme */
  var saved = null;
  try { saved = localStorage.getItem('jb-theme'); } catch (e) {}
  if (saved === 'dark' || saved === 'light') root.setAttribute('data-theme', saved);

  var groups = [
    { label: 'Create & Share', items: [
      ['📡','AirDrop','Local radar, live text, files & voice ping','./airdrop.html?v=9'],
      ['🕵️','Spy Vault','Hide secret files invisibly inside a normal PNG photo','./spy-vault.html'],
      ['💬','P2P Chat, File Drop & Screen','Live AirDrop, screen share & vault','./secret-chat.html'],
      ['🖥️','Device Access','Two-way desktop app, one-time consent & ESC kill-switch','./device-access.html'],
      ['🔳','QR Code','Encrypted QR, link & magic reply','./qr-code-generator.html'],
      ['🗂️','ShadowDrive','Folders → one encrypted portable .html drive','./shadowdrive.html']
    ]},
    { label: 'Image', items: [
      ['🗜️','Compress Image','Exact KB for forms','./compress-image.html'],
      ['🔄','Convert Image','JPG, PNG, WebP','./convert-image.html'],
      ['✂️','Remove Background','Photos & video, transparent PNG/WebM','./remove-background.html'],
      ['🪪','Passport Photo','A4 print sheet','./passport-photo.html'],
      ['🧹','Clean Metadata','Strip EXIF, C2PA & camera finish','./remove-metadata.html'],
      ['🪄','Image Editor','Canva-style elements, blur & smart crop','./image-editor.html']
    ]},
    { label: 'Music & Video', items: [
      ['🎬','Video Background Remover','Swap any video background, export WebM','./remove-background.html#video'],
      ['🎙️','Compressor & Voice Extractor','Shrink video or extract MP3 / WAV','./video-tools.html'],
      ['🎥','Video Editor & Recorder','Upload or record, trim, crop, blur','./screen-recorder.html'],
      ['🎵','Music & Ringtone Studio','Cut, mix, reverse & AI vocal split','./ringtone-maker.html'],
      ['🎤','Vocal / Music Split','AI: clean vocals + clean music','./ringtone-maker.html#ai'],
      ['✨','Personalized Ringtone','Your name → piano, harmonium, trap & more','./ringtone-maker.html#dj'],
      ['🕵️','Secret Voice in Music','Hide a voice inside any track','./ringtone-maker.html#secret']
    ]},
    { label: 'PDF Tools', items: [
      ['📝','PDF Editor','Every word editable, save & share','./pdf-editor.html'],
      ['📚','All-in-One PDF Studio','Images, vault, merge/split, compress & organize','./pdf-studio.html'],
      ['🔐','Merge, Split & Protected PDF','Offline hardware-locked capsule, merge/split & anti-edit','./merge-split-pdf.html'],

    ]},
    { label: 'Utilities', items: [
      ['🧩','Sticker Lab','Stickers, memes, animation & roast','./sticker-lab.html'],
      ['✍️','Virtual Signature','Draw or type e-signatures','./signature-maker.html'],
      ['🧾','Invoice & Receipt Maker','Instant business PDF invoices','./invoice-generator.html']
    ]}
  ];

  function megaHTML(items) {
    return '<div class="mega">' + items.map(function (it) {
      return '<a href="' + it[3] + '">' +
        '<span class="mi">' + it[0] + '</span>' +
        '<span><b>' + it[1] + '</b><span>' + it[2] + '</span></span>' +
        '</a>';
    }).join('') + '</div>';
  }

  var nav = document.querySelector('header .nav');
  if (nav) {
    var html = '';
    groups.forEach(function (g) {
      html += '<div class="menu">' +
        '<button class="menu-btn" type="button">' + g.label + ' <i>▾</i></button>' +
        megaHTML(g.items) +
        '</div>';
    });
    html += '<a class="cta" href="./secret-chat.html">💬 P2P Chat</a>';
    html += '<button class="theme-btn" id="jbTheme" type="button" aria-label="Toggle theme">🌙</button>';
    html += '<button class="mob-btn" id="jbMob" type="button" aria-label="Menu">☰</button>';
    nav.innerHTML = html;

    /* keep the hamburger visible even while the mobile panel is closed */
    var mobEarly = document.getElementById('jbMob');
    if (mobEarly && nav.parentNode) nav.parentNode.insertBefore(mobEarly, nav.nextSibling);

    var themeBtn = document.getElementById('jbTheme');
    function syncTheme() {
      themeBtn.textContent = root.getAttribute('data-theme') === 'dark' ? '☀️' : '🌙';
      themeBtn.title = root.getAttribute('data-theme') === 'dark' ? 'Switch to light' : 'Switch to dark';
    }
    syncTheme();
    themeBtn.onclick = function () {
      var next = root.getAttribute('data-theme') === 'dark' ? 'light' : 'dark';
      root.setAttribute('data-theme', next);
      try { localStorage.setItem('jb-theme', next); } catch (e) {}
      syncTheme();
    };

    var menus = Array.prototype.slice.call(nav.querySelectorAll('.menu'));
    var mob = document.getElementById('jbMob');

    function closeAll() {
      menus.forEach(function (m) {
        m.classList.remove('open');
        var b = m.querySelector('.menu-btn');
        if (b) b.setAttribute('aria-expanded', 'false');
      });
    }
    function openOnly(menu) {
      menus.forEach(function (m) {
        var on = m === menu;
        m.classList.toggle('open', on);
        var b = m.querySelector('.menu-btn');
        if (b) b.setAttribute('aria-expanded', on ? 'true' : 'false');
      });
    }
    function closeMobile() {
      nav.classList.remove('open');
      if (mob) mob.textContent = '☰';
    }

    if (mob) {
      mob.onclick = function () {
        nav.classList.toggle('open');
        mob.textContent = nav.classList.contains('open') ? '✕' : '☰';
        if (!nav.classList.contains('open')) closeAll();
      };
    }

    menus.forEach(function (menu) {
      var btn = menu.querySelector('.menu-btn');
      if (!btn) return;
      var leaveTimer = null;
      menu._hover = false;
      btn.setAttribute('aria-expanded', 'false');
      btn.addEventListener('click', function (e) {
        e.preventDefault();
        e.stopPropagation();
        if (window.innerWidth > 940) {
          if (menu.classList.contains('open')) { closeAll(); }
          else { openOnly(menu); }
        } else {
          var was = menu.classList.contains('open');
          closeAll();
          if (!was) {
            menu.classList.add('open');
            btn.setAttribute('aria-expanded', 'true');
          }
        }
      });
      menu.addEventListener('mouseenter', function () {
        menu._hover = true;
        if (leaveTimer) { clearTimeout(leaveTimer); leaveTimer = null; }
        if (window.innerWidth > 940) openOnly(menu);
      });
      menu.addEventListener('mouseleave', function () {
        menu._hover = false;
        if (leaveTimer) clearTimeout(leaveTimer);
        leaveTimer = setTimeout(function () {
          if (!menu._hover && menu.classList.contains('open')) {
            menu.classList.remove('open');
            btn.setAttribute('aria-expanded', 'false');
          }
        }, 180);
      });
    });

    document.addEventListener('click', function (e) {
      if (!e.target.closest('header')) closeAll();
    });
    document.addEventListener('keydown', function (e) {
      if (e.key === 'Escape') { closeAll(); closeMobile(); }
    });

    nav.querySelectorAll('.mega a').forEach(function (a) {
      a.addEventListener('click', function () {
        closeAll();
        closeMobile();
      });
    });
  }
})();
