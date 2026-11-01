// Desktop wrapper: opens the built web page (dist/index.html) in its own window.
const { app, BrowserWindow, Menu } = require('electron');
const path = require('path');

function createWindow() {
  const win = new BrowserWindow({ width: 1280, height: 820, title: 'Restaurant IMS' });
  win.loadFile(path.join(__dirname, '..', 'dist', 'index.html'));
}

// "New Window" (Ctrl+N) lets you log in as Receptionist in one window and
// Kitchen Staff in another; orders sync live between them.
Menu.setApplicationMenu(Menu.buildFromTemplate([
  { label: 'File', submenu: [
    { label: 'New Window', accelerator: 'CmdOrCtrl+N', click: createWindow },
    { role: 'close' },
    { role: 'quit' },
  ] },
  { label: 'View', submenu: [{ role: 'reload' }, { role: 'togglefullscreen' }, { role: 'resetZoom' }, { role: 'zoomIn' }, { role: 'zoomOut' }] },
]));

app.whenReady().then(createWindow);
app.on('window-all-closed', () => { if (process.platform !== 'darwin') app.quit(); });
app.on('activate', () => { if (BrowserWindow.getAllWindows().length === 0) createWindow(); });
