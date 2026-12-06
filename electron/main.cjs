// Desktop wrapper: opens the built web page (dist/index.html) and connects it to PostgreSQL.
const { app, BrowserWindow, Menu, ipcMain, dialog, shell, safeStorage, nativeTheme, powerMonitor } = require('electron');
const fs = require('fs');
const path = require('path');
const db = require('./db.cjs');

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
    title: `Restaurant IMS ${app.getVersion()}`,
    icon: path.join(__dirname, '..', 'dist', 'icon.png'),
    // Matches the app's light/dark background so the window doesn't flash white in dark mode
    backgroundColor: nativeTheme.shouldUseDarkColors ? '#1f1f1f' : '#fafafa',
    webPreferences: { preload: path.join(__dirname, 'preload.cjs') },
  });
  // Keep the version in the title bar (the page's own <title> would replace it)
  win.on('page-title-updated', (event) => event.preventDefault());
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
});

// ---- requests from the screens -------------------------------------------
const handlers = {
  snapshot: ({ staffId }) => db.api.snapshot(staffId),

  placeOrder: async ({ staffId, customer, items }) => {
    const orderId = await db.api.placeOrder(staffId, customer, items);
    const snapshot = await db.api.snapshot(staffId);
    return { order: snapshot.orders.find((o) => o.id === orderId), db: snapshot };
  },

  updateOrderStatus: async ({ staffId, orderId, status }) => {
    await db.api.updateOrderStatus(staffId, orderId, status);
    return db.api.snapshot(staffId);
  },

  resetDemo: async ({ staffId }) => {
    await db.api.resetDemo(staffId);
    return db.api.snapshot(staffId);
  },

  // Order drafts (receptionists): shared, so a draft can be finished by anyone at the counter
  listDrafts: ({ staffId }) => db.api.listDrafts(staffId),
  saveDraft: ({ staffId, id, customer, items }) => db.api.saveDraft(staffId, id, customer, items),
  deleteDraft: ({ staffId, id }) => db.api.deleteDraft(staffId, id),
};

ipcMain.on('rims:call', async (event, name, args) => {
  try {
    if (!handlers[name]) throw new Error(`Unknown request ${name}`);
    const request = { ...(args || {}) };
    // The staff ID always comes from this window's sign-in, never from the page.
    // A snapshot before sign-in is allowed but contains no orders.
    request.staffId = name === 'snapshot' ? sessions.get(event.sender.id)?.id : loggedInStaffId(event);
    event.returnValue = { ok: true, data: await handlers[name](request) };
  } catch (err) {
    event.returnValue = { ok: false, error: friendlyError(err) };
  }
});

// Sign in with staff ID and password. The window remembers who signed in, and every
// later request uses that staff ID (the page can't pretend to be someone else).
ipcMain.handle('rims:login', async (event, id, password) => {
  sessions.delete(event.sender.id);
  const result = await db.api.login(id, password);
  if (result) sessions.set(event.sender.id, result);
  return result;
});
ipcMain.handle('rims:signup', (_event, { staffId, fullName, role, password } = {}) =>
  db.api.signup(staffId, fullName, role, password));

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
  if (['ECONNREFUSED', 'ENOTFOUND', 'ETIMEDOUT', 'ECONNRESET', 'EAI_AGAIN', '57P01'].includes(err.code) || /timeout/i.test(err.message || '')) {
    return db.isOnline()
      ? 'Could not reach the online database. Check your internet connection and try again. ' +
        'Some college or office Wi-Fi blocks database connections; if this keeps happening there, try a mobile hotspot.'
      : 'Lost connection to the database. Check that PostgreSQL is running.';
  }
  if (/CERT|SELF_SIGNED|SIGNATURE|ALTNAME/.test(err.code || '') || /certificate/i.test(err.message || '')) {
    return 'The online database\'s security certificate could not be verified, so the app did not connect. ' +
      'Some college or office Wi-Fi inspects traffic and causes this; try another network, such as a mobile hotspot.';
  }
  return err.message || String(err);
}

// ---- automatic inventory controller -----------------------------------------
// Every 5 minutes: hot stock from an earlier day, expired cold stock and cold stock
// held 30 days go to the sustainability section. Open windows refresh by themselves.
const CONTROLLER_INTERVAL_MS = 5 * 60 * 1000;
let controllerTimer = null;
function startController() {
  const run = () => {
    if (db.isPaused()) return; // nobody is using this PC; the next run after waking catches up
    db.runController().catch((err) => console.error('Inventory controller:', err.message));
  };
  run();
  if (!controllerTimer) controllerTimer = setInterval(run, CONTROLLER_INTERVAL_MS);
}

// ---- start-up: connect before opening any window ---------------------------
async function connectWithPrompt() {
  for (;;) {
    try {
      await db.connect(app.getPath('userData'), broadcastChange);
      startController();
      startIdleWatch();
      return true;
    } catch (err) {
      const shared = db.getConfig() && db.getConfig().shared;
      const { response } = await dialog.showMessageBox({
        type: 'error',
        title: 'Restaurant IMS',
        message: shared ? 'Could not connect to the shared team database.' : 'Could not connect to the PostgreSQL database.',
        detail: shared
          ? `${friendlyError(err)}\n\nThe shared database is online, so this PC needs an internet connection. ` +
            'If the problem continues, tell the person who set up the database.'
          : `${friendlyError(err)}\n\n` +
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

// ---- pause while nobody is using this PC (online database only) --------------
// An online database (e.g. Neon's free plan) counts the hours it is awake, and an open
// connection keeps it awake. After 20 minutes without keyboard or mouse input the app stops
// listening; the first input afterwards reconnects and refreshes every window.
const IDLE_PAUSE_SECONDS = 20 * 60;
let idleTimer = null;
function startIdleWatch() {
  if (idleTimer || !db.isOnline()) return;
  idleTimer = setInterval(() => {
    const idle = powerMonitor.getSystemIdleTime();
    if (!db.isPaused() && idle >= IDLE_PAUSE_SECONDS) db.pause();
    else if (db.isPaused() && idle < 30) wake();
  }, 15 * 1000);
  const wakeIfPaused = () => { if (db.isPaused()) wake(); };
  powerMonitor.on('resume', wakeIfPaused);
  powerMonitor.on('unlock-screen', wakeIfPaused);
  app.on('browser-window-focus', wakeIfPaused);
}
function wake() {
  db.resume();
  db.runController().catch(() => {});
  broadcastChange();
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
app.on('before-quit', () => { clearInterval(controllerTimer); clearInterval(idleTimer); db.close(); });
