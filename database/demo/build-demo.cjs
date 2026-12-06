// Builds database/demo/restaurant_ims_demo.sql = schema.sql (all tables and rules) + demo_data.sql.
// Run after changing either file:  node database/demo/build-demo.cjs
const fs = require('fs');
const path = require('path');
const dir = __dirname;
const schema = fs.readFileSync(path.join(dir, '..', 'schema.sql'), 'utf8')
  // the demo data replaces the small built-in demo set, so skip its seed call
  .replace(/\n-- Fresh install only: start with the latest demo data[^\n]*\nSELECT rims\.seed_demo_data\(\);\s*$/, '\n');
const demo = fs.readFileSync(path.join(dir, 'demo_data.sql'), 'utf8');
const header = `-- =====================================================================
--  Restaurant IMS - DEMO DATABASE for presentations (generated file, do not edit:
--  edit schema.sql or demo/demo_data.sql and run node database/demo/build-demo.cjs)
--
--  1. In pgAdmin, create a new database called restaurant_ims_demo.
--  2. Select it, open Tools -> Query Tool, open this file and press F5.
--  3. In the app's settings file (db-config.json) set "database": "restaurant_ims_demo",
--     then restart the app. Set it back to "restaurant_ims" for your real data.
--  Running it again rebuilds the demo from scratch.
-- =====================================================================

`;
fs.writeFileSync(path.join(dir, 'restaurant_ims_demo.sql'), header + schema + '\n\n' + demo);
console.log('wrote restaurant_ims_demo.sql');
