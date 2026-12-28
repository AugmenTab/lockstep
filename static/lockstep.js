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
    var heading = document.getElementById('queue-total');
    if (heading) { heading.textContent = total + ' work units'; }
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
      delete lastSent['queue-state'];
      htmx.ajax('POST', card.dataset.moveUrl, { source: form, target: '#board-feedback', select: '#board-feedback', swap: 'outerHTML show:none ignoreTitle:true' });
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

  var drafts = new Map();
  var requests = new WeakMap();
  var navigation = 0;
  var traversal = null;

  function currentDock() { return document.getElementById('conversation-dock'); }
  function workspace() { return document.getElementById('workspace'); }
  function feedback(text) {
    var panel = document.getElementById('talk-feedback');
    if (panel) { panel.setAttribute('role', 'status'); panel.textContent = text; }
  }

  function saveDraft(dock) {
    if (!dock) { return; }
    var input = dock.querySelector('textarea#conversation-input');
    drafts.set(dock.dataset.thread, {
      text: input.value, start: input.selectionStart, end: input.selectionEnd,
      direction: input.selectionDirection, top: input.scrollTop,
      token: input.form.dataset.consumed ? null : input.form.elements.submission.value
    });
  }

  function restoreDraft(dock) {
    if (!dock) { return; }
    var saved = drafts.get(dock.dataset.thread);
    if (!saved) { return; }
    var input = dock.querySelector('#conversation-input');
    input.value = saved.text;
    // A confirmed cross-thread plan consumed the old source token. Keep
    // the newly rendered source form's own token when restoring its text.
    if (saved.token) { input.form.elements.submission.value = saved.token; }
    input.setSelectionRange(saved.start, saved.end, saved.direction);
    input.scrollTop = saved.top;
    drafts.delete(dock.dataset.thread);
  }

  // HTMX stamps the previous history entry before pushing the next URL.
  // Remember only its thread route, never form values or rendered HTML.
  function rememberRoute() {
    var dock = currentDock();
    history.replaceState(Object.assign({}, history.state, {
      workspaceThread: dock ? dock.dataset.thread : null
    }), '', location.href);
  }
  document.addEventListener('htmx:beforeHistoryUpdate', rememberRoute);
  document.addEventListener('DOMContentLoaded', rememberRoute);
  window.addEventListener('popstate', async function (event) {
    if (!window.htmx || !event.state || !('workspaceThread' in event.state)) { return; }
    event.stopImmediatePropagation();
    var url = location.href;
    var thread = event.state.workspaceThread;
    var dock = currentDock();
    var visit = traversal = { thread: thread };
    try {
      if (thread && (!dock || dock.dataset.thread !== thread) && location.pathname !== thread) {
        await htmx.ajax('GET', thread, {target: 'body', swap: 'innerHTML show:none'});
      }
      if (visit === traversal && location.href === url) {
        await htmx.ajax('GET', url, {target: 'body', swap: 'innerHTML show:none'});
      }
    } finally {
      if (visit === traversal) { traversal = null; }
    }
  }, true);

  document.addEventListener('htmx:beforeRequest', function (event) {
    var d = event.detail;
    var source = d.elt;
    var dock = currentDock();
    var moving = d.target === document.body;
    if (moving) {
      navigation++;
      if (d.boosted) { traversal = null; }
    }
    var info = { source: source, dock: dock, view: workspace(), navigation: navigation,
      closing: !!source.closest('.conversation-head a') || (traversal && !traversal.thread) };
    requests.set(d.xhr, info);
    if (!source.matches('.conversation-compose')) { return; }
    if (sending.has(source)) { event.preventDefault(); feedback('Still waiting for confirmation.'); return; }
    info.text = source.elements.body.value;
    info.token = source.elements.submission.value;
    sending.set(source, info);
    d.xhr.addEventListener('loadend', function () { sending.delete(source); });
  });

  function refreshThread(dock) {
    if (!dock || !dock.isConnected) { return; }
    var transcript = dock.querySelector('#conversation-transcript');
    return htmx.ajax('GET', dock.dataset.thread, {source: transcript, target: transcript,
      select: '#conversation-transcript', swap: 'outerHTML show:none ignoreTitle:true'});
  }

  // Keep the entire reviewed form (including its original hidden fields).
  // Check again on response in case typing started during the refresh GET.
  function keepPlanningEdit(area) {
    var dirty = Array.from(area.querySelectorAll('textarea, input:not([type=hidden]), select')).some(function (field) {
      if (field.matches('[type=checkbox], [type=radio]')) { return field.checked !== field.defaultChecked; }
      if (field.matches('select')) {
        return Array.from(field.options).some(function (option, index) {
          var initial = option.defaultSelected || (!index && !field.querySelector('[selected]'));
          return option.selected !== initial;
        });
      }
      return field.value !== field.defaultValue;
    });
    if (dirty) {
      area.querySelector('.planning-status').textContent =
        'Unsaved changes kept. Save or copy your edits, then reopen this section to review the latest changes.';
    }
    return dirty;
  }

  function refreshView(view) {
    if (!view || !view.isConnected) { return; }
    var area = view.querySelector('.planning-area');
    if (area && !keepPlanningEdit(area)) {
      return htmx.ajax('GET', location.href, {source: area, target: '#content', select: '#content', swap: 'outerHTML show:none'});
    }
    // Reuse the active tab's controls and related queue/status targets.
    var controls = view.querySelector('.engineer-controls');
    if (controls) {
      return htmx.ajax('GET', location.href, {source: controls, target: controls,
        select: '#' + controls.id, swap: 'outerHTML show:none ignoreTitle:true'});
    }
  }

  // Compare immutable server controls and content, ignoring only volatile
  // conversion nonces, the elapsed clock and HTMX's transient CSS classes.
  function transcriptMarkup(node) {
    var copy = node.cloneNode(true);
    copy.querySelectorAll('[name=submission]').forEach(function (field) { field.removeAttribute('value'); });
    copy.querySelectorAll('[data-elapsed]').forEach(function (clock) { clock.textContent = ''; });
    copy.classList.remove('htmx-request', 'htmx-swapping', 'htmx-added', 'htmx-settling');
    return copy.outerHTML;
  }

  function xhrSucceeded(xhr) { return xhr.status >= 200 && xhr.status < 300; }

  var lastSent = {};

  function remember(root) {
    var parts = [];
    if (root.matches && root.matches('[hx-trigger^="every"][id]')) { parts.push(root); }
    if (root.querySelectorAll) { root.querySelectorAll('[hx-trigger^="every"][id]').forEach(function (p) { parts.push(p); }); }
    var queue = root.querySelector('#queue-state');
    if (queue) { parts.push(queue); }
    parts.forEach(function (p) { lastSent[p.id] = p.id === 'conversation-transcript' ? transcriptMarkup(p) : p.outerHTML; });
  }

  // Compare server markup, never Sortable's attributes or filtered columns.
  // The next poll retries a deferred update after the drag has ended.
  document.addEventListener('htmx:oobBeforeSwap', function (event) {
    var target = event.detail.target;
    var next = event.detail.fragment.firstElementChild;
    if (!target || !next || !target.id) { return; }
    if (target.id === 'queue-state') {
      var revision = function (root) { return Number(root.querySelector('[name=queue_revision]').value); };
      if (draggingCard || revision(next) < revision(target) || lastSent[target.id] === next.outerHTML) {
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
    var d = event.detail;
    var request = d.requestConfig;
    var info = requests.get(d.xhr);
    if (!info || !d.shouldSwap) { return; }
    var dock = currentDock();
    var post = request.verb === 'post';
    var ok = xhrSucceeded(d.xhr);
    var incoming;
    if (target === document.body) {
      if (navigation !== info.navigation || info.view !== workspace()) { d.shouldSwap = false; return; }
      incoming = new DOMParser().parseFromString(d.serverResponse, 'text/html');
      var nextView = incoming.getElementById('workspace');
      var nextDock = incoming.getElementById('conversation-dock');
      if (info.view && !info.closing && nextView && nextView.dataset.project &&
          nextView.dataset.project === info.view.dataset.project &&
          (!nextDock || (dock && nextDock.dataset.thread === dock.dataset.thread))) {
        d.target = info.view;
        d.selectOverride = '#workspace';
        d.swapOverride = 'outerHTML show:none';
      } else {
        saveDraft(dock);
      }
      return;
    }
    d.ignoreTitle = true;
    if (target.id === 'content' && info.source.matches('.planning-area') && keepPlanningEdit(info.source)) {
      d.shouldSwap = false;
      return;
    }
    if (target.id === 'talk-feedback') {
      if (info.dock !== dock) { d.shouldSwap = false; return; }
      incoming = new DOMParser().parseFromString(d.serverResponse, 'text/html');
      info.capture = true;
      var result = incoming.querySelector('#talk-feedback [role=alert], .planning-status.error, #talk-feedback [role=status]');
      feedback(result && result.textContent || (ok ? 'Saved. Review the updated work.' : 'Change refused. Review the refreshed controls.'));
      return;
    }
    if (target.id === 'conversation-transcript') {
      if (!dock || dock !== info.dock || !dock.contains(target)) { d.shouldSwap = false; return; }
      incoming = new DOMParser().parseFromString(d.serverResponse, 'text/html');
      var other = incoming.getElementById('conversation-dock');
      var nextTranscript = incoming.getElementById('conversation-transcript');
      var switchPlan = post && ok && request.path.endsWith('/ask-plan');
      if (!other || !nextTranscript || (other.dataset.thread !== dock.dataset.thread && !switchPlan)) {
        d.shouldSwap = false;
        if (post) { feedback('No confirmation received. Check the conversation and retry.'); }
        return;
      }
      var crossing = other.dataset.thread !== dock.dataset.thread;
      var projectLink = dock.querySelector('a[data-project-thread]');
      if (crossing && (!projectLink || projectLink.pathname !== other.dataset.thread)) {
        d.shouldSwap = false;
        feedback('Check the project conversation for the requested plan.');
        return;
      }
      if (ok && (info.token || crossing)) {
        var submitted = info.token || info.source.elements.submission.value;
        var accepted = Array.from(nextTranscript.querySelectorAll('.mine[data-message]')).some(function (row) {
          return row.dataset.accepted === submitted;
        });
        var token = other.querySelector('.conversation-compose [name=submission]');
        if (!accepted || !token || info.source.elements.submission.value !== submitted ||
            (info.token && sending.get(info.source) !== info)) {
          d.shouldSwap = false;
          feedback('Send not confirmed. Check the conversation and retry.');
          return;
        }
        if (info.token) {
          if (crossing) { info.source.dataset.consumed = 'true'; }
          else { info.source.elements.submission.value = token.value; }
          if (info.source.elements.body.value === info.text) { info.source.elements.body.value = ''; }
        }
      }
      if (crossing) {
        // Follow the ordinary boosted link. Its workspace swap records the
        // source draft, pushes the project URL and installs the right close link.
        d.shouldSwap = false;
        projectLink.click();
        return;
      }
      // Finish binding the new actions and restoring the reading position
      // in the same turn. A delayed settle can scroll a button out from under a click.
      d.swapOverride = 'outerHTML show:none ignoreTitle:true settle:0ms';
      var markup = transcriptMarkup(nextTranscript);
      if (!post && markup === lastSent[target.id]) { d.shouldSwap = false; return; }
      lastSent[target.id] = markup;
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

  document.addEventListener('htmx:afterRequest', function (event) {
    var d = event.detail;
    var info = requests.get(d.xhr);
    if (!info || !info.dock || info.dock !== currentDock() || d.requestConfig.verb !== 'post') { return; }
    requests.delete(d.xhr);
    if (d.failed && info.dock.contains(info.source)) {
      feedback('No confirmation received. Check the conversation before retrying.');
    }
    if (info.capture || d.target.matches('.engineer-controls') ||
        d.target.id === 'board-feedback' || info.source.closest('.planning-area') || d.failed) {
      setTimeout(function () {
        if (info.capture) { delete lastSent['conversation-transcript']; }
        refreshThread(info.dock);
        if (info.capture && xhrSucceeded(d.xhr) && info.dock.isConnected) { refreshView(workspace()); }
      }, 0);
    }
  });

  document.addEventListener('htmx:afterSwap', function (event) {
    var target = event.detail.target;
    if (!target || (target !== document.body && target.id !== 'workspace' && target.id !== 'conversation-dock')) { return; }
    var dock = currentDock();
    if (target.id !== 'workspace') { restoreDraft(dock); }
    if (dock) {
      dock.querySelector('.conversation-head a').href = location.pathname === dock.dataset.thread ? dock.dataset.close : location.href;
    }
    rememberRoute();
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
    if (event.target.id === 'workspace') { remember(event.target); }
    loaded(event.target);
  });
  // The page as the server sent it, before anything here changes it.
  document.addEventListener('DOMContentLoaded', function () { remember(document); loaded(document); });
})();
