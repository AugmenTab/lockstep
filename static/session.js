// Exchanges the one-time launch token (in the address's fragment, which is
// never sent to a server) for a session cookie, then opens Home.
(function () {
  var token = window.location.hash.slice(1);
  var status = document.getElementById('session-status');
  window.history.replaceState(null, '', window.location.pathname);
  function fail(message) { status.textContent = message; }
  if (!token) {
    fail('This page needs the link the launcher opens. Run ./lockstep open to open Lockstep.');
    return;
  }
  fetch('/session', {
    method: 'POST',
    credentials: 'same-origin',
    headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
    body: 'token=' + encodeURIComponent(token)
  }).then(function (response) {
    if (response.ok) {
      window.location.replace('/');
    } else {
      fail('This link has expired or was already used. Run ./lockstep open to open Lockstep again.');
    }
  }, function () {
    fail('Lockstep did not answer. Run ./lockstep diagnose to see what is wrong.');
  });
})();
