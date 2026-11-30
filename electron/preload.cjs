// Bridge between the React screens and the main process (which talks to PostgreSQL).
// Only these functions are exposed to the page - it gets no direct database access.
const { contextBridge, ipcRenderer } = require('electron');

let sessionUser = null;
let rememberPassword = false;

contextBridge.exposeInMainWorld('rims', {
  // Synchronous on purpose: the existing screens expect data back immediately.
  // Returns { ok: true, data } or { ok: false, error }.
  call: (name, args) => ipcRenderer.sendSync('rims:call', name, args),
  login: async (id, password) => {
    sessionUser = await ipcRenderer.invoke('rims:login', id, password);
    if (sessionUser) {
      try {
        if (rememberPassword) {
          await ipcRenderer.invoke('rims:remembered-login:save', { staffId: id, password });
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
  getRememberedLogin: () => ipcRenderer.invoke('rims:remembered-login:get'),
  setRememberPassword: async (enabled) => {
    rememberPassword = Boolean(enabled);
    if (rememberPassword) {
      try {
        await ipcRenderer.invoke('rims:remembered-login:check');
      } catch (error) {
        rememberPassword = false;
        throw error;
      }
    } else {
      await ipcRenderer.invoke('rims:remembered-login:clear');
    }
  },
  onRememberPasswordError: (callback) => {
    const listener = (_event, message) => callback(message);
    ipcRenderer.on('rims:remembered-login:error', listener);
    return () => ipcRenderer.removeListener('rims:remembered-login:error', listener);
  },
  getSessionUser: () => sessionUser,
  signup: (staff) => ipcRenderer.invoke('rims:signup', staff),
  inventoryManagerSnapshot: (staffId) =>
    ipcRenderer.invoke('rims:inventory-manager:snapshot', staffId),
  updateInventory: (staff) => ipcRenderer.invoke('rims:inventory-manager:update', staff),
  onChanged: (callback) => {
    const listener = () => callback();
    ipcRenderer.on('rims:changed', listener);
    return () => ipcRenderer.removeListener('rims:changed', listener);
  },
});
