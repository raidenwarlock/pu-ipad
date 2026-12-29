import Foundation

/// The page-side script of website sources (the same file the Android app injects: it finds songs on a page, types a search into the
/// site, starts the page's own player and reports what that player is doing, and mutes + skips adverts). It is injected into every
/// page of the hidden browsers (see WebEngine). Everything it offers is exposed as `window.__pu`.
enum WebScript {
    private static let base: String = #"""
/*
 * pu_web.js: the script the app injects into your website's pages (in the hidden browser).
 * It can (1) find the songs on a page, (2) type a search into the site, (3) start playing and report
 * back what the page's <audio>/<video> is doing. Everything is exposed as window.__pu.
 *
 * Your site can make this much more reliable by defining window.puMusic (see WEBSITE_INTEGRATION.md),
 * but it also works on plain pages by guessing.
 */
(function () {
  if (window.__pu && window.__pu.v === 1) return;
  var pu = { v: 1, job: null, tracked: [], els: [], cur: null, endedAt: 0 };
  window.__pu = pu;
  pu.want = false;      // true while the app wants music to be playing
  pu.cmdAt = 0;

  // ------------------------------------------------------------ keep the page believing it is on screen
  // Many sites pause their player when the tab is hidden, loses focus or the video scrolls out of view. The hidden browser is
  // never "on screen", so those checks are answered "yes, visible" and the events that announce the opposite are swallowed.
  try {
    var def = function (o, k, v) { try { Object.defineProperty(o, k, { get: function () { return v; }, configurable: true }); } catch (e) {} };
    def(document, 'hidden', false); def(document, 'visibilityState', 'visible');
    def(document, 'webkitHidden', false); def(document, 'webkitVisibilityState', 'visible');
    try { document.hasFocus = function () { return true; }; } catch (e) {}
    var BLOCK = { visibilitychange: 1, webkitvisibilitychange: 1, blur: 1, pagehide: 1, freeze: 1 };
    var oa = EventTarget.prototype.addEventListener;
    EventTarget.prototype.addEventListener = function (t, l, o) {
      if (BLOCK[t] && (this === document || this === window)) return;
      return oa.call(this, t, l, o);
    };
    Object.keys(BLOCK).forEach(function (t) {
      oa.call(window, t, function (e) { e.stopImmediatePropagation(); }, true);
      oa.call(document, t, function (e) { e.stopImmediatePropagation(); }, true);
    });
    var IO = window.IntersectionObserver;
    if (IO) {
      window.IntersectionObserver = function (cb) {
        var self = this;
        this.observe = function (el) {
          setTimeout(function () {
            try {
              var r = el.getBoundingClientRect();
              cb([{ target: el, isIntersecting: true, intersectionRatio: 1, time: Date.now(), boundingClientRect: r, intersectionRect: r, rootBounds: null }], self);
            } catch (e) {}
          }, 0);
        };
        this.unobserve = function () {}; this.disconnect = function () {}; this.takeRecords = function () { return []; };
      };
    }
  } catch (e) {}

  // ------------------------------------------------------------ helpers
  var AUDIO_EXT = /\.(mp3|m4a|aac|ogg|oga|opus|wav|flac|weba|mpga)(\?|#|$)/i;
  var EXPLICIT_AUDIO_ATTRS = ['data-audio', 'data-audio-src', 'data-audio-url', 'data-mp3', 'data-stream', 'data-stream-url', 'data-preview'];
  var GENERIC_AUDIO_ATTRS = ['data-src', 'data-url', 'data-file', 'data-track', 'data-href', 'data-source'];
  var PLAY_SEL = '[data-pu-play],button[aria-label*="play" i],[role=button][aria-label*="play" i],button[title*="play" i],a[title*="play" i],' +
    '[class*="play-btn"],[class*="playBtn"],[class*="play_btn"],[class*="btn-play"],[class*="play-button"],[class*="PlayButton"],[class*="playButton"],.play,#play,[id*="play" i]';

  function sleep(ms) { return new Promise(function (r) { setTimeout(r, ms); }); }
  function abs(u) { try { return new URL(u, location.href).href; } catch (e) { return ''; } }
  function httpUrl(u) { if (!u) return ''; var a = abs(u); return /^https?:/i.test(a) ? a : ''; }
  function txt(el) { return el ? (el.textContent || '').replace(/\s+/g, ' ').trim() : ''; }
  function attr(el, n) { return el && el.getAttribute ? (el.getAttribute(n) || '') : ''; }
  function q1(root, sel) { if (!sel) return null; try { return root.querySelector(sel); } catch (e) { return null; } }
  function qa(root, sel) { try { return Array.prototype.slice.call(root.querySelectorAll(sel)); } catch (e) { return []; } }
  function norm(s) { return String(s || '').toLowerCase().replace(/[^\p{L}\p{N}]+/gu, ''); }
  function visible(el) {
    try { return !!(el.offsetWidth || el.offsetHeight || (el.getClientRects && el.getClientRects().length)); } catch (e) { return true; }
  }
  function firstVisible(list) {
    for (var i = 0; i < list.length; i++) if (visible(list[i])) return list[i];
    return list[0] || null;
  }
  function fileTitle(u) {
    try {
      var p = new URL(u).pathname.split('/').pop() || '';
      return decodeURIComponent(p).replace(/\.[a-z0-9]{2,4}$/i, '').replace(/[_\-]+/g, ' ').trim();
    } catch (e) { return ''; }
  }
  function imgUrl(el, root) {
    var v = '';
    if (el) {
      if (el.tagName === 'IMG') v = el.currentSrc || attr(el, 'src') || attr(el, 'data-src') || attr(el, 'data-lazy-src') || attr(el, 'data-original');
      else {
        try {
          var bg = getComputedStyle(el).backgroundImage || '';
          var m = /url\(["']?([^"')]+)["']?\)/.exec(bg);
          if (m) v = m[1];
        } catch (e) {}
      }
    }
    if (!v && root) v = attr(root, 'data-art') || attr(root, 'data-cover') || attr(root, 'data-image') || attr(root, 'data-thumb');
    return httpUrl(v);
  }

  // ------------------------------------------------------------ adverts
  // (a) Search results: a card that is an advert (an "Ad" / "Sponsored" badge, an ad slot, a promoted result) is never listed.
  var AD_WORD = /^(ad|ads|advert|advertisement|sponsored|promoted|sponsored by .{1,40}|promoted by .{1,40}|anzeige|publicit[e\u00e9]|publicidad)$/i;
  var AD_TOKEN = /(^|[\s_\-:])(ad|ads|advert|advertisement|adslot|adunit|adsbygoogle|sponsored|promoted|promo-card)($|[\s_\-:])/i;
  function clsOf(n) { var c = n.className; return (c && c.baseVal !== undefined ? c.baseVal : c) || ''; }
  function isAdEl(el) {
    try {
      var n = el, d = 0;
      while (n && n.nodeType === 1 && d < 3 && !/^(MAIN|BODY|HTML)$/.test(n.tagName)) {
        var tag = (n.tagName || '').toLowerCase();
        if (/(^|-)ad(-|$)|^ytd-(promoted|display-ad)|adslot|ad-slot/.test(tag)) return true;
        if (AD_TOKEN.test(clsOf(n)) || AD_TOKEN.test(n.id || '')) return true;
        if (n.hasAttribute && (n.hasAttribute('data-ad') || n.hasAttribute('data-ad-slot') || n.hasAttribute('data-is-ad') || n.hasAttribute('data-ad-id') || attr(n, 'data-sponsored') === 'true')) return true;
        if (AD_WORD.test(attr(n, 'aria-label').trim())) return true;
        n = n.parentElement; d++;
      }
      // a small badge inside the card that only says "Ad" / "Sponsored"
      var badges = qa(el, 'span,div,p,b,i,small,label,yt-formatted-string,badge-shape,ytd-badge-supported-renderer');
      for (var i = 0; i < badges.length && i < 80; i++) {
        var b = badges[i];
        if (b.children && b.children.length > 1) continue;
        var t = txt(b);
        if (t.length > 0 && t.length <= 40 && AD_WORD.test(t)) return true;
      }
    } catch (e) {}
    return false;
  }

  // (b) While a song plays: an advert can come before the song, in the middle of it, or after it. All three are handled by the same guard below.
  var AD_HOSTS = /(doubleclick|googlesyndication|googleadservices|imasdk|pubads|adservice|adsrvr|adnxs|moatads|spotxchange|adswizz|advertising\.com|pubmatic|rubiconproject|criteo|taboola|outbrain|smaato|inmobi|applovin|unityads|admob|adcolony|adform|2mdn|serving-sys|fwmrm|freewheel|springserve|adsafeprotected|amazon-adsystem|openx\.net|casalemedia|innovid|tubemogul|scorecardresearch)\./i;
  var AD_PATH = /(^|\/)(ads?|adserver|adservice|adserving|advert|adverts|advertisement|advertising|pagead|preroll|pre-roll|midroll|mid-roll|postroll|post-roll|adbreak|ad-break|ad_break)(\/|\.|-|_|$)/i;
  var AD_QUERY = /[?&](adid|ad_id|adunit|ad_unit|adtype|ad_type|adbreak|ad_break|adformat|ad_slot)=/i;
  function adUrl(u) {
    if (!u || /^(blob|data):/i.test(u)) return false;
    try {
      var p = new URL(u, location.href);
      if (AD_HOSTS.test(p.host + '.') || /(^|\.)(ads?|adserver)\d*\./i.test(p.host)) return true;
      return AD_PATH.test(p.pathname) || AD_QUERY.test(p.search);
    } catch (e) { return false; }
  }
  // classes players put on themselves ONLY while an advert plays (exact class names, so "upload-playing" never matches)
  var AD_FLAG_SEL = '.ad-showing,.ad-interrupting,.vjs-ad-playing,.vjs-ad-loading,.jw-flag-ads,.jw-flag-ads-vpaid,.jw-flag-ads-googleima,.ytp-ad-player-overlay,.videoAdUi';
  var AD_CLASS_RE = /(^|[\s_\-])(is[-_]?)?(ad|ads|advert|advertisement)[-_]?(playing|showing|interrupting|break)($|[\s_\-])/i;
  var SKIP_SEL = '.ytp-ad-skip-button,.ytp-ad-skip-button-modern,.ytp-skip-ad-button,.videoAdUiSkipButton,.jw-skip,.skip-ad,.skip-ad-button,[class~="skipAd"],button[aria-label*="skip ad" i]';

  function skipButton() {
    var list = qa(document, SKIP_SEL), i;
    for (i = 0; i < list.length; i++) if (visible(list[i])) return list[i];
    // a button that only says "Skip ad": the page-wide scan is done at most once a second
    if (Date.now() - (pu.skipScanAt || 0) < 1000) return null;
    pu.skipScanAt = Date.now();
    var c = qa(document, 'button,[role=button]');
    for (i = 0; i < c.length && i < 400; i++) { var t = txt(c[i]); if (t.length < 30 && /^skip( the)? ads?\b/i.test(t) && visible(c[i])) return c[i]; }
    return null;
  }
  // does the page itself say an advert is playing right now?
  function pageAdFlag() {
    try {
      if (document.querySelector(AD_FLAG_SEL)) return true;
      if (AD_CLASS_RE.test(clsOf(document.documentElement)) || (document.body && AD_CLASS_RE.test(clsOf(document.body)))) return true;
      var m = pu.cur || pu.songEl, n = m, d = 0;
      while (n && n.nodeType === 1 && d < 8) { if (AD_CLASS_RE.test(clsOf(n))) return true; n = n.parentElement; d++; }
      if (skipButton()) return true;
    } catch (e) {}
    return false;
  }

  // ------------------------------------------------------------ media tracking (also catches new Audio() that is never in the page)
  pu.track = function (m) {
    if (pu.tracked.indexOf(m) < 0) pu.tracked.push(m);
  };
  try {
    var op = HTMLMediaElement.prototype.play;
    if (!op.__pu) {
      var np = function () { try { pu.track(this); } catch (e) {} return op.apply(this, arguments); };
      np.__pu = true;
      HTMLMediaElement.prototype.play = np;
    }
  } catch (e) {}
  try {
    document.addEventListener('ended', function (e) {
      if (e.target && e.target.tagName && /^(AUDIO|VIDEO)$/.test(e.target.tagName)) pu.endedAt = Date.now();
    }, true);
  } catch (e) {}

  function unmute(m) { try { m.muted = false; if (m.volume === 0) m.volume = 1; } catch (e) {} }

  function area(m) { try { var r = m.getBoundingClientRect(); return r.width * r.height; } catch (e) { return 0; } }
  function score(m) {
    var sc = 0;
    if (!m.paused && !m.ended) sc += 4;
    if (!m.muted) sc += 3;
    if (area(m) > 40000) sc += 2;
    if (m.loop || m.hasAttribute('loop')) sc -= 6;
    if (m.muted && m.hasAttribute('autoplay') && area(m) < 40000) sc -= 3;     // a hover preview
    if (m === pu.cur) sc += 2;                                                  // stay with the one we chose
    if (m === pu.songEl) sc += 3;                                               // ... and above all with the song
    if (m === pu.adEl) sc -= 20;                                                // never the advert
    try { if (pu.armed && adUrl(m.currentSrc || m.src)) sc -= 20; } catch (e) {}
    return sc;
  }
  // the page's main player: of all <audio>/<video> that have a source, the one that is playing, has sound and is biggest
  function media() {
    var all = pu.tracked.concat(qa(document, 'audio,video')), best = null, bs = -99;
    for (var i = 0; i < all.length; i++) {
      var m = all[i];
      if (!m || !(m.currentSrc || m.src) || all.indexOf(m) !== i) continue;
      var sc = score(m);
      if (sc > bs) { bs = sc; best = m; }
    }
    return best;
  }

  // ------------------------------------------------------------ the ad guard
  pu.armed = false; pu.ad = false; pu.ads = 0; pu.off = false;
  pu.songEl = null; pu.songSrc = ''; pu.songDur = 0; pu.adEl = null; pu.saved = []; pu.ffTimes = [];

  function allMedia() {
    var all = pu.tracked.concat(qa(document, 'audio,video')), out = [];
    for (var i = 0; i < all.length; i++) {
      var m = all[i];
      if (m && (m.currentSrc || m.src) && out.indexOf(m) < 0) out.push(m);
    }
    return out;
  }
  function endAd() {
    pu.ad = false; pu.adEl = null;
    pu.saved.forEach(function (s) {
      try { s.el.playbackRate = s.rate; } catch (e) {}
      if (s.el === pu.songEl) { try { s.el.muted = pu.want ? false : s.muted; if (s.vol > 0) s.el.volume = s.vol; } catch (e) {} }
    });
    pu.saved = [];
    // the page paused the song for the advert and did not start it again: start it
    var so = pu.songEl;
    if (pu.want && so && so.paused && !so.ended) { try { var p = so.play(); if (p && p.catch) p.catch(function () {}); } catch (e) {} }
  }
  function saved(el) { for (var i = 0; i < pu.saved.length; i++) if (pu.saved[i].el === el) return pu.saved[i]; return null; }

  pu.guard = function () {
    if (!pu.armed || pu.off) return;
    var flag = pageAdFlag(), list = allMedia(), cands = [], i;
    for (i = 0; i < list.length; i++) {
      var x = list[i], src = x.currentSrc || x.src || '', du = x.duration, why = '';
      if (flag && (!x.paused || x === pu.adEl)) why = 'page';                                                       // the player says "advert" and this is what plays
      else if (src && adUrl(src) && !(isFinite(du) && du > 180)) why = 'url';                                       // the sound comes from an ad address
      else if (pu.songDur > 100 && pu.songSrc && src && src !== pu.songSrc && isFinite(du) && du > 0 && du < 75 && du < pu.songDur * 0.5) why = 'short';   // a short clip took the song's place
      if (!why) continue;
      // The song's own player is only touched when it really switched to something else (another address, or another length).
      // A flag that is wrong must never make the app skip the real song.
      if (x === pu.songEl && why === 'page') {
        var changed = (src !== pu.songSrc) || (pu.songDur > 0 && isFinite(du) && Math.abs(du - pu.songDur) > Math.max(3, pu.songDur * 0.05));
        if (!changed) continue;
      }
      cands.push(x);
    }
    var sb = flag ? skipButton() : null;
    if (sb) { try { sb.click(); } catch (e) {} }
    if (!cands.length) {
      if (pu.ad) endAd();
      // learn the song's length once the page knows it
      var so = pu.songEl;
      if (so && !pu.songDur && (so.currentSrc || so.src) === pu.songSrc && isFinite(so.duration) && so.duration > 0) pu.songDur = so.duration;
      return;
    }
    if (!pu.ad) { pu.ad = true; pu.ads++; }
    for (i = 0; i < cands.length; i++) {
      var c = cands[i], d = c.duration;
      if (!saved(c)) pu.saved.push({ el: c, rate: (c.playbackRate > 0 && c.playbackRate <= 4) ? c.playbackRate : 1, muted: c.muted, vol: c.volume });
      try { c.muted = true; } catch (e) {}
      pu.adEl = c;
      if (isFinite(d) && d > 0 && d <= 120) {   // adverts are short: a long file is a song, never run it to its end (the page would go on to some other song)
        try { c.playbackRate = 16; } catch (e) {}
        var now = Date.now();
        if (c.currentTime < d - 0.3 && now - (c.__puFf || 0) > 1200) {
          c.__puFf = now;
          pu.ffTimes = pu.ffTimes.filter(function (v) { return now - v < 20000; });
          pu.ffTimes.push(now);
          // safety: if this keeps happening the guard is probably wrong about this page. Stop guarding it and let the page play untouched.
          if (pu.ffTimes.length >= 5) { pu.off = true; endAd(); return; }
          try { c.currentTime = Math.max(0, d - 0.1); } catch (e) {}
        }
      }
    }
  };
  setInterval(function () { try { pu.guard(); } catch (e) {} }, 250);

  // ------------------------------------------------------------ finding songs on a page
  function audioIn(el) {
    var i, v, list;
    for (i = 0; i < EXPLICIT_AUDIO_ATTRS.length; i++) {
      v = attr(el, EXPLICIT_AUDIO_ATTRS[i]);
      if (v) return httpUrl(v);
    }
    for (i = 0; i < GENERIC_AUDIO_ATTRS.length; i++) {
      v = attr(el, GENERIC_AUDIO_ATTRS[i]);
      if (v && AUDIO_EXT.test(v)) return httpUrl(v);
    }
    list = qa(el, '[' + EXPLICIT_AUDIO_ATTRS.join('],[') + ']');
    for (i = 0; i < list.length; i++) for (var j = 0; j < EXPLICIT_AUDIO_ATTRS.length; j++) {
      v = attr(list[i], EXPLICIT_AUDIO_ATTRS[j]);
      if (v) return httpUrl(v);
    }
    list = qa(el, 'audio[src],audio source[src],source[type^="audio"][src]');
    for (i = 0; i < list.length; i++) if (list[i].getAttribute('src')) return httpUrl(list[i].getAttribute('src'));
    list = qa(el, 'a[href]');
    for (i = 0; i < list.length; i++) if (AUDIO_EXT.test(list[i].getAttribute('href') || '')) return httpUrl(list[i].getAttribute('href'));
    list = qa(el, '[' + GENERIC_AUDIO_ATTRS.join('],[') + ']');
    for (i = 0; i < list.length; i++) for (var k = 0; k < GENERIC_AUDIO_ATTRS.length; k++) {
      v = attr(list[i], GENERIC_AUDIO_ATTRS[k]);
      if (v && AUDIO_EXT.test(v)) return httpUrl(v);
    }
    return '';
  }

  function fromEl(el, cfg) {
    var title = cfg.title ? txt(q1(el, cfg.title)) : '';
    if (!title) title = attr(el, 'data-title') || attr(el, 'data-name');
    if (!title) title = txt(q1(el, '[data-title],h1,h2,h3,h4,h5,[itemprop=name],[class*="title" i],[class*="name" i]'));
    var a = cfg.link ? q1(el, cfg.link) : null;
    if (!a) a = (el.matches && el.matches('a[href]')) ? el : q1(el, 'a[href]');
    if (!title && a) title = attr(a, 'aria-label') || attr(a, 'title') || txt(a);
    if (!title) title = txt(el).slice(0, 80);
    var artist = cfg.artist ? txt(q1(el, cfg.artist)) : '';
    if (!artist) artist = attr(el, 'data-artist') || txt(q1(el, '[data-artist],[itemprop=byArtist],[class*="artist" i],[class*="author" i],[class*="singer" i]'));
    var img = cfg.art ? q1(el, cfg.art) : q1(el, 'img');
    var page = attr(el, 'data-pu-page') || attr(el, 'data-href') || (a ? a.getAttribute('href') : '') || '';
    return {
      title: title.slice(0, 200), artist: artist.slice(0, 200), art: imgUrl(img, el),
      page: AUDIO_EXT.test(page) ? '' : httpUrl(page), audio: audioIn(el),
      id: attr(el, 'data-pu-id') || attr(el, 'data-id') || ''
    };
  }

  function walkLd(node, out) {
    if (!node || typeof node !== 'object') return;
    if (Array.isArray(node)) { node.forEach(function (n) { walkLd(n, out); }); return; }
    var t = node['@type'];
    var types = Array.isArray(t) ? t : [t];
    if (types.indexOf('MusicRecording') >= 0 && node.name) {
      var by = node.byArtist;
      var artist = Array.isArray(by) ? (by[0] && by[0].name) : (by && (by.name || by));
      var au = node.audio;
      var audio = typeof au === 'string' ? au : (au && (au.contentUrl || au.url)) || node.contentUrl || '';
      var img = Array.isArray(node.image) ? node.image[0] : node.image;
      if (img && typeof img === 'object') img = img.url;
      out.push({ title: String(node.name), artist: typeof artist === 'string' ? artist : '', art: httpUrl(img), page: httpUrl(node.url), audio: httpUrl(audio), id: '' });
    }
    for (var k in node) if (k !== '@type' && typeof node[k] === 'object') walkLd(node[k], out);
  }

  function fromLd() {
    var out = [];
    qa(document, 'script[type="application/ld+json"]').forEach(function (s) {
      try { walkLd(JSON.parse(s.textContent), out); } catch (e) {}
    });
    return { items: out, els: out.map(function () { return null; }) };
  }

  function fromAudioFallback() {
    var items = [], els = [], seen = {};
    qa(document, 'a[href]').forEach(function (a) {
      var h = a.getAttribute('href') || '';
      if (!AUDIO_EXT.test(h)) return;
      var u = httpUrl(h);
      if (!u || seen[u]) return;
      seen[u] = 1;
      items.push({ title: (attr(a, 'title') || txt(a) || fileTitle(u)).slice(0, 200), artist: '', art: '', page: '', audio: u, id: '' });
      els.push(a);
    });
    qa(document, 'audio[src],audio source[src]').forEach(function (m) {
      var u = httpUrl(m.getAttribute('src'));
      if (!u || seen[u]) return;
      seen[u] = 1;
      var host = m.closest ? (m.closest('[class*="track" i],[class*="song" i],li,article') || m) : m;
      items.push({ title: (attr(host, 'title') || txt(q1(host, 'h1,h2,h3,h4,[class*="title" i]')) || fileTitle(u)).slice(0, 200), artist: '', art: '', page: '', audio: u, id: '' });
      els.push(host);
    });
    return { items: items, els: els };
  }

  var TRACK_PATH = /\/(track|tracks|song|songs|music|listen|play|audio|watch)\/[^\/?#]+/i;
  function fromTrackLinks() {
    var items = [], els = [], seen = {};
    qa(document, 'a[href]').forEach(function (a) {
      if (items.length >= 50) return;
      var u = httpUrl(a.getAttribute('href'));
      if (!u || seen[u]) return;
      var p; try { p = new URL(u); } catch (e) { return; }
      if (p.host !== location.host || !TRACK_PATH.test(p.pathname)) return;
      var img = q1(a, 'img');
      var title = attr(a, 'aria-label') || attr(a, 'title') || txt(a) || (img && attr(img, 'alt')) || '';
      if (!title || title.length > 120) return;
      seen[u] = 1;
      items.push({ title: title, artist: '', art: imgUrl(img, null), page: u, audio: '', id: '' });
      els.push(a);
    });
    return { items: items, els: els };
  }

  function inChrome(el) { return !!(el.closest && el.closest('header,nav,footer,aside,[role=navigation],[role=banner],[role=contentinfo]')); }

  function watchKey(a) {
    var h = a.getAttribute('href') || '';
    if (!/\/watch\b|[?&]v=/i.test(h) || AUDIO_EXT.test(h)) return '';
    var u; try { u = new URL(h, location.href); } catch (e) { return ''; }
    if (u.host !== location.host) return '';
    return u.searchParams.get('v') || (u.pathname + u.search);
  }
  // YouTube-style results: every card links to a watch page; the card is the biggest box around the link that holds only that one video
  function cardOf(a, kf) {
    kf = kf || watchKey;
    var p = a, n = 0;
    while (p.parentElement && n < 7 && !/^(MAIN|BODY|HTML)$/.test(p.parentElement.tagName)) {
      var keys = {}, c = 0;
      qa(p.parentElement, 'a[href]').forEach(function (x) { var k = kf(x); if (k && !keys[k]) { keys[k] = 1; c++; } });
      if (c > 1) break;
      p = p.parentElement; n++;
    }
    return p;
  }
  function seconds(t) {
    var m = /(?:^|[^\d:])(?:(\d{1,2}):)?(\d{1,2}):(\d{2})(?!\d)/.exec(t || '');
    return m ? (+(m[1] || 0)) * 3600 + (+m[2]) * 60 + (+m[3]) : 0;
  }
  function fromWatchLinks() {
    var items = [], els = [], seen = {};
    qa(document, 'a[href]').forEach(function (a) {
      var key = watchKey(a);
      if (!key || seen[key] || items.length >= 50 || inChrome(a)) return;
      var card = cardOf(a);
      var anchors = qa(card, 'a[href]').filter(function (x) { return watchKey(x) === key; });
      var title = txt(q1(card, '#video-title,[id*="title" i],[class*="title" i]'));
      if (!title) title = txt(q1(card, 'h1,h2,h3,h4,h5'));
      for (var i = 0; !title && i < anchors.length; i++) title = attr(anchors[i], 'title') || txt(anchors[i]) || attr(anchors[i], 'aria-label');
      title = title.replace(/\s+/g, ' ').trim();
      if (!title || title.length > 160 || /^mix\s*[-\u2013:]\s/i.test(title)) return;       // "Mix - ..." are made-up playlists
      seen[key] = 1;
      var imgs = qa(card, 'img').filter(function (im) { return !/avatar|profile|channel|logo/i.test((im.className || '') + (im.id || '') + attr(im, 'alt')); });
      var img = imgs[0] || null;
  // The channel name: a named element first, else the start of the "Channel \u2022 views \u2022 age" line under the title.
  function channelOf(card, title) {
    var named = qa(card, '[class*="channel" i],[class*="artist" i],[class*="author" i],[class*="owner" i],[class*="uploader" i],[class*="byline" i]');
    for (var i = 0; i < named.length; i++) {
      var n = txt(named[i]).split(/[\u2022\u00b7]/)[0].trim();   // (an avatar link has no text: go on to the next one)
      if (n && n !== title) return n;
    }
    var lines = qa(card, 'div,span,p');
    for (var j = 0; j < lines.length; j++) {
      var m = /^(.{1,80}?)\s*[\u2022\u00b7]\s*[\d.,]+\s*[KMB]?\s*(views?|plays?)/i.exec(txt(lines[j]));
      if (m && m[1] !== title) return m[1].trim();
    }
    return '';
  }
      var chan = channelOf(card, title);
      items.push({ title: title, artist: chan.slice(0, 120), art: imgUrl(img, card), page: httpUrl(anchors[0].getAttribute('href')), audio: '',
                   id: '', dur: seconds(txt(card)) });
      els.push(card);
    });
    return { items: items, els: els };
  }

  // playlists: links to a playlist page (not to a single video that merely belongs to one)
  function listKey(a) {
    var h = a.getAttribute('href') || '';
    var u; try { u = new URL(h, location.href); } catch (e) { return ''; }
    if (u.host !== location.host || /\/watch\b/i.test(u.pathname)) return '';
    if (/\/playlists?\b/i.test(u.pathname) || u.searchParams.get('list')) return u.searchParams.get('list') || (u.pathname + u.search);
    return '';
  }
  function extractLists() {
    var out = [], seen = {};
    qa(document, 'a[href]').forEach(function (a) {
      var key = listKey(a);
      if (!key || seen[key] || out.length >= 12 || inChrome(a)) return;
      var card = cardOf(a, listKey);
      if (pu.abOn !== false && isAdEl(card)) return;
      var title = txt(q1(card, '#video-title,[id*="title" i],[class*="title" i]')) || txt(q1(card, 'h1,h2,h3,h4,h5')) || attr(a, 'title') || txt(a);
      title = title.replace(/\s+/g, ' ').trim();
      if (!title || title.length > 120) return;
      seen[key] = 1;
      var img = qa(card, 'img').filter(function (im) { return !/avatar|profile|channel|logo/i.test((im.className || '') + (im.id || '') + attr(im, 'alt')); })[0] || null;
      var cm = /(\d+)\s*(videos?|songs?|tracks?)/i.exec(txt(card));
      out.push({ title: title, page: httpUrl(a.getAttribute('href')), art: imgUrl(img, card), count: cm ? cm[1] + ' ' + cm[2].toLowerCase() : '' });
    });
    return out;
  }
  pu.extractLists = extractLists;

  // Google-style results: a heading (usually a link) per result, with a snippet under it
  function fromHeadings() {
    var items = [], els = [], seen = {};
    qa(document, 'h1,h2,h3,h4').forEach(function (h) {
      if (items.length >= 50 || inChrome(h)) return;
      var title = txt(h);
      if (!title || title.length > 150) return;
      var box = h.closest('article,li,[class*="result" i],[class*="card" i],[class*="item" i],[class*="song" i],[class*="track" i]') || h.parentElement;
      var a = h.closest('a[href]') || q1(h, 'a[href]') || (box && q1(box, 'a[href]'));
      if (!a) return;
      var u = httpUrl(a.getAttribute('href'));
      var key = u || title;
      if (seen[key] || (u && u === location.href)) return;
      var p; try { p = new URL(u); } catch (e) { return; }
      if (p.host !== location.host) return;
      seen[key] = 1;
      items.push({ title: title, artist: box ? txt(q1(box, '[class*="artist" i],[class*="author" i],[class*="singer" i],cite')) : '', art: imgUrl(box ? q1(box, 'img') : null, null),
                   page: AUDIO_EXT.test(u) ? '' : u, audio: AUDIO_EXT.test(u) ? u : (box ? audioIn(box) : ''), id: '' });
      els.push(box || a);
    });
    return { items: items, els: els };
  }

  // last resort: every link of this site in the page body (not the menu / footer), with readable text
  function fromBodyLinks() {
    var items = [], els = [], seen = {};
    qa(document, 'a[href]').forEach(function (a) {
      if (items.length >= 40 || inChrome(a)) return;
      var u = httpUrl(a.getAttribute('href'));
      if (!u || seen[u] || u === location.href) return;
      var p; try { p = new URL(u); } catch (e) { return; }
      if (p.host !== location.host || p.pathname === '/' || /^(#|javascript)/i.test(a.getAttribute('href'))) return;
      var img = q1(a, 'img');
      var title = attr(a, 'aria-label') || attr(a, 'title') || txt(a) || (img && attr(img, 'alt')) || '';
      if (title.length < 2 || title.length > 100) return;
      seen[u] = 1;
      items.push({ title: title, artist: '', art: imgUrl(img, null), page: AUDIO_EXT.test(u) ? '' : u, audio: AUDIO_EXT.test(u) ? u : '', id: '' });
      els.push(a);
    });
    return { items: items, els: els };
  }

  function extract(cfg) {
    cfg = cfg || {};
    var els = [], items = [];
    var marked = qa(document, '[data-pu-song]');
    if (marked.length) els = marked;
    else if (cfg.item) els = qa(document, cfg.item);
    if (els.length) {
      var keep = [], aligned = [];
      els.forEach(function (el) { var it = fromEl(el, cfg); if (it.title) { keep.push(it); aligned.push(el); } });
      items = keep; els = aligned;
    } else {
      var r = fromLd();
      if (!r.items.length) r = fromWatchLinks();
      if (!r.items.length) r = fromAudioFallback();
      if (!r.items.length) r = fromTrackLinks();
      if (!r.items.length) r = fromHeadings();
      if (!r.items.length) r = fromBodyLinks();
      items = r.items; els = r.els;
    }
    // adverts are not songs
    pu.abOn = !(cfg && cfg.ab === false);
    if (pu.abOn && !marked.length) {
      var kI = [], kE = [];
      for (var z = 0; z < items.length; z++) if (!(els[z] && isAdEl(els[z]))) { kI.push(items[z]); kE.push(els[z]); }
      items = kI; els = kE;
    }
    // remove duplicates, cap the list
    var seen = {}, oi = [], oe = [];
    for (var i = 0; i < items.length && oi.length < 60; i++) {
      if (/^mix\s*[-\u2013:]\s/i.test(items[i].title)) continue;
      var key = items[i].page || items[i].audio || items[i].id || norm(items[i].title + items[i].artist);
      if (seen[key]) continue;
      seen[key] = 1; oi.push(items[i]); oe.push(els[i]);
    }
    pu.els = oe;
    return oi;
  }
  pu.extract = extract;

  function sig(items) { return items.map(function (i) { return i.page || i.audio || i.id || i.title; }).join('|'); }

  // ------------------------------------------------------------ searching
  var SEARCH_INPUTS = [
    'input[type=search]', 'input[name=q]', 'input[name=s]', 'input[name=search]', 'input[name=query]', 'input[name=keyword]',
    'input[name=term]', 'input[placeholder*="search" i]', 'input[aria-label*="search" i]', 'input[id*="search" i]', 'input[class*="search" i]',
    '[role=searchbox]', '[role=search] input', 'form[role=search] input', 'input[type=text]', 'input:not([type])', 'form input:not([type=hidden]):not([type=checkbox]):not([type=radio]):not([type=submit]):not([type=button])'
  ];
  var SEARCH_TOGGLES = 'button[aria-label*="search" i],a[aria-label*="search" i],[class*="search-toggle" i],[class*="search-icon" i],[class*="searchBtn" i],[class*="search-btn" i],[id*="search-toggle" i]';

  function findSearchBox(cfg) {
    if (cfg && cfg.searchBox) { var c = q1(document, cfg.searchBox); if (c) return c; }
    for (var i = 0; i < SEARCH_INPUTS.length; i++) {
      var list = qa(document, SEARCH_INPUTS[i]).filter(function (e) { return !e.disabled && e.type !== 'hidden'; });
      if (list.length) return firstVisible(list);
    }
    return null;
  }

  // a search icon (magnifier button) that reveals the box
  function findToggle() {
    var t = firstVisible(qa(document, SEARCH_TOGGLES));
    if (t) return t;
    var c = qa(document, 'button,a,[role=button],[onclick],div,span,i,svg').filter(function (e) {
      var s = ((e.className && e.className.baseVal !== undefined ? e.className.baseVal : e.className) || '') + ' ' + (e.id || '') + ' ' + attr(e, 'aria-label') + ' ' + attr(e, 'title') + ' ' + attr(e, 'data-testid');
      return /search|magnif|lupe/i.test(s) && !/input|field|box/i.test(e.tagName) && visible(e);
    });
    if (!c.length) return null;
    var e = c[0];
    return (e.closest && e.closest('button,a,[role=button]')) || e;
  }
  function clickSubmit(el) {
    var form = el.form || (el.closest && el.closest('form'));
    var btn = form ? q1(form, 'button[type=submit],input[type=submit],button:not([type])') : null;
    var p = el.parentElement;
    for (var i = 0; !btn && p && i < 3; i++, p = p.parentElement) {
      btn = qa(p, 'button,[role=button],input[type=button]').filter(function (b) { return b !== el && !b.contains(el) && /search|go|find|magnif/i.test(attr(b, 'aria-label') + ' ' + attr(b, 'title') + ' ' + (b.className || '') + ' ' + txt(b)); })[0] || null;
    }
    if (btn) { try { btn.click(); } catch (e) {} }
  }

  // a search icon that has no name: the buttons in the top-right of the page, right-most first, until a search box shows
  async function tryHeaderIcons(cfg) {
    var c = qa(document, 'button,[role=button]').filter(function (e) {
      if (!visible(e)) return false;
      var r = e.getBoundingClientRect();
      return r.top < 100 && r.width < 90 && r.height < 90 && r.left > window.innerWidth * 0.5 && (e.querySelector('svg,img,i') || txt(e).length < 3);
    }).sort(function (a, b) { return b.getBoundingClientRect().right - a.getBoundingClientRect().right; }).slice(0, 4);
    for (var i = 0; i < c.length; i++) {
      try { c[i].click(); } catch (e) {}
      await sleep(450);
      var el = findSearchBox(cfg);
      if (el && visible(el)) return el;
    }
    return null;
  }
  async function openBox(cfg) {
    var el = findSearchBox(cfg);
    if (!el || !visible(el)) {
      var t = findToggle();
      if (t) { try { t.click(); } catch (e) {} await sleep(450); el = findSearchBox(cfg) || el; }
      if (!el || !visible(el)) el = (await tryHeaderIcons(cfg)) || el;
    }
    return el;
  }
  function setVal(el, text) {
    try { el.focus(); } catch (e) {}
    var proto = el.tagName === 'TEXTAREA' ? HTMLTextAreaElement.prototype : HTMLInputElement.prototype;
    var desc = Object.getOwnPropertyDescriptor(proto, 'value');
    if (desc && desc.set && el.tagName) desc.set.call(el, text); else el.value = text;
    el.dispatchEvent(new Event('input', { bubbles: true }));
    el.dispatchEvent(new Event('change', { bubbles: true }));
  }

  async function fillSearch(text, cfg) {
    var el = await openBox(cfg);
    if (!el) return false;
    setVal(el, text);
    ['keydown', 'keypress', 'keyup'].forEach(function (type) {
      el.dispatchEvent(new KeyboardEvent(type, { key: 'Enter', code: 'Enter', keyCode: 13, which: 13, bubbles: true, cancelable: true }));
    });
    var form = el.form || (el.closest && el.closest('form'));
    if (form) { try { if (form.requestSubmit) form.requestSubmit(); else form.submit(); } catch (e) {} }
    clickSubmit(el);
    return true;
  }

  // Type-ahead: type the words WITHOUT pressing Enter and read what the site's search box offers under it. Nothing is searched.
  function suggestions$(box, text, before) {
    var out = [], seen = {}, low = text.trim().toLowerCase();
    function add(t, p) {
      t = (t || '').replace(/\s+/g, ' ').trim(); var k = t.toLowerCase();
      if (t.length < 2 || t.length > 90 || seen[k] || k === low) return;
      seen[k] = 1; out.push({ t: t, p: p || '' });
    }
    try { if (box.list && box.list.options) [].forEach.call(box.list.options, function (o) { add(o.value || o.text); }); } catch (e) {}
    if (out.length) return out.slice(0, 10);
  // Many sites add more results only as you scroll: keep scrolling until nothing new comes (6 s at most).
  async function loadMore(cfg, first) {
    // songs played by tapping their row are found by position, so those pages are left as they are
    if (first.some(function (i) { return !i.page && !i.audio; })) return first;
    var all = [], seen = {}, idle = 0, end = Date.now() + 6000;
    function add(list) {
      var n = 0;
      list.forEach(function (i) { var k = i.page || i.audio; if (k && !seen[k] && all.length < 60) { seen[k] = 1; all.push(i); n++; } });
      return n;
    }
    add(first);
    while (Date.now() < end && all.length < 40 && idle < 3) {
      var last = pu.els && pu.els[pu.els.length - 1];
      try { if (last && last.scrollIntoView) last.scrollIntoView(); window.scrollTo(0, document.documentElement.scrollHeight); } catch (e) {}
      await sleep(600);
      idle = add(extract(cfg)) ? 0 : idle + 1;
    }
    try { window.scrollTo(0, 0); } catch (e) {}
    return all;
  }

    var br = box.getBoundingClientRect();
    // (1) what became visible under the box after typing
    var fresh = qa(document, 'body *').filter(function (e) {
      if (before.has(e) || e === box || e.contains(box) || !visible(e)) return false;
      var r = e.getBoundingClientRect();
      return r.top >= br.bottom - 24 && r.top <= br.bottom + 520 && r.right > br.left && r.left < br.right + 240 && r.height > 8;
    });
    var set = new Set(), cand = [];
    fresh.forEach(function (e) {
      var t = txt(e).split('\n')[0].trim();
      if (e.children.length < 3 && t.length >= 2 && t.length <= 90 && txt(e).length <= 140) { set.add(e); cand.push(e); }
    });
    cand = cand.filter(function (e) { return !(e.parentElement && set.has(e.parentElement)); });
    cand.sort(function (a, b) { return a.getBoundingClientRect().top - b.getBoundingClientRect().top; });
    cand.forEach(function (e) { add(txt(e).split('\n')[0], (e.closest && e.closest('a[href]') && e.closest('a[href]').getAttribute('href')) || ''); });
    if (out.length) return out.slice(0, 10);
    // (2) a dropdown that was there all along, by its name
    qa(document, '[role=listbox],[class*="suggest" i],[class*="autocomplete" i],[class*="typeahead" i],[class*="predict" i],[id*="suggest" i],[id*="autocomplete" i]').filter(function (c) {
      return visible(c) && !c.contains(box);
    }).slice(0, 3).forEach(function (c) {
      qa(c, '[role=option],li,a,button').filter(visible).forEach(function (it) { if (it.children.length < 4) add(txt(it).split('\n')[0]); });
    });
    return out.slice(0, 10);
  }
  pu.startSuggest = function (text, cfg) {
    var job = { s: 'running', list: [] };
    pu.job = job;
    (async function () {
      try {
        var el = await openBox(cfg);
        if (!el) { job.s = 'fail'; job.err = 'no search box'; return; }
        var before = new Set(qa(document, 'body *').filter(visible));
        setVal(el, text);
        var ch = text.slice(-1) || ' ';
        ['keydown', 'keypress', 'keyup'].forEach(function (type) {
          el.dispatchEvent(new KeyboardEvent(type, { key: ch, bubbles: true, cancelable: true }));
        });
        var last = '', stable = 0, list = [];
        for (var i = 0; i < 12; i++) {
          await sleep(250);
          list = suggestions$(el, text, before);
          var sg = list.map(function (x) { return x.t; }).join('|');
          if (list.length && sg === last) { if (++stable >= 2) break; } else { stable = 0; last = sg; }
        }
        job.list = list; job.s = 'done';
      } catch (e) { job.s = 'fail'; job.err = String(e); }
    })();
    return 'ok';
  };

  async function waitItems(cfg, before, timeout) {
    var end = Date.now() + timeout, last = '', stable = 0, items = [];
    while (Date.now() < end) {
      items = extract(cfg);
      var s = sig(items);
      if (items.length && s !== before) {
        if (s === last) { if (++stable >= 2) return items; } else { stable = 0; last = s; }
      } else { stable = 0; last = s; }
      await sleep(250);
    }
    items = extract(cfg);
    return (items.length && sig(items) !== before) ? items : (before === '' ? items : []);
  }

  pu.startSearch = function (text, cfg, urlBased) {
    var job = { s: 'running' };
    pu.job = job;
    (async function () {
      try {
        if (window.puMusic && typeof window.puMusic.search === 'function') {
          var raw = await window.puMusic.search(text);
          var items = (raw || []).map(function (r) {
            return { title: String(r.title || r.name || ''), artist: String(r.artist || ''), art: httpUrl(r.art || r.image || r.cover),
                     page: httpUrl(r.url || r.page), audio: httpUrl(r.audio || r.stream), id: r.id == null ? '' : String(r.id) };
          }).filter(function (r) { return r.title; });
          job.items = items; job.lists = []; job.url = location.href; job.s = 'done';
          return;
        }
        var before = '';
        if (!urlBased) {
          before = sig(extract(cfg));
          var ok = await fillSearch(text, cfg);
          if (!ok) { job.s = 'fail'; job.err = 'no search box'; return; }
          await sleep(300);
        }
        var first = await waitItems(cfg, before, 9000);
        job.items = first; job.partial = true;            // the app shows these while the rest loads
        job.items = await loadMore(cfg, first);
        job.lists = extractLists(); job.url = location.href;
        job.s = 'done';
      } catch (e) { job.s = 'fail'; job.err = String(e); }
    })();
    return 'ok';
  };

  pu.startExtract = function (cfg) {
    var job = { s: 'running' };
    pu.job = job;
    waitItems(cfg, '', 9000).then(function (first) { job.items = first; job.partial = true; return loadMore(cfg, first); }).then(function (items) { job.items = items; job.lists = extractLists(); job.url = location.href; job.user = pu.user(); job.s = 'done'; })
      .catch(function (e) { job.s = 'fail'; job.err = String(e); });
    return 'ok';
  };

  // A playlist ("mix") opened as a watch page shows the playing video with SUGGESTED videos under it; the playlist itself sits behind a button.
  // Find the playlist's own list (open it with that button when it is closed) and read only that.
  function panelOf$() {
    var c = qa(document, '[class*="playlist" i],[id*="playlist" i],[class*="queue" i],[id*="queue" i],[class*="mix" i],[id*="mix" i],[role=dialog],[class*="drawer" i],[class*="sheet" i]');
    var best = null, bn = 1e9;
    c.forEach(function (el) {
      if (!visible(el)) return;
      var n = qa(el, 'a[href*="watch"],a[href*="v="]').length;
      if (n >= 3 && n < bn) { best = el; bn = n; }
    });
    return best;
  }
  function plToggle$(used) {
    var RE = /(show|open|view|see|toggle|expand)[\s_-]*(the\s*)?(playlist|queue|mix)|(playlist|queue)[\s_-]*(button|btn|toggle|icon|tab|panel)|^\s*(playlist|queue|mix)\s*$/i;
    var best = null, bs = -1;
    qa(document, 'button,[role=button],[role=tab],[tabindex],div,span,i,svg').forEach(function (el) {
      if (used.indexOf(el) >= 0 || !visible(el) || (el.closest && el.closest('a[href]'))) return;
      var own = el.children.length < 3 ? txt(el) : '';
      var lab = attr(el, 'aria-label') + ' ' + attr(el, 'title') + ' ' + (typeof el.className === 'string' ? el.className : '') + ' ' + (el.id || '') + ' | ' + own;
      if (lab.length > 220 || !RE.test(lab.replace(/\s+/g, ' ')) && !RE.test(own)) return;
      var r = el.getBoundingClientRect(), sc = r.right + r.bottom;           // the lower right (the phone layout puts it there) wins
      if (sc > bs) { bs = sc; best = el; }
    });
    return best;
  }
  // A mix or playlist beside a video: only links carrying ITS list id count, never the suggested videos. The panel
  // opens from the "Next: ... / Mix - ..." bar, which shows up once the first video plays (here: without sound).
  async function mixItems(listId) {
    var mine = function () {
      return fromWatchLinks(true).items.filter(function (x) { try { return new URL(x.page).searchParams.get('list') === listId; } catch (e) { return false; } });
    };
    var all = [], seen = {}, idle = 0, opened = 0, video = null;
    var end = Date.now() + 22000;
    while (Date.now() < end && all.length < 100) {
      var n = 0;
      mine().forEach(function (x) { var k = vkey(x.page); if (!seen[k]) { seen[k] = 1; all.push(x); n++; } });
      idle = n ? 0 : idle + 1;
      if (all.length >= 3 && idle >= 5) break;
      if (all.length < 3) {
        video = document.querySelector('video');
        if (video && video.paused) { try { video.muted = true; var p = video.play(); if (p) p.catch(function () {}); } catch (e) {} }
        if (Date.now() - opened > 3500) {
          var bars = qa(document, 'span,div,button,a,[role=button]').filter(function (e) {
            var t = txt(e); return t.length < 300 && /(^|\s)(next:|mix\s*[-\u2013])/i.test(t) && !hiddenByStyle(e);
          });
          var bar = bars.filter(function (e) { return /next:/i.test(txt(e)); }).pop() || bars.pop() || findPlaylistButton();
          if (bar) { tapEl(bar); opened = Date.now(); }
        }
      } else {
        // scroll the panel so the rest of the list loads
        var links = qa(document, 'a[href*="list=' + listId.replace(/[^\w-]/g, '') + '"]');
        if (links.length) { try { links[links.length - 1].scrollIntoView(); } catch (e) {} }
      }
      await sleep(600);
    }
    if (video) { try { video.pause(); } catch (e) {} }
    return all;
  }

  pu.startPlaylist = function (cfg) {
    var job = { s: 'running' };
    pu.job = job;
    window.__puQuiet = true;
    (async function () {
      try {
        await sleep(900);
        var listId = new URL(location.href).searchParams.get('list');
        if (listId) {
          job.items = await mixItems(listId); job.lists = []; job.user = pu.user(); job.s = 'done'; return;
        }
        qa(document, 'audio,video').forEach(function (m) { try { m.muted = true; m.pause(); } catch (e) {} });
        var panel = panelOf$(), used = [];
        if (!panel && /watch|[?&]list=/i.test(location.href)) {
          for (var k = 0; k < 3 && !panel; k++) {
            var t = plToggle$(used); if (!t) break;
            used.push(t); try { t.click(); } catch (e) {}
            for (var w = 0; w < 8 && !panel; w++) { await sleep(300); panel = panelOf$(); }
          }
        }
        if (panel) {
          // only the playlist stays on the page (the search browser's page is thrown away afterwards), so only its songs are read
          try { var keep = panel.cloneNode(true); document.body.textContent = ''; document.body.appendChild(keep); } catch (e) {}
          await sleep(200);
        }
        job.items = await loadMore(cfg, await waitItems(cfg, '', 9000));
        job.lists = []; job.url = location.href; job.panel = !!panel; job.s = 'done';
      } catch (e) { job.s = 'fail'; job.err = String(e); }
      try { window.__puQuiet = false; } catch (e) {}
    })();
    return 'ok';
  };

  pu.diag = function () {
    return JSON.stringify({
      url: location.href, title: document.title, searchBox: !!findSearchBox(), toggle: !!findToggle(),
      links: qa(document, 'a[href]').length, headings: qa(document, 'h1,h2,h3,h4').length, audio: qa(document, 'audio').length,
      found: extract({}).length, text: ((document.body && document.body.innerText) || '').replace(/\s+/g, ' ').slice(0, 140)
    });
  };

  pu.playDiag = function () {
    var seen = [], list = [];
    qa(document, 'audio,video').concat(pu.tracked).forEach(function (m) { if (seen.indexOf(m) < 0) { seen.push(m); } });
    seen.forEach(function (m) {
      var src = m.currentSrc || m.src || '', h = '';
      try { h = new URL(src, location.href).host || src.slice(0, 12); } catch (e) { h = src.slice(0, 12); }
      list.push(m.tagName.toLowerCase() + '(' + (m.paused ? 'paused' : 'playing') + (m.muted ? ',muted' : '') + ',vol' + m.volume + ',ready' + m.readyState + (m.error ? ',err' + m.error.code : '') + ',' + (h || 'no src') + ')');
    });
    var fr = qa(document, 'iframe').map(function (f) { try { return new URL(f.src, location.href).host; } catch (e) { return 'iframe'; } });
    return JSON.stringify({ url: location.href, media: list, iframes: fr, buttons: qa(document, 'button,[role=button]').length, title: document.title });
  };

  // The search history page: each row is the searched words plus a "Remove" control. Answers with the words found
  // (remove: presses the control of ONE of them per call, as the page may reload).
  pu.history = function (terms, remove) {
    var want = {}, out = [];
    terms.forEach(function (t) { want[norm(t)] = t; });
    var isRemove = function (e) { return /^(remove|delete|\u00d7|\u2715)$/i.test(txt(e)) || /remove|delete/i.test(attr(e, 'aria-label')); };
    var controls = function (root) {       // the innermost visible "Remove" things
      var l = qa(root, 'a,button,span,div,[role=button],input[type=submit]').filter(function (e) { return isRemove(e) && visible(e) && !hiddenByStyle(e); });
      return l.filter(function (e) { return !l.some(function (o) { return o !== e && e.contains(o); }); });
    };
    if (!controls(document).length) {      // the list shows only while the search box is in use: open it
      var box = findSearchBox();
      if (box) { tapEl(box); try { box.focus(); } catch (e) {} }
      else { var toggle = findToggle(); if (toggle) tapEl(toggle); }
      return '[]';
    }
    var cells = qa(document, 'a,span,div,p,li,td');
    for (var i = 0; i < cells.length; i++) {
      var k = norm(txt(cells[i]));
      if (!k || !want.hasOwnProperty(k) || out.indexOf(want[k]) >= 0) continue;
      var row = cells[i], btns = [];
      for (var n = 0; n < 4 && row && !btns.length; n++, row = row.parentElement) btns = controls(row);
      if (btns.length !== 1) continue;              // never guess between several rows
      out.push(want[k]);
      if (remove) { tapEl(btns[0]); break; }
    }
    return JSON.stringify(out);
  };

  // lay the page out at desktop width
  pu.wide = function () {
    var m = document.querySelector('meta[name=viewport]');
    if (!m) { m = document.createElement('meta'); m.name = 'viewport'; (document.head || document.documentElement).appendChild(m); }
    if (m.getAttribute('content') !== 'width=1280') m.setAttribute('content', 'width=1280');
  };

  // the playlists listed in the library side bar (which may show covers only)
  pu.library = function () {
    pu.wide();
    var out = [], seen = {};
    function add(title, path, art) {
      title = (title || '').trim();
      var url = new URL(path, location.href).href;
      if (title && !seen[url]) { seen[url] = 1; out.push({ title: title, url: url, art: art || '' }); }
    }
    function pic(e) { var i = e && e.querySelector('img'); return i ? i.src : ''; }
    if (/^\/collection/.test(location.pathname)) add('Liked Songs', '/collection/tracks', '');
    qa(document, '[aria-labelledby*="playlist:"],[id*="playlist:"]').forEach(function (e) {
      var m = /playlist:([A-Za-z0-9_-]+)/.exec(attr(e, 'aria-labelledby') + ' ' + e.id);
      if (!m) return;
      var label = document.querySelector('[id^="listrow-title"][id$="playlist:' + m[1] + '"]');
      var row = e.closest('li,[role=row]') || e;
      add(txt(label) || (label && label.textContent) || attr(e, 'aria-label'), '/playlist/' + m[1], pic(row));
    });
    qa(document, 'a[href*="/playlist/"]').forEach(function (a) {
      var i = a.querySelector('img');
      add(txt(a) || attr(a, 'aria-label') || attr(a, 'title') || (i && i.alt), a.getAttribute('href'), pic(a));
    });
    return JSON.stringify(out);
  };

  pu.jobState = function () { return JSON.stringify(pu.job || { s: 'idle' }); };

  // ------------------------------------------------------------ playing
  function fire(el, types) {
    types.forEach(function (t) {
      try {
        var C = /^pointer/.test(t) && window.PointerEvent ? PointerEvent : (/^touch/.test(t) ? Event : MouseEvent);
        el.dispatchEvent(new C(t, { bubbles: true, cancelable: true, view: window }));
      } catch (e) {}
    });
  }
  function tapEl(el) { fire(el, ['pointerover', 'mouseover', 'pointerdown', 'mousedown', 'pointerup', 'mouseup']); return clickEl(el); }
  function hiddenByStyle(e) {          // display:none / visibility:hidden on the element or above it (a menu that is not open)
    for (var n = e; n && n.nodeType === 1; n = n.parentElement) {
      if (n.hasAttribute && n.hasAttribute('hidden')) return true;
      var cs; try { cs = getComputedStyle(n); } catch (x) { return false; }
      if (cs.display === 'none') return true;
    }
    return false;
  }
  function clickEl(el) {
    if (!el) return false;
    try { if (el.scrollIntoView) el.scrollIntoView({ block: 'center' }); } catch (e) {}
    try { el.click(); return true; } catch (e) { return false; }
  }
  function playish(el) {
    var s = ((el.className && el.className.baseVal !== undefined ? el.className.baseVal : el.className) || '') + ' ' + (el.id || '') + ' ' + attr(el, 'aria-label') + ' ' + attr(el, 'title');
    return !/playlist|pause|replay|stop/i.test(s);
  }
  function clickPlay(root, cfg) {
    var sels = [];
    if (cfg && cfg.play) sels.push(cfg.play);
    sels.push(PLAY_SEL);
    if (!(cfg && cfg.__any === false)) sels.push('[class*="player" i] button,[id*="player" i] button,[class*="audio" i] button,[class*="controls" i] button,[class*="player" i] [role=button],[class*="cover" i],[class*="thumb" i] a,[class*="thumbnail" i]');
    for (var i = 0; i < sels.length; i++) {
      var list = qa(root, sels[i]);
      for (var j = 0; j < list.length; j++) if (playish(list[j])) return clickEl(list[j]);
    }
    return false;
  }

  function isPlaying(m) { return !!m && !m.paused && !m.ended && m.currentTime > 0 && m.readyState >= 2; }

  // What the site's own player says it is playing ('' when it doesn't say).
  function nowTitle() {
    try { var md = navigator.mediaSession && navigator.mediaSession.metadata; if (md && md.title) return md.title; } catch (e) {}
    var e = q1(document, '[data-testid="context-item-info-title"],[data-testid="context-item-link"]');
    return e ? txt(e) : '';
  }
  // true only when something clearly shows that the audio is another song
  function otherSong(m, opt) {
    var core = function (t) { return norm(String(t).split(/ - | \(| \[/)[0]); };
    var now = nowTitle(), want = opt.want || '';
    if (now && core(now) && core(want)) return norm(now).indexOf(core(want)) < 0 && norm(want).indexOf(core(now)) < 0;
    return opt.dur > 40 && isFinite(m.duration) && m.duration > 40 && Math.abs(m.duration - opt.dur) > 8;
  }

  // Type 2: a playlist's big Play button starts its FIRST song, so Play is only pressed on the song's own page.
  // Anywhere else, the song's name (a link) is clicked, which opens that page.
  // the song's /track/ link in a search list
  pu.trackLink = function (want, artist) {
    pu.wide();
    var core = function (t) { return norm(String(t).split(/ - | \(| \[/)[0]); };
    var links = qa(document, 'a[href*="/track/"]');
    var hit = links.filter(function (a) { return norm(a.textContent) === norm(want); })[0] || links.filter(function (a) {
      var row = a.closest('[role=row],li,[data-testid="tracklist-row"]') || a.parentElement.parentElement;
      return core(a.textContent) === core(want) && norm(row.textContent).indexOf(norm(artist)) >= 0;
    })[0];
    return hit ? hit.href : '';
  };

  function pressOwn(cfg, opt) {
    var want = norm(opt.want || '');
    if (!want) { clickPlay(document, cfg); return; }
    var head = q1(document, 'main h1') || q1(document, 'h1');
    var here = head ? norm(head.textContent) : '';
    var base = function (t) { return t.split(/ - | \(| \[/)[0]; };      // a small difference in the title is fine
    if (here ? here === want || base(norm(head.textContent)) === base(want) : /\/(track|song)\//i.test(location.pathname)) {
      var own = q1(document, '[data-testid="action-bar-row"] [data-testid="play-button"],main [data-testid="play-button"]');
      // never press it when it already shows "Pause": that would stop the song
      if (!own) clickPlay(document, cfg); else if (!/pause/i.test(attr(own, 'aria-label'))) tapEl(own);
      if (!pu.pressedAt) pu.pressedAt = Date.now();
      return;
    }
    var link = qa(document, 'a[href*="/track/"],a[href*="/song/"]').filter(function (a) { return norm(a.textContent) === want; })[0];
    if (link) tapEl(link);
  }

  pu.startPlay = function (cfg, opt) {
    pu.pressedAt = 0;
    var job = { s: 'running' };
    pu.job = job;
    opt = opt || {};
    pu.armed = opt.ab !== false;                      // "Block ads" switch of the app
    pu.songEl = null; pu.songSrc = ''; pu.songDur = 0; pu.off = false;
    (async function () {
      try {
        // 1. your own site's hook: puMusic.play(id)
        if (opt.i && window.puMusic && typeof window.puMusic.play === 'function') {
          await window.puMusic.play(opt.i);
        } else if (opt.t) {
          // 2. the song has no page of its own: search again and click it
          if (!opt.u) {
            var okBox = await fillSearch(opt.q || opt.t, cfg);
            if (!okBox) { job.s = 'fail'; job.err = 'no search box'; return; }
            await sleep(300);
          }
          var items = await waitItems(cfg, '', 9000);
          var want = norm(opt.t), idx = -1;
          for (var i = 0; i < items.length; i++) if (norm(items[i].title) === want) { idx = i; break; }
          if (idx < 0) for (var j = 0; j < items.length; j++) if (norm(items[j].title).indexOf(want) >= 0 || want.indexOf(norm(items[j].title)) >= 0) { idx = j; break; }
          if (idx < 0) { job.s = 'fail'; job.err = 'song not found again'; return; }
          var el = pu.els[idx];
          if (el) { if ((cfg.style === 'pages' || cfg.t2)) tapEl(el.__puTitle || q1(el, 'a[href*="/track"],a[href*="/song"]') || el); else if (!clickPlay(el, cfg)) clickEl(el); }
        }
        // 3. wait for a media element, starting it if the page didn't
        var slow = (cfg.style === 'pages' || cfg.t2);          // these players can take half a minute to start
        var t0 = Date.now(), hard = t0 + (slow ? 48000 : 26000), end = t0 + (slow ? 42000 : 14000), clicked = 0, rejects = 0;
        while (Date.now() < end) {
          try { pu.guard(); } catch (e) {}
          // an advert before the song: it is being skipped, give it time instead of calling it "the song"
          if (pu.armed && pu.ad) { end = Math.min(hard, Math.max(end, Date.now() + 6000)); await sleep(200); continue; }
          var press = function () { if ((cfg.style === 'pages' || cfg.t2)) pressOwn(cfg, opt); else clickPlay(document, cfg); };
          var m = media();
          // a slow site: while its player is still loading the audio, keep waiting
          if (m && m.readyState < 3 && !m.error) end = Math.min(hard, Math.max(end, Date.now() + 4000));
          if (m) {
            pu.cur = m;
            // "resolve" mode: the app only wants the address of the audio and plays it itself (so it keeps playing with the screen off)
            // on a song's page nothing counts until ITS Play was pressed: anything already sounding is the previous song
            if ((cfg.style === 'pages' || cfg.t2) && /\/track\//i.test(location.pathname) && (!pu.pressedAt || Date.now() - pu.pressedAt < 1500)) {
              if (!pu.pressedAt) { try { m.pause(); } catch (e) {} pressOwn(cfg, opt); }
              await sleep(300); continue;
            }
            // the site's player may first resume what it played last time: stop that and press this song's Play
            if ((cfg.style === 'pages' || cfg.t2) && otherSong(m, opt)) {
              if (!m.paused) { try { m.pause(); } catch (e) {} }
              if (Date.now() - (pu.retryAt || 0) > 4000) {
                pu.retryAt = Date.now();
                pressOwn(cfg, opt);
              }
              await sleep(300); continue;
            }
            var src = m.currentSrc || m.src || '';
            if (opt.r && /^https:/i.test(src)) {
              try { m.muted = true; m.pause(); } catch (e) {}
              pu.want = false; job.src = src; job.s = 'done';
              return;
            }
            unmute(m);
            if (isPlaying(m)) {
              pu.want = true; pu.cmdAt = Date.now();
              pu.songEl = m; pu.songSrc = m.currentSrc || m.src || ''; pu.songDur = (isFinite(m.duration) && m.duration > 0) ? m.duration : 0;
              job.s = 'done'; return;
            }
            if (m.paused || m.ended) {
              try { var pr = m.play(); if (pr && pr.catch) pr.catch(function () { rejects++; }); } catch (e) { rejects++; }
            }
            if (rejects >= 2 && !opt.g) {
              // the page wants a real touch before it plays: ask the app to tap the player
              var r = m.getBoundingClientRect ? m.getBoundingClientRect() : { width: 0, height: 0, left: 0, top: 0 };
              job.s = 'gesture';
              job.x = r.width > 20 ? r.left + r.width / 2 : window.innerWidth / 2;
              job.y = r.height > 20 ? r.top + r.height / 2 : window.innerHeight / 3;
              return;
            }
          } else {
            var since = Date.now() - t0;
            if (clicked === 0 && since > 1200) { clicked = 1; press(); }
            else if (clicked === 1 && since > 5000) { clicked = 2; press(); }
            else if (clicked === 2 && since > 9000 && (cfg.style === 'pages' || cfg.t2)) { clicked = 3; press(); }
            else if (since > 8000 && opt.a) { job.s = 'fallback'; return; }
          }
          await sleep(300);
        }
        job.s = (opt.a && !media()) ? 'fallback' : 'fail';
        job.err = 'nothing started playing';
      } catch (e) { job.s = 'fail'; job.err = String(e); }
    })();
    return 'ok';
  };

  pu.state = function () {
    try { pu.guard(); } catch (e) {}
    var m = media();
    if (m) pu.cur = m; else m = pu.cur;
    if (!m) return JSON.stringify({ has: false });
    // some pages mute / turn down their player a moment after it starts: keep it audible while the app wants music
    if (pu.want) { try { if (m.muted) m.muted = false; if (m.volume === 0 && !pu.duck) m.volume = 1; } catch (e) {} }
    var d = m.duration;
    return JSON.stringify({
      has: true,
      playing: !m.paused && !m.ended,
      pos: Math.round((m.currentTime || 0) * 1000),
      dur: (isFinite(d) && d > 0) ? Math.round(d * 1000) : 0,
      ended: !!m.ended && !pu.ad && (!pu.songEl || m === pu.songEl),
      buf: !m.paused && m.readyState < 3,
      err: !!m.error,
      ad: !!pu.ad, ads: pu.ads
    });
  };

  pu.cmd = function (name, arg) {
    var m = media() || pu.cur;
    if (name === 'pause') pu.want = false;
    if (name === 'play') { pu.want = true; pu.cmdAt = Date.now(); }
    if (name === 'pause') pu.cmdAt = Date.now();
    try {
      if (name === 'pause') {
        if (window.puMusic && typeof window.puMusic.pause === 'function') window.puMusic.pause();
        qa(document, 'audio,video').concat(pu.tracked).forEach(function (x) { try { x.pause(); } catch (e) {} });
      } else if (!m) return 'nomedia';
      else if (name === 'play') { unmute(m); var p = m.play(); if (p && p.catch) p.catch(function () {}); }
      else if (name === 'seek') m.currentTime = (arg || 0) / 1000;
      else if (name === 'vol') { pu.duck = arg < 1; m.volume = Math.max(0, Math.min(1, arg)); }
    } catch (e) { return String(e); }
    return 'ok';
  };
})();

"""#

    /// Added on iPad only (the shared script above stays the same as on Android): while the app only looks for the audio address, the hidden
    /// page must not be heard (it would grab the shared audio output, and the app's own player then loses it), and the page's media
    /// requests are noted so an address behind a blob: player can still be found.
    private static let ios: String = #"""
;(function () {
  if (window.__puIos) return; window.__puIos = 1;
  var found = window.__puSniff = [];
  function note(u) {
    try {
      u = new URL(String(u), location.href).href;
      if (/^https:/i.test(u) && /\.(m3u8|mp4|m4a|mp3|aac|webm|ogg|opus|flac)(\?|#|$)/i.test(u)) { found.push(u); if (found.length > 40) found.shift(); }
    } catch (e) {}
  }
  try {
    var ox = XMLHttpRequest.prototype.open;
    XMLHttpRequest.prototype.open = function (m, u) { note(u); return ox.apply(this, arguments); };
    var of = window.fetch;
    if (of) window.fetch = function (i) { try { note(typeof i === 'string' ? i : (i && i.url) || ''); } catch (e) {} return of.apply(this, arguments); };
  } catch (e) {}
  try {
    var d = Object.getOwnPropertyDescriptor(HTMLMediaElement.prototype, 'muted');
    if (d && d.set && d.get) Object.defineProperty(HTMLMediaElement.prototype, 'muted', {
      configurable: true, enumerable: d.enumerable,
      get: function () { return d.get.call(this); },
      set: function (v) { d.set.call(this, window.__puQuiet ? true : v); }
    });
    var cur = HTMLMediaElement.prototype.play;
    // While the app only wants the audio address (https), the page is not allowed to play at all: even a muted video makes iOS change the
    // shared audio output, and that is what knocked the app's own player out. A player on a blob: address still has to play to be found.
    var np = function () {
      if (window.__puQuiet) {
        var s = ''; try { s = this.currentSrc || this.src || ''; } catch (e) {}
        try { this.muted = true; } catch (e) {}
        if (/^https:/i.test(s)) return Promise.resolve();
      }
      return cur.apply(this, arguments);
    };
    np.__pu = true; np.__puq = true;
    HTMLMediaElement.prototype.play = np;
    ['loadstart', 'play', 'playing', 'canplay'].forEach(function (t) {
      document.addEventListener(t, function (e) {
        if (window.__puQuiet && e.target && /^(AUDIO|VIDEO)$/.test(e.target.tagName)) {
          try { e.target.muted = true; var u = e.target.currentSrc || e.target.src || ''; if (/^https:/i.test(u) && t !== 'loadstart' && !e.target.paused) e.target.pause(); } catch (x) {}
        }
      }, true);
    });
  } catch (e) {}
  try {
    var pu = window.__pu;
    if (pu && pu.startPlay && !pu.startPlay.__puq) {
      var osp = pu.startPlay;
      pu.startPlay = function (cfg, opt) { window.__puQuiet = !!(opt && opt.r); return osp.apply(this, arguments); };
      pu.startPlay.__puq = true;
    }
    if (pu) pu.release = function () { window.__puQuiet = false; };
  } catch (e) {}

  // ---- picture quality: the site's own gear menu (or window.puMusic.qualities() / setQuality(label) when the site offers them) ----
  var RES = /^\s*(?:\d{3,4}\s*p(?:\s*(?:hd|fhd|uhd|\d{2,3}\s*fps))?|8k|4k|2k|ultra\s*hd|full\s*hd|hd|original|source|highest|best|max(?:imum)?)\s*$/i;
  function rank(t) {
    var m = /(\d{3,4})\s*p/i.exec(t); if (m) return +m[1];
    if (/8k/i.test(t)) return 4320; if (/4k|ultra/i.test(t)) return 2160; if (/2k/i.test(t)) return 1440;
    if (/original|source|highest|best|max/i.test(t)) return 100000; if (/full\s*hd/i.test(t)) return 1080;
    return /^\s*hd\s*$/i.test(t) ? 720 : 0;
  }
  function vis$(el) { try { return el.getClientRects().length > 0; } catch (e) { return true; } }
  function all$(sel) { return [].slice.call(document.querySelectorAll(sel)); }
  function text$(el) { return ((el.innerText || el.textContent || '') + '').trim(); }
  function sleep$(ms) { return new Promise(function (r) { setTimeout(r, ms); }); }
  function options$() {
    var out = [], els = all$('li,button,div,span,a,label,[role=menuitem],[role=option],[role=radio],[role=menuitemradio]');
    for (var i = 0; i < els.length; i++) {
      var t = text$(els[i]);
      if (t.length && t.length < 16 && RES.test(t) && els[i].children.length < 3 && vis$(els[i])) out.push({ el: els[i], label: t.replace(/\s+/g, ' ') });
    }
    var seen = {}, uniq = [];
    out.forEach(function (o) { var k = o.label.toLowerCase(); if (!seen[k]) { seen[k] = 1; uniq.push(o); } });
    uniq.sort(function (a, b) { return rank(b.label) - rank(a.label); });
    return uniq;
  }
  function gear$() {
    var c = all$('[aria-label*="setting" i],[title*="setting" i],[aria-label*="quality" i],[title*="quality" i],[class*="gear" i],[class*="cog" i],[class*="setting" i],[id*="setting" i],[data-testid*="setting" i]');
    for (var i = 0; i < c.length; i++) if (vis$(c[i]) && !/playlist|song|audio/i.test((c[i].className && c[i].className.baseVal !== undefined ? c[i].className.baseVal : c[i].className) || '')) return c[i];
    return c[0] || null;
  }
  // a menu row: the smallest element whose first line matches ("Quality" + its current value sit in one row)
  function row$(re, used) {
    var els = all$('li,button,div,span,a,p,[role=menuitem],[role=button]'), best = null;
    for (var i = 0; i < els.length; i++) {
      var el = els[i]; if (used.indexOf(el) >= 0 || !vis$(el)) continue;
      var t = text$(el); if (!t || t.length > 30) continue;
      if (!re.test(t.split(/\n/)[0].trim())) continue;
      if (!best || t.length < text$(best).length || (t.length === text$(best).length && best.contains(el))) best = el;
    }
    return best;
  }
  function pickVideo$() {
    var cur = window.__pu && window.__pu.cur;
    if (cur && cur.tagName === 'VIDEO') return cur;
    var vs = all$('video').concat((window.__pu && window.__pu.tracked) || []).filter(function (v) { return v && v.tagName === 'VIDEO'; }), best = null, bs = -1;
    vs.forEach(function (v) {
      var r = v.getBoundingClientRect(), sc = (v.videoWidth || 0) * (v.videoHeight || 0) + r.width * r.height / 1000 + (v.paused ? 0 : 1);
      if (sc > bs) { bs = sc; best = v; }
    });
    return best;
  }
  // players show their buttons only after the pointer moves over them
  function reveal$() {
    var v = pickVideo$(); if (!v) return null;
    var r = v.getBoundingClientRect(), x = r.left + r.width * 0.5, y = r.top + r.height * 0.5, chain = [v], p = v.parentElement;
    for (var k = 0; p && k < 4; k++, p = p.parentElement) chain.push(p);
    ['pointerover', 'pointerenter', 'mouseover', 'mouseenter', 'pointermove', 'mousemove'].forEach(function (t) {
      chain.forEach(function (el) {
        try { el.dispatchEvent(new (/^pointer/.test(t) ? PointerEvent : MouseEvent)(t, { bubbles: true, clientX: x, clientY: y, pointerType: 'mouse' })); } catch (e) {}
      });
    });
    try { v.dispatchEvent(new Event('touchstart', { bubbles: true })); } catch (e) {}
    return v;
  }
  // buttons in the top-right of the picture, the right-most first (the settings gear sits there on most players)
  function gears$(v) {
    var out = [], g = gear$(); if (g && vis$(g)) out.push(g);
    if (!v) return out;
    var vr = v.getBoundingClientRect(), c = [];
    all$('button,[role=button],[tabindex],a,svg,img,i,span,div').forEach(function (el) {
      var r = el.getBoundingClientRect();
      if (r.width < 14 || r.width > 110 || r.height < 14 || r.height > 110) return;
      if (r.top < vr.top - 4 || r.bottom > vr.top + vr.height * 0.35 || r.left < vr.left || r.right > vr.right + 4) return;
      var t = (el.closest && el.closest('button,[role=button],a,[tabindex]')) || el;
      var lab = ((t.getAttribute && t.getAttribute('aria-label')) || '') + ' ' + (t.title || '') + ' ' + (typeof t.className === 'string' ? t.className : '');
      if (/\b(full|expand|mute|volume|close|next|prev|play|pause|cast|pip|caption|subtit|autoplay|switch|cc)/i.test(lab)) return;
      if (c.indexOf(t) < 0) c.push(t);
    });
    c.sort(function (a, b) { return b.getBoundingClientRect().right - a.getBoundingClientRect().right; });
    return out.concat(c.filter(function (e) { return out.indexOf(e) < 0; })).slice(0, 5);
  }
  function src$() { var m = (window.__pu && window.__pu.cur) || document.querySelector('video,audio'); return m ? (m.currentSrc || m.src || '') : ''; }
  var pu3 = window.__pu;
  if (pu3) {
    pu3.curSrc = src$;
    pu3.startQuality = function (what, label) {
      var job = { s: 'running', list: [] };
      pu3.qjob = job;
      (async function () {
        // while the video-only look is on, the page's own layout is brought back (invisible) so its buttons are where the page expects them
        var cst = document.getElementById('pu-clean'), savedCss = null;
        if (cst) { savedCss = cst.textContent; cst.textContent = 'html,body{background:#000!important}body *{opacity:0!important}'; }
        try {
          var api = window.puMusic;
          if (api && typeof api.qualities === 'function') {
            var l = await api.qualities();
            job.list = (l || []).map(function (x) { return typeof x === 'string' ? x : (x && (x.label || x.id)) || ''; }).filter(Boolean);
            job.list.sort(function (a, b) { return rank(b) - rank(a); });
            var pickA = what === 'max' ? job.list[0] : (what === 'min' ? job.list[job.list.length - 1] : label);
            if (pickA && typeof api.setQuality === 'function') await api.setQuality(pickA);
            job.s = 'done'; return;
          }
          var v = reveal$(); await sleep$(350);
          var cands = gears$(v), opts = options$(), used = [];
          for (var gi = 0; opts.length < 2 && gi < cands.length; gi++) {
            var g = cands[gi]; used.push(g);
            try { g.click(); } catch (e) {}
            await sleep$(550);
            opts = options$();
            for (var st = 0; opts.length < 2 && st < 3; st++) {
              var rw = row$(st === 0 ? /^(video\s*)?quality\b/i : /^(advanced|more|resolution)$/i, used);
              if (!rw) continue;
              used.push(rw); try { rw.click(); } catch (e) {}
              await sleep$(550);
              opts = options$();
            }
            if (opts.length < 2) { reveal$(); await sleep$(200); }
          }
          job.list = opts.map(function (o) { return o.label; });
          var pick = null;
          if (what === 'max') pick = opts[0];
          else if (what === 'min') pick = opts[opts.length - 1];
          else for (var i = 0; i < opts.length; i++) if (opts[i].label.toLowerCase() === String(label).toLowerCase()) pick = opts[i];
          if (pick) { try { pick.el.click(); } catch (e) {} await sleep$(500); }
          try { document.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true })); } catch (e) {}
          job.s = 'done';
        } catch (e) { job.s = 'fail'; job.err = String(e); }
        finally { var c2 = document.getElementById('pu-clean'); if (c2 && savedCss !== null) c2.textContent = savedCss; }
      })();
      return 'ok';
    };
  }

  // A <video> with a picture is paused by iOS when the app is minimised or the iPad is locked, an <audio> (or a video whose picture is
  // switched off) keeps playing. The hidden page never shows its picture anyway, so switch the picture off.
  function audioOnly(m) {
    try { var vt = m && m.videoTracks; if (vt) for (var i = 0; i < vt.length; i++) if (vt[i].selected) vt[i].selected = false; } catch (e) {}
  }
  function videos$() { return [].slice.call(document.querySelectorAll('video')).concat((window.__pu && window.__pu.tracked) || []); }
  function picture$(on) {
    videos$().forEach(function (m) {
      try {
        var vt = m && m.videoTracks; if (!vt) return;
        for (var i = 0; i < vt.length; i++) vt[i].selected = on ? (i === 0) : false;
      } catch (e) {}
    });
  }
  try {
    var pu2 = window.__pu;
    if (pu2) {
      pu2.audioOnly = function () { picture$(false); };
      pu2.picture = picture$;
      // does the page's player have a picture? (the video button shows only then)
      pu2.picInfo = function () {
        var m = pu2.cur || document.querySelector('video');
        return (m && m.tagName === 'VIDEO' && m.videoWidth > 0) ? 1 : 0;
      };
      // video only: everything else on the page is hidden and the video fills the view (shown in the app's video panel)
      pu2.clean = function (on) {
        var st = document.getElementById('pu-clean');
        all$('[data-pu-a],[data-pu-v]').forEach(function (e) { e.removeAttribute('data-pu-a'); e.removeAttribute('data-pu-v'); });
        if (!on) { if (st) st.remove(); return; }
        var m = pickVideo$(), sel = 'video';
        if (m) {
          m.setAttribute('data-pu-v', '1'); sel = 'video[data-pu-v]';
          // a parent with a transform / filter / clip would trap or cut a fixed-position video: switch those off
          for (var p = m.parentElement; p && p !== document.documentElement; p = p.parentElement) p.setAttribute('data-pu-a', '1');
        }
        if (!st) { st = document.createElement('style'); st.id = 'pu-clean'; (document.head || document.documentElement).appendChild(st); }
        st.textContent = 'html,body{background:#000!important;overflow:hidden!important}body *{visibility:hidden!important}' +
          '[data-pu-a]{transform:none!important;filter:none!important;contain:none!important;perspective:none!important;clip-path:none!important;mask:none!important;' +
          'overflow:visible!important;opacity:1!important;will-change:auto!important;backdrop-filter:none!important}' +
          sel + '{visibility:visible!important;opacity:1!important;display:block!important;position:fixed!important;left:0!important;top:0!important;width:100vw!important;height:100vh!important;' +
          'max-width:none!important;max-height:none!important;object-fit:contain!important;z-index:2147483647!important;background:#000!important;transform:none!important}' +
          'video::-webkit-media-controls,video::-webkit-media-controls-enclosure,video::-webkit-media-controls-panel{display:none!important}';
        try { window.dispatchEvent(new Event('resize')); } catch (e) {}
      };
      // what the picture looks like to the page (shown in the grey line when the video panel opens)
      pu2.vdiag = function () {
        var m = pickVideo$();
        if (!m) return 'no video element (' + document.querySelectorAll('video').length + ' videos, ' + document.querySelectorAll('iframe').length + ' frames)';
        var r = m.getBoundingClientRect(), cs = getComputedStyle(m), t = '', bad = [];
        try { var vt = m.videoTracks; if (vt) { var n = 0; for (var i = 0; i < vt.length; i++) if (vt[i].selected) n++; t = vt.length + ' tracks/' + n + ' on'; } else t = 'no videoTracks'; } catch (e) { t = 'tracks?'; }
        for (var p = m.parentElement; p && p !== document.documentElement; p = p.parentElement) {
          var c = getComputedStyle(p);
          if (c.display === 'none') bad.push('display:none'); if (c.visibility === 'hidden') bad.push('hidden'); if (+c.opacity === 0) bad.push('opacity0');
        }
        return m.videoWidth + 'x' + m.videoHeight + ' ready' + m.readyState + (m.paused ? ' paused' : ' playing') + ', ' + t + ', box ' + Math.round(r.width) + 'x' + Math.round(r.height) +
          '@' + Math.round(r.left) + ',' + Math.round(r.top) + ', vis=' + cs.visibility + ' op=' + cs.opacity + (bad.length ? ', parents: ' + bad.join(',') : '');
      };
    }
  } catch (e) {}
})();
"""#

    private static let type2: String = #"""
;(function () {
  if (window.__puT2) return; window.__puT2 = 1;
  var pu = window.__pu; if (!pu) return;
  function sleep(ms) { return new Promise(function (r) { setTimeout(r, ms); }); }
  function qa(root, sel) { try { return Array.prototype.slice.call(root.querySelectorAll(sel)); } catch (e) { return []; } }
  function txt(el) { return el ? (el.textContent || '').replace(/\s+/g, ' ').trim() : ''; }
  function norm(s) { return String(s || '').toLowerCase().replace(/[^\p{L}\p{N}]+/gu, ''); }
  function attr(el, n) { return el && el.getAttribute ? (el.getAttribute(n) || '') : ''; }
  function abs(u) { try { var a = new URL(u, location.href).href; return /^https?:/i.test(a) ? a : ''; } catch (e) { return ''; } }
  function visible(el) {
    try { var r = el.getBoundingClientRect(), cs = getComputedStyle(el); return r.width > 2 && r.height > 2 && cs.visibility !== 'hidden' && cs.display !== 'none'; } catch (e) { return false; }
  }
  function tap(el) {
    if (!el) return false;
    try { el.scrollIntoView({ block: 'center' }); } catch (e) {}
    ['pointerdown', 'mousedown', 'pointerup', 'mouseup', 'click'].forEach(function (t) {
      try { el.dispatchEvent(new MouseEvent(t, { bubbles: true, cancelable: true, view: window })); } catch (e) {}
    });
    return true;
  }
  function clickable(el) { return (el.closest && el.closest('a,button,[role=button],[role=tab],li')) || el; }

  // ---- reaching the search page: Search button of the bottom row -> search bar -> the real input
  var BOX = 'input[type=search],input[placeholder*="search" i],input[placeholder*="listen" i],input[aria-label*="search" i],input[name=q],[role=searchbox],input[type=text],input:not([type])';
  function realBox() {
    var l = qa(document, BOX).filter(function (e) { return !e.disabled && e.type !== 'hidden' && e.type !== 'checkbox' && e.type !== 'radio' && visible(e); });
    return l[0] || null;
  }
  function navSearch() {
    var c = qa(document, 'a,button,[role=button],[role=tab],li,div,span').filter(function (e) {
      if (!visible(e) || e.tagName === 'INPUT') return false;
      var t = txt(e).toLowerCase(), a = (attr(e, 'aria-label') + ' ' + attr(e, 'title') + ' ' + attr(e, 'data-testid')).toLowerCase();
      return t === 'search' || /^search$/.test(attr(e, 'aria-label').toLowerCase()) || /nav.*search|search.*(tab|nav|button)/.test(a) || /\/search\/?$/.test(attr(e, 'href'));
    });
    if (!c.length) return null;
    var h = window.innerHeight || 800;
    c.sort(function (a, b) {
      function sc(e) { var r = e.getBoundingClientRect(); var s = 0; if (r.top > h * 0.65) s += 4; if (e.closest && e.closest('nav,footer,[role=tablist],[role=navigation]')) s += 2; if (r.width < 220) s += 1; return s; }
      return sc(b) - sc(a);
    });
    return clickable(c[0]);
  }
  function fakeBar() {
    var h = window.innerHeight || 800;
    var c = qa(document, 'button,a,[role=button],[role=search],div,span,p').filter(function (e) {
      if (!visible(e) || e.tagName === 'INPUT') return false;
      var t = txt(e);
      if (t.length < 4 || t.length > 60 || !/what do you want|search for|search/i.test(t + ' ' + attr(e, 'aria-label') + ' ' + attr(e, 'placeholder'))) return false;
      var r = e.getBoundingClientRect();
      return r.top < h * 0.5 && r.width > 120 && r.height < 120;
    });
    if (!c.length) return null;
    c.sort(function (a, b) { return a.getBoundingClientRect().width - b.getBoundingClientRect().width; });      // the smallest one that still says it: the bar itself, not a page-sized wrapper
    return clickable(c[0]);
  }
  async function toSearch() {
    var usedNav = 0, usedBar = 0;
    for (var n = 0; n < 8; n++) {
      var b = realBox(); if (b) return b;
      var nav = navSearch(), bar = fakeBar(), target = null;
      if (nav && !usedNav) { usedNav = 1; target = nav; }
      else if (bar && usedBar < 3) { usedBar++; target = bar; }
      else if (nav && n > 4) target = nav;
      if (target) tap(target);
      await sleep(700);
    }
    return realBox();
  }
  function setVal(el, text) {
    try { el.focus(); } catch (e) {}
    var proto = el.tagName === 'TEXTAREA' ? HTMLTextAreaElement.prototype : HTMLInputElement.prototype;
    var d = Object.getOwnPropertyDescriptor(proto, 'value');
    if (d && d.set && el.tagName) d.set.call(el, text); else el.value = text;
    el.dispatchEvent(new Event('input', { bubbles: true }));
    el.dispatchEvent(new Event('change', { bubbles: true }));
  }
  async function typeQuery(box, text) {
    setVal(box, '');
    await sleep(150);
    setVal(box, text);
    ['keydown', 'keypress', 'keyup'].forEach(function (t) {
      box.dispatchEvent(new KeyboardEvent(t, { key: 'Enter', code: 'Enter', keyCode: 13, which: 13, bubbles: true, cancelable: true }));
    });
    var form = box.form || (box.closest && box.closest('form'));
    if (form) { try { if (form.requestSubmit) form.requestSubmit(); else form.submit(); } catch (e) {} }
    await sleep(500);
  }

  // ---- reading the results: plain rows. A row has the title, then a line "Song • Artist", and a cover.
  var SUB = /^song\s*[•·∙]\s*\S/i;
  function textLeaves(root) {
    var out = [], w = document.createTreeWalker(root, NodeFilter.SHOW_TEXT, null);
    var n;
    while ((n = w.nextNode())) { var t = (n.nodeValue || '').replace(/\s+/g, ' ').trim(); if (t) out.push(t); }
    return out;
  }
  function seconds(t) { var m = /\b(\d{1,2}):(\d{2})\b/.exec(t || ''); return m ? (+m[1]) * 60 + (+m[2]) : 0; }
  function strictRows() {
    var rows = [], subs = 0;
    var subEls = qa(document, 'p,span,div,a,li,small,h4,h5,h6').filter(function (el) {
      if (el.children.length > 6) return false;
      var t = el.textContent || '';
      if (t.length > 140 || !SUB.test(txt(el)) || !visible(el)) return false;
      return !Array.prototype.some.call(el.children, function (c) { return SUB.test(txt(c)); });
    });
    subs = subEls.length;
    subEls.forEach(function (el) {
      var parts = txt(el).split(/[•·∙]/).map(function (s) { return s.trim(); });
      var artist = parts[1] || '';
      var titleEl = null, p = el;
      for (var i = 0; i < 4 && p && !titleEl; i++, p = p.parentElement) {
        var prev = p.previousElementSibling;
        while (prev && !txt(prev)) prev = prev.previousElementSibling;
        if (prev && txt(prev).length < 140 && !SUB.test(txt(prev))) titleEl = prev;
      }
      var title = titleEl ? textLeaves(titleEl)[0] || txt(titleEl) : '';
      if (!title || /^song$/i.test(title)) return;
      var row = el.parentElement, found = null;
      for (var j = 0; j < 6 && row && row !== document.body; j++, row = row.parentElement) {
        if (row.querySelector('img') && row.getBoundingClientRect().height < 220) { found = row; break; }
      }
      row = found || el.parentElement;
      var im = row.querySelector('img');
      rows.push({ title: title, artist: artist, art: im ? abs(im.currentSrc || im.src || attr(im, 'data-src')) : '', dur: seconds(txt(row)), row: row, hit: titleEl || row });
    });
    return { rows: rows, subs: subs };
  }
  function lenientRows() {
    var rows = [], seen = [];
    qa(document, 'img').forEach(function (im) {
      if (!visible(im)) return;
      var r = im.getBoundingClientRect();
      if (r.width < 28 || r.width > 120 || Math.abs(r.width - r.height) > 12) return;
      var br = ''; try { br = getComputedStyle(im).borderRadius || ''; } catch (e) {}
      if (/50%|9999|999px/.test(br)) return;
      var row = im.parentElement, ok = false;
      for (var i = 0; i < 5 && row && row !== document.body; i++, row = row.parentElement) {
        var rr = row.getBoundingClientRect();
        if (rr.width > 220 && rr.height < 150 && rr.height >= r.height - 2) { ok = true; break; }
      }
      if (!ok || seen.indexOf(row) >= 0) return;
      seen.push(row);
      var l = textLeaves(row).filter(function (t) { return !/^\d{1,2}:\d{2}$/.test(t) && !/^explicit$/i.test(t) && !/^[•·∙]$/.test(t) && t.length < 120; });
      if (l.length < 2 || /^(artist|playlist|album|profile|podcast|episode|show)\b/i.test(l[1])) return;
      var ti = null;
      qa(row, '*').some(function (e) { if (e.children.length === 0 && txt(e) === l[0]) { ti = e; return true; } return false; });
      rows.push({ title: l[0], artist: l[1].replace(/^song\s*[•·∙]\s*/i, ''), art: abs(im.currentSrc || im.src || attr(im, 'data-src')), dur: seconds(txt(row)), row: row, hit: ti || row });
    });
    return rows;
  }
  function toItems(rows) {
    return rows.map(function (r) { return { title: r.title, artist: r.artist, art: r.art, page: '', audio: '', id: '', dur: r.dur }; });
  }
  function merge(a, b) {
    var seen = {}, out = [];
    a.concat(b).forEach(function (r) { var k = norm(r.title) + '|' + norm(r.artist); if (!seen[k]) { seen[k] = 1; out.push(r); } });
    return out.slice(0, 30);
  }
  function songsChip() {
    var c = qa(document, 'button,a,[role=tab],[role=button],div,span').filter(function (e) { return txt(e) === 'Songs' && visible(e); });
    return c.length ? clickable(c[0]) : null;
  }
  async function waitRows(wantSongs) {
    var end = Date.now() + 10000, last = '', stable = 0, rows = [];
    while (Date.now() < end) {
      rows = strictRows().rows;
      var s = rows.map(function (r) { return r.title + '|' + r.artist; }).join('~');
      if (rows.length) { if (s === last) { if (++stable >= 3) break; } else { stable = 0; last = s; } } else { stable = 0; last = s; }
      await sleep(300);
    }
    if (rows.length < (wantSongs || 6)) {
      var chip = songsChip();
      if (chip) {
        tap(chip);
        await sleep(1300);
        var more = strictRows().rows.concat(lenientRows());
        rows = merge(rows, more);
      } else if (!rows.length) {
        rows = lenientRows();
      }
    }
    pu.t2rows = rows;
    return rows;
  }

  pu.startSearch = (function (orig) {
    return function (text, cfg, urlBased) {
      if (!(cfg && cfg.t2)) return orig.apply(this, arguments);
      pu.t2 = true;
      var job = { s: 'running' }; pu.job = job;
      (async function () {
        try {
          var box = await toSearch();
          if (!box) { job.s = 'fail'; job.err = 'no search box (the Search button and the search bar were not found)'; return; }
          await typeQuery(box, text);
          var rows = await waitRows(6);
          job.items = toItems(rows); job.lists = []; job.url = location.href; job.s = 'done';
        } catch (e) { job.s = 'fail'; job.err = String(e); }
      })();
      return 'ok';
    };
  })(pu.startSearch);

  pu.startExtract = (function (orig) {
    return function (cfg) {
      if (!(cfg && cfg.t2)) return orig.apply(this, arguments);
      pu.t2 = true;
      var job = { s: 'running' }; pu.job = job;
      waitRows(6).then(function (rows) { job.items = toItems(rows); job.lists = []; job.url = location.href; job.s = 'done'; })
        .catch(function (e) { job.s = 'fail'; job.err = String(e); });
      return 'ok';
    };
  })(pu.startExtract);

  // ---- playing: search again, open the row, press Play on the song page, then the normal player watching takes over
  var BAD = /playlist|pause|queue|next|previous|shuffle|repeat|download|library|follow/i;
  function findPlay() {
    var h = window.innerHeight || 800;
    var c = qa(document, 'button,[role=button],a,div[tabindex]').filter(function (e) {
      if (!visible(e)) return false;
      var a = attr(e, 'aria-label') + ' ' + attr(e, 'title') + ' ' + attr(e, 'data-testid'), t = txt(e);
      if (BAD.test(a) || BAD.test(t)) return false;
      if (!(/^play(\b| (song|track|now))?$/i.test(t) || /^play(\b| (song|track|now))?$/i.test(attr(e, 'aria-label')) || /^play(\b| (song|track|now))?$/i.test(attr(e, 'title')) || /play-?button/i.test(attr(e, 'data-testid')))) return false;
      var r = e.getBoundingClientRect();
      if (r.top > h * 0.86) return false;                                    // the little player bar at the bottom plays the OLD song
      if (e.closest && e.closest('footer,[class*="now-playing" i],[class*="nowplaying" i],[class*="player-bar" i],[class*="miniplayer" i],[class*="mini-player" i]')) return false;
      return true;
    });
    if (!c.length) return null;
    c.sort(function (a, b) { var ra = a.getBoundingClientRect(), rb = b.getBoundingClientRect(); return rb.width * rb.height - ra.width * ra.height; });
    return c[0];
  }
  function mediaPlaying() { return qa(document, 'audio,video').some(function (m) { return !m.paused && !m.ended && m.currentTime > 0; }); }
  function pickRow(rows, want) {
    for (var i = 0; i < rows.length; i++) if (norm(rows[i].title) === want) return rows[i];
    for (var j = 0; j < rows.length; j++) { var n = norm(rows[j].title); if (n && (n.indexOf(want) >= 0 || want.indexOf(n) >= 0)) return rows[j]; }
    return null;
  }

  pu.startPlay = (function (orig) {
    return function (cfg, opt) {
      if (!(cfg && cfg.t2) || !opt || !opt.t) return orig.apply(this, arguments);
      pu.t2 = true;
      var job = { s: 'running' }; pu.job = job;
      (async function () {
        try {
          window.__puQuiet = !!opt.r;
          var want = norm(opt.t), stage = '';
          try { stage = sessionStorage.getItem('__puT2') || ''; } catch (e) {}
          var onSong = (stage === 'clicked:' + want) && !!findPlay();         // the page was reloaded by the tap: go on from the song page
          if (!onSong) {
            var box = await toSearch();
            if (!box) { job.s = 'fail'; job.err = 'no search box'; return; }
            await typeQuery(box, opt.q || opt.t);
            var rows = await waitRows(1);
            var pick = pickRow(rows, want);
            if (!pick) { job.s = 'fail'; job.err = 'song not found again'; return; }
            try { sessionStorage.setItem('__puT2', 'clicked:' + want); } catch (e) {}
            var href0 = location.href, rowEl = pick.row;
            tap(pick.hit);
            var t0 = Date.now();
            while (Date.now() - t0 < 3000) {                                  // wait until the page has changed to the song page
              await sleep(200);
              if (location.href !== href0 || !document.contains(rowEl) || !visible(rowEl)) break;
            }
            await sleep(400);
          }
          var btn = null, t1 = Date.now();
          while (Date.now() - t1 < 8000) { btn = findPlay(); if (btn || mediaPlaying()) break; await sleep(250); }
          if (btn && !mediaPlaying()) tap(btn);
          try { sessionStorage.removeItem('__puT2'); } catch (e) {}
          var t2 = Date.now();
          while (Date.now() - t2 < 6000) { var m = document.querySelector('audio,video'); if (m && (m.currentSrc || m.src)) break; await sleep(250); }
          var o2 = {}; for (var k in opt) o2[k] = opt[k]; o2.t = ''; o2.i = '';
          orig.call(pu, cfg, o2);                                           // the normal waiting loop; it sets pu.job itself
        } catch (e) { job.s = 'fail'; job.err = String(e); }
      })();
      return 'ok';
    };
  })(pu.startPlay);

  pu.diag = (function (orig) {
    return function () {
      var j = {}; try { j = JSON.parse(orig.apply(this, arguments)); } catch (e) {}
      if (pu.t2) {
        try {
          var r = strictRows();
          j.searchBox = !!realBox(); j.found = r.rows.length; j.songLines = r.subs;
          j.firstLinks = qa(document, 'a[href]').slice(0, 4).map(function (a) { return attr(a, 'href'); }).join(' ');
        } catch (e) {}
      }
      return JSON.stringify(j);
    };
  })(pu.diag);
})();
"""#

    static let source: String = base + "\n" + ios + "\n" + type2
}
