# Restaurant IMS 1.10.0

Desktop app for a restaurant's inventory and orders, backed by a shared PostgreSQL database.

Version 1.3 keeps the screens of version 1.2 and adds the features from version 2:

- **Sign up with a staff ID and password.** Staff IDs are unique (REC002 and rec002 count as the same).
- **More than one inventory manager.** Every account, managers included, can sign in as soon as it signs up. (Manager approval was removed in 1.4.0 and will come back in a better form later.)
- **Staff accounts tab:** every account with when it last signed in; **Reset password** for anyone who forgets theirs (the manager sees the new password once); disable or re-enable accounts.
- **Batches with expiry dates.** Each delivery is a batch. Orders use the batch that expires first.
- **Items & restock tab:** add, edit and remove items; record deliveries.
- **Sustainability section** and an **automatic inventory controller** (see below), plus **Close the day**.
- **Reports:** an end-of-day inventory report and a weekly sustainability report, both printable.
- **Order lists (1.8.0):** receptionists and kitchen staff see open orders under **All open**, and orders completed in the **last 2 hours** under Completed. Older orders are kept, and only the inventory manager sees them, on the **Orders** tab.
- **Order drafts (1.9.0):** the order a receptionist is taking is saved automatically, a moment after each change and whenever they leave Take Order. Every saved order appears on the **Drafts** page in the sidebar, with the customer, items, who saved it and when. From there a receptionist can **Continue** a draft (it opens in Take Order) or **Delete** it, search by customer or item, and tick **Only my drafts**. **Start a new order** on Take Order keeps the current one in Drafts. Confirming an order, or emptying it, removes its draft. The quantity label shows the item's unit, e.g. "Quantity (in kg)".
- **Suppliers (1.8.0):** an optional **Supplier** when restocking, suggested from earlier deliveries and shown on **Batches**.
- **Team test build (1.10.0):** a Windows installer that connects to one shared online database (Neon's free PostgreSQL), so teammates just install and sign in. See [Sharing with your team](#sharing-with-your-team).
- **Accessibility (1.8.0):** checked against WCAG 2.2 AA in light and dark mode. See [ACCESSIBILITY.md](ACCESSIBILITY.md).

Email (password reset codes and manager sign-in codes) was tried in 1.3–1.4 and **removed in 1.5.0**: sending email reliably needs a paid domain and mail server or an outside email service. Accounts are a staff ID and a password.

**Look and feel (1.7.0):** styled after Microsoft's Fluent design (Segoe UI, Microsoft blue, a title bar and a navigation pane like Outlook and Teams). **Light and dark mode:** the moon/sun button at the top right switches it. The app follows Windows' own setting until you choose, and remembers the choice on that computer.

## Roles

| Role | Can do |
|---|---|
| Receptionist | View stock, take orders, follow orders |
| Kitchen staff | Start and complete orders. Completing takes stock from the soonest-expiring batch. |
| Inventory manager | Everything on the manager dashboard: stock counts, items, restocking, batches, sustainability, reports, staff accounts |

Demo logins: receptionist `REC001` / `rec123`, kitchen `KIT001` / `kit123`.
There is no demo manager. Create one with **Sign Up**.

## The inventory controller

The app checks stock when it starts and every 5 minutes. It moves to the sustainability section:

| Stock | Goes to sustainability as |
|---|---|
| Hot-storage stock received on an earlier day | Edible (or biodegradable, if the item can't be eaten) |
| Cold-storage batches on or past their expiry date | Biodegradable |
| Cold-storage batches held 30 days or more | Edible (or biodegradable) |

**Close the day** on the Sustainability tab also moves today's hot-storage stock. **Clear section** empties it at the end of the week: edible entries go to charity, biodegradable entries become fertilizer, and the rest is recycled.

## Demo database for presentations

`database/demo/restaurant_ims_demo.sql` builds a **separate** database, `restaurant_ims_demo`, full of realistic data, so your real database stays untouched.

1. In pgAdmin, right-click **Databases → Create → Database…**, name it `restaurant_ims_demo`, and save.
2. Select it, open **Tools → Query Tool**, open `restaurant_ims_demo.sql` and press **F5** (about a second).
3. In the settings file (`db-config.json`), set `"database": "restaurant_ims_demo"` and restart the app. Change it back to `"restaurant_ims"` for your own data.

**Users in the demo**

| Staff ID | Name | Role | Password |
|---|---|---|---|
| INV001 | Kavya Menon | Inventory manager | manager123 |
| INV002 | Rahul Verma | Inventory manager | manager456 |
| REC001 | Priya Nair | Receptionist | rec123 |
| REC002 | Ananya Rao | Receptionist | reception1 |
| REC003 | Vikram Shetty | Receptionist | reception2 |
| KIT001 | Chef Arjun Rao | Kitchen staff | kit123 |
| KIT002 | Meena Pillai | Kitchen staff | kitchen01 |
| KIT003 | Rohan Das | Kitchen staff | kitchen02 |
| KIT004 | Farah Khan | Kitchen staff (disabled) | kitchen03 |

**Food storage in the demo:** 28 items: 12 fresh hot-storage items (chicken, paneer, mutton, fish, prawns, spinach, tomatoes, herbs, curd, cream) delivered every morning, and 16 cold-storage items (rice, atta, dal, oil, ghee, spices, potatoes, onions, carrots, apples, canned and packaged goods, napkins). Each has a shelf life, batches with received and expiry dates, and four weeks of history: about 600 orders, every delivery, end-of-day moves to sustainability and weekly clearances. Three items are low on stock, and two old cold batches are moved by the automatic controller when the app starts. Dates are relative to today, so it always looks current, and **Reset demo data** rebuilds it.

**Showing the data in pgAdmin:** under `restaurant_ims_demo → Schemas → rims → Views`, right-click a view → **View/Edit Data → All Rows**:
`demo_food_storage` (every item and its stock), `demo_batches` (every batch with expiry), `demo_users` (every user with their orders and deliveries), `demo_orders`, `demo_sustainability`.

## Sharing with your team

The team build connects every copy of the app to **one shared online database**, so testers see each other's orders live, from any network. Nobody else installs PostgreSQL or pgAdmin.

**For testers:** run **Restaurant IMS Setup 1.10.0.exe**. If Windows says "Windows protected your PC", click **More info**, then **Run anyway** (the installer isn't digitally signed). It installs for your Windows account (no administrator rights) and adds Desktop and Start menu shortcuts. Sign in with a demo account (see the table above) or sign up. The PC needs an internet connection. Uninstall from **Settings → Apps**.

Good to know:
- Everyone shares the same data. **Reset demo data** rebuilds it for everyone.
- After 20 minutes without keyboard or mouse input, the app stops listening for changes so the database can sleep (the free plan counts the hours it is awake). Using the PC again reconnects and refreshes. **Close the app when you've finished testing.**
- Some college or office Wi-Fi blocks database connections (port 5432). If the app can't connect there, try a mobile hotspot.

**For whoever sets it up** (once), see [database/cloud/README.md](database/cloud/README.md): create a free Neon project, generate the setup file and the app's built-in settings, run the file once in pgAdmin, then build the installer.

To use your own database with a team build instead, open **File → Database Settings…** and add `host`, `port`, `database`, `user` and `password`. An empty file means the shared database.

## Running the app

### Option A: the ready-made exe (no Node.js needed)

1. Set up or upgrade the database (below).
2. Double-click **Restaurant IMS 1.9.0 Portable.exe**. If Windows says "Windows protected your PC", click **More info**, then **Run anyway** (the file isn't digitally signed).
3. Click **Sign Up** and create the inventory manager account (staff ID, name, role, password).

### Option B: from source

```
npm install
npm start              # run the app
npm run dist           # build the installer and the portable exe into release/
```

## Database setup

### New database
In pgAdmin: create a database called `restaurant_ims`, select it, open **Tools → Query Tool**, open `database/schema.sql` and press **F5**. Then run (with your own password):

```sql
ALTER ROLE rims_app PASSWORD 'rims123';
```

`schema.sql` includes every migration. **Running `schema.sql` deletes all existing data.**

### Upgrading a database from version 1.2 (keeping its data)
Run these files in order in the Query Tool, instead of `schema.sql`:

1. `database/migrations/003_email_password_reset.sql`
2. `database/migrations/004_manager_two_step_login.sql`
3. `database/migrations/005_staff_approval.sql`
4. `database/migrations/006_batches_and_items.sql`
5. `database/migrations/007_sustainability.sql`
6. `database/migrations/008_reports.sql`
7. `database/migrations/009_remove_manager_approval.sql`
8. `database/migrations/010_remove_email.sql`
9. `database/migrations/011_manager_password_reset.sql`
10. `database/migrations/012_orders_drafts_suppliers.sql`

Already on a newer version? Start from the first file you haven't run: 1.3.x → `009`, 1.4.0 → `010`, 1.5.0 → `011`, 1.6.0 or 1.7.0 → `012`. They keep every account and password (010 deletes stored email addresses).

### Erasing the accounts you created
`database/tools/erase_created_accounts.sql` deletes every account except the demo ones (REC001 and KIT001), so you can create accounts from scratch. Items, stock, orders, reports and sustainability data are kept. Close the app, open the file in pgAdmin's Query Tool and press F5. It can't be undone.

Each file runs as one transaction: if one fails, nothing in it is applied, and you can fix the problem and run it again.

Coming from version 1.1, run `001_staff_signup.sql` and `002_inventory_usage_recommendations.sql` first.

After upgrading:
- Each item's current stock becomes one batch received today, with an expiry date from its shelf life. Correct the dates on the **Batches** tab if you know them.
- From the next day, hot-storage stock left over is moved out automatically. Use **Restock** for each day's fresh delivery.

## Forgotten passwords

An inventory manager opens **Staff accounts**, clicks **Reset password** next to the person, and gives them the new password (a suggestion is filled in). Passwords are stored one-way, so they can't be looked up, only replaced.

If the only inventory manager forgets their own password, set a new one in pgAdmin's Query Tool (replace the ID and the password):

```sql
UPDATE rims.staff SET password_hash = crypt('new-password-here', gen_salt('bf')) WHERE staff_id = 'INV001';
```

## Project layout

| Folder | What's in it |
|---|---|
| `database/` | PostgreSQL: tables, rules and every operation as `api_` functions (the backend's logic). `migrations/` upgrades an existing database; `demo/` holds the presentation demo database (`node database/demo/build-demo.cjs` rebuilds it after schema changes). |
| `electron/` | The desktop app's backend: `main.cjs` (windows, sessions, the controller timer), `db.cjs` (database connection and the list of allowed requests), `preload.cjs` (the bridge the screens use), and the remembered-login storage. |
| `dist/` | The frontend: the receptionist and kitchen screens (`assets/`), the added screens: `signup.js` (Sign Up) and `inventory-manager.js` (the manager dashboard), and `theme.css` + `theme.js` (Fluent colours, light/dark mode). |

## Fixing accounts by hand (pgAdmin)

In pgAdmin, select the `restaurant_ims` database and open the Query Tool.

```sql
-- See every account and its status
SELECT staff_id, full_name, role, is_active FROM rims.staff ORDER BY role, staff_id;

-- Re-enable a disabled account (replace INV002)
UPDATE rims.staff SET is_active = TRUE WHERE staff_id = 'INV002';

-- Remove an account made by mistake (works only if it hasn't recorded orders or stock changes yet)
DELETE FROM rims.staff WHERE staff_id = 'INV002';
```

## Known limits

- "Remember password" is per computer: the last person who ticked it is the one remembered.
- The portable exe unpacks itself on every launch, so it takes a few seconds to open. The installer (`npm run dist` on Windows) opens faster.
- **Reset demo data** wipes the shared database for everyone.
- Dates follow the computer's time zone. All computers sharing one database should use the same time zone.
- Removing an item writes off its remaining stock. Its history stays in reports.
- Anyone at the sign-in screen can create an inventory manager account (approval was removed for now).
