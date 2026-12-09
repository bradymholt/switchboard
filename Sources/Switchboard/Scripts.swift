enum Scripts {
    /// Injected into every frame at document start. Replaces the Notification API (which WKWebView
    /// doesn't provide) and the Badging API so pages report to the native side.
    static let bridge = """
    (() => {
      if (window.__switchboardInstalled) return;
      window.__switchboardInstalled = true;
      const post = (msg) => window.dispatchEvent(new CustomEvent('__switchboard', { detail: JSON.stringify(msg) }));
      const newId = () => Math.random().toString(36).slice(2) + Date.now().toString(36);
      const live = new Map();

      class SwitchboardNotification extends EventTarget {
        constructor(title, options = {}) {
          super();
          this.title = String(title);
          this.body = options.body ? String(options.body) : '';
          this.tag = options.tag ? String(options.tag) : '';
          this.icon = options.icon || '';
          this.data = options.data ?? null;
          this.silent = !!options.silent;
          this.onclick = this.onshow = this.onclose = this.onerror = null;
          this._id = newId();
          live.set(this._id, this);
          if (live.size > 100) live.delete(live.keys().next().value);
          post({ type: 'notification', id: this._id, title: this.title, body: this.body, silent: this.silent });
          setTimeout(() => this._fire('show'), 0);
        }
        _fire(name) {
          const event = new Event(name);
          this.dispatchEvent(event);
          const handler = this['on' + name];
          if (typeof handler === 'function') handler.call(this, event);
        }
        close() { if (live.delete(this._id)) this._fire('close'); }
        static get permission() { return 'granted'; }
        static requestPermission(callback) {
          if (typeof callback === 'function') callback('granted');
          return Promise.resolve('granted');
        }
      }
      SwitchboardNotification.maxActions = 0;
      Object.defineProperty(window, 'Notification', { value: SwitchboardNotification, writable: true, configurable: true });
      window.__switchboardNotificationClicked = (id) => { const n = live.get(id); if (n) n._fire('click'); };

      if (window.ServiceWorkerRegistration) {
        ServiceWorkerRegistration.prototype.showNotification = function (title, options = {}) {
          post({ type: 'notification', id: newId(), title: String(title), body: options.body ? String(options.body) : '', silent: !!options.silent });
          return Promise.resolve();
        };
        ServiceWorkerRegistration.prototype.getNotifications = () => Promise.resolve([]);
      }

      if (navigator.permissions && navigator.permissions.query) {
        const query = navigator.permissions.query.bind(navigator.permissions);
        navigator.permissions.query = (desc) => desc && desc.name === 'notifications'
          ? Promise.resolve({ state: 'granted', status: 'granted', onchange: null, addEventListener() {}, removeEventListener() {} })
          : query(desc);
      }

      const open = window.open;
      // Slack calls open('', 'main') to focus its main window, which an embedded view doesn't have.
      window.open = function (url, target, features) {
        if (!url && target && target !== '_blank' && !features) { window.focus(); return window; }
        return open.apply(this, arguments);
      };

      if (navigator.mediaDevices && navigator.mediaDevices.enumerateDevices) {
        const enumerate = navigator.mediaDevices.enumerateDevices.bind(navigator.mediaDevices);
        let primed = false;
        // WebKit hides device IDs until capture is granted; Slack huddles give up instead of asking.
        navigator.mediaDevices.enumerateDevices = async () => {
          const devices = await enumerate();
          if (primed || !devices.some((d) => !d.deviceId) || !(navigator.userActivation && navigator.userActivation.isActive)) return devices;
          primed = true;
          try {
            const stream = await navigator.mediaDevices.getUserMedia({ audio: true });
            stream.getTracks().forEach((t) => t.stop());
          } catch (_) {
            return devices;
          }
          return enumerate();
        };
      }

      navigator.setAppBadge = (count) => { post({ type: 'badge', count: count === undefined ? -1 : Number(count) }); return Promise.resolve(); };
      navigator.clearAppBadge = () => { post({ type: 'badge', count: 0 }); return Promise.resolve(); };
    })();
    """

    /// Slack huddles don't work in WebKit, so huddle buttons open the conversation in the Slack app instead.
    static let slackHuddles = """
    (() => {
      if (!/(^|\\.)slack\\.com$/.test(location.hostname)) return;
      const idPattern = /\\b([CDG][A-Z0-9]{8,})\\b/;
      const label = (el) => [el.getAttribute('data-qa'), el.getAttribute('aria-label'), el.tagName === 'A' ? '' : el.textContent].join(' ').toLowerCase();
      const isHuddle = (el) => !!el && /huddle/.test([el.getAttribute('data-qa'), el.getAttribute('aria-label')].join(' ').toLowerCase());

      const huddleControl = (target) => {
        const el = target.closest && target.closest('button, [role="button"], [role="menuitem"], a');
        if (!el) return null;
        if (/huddle/.test(label(el))) return { el, invite: false };
        if (!/\\b(join|accept|answer)\\b/.test(label(el))) return null;
        for (let a = el.parentElement, i = 0; a && i < 10; a = a.parentElement, i++) if (isHuddle(a)) return { el, invite: true };
        return null;
      };

      const conversationNear = (el) => {
        for (let a = el, i = 0; a && i < 12; a = a.parentElement, i++) {
          for (const attr of a.attributes || []) {
            if (attr.name.startsWith('data-') || attr.name === 'href') {
              const m = attr.value.match(idPattern);
              if (m) return m[1];
            }
          }
        }
        return null;
      };

      // The Slack app ignores DM IDs in channel links, so DMs open by the other person's user ID,
      // read from their avatar URL (…/TEAM-USER-hash-size) in the conversation header.
      const dmUser = (from) => {
        const start = from || [...document.querySelectorAll('button, [role="button"]')].find((b) => /huddle/.test(label(b)));
        for (let a = start, i = 0; a && i < 10; a = a.parentElement, i++) {
          for (const img of a.querySelectorAll('img[src*="slack-edge.com"]')) {
            const m = img.src.match(/\\/T[A-Z0-9]+-(U[A-Z0-9]+)-/);
            if (m) return m[1];
          }
        }
        return null;
      };

      const openInApp = (control) => {
        const path = location.pathname.split('/');
        const team = path[2];
        const id = (control && control.invite && conversationNear(control.el)) || path[3];
        const user = id && id.startsWith('D') && dmUser(control && control.el);
        const url = !team ? 'slack://open'
          : user ? `slack://user?team=${team}&id=${user}`
          : id && idPattern.test(id) ? `slack://channel?team=${team}&id=${id}`
          : `slack://open?team=${team}`;
        console.info('[switchboard] huddle → Slack app', url);
        location.assign(url);
      };

      window.addEventListener('click', (e) => {
        const control = huddleControl(e.target);
        if (!control) return;
        e.preventDefault();
        e.stopImmediatePropagation();
        openInApp(control);
      }, true);

      window.addEventListener('keydown', (e) => {
        if (e.metaKey && e.shiftKey && !e.altKey && !e.ctrlKey && e.key.toLowerCase() === 'h') {
          e.preventDefault();
          e.stopImmediatePropagation();
          openInApp(null);
        }
      }, true);
    })();
    """

    /// Runs in the isolated world that owns the message handler. Slack switches to a different
    /// search UI, one that ignores arrow keys, when the page itself can see `window.webkit`.
    static let relay = """
    window.addEventListener('__switchboard', (e) => {
      try { window.webkit.messageHandlers.switchboard.postMessage(JSON.parse(e.detail)); } catch (_) {}
    });
    """

    /// Async function body: returns candidate icon URLs, best first.
    static let iconCandidates = """
    const found = [];
    const add = (href, score) => { try { found.push({ href: new URL(href, document.baseURI).href, score }); } catch (_) {} };
    const sizeOf = (s) => Math.max(0, ...String(s || '').split(/\\s+/).map((p) => p === 'any' ? 256 : parseInt(p, 10) || 0));
    const manifest = document.querySelector('link[rel="manifest"]');
    if (manifest) {
      try {
        const json = await (await fetch(manifest.href, { credentials: 'include' })).json();
        for (const icon of json.icons || []) {
          const purpose = String(icon.purpose || 'any');
          if (/monochrome/.test(purpose)) continue;
          const penalty = /any/.test(purpose) ? 0 : 1000;
          add(new URL(icon.src, manifest.href).href, sizeOf(icon.sizes) - penalty);
        }
      } catch (_) {}
    }
    for (const link of document.querySelectorAll('link[rel~="icon"], link[rel~="apple-touch-icon"], link[rel~="apple-touch-icon-precomposed"]')) {
      const touch = /apple-touch-icon/.test(link.rel);
      add(link.href, sizeOf(link.getAttribute('sizes')) || (touch ? 180 : 16));
    }
    add('/apple-touch-icon.png', -2000);
    add('/favicon.ico', -2001);
    found.sort((a, b) => b.score - a.score);
    return [...new Set(found.map((f) => f.href))];
    """
}
