/* VEXELBOX — small IndexedDB handoff for moving audio between tools */
(function () {
  var DB = 'vexelbox-handoff';
  function open() {
    return new Promise(function (resolve, reject) {
      var req = indexedDB.open(DB, 1);
      req.onupgradeneeded = function () {
        if (!req.result.objectStoreNames.contains('files')) req.result.createObjectStore('files');
      };
      req.onsuccess = function () { resolve(req.result); };
      req.onerror = function () { reject(req.error); };
    });
  }
  window.VXHandoff = {
    put: function (blob, name, type, key) {
      key = key || 'audio';
      return open().then(function (db) {
        return new Promise(function (resolve, reject) {
          var tx = db.transaction('files', 'readwrite');
          tx.objectStore('files').put({ blob: blob, name: name || 'file', type: type || blob.type, ts: Date.now() }, key);
          tx.oncomplete = function () { resolve(true); };
          tx.onerror = function () { reject(tx.error); };
        });
      });
    },
    get: function (key) {
      key = key || 'audio';
      return open().then(function (db) {
        return new Promise(function (resolve, reject) {
          var tx = db.transaction('files', 'readonly');
          var req = tx.objectStore('files').get(key);
          req.onsuccess = function () { resolve(req.result || null); };
          req.onerror = function () { reject(req.error); };
        });
      });
    },
    clear: function (key) {
      key = key || 'audio';
      return open().then(function (db) {
        return new Promise(function (resolve) {
          var tx = db.transaction('files', 'readwrite');
          tx.objectStore('files').delete(key);
          tx.oncomplete = function () { resolve(true); };
          tx.onerror = function () { resolve(false); };
        });
      });
    }
  };
})();
