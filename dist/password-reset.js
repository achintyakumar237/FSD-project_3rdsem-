// FRONTEND - "Forgot password?" on the login screen.
// Step 1: staff ID or email -> a 6-digit code is emailed.
// Step 2: code + new password.
(() => {
  if (!window.rims || typeof window.rims.requestPasswordReset !== 'function') return;

  const dialog = document.createElement('dialog');
  dialog.className = 'signup-dialog reset-dialog';
  dialog.setAttribute('aria-labelledby', 'reset-title');
  dialog.innerHTML = `
    <div class="signup-heading">
      <div>
        <p class="signup-eyebrow">ACCOUNT RECOVERY</p>
        <h2 id="reset-title">Reset your password</h2>
        <p class="signup-description reset-intro">Enter your staff ID or the email on your account. We'll email you a 6-digit code.</p>
      </div>
      <button class="signup-close" type="button" aria-label="Close">&times;</button>
    </div>
    <form class="signup-form reset-request">
      <label>Staff ID or email
        <input name="login" autocomplete="username" required>
      </label>
      <p class="signup-error" role="alert" hidden></p>
      <button class="btn primary wide" type="submit">Send code</button>
    </form>
    <form class="signup-form reset-confirm" hidden>
      <label>Code from the email
        <input name="code" inputmode="numeric" autocomplete="one-time-code" maxlength="6" pattern="[0-9]{6}" required>
        <span class="signup-hint">The code expires in 15 minutes. After 5 wrong tries, request a new one.</span>
      </label>
      <label>New password
        <input name="password" type="password" autocomplete="new-password" minlength="8" required>
      </label>
      <label>Confirm new password
        <input name="confirmPassword" type="password" autocomplete="new-password" minlength="8" required>
      </label>
      <p class="signup-error" role="alert" hidden></p>
      <button class="btn primary wide" type="submit">Set new password</button>
      <button class="reset-link reset-again" type="button">Send a new code</button>
    </form>`;
  document.body.append(dialog);

  const requestForm = dialog.querySelector('.reset-request');
  const confirmForm = dialog.querySelector('.reset-confirm');
  const intro = dialog.querySelector('.reset-intro');
  let login = '';

  function showError(form, message) {
    const box = form.querySelector('.signup-error');
    box.textContent = message;
    box.hidden = !message;
  }

  function reset() {
    requestForm.reset(); confirmForm.reset();
    requestForm.hidden = false; confirmForm.hidden = true;
    showError(requestForm, ''); showError(confirmForm, '');
    intro.textContent = "Enter your staff ID or the email on your account. We'll email you a 6-digit code.";
  }

  async function sendCode(button) {
    showError(requestForm, ''); showError(confirmForm, '');
    const label = button.textContent;
    button.disabled = true;
    button.textContent = 'Sending…';
    try {
      const result = await window.rims.requestPasswordReset(login);
      requestForm.hidden = true;
      confirmForm.hidden = false;
      intro.textContent = result && result.demoCode
        ? `Demo mode: no email was sent. The code is ${result.demoCode}.`
        : `If ${login} has an account with an email address, a code has been sent to it.`;
      confirmForm.elements.code.focus();
    } catch (error) {
      showError(requestForm.hidden ? confirmForm : requestForm, error.message || 'Could not send the code.');
    } finally {
      button.disabled = false;
      button.textContent = label;
    }
  }

  requestForm.addEventListener('submit', (event) => {
    event.preventDefault();
    login = requestForm.elements.login.value.trim();
    if (!login) return showError(requestForm, 'Enter your staff ID or email.');
    sendCode(requestForm.querySelector('button[type="submit"]'));
  });

  dialog.querySelector('.reset-again').addEventListener('click', (event) => sendCode(event.currentTarget));

  confirmForm.addEventListener('submit', async (event) => {
    event.preventDefault();
    const code = confirmForm.elements.code.value.trim();
    const password = confirmForm.elements.password.value;
    if (!/^\d{6}$/.test(code)) return showError(confirmForm, 'Enter the 6-digit code from the email.');
    if (password.length < 8) return showError(confirmForm, 'Password must be at least 8 characters.');
    if (password !== confirmForm.elements.confirmPassword.value) return showError(confirmForm, 'Passwords do not match.');
    const submit = confirmForm.querySelector('button[type="submit"]');
    submit.disabled = true;
    submit.textContent = 'Saving…';
    try {
      await window.rims.resetPassword({ login, code, password });
      dialog.close();
      const toast = document.querySelector('.signup-toast');
      if (toast) {
        toast.classList.remove('is-error');
        toast.textContent = 'Password changed. Sign in with your new password.';
        toast.hidden = false;
        setTimeout(() => { toast.hidden = true; }, 7000);
      }
    } catch (error) {
      showError(confirmForm, error.message || 'Could not change the password.');
    } finally {
      submit.disabled = false;
      submit.textContent = 'Set new password';
    }
  });

  dialog.querySelector('.signup-close').addEventListener('click', () => dialog.close());
  dialog.addEventListener('close', reset);
  dialog.addEventListener('click', (event) => { if (event.target === dialog) dialog.close(); });

  function attachLink() {
    const card = document.querySelector('.login-card');
    if (!card || card.querySelector('.reset-open')) return;
    const link = document.createElement('button');
    link.type = 'button';
    link.className = 'reset-link reset-open';
    link.textContent = 'Forgot password?';
    link.addEventListener('click', () => {
      reset();
      const typed = card.querySelector('input[autocomplete="username"]');
      if (typed && typed.value) requestForm.elements.login.value = typed.value;
      dialog.showModal();
      requestForm.elements.login.focus();
    });
    const after = card.querySelector('.signup-open');
    if (after) after.insertAdjacentElement('afterend', link);
    else card.append(link);
  }

  new MutationObserver(attachLink).observe(document.body, { childList: true, subtree: true });
  attachLink();
})();
