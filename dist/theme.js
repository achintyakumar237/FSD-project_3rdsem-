// FRONTEND - light and dark mode for every screen.
// The first time, the app follows Windows' own light/dark setting. Clicking the switch
// saves a choice on this computer (localStorage), which then wins over Windows' setting.
(() => {
  const KEY = 'rims.theme';
  const media = window.matchMedia('(prefers-color-scheme: dark)');
  const saved = () => { try { return localStorage.getItem(KEY); } catch { return null; } };
  const current = () => saved() || (media.matches ? 'dark' : 'light');

  const SUN = '<svg viewBox="0 0 20 20" aria-hidden="true"><path d="M10 2a.5.5 0 0 1 .5.5v1.5a.5.5 0 0 1-1 0V2.5A.5.5 0 0 1 10 2Zm0 12a4 4 0 1 0 0-8 4 4 0 0 0 0 8Zm0-1a3 3 0 1 1 0-6 3 3 0 0 1 0 6Zm7.5-2.5a.5.5 0 0 0 0-1H16a.5.5 0 0 0 0 1h1.5ZM10 15.5a.5.5 0 0 1 .5.5v1.5a.5.5 0 0 1-1 0V16a.5.5 0 0 1 .5-.5ZM4 10.5a.5.5 0 0 0 0-1H2.5a.5.5 0 0 0 0 1H4Zm.15-6.35a.5.5 0 0 1 .7 0l1.07 1.06a.5.5 0 1 1-.71.71L4.15 4.85a.5.5 0 0 1 0-.7Zm.7 11.7a.5.5 0 1 1-.7-.7l1.06-1.07a.5.5 0 1 1 .71.71l-1.07 1.06Zm11-11.7a.5.5 0 0 0-.7 0l-1.07 1.06a.5.5 0 0 0 .71.71l1.06-1.07a.5.5 0 0 0 0-.7Zm-.7 11.7a.5.5 0 0 0 .7-.7l-1.06-1.07a.5.5 0 0 0-.71.71l1.07 1.06Z"/></svg>';
  const MOON = '<svg viewBox="0 0 20 20" aria-hidden="true"><path d="M15.5 13.2a6.5 6.5 0 0 1-8.7-8.7.5.5 0 0 0-.62-.68A7.5 7.5 0 1 0 16.18 13.8a.5.5 0 0 0-.68-.6ZM10 17a6.5 6.5 0 0 1-4.53-11.16 7.5 7.5 0 0 0 8.7 8.7A6.48 6.48 0 0 1 10 17Z"/></svg>';

  const button = document.createElement('button');
  button.type = 'button';
  button.className = 'theme-toggle';

  function apply(theme) {
    document.documentElement.dataset.theme = theme;
    const dark = theme === 'dark';
    button.innerHTML = dark ? SUN : MOON;
    const label = dark ? 'Switch to light mode' : 'Switch to dark mode';
    button.title = label;
    button.setAttribute('aria-label', label);
  }

  function set(theme) {
    try { localStorage.setItem(KEY, theme); } catch { /* storage unavailable: applies to this session only */ }
    apply(theme);
  }

  button.addEventListener('click', () => set(current() === 'dark' ? 'light' : 'dark'));
  media.addEventListener('change', () => { if (!saved()) apply(current()); });
  apply(current()); // runs before the page draws, so there's no flash of the wrong theme

  // Put the switch in the manager's header bar when it's on screen, otherwise top right
  function place() {
    const managerBar = document.querySelector('.im-user');
    const target = managerBar || document.body;
    if (!target || button.parentElement === target) return;
    button.classList.toggle('in-header', Boolean(managerBar));
    button.classList.toggle('is-floating', !managerBar);
    if (managerBar) managerBar.prepend(button); else document.body.append(button);
  }
  const start = () => {
    place();
    new MutationObserver(place).observe(document.body, { childList: true, subtree: true });
  };
  if (document.body) start(); else document.addEventListener('DOMContentLoaded', start);

  window.rimsTheme = { set, current };
})();
