# Shared online database for team testing

Every copy of a team build connects to one PostgreSQL database on [Neon](https://neon.com) (free plan: no card, 1 GB storage, 100 compute-hours a month, sleeps after 5 idle minutes).

## 1. Create the database
1. Sign up at neon.com and create a project, e.g. `restaurant-ims`, in the region closest to the team (for India: **AWS Asia Pacific (Singapore)**).
2. Click **Connect** and turn **off** "Connection pooling". The app listens for live changes, which needs a direct connection. Note the host (`ep-…​.aws.neon.tech`, without `-pooler`), the database (`neondb`), the owner role (`neondb_owner`) and its password.

## 2. Generate the setup file and the app's settings
```
node database/cloud/make-shared-setup.cjs --host ep-xxxx-123456.ap-southeast-1.aws.neon.tech --database neondb
```
This writes, with a new random password for the app's `rims_app` login:
- `database/cloud/output/shared_setup.sql`: schema, demo data and the `rims_app` login
- `electron/team-db.json`: the connection settings built into the app

Both contain that password and are kept out of git and out of the installed app. Keep them private.

## 3. Run the setup file once
In pgAdmin: **Register → Server**, General name `Neon`, Connection host = the host above, port 5432, maintenance database `neondb`, username `neondb_owner`, its password; SSL tab **SSL mode: require**. Then `neondb` → **Tools → Query Tool**, open `shared_setup.sql`, press **F5**. It ends by listing the demo counts (28 items, about 600 orders, 9 users).

Running it again deletes everything in the app and starts over (keep the same `team-db.json`, or pass `--password` with its password, so existing installs keep working).

## 4. Build and share the installer
`npm run dist` (on Windows) builds `release/Restaurant IMS Setup <version>.exe`. Send that one file to the team.

## Security notes
- `rims_app` can only call the `rims.api_*` functions, so it can't read or change tables directly, even though its password is inside the app.
- Connections are encrypted and the server's certificate is checked.
- This is for testing: anyone with the installer can reach the database. Each restaurant will get its own database later.
