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
      htmx.ajax('POST', card.dataset.moveUrl, { source: form, target: 'body', swap: 'innerHTML' });
    } else {
      form.submit();
    }
  }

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
        onEnd: function (evt) {
          if (evt.from === evt.to && evt.oldIndex === evt.newIndex) { return; }
          requestMove(evt.item, evt.to.dataset.column, evt.newIndex);
        }
      });
    });
    applyFilter();
  }

  document.addEventListener('htmx:load', function (event) { initBoard(event.target); });
  document.addEventListener('DOMContentLoaded', function () { initBoard(document); });
})();
