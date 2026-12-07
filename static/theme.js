// Applies the saved light or dark theme before the page is drawn.
(function () {
  var theme = null;
  try { theme = localStorage.getItem('lockstep-theme'); } catch (e) { theme = null; }
  if (theme !== 'light' && theme !== 'dark') {
    theme = window.matchMedia('(prefers-color-scheme: light)').matches ? 'light' : 'dark';
  }
  document.documentElement.setAttribute('data-theme', theme);
})();
