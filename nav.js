/* VEXELBOX — shared navigation + theme toggle */
(function () {
  var root = document.documentElement;

  /* stop any playing preview when a new file is chosen */
  document.addEventListener('change', function (e) {
    var t = e.target;
    if (!t || t.tagName !== 'INPUT' || t.type !== 'file') return;
    try {
      document.querySelectorAll('audio,video').forEach(function (m) {
        try { if (!m.paused) m.pause(); } catch (_) {}
      });
    } catch (_) {}
  }, true);

  /* theme */
  var saved = null;
  try { saved = localStorage.getItem('jb-theme'); } catch (e) {}
  if (saved === 'dark' || saved === 'light') root.setAttribute('data-theme', saved);

  var groups = [
    { label: 'Create & Share', items: [
      ['📡','AirDrop','Local radar, files & chat','./airdrop.html?v=9'],
      ['💬','P2P Chat & File Drop','Files, calls & screen share','./secret-chat.html'],
      ['🕵️','Spy Vault','Hidden files in PNG','./spy-vault.html'],
      ['🗂️','ShadowDrive','Portable encrypted drive','./shadowdrive.html'],
      ['🎙️','EchoPrint','Playable acoustic paper + dual-angle print','./echoprint.html'],
      ['🖼️','Dual-Angle Print','Perspective-split optical illusion','./echoprint.html#dual'],
      ['🖥️','Device Access','Remote desktop helper','./device-access.html']
    ]},
    { label: 'Image', items: [
      ['🗜️','Compress Image','Exact KB for forms','./compress-image.html'],
      ['🔄','Convert Image','JPG · PNG · WebP','./convert-image.html'],
      ['✂️','Remove Background','Photo & video cutout','./remove-background.html'],
      ['🪪','Passport Photo','A4 print sheet','./passport-photo.html'],
      ['🧹','Clean Metadata','Strip EXIF & camera data','./remove-metadata.html'],
      ['🪄','Image Editor','Blur, crop & elements','./image-editor.html'],
      ['✨','4D Living Photo','Tilt, squish & sound — standard 4D PNG','./living-photo.html']
    ]},
    { label: 'Music & Video', items: [
      ['🎬','Video Background Remover','Photo & video cutout','./remove-background.html#video'],
      ['🎙️','Video Studio','Any video link → extract, split, combine','./video-tools.html'],
      ['🎥','Video Editor & Recorder','Trim, crop, blur & record','./screen-recorder.html'],
      ['✂️','Ringtone Cutter','Trim, speed, pitch & presets','./ringtone-maker.html#cutter'],
      ['🎤','Vocal / Music Split','AI vocals + instrumental','./ringtone-maker.html#ai'],
      ['🎚️','Voice + Music','Auto-duck voice clarity','./ringtone-maker.html#secret'],
      ['⏪','Tape Rewind & Backmask','Reverse & tape sweep','./ringtone-maker.html#reverse'],
      ['✨','Word Melody Ringtone','Words to melody notes','./ringtone-maker.html#dj']
    ]},
    { label: 'PDF Tools', items: [
      ['📝','PDF Editor','Edit every word','./pdf-editor.html'],
      ['📚','All-in-One PDF Studio','Images, vault, merge, compress','./pdf-studio.html'],
      ['🔐','Merge, Split & Lock PDF','Merge, split & protect','./merge-split-pdf.html']
    ]},
    { label: 'Utilities', items: [
      ['🧩','Sticker Lab','Stickers, memes & roasts','./sticker-lab.html'],
      ['✍️','Virtual Signature','Draw or type e-signatures','./signature-maker.html'],
      ['🧾','Invoice & Receipt Maker','Instant business PDF invoices','./invoice-generator.html'],
      ['🔐','QR Code Generator','Encrypted QR & links','./qr-code-generator.html']
    ]}
  ];

  function megaHTML(items) {
    return '<div class="mega' + (items.length <= 3 ? ' mega-sm' : '') + '">' + items.map(function (it) {
      return '<a href="' + it[3] + '">' +
        '<span class="mi" aria-hidden="true">' + it[0] + '</span>' +
        '<span class="mtext"><b>' + it[1] + '</b><span class="mdesc">' + it[2] + '</span></span>' +
        '</a>';
    }).join('') + '</div>';
  }

  var nav = document.querySelector('header .nav');
  if (nav) {
    var html = '';
    groups.forEach(function (g, gi) {
      html += '<div class="menu' + (gi >= groups.length - 2 ? ' menu-end' : '') + '">' +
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
