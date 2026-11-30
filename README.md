# Restaurant IMS with PostgreSQL

This is your Restaurant IMS desktop app with its storage moved from the browser's
`localStorage` to a **PostgreSQL** database. The screens are unchanged. Logins,
inventory and orders now come from PostgreSQL, and the database enforces the rules.

## What changed

| Before (prototype) | Now |
|---|---|
| Data kept in `localStorage`, so each PC had its own copy | One PostgreSQL database shared by every window and every PC |
| Passwords hard-coded in the JavaScript | `staff` table with bcrypt-hashed passwords (`pgcrypto`) |
| The screen deducted stock when an order was completed | The database deducts stock in the same transaction that completes the order |
| Live sync only between windows on the same PC | Live sync through PostgreSQL `LISTEN/NOTIFY`, on any PC |
| No history | `inventory_log` records every stock change, with who made it and which order caused it |
| Any screen could change anything | Permissions are checked in the database: only receptionists place orders and only kitchen staff change order status |

### Database design (`database/schema.sql`)

- **staff**: logins, with a role of `receptionist`, `kitchen` or `manager`
- **inventory_items**: Hot or Cold storage, quantity, unit and low-stock level
- **orders** and **order_items**: one order has many items (a many-to-many link to inventory)
- **inventory_log**: audit trail of stock changes
- **Usage history**: completed orders are grouped by inventory item and calendar day for the last eight weeks; the manager dashboard shows daily usage and means for each weekday
- **Functions the app calls**: `api_login`, `api_snapshot`, `api_place_order`,
  `api_update_order_status`, `api_signup`, `api_inventory_manager_snapshot`,
  `api_update_inventory`, `api_reset_demo`

The app connects as a restricted user called `rims_app`. That user **can only call
those functions** and can't read or edit the tables directly, so the rules can't be
bypassed. It's the "GRANT EXECUTE only" approach from DBMS class.

Rules enforced inside PostgreSQL:
- You can't order more of an item than is in stock. If another PC used the stock first, the order is refused.
- Completing an order locks it (`SELECT ... FOR UPDATE`), so two kitchen screens can't deduct stock twice.
- Quantities can never go negative (`CHECK`), and a completed order must have a completion time.

## Setup (Windows)

### 1. Install PostgreSQL
Download the installer from **postgresql.org/download/windows** (version 16 or newer).
Keep the default components (they include **pgAdmin**). Remember the password you set
for the `postgres` user. Keep port 5432.

### 2. Create the database
Open **SQL Shell (psql)** from the Start menu and press Enter through the prompts
until it asks for the password. Then run:

```sql
CREATE DATABASE restaurant_ims;
\c restaurant_ims
\i 'C:/path/to/restaurant-ims-pg/database/schema.sql'
\i 'C:/path/to/restaurant-ims-pg/database/migrations/001_staff_signup.sql'
\i 'C:/path/to/restaurant-ims-pg/database/migrations/002_inventory_usage_recommendations.sql'
ALTER ROLE rims_app PASSWORD 'pick-a-new-password';
```
Use forward slashes `/` in the path.

(In pgAdmin instead: create the database `restaurant_ims`, right-click it, choose
**Query Tool**, open and run `schema.sql`, then open and run
`database/migrations/001_staff_signup.sql`, then
`database/migrations/002_inventory_usage_recommendations.sql`, and finally run the
`ALTER ROLE` line.)

The migrations add data-preserving signup, inventory-manager and stock-usage APIs.
Existing databases should run `database/migrations/002_inventory_usage_recommendations.sql` after the
previous `001_staff_signup.sql` migration; do not rerun
`schema.sql` on a database with real data because it drops and rebuilds the `rims`
schema.

The recommended stock level is the greater of the configured low-stock level and the
rounded-up mean usage for the current weekday across its last eight completed occurrences.
Only completed orders count as usage; manual stock corrections do not. A quantity of zero
is shown as **Out of stock**.

### 3. Run the app from source
Install **Node.js LTS** from nodejs.org. Then in a terminal, inside this folder:

```
npm install
npm start
```

On the first run the app creates a settings file and may say it can't connect.
Click **Open settings file**, put the password from step 2 in `"password"`, save the
file, and click OK.
The file is at `C:\Users\<you>\AppData\Roaming\Restaurant IMS\db-config.json`.
You can also open it later from **File → Database Settings…**.

```json
{ "host": "localhost", "port": 5432, "database": "restaurant_ims",
  "user": "rims_app", "password": "pick-a-new-password" }
```

### 4. Build the installer
```
npm run dist
```
The new `Restaurant IMS Setup 1.1.0.exe` appears in the `release` folder.

### Logins

From the sign-in screen, choose **Sign Up** to create a
receptionist, kitchen staff, or the first inventory manager account. Staff IDs
must be 3-10 letters or numbers and passwords must be at least 8 characters.
Only one manager may self-register; further manager accounts must be provisioned
by an administrator. Inventory managers use the separate stock dashboard.
The sign-in screen can optionally remember a password encrypted with Windows
secure storage; it fills the login fields on the next launch but never signs in
automatically.

```sql
INSERT INTO rims.staff (staff_id, full_name, role, password_hash)
VALUES ('INV001', 'Inventory Manager', 'manager',
        crypt('choose-a-strong-password', gen_salt('bf')));
```

To add a staff member (as the `postgres` user):
```sql
INSERT INTO rims.staff (staff_id, full_name, role, password_hash)
VALUES ('REC002', 'New Person', 'receptionist', crypt('their-password', gen_salt('bf')));
```

### Using it on several PCs
On the PC that runs PostgreSQL:
1. In `postgresql.conf`, set `listen_addresses = '*'`.
2. In `pg_hba.conf`, add the line `host restaurant_ims rims_app 192.168.1.0/24 scram-sha-256`, using your own network range.
3. Restart the PostgreSQL service and allow port 5432 through Windows Firewall.

On the other PCs, set `"host"` in `db-config.json` to that PC's IP address.

## Notes
- **Reset demo data** now wipes and reseeds the real database. Remove that button before real use.
- `dist/` contains the compiled screens from your 1.0.0 build, with only the data layer
  changed (8 small edits in `dist/assets/index-*.js`). If your team still has the original
  React source, make the same changes in `src/services/storage.js` and in the login
  check, and rebuild with Vite. The functions in `electron/preload.cjs` (`window.rims.*`)
  are the interface to call.
- Still to do from the earlier database design: batches with expiry dates and the 30-day
  rule, the sustainability section, weekly reports, and AI-based stock forecasting.
  The current inventory-manager screen handles stock counts and low-stock alerts.
