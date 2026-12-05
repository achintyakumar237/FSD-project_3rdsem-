# Restaurant IMS 1.4.0

Desktop app for a restaurant's inventory and orders, backed by a shared PostgreSQL database.

Version 1.3 keeps the screens of version 1.2 and adds the features from version 2:

- **Email on every account, and Forgot password.** A 6-digit code is emailed; it works once, for 15 minutes, with 5 tries.
- **Two-step sign-in for inventory managers.** After the password, a code is emailed to the manager.
- **More than one inventory manager.** Every account, managers included, can sign in as soon as it signs up. (Manager approval was removed in 1.4.0 and will come back in a better form later.)
- **Staff accounts tab:** disable or re-enable any account, set email addresses.
- **Batches with expiry dates.** Each delivery is a batch. Orders use the batch that expires first.
- **Items & restock tab:** add, edit and remove items; record deliveries.
- **Sustainability section** and an **automatic inventory controller** (see below), plus **Close the day**.
- **Reports:** an end-of-day inventory report and a weekly sustainability report, both printable.
- **Email settings tab:** **Connect Gmail** with "Sign in with Google" so codes are sent from the restaurant's own Gmail. No app password and no other email service.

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
2. Double-click **Restaurant IMS 1.4.0 Portable.exe**. If Windows says "Windows protected your PC", click **More info**, then **Run anyway** (the file isn't digitally signed).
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
7. `database/migrations/009_remove_manager_approval.sql`

Already on 1.3.x? Run only `009_remove_manager_approval.sql`.

Each file runs as one transaction: if one fails, nothing in it is applied, and you can fix the problem and run it again.

Coming from version 1.1, run `001_staff_signup.sql` and `002_inventory_usage_recommendations.sql` first.

After upgrading:
- Each item's current stock becomes one batch received today, with an expiry date from its shelf life. Correct the dates on the **Batches** tab if you know them.
- Existing accounts have no email address, so they can't use Forgot password, and a manager without an email signs in without a code. A manager can add emails on the **Staff accounts** tab.
- From the next day, hot-storage stock left over is moved out automatically. Use **Restock** for each day's fresh delivery.

## Email setup

Codes are sent from the restaurant's own Gmail account. **Until email is set up, no email is sent at all**: password reset doesn't work, and inventory managers sign in without a code (so the first manager can get in and set it up).

### For the restaurant (the person using the app)
1. Sign in as an inventory manager and open **Email settings**.
2. Click **Connect Gmail**. Your browser opens Google's sign-in page.
3. Sign in to the Google account the restaurant uses (a Gmail address, or a Google Workspace address) and allow **Send email on your behalf**.
4. Back in the app, click **Send test email**.

That's all: no app password and no other service. The app can only *send* email; it can't read the mailbox. The connection is saved on that computer, encrypted. To stop it, click **Disconnect**, or remove "Restaurant IMS" at myaccount.google.com/connections.

### For the developers (once, before giving the app to anyone)
"Connect Gmail" needs the app to be registered with Google. Without this, the button is greyed out.

1. Go to console.cloud.google.com and create a project (e.g. "Restaurant IMS").
2. **APIs & Services → Library**: find **Gmail API** and click **Enable**.
3. **Google Auth Platform** (OAuth consent screen):
   - **Branding**: app name "Restaurant IMS", a support email and a developer contact email.
   - **Audience**: choose **External**. While the app is in *Testing*, add the Gmail addresses that may connect under **Test users**.
   - **Data access → Add or remove scopes**: add `.../auth/gmail.send` (plus `openid` and `email`).
4. **Clients → Create client → Desktop app**. Copy the **client ID** and **client secret** into `electron/google-client.json`, then build the app (`npm run dist`). For a quick test without rebuilding, put the same two values in `db-config.json` as `"google": { "clientId": "...", "clientSecret": "..." }`.

**Testing vs. selling it:** in *Testing* mode, only the test users you list (up to 100) can connect, Google shows an "unverified app" warning, and each connection expires after 7 days (click Connect Gmail again). Before selling the app, click **Publish app** and submit it for Google's verification. `gmail.send` is a "sensitive" scope, so Google asks for a home page, a privacy policy and a short video of the sign-in; review usually takes a few working days. No paid security assessment is needed because the app never reads email.

Desktop apps can't keep the client secret truly secret; Google knows this, and the sign-in is protected by PKCE instead.

### Other email providers (advanced)
**Email settings → Use a different email service instead** takes any SMTP server (e.g. a hosting provider's mail, or a personal Gmail with an app password). Sign-in with Outlook/Hotmail accounts isn't built in yet.

**Demo mode (no email):** `"showCodesWithoutEmail": true` in `db-config.json` shows each code inside the app's own sign-in and reset dialogs. **No email is sent in demo mode.** It only applies while email isn't set up.

**Testing all three roles with one inbox:** each account needs its own email address, but Gmail delivers `you+rec@gmail.com`, `you+kitchen@gmail.com` and `you+manager@gmail.com` to `you@gmail.com`.

## Project layout

| Folder | What's in it |
|---|---|
| `database/` | PostgreSQL: tables, rules and every operation as `api_` functions (the backend's logic). `migrations/` upgrades an existing database. |
| `electron/` | The desktop app's backend: `main.cjs` (windows, sessions, the controller timer), `db.cjs` (database connection and the list of allowed requests), `preload.cjs` (the bridge the screens use), `mailer.cjs` (sending codes), `google-mail.cjs` (Connect Gmail and the Gmail API), `smtp.cjs` (other email providers), `google-client.json` (the app's Google client ID). |
| `dist/` | The frontend: the receptionist and kitchen screens (`assets/`), and the added screens: `signup.js`, `password-reset.js`, `two-step.js`, `inventory-manager.js`. |

## Fixing accounts by hand (pgAdmin)

In pgAdmin, select the `restaurant_ims` database and open the Query Tool.

```sql
-- See every account and its status
SELECT staff_id, full_name, role, email, is_active FROM rims.staff ORDER BY role, staff_id;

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
