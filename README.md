# Restaurant IMS 1.3.1

Desktop app for a restaurant's inventory and orders, backed by a shared PostgreSQL database.

Version 1.3 keeps the screens of version 1.2 and adds the features from version 2:

- **Email on every account, and Forgot password.** A 6-digit code is emailed; it works once, for 15 minutes, with 5 tries.
- **Two-step sign-in for inventory managers.** After the password, a code is emailed to the manager.
- **More than one inventory manager.** The first manager can sign in at once; later ones wait until a manager approves them.
- **Staff accounts tab:** approve or decline managers, disable or re-enable any account, set email addresses.
- **Batches with expiry dates.** Each delivery is a batch. Orders use the batch that expires first.
- **Items & restock tab:** add, edit and remove items; record deliveries.
- **Sustainability section** and an **automatic inventory controller** (see below), plus **Close the day**.
- **Reports:** an end-of-day inventory report and a weekly sustainability report, both printable.
- **Email settings tab:** set up the account that sends codes, and send a test email.

## Roles

| Role | Can do |
|---|---|
| Receptionist | View stock, take orders, follow orders |
| Kitchen staff | Start and complete orders. Completing takes stock from the soonest-expiring batch. |
| Inventory manager | Everything on the manager dashboard: stock counts, items, restocking, batches, sustainability, reports, staff accounts |

Demo logins: receptionist `REC001` / `rec123`, kitchen `KIT001` / `kit123` (emails `rec001@restaurant.test` and `kit001@restaurant.test`).
There is no demo manager. Create one with **Sign Up**.

## The inventory controller

The app checks stock when it starts and every 5 minutes. It moves to the sustainability section:

| Stock | Goes to sustainability as |
|---|---|
| Hot-storage stock received on an earlier day | Edible (or biodegradable, if the item can't be eaten) |
| Cold-storage batches on or past their expiry date | Biodegradable |
| Cold-storage batches held 30 days or more | Edible (or biodegradable) |

**Close the day** on the Sustainability tab also moves today's hot-storage stock. **Clear section** empties it at the end of the week: edible entries go to charity, biodegradable entries become fertilizer, and the rest is recycled.

## Running the app

### Option A: the ready-made exe (no Node.js needed)

1. Set up or upgrade the database (below).
2. Double-click **Restaurant IMS 1.3.1 Portable.exe**. If Windows says "Windows protected your PC", click **More info**, then **Run anyway** (the file isn't digitally signed).
3. Sign Up as the inventory manager, then set up email in the app (below).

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

Each file runs as one transaction: if one fails, nothing in it is applied, and you can fix the problem and run it again.

Coming from version 1.1, run `001_staff_signup.sql` and `002_inventory_usage_recommendations.sql` first.

After upgrading:
- Each item's current stock becomes one batch received today, with an expiry date from its shelf life. Correct the dates on the **Batches** tab if you know them.
- Existing accounts have no email address, so they can't use Forgot password, and a manager without an email signs in without a code. A manager can add emails on the **Staff accounts** tab.
- From the next day, hot-storage stock left over is moved out automatically. Use **Restock** for each day's fresh delivery.

## Email setup

The app sends codes from one email account that you choose. **Until this is set up, no email is sent at all**: password reset doesn't work, and inventory managers sign in without a code (so the first manager can get in and set it up).

1. Use a Gmail account for the restaurant (or your own). Turn on **2-Step Verification** for it in your Google Account → Security.
2. Go to **myaccount.google.com/apppasswords**, create an app password (any name, e.g. "Restaurant IMS") and copy the 16 letters. Your normal Gmail password won't work.
3. Sign in to the app as an inventory manager, open **Email settings**, enter the Gmail address and the app password, and click **Send test email**. If it fails, the box shows the mail server's exact answer.
4. Click **Save settings**. From now on managers get a sign-in code by email, and Forgot password works.

The settings are saved on that computer only (the app password is encrypted with Windows secure storage). Each computer that runs the app needs them once. If a code doesn't arrive within a minute, check the spam folder.

**Demo mode:** `"showCodesWithoutEmail": true` in `db-config.json` shows each code in a pop-up on the screen. **No email is sent in demo mode.** It only applies while email isn't set up.

**Testing all three roles with one inbox:** each account needs its own email address, but Gmail delivers `you+rec@gmail.com`, `you+kitchen@gmail.com` and `you+manager@gmail.com` to `you@gmail.com`.

## Project layout

| Folder | What's in it |
|---|---|
| `database/` | PostgreSQL: tables, rules and every operation as `api_` functions (the backend's logic). `migrations/` upgrades an existing database. |
| `electron/` | The desktop app's backend: `main.cjs` (windows, sessions, the controller timer), `db.cjs` (database connection and the list of allowed requests), `preload.cjs` (the bridge the screens use), `smtp.cjs` and `mailer.cjs` (sending codes). |
| `dist/` | The frontend: the receptionist and kitchen screens (`assets/`), and the added screens: `signup.js`, `password-reset.js`, `two-step.js`, `inventory-manager.js`. |

## Known limits

- "Remember password" is per computer: the last person who ticked it is the one remembered.
- The portable exe unpacks itself on every launch, so it takes a few seconds to open. The installer (`npm run dist` on Windows) opens faster.
- **Reset demo data** wipes the shared database for everyone.
- Dates follow the computer's time zone. All computers sharing one database should use the same time zone.
- Removing an item writes off its remaining stock. Its history stays in reports.
