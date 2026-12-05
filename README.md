# Restaurant IMS 1.2

Desktop app for a restaurant's inventory and orders, backed by a shared PostgreSQL database.

Version 1.2 combines version 1.1 (PostgreSQL) with the team's additions:

- **Sign Up** from the login screen: receptionist, kitchen staff, or the first inventory manager.
- **Remember password** on the login screen, encrypted with Windows secure storage. It fills the login fields but never signs in by itself.
- **Inventory manager dashboard**: low-stock alerts, stock counts that can be corrected, an audit trail, daily usage over the last 8 weeks, and a recommended stock level for today based on the average for this weekday.

## Roles

| Role | Can do |
|---|---|
| Receptionist | View stock, take orders, follow orders |
| Kitchen staff | Start and complete orders. Completing deducts stock. |
| Inventory manager | Stock dashboard: correct counts, see low stock, usage and history |

Demo logins: receptionist `REC001` / `rec123`, kitchen `KIT001` / `kit123`.
There is no demo manager. Create one with **Sign Up** (only the first manager can sign up this way).

## Running the app

### Option A: the ready-made exe (no Node.js needed)

1. Set up the database (below).
2. Double-click **Restaurant IMS 1.2.0 Portable.exe**. Windows may say "Windows protected your PC", because the file isn't digitally signed. Click **More info**, then **Run anyway**.
3. The first time, if it can't connect, click **Open settings file** and enter your database password. The settings file is `C:\Users\<you>\AppData\Roaming\Restaurant IMS\db-config.json`, the same one earlier versions used.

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

`schema.sql` already includes the sign-up and inventory manager functions. You don't need to run the migration files on a new database. **Running `schema.sql` deletes all existing data.**

### Existing database from version 1.1 (keeping its data)
Run these two files in order in the Query Tool, instead of `schema.sql`:

1. `database/migrations/001_staff_signup.sql`
2. `database/migrations/002_inventory_usage_recommendations.sql`

If you already ran them with the team's earlier version, there's nothing to do.

## What changed in 1.2 compared with the team's version

- **Sign-out and restart always go back to the login screen.** Before, the manager's account reopened as the kitchen board after a restart or sign-out.
- **The backend remembers who logged in to each window** and uses that for every action. Before, the page sent a staff ID, so any window could claim to be the manager.
- **Error messages are clean.** "Error invoking remote method…" is no longer shown in front of them.
- **A saved password can't be revealed with the eye icon.** Retype the password to use the icon again. This stops the next person at the computer from reading it.
- **"Remember password" sits above the Sign in button**, where it belongs.
- **The manager's "Updated … to …" message stays visible.** Before, the automatic refresh after saving cleared it straight away.
- **`schema.sql` no longer resets the `rims_app` password** to `change_me_rims` each time it runs.
- **`schema.sql` includes both migrations**, so a new database needs one file.

## Known limits

- The first person to sign up as inventory manager gets that role. On a new database, create the manager account straight away.
- "Remember password" is per computer: the last person who ticked it is the one remembered.
- The portable exe unpacks itself on every launch, so it takes a few seconds to open. The installer (`npm run dist` on Windows) opens faster.
- **Reset demo data** wipes the shared database for everyone.
