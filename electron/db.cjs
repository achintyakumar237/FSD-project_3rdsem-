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
};
// A build made for the team's shared online database carries its settings in team-db.json
// (created by database/cloud/make-shared-setup.cjs, never committed). Without it the app
// uses PostgreSQL on this PC, as before.
let TEAM = null;
try {
  TEAM = JSON.parse(fs.readFileSync(path.join(__dirname, 'team-db.json'), 'utf8'));
} catch { /* not a team build */ }
const NOTE = 'Empty = use the database built into this copy of the app. To use your own, add host, port, database, user and password (and "ssl": true for an online database).';
// Email settings from versions 1.3-1.4. Email was removed in 1.5, so they are cleared from the file.
const OLD_EMAIL_SETTINGS = ['smtp', 'showCodesWithoutEmail', 'gmail', 'google'];

let pool = null;
let listener = null;
let config = null;
let configPath = null;
let onChange = () => {};
let paused = false;

// Settings live in db-config.json in the app's data folder, e.g.
// C:\Users\<you>\AppData\Roaming\Restaurant IMS\db-config.json
function loadConfig(dir) {
  configPath = path.join(dir, 'db-config.json');
  if (!fs.existsSync(configPath)) {
    fs.mkdirSync(dir, { recursive: true });
    fs.writeFileSync(configPath, JSON.stringify(TEAM ? { _note: NOTE } : DEFAULTS, null, 2));
  }
  let savedConfig = {};
  try {
    savedConfig = JSON.parse(fs.readFileSync(configPath, 'utf8').replace(/^\uFEFF/, ''));
  } catch (err) {
    throw new Error(`Invalid JSON in database settings file: ${configPath}`);
  }
  // Settings in the file win; a team build falls back to the shared database
  const own = Boolean(savedConfig.host);
  const base = TEAM && !own ? { ...DEFAULTS, ...TEAM } : DEFAULTS;
  config = {
    ...base,
    ...(own ? savedConfig : {}),
    host: process.env.RIMS_DB_HOST || (own && savedConfig.host) || base.host,
    port: Number(process.env.RIMS_DB_PORT || (own && savedConfig.port) || base.port),
    database: process.env.RIMS_DB_NAME || (own && savedConfig.database) || base.database,
    user: process.env.RIMS_DB_USER || (own && savedConfig.user) || base.user,
    password: process.env.RIMS_DB_PASSWORD || (own && savedConfig.password) || base.password,
    ssl: process.env.RIMS_DB_SSL || (own ? savedConfig.ssl : base.ssl) || false,
    shared: Boolean(TEAM && !own),
  };
  OLD_EMAIL_SETTINGS.forEach((key) => { delete config[key]; });
  if (OLD_EMAIL_SETTINGS.some((key) => key in savedConfig)) {
    const cleaned = { ...savedConfig };
    OLD_EMAIL_SETTINGS.forEach((key) => { delete cleaned[key]; });
    try {
      fs.writeFileSync(configPath, JSON.stringify(cleaned, null, 2));
    } catch { /* read-only settings file: keep going */ }
  }
  return config;
}

// true/"require": encrypted and the server's certificate is checked (online databases such as Neon).
// "no-verify": encrypted without the check. false: not encrypted (PostgreSQL on this PC or network).
function sslSettings(ssl) {
  if (!ssl || ssl === 'false' || ssl === 'disable') return false;
  return { rejectUnauthorized: ssl !== 'no-verify' };
}

// Is the database on another network (so a slow first connection is normal)?
const isOnline = () => Boolean(config && sslSettings(config.ssl));

function connectionSettings() {
  const { host, port, database, user, password, ssl } = config;
  return {
    host, port, database, user, password,
    ssl: sslSettings(ssl),
    // an online database that was asleep can take a few seconds to wake up
    connectionTimeoutMillis: isOnline() ? 20000 : 5000,
    keepAlive: true,
  };
}

// Use this computer's time zone, so "today" and expiry dates match the restaurant's calendar.
// Set after connecting (not as a start-up option) so it also works with hosted databases.
const timeZone = Intl.DateTimeFormat().resolvedOptions().timeZone || 'UTC';
const setTimeZone = (client) => client.query("SELECT set_config('TimeZone', $1, false)", [timeZone]);

async function connect(configDir, changeCallback) {
  loadConfig(configDir);
  onChange = changeCallback || onChange;
  if (pool) await pool.end().catch(() => {});
  pool = new Pool({ ...connectionSettings(), max: 5 });
  pool.on('error', () => {}); // idle-client errors; the next query reconnects
  await query('SELECT rims.api_snapshot()'); // proves login, schema and permissions
  startListener();
}

// LISTEN for the rims_changed notification so every open window - on this PC
// or any other PC using the same database - refreshes when data changes.
function startListener() {
  if (listener) listener.end().catch(() => {});
  if (paused) { listener = null; return; }
  const client = new Client(connectionSettings());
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

// While nobody is using this PC, stop listening for changes so an online database can
// go to sleep (Neon's free plan counts the hours it is awake). resume() catches up.
function pause() {
  if (paused) return;
  paused = true;
  const client = listener;
  listener = null;
  if (client) client.end().catch(() => {});
}
function resume() {
  if (!paused) return;
  paused = false;
  if (pool) startListener();
}

// Every query goes through here: a new connection gets this PC's time zone first.
async function query(sql, params) {
  const client = await pool.connect();
  let broken = null;
  try {
    if (!client.rimsTimeZoneSet) {
      await setTimeZone(client);
      client.rimsTimeZoneSet = true;
    }
    return await client.query(sql, params);
  } catch (err) {
    if (!err.severity) broken = err; // a network problem, not a database message: drop this connection
    throw err;
  } finally {
    client.release(broken || undefined);
  }
}

async function one(sql, params) {
  const { rows } = await query(sql, params);
  const result = rows[0].r;
  return result === '' ? null : result; // functions that return nothing (VOID) come back as ''
}

const api = {
  login: (id, password) => one('SELECT rims.api_login($1, $2) AS r', [id, password]),
  signup: (id, name, role, password) =>
    one('SELECT rims.api_signup($1, $2, $3, $4) AS r', [id, name, role, password]),
  inventoryManagerSnapshot: (staffId) =>
    one('SELECT rims.api_inventory_manager_snapshot($1) AS r', [staffId]),
  updateInventory: (staffId, itemId, quantity) =>
    one('SELECT rims.api_update_inventory($1, $2, $3) AS r', [staffId, itemId, quantity]),
  // Orders are filtered by role in the database: receptionists and kitchen staff get open
  // orders and those completed in the last 2 hours; nobody signed in gets no orders.
  snapshot: (staffId) => one('SELECT rims.api_snapshot($1) AS r', [staffId || null]),
  listDrafts: (staffId) => one('SELECT rims.api_list_drafts($1) AS r', [staffId]),
  saveDraft: (staffId, id, customer, items) =>
    one('SELECT rims.api_save_draft($1, $2::int, $3, $4::jsonb) AS r', [staffId, id || null, customer || '', JSON.stringify(items || [])]),
  deleteDraft: (staffId, id) => one('SELECT rims.api_delete_draft($1, $2::int) AS r', [staffId, id]),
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
  resetStaffPassword: { fn: 'api_reset_staff_password', args: ['staffId', 'password'] },
  orderHistory: { fn: 'api_order_history', args: ['from', 'to', 'status', 'search'], casts: { 1: '::date', 2: '::date' } },
  stockDetail: { fn: 'api_stock_detail', args: [] },
  restock: { fn: 'api_restock', args: ['itemId', 'quantity', 'receivedOn', 'expiresOn', 'supplier'],
    casts: { 2: '::int', 3: '::date', 4: '::date' } },
  updateBatch: { fn: 'api_update_batch', args: ['batchId', 'quantity', 'expiresOn', 'supplier'],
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

module.exports = { connect, close, api, managerRequest, runController, pause, resume, isOnline, MANAGER_REQUESTS,
  isPaused: () => paused, getConfig: () => config, getConfigPath: () => configPath };
