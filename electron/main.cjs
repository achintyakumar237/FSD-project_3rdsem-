// Desktop wrapper: opens the built web page (dist/index.html) and connects it to PostgreSQL.
const { app, BrowserWindow, Menu, ipcMain, dialog, shell, safeStorage } = require('electron');
const fs = require('fs');
const path = require('path');
const db = require('./db.cjs');
const { sendCode, sendTest, isConfigured, smtpConfigured } = require('./mailer.cjs');
const gmail = require('./google-mail.cjs');

function rememberedLoginPath() {
  return path.join(app.getPath('userData'), 'remembered-login.json');
}

function requireSecureStorage() {
  if (!safeStorage.isEncryptionAvailable()) {
    throw new Error('Windows secure password storage is unavailable on this device.');
  }
}

function getRememberedLogin() {
  const file = rememberedLoginPath();
  if (!fs.existsSync(file)) return null;
  requireSecureStorage();

  const saved = JSON.parse(fs.readFileSync(file, 'utf8'));
  if (!saved || typeof saved.staffId !== 'string' ||
      typeof saved.encryptedPassword !== 'string' || !saved.encryptedPassword) {
    throw new Error('Saved sign-in information is invalid. Uncheck Remember password to clear it.');
  }

  return {
    staffId: saved.staffId,
    password: safeStorage.decryptString(Buffer.from(saved.encryptedPassword, 'base64')),
  };
}

function saveRememberedLogin({ staffId, password } = {}) {
  requireSecureStorage();
  if (typeof staffId !== 'string' || !staffId.trim() ||
      typeof password !== 'string' || !password) {
    throw new Error('A Staff ID and password are required to remember this login.');
  }

  const saved = {
    staffId: staffId.trim(),
    encryptedPassword: safeStorage.encryptString(password).toString('base64'),
  };
  fs.writeFileSync(rememberedLoginPath(), JSON.stringify(saved), { encoding: 'utf8', mode: 0o600 });
}

function clearRememberedLogin() {
  const file = rememberedLoginPath();
  if (fs.existsSync(file)) fs.unlinkSync(file);
}

function createWindow() {
  const win = new BrowserWindow({
    width: 1280,
    height: 820,
    title: 'Restaurant IMS',
    webPreferences: { preload: path.join(__dirname, 'preload.cjs') },
  });
  win.loadFile(path.join(__dirname, '..', 'dist', 'index.html'));
}

// Tell every window to reload its data (fired by PostgreSQL NOTIFY).
function broadcastChange() {
  for (const win of BrowserWindow.getAllWindows()) win.webContents.send('rims:changed');
}

// ---- who is logged in to each window ---------------------------------------
// The backend remembers the user each window logged in as, and uses that ID for
// every action, instead of trusting a staff ID sent by the page.
const sessions = new Map(); // webContents id -> { id, name, role }

function loggedInStaffId(event) {
  const user = sessions.get(event.sender.id);
  if (!user) throw new Error('Your session has ended. Sign in again.');
  return user.id;
}

ipcMain.on('rims:session:reset', (event) => {
  sessions.delete(event.sender.id);
  if (typeof pendingCodes !== 'undefined') pendingCodes.delete(event.sender.id);
});

// ---- requests from the screens -------------------------------------------
const handlers = {
  snapshot: () => db.api.snapshot(),

  placeOrder: async ({ staffId, customer, items }) => {
    const orderId = await db.api.placeOrder(staffId, customer, items);
    const snapshot = await db.api.snapshot();
    return { order: snapshot.orders.find((o) => o.id === orderId), db: snapshot };
  },

  updateOrderStatus: async ({ staffId, orderId, status }) => {
    await db.api.updateOrderStatus(staffId, orderId, status);
    return db.api.snapshot();
  },

  resetDemo: async ({ staffId }) => {
    await db.api.resetDemo(staffId);
    return db.api.snapshot();
  },
};

ipcMain.on('rims:call', async (event, name, args) => {
  try {
    if (!handlers[name]) throw new Error(`Unknown request ${name}`);
    const request = { ...(args || {}) };
    if (name !== 'snapshot') request.staffId = loggedInStaffId(event);
    event.returnValue = { ok: true, data: await handlers[name](request) };
  } catch (err) {
    event.returnValue = { ok: false, error: friendlyError(err) };
  }
});

// Inventory managers get a second step: a code is emailed and must be entered.
// The code and its ID stay here in the backend; the page only learns where it was sent.
const pendingCodes = new Map(); // webContents id -> challenge ID waiting for its code

function maskEmail(email) {
  const [name, domain] = String(email).split('@');
  return `${name.slice(0, 2)}${'*'.repeat(Math.max(1, name.length - 2))}@${domain}`;
}

ipcMain.handle('rims:login', async (event, id, password) => {
  sessions.delete(event.sender.id);
  pendingCodes.delete(event.sender.id);
  const result = await db.api.login(id, password);
  if (result && result.twoFactor) {
    const { challengeId, email, name, code } = result.twoFactor;
    const config = db.getConfig();
    if (!isConfigured(config) && !config.showCodesWithoutEmail) {
      // Email isn't set up yet, so a code can't be delivered. Let the manager in (so they can
      // set up email); the dashboard shows a warning until it is.
      const user = await db.api.verifyLoginCode(challengeId, code);
      if (user && !user.error) sessions.set(event.sender.id, user);
      return user;
    }
    const sent = await sendCode(config, { to: email, name, code, purpose: 'login_2fa' });
    pendingCodes.set(event.sender.id, challengeId);
    return { twoFactor: { email: maskEmail(email), demoCode: sent.demoCode } };
  }
  if (result) sessions.set(event.sender.id, result);
  return result;
});
ipcMain.handle('rims:login:verify', async (event, code) => {
  const challengeId = pendingCodes.get(event.sender.id);
  if (!challengeId) throw new Error('This code has expired. Sign in again to get a new one.');
  const result = await db.api.verifyLoginCode(challengeId, String(code || ''));
  if (result && result.error) throw new Error(result.error);
  pendingCodes.delete(event.sender.id);
  sessions.set(event.sender.id, result);
  return result;
});
ipcMain.on('rims:login:cancel', (event) => { pendingCodes.delete(event.sender.id); });
ipcMain.handle('rims:signup', (_event, { staffId, fullName, role, password, email } = {}) =>
  db.api.signup(staffId, fullName, role, password, email));

// Forgot password: email a 6-digit code, then set a new password with it.
// The answer is the same whether or not the account exists, so the form can't be
// used to find out which staff IDs or emails are registered.
ipcMain.handle('rims:password-reset:request', async (_event, { login } = {}) => {
  const result = await db.api.requestPasswordReset(String(login || ''));
  if (result) {
    const sent = await sendCode(db.getConfig(), { to: result.email, name: result.name, code: result.code, purpose: 'password_reset' });
    if (sent.demoCode) return { sent: true, demoCode: sent.demoCode };
  }
  return { sent: true };
});
// Email settings: only a signed-in inventory manager can see or change them
function requireManager(event) {
  const user = sessions.get(event.sender.id);
  if (!user) throw new Error('Your session has ended. Sign in again.');
  if (user.role !== 'manager') throw new Error('Only an inventory manager can do this.');
  return user;
}
function readSmtpForm(form = {}, current = {}) {
  const port = Number(form.port) || 465;
  const smtp = {
    host: String(form.host || '').trim(),
    port,
    secure: port === 465, // 465 is encrypted from the start; other ports switch to TLS with STARTTLS
    user: String(form.user || '').trim(),
    from: String(form.from || '').trim(),
    pass: '',
    passEncrypted: current.passEncrypted || '',
  };
  if (form.pass) {
    if (safeStorage.isEncryptionAvailable()) {
      smtp.passEncrypted = safeStorage.encryptString(String(form.pass)).toString('base64');
    } else {
      smtp.pass = String(form.pass);
      smtp.passEncrypted = '';
    }
  } else if (current.pass) {
    smtp.pass = current.pass;
  }
  if (smtp.host && !/^[a-z0-9.-]+$/i.test(smtp.host)) throw new Error('Enter the server name only, for example smtp.gmail.com.');
  if (smtp.from && !/^[^@\s<>]+@[^@\s<>]+\.[^@\s<>]+$/.test(smtp.from)) throw new Error('Enter the email address codes are sent from.');
  if (!smtp.user) smtp.user = smtp.from;
  return smtp;
}
ipcMain.handle('rims:email-settings:get', (event) => {
  requireManager(event);
  const config = db.getConfig();
  const { smtp, gmail: g, showCodesWithoutEmail } = config;
  return {
    host: smtp.host, port: smtp.port, user: smtp.user, from: smtp.from,
    hasPassword: Boolean(smtp.pass || smtp.passEncrypted),
    smtpConfigured: smtpConfigured(smtp),
    gmailEmail: g.email || '',
    googleAvailable: Boolean(gmail.clientSettings(config).clientId),
    configured: isConfigured(config), demoMode: Boolean(showCodesWithoutEmail),
  };
});
ipcMain.handle('rims:email-settings:save', (event, form) => {
  requireManager(event);
  db.saveSmtp(readSmtpForm(form, db.getConfig().smtp));
  return { ok: true };
});
// Test email: through the connected Gmail (mode "gmail"), or through the SMTP details in the form
ipcMain.handle('rims:email-settings:test', async (event, form = {}) => {
  const user = requireManager(event);
  const config = db.getConfig();
  if (form.mode === 'gmail') {
    if (!config.gmail.email) throw new Error('Connect Gmail first.');
    const to = String(form.to || '').trim() || config.gmail.email;
    await sendTest(config, to);
    return { sentTo: to };
  }
  const smtp = readSmtpForm(form, config.smtp);
  const to = String(form.to || '').trim() || smtp.from || smtp.user || user.email;
  await sendTest({ ...config, gmail: {}, smtp }, to);
  return { sentTo: to };
});
// Connect Gmail: opens Google's sign-in in the browser; the token is kept encrypted on this computer
let gmailConnecting = false;
ipcMain.handle('rims:gmail:connect', async (event) => {
  requireManager(event);
  if (gmailConnecting) throw new Error('Google sign-in is already open in your browser. Finish it there, or wait 5 minutes and try again.');
  gmailConnecting = true;
  try {
    const { email, refreshToken } = await gmail.connect(db.getConfig(), (url) => shell.openExternal(url));
    if (!safeStorage.isEncryptionAvailable()) throw new Error('Windows secure storage is not available, so the Gmail connection cannot be saved safely.');
    const old = db.getConfig().gmail;
    db.saveConfigPart('gmail', { email, refreshTokenEncrypted: safeStorage.encryptString(refreshToken).toString('base64') });
    if (old.refreshTokenEncrypted && old.email && old.email !== email) {
      try { gmail.revoke(safeStorage.decryptString(Buffer.from(old.refreshTokenEncrypted, 'base64'))); } catch { /* ignore */ }
    }
    return { email };
  } finally {
    gmailConnecting = false;
  }
});
ipcMain.handle('rims:gmail:disconnect', async (event) => {
  requireManager(event);
  const old = db.getConfig().gmail;
  db.saveConfigPart('gmail', { email: '', refreshTokenEncrypted: '' });
  if (old.refreshTokenEncrypted) {
    try { await gmail.revoke(safeStorage.decryptString(Buffer.from(old.refreshTokenEncrypted, 'base64'))); } catch { /* ignore */ }
  }
  return { ok: true };
});
ipcMain.handle('rims:password-reset:confirm', async (_event, { login, code, password } = {}) => {
  const result = await db.api.resetPassword(String(login || ''), String(code || ''), String(password || ''));
  if (result && result.error) throw new Error(result.error);
  return { ok: true };
});
ipcMain.handle('rims:inventory-manager:snapshot', (event) =>
  db.api.inventoryManagerSnapshot(loggedInStaffId(event)));
ipcMain.handle('rims:inventory-manager:update', (event, { itemId, quantity } = {}) =>
  db.api.updateInventory(loggedInStaffId(event), itemId, quantity));
// Inventory manager screens: one channel, limited to the requests listed in db.cjs
ipcMain.handle('rims:manager', (event, name, args) =>
  db.managerRequest(String(name), loggedInStaffId(event), args || {}));
ipcMain.handle('rims:remembered-login:get', () => getRememberedLogin());
ipcMain.handle('rims:remembered-login:check', () => requireSecureStorage());
ipcMain.handle('rims:remembered-login:save', (_event, credentials) => saveRememberedLogin(credentials));
ipcMain.handle('rims:remembered-login:clear', () => clearRememberedLogin());
ipcMain.on('rims:remembered-login:report-error', (event, message) => {
  event.sender.send('rims:remembered-login:error', String(message || 'Could not update remembered sign-in information.'));
});

function friendlyError(err) {
  if (['ECONNREFUSED', 'ENOTFOUND', 'ETIMEDOUT', '57P01'].includes(err.code)) {
    return 'Lost connection to the database. Check that PostgreSQL is running.';
  }
  return err.message || String(err);
}

// ---- automatic inventory controller -----------------------------------------
// Every 5 minutes: hot stock from an earlier day, expired cold stock and cold stock
// held 30 days go to the sustainability section. Open windows refresh by themselves.
const CONTROLLER_INTERVAL_MS = 5 * 60 * 1000;
let controllerTimer = null;
function startController() {
  const run = () => db.runController().catch((err) => console.error('Inventory controller:', err.message));
  run();
  if (!controllerTimer) controllerTimer = setInterval(run, CONTROLLER_INTERVAL_MS);
}

// ---- start-up: connect before opening any window ---------------------------
async function connectWithPrompt() {
  for (;;) {
    try {
      await db.connect(app.getPath('userData'), broadcastChange);
      startController();
      return true;
    } catch (err) {
      const { response } = await dialog.showMessageBox({
        type: 'error',
        title: 'Restaurant IMS',
        message: 'Could not connect to the PostgreSQL database.',
        detail:
          `${friendlyError(err)}\n\n` +
          'Check that PostgreSQL is running, that database/schema.sql has been run, and that ' +
          'the settings in this file are correct:\n' + db.getConfigPath(),
        buttons: ['Retry', 'Open settings file', 'Quit'],
        defaultId: 0,
        cancelId: 2,
      });
      if (response === 1) {
        await shell.openPath(db.getConfigPath());
        await dialog.showMessageBox({ message: 'Save the settings file, then click OK to retry.' });
      } else if (response === 2) {
        return false;
      }
    }
  }
}

// "New Window" (Ctrl+N) lets you log in as Receptionist in one window and
// Kitchen Staff in another; orders sync live between them (and between PCs).
Menu.setApplicationMenu(Menu.buildFromTemplate([
  { label: 'File', submenu: [
    { label: 'New Window', accelerator: 'CmdOrCtrl+N', click: createWindow },
    { label: 'Database Settings…', click: () => shell.openPath(db.getConfigPath()) },
    { role: 'close' },
    { role: 'quit' },
  ] },
  { label: 'View', submenu: [{ role: 'reload' }, { role: 'togglefullscreen' }, { role: 'resetZoom' }, { role: 'zoomIn' }, { role: 'zoomOut' }] },
]));

app.whenReady().then(async () => {
  if (await connectWithPrompt()) createWindow();
  else app.quit();
});
app.on('window-all-closed', () => { if (process.platform !== 'darwin') app.quit(); });
app.on('activate', () => { if (BrowserWindow.getAllWindows().length === 0) createWindow(); });
app.on('before-quit', () => { clearInterval(controllerTimer); db.close(); });
