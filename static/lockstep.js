// Lockstep's page behaviour. Pages are rendered by the server and work without
// this script; it adds the theme switch, queue filtering and drag-and-drop.
(function () {
  function setTheme(theme) {
    document.documentElement.setAttribute('data-theme', theme);
    try { localStorage.setItem('lockstep-theme', theme); } catch (e) { /* not saved */ }
    document.querySelectorAll('select[data-theme-select]').forEach(function (s) { s.value = theme; });
  }

  document.addEventListener('click', function (event) {
    var toggle = event.target.closest('[data-theme-toggle]');
    if (toggle) {
      var current = document.documentElement.getAttribute('data-theme');
      setTheme(current === 'light' ? 'dark' : 'light');
    }
  });

  document.addEventListener('change', function (event) {
    if (event.target.matches('select[data-theme-select]')) { setTheme(event.target.value); }
  });

  // Filtering only hides cards: the queue's order, and the next eligible card,
  // always come from the server's full queue.
  function applyFilter() {
    var search = document.getElementById('queue-search');
    var source = document.getElementById('queue-source');
    if (!search || !source) { return; }
    var text = search.value.trim().toLowerCase();
    var kind = source.value;
    var shown = 0;
    var total = 0;
    document.querySelectorAll('.column').forEach(function (column) {
      var cards = column.querySelectorAll('.work-card');
      var visible = 0;
      cards.forEach(function (card) {
        var match = (kind === 'all' || card.dataset.source === kind) &&
          card.dataset.title.indexOf(text) !== -1;
        card.hidden = !match;
        if (match) { visible += 1; }
      });
      shown += visible;
      total += cards.length;
      var count = column.querySelector('.column-count');
      if (count) { count.textContent = visible === cards.length ? String(cards.length) : visible + '/' + cards.length; }
    });
    var summary = document.getElementById('queue-count');
    if (summary) { summary.textContent = shown + ' of ' + total + ' work units'; }
  }

  document.addEventListener('input', function (event) {
    if (event.target.id === 'queue-search') { applyFilter(); }
  });
  document.addEventListener('change', function (event) {
    if (event.target.id === 'queue-source') { applyFilter(); }
  });

  // Vertical drag reorders; dragging to another column requests that change.
  // The server decides; a refused move comes back as the unchanged board.
  function requestMove(card, column, position) {
    var form = document.getElementById('move-form');
    if (!form) { return; }
    form.setAttribute('action', card.dataset.moveUrl);
    form.querySelector('[name=column]').value = column;
    form.querySelector('[name=position]').value = String(position);
    form.querySelector('[name=revision]').value = card.dataset.revision;
    // htmx fixes a boosted form's address when it first sees the form, so the
    // card's own address is given to it here; without htmx the form posts normally.
    if (window.htmx) {
      htmx.ajax('POST', card.dataset.moveUrl, { source: form, target: '#content', select: '#content', swap: 'outerHTML show:none' });
    } else {
      form.submit();
    }
  }

  var draggingCard = false;
  var queueScroll = null;

  function initBoard(root) {
    if (typeof Sortable === 'undefined') { return; }
    root.querySelectorAll('.column-cards[data-column]').forEach(function (list) {
      if (list.dataset.sortable === 'on') { return; }
      list.dataset.sortable = 'on';
      Sortable.create(list, {
        group: 'queue',
        draggable: '.work-card',
        animation: 120,
        // Pointer events rather than native drag and drop: the same behaviour in every browser and on touch screens.
        forceFallback: true,
        delayOnTouchOnly: true,
        delay: 120,
        onChoose: function () { draggingCard = true; },
        onUnchoose: function () { draggingCard = false; },
        onEnd: function (evt) {
          draggingCard = false;
          if (evt.from === evt.to && evt.oldIndex === evt.newIndex) { return; }
          requestMove(evt.item, evt.to.dataset.column, evt.newIndex);
        }
      });
    });
    applyFilter();
    if (root.id === 'queue-state' && queueScroll) {
      root.querySelectorAll('#board, .column, .column-cards').forEach(function (node, i) {
        if (queueScroll[i]) {
          node.scrollLeft = queueScroll[i].left;
          node.scrollTop = queueScroll[i].top;
        }
      });
      queueScroll = null;
    }
  }

  // Importing a document reads the chosen file into the form's text box, where
  // the person sees it before saving; nothing is sent until they do.
  document.addEventListener('change', function (event) {
    var input = event.target;
    if (!input.matches('input[type=file][data-import-into]')) { return; }
    var form = input.closest('form');
    var target = form && form.querySelector('[name="' + input.dataset.importInto + '"]');
    var file = input.files && input.files[0];
    if (!target || !file) { return; }
    var status = form.querySelector('[data-import-status]');
    if (file.size > 1000000) {
      if (status) { status.textContent = 'That file is larger than 1 MB; choose a smaller one.'; }
      input.value = '';
      return;
    }
    var reader = new FileReader();
    reader.onload = function () {
      target.value = String(reader.result);
      var name = form.querySelector('[name="file_name"]');
      if (name) { name.value = file.name; }
      if (status) { status.textContent = 'Read ' + file.name + '. Review it, then save.'; }
    };
    reader.onerror = function () {
      if (status) { status.textContent = 'The file could not be read.'; }
    };
    reader.readAsText(file);
  });

  // A filter that is a select applies itself once chosen (its Show button does the same without this script).
  document.addEventListener('change', function (event) {
    if (event.target.matches('select[data-submit-on-change]')) {
      var form = event.target.closest('form');
      if (form) { form.requestSubmit(); }
    }
  });

  // A part of a page that asks the server again every few seconds is replaced
  // only when the server's answer for it differs from what it last sent: an
  // unchanged answer leaves the part, its scroll place and its focus alone.
  function copyDevice(panel) {
    var result = panel.querySelector('.copy-result');
    var failed = function () { result.textContent = 'Select the code and copy it manually.'; };
    result.textContent = '';
    if (!navigator.clipboard || !navigator.clipboard.writeText) { failed(); return; }
    navigator.clipboard.writeText(panel.querySelector('pre').textContent).then(function () {
      result.textContent = 'Copied';
    }, failed);
  }
  var attempted = new Set();
  document.addEventListener('click', function (event) {
    if (event.target.matches('.clear-activity')) {
      event.target.closest('.activity-config').querySelectorAll('input,select,textarea').forEach(function (field) {
        field.value = '';
      });
    }
    if (event.target.matches('.copy-device')) { copyDevice(event.target.closest('.device-code')); }
  });
  document.addEventListener('htmx:load', function (event) {
    var root = event.detail.elt || event.target;
    var panels = root.matches && root.matches('.device-code') ? [root] : root.querySelectorAll('.device-code');
    panels.forEach(function (panel) {
      var attempt = panel.dataset.attempt;
      if (attempt && !attempted.has(attempt)) { attempted.add(attempt); copyDevice(panel); }
    });
  });

  // Text and selections belong to the mounted form, never shared storage.
  var sending = new WeakMap();
  document.addEventListener('keydown', function (event) {
    var input = event.target;
    if (input.id !== 'conversation-input' || event.isComposing || event.keyCode === 229) { return; }
    if (event.key === 'Enter' && !event.shiftKey) {
      event.preventDefault();
      if (!event.repeat && !sending.has(input.form)) {
        input.form.requestSubmit(input.form.querySelector('button[type=submit]'));
      }
    } else if (event.key === 'ArrowUp' && !input.value) {
      var previous = input.closest('#conversation-dock').querySelectorAll('.mine > p');
      if (previous.length) {
        event.preventDefault();
        input.value = previous[previous.length - 1].textContent;
        input.setSelectionRange(input.value.length, input.value.length);
      }
    }
  });

  document.addEventListener('htmx:beforeRequest', function (event) {
    var form = event.detail.elt;
    if (!form.matches('.conversation-compose')) { return; }
    if (sending.has(form)) { event.preventDefault(); return; }
    sending.set(form, form.querySelector('textarea').value);
    event.detail.xhr.addEventListener('loadend', function () { sending.delete(form); });
  });

  // HTMX's history cache would replace the shell and serialize private forms.
  // Re-request only the project content when traversing this dock's tabs.
  window.addEventListener('popstate', function (event) {
    var dock = document.querySelector('#conversation-dock');
    if (!dock || !window.htmx) { return; }
    var tabs = Array.from(document.querySelectorAll('.tabs a'));
    if (location.pathname !== dock.dataset.thread && !tabs.some(function (a) { return a.pathname === location.pathname; })) { return; }
    event.stopImmediatePropagation();
    htmx.ajax('GET', location.href, {target: '#content', select: '#content', swap: 'outerHTML show:none'});
  }, true);

  function xhrSucceeded(xhr) { return xhr.status >= 200 && xhr.status < 300; }

  var lastSent = {};

  function remember(root) {
    var parts = [];
    if (root.matches && root.matches('[hx-trigger^="every"][id]')) { parts.push(root); }
    if (root.querySelectorAll) { root.querySelectorAll('[hx-trigger^="every"][id]').forEach(function (p) { parts.push(p); }); }
    var queue = root.querySelector('#queue-state');
    if (queue) { parts.push(queue); }
    parts.forEach(function (p) { lastSent[p.id] = p.outerHTML; });
  }

  // Compare server markup, never Sortable's attributes or filtered columns.
  // The next poll retries a deferred update after the drag has ended.
  document.addEventListener('htmx:oobBeforeSwap', function (event) {
    var target = event.detail.target;
    var next = event.detail.fragment.firstElementChild;
    if (!target || !next || !target.id) { return; }
    if (target.id === 'queue-state') {
      if (draggingCard || lastSent[target.id] === next.outerHTML) {
        event.detail.shouldSwap = false;
        return;
      }
      queueScroll = Array.from(target.querySelectorAll('#board, .column, .column-cards'),
        function (node) { return { left: node.scrollLeft, top: node.scrollTop }; });
    }
    lastSent[target.id] = next.outerHTML;
  });

  document.addEventListener('htmx:beforeCleanupElement', function (event) {
    var element = event.detail.elt;
    if (element.id === 'queue-state' && typeof Sortable !== 'undefined') {
      element.querySelectorAll('.column-cards').forEach(function (list) {
        var sortable = Sortable.get(list);
        if (sortable) { sortable.destroy(); }
      });
    }
  });

  document.addEventListener('htmx:beforeSwap', function (event) {
    var target = event.detail.target;
    if (!target || !target.isConnected) { event.detail.shouldSwap = false; return; }
    var request = event.detail.requestConfig;
    var currentDock = document.querySelector('#conversation-dock');
    if (target === document.body && request.verb === 'post' && currentDock) {
      var page = new DOMParser().parseFromString(event.detail.serverResponse || '', 'text/html');
      var active = document.querySelector('.tabs a');
      var nextTab = page.querySelector('.tabs a');
      if (active && nextTab && active.pathname === nextTab.pathname && !page.querySelector('.drawer')) {
        event.detail.target = document.querySelector('#content');
        event.detail.selectOverride = '#content';
        event.detail.swapOverride = 'outerHTML show:none';
      }
    }
    // An Engineer POST redirects to Overview for plain browsers. Keep the
    // active tab for boosted requests; its header carries the new revision.
    if (target.id === 'content' && request.verb === 'post' &&
        request.path.indexOf('/engineering/') !== -1 && event.detail.xhr.status === 200) {
      var heading = target.querySelector('.head');
      var overview = target.querySelector('.tabs a');
      if (heading && overview && !overview.classList.contains('active')) {
        event.detail.target = heading;
        event.detail.selectOverride = '#content .head';
        event.detail.swapOverride = 'outerHTML show:none';
      }
    }
    var transcript = target.id === 'conversation-transcript';
    if (transcript) {
      var incoming = new DOMParser().parseFromString(event.detail.serverResponse || '', 'text/html');
      var dock = target.closest('#conversation-dock');
      var other = incoming.querySelector('#conversation-dock');
      if (other && dock && other.dataset.thread !== dock.dataset.thread && request.verb === 'post' &&
          request.path.endsWith('/ask-plan') && xhrSucceeded(event.detail.xhr)) {
        event.detail.target = dock;
        event.detail.selectOverride = '#conversation-dock';
        event.detail.swapOverride = 'outerHTML show:none';
        return;
      }
      if (!other || !dock || other.dataset.thread !== dock.dataset.thread) {
        event.detail.shouldSwap = false;
        return;
      }
      var form = dock.querySelector('.conversation-compose');
      var xhr = event.detail.xhr;
      if (xhrSucceeded(xhr) && request.verb === 'post') {
        var token = incoming.querySelector('.conversation-compose [name=submission]');
        if (token) { form.querySelector('[name=submission]').value = token.value; }
        var input = form.querySelector('textarea');
        if (sending.get(form) === input.value) { input.value = ''; }
      }
      keptEditors = captureEditors(target);
      keptScroll = { atEnd: target.scrollHeight - target.scrollTop - target.clientHeight < 40, top: target.scrollTop };
      return;
    }
    var trigger = target && target.getAttribute && target.getAttribute('hx-trigger');
    if (!trigger || trigger.indexOf('every') !== 0 || !target.id) { return; }
    var page = new DOMParser().parseFromString(event.detail.serverResponse || '', 'text/html');
    var next = page.getElementById(target.id);
    if (event.detail.requestConfig.verb === 'get' && next && lastSent[target.id] === next.outerHTML) {
      // An unchanged control can still carry changed cards, verdicts or
      // activity. HTMX processes related swaps even with a primary swap of none.
      if (target.hasAttribute('hx-select-oob')) {
        event.detail.swapOverride = 'none';
      } else {
        event.detail.shouldSwap = false;
      }
      return;
    }
    // What the server sent, not the page's copy: htmx marks the page's copy while it works.
    if (next) { lastSent[target.id] = next.outerHTML; }
  });

  // A failed request has no server fragment to convey its outcome.
  document.addEventListener('htmx:afterRequest', function (event) {
    var target = event.detail.target;
    if (!target || !target.matches('.engineer-controls')) { return; }
    if (event.detail.failed || (event.detail.requestConfig.verb === 'post' &&
        !(event.detail.xhr.responseText || '').includes(target.id))) {
      target.querySelector('.control-failure').hidden = false;
    }
  });

  // A boosted capture or approval can replace the workspace. Keep only
  // unsent text in this tab, keyed by the project and conversation thread.
  // Never restore old revision fields or a submitted request token.
  var unsent = new Map();
  function threadKey(form) {
    return JSON.stringify([form.action, form.elements.unit && form.elements.unit.value,
      form.elements.run && form.elements.run.value]);
  }
  document.addEventListener('htmx:beforeSwap', function (event) {
    var detail = event.detail;
    if (detail.target !== document.body || !detail.shouldSwap) { return; }
    var form = document.querySelector('form.conversation-compose');
    if (!form) { return; }
    var source = detail.requestConfig.elt;
    var submitted = source && (source === form || form.contains(source));
    var key = threadKey(form);
    var text = form.elements.body.value;
    if (!text || (submitted && detail.xhr.status < 400)) {
      unsent.delete(key);
    } else {
      unsent.set(key, text);
    }
  });
  document.addEventListener('htmx:afterSwap', function (event) {
    if (event.detail.target !== document.body) { return; }
    var form = document.querySelector('form.conversation-compose');
    if (!form) { return; }
    var text = unsent.get(threadKey(form));
    if (text && !form.elements.body.value) { form.elements.body.value = text; }
  });

  // The conversation keeps its newest message in view, unless the person
  // scrolled up to read an earlier one.
  var keptScroll = null;
  var keptEditors = null;

  function captureEditors(transcript) {
    var editors = new Map();
    transcript.querySelectorAll('details[data-work-editor][open]').forEach(function (editor) {
      var fields = Array.from(editor.querySelectorAll('input:not([type=hidden]), textarea'));
      var focus = fields.indexOf(document.activeElement);
      editors.set(editor.dataset.workEditor, {
        values: fields.map(function (field) { return field.value; }),
        focus: focus,
        selection: focus < 0 ? null : [fields[focus].selectionStart, fields[focus].selectionEnd, fields[focus].selectionDirection]
      });
    });
    return editors;
  }

  function restoreEditors(transcript) {
    if (!keptEditors) { return; }
    transcript.querySelectorAll('details[data-work-editor]').forEach(function (editor) {
      var saved = keptEditors.get(editor.dataset.workEditor);
      if (!saved) { return; }
      editor.open = true;
      var fields = editor.querySelectorAll('input:not([type=hidden]), textarea');
      fields.forEach(function (field, index) { field.value = saved.values[index]; });
      if (saved.focus >= 0) {
        var field = fields[saved.focus];
        field.focus({ preventScroll: true });
        field.setSelectionRange.apply(field, saved.selection);
      }
    });
    keptEditors = null;
  }

  function scrollTranscript(root) {
    var transcript = (root.id === 'conversation-transcript') ? root : root.querySelector && root.querySelector('#conversation-transcript');
    if (!transcript) { return; }
    restoreEditors(transcript);
    if (keptScroll && !keptScroll.atEnd) {
      transcript.scrollTop = keptScroll.top;
    } else {
      transcript.scrollTop = transcript.scrollHeight;
    }
    keptScroll = null;
  }

  // How long the Engineer has been at a reply, counted here between the
  // server's answers.
  function elapsedText(since) {
    var seconds = Math.max(0, Math.floor((Date.now() - since) / 1000));
    var minutes = Math.floor(seconds / 60);
    var rest = seconds % 60;
    return minutes + ':' + (rest < 10 ? '0' : '') + rest;
  }

  function tickWorking() {
    document.querySelectorAll('[data-working-since]').forEach(function (el) {
      var since = Date.parse(el.getAttribute('data-working-since'));
      var clock = el.querySelector('[data-elapsed]');
      if (clock && !isNaN(since)) { clock.textContent = elapsedText(since); }
    });
  }
  setInterval(tickWorking, 1000);

  function loaded(root) {
    initBoard(root);
    scrollTranscript(root);
    tickWorking();
  }

  document.addEventListener('htmx:load', function (event) {
    // A new page (a followed link or a sent form): only its own parts are remembered.
    if (event.target === document.body) { lastSent = {}; remember(document.body); }
    loaded(event.target);
  });
  // The page as the server sent it, before anything here changes it.
  document.addEventListener('DOMContentLoaded', function () { remember(document); loaded(document); });
})();
