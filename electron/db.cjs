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
  };
  return config;
}

async function connect(configDir, changeCallback) {
  loadConfig(configDir);
  onChange = changeCallback || onChange;
  if (pool) await pool.end().catch(() => {});
  pool = new Pool({ ...config, max: 5, connectionTimeoutMillis: 5000 });
  pool.on('error', () => {}); // idle-client errors; the next query reconnects
  await pool.query('SELECT rims.api_snapshot()'); // proves login, schema and permissions
  startListener();
}

// LISTEN for the rims_changed notification so every open window - on this PC
// or any other PC using the same database - refreshes when data changes.
function startListener() {
  if (listener) listener.end().catch(() => {});
  const client = new Client({ ...config, connectionTimeoutMillis: 5000 });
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
  return rows[0].r;
}

const api = {
  login: (id, password) => one('SELECT rims.api_login($1, $2) AS r', [id, password]),
  signup: (id, name, role, password) =>
    one('SELECT rims.api_signup($1, $2, $3, $4) AS r', [id, name, role, password]),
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

async function close() {
  const l = listener; listener = null;
  if (l) await l.end().catch(() => {});
  if (pool) await pool.end().catch(() => {});
}

module.exports = { connect, close, api, getConfigPath: () => configPath };
