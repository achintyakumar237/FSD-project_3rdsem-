// Prepares a shared online database (e.g. Neon) for team testing.
//
//   node database/cloud/make-shared-setup.cjs --host ep-xxxx.ap-southeast-1.aws.neon.tech --database neondb
//
// Writes two files, both kept out of git because they contain the app's database password:
//   database/cloud/output/shared_setup.sql  run once on the online database (pgAdmin Query Tool),
//                                           connected as its owner: builds the schema, the demo
//                                           data and the rims_app login
//   electron/team-db.json                   connection settings built into the app, so teammates
//                                           just install and sign in
// Then build the installer: npm run dist
// Options: --timezone Asia/Kolkata (whose "today" the demo data uses), --password <keep an existing one>
const fs = require('fs');
const path = require('path');
const crypto = require('crypto');

const arg = (name, fallback) => {
  const i = process.argv.indexOf(`--${name}`);
  return i > 0 && process.argv[i + 1] ? process.argv[i + 1] : fallback;
};
const host = arg('host');
const database = arg('database', 'neondb');
const timeZone = arg('timezone', 'Asia/Kolkata');
if (!host || !/^[a-z0-9.-]+$/i.test(host) || !/^[a-z0-9_]+$/i.test(database) || !/^[A-Za-z_/+-]+$/.test(timeZone)) {
  console.error('Usage: node database/cloud/make-shared-setup.cjs --host <database host> [--database neondb] [--timezone Asia/Kolkata]');
  process.exit(1);
}
if (/-pooler\./.test(host)) {
  console.error('Use the direct host (without "-pooler"): the app listens for live changes, which pooled connections do not support.');
  process.exit(1);
}
// 24 letters and digits: about 143 bits, well above Neon's 60-bit minimum for roles created with SQL
const alphabet = 'ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789';
const password = arg('password') || Array.from(crypto.randomBytes(24), (b) => alphabet[b % alphabet.length]).join('');
if (!/^[A-Za-z0-9]{16,}$/.test(password)) { console.error('--password must be at least 16 letters and digits.'); process.exit(1); }

const root = path.join(__dirname, '..', '..');
const demo = fs.readFileSync(path.join(root, 'database', 'demo', 'restaurant_ims_demo.sql'), 'utf8');
const body = demo.slice(demo.indexOf('CREATE EXTENSION'));
const roleLine = "CREATE ROLE rims_app LOGIN PASSWORD 'change_me_rims';";
if (!body.includes(roleLine)) throw new Error('Could not find the rims_app role in restaurant_ims_demo.sql');

const sql = `-- =====================================================================
--  Restaurant IMS - shared team database (generated ${new Date().toISOString().slice(0, 10)})
--  Database: ${database} on ${host}
--
--  Run once, connected as the database owner (e.g. neondb_owner):
--  pgAdmin -> the server -> ${database} -> Tools -> Query Tool -> open this file -> F5.
--  It builds everything from scratch with the demo data. Running it again
--  deletes all data in the app and starts over.
--  KEEP THIS FILE PRIVATE: it contains the app's database password.
-- =====================================================================

SET TIME ZONE '${timeZone}';   -- the demo's "today" is ${timeZone}'s today
ALTER DATABASE ${database} SET timezone TO '${timeZone}';

${body.replace(roleLine, `CREATE ROLE rims_app LOGIN PASSWORD '${password}';`)}

-- The app's login: can sign in and call the rims.api_ functions, nothing else
ALTER ROLE rims_app WITH LOGIN PASSWORD '${password}';
GRANT CONNECT ON DATABASE ${database} TO rims_app;
`;
const outDir = path.join(__dirname, 'output');
fs.mkdirSync(outDir, { recursive: true });
fs.writeFileSync(path.join(outDir, 'shared_setup.sql'), sql);
fs.writeFileSync(path.join(root, 'electron', 'team-db.json'),
  JSON.stringify({ host, port: 5432, database, user: 'rims_app', password, ssl: true }, null, 2) + '\n');
console.log('Wrote database/cloud/output/shared_setup.sql and electron/team-db.json');
