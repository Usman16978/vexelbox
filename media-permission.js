/* VEXELBOX shared microphone / camera permission helper
 * Loaded before page scripts. Exposes window.VexelMedia.
 *
 * request({ audio, video }) ->
 *   { ok:true, stream, kinds, constraints, permission }
 *   { ok:false, reason, name, message, fix, kinds, permission, showRetry, retryLabel }
 *
 * The call to navigator.mediaDevices.getUserMedia() is made synchronously inside request()
 * (before any await) so Android Chrome / mobile Safari keep the tap/click user activation
 * and can show the native "Allow while visiting the site" prompt.
 */
(function (global) {
  'use strict';
  if (global.VexelMedia && global.VexelMedia.__vexelMedia) return;

  var doc = global.document || null;
  var RETRY_LABEL = 'Try Allow Again';

  function getKinds(opts) {
    var kinds = [];
    if (opts && opts.audio) kinds.push('microphone');
    if (opts && opts.video) kinds.push('camera');
    return kinds;
  }

  function kindLabel(kinds) {
    var k = kinds || [];
    if (k.length > 1) return 'Microphone & camera';
    if (k[0] === 'camera') return 'Camera';
    return 'Microphone';
  }

  function buildConstraints(opts) {
    var c = {};
    if (!opts) return c;
    if (opts.audio) c.audio = (typeof opts.audio === 'object') ? opts.audio : true;
    if (opts.video) c.video = (typeof opts.video === 'object') ? opts.video : true;
    return c;
  }

  function isInsecureContext() {
    try {
      if (global.isSecureContext === false) return true;
      var loc = global.location;
      if (loc && loc.protocol === 'http:') {
        var h = String(loc.hostname || '').toLowerCase();
        if (!/^(localhost|127\.0\.0\.1|\[?::1\]?)$/.test(h)) return true;
      }
    } catch (e) {}
    return false;
  }

  function insecureFix() {
    var origin = 'this LAN URL';
    try {
      if (global.location && global.location.origin && global.location.origin !== 'null') origin = global.location.origin;
    } catch (e) {}
    return 'Chrome requires https://, http://localhost, or enabling ' + origin +
      ' in chrome://flags/#unsafely-treat-insecure-origin-as-secure and relaunching Chrome.';
  }

  function insecureError(kinds) {
    var fix = insecureFix();
    return {
      ok: false,
      reason: 'insecure-context',
      name: 'InsecureContextError',
      message: 'Mic/camera need a secure page — ' + fix,
      fix: fix,
      kinds: kinds || [],
      kindLabel: kindLabel(kinds),
      permission: {},
      showRetry: false,
      retryLabel: RETRY_LABEL
    };
  }

  function unsupportedError(kinds) {
    return {
      ok: false,
      reason: 'unsupported',
      name: 'MediaDevicesUnavailable',
      message: 'This browser does not expose microphone/camera access here — open the page in Chrome or Safari (in-app browsers often block it).',
      fix: 'Open this page directly in Chrome or Safari.',
      kinds: kinds || [],
      kindLabel: kindLabel(kinds),
      permission: {},
      showRetry: false,
      retryLabel: RETRY_LABEL
    };
  }

  function environmentError(kinds) {
    if (isInsecureContext()) return insecureError(kinds);
    if (!global.navigator || !global.navigator.mediaDevices || typeof global.navigator.mediaDevices.getUserMedia !== 'function') {
      return unsupportedError(kinds);
    }
    return null;
  }

  function queryOne(kind) {
    try {
      if (!global.navigator || !global.navigator.permissions || typeof global.navigator.permissions.query !== 'function') {
        return Promise.resolve({ supported: false, state: 'unknown' });
      }
      return Promise.resolve(global.navigator.permissions.query({ name: kind })).then(function (st) {
        var s = (st && st.state) || 'unknown';
        if (s !== 'granted' && s !== 'prompt' && s !== 'denied') s = 'unknown';
        return { supported: true, state: s, status: st };
      }).catch(function () {
        return { supported: false, state: 'unknown' };
      });
    } catch (e) {
      return Promise.resolve({ supported: false, state: 'unknown' });
    }
  }

  function permissionState(opts) {
    var kinds = getKinds(opts);
    var out = { microphone: 'unknown', camera: 'unknown' };
    return Promise.all(kinds.map(function (k) {
      return queryOne(k).then(function (r) { out[k] = r.state; });
    })).then(function () {
      out.audio = out.microphone;
      out.video = out.camera;
      return out;
    });
  }

  function classifyError(err, kinds, states) {
    var name = (err && err.name) || 'Error';
    var statesMap = states || {};
    var label = kindLabel(kinds);
    var base = {
      ok: false,
      name: name,
      kinds: kinds,
      kindLabel: label,
      permission: statesMap,
      detail: (err && err.message) || '',
      retryLabel: RETRY_LABEL
    };

    if ((name === 'SecurityError' || name === 'TypeError') && isInsecureContext()) {
      return Object.assign(base, insecureError(kinds));
    }
    if (name === 'TypeError' && (!global.navigator || !global.navigator.mediaDevices || typeof global.navigator.mediaDevices.getUserMedia !== 'function')) {
      return Object.assign(base, unsupportedError(kinds));
    }

    if (name === 'NotAllowedError' || name === 'PermissionDeniedError' || name === 'SecurityError') {
      var denied = kinds.filter(function (k) { return statesMap[k] === 'denied'; });
      if (denied.length) {
        var deniedLabel = denied.length === kinds.length ? label : kindLabel(denied);
        var verb = deniedLabel.indexOf('&') >= 0 ? ' are' : ' is';
        var siteName = 'this site';
        try { if (global.location && global.location.hostname) siteName = global.location.hostname; } catch (e) {}
        var deniedKindsWord = denied.map(function (k) { return k === 'camera' ? 'Camera' : 'Microphone'; }).join(' and ');
        return Object.assign(base, {
          reason: 'site-blocked',
          message: deniedLabel + verb + ' blocked for this site only (' + siteName + '). Chrome will not show the Allow bar until you reset it: tap the settings icon at the left of the address bar → Permissions → ' + deniedKindsWord + ' → Allow (or Clear & reset), then reload and tap Try Allow Again.',
          fix: 'Tap the settings/tune icon at the left of the address bar → Permissions → ' + deniedKindsWord + ' → Allow (or Clear & reset). Reload the page, then tap Try Allow Again.',
          showRetry: true,
          retryLabel: RETRY_LABEL
        });
      }
      return Object.assign(base, {
        reason: 'prompt-dismissed',
        message: label + ' permission prompt was dismissed. Tap again and choose Allow (or press Try Allow Again).',
        fix: 'Tap again and choose Allow in the browser dialog.',
        showRetry: true,
        retryLabel: RETRY_LABEL
      });
    }

    if (name === 'NotReadableError' || name === 'TrackStartError' || name === 'AbortError') {
      return Object.assign(base, {
        reason: 'busy',
        message: 'Microphone or camera is busy in another app or tab.',
        fix: 'Close the other app/tab using the mic or camera, then try again.',
        showRetry: false
      });
    }

    if (name === 'NotFoundError' || name === 'DevicesNotFoundError') {
      return Object.assign(base, {
        reason: 'not-found',
        message: 'No microphone or camera detected on this device.',
        fix: 'Connect a microphone or camera and try again.',
        showRetry: false
      });
    }

    if (name === 'OverconstrainedError' || name === 'ConstraintNotSatisfiedError') {
      return Object.assign(base, {
        reason: 'constraints',
        message: 'This camera/microphone mode is not supported on this device. Try a simpler mode or an audio-only call.',
        fix: 'Try an audio-only call or a different camera mode.',
        showRetry: false
      });
    }

    return Object.assign(base, {
      reason: 'unknown',
      message: 'Could not start microphone/camera (' + name + '). Check this site’s permission and try again.',
      fix: 'Check the browser site permissions and try again.',
      showRetry: false
    });
  }

  function request(opts) {
    opts = opts || {};
    var kinds = getKinds(opts);
    var env = environmentError(kinds);
    if (env) return Promise.resolve(env);
    if (!kinds.length) {
      return Promise.resolve({
        ok: false, reason: 'invalid-request', name: 'InvalidRequest',
        message: 'No microphone or camera was requested.', kinds: [],
        permission: {}, showRetry: false, retryLabel: RETRY_LABEL
      });
    }
    var constraints = buildConstraints(opts);
    var pending;
    try {
      /* Synchronous call: keeps pointerdown / touch / click user activation on mobile. */
      pending = global.navigator.mediaDevices.getUserMedia(constraints);
    } catch (err) {
      pending = Promise.reject(err);
    }
    return Promise.resolve(pending).then(function (stream) {
      return permissionState(opts).then(function (states) {
        kinds.forEach(function (k) {
          states[k] = 'granted';
          if (k === 'microphone') states.audio = 'granted';
          if (k === 'camera') states.video = 'granted';
        });
        return { ok: true, stream: stream, kinds: kinds, constraints: constraints, permission: states };
      });
    }, function (err) {
      return permissionState(opts).then(function (states) {
        return classifyError(err || {}, kinds, states);
      });
    });
  }

  var primeInFlight = null;
  function primePermission(opts) {
    opts = opts || {};
    var btn = opts.button || null;
    if (primeInFlight) return primeInFlight;
    var originalText = btn ? btn.textContent : '';
    if (btn) {
      btn.disabled = true;
      if (opts.busyText) btn.textContent = opts.busyText;
      btn.setAttribute('aria-busy', 'true');
    }
    var reqOpts = {};
    if (opts.audio) reqOpts.audio = opts.audio;
    if (opts.video) reqOpts.video = opts.video;
    /* request() calls getUserMedia synchronously inside this call stack. */
    primeInFlight = request(reqOpts).then(function (res) {
      if (res.ok) {
        try { res.stream.getTracks().forEach(function (t) { t.stop(); }); } catch (e) {}
        res.stream = null;
        res.stopped = true;
        if (!res.message) res.message = (res.kinds.length > 1 ? 'Mic & camera ready.' : res.kinds[0] === 'camera' ? 'Camera ready.' : 'Mic ready.');
        if (btn) {
          btn.disabled = false;
          btn.removeAttribute('aria-busy');
          btn.textContent = opts.readyText || (res.kinds.length > 1 ? 'Mic & camera ready' : res.kinds[0] === 'camera' ? 'Camera ready' : 'Mic ready');
          btn.classList.add('is-ready');
          btn.setAttribute('data-media-ready', '1');
        }
      } else if (btn) {
        btn.disabled = false;
        btn.removeAttribute('aria-busy');
        btn.textContent = originalText;
      }
      if (typeof opts.onResult === 'function') { try { opts.onResult(res); } catch (e) {} }
      primeInFlight = null;
      return res;
    }, function (err) {
      var res = classifyError(err || {}, getKinds(reqOpts), {});
      if (btn) { btn.disabled = false; btn.removeAttribute('aria-busy'); btn.textContent = originalText; }
      if (typeof opts.onResult === 'function') { try { opts.onResult(res); } catch (e) {} }
      primeInFlight = null;
      return res;
    });
    return primeInFlight;
  }

  function watch(opts, cb) {
    var kinds = getKinds(opts);
    var state = { microphone: 'unknown', camera: 'unknown', audio: 'unknown', video: 'unknown' };
    var stopped = false;
    var statuses = [];
    function emit() {
      if (stopped) return;
      state.audio = state.microphone;
      state.video = state.camera;
      if (typeof cb === 'function') { try { cb(Object.assign({}, state)); } catch (e) {} }
    }
    if (global.navigator && global.navigator.permissions && typeof global.navigator.permissions.query === 'function') {
      kinds.forEach(function (kind) {
        queryOne(kind).then(function (r) {
          if (stopped) return;
          state[kind] = r.state;
          if (r.status) {
            statuses.push(r.status);
            try {
              r.status.onchange = function () {
                var next = r.status.state;
                if (next !== 'granted' && next !== 'prompt' && next !== 'denied') next = 'unknown';
                state[kind] = next;
                emit();
              };
            } catch (e) {}
          }
          emit();
        });
      });
    } else {
      emit();
    }
    return function stopWatch() {
      stopped = true;
      statuses.forEach(function (st) { try { st.onchange = null; } catch (e) {} });
    };
  }

  function injectStyle() {
    if (!doc || !doc.head || doc.getElementById('vexel-media-permission-style')) return;
    var style = doc.createElement('style');
    style.id = 'vexel-media-permission-style';
    style.textContent =
      '.vexel-media-retry{display:inline-flex;align-items:center;justify-content:center;margin:2px 0 2px 6px;padding:6px 11px;min-height:28px;border:1.5px solid #E0402A;border-radius:999px;background:#E0402A;color:#fff;font-family:inherit;font-size:9px;font-weight:700;line-height:1.2;letter-spacing:.02em;text-transform:none;cursor:pointer;vertical-align:middle;white-space:nowrap;box-shadow:0 2px 0 rgba(20,20,19,.18);-webkit-tap-highlight-color:transparent}' +
      '.vexel-media-retry.secondary{background:transparent;color:inherit;border-color:currentColor;box-shadow:none;opacity:.92}' +
      '.vexel-media-retry:hover{filter:brightness(1.07)}.vexel-media-retry:active{transform:translateY(1px)}' +
      '.vexel-media-msg{vertical-align:middle}';
    doc.head.appendChild(style);
  }

  /* Renders message + optional inline Try Allow Again / extra action buttons.
   * opts: { onRetry, retryLabel, retryClass, extraActions:[{label,onClick,className}], okText, errorClass, okClass, useStatusClasses }
   */
  function showInline(target, result, opts) {
    opts = opts || {};
    var el = typeof target === 'string' ? (doc ? doc.getElementById(target) : null) : target;
    if (!el) return null;
    var errClass = opts.errorClass || 'err';
    var okClass = opts.okClass || 'ok';
    var useStatusClasses = opts.useStatusClasses !== false;
    el.textContent = '';
    if (useStatusClasses) el.classList.remove(errClass, okClass);
    if (!result || result.ok) {
      if (opts.okText) {
        el.textContent = opts.okText;
        if (useStatusClasses) el.classList.add(okClass);
      }
      return el;
    }
    if (useStatusClasses) el.classList.add(errClass);
    var span = doc.createElement('span');
    span.className = 'vexel-media-msg';
    span.textContent = result.message || 'Could not access microphone or camera.';
    el.appendChild(span);

    function addAction(label, fn, cls) {
      if (!label || typeof fn !== 'function') return;
      var b = doc.createElement('button');
      b.type = 'button';
      b.className = 'vexel-media-retry' + (cls ? ' ' + cls : '');
      b.textContent = label;
      b.addEventListener('click', function (ev) {
        ev.preventDefault();
        ev.stopPropagation();
        fn(result);
      });
      el.appendChild(doc.createTextNode(' '));
      el.appendChild(b);
    }

    if (result.showRetry && opts.retryLabel !== false) {
      addAction(opts.retryLabel || result.retryLabel || RETRY_LABEL, opts.onRetry, opts.retryClass || '');
    }
    if (Array.isArray(opts.extraActions)) {
      opts.extraActions.forEach(function (a) {
        if (a && a.label && typeof a.onClick === 'function') addAction(a.label, a.onClick, a.className || 'secondary');
      });
    }
    return el;
  }

  injectStyle();

  global.VexelMedia = {
    __vexelMedia: true,
    version: '1.0.0',
    request: request,
    primePermission: primePermission,
    permissionState: permissionState,
    check: permissionState,
    watch: watch,
    showInline: showInline,
    getKinds: getKinds,
    kindLabel: kindLabel,
    buildConstraints: buildConstraints,
    insecureFix: insecureFix,
    retryLabel: RETRY_LABEL
  };
})(typeof window !== 'undefined' ? window : this);
