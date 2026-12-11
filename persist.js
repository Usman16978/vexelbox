/* VEXELBOX — triple-layer persistence for device id + master passcode */
(function () {
  var KEYS = ['jb_device_id', 'jb_master_passcode'];
  var DB_NAME = 'VexelBoxPermanentStore';
  var STORE = 'kv';
  var COOKIE_AGE = 315360000; /* 10 years */

  if (navigator.storage && navigator.storage.persist) {
    try { navigator.storage.persist(); } catch (e) {}
  }

  function readCookie(key) {
    try {
      var prefix = encodeURIComponent(key) + '=';
      var parts = document.cookie ? document.cookie.split('; ') : [];
      for (var i = 0; i < parts.length; i++) {
        if (parts[i].indexOf(prefix) === 0) return decodeURIComponent(parts[i].slice(prefix.length));
      }
    } catch (e) {}
    return null;
  }
  function writeCookie(key, value) {
    try {
      document.cookie = encodeURIComponent(key) + '=' + encodeURIComponent(value) +
        '; max-age=' + COOKIE_AGE + '; path=/; SameSite=Lax';
    } catch (e) {}
  }
  function openDB() {
    return new Promise(function (resolve, reject) {
      var req = indexedDB.open(DB_NAME, 1);
      req.onupgradeneeded = function (e) {
        var db = e.target.result;
        if (!db.objectStoreNames.contains(STORE)) db.createObjectStore(STORE);
      };
      req.onsuccess = function () { resolve(req.result); };
      req.onerror = function () { reject(req.error); };
    });
  }
  function idbGet(db, key) {
    return new Promise(function (resolve) {
      try {
        var req = db.transaction(STORE, 'readonly').objectStore(STORE).get(key);
        req.onsuccess = function () { resolve(req.result == null ? null : req.result); };
        req.onerror = function () { resolve(null); };
      } catch (e) { resolve(null); }
    });
  }
  function idbSet(db, key, value) {
    try {
      db.transaction(STORE, 'readwrite').objectStore(STORE).put(value, key);
    } catch (e) {}
  }

  function lsGet(key) {
    try { return localStorage.getItem(key); } catch (e) { return null; }
  }
  function lsSet(key, value) {
    try { localStorage.setItem(key, value); } catch (e) {}
  }

  function mirror(key, value) {
    if (value == null || value === '') return;
    lsSet(key, value);
    writeCookie(key, value);
    openDB().then(function (db) { idbSet(db, key, value); }).catch(function () {});
  }

  /* Synchronous restore from the 10-year cookie before page scripts run. */
  KEYS.forEach(function (key) {
    var cookie = readCookie(key);
    var local = lsGet(key);
    if (!local && cookie) lsSet(key, cookie);
    else if (local && !cookie) writeCookie(key, local);
  });

  function migrateLegacyStorage() {
    return new Promise(function (resolve) {
      if (!indexedDB.databases) return resolve();
      var legacyName = atob('SnVnYWRCb3hQZXJtYW5lbnRTdG9yZQ==');
      indexedDB.databases().then(function (list) {
        var exists = list.some(function (d) { return d.name === legacyName; });
        if (!exists) return resolve();
        var req = indexedDB.open(legacyName);
        req.onupgradeneeded = function (e) {
          var db = e.target.result;
          if (!db.objectStoreNames.contains(STORE)) db.createObjectStore(STORE);
        };
        req.onsuccess = function () {
          var old = req.result;
          if (!old.objectStoreNames.contains(STORE)) { old.close(); return resolve(); }
          var pending = KEYS.length, finished = false;
          function finish() {
            if (finished) return;
            finished = true;
            try { old.close(); } catch (e) {}
            resolve();
          }
          KEYS.forEach(function (key) {
            var get = old.transaction(STORE, 'readonly').objectStore(STORE).get(key);
            get.onsuccess = function () {
              var value = get.result;
              if (value && !lsGet(key)) {
                lsSet(key, value);
                writeCookie(key, value);
                openDB().then(function (db) { idbSet(db, key, value); }).catch(function () {});
              }
              if (--pending === 0) finish();
            };
            get.onerror = function () { if (--pending === 0) finish(); };
          });
          setTimeout(finish, 1200);
        };
        req.onerror = function () { resolve(); };
      }).catch(function () { resolve(); });
    });
  }

  /* Async restore from IndexedDB, then self-heal every layer. */
  var ready = migrateLegacyStorage().then(function () { return openDB(); }).then(async function (db) {
    for (var i = 0; i < KEYS.length; i++) {
      var key = KEYS[i];
      var local = lsGet(key);
      var stored = await idbGet(db, key);
      if (!local && stored) {
        lsSet(key, stored);
        writeCookie(key, stored);
        document.dispatchEvent(new CustomEvent('jb-restored', { detail: { key: key, value: stored } }));
      } else if (local) {
        idbSet(db, key, local);
        writeCookie(key, local);
      }
    }
  }).catch(function () {});

  window.JBPersist = {
    ready: ready,
    get: function (key) {
      return lsGet(key) || readCookie(key) || null;
    },
    put: function (key, value) {
      if (value == null) return;
      mirror(key, value);
    },
    remove: function (key) {
      try { localStorage.removeItem(key); } catch (e) {}
      try { document.cookie = encodeURIComponent(key) + '=; max-age=0; path=/; SameSite=Lax'; } catch (e) {}
      openDB().then(function (db) {
        try { db.transaction(STORE, 'readwrite').objectStore(STORE).delete(key); } catch (e) {}
      }).catch(function () {});
    }
  };
})();
