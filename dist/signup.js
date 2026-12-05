(() => {
  const dialog = document.createElement('dialog');
  dialog.className = 'signup-dialog';
  dialog.setAttribute('aria-labelledby', 'signup-title');
  dialog.innerHTML = `
    <div class="signup-heading">
      <div>
        <p class="signup-eyebrow">STAFF ACCESS</p>
        <h2 id="signup-title">Create your account</h2>
        <p class="signup-description">Register as a receptionist, kitchen staff member, or initial inventory manager.</p>
      </div>
      <button class="signup-close" type="button" aria-label="Close sign up">&times;</button>
    </div>
    <form class="signup-form">
      <label>Full name
        <input name="fullName" autocomplete="name" maxlength="100" required>
      </label>
      <label>Staff ID
        <input name="staffId" autocomplete="username" minlength="3" maxlength="10"
          pattern="[A-Za-z][A-Za-z0-9]{2,9}" placeholder="e.g. REC002" required>
        <span class="signup-hint">3-10 letters or numbers; must start with a letter.</span>
      </label>
      <label>Email
        <input name="email" type="email" autocomplete="email" maxlength="254" required>
        <span class="signup-hint">Used to send you a code if you forget your password.</span>
      </label>
      <label>Role
        <select name="role" aria-describedby="signup-role-hint" required>
          <option value="receptionist">Receptionist</option>
          <option value="kitchen">Kitchen Staff</option>
          <option value="manager">Inventory Manager</option>
        </select>
        <span class="signup-hint" id="signup-role-hint">The first Inventory Manager can sign in at once. Later Inventory Manager accounts must be approved by an existing manager.</span>
      </label>
      <label>Password
        <input name="password" type="password" autocomplete="new-password" minlength="8" required>
      </label>
      <label>Confirm password
        <input name="confirmPassword" type="password" autocomplete="new-password" minlength="8" required>
      </label>
      <p class="signup-error" role="alert" hidden></p>
      <button class="btn primary wide" type="submit">Create account</button>
    </form>`;
  document.body.append(dialog);

  const form = dialog.querySelector('.signup-form');
  const error = dialog.querySelector('.signup-error');
  const closeButton = dialog.querySelector('.signup-close');
  const toast = document.createElement('div');
  toast.className = 'signup-toast';
  toast.setAttribute('role', 'status');
  toast.setAttribute('aria-live', 'polite');
  toast.hidden = true;
  document.body.append(toast);
  let toastTimer = null;
  let rememberEnabled = false;
  let rememberRestoreStarted = false;

  function resetDialog() {
    form.reset();
    form.hidden = false;
    error.hidden = true;
    error.textContent = '';
  }

  function attachPasswordToggle(input) {
    const label = input.closest('label');
    if (!label) return;
    if (input.dataset.passwordToggleAttached === 'true' &&
        input.nextElementSibling?.classList.contains('password-toggle')) return;

    input.dataset.passwordToggleAttached = 'true';
    label.classList.add('password-toggle-label');
    const toggle = document.createElement('button');
    toggle.className = 'password-toggle';
    toggle.type = 'button';
    toggle.setAttribute('aria-label', 'Show password');
    toggle.setAttribute('aria-pressed', 'false');
    toggle.innerHTML = '<svg viewBox="0 0 24 24" aria-hidden="true" focusable="false"><path d="M2 12s3.5-7 10-7 10 7 10 7-3.5 7-10 7-10-7-10-7Z"></path><circle cx="12" cy="12" r="3"></circle></svg>';
    toggle.addEventListener('click', (event) => {
      event.preventDefault();
      event.stopPropagation();
      // A password filled in from "Remember password" can't be revealed, so a
      // saved password isn't shown to whoever uses this computer next.
      if (input.dataset.remembered === 'true') {
        input.focus();
        return;
      }
      const visible = input.type === 'password';
      input.type = visible ? 'text' : 'password';
      toggle.setAttribute('aria-label', visible ? 'Hide password' : 'Show password');
      toggle.setAttribute('aria-pressed', String(visible));
      toggle.innerHTML = visible
        ? '<svg viewBox="0 0 24 24" aria-hidden="true" focusable="false"><path d="m3 3 18 18"></path><path d="M10.6 10.6a2 2 0 0 0 2.8 2.8"></path><path d="M9.9 5.2A10.7 10.7 0 0 1 12 5c6.5 0 10 7 10 7a15.7 15.7 0 0 1-3.2 4.1"></path><path d="M6.2 6.2C3.5 8 2 12 2 12s3.5 7 10 7a10.5 10.5 0 0 0 3.1-.5"></path></svg>'
        : '<svg viewBox="0 0 24 24" aria-hidden="true" focusable="false"><path d="M2 12s3.5-7 10-7 10 7 10 7-3.5 7-10 7-10-7-10-7Z"></path><circle cx="12" cy="12" r="3"></circle></svg>';
      input.focus();
    });
    input.insertAdjacentElement('afterend', toggle);
    const positionToggle = () => {
      toggle.style.top = `${input.offsetTop + (input.offsetHeight - toggle.offsetHeight) / 2}px`;
    };
    positionToggle();
    window.addEventListener('resize', positionToggle);
  }

  function positionPasswordToggles(container) {
    container.querySelectorAll('input[data-password-toggle-attached="true"]').forEach((input) => {
      const toggle = input.nextElementSibling;
      if (toggle && toggle.classList.contains('password-toggle')) {
        toggle.style.top = `${input.offsetTop + (input.offsetHeight - toggle.offsetHeight) / 2}px`;
      }
    });
  }

  dialog.querySelectorAll('input[type="password"]').forEach(attachPasswordToggle);

  function showCreatedToast(staffId, pending) {
    if (toastTimer) window.clearTimeout(toastTimer);
    toast.classList.remove('is-error');
    toast.textContent = pending
      ? `Account ${staffId} created. An inventory manager must approve it before you can sign in.`
      : `Account created. You can sign in as ${staffId}.`;
    toast.hidden = false;
    toastTimer = window.setTimeout(() => {
      toast.hidden = true;
      toastTimer = null;
    }, 7000);
  }

  function showRememberMessage(card, message, isError) {
    let status = card.querySelector('.remember-password-message');
    if (!status) {
      status = document.createElement('p');
      status.className = 'remember-password-message';
      status.setAttribute('role', 'status');
      status.setAttribute('aria-live', 'polite');
      const option = card.querySelector('.remember-password-option');
      if (option) option.insertAdjacentElement('afterend', status);
      else card.append(status);
    }
    status.setAttribute('role', isError ? 'alert' : 'status');
    status.setAttribute('aria-live', isError ? 'assertive' : 'polite');
    status.textContent = message;
    status.classList.toggle('is-error', Boolean(isError));
    status.hidden = !message;
  }

  function setReactInputValue(input, value) {
    const descriptor = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value');
    if (descriptor && descriptor.set) descriptor.set.call(input, value);
    else input.value = value;
    input.dispatchEvent(new Event('input', { bubbles: true }));
    input.dispatchEvent(new Event('change', { bubbles: true }));
  }

  async function restoreRememberedLogin(card) {
    if (rememberRestoreStarted || !window.rims ||
        typeof window.rims.getRememberedLogin !== 'function') return;
    rememberRestoreStarted = true;
    try {
      const saved = await window.rims.getRememberedLogin();
      if (!saved) return;
      const loginId = card.querySelector('input[autocomplete="username"]');
      const loginPassword = card.querySelector('input[autocomplete="current-password"]');
      if (loginId && loginPassword && !loginId.value && !loginPassword.value) {
        setReactInputValue(loginId, saved.staffId);
        setReactInputValue(loginPassword, saved.password);
        loginPassword.dataset.remembered = 'true';
        const forget = () => {
          delete loginPassword.dataset.remembered;
          loginPassword.removeEventListener('input', forget);
        };
        loginPassword.addEventListener('input', (event) => { if (event.isTrusted) forget(); });
      }
      rememberEnabled = true;
      const checkbox = card.querySelector('.remember-password-option input');
      if (checkbox) checkbox.checked = true;
      await window.rims.setRememberPassword(true);
    } catch (error) {
      rememberEnabled = false;
      const checkbox = card.querySelector('.remember-password-option input');
      if (checkbox) checkbox.checked = false;
      showRememberMessage(card, error.message || 'Could not load saved sign-in information.', true);
    }
  }

  // The sign-in button has no type attribute (it submits by default), so match that too.
  function findSignInButton(card) {
    return card.querySelector('button[type="submit"]') ||
      card.querySelector('button:not([type]):not(.password-toggle)');
  }

  function attachRememberOption(card) {
    let option = card.querySelector('.remember-password-option');
    if (!option) {
      option = document.createElement('label');
      option.className = 'remember-password-option';
      const checkbox = document.createElement('input');
      checkbox.type = 'checkbox';
      checkbox.name = 'rememberPassword';
      checkbox.checked = rememberEnabled;
      option.append(checkbox, document.createTextNode(' Remember password'));
      const signInButton = findSignInButton(card);
      if (signInButton) signInButton.insertAdjacentElement('beforebegin', option);
      else card.append(option);

      checkbox.addEventListener('change', async () => {
        const requested = checkbox.checked;
        checkbox.disabled = true;
        try {
          await window.rims.setRememberPassword(requested);
          rememberEnabled = requested;
          showRememberMessage(
            card,
            requested
              ? 'Password will be saved securely after a successful sign-in.'
              : 'Remembered password cleared from this device.',
            false
          );
        } catch (error) {
          checkbox.checked = rememberEnabled;
          showRememberMessage(card, error.message || 'Could not update password-saving settings.', true);
        } finally {
          checkbox.disabled = false;
        }
      });
    } else {
      option.querySelector('input').checked = rememberEnabled;
    }

    restoreRememberedLogin(card);
  }

  function showRememberPasswordError(message) {
    const card = document.querySelector('.login-card');
    if (card) {
      showRememberMessage(card, message, true);
      return;
    }
    if (toastTimer) window.clearTimeout(toastTimer);
    toast.classList.add('is-error');
    toast.textContent = `Could not remember password: ${message}`;
    toast.hidden = false;
    toastTimer = window.setTimeout(() => {
      toast.hidden = true;
      toastTimer = null;
      toast.classList.remove('is-error');
    }, 7000);
  }

  if (window.rims && typeof window.rims.onRememberPasswordError === 'function') {
    window.rims.onRememberPasswordError(showRememberPasswordError);
  }

  closeButton.addEventListener('click', () => dialog.close());
  dialog.addEventListener('close', resetDialog);
  dialog.addEventListener('click', (event) => {
    if (event.target === dialog) dialog.close();
  });

  form.addEventListener('submit', async (event) => {
    event.preventDefault();
    error.hidden = true;
    const values = new FormData(form);
    const password = values.get('password');
    if (password !== values.get('confirmPassword')) {
      error.textContent = 'Passwords do not match.';
      error.hidden = false;
      return;
    }

    const submit = form.querySelector('button[type="submit"]');
    submit.disabled = true;
    submit.textContent = 'Creating account…';
    try {
      const staff = await window.rims.signup({
        staffId: values.get('staffId').trim().toUpperCase(),
        fullName: values.get('fullName').trim(),
        role: values.get('role'),
        password,
        email: values.get('email').trim(),
      });
      const loginCard = document.querySelector('.login-card');
      const loginId = loginCard &&
        (loginCard.querySelector('input[autocomplete="username"]') ||
         loginCard.querySelector('input[type="text"], input:not([type])'));
      const loginPassword = loginCard && loginCard.querySelector('input[autocomplete="current-password"]');
      if (loginId) setReactInputValue(loginId, staff.id);
      dialog.close();
      showCreatedToast(staff.id, staff.status === 'pending');
      if (loginPassword) window.requestAnimationFrame(() => loginPassword.focus());
    } catch (err) {
      const message = String(err.message || '');
      const normalizedMessage = message.toLowerCase();
      if (normalizedMessage.includes('account with this email already exists')) {
        error.textContent = 'An account with this email already exists. Use Forgot password to reset it.';
      } else if (normalizedMessage.includes('inventory manager account already exists')) {
        error.textContent = 'An inventory manager already exists. Contact the administrator to add another.';
      } else if (normalizedMessage.includes('already registered') ||
          normalizedMessage.includes('already exists') ||
          normalizedMessage.includes('duplicate key')) {
        error.textContent = 'This staff ID already exists. Please choose another one.';
      } else if (message.includes('rims.api_signup')) {
        error.textContent = 'Database setup is incomplete. Ask the administrator to run database/migrations/001_staff_signup.sql.';
      } else {
        error.textContent = message || 'Could not create the account. Please try again.';
      }
      error.hidden = false;
    } finally {
      submit.disabled = false;
      submit.textContent = 'Create account';
    }
  });

  function attachSignupButton() {
    const card = document.querySelector('.login-card');
    if (!card) return;

    card.querySelectorAll('input[type="password"], input[autocomplete="current-password"]')
      .forEach(attachPasswordToggle);
    attachRememberOption(card);
    if (card.querySelector('.signup-open')) return;

    const demoAccounts = card.querySelector('.demo');
    if (demoAccounts) demoAccounts.remove();

    const button = document.createElement('button');
    button.className = 'btn wide signup-open';
    button.type = 'button';
    button.textContent = 'Sign Up';
    button.addEventListener('click', () => {
      if (toastTimer) window.clearTimeout(toastTimer);
      toastTimer = null;
      toast.hidden = true;
      resetDialog();
      dialog.showModal();
      window.requestAnimationFrame(() => positionPasswordToggles(dialog));
      form.querySelector('[name="fullName"]').focus();
    });

    const signInButton = findSignInButton(card);
    if (signInButton) signInButton.insertAdjacentElement('afterend', button);
    else card.append(button);
  }

  new MutationObserver(attachSignupButton).observe(document.body, {
    childList: true,
    subtree: true,
  });
  attachSignupButton();
})();
