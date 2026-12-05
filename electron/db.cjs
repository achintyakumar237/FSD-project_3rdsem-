// PostgreSQL access for the Electron main process.
// The app's database login (rims_app) can only call the rims.api_* functions,
// so all business rules live in the database (see database/schema.sql).
const { Pool, Client } = require('pg');
const fs = require('fs');
const path = require('path');

const DEFAULTS = {
  host: 'localhost',
  port: 5432,
  database: 'restaurant_ims',
  user: 'rims_app',
  password: 'change_me_rims',
  // Email for password-reset and sign-in codes. See README ("Email").
  smtp: { host: '', port: 465, secure: true, user: '', pass: '', from: '' },
  // Demo only: with no email set up, show codes in a pop-up instead of emailing them.
  showCodesWithoutEmail: false,
  // Set by "Connect Gmail" in the app (token encrypted with Windows secure storage)
  gmail: { email: '', refreshTokenEncrypted: '' },
};

let pool = null;
let listener = null;
let config = null;
let configPath = null;
let onChange = () => {};

// Settings live in db-config.json in the app's data folder, e.g.
// C:\Users\<you>\AppData\Roaming\Restaurant IMS\db-config.json
function loadConfig(dir) {
  configPath = path.join(dir, 'db-config.json');
  if (!fs.existsSync(configPath)) {
    fs.mkdirSync(dir, { recursive: true });
    fs.writeFileSync(configPath, JSON.stringify(DEFAULTS, null, 2));
  }
  let savedConfig = {};
  try {
    savedConfig = JSON.parse(fs.readFileSync(configPath, 'utf8').replace(/^\uFEFF/, ''));
  } catch (err) {
    throw new Error(`Invalid JSON in database settings file: ${configPath}`);
  }
  config = {
    ...DEFAULTS,
    ...savedConfig,
    host: process.env.RIMS_DB_HOST || savedConfig.host || DEFAULTS.host,
    port: Number(process.env.RIMS_DB_PORT || savedConfig.port || DEFAULTS.port),
    database: process.env.RIMS_DB_NAME || savedConfig.database || DEFAULTS.database,
    user: process.env.RIMS_DB_USER || savedConfig.user || DEFAULTS.user,
    password: process.env.RIMS_DB_PASSWORD || savedConfig.password || DEFAULTS.password,
    smtp: { ...DEFAULTS.smtp, ...(savedConfig.smtp || {}) },
    showCodesWithoutEmail: Boolean(savedConfig.showCodesWithoutEmail),
    gmail: { ...DEFAULTS.gmail, ...(savedConfig.gmail || {}) },
    google: savedConfig.google || {},
  };
  // Add settings that are new in this version to the file, keeping the user's values
  if (!savedConfig.smtp || savedConfig.showCodesWithoutEmail === undefined) {
    try {
      fs.writeFileSync(configPath, JSON.stringify({ ...savedConfig, smtp: config.smtp, showCodesWithoutEmail: config.showCodesWithoutEmail }, null, 2));
    } catch { /* read-only settings file: keep going with defaults */ }
  }
  return config;
}

// Saves one part of the settings ("smtp" or "gmail") into db-config.json, keeping the rest
function saveConfigPart(key, value) {
  let saved = {};
  try { saved = JSON.parse(fs.readFileSync(configPath, 'utf8').replace(/^\uFEFF/, '')); } catch { /* rewrite */ }
  saved[key] = value;
  fs.writeFileSync(configPath, JSON.stringify(saved, null, 2));
  config[key] = { ...DEFAULTS[key], ...value };
  return config[key];
}
const saveSmtp = (smtp) => saveConfigPart('smtp', smtp);

function connectionSettings() {
  const { host, port, database, user, password } = config;
  // Use this computer's time zone, so "today" and expiry dates match the restaurant's calendar
  const timeZone = Intl.DateTimeFormat().resolvedOptions().timeZone || 'UTC';
  return { host, port, database, user, password, options: `-c TimeZone=${timeZone}` };
}

async function connect(configDir, changeCallback) {
  loadConfig(configDir);
  onChange = changeCallback || onChange;
  if (pool) await pool.end().catch(() => {});
  pool = new Pool({ ...connectionSettings(), max: 5, connectionTimeoutMillis: 5000 });
  pool.on('error', () => {}); // idle-client errors; the next query reconnects
  await pool.query('SELECT rims.api_snapshot()'); // proves login, schema and permissions
  startListener();
}

// LISTEN for the rims_changed notification so every open window - on this PC
// or any other PC using the same database - refreshes when data changes.
function startListener() {
  if (listener) listener.end().catch(() => {});
  const client = new Client({ ...connectionSettings(), connectionTimeoutMillis: 5000 });
  listener = client;
  let timer = null;
  let restarted = false;
  const restart = () => {
    if (restarted || listener !== client) return;
    restarted = true;
    setTimeout(startListener, 3000);
  };
  client.on('notification', () => {
    clearTimeout(timer);
    timer = setTimeout(() => onChange(), 100); // one refresh per burst of changes
  });
  client.on('error', restart);
  client.on('end', restart);
  client.connect()
    .then(() => client.query('LISTEN rims_changed'))
    .then(() => onChange()) // catch up on anything missed while disconnected
    .catch(restart);
}

async function one(sql, params) {
  const { rows } = await pool.query(sql, params);
  const result = rows[0].r;
  return result === '' ? null : result; // functions that return nothing (VOID) come back as ''
}

const api = {
  login: (id, password) => one('SELECT rims.api_login($1, $2) AS r', [id, password]),
  signup: (id, name, role, password, email) =>
    one('SELECT rims.api_signup($1, $2, $3, $4, $5) AS r', [id, name, role, password, email]),
  verifyLoginCode: (challengeId, code) =>
    one('SELECT rims.api_verify_login_code($1, $2) AS r', [challengeId, code]),
  requestPasswordReset: (login) => one('SELECT rims.api_request_password_reset($1) AS r', [login]),
  resetPassword: (login, code, password) =>
    one('SELECT rims.api_reset_password($1, $2, $3) AS r', [login, code, password]),
  inventoryManagerSnapshot: (staffId) =>
    one('SELECT rims.api_inventory_manager_snapshot($1) AS r', [staffId]),
  updateInventory: (staffId, itemId, quantity) =>
    one('SELECT rims.api_update_inventory($1, $2, $3) AS r', [staffId, itemId, quantity]),
  snapshot: () => one('SELECT rims.api_snapshot() AS r'),
  placeOrder: (staffId, customer, items) =>
    one('SELECT rims.api_place_order($1, $2, $3::jsonb) AS r', [staffId, customer, JSON.stringify(items)]),
  updateOrderStatus: (staffId, orderId, status) =>
    one('SELECT rims.api_update_order_status($1, $2, $3) AS r', [staffId, orderId, status]),
  resetDemo: (staffId) => one('SELECT rims.api_reset_demo($1) AS r', [staffId]),
};

// Inventory manager requests. Each runs rims.<fn>(staff ID of the logged-in manager, ...args).
// The database checks the role again; this list only limits what the page can ask for.
const MANAGER_REQUESTS = {
  staffList: { fn: 'api_staff_list', args: [] },
  setStaffStatus: { fn: 'api_set_staff_status', args: ['staffId', 'status'] },
  setStaffEmail: { fn: 'api_set_staff_email', args: ['staffId', 'email'] },
  stockDetail: { fn: 'api_stock_detail', args: [] },
  restock: { fn: 'api_restock', args: ['itemId', 'quantity', 'receivedOn', 'expiresOn'],
    casts: { 2: '::int', 3: '::date', 4: '::date' } },
  updateBatch: { fn: 'api_update_batch', args: ['batchId', 'quantity', 'expiresOn'],
    casts: { 1: '::bigint', 2: '::int', 3: '::date' } },
  saveItem: { fn: 'api_save_item', args: ['itemId', 'name', 'storage', 'unit', 'low', 'shelfLifeDays', 'edible'],
    casts: { 5: '::int', 6: '::int', 7: '::boolean' } },
  deleteItem: { fn: 'api_delete_item', args: ['itemId'] },
  sustainability: { fn: 'api_sustainability', args: [] },
  moveToSustainability: { fn: 'api_move_to_sustainability', args: ['batchId', 'quantity', 'category'],
    casts: { 1: '::bigint', 2: '::int' } },
  addSustainability: { fn: 'api_add_sustainability', args: ['description', 'quantity', 'unit', 'category'],
    casts: { 2: '::int' } },
  setSustainabilityCategory: { fn: 'api_set_sustainability_category', args: ['id', 'category'], casts: { 1: '::int' } },
  clearSustainability: { fn: 'api_clear_sustainability', args: [] },
  closeDay: { fn: 'api_run_controller', args: ['closeDay'], casts: { 1: '::boolean' } },
  dailyReport: { fn: 'api_daily_report', args: ['date'], casts: { 1: '::date' } },
  weeklyReport: { fn: 'api_weekly_report', args: ['weekEnd'], casts: { 1: '::date' } },
};

// The automatic inventory controller (no staff member: moves only what the rules say must go)
function runController() {
  return one('SELECT rims.api_run_controller(NULL, FALSE) AS r');
}

function managerRequest(name, managerId, args = {}) {
  const request = MANAGER_REQUESTS[name];
  if (!request) throw new Error(`Unknown request ${name}`);
  const params = [managerId, ...request.args.map((key) => (args[key] === undefined ? null : args[key]))];
  const placeholders = params.map((_, i) => `$${i + 1}${request.casts?.[i] || ''}`).join(', ');
  return one(`SELECT rims.${request.fn}(${placeholders}) AS r`, params);
}

async function close() {
  const l = listener; listener = null;
  if (l) await l.end().catch(() => {});
  if (pool) await pool.end().catch(() => {});
}

module.exports = { connect, close, api, managerRequest, runController, saveSmtp, saveConfigPart, MANAGER_REQUESTS, getConfig: () => config, getConfigPath: () => configPath };
