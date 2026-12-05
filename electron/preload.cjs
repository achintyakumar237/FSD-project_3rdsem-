// Bridge between the React screens and the main process (which talks to PostgreSQL).
// Only these functions are exposed to the page - it gets no direct database access.
const { contextBridge, ipcRenderer } = require('electron');

let sessionUser = null;
let rememberPassword = false;
let twoStepHandler = null; // set by dist/two-step.js: asks the person for the emailed code

// Always start at the login screen. The React screens keep the last login in
// localStorage, but sessionUser above starts empty on every launch or reload,
// so a restored login would not know it belongs to an inventory manager and
// would open the kitchen board instead. Clearing it keeps the two in step.
try {
  window.localStorage.removeItem('rims.session.v1');
} catch {
  // storage not available yet: nothing to clear
}
// A new page means nobody is logged in to this window yet.
ipcRenderer.send('rims:session:reset');

// Electron puts "Error invoking remote method '...': error: " in front of every
// backend error. Remove it so people only see the message itself.
async function invoke(channel, ...args) {
  try {
    return await ipcRenderer.invoke(channel, ...args);
  } catch (error) {
    const message = String((error && error.message) || error)
      .replace(/^Error invoking remote method '[^']*': (?:[A-Za-z]*Error: |error: )?/, '');
    throw new Error(message);
  }
}

contextBridge.exposeInMainWorld('rims', {
  // Synchronous on purpose: the existing screens expect data back immediately.
  // Returns { ok: true, data } or { ok: false, error }.
  call: (name, args) => ipcRenderer.sendSync('rims:call', name, args),
  login: async (id, password) => {
    sessionUser = null;
    let result = await invoke('rims:login', id, password);
    // Inventory manager: ask for the emailed code before finishing the login.
    let lastError = '';
    while (result && result.twoFactor) {
      if (!twoStepHandler) throw new Error('The sign-in code screen did not load. Restart the app.');
      const answer = await twoStepHandler({ email: result.twoFactor.email, demoCode: result.twoFactor.demoCode, error: lastError });
      if (!answer) {
        ipcRenderer.send('rims:login:cancel');
        throw new Error('Sign-in cancelled.');
      }
      if (answer === 'resend') {
        lastError = '';
        result = await invoke('rims:login', id, password);
        continue;
      }
      try {
        result = await invoke('rims:login:verify', String(answer));
        lastError = '';
      } catch (error) {
        lastError = error.message;
        if (/expired|Too many/.test(lastError)) {
          ipcRenderer.send('rims:login:cancel');
          throw error;
        }
      }
    }
    sessionUser = result;
    if (sessionUser) {
      try {
        if (rememberPassword) {
          await invoke('rims:remembered-login:save', { staffId: id, password });
        }
      } catch (error) {
        ipcRenderer.send(
          'rims:remembered-login:report-error',
          error.message || 'Could not update remembered sign-in information.'
        );
      }
    }
    return sessionUser && sessionUser.role === 'manager'
      ? { ...sessionUser, role: 'kitchen' }
      : sessionUser;
  },
  // dist/two-step.js registers the dialog that collects the emailed code.
  // handler({ email, error }) resolves to the code, 'resend', or null to cancel.
  onTwoStepCode: (handler) => { twoStepHandler = handler; },
  // Inventory manager requests (see MANAGER_REQUESTS in electron/db.cjs)
  manager: (name, args) => invoke('rims:manager', name, args),
  emailSettings: {
    get: () => invoke('rims:email-settings:get'),
    save: (form) => invoke('rims:email-settings:save', form),
    test: (form) => invoke('rims:email-settings:test', form),
    connectGmail: () => invoke('rims:gmail:connect'),
    disconnectGmail: () => invoke('rims:gmail:disconnect'),
  },
  getRememberedLogin: () => invoke('rims:remembered-login:get'),
  setRememberPassword: async (enabled) => {
    rememberPassword = Boolean(enabled);
    if (rememberPassword) {
      try {
        await invoke('rims:remembered-login:check');
      } catch (error) {
        rememberPassword = false;
        throw error;
      }
    } else {
      await invoke('rims:remembered-login:clear');
    }
  },
  onRememberPasswordError: (callback) => {
    const listener = (_event, message) => callback(message);
    ipcRenderer.on('rims:remembered-login:error', listener);
    return () => ipcRenderer.removeListener('rims:remembered-login:error', listener);
  },
  getSessionUser: () => sessionUser,
  signup: (staff) => invoke('rims:signup', staff),
  requestPasswordReset: (login) => invoke('rims:password-reset:request', { login }),
  resetPassword: (details) => invoke('rims:password-reset:confirm', details),
  inventoryManagerSnapshot: (staffId) =>
    invoke('rims:inventory-manager:snapshot', staffId),
  updateInventory: (staff) => invoke('rims:inventory-manager:update', staff),
  onChanged: (callback) => {
    const listener = () => callback();
    ipcRenderer.on('rims:changed', listener);
    return () => ipcRenderer.removeListener('rims:changed', listener);
  },
});
