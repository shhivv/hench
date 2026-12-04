/// The script Hench's browser runs in each page, in its own JavaScript world (`HenchBrowser.world`): the page's scripts
/// can't see it, call it or change what it reads. It reads the page as compact text, gives each control a ref
/// ("e12"), and acts on refs. Password fields, one-time codes, card numbers and fields filled by a sign-in are
/// never read: they show as "(filled)" or "(empty)".
enum PageScript {
    /// Installs `globalThis.__hench` once per page, then runs `body`, which may use it.
    static func call(_ body: String) -> String {
        "if (!globalThis.__hench) {\n\(library)\n}\n\(body)"
    }

    static let library = #"""
    globalThis.__hench = (() => {
      const refs = new Map();
      const ids = new WeakMap();
      const secrets = new WeakSet();
      let next = 1;

      const refOf = (el) => {
        let ref = ids.get(el);
        if (!ref) { ref = 'e' + next++; ids.set(el, ref); refs.set(ref, new WeakRef(el)); }
        return ref;
      };
      const byRef = (ref) => {
        const el = refs.get(String(ref))?.deref();
        return el && el.isConnected ? el : null;
      };
      const clean = (text, limit) => {
        const t = String(text ?? '').replace(/\s+/g, ' ').trim();
        return limit && t.length > limit ? t.slice(0, limit - 1) + '…' : t;
      };
      const quote = (text) => '"' + text.replace(/"/g, '”') + '"';

      const SKIP = new Set(['SCRIPT', 'STYLE', 'NOSCRIPT', 'TEMPLATE', 'HEAD', 'META', 'LINK', 'svg', 'SVG', 'CANVAS']);
      const INTERACTIVE = new Set(['link', 'button', 'textbox', 'searchbox', 'password', 'combobox', 'listbox', 'checkbox', 'radio',
        'switch', 'tab', 'menuitem', 'menuitemcheckbox', 'menuitemradio', 'option', 'slider', 'spinbutton', 'file', 'treeitem']);

      const visible = (el) => {
        const style = getComputedStyle(el);
        if (style.display === 'contents') return true;
        if (style.display === 'none' || style.visibility === 'hidden' || style.visibility === 'collapse') return false;
        if (el.getAttribute('aria-hidden') === 'true') return false;
        const rects = el.getClientRects();
        if (rects.length === 0) return false;
        for (const rect of rects) if (rect.width > 0 || rect.height > 0) return true;
        return style.overflow === 'visible' && el.children.length > 0;
      };

      const inputType = (el) => (el.getAttribute('type') || 'text').toLowerCase();

      const roleOf = (el) => {
        const explicit = (el.getAttribute('role') || '').trim().split(/\s+/)[0];
        if (explicit && explicit !== 'presentation' && explicit !== 'none' && explicit !== 'generic') return explicit;
        switch (el.tagName) {
          case 'A': return el.hasAttribute('href') ? 'link' : null;
          case 'BUTTON': case 'SUMMARY': return 'button';
          case 'SELECT': return el.multiple ? 'listbox' : 'combobox';
          case 'TEXTAREA': return 'textbox';
          case 'H1': case 'H2': case 'H3': case 'H4': case 'H5': case 'H6': return 'heading';
          case 'IMG': return 'img';
          case 'IFRAME': return 'frame';
          case 'INPUT': {
            const type = inputType(el);
            if (type === 'hidden') return null;
            if (['button', 'submit', 'reset', 'image'].includes(type)) return 'button';
            if (type === 'checkbox' || type === 'radio' || type === 'file') return type;
            if (type === 'password') return 'password';
            if (type === 'search') return 'searchbox';
            if (type === 'range') return 'slider';
            if (type === 'number') return 'spinbutton';
            return 'textbox';
          }
        }
        if (el.isContentEditable && el.hasAttribute('contenteditable')) return 'textbox';
        return null;
      };

      const isSecret = (el) => {
        if (secrets.has(el)) return true;
        if (el.tagName !== 'INPUT') return false;
        if (inputType(el) === 'password') return true;
        const autocomplete = (el.getAttribute('autocomplete') || '').toLowerCase();
        return /(^|\s)(current-password|new-password|one-time-code|cc-number|cc-csc|cc-exp)(\s|$)/.test(autocomplete);
      };

      // A label's own words, without the text of the controls inside it (a list's options).
      const labelText = (label) => {
        const copy = label.cloneNode(true);
        copy.querySelectorAll('select, input, textarea, button, datalist').forEach((node) => node.remove());
        return copy.textContent;
      };

      const nameOf = (el) => {
        const labelledBy = el.getAttribute('aria-labelledby');
        if (labelledBy) {
          const text = clean(labelledBy.split(/\s+/).map((id) => document.getElementById(id)).filter(Boolean)
            .map((label) => label.innerText || label.textContent).join(' '), 120);
          if (text) return text;
        }
        const aria = clean(el.getAttribute('aria-label'), 120);
        if (aria) return aria;
        if (el.labels && el.labels.length) {
          const text = clean(Array.from(el.labels).map(labelText).join(' '), 120);
          if (text) return text;
        }
        if (el.tagName === 'INPUT') {
          const type = inputType(el);
          if (['button', 'submit', 'reset'].includes(type)) return clean(el.value || (type === 'submit' ? 'Submit' : type), 120);
          if (type === 'image') return clean(el.alt || 'Submit', 120);
        }
        if (el.tagName === 'IMG') return clean(el.alt, 120);
        if (['INPUT', 'TEXTAREA', 'SELECT'].includes(el.tagName)) {
          const autocomplete = (el.getAttribute('autocomplete') || '').toLowerCase();
          const hint = ['on', 'off', ''].includes(autocomplete) ? '' : autocomplete;
          return clean(el.getAttribute('placeholder') || el.getAttribute('title') || el.getAttribute('name') || hint, 120);
        }
        const text = clean(el.innerText || el.textContent, 120);
        if (text) return text;
        const image = el.querySelector && el.querySelector('img[alt]');
        return clean(image ? image.alt : el.getAttribute('title'), 120);
      };

      const submits = (el) => {
        if (!el.form) return false;
        if (el.tagName === 'BUTTON') return (el.getAttribute('type') || 'submit').toLowerCase() === 'submit';
        return el.tagName === 'INPUT' && ['submit', 'image'].includes(inputType(el));
      };

      const formText = (form) => {
        if (!form) return '';
        const parts = [form.getAttribute('aria-label'), form.getAttribute('name'), form.id, form.getAttribute('action')];
        const legend = form.querySelector('legend, h1, h2, h3');
        if (legend) parts.push(legend.innerText);
        return clean(parts.filter(Boolean).join(' '), 200);
      };

      const describe = (el, role) => {
        const ref = refOf(el);
        const name = nameOf(el);
        let line = '[' + ref + '] ' + role + (name ? ' ' + quote(name) : '');
        const tag = el.tagName;
        if (role === 'password' || isSecret(el)) {
          line += el.value ? ' (filled)' : ' (empty)';
        } else if (tag === 'SELECT') {
          const options = Array.from(el.options);
          const chosen = options.filter((option) => option.selected).map((option) => clean(option.label || option.text, 60));
          if (chosen.length) line += ' = ' + quote(chosen.join(', '));
          line += ' options: ' + options.slice(0, 25).map((option) => clean(option.label || option.text, 40)).join(' | ');
          if (options.length > 25) line += ' | …' + (options.length - 25) + ' more';
        } else if (role === 'checkbox' || role === 'radio' || role === 'switch') {
          const checked = 'checked' in el ? el.checked : el.getAttribute('aria-checked') === 'true';
          line += checked ? ' (checked)' : ' (not checked)';
        } else if (tag === 'INPUT' || tag === 'TEXTAREA') {
          if (el.value) line += ' = ' + quote(clean(el.value, 200));
        } else if (role === 'textbox' && el.isContentEditable) {
          const text = clean(el.innerText, 200);
          if (text) line += ' = ' + quote(text);
        } else if (role === 'link') {
          const href = el.getAttribute('href') || '';
          if (href && !href.startsWith('javascript:') && href !== '#') line += ' → ' + clean(href, 80);
        }
        if (submits(el)) line += ' (submits the form)';
        if (el.disabled || el.getAttribute('aria-disabled') === 'true') line += ' (disabled)';
        if (el.getAttribute('aria-expanded') === 'true') line += ' (expanded)';
        if (el.getAttribute('aria-selected') === 'true' || el.getAttribute('aria-current')) line += ' (current)';
        if (el.required) line += ' (required)';
        return line;
      };

      const isBlock = (el) => {
        const display = getComputedStyle(el).display;
        return !display.startsWith('inline') && display !== 'contents';
      };

      const read = (from, limit) => {
        const lines = [];
        const described = new Set();
        let buffer = '';
        let size = 0;
        // Very long pages stop being read well past what's asked for.
        const full = () => lines.length > from + 3000 || size > 600000;
        const flush = () => {
          const text = clean(buffer, 400);
          buffer = '';
          if (text) { lines.push(text); size += text.length; }
        };
        const push = (line) => { flush(); lines.push(line); size += line.length; };
        const control = (el, role) => {
          if (described.has(el)) return;
          described.add(el);
          push(describe(el, role));
        };
        const walk = (node) => {
          for (let child = node.firstChild; child && !full(); child = child.nextSibling) {
            if (child.nodeType === Node.TEXT_NODE) { buffer += child.data; continue; }
            if (child.nodeType !== Node.ELEMENT_NODE) continue;
            const el = child;
            if (SKIP.has(el.tagName) || !visible(el)) continue;
            // A label stands for its control (named by the label's words), even one hidden behind a styled label.
            if (el.tagName === 'LABEL' && el.control && roleOf(el.control)) { control(el.control, roleOf(el.control)); continue; }
            const role = roleOf(el);
            if (role && INTERACTIVE.has(role)) { control(el, role); continue; }
            if (role === 'frame') { push('frame' + (el.title ? ' ' + quote(clean(el.title, 60)) : '') + ' (not read)'); continue; }
            if (role === 'img') { const alt = clean(el.alt, 80); if (alt) buffer += ' [image: ' + alt + ']'; continue; }
            if (role === 'heading' && !el.querySelector('a[href], button, input, select, textarea, [role]')) {
              const text = clean(el.innerText, 200);
              if (text) push('# ' + text);
              continue;
            }
            const block = isBlock(el);
            if (block) flush();
            if (el.shadowRoot) walk(el.shadowRoot);
            walk(el);
            if (block) flush();
          }
        };
        if (document.body) walk(document.body);
        flush();
        const shown = [];
        let used = 0;
        let index = from;
        for (; index < lines.length; index++) {
          if (used + lines[index].length > limit && shown.length) break;
          shown.push(lines[index]);
          used += lines[index].length + 1;
        }
        const height = Math.max(document.documentElement.scrollHeight, document.body ? document.body.scrollHeight : 0);
        return {
          text: shown.join('\n'),
          next: index < lines.length || full() ? index : null,
          title: document.title,
          url: location.href,
          scroll: { y: Math.round(scrollY), viewport: innerHeight, height },
          sign_in: signInHost(),
        };
      };

      // MARK: Sign-in forms

      const fillable = (el) => el && el.tagName === 'INPUT' && !el.disabled && visible(el);
      const signInFields = () => {
        const password = Array.from(document.querySelectorAll('input[type=password]')).find(fillable) || null;
        const inputs = Array.from(document.querySelectorAll('input')).filter(fillable);
        const byAutocomplete = (pattern) => inputs.find((el) => pattern.test((el.getAttribute('autocomplete') || '').toLowerCase()));
        let username = byAutocomplete(/(^|\s)(username|email)(\s|$)/) || null;
        if (!username && password) {
          const before = inputs.slice(0, inputs.indexOf(password)).filter((el) => ['text', 'email', 'tel'].includes(inputType(el)));
          username = before[before.length - 1] || null;
        }
        if (!username && !password) {
          username = inputs.find((el) => inputType(el) === 'email' || /user|email|login/i.test(el.name + ' ' + el.id)) || null;
          if (username && !username.form) username = null;
        }
        const code = byAutocomplete(/(^|\s)one-time-code(\s|$)/)
          || inputs.find((el) => el !== username && el !== password && el.inputMode === 'numeric' && el.maxLength > 0 && el.maxLength <= 8)
          || inputs.find((el) => el !== username && el !== password && /(^|[^a-z])(code|otp|totp|mfa|2fa)([^a-z]|$)/i.test(el.name + ' ' + el.id + ' ' + (el.getAttribute('autocomplete') || '')))
          || null;
        if (!password && !code && !(username && (username.form?.querySelector('input[type=password]') || /sign|log/i.test(formText(username.form))))) return null;
        return { host: location.hostname, username: username && refOf(username), password: password && refOf(password), code: code && refOf(code) };
      };
      const signInHost = () => {
        const password = Array.from(document.querySelectorAll('input[type=password]')).find(fillable);
        return password ? location.hostname : null;
      };

      const setValue = (el, value) => {
        el.focus();
        const proto = el.tagName === 'TEXTAREA' ? HTMLTextAreaElement.prototype : HTMLInputElement.prototype;
        const setter = Object.getOwnPropertyDescriptor(proto, 'value').set;
        setter.call(el, value);
        el.dispatchEvent(new InputEvent('input', { bubbles: true, composed: true, inputType: 'insertText', data: value }));
        el.dispatchEvent(new Event('change', { bubbles: true }));
      };

      const key = (el, type, name) => el.dispatchEvent(new KeyboardEvent(type, {
        key: name, code: name, keyCode: name === 'Enter' ? 13 : 0, which: name === 'Enter' ? 13 : 0, bubbles: true, cancelable: true, composed: true,
      }));

      const pressEnter = (el) => {
        const proceed = key(el, 'keydown', 'Enter');
        key(el, 'keypress', 'Enter');
        if (proceed && el.form) {
          const button = Array.from(el.form.elements).find((control) => submits(control) && !control.disabled);
          if (el.form.requestSubmit) el.form.requestSubmit(button || undefined); else el.form.submit();
        }
        key(el, 'keyup', 'Enter');
      };

      const fillSignIn = (fields, values) => {
        const filled = [];
        for (const name of ['username', 'password', 'code']) {
          const el = fields[name] && byRef(fields[name]);
          if (!el || values[name] == null) continue;
          secrets.add(el);
          setValue(el, values[name]);
          filled.push(el);
        }
        if (!filled.length) return { error: 'There is nothing to fill on this page.' };
        const last = filled[filled.length - 1];
        const form = last.form;
        const button = form && Array.from(form.elements).find((control) => submits(control) && !control.disabled);
        if (button) button.click(); else pressEnter(last);
        return { ok: true };
      };

      // MARK: Acting on refs

      const missing = (ref) => ({ error: 'stale', message: 'No ' + ref + ' on the page now: it changed. Read it again (web_read) for fresh refs.' });

      const inspect = (ref) => {
        const el = byRef(ref);
        if (!el) return missing(ref);
        const role = roleOf(el) || el.tagName.toLowerCase();
        return {
          role, name: nameOf(el), secret: isSecret(el), submits: submits(el), form: formText(el.form),
          disabled: !!(el.disabled || el.getAttribute('aria-disabled') === 'true'), select: el.tagName === 'SELECT',
          text_field: el.tagName === 'TEXTAREA' || el.isContentEditable || (el.tagName === 'INPUT' && !['checkbox', 'radio', 'button', 'submit', 'reset', 'image', 'file', 'range', 'color'].includes(inputType(el))),
          submit_label: el.form ? clean(Array.from(el.form.elements).filter(submits).map(nameOf).join(' '), 120) : '',
        };
      };

      const pointer = (el, type) => {
        const rect = el.getBoundingClientRect();
        const init = { bubbles: true, cancelable: true, composed: true, view: window, button: 0, buttons: type.endsWith('down') ? 1 : 0,
          clientX: rect.left + rect.width / 2, clientY: rect.top + rect.height / 2, pointerType: 'mouse', isPrimary: true };
        el.dispatchEvent(type.startsWith('pointer') ? new PointerEvent(type, init) : new MouseEvent(type, init));
      };

      const click = (ref) => {
        const el = byRef(ref);
        if (!el) return missing(ref);
        el.scrollIntoView({ block: 'center', inline: 'center' });
        pointer(el, 'pointerdown'); pointer(el, 'mousedown');
        if (el.focus) el.focus({ preventScroll: true });
        pointer(el, 'pointerup'); pointer(el, 'mouseup');
        el.click();
        return { ok: true };
      };

      const type = (ref, text, clear, submit) => {
        const el = byRef(ref);
        if (!el) return missing(ref);
        el.scrollIntoView({ block: 'center' });
        if (el.isContentEditable) {
          el.focus();
          if (clear) document.execCommand('selectAll', false);
          document.execCommand('insertText', false, text);
        } else if (el.tagName === 'INPUT' || el.tagName === 'TEXTAREA') {
          setValue(el, clear ? text : el.value + text);
        } else {
          return { error: 'not_a_field', message: 'That is not a text field.' };
        }
        if (submit) pressEnter(el);
        return { ok: true };
      };

      const select = (ref, wanted) => {
        const el = byRef(ref);
        if (!el) return missing(ref);
        if (el.tagName !== 'SELECT') return { error: 'not_a_list', message: 'That is not a list to choose from: click it, read the page, then click the option.' };
        const norm = (text) => clean(text).toLowerCase();
        const chosen = [];
        for (const want of wanted) {
          const option = Array.from(el.options).find((o) => norm(o.label || o.text) === norm(want) || o.value === want)
            || Array.from(el.options).find((o) => norm(o.label || o.text).includes(norm(want)));
          if (!option) return { error: 'no_option', message: 'No option ' + quote(want) + '. The options: ' + Array.from(el.options).map((o) => clean(o.label || o.text, 40)).join(' | ') };
          chosen.push(option);
        }
        if (!el.multiple) chosen.splice(1);
        for (const option of el.options) option.selected = chosen.includes(option);
        el.dispatchEvent(new Event('input', { bubbles: true }));
        el.dispatchEvent(new Event('change', { bubbles: true }));
        return { ok: true, chosen: chosen.map((o) => clean(o.label || o.text, 60)) };
      };

      const scroll = (ref, direction, pages) => {
        if (ref) {
          const el = byRef(ref);
          if (!el) return missing(ref);
          el.scrollIntoView({ block: 'center' });
        } else {
          const sign = direction === 'up' ? -1 : 1;
          window.scrollBy(0, sign * innerHeight * 0.85 * pages);
        }
        return { ok: true, y: Math.round(scrollY), height: document.documentElement.scrollHeight, viewport: innerHeight };
      };

      return { read, inspect, click, type, select, scroll, signInFields, fillSignIn };
    })();
    """#
}
