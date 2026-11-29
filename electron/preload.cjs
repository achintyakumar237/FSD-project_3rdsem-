// Bridge between the React screens and the main process (which talks to PostgreSQL).
// Only these functions are exposed to the page - it gets no direct database access.
const { contextBridge, ipcRenderer } = require('electron');

contextBridge.exposeInMainWorld('rims', {
  // Synchronous on purpose: the existing screens expect data back immediately.
  // Returns { ok: true, data } or { ok: false, error }.
  call: (name, args) => ipcRenderer.sendSync('rims:call', name, args),
  login: (id, password) => ipcRenderer.invoke('rims:login', id, password),
  onChanged: (callback) => {
    const listener = () => callback();
    ipcRenderer.on('rims:changed', listener);
    return () => ipcRenderer.removeListener('rims:changed', listener);
  },
});
