// FRONTEND - second sign-in step for inventory managers: the 6-digit code sent by email.
// The bridge (electron/preload.cjs) calls the handler registered here during login.
(() => {
  if (!window.rims || typeof window.rims.onTwoStepCode !== 'function') return;

  const dialog = document.createElement('dialog');
  dialog.className = 'signup-dialog two-step-dialog';
  dialog.setAttribute('aria-labelledby', 'two-step-title');
  dialog.innerHTML = `
    <div class="signup-heading">
      <div>
        <p class="signup-eyebrow">TWO-STEP SIGN-IN</p>
        <h2 id="two-step-title">Check your email</h2>
        <p class="signup-description two-step-where"></p>
      </div>
    </div>
    <form class="signup-form">
      <label>Sign-in code
        <input name="code" class="two-step-code" inputmode="numeric" autocomplete="one-time-code" maxlength="6" required>
        <span class="signup-hint">The code expires in 10 minutes. After 5 wrong tries, sign in again.</span>
      </label>
      <p class="signup-error" role="alert" hidden></p>
      <button class="btn primary wide" type="submit">Verify and sign in</button>
      <div class="two-step-links">
        <button class="reset-link two-step-resend" type="button">Send a new code</button>
        <button class="reset-link two-step-cancel" type="button">Cancel</button>
      </div>
    </form>`;
  document.body.append(dialog);

  const form = dialog.querySelector('form');
  const input = dialog.querySelector('.two-step-code');
  const errorBox = dialog.querySelector('.signup-error');
  let answer = null; // resolves the pending request

  function finish(value) {
    const done = answer;
    answer = null;
    dialog.close();
    if (done) done(value);
  }

  window.rims.onTwoStepCode(({ email, demoCode, error }) => new Promise((resolve) => {
    answer = resolve;
    dialog.querySelector('.two-step-where').textContent = demoCode
      ? `Demo mode: no email was sent. The code for ${email} is ${demoCode}.`
      : `We sent a 6-digit code to ${email}.`;
    errorBox.textContent = error || '';
    errorBox.hidden = !error;
    input.value = '';
    if (!dialog.open) dialog.showModal();
    input.focus();
  }));

  input.addEventListener('input', () => { input.value = input.value.replace(/\D/g, '').slice(0, 6); });
  form.addEventListener('submit', (event) => {
    event.preventDefault();
    if (!/^\d{6}$/.test(input.value)) {
      errorBox.textContent = 'Enter the 6-digit code from the email.';
      errorBox.hidden = false;
      return;
    }
    finish(input.value);
  });
  dialog.querySelector('.two-step-resend').addEventListener('click', () => finish('resend'));
  dialog.querySelector('.two-step-cancel').addEventListener('click', () => finish(null));
  dialog.addEventListener('cancel', (event) => { event.preventDefault(); finish(null); }); // Escape key
})();
