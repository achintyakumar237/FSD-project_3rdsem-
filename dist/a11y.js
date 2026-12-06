// FRONTEND - accessibility helpers for every screen.
//  * "Skip to main content" link: the first thing Tab reaches, for keyboard and screen-reader users.
//  * Pop-up dialogs on the receptionist and kitchen screens: focus moves into the dialog,
//    Tab stays inside it, Escape closes it, and focus goes back to the button that opened it.
(() => {
  const skip = document.createElement('a');
  skip.href = '#';
  skip.className = 'skip-link';
  skip.textContent = 'Skip to main content';
  skip.addEventListener('click', (event) => {
    event.preventDefault();
    const main = document.querySelector('.im-main, main, .main');
    if (!main) return;
    if (!main.hasAttribute('tabindex')) main.setAttribute('tabindex', '-1');
    main.focus();
  });

  let openDialog = null;
  let returnFocus = null;
  const focusable = (root) => [...root.querySelectorAll('button:not([disabled]), a[href], input:not([disabled]), select:not([disabled]), textarea, [tabindex]:not([tabindex="-1"])')]
    .filter((el) => el.offsetParent !== null);

  function watchDialogs() {
    const dialog = document.querySelector('.modal [role="dialog"]');
    if (dialog && dialog !== openDialog) {
      returnFocus = document.activeElement;
      openDialog = dialog;
      dialog.focus();   // screen readers announce the dialog and its title
    } else if (!dialog && openDialog) {
      openDialog = null;
      if (returnFocus && document.contains(returnFocus)) returnFocus.focus();
      returnFocus = null;
    }
  }

  document.addEventListener('keydown', (event) => {
    if (!openDialog) return;
    if (event.key === 'Escape') {
      const close = [...openDialog.querySelectorAll('button')].find((b) => /^(Close|Cancel)$/i.test(b.textContent.trim()));
      if (close) { event.preventDefault(); close.click(); }
    } else if (event.key === 'Tab') {
      const items = focusable(openDialog);
      if (!items.length) { event.preventDefault(); return; }
      const first = items[0], last = items[items.length - 1];
      if (event.shiftKey && (document.activeElement === first || document.activeElement === openDialog)) { event.preventDefault(); last.focus(); }
      else if (!event.shiftKey && document.activeElement === last) { event.preventDefault(); first.focus(); }
      else if (!openDialog.contains(document.activeElement)) { event.preventDefault(); first.focus(); }
    }
  });

  const start = () => {
    document.body.prepend(skip);
    new MutationObserver(watchDialogs).observe(document.body, { childList: true, subtree: true });
  };
  if (document.body) start(); else document.addEventListener('DOMContentLoaded', start);
})();
