-- =====================================================================
--  Restaurant IMS - DEMO DATABASE for presentations (generated file, do not edit:
--  edit schema.sql or demo/demo_data.sql and run node database/demo/build-demo.cjs)
--
--  1. In pgAdmin, create a new database called restaurant_ims_demo.
--  2. Select it, open Tools -> Query Tool, open this file and press F5.
--  3. In the app's settings file (db-config.json) set "database": "restaurant_ims_demo",
--     then restart the app. Set it back to "restaurant_ims" for your real data.
--  Running it again rebuilds the demo from scratch.
-- =====================================================================

-- =====================================================================
--  Restaurant IMS - PostgreSQL database
--  Run once as the postgres superuser, connected to the rims database:
--      psql -U postgres -d restaurant_ims -f schema.sql
--  (Re-running it drops and rebuilds everything in the "rims" schema.)
--  This file already includes migrations 001 and 002 - on a fresh database
--  you do NOT need to run the files in database/migrations separately.
-- =====================================================================

CREATE EXTENSION IF NOT EXISTS pgcrypto;          -- crypt()/gen_salt() for password hashing

DROP SCHEMA IF EXISTS rims CASCADE;
DROP TYPE IF EXISTS storage_type CASCADE;
DROP TYPE IF EXISTS order_status CASCADE;
DROP TYPE IF EXISTS staff_role CASCADE;
CREATE SCHEMA rims;
SET search_path = rims, public;

-- ---------------------------------------------------------------------
--  Types
-- ---------------------------------------------------------------------
CREATE TYPE storage_type AS ENUM ('Hot', 'Cold');
CREATE TYPE order_status AS ENUM ('Pending', 'Preparing', 'Completed');
CREATE TYPE staff_role   AS ENUM ('receptionist', 'kitchen', 'manager');

-- ---------------------------------------------------------------------
--  Tables
-- ---------------------------------------------------------------------
CREATE TABLE staff (
    staff_id      VARCHAR(10)  PRIMARY KEY,
    full_name     VARCHAR(100) NOT NULL,
    role          staff_role   NOT NULL,
    password_hash TEXT         NOT NULL,             -- bcrypt hash, never the plain password
    is_active     BOOLEAN      NOT NULL DEFAULT TRUE,
    created_at    TIMESTAMPTZ  NOT NULL DEFAULT now()
);

CREATE TABLE inventory_items (
    item_id         VARCHAR(10)  PRIMARY KEY,
    name            VARCHAR(100) NOT NULL UNIQUE,
    storage         storage_type NOT NULL,
    quantity        INTEGER      NOT NULL CHECK (quantity >= 0),
    unit            VARCHAR(20)  NOT NULL,
    low_stock_level INTEGER      NOT NULL CHECK (low_stock_level >= 0),
    updated_at      TIMESTAMPTZ  NOT NULL DEFAULT now()
);

CREATE SEQUENCE order_number_seq START 1025;

CREATE TABLE orders (
    order_id      VARCHAR(12)  PRIMARY KEY DEFAULT 'ORD' || nextval('order_number_seq'),
    customer_name VARCHAR(100) NOT NULL CHECK (length(trim(customer_name)) > 0),
    status        order_status NOT NULL DEFAULT 'Pending',
    created_by    VARCHAR(10)  REFERENCES staff(staff_id),
    created_at    TIMESTAMPTZ  NOT NULL DEFAULT now(),
    eta           TIMESTAMPTZ  NOT NULL,
    completed_at  TIMESTAMPTZ,
    completed_by  VARCHAR(10)  REFERENCES staff(staff_id),
    -- a completed order must have a completion time, and only a completed one may
    CONSTRAINT completed_has_time CHECK ((status = 'Completed') = (completed_at IS NOT NULL))
);

CREATE TABLE order_items (
    order_id VARCHAR(12) NOT NULL REFERENCES orders(order_id) ON DELETE CASCADE,
    item_id  VARCHAR(10) NOT NULL REFERENCES inventory_items(item_id),
    quantity INTEGER     NOT NULL CHECK (quantity > 0),
    PRIMARY KEY (order_id, item_id)
);

-- Audit trail: every stock change, who made it and why
CREATE TABLE inventory_log (
    log_id     BIGSERIAL   PRIMARY KEY,
    item_id    VARCHAR(10) NOT NULL REFERENCES inventory_items(item_id) ON DELETE CASCADE,
    change     INTEGER     NOT NULL,          -- negative = removed from stock
    qty_after  INTEGER     NOT NULL,
    reason     VARCHAR(50) NOT NULL,          -- e.g. ORDER_COMPLETED, DEMO_RESET
    order_id   VARCHAR(12) REFERENCES orders(order_id) ON DELETE SET NULL,
    staff_id   VARCHAR(10) REFERENCES staff(staff_id),
    logged_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX idx_orders_status     ON orders(status);
CREATE INDEX idx_orders_created_at ON orders(created_at DESC);
CREATE INDEX idx_order_items_item  ON order_items(item_id);
CREATE INDEX idx_log_item_time     ON inventory_log(item_id, logged_at);

-- ---------------------------------------------------------------------
--  Live sync: tell every connected app window that data changed
-- ---------------------------------------------------------------------
CREATE FUNCTION notify_change() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    PERFORM pg_notify('rims_changed', TG_TABLE_NAME);
    RETURN NULL;
END $$;

CREATE TRIGGER trg_orders_changed    AFTER INSERT OR UPDATE OR DELETE ON orders
    FOR EACH STATEMENT EXECUTE FUNCTION notify_change();
CREATE TRIGGER trg_inventory_changed AFTER INSERT OR UPDATE OR DELETE ON inventory_items
    FOR EACH STATEMENT EXECUTE FUNCTION notify_change();

CREATE FUNCTION touch_updated_at() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN NEW.updated_at := now(); RETURN NEW; END $$;

CREATE TRIGGER trg_inventory_touch BEFORE UPDATE ON inventory_items
    FOR EACH ROW EXECUTE FUNCTION touch_updated_at();

-- ---------------------------------------------------------------------
--  Helper: look up an active staff member's role (or fail)
-- ---------------------------------------------------------------------
CREATE FUNCTION staff_role_of(p_staff_id TEXT) RETURNS staff_role
LANGUAGE plpgsql STABLE AS $$
DECLARE r staff_role;
BEGIN
    SELECT role INTO r FROM staff WHERE staff_id = p_staff_id AND is_active;
    IF r IS NULL THEN
        RAISE EXCEPTION 'Unknown or inactive staff account %', p_staff_id USING ERRCODE = '28000';
    END IF;
    RETURN r;
END $$;

-- ---------------------------------------------------------------------
--  API functions - the app only ever calls these
-- ---------------------------------------------------------------------

-- Login: returns {id, name, role} or NULL if the ID/password is wrong
CREATE FUNCTION api_login(p_staff_id TEXT, p_password TEXT) RETURNS JSONB
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = rims, public AS $$
    SELECT jsonb_build_object('id', staff_id, 'name', full_name, 'role', role)
    FROM staff
    WHERE lower(staff_id) = lower(trim(p_staff_id))
      AND is_active
      AND password_hash = crypt(p_password, password_hash);
$$;

-- Everything the screens need, in exactly the shape the React app uses
CREATE FUNCTION api_snapshot() RETURNS JSONB
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = rims, public AS $$
    SELECT jsonb_build_object(
        'inventory', COALESCE((
            SELECT jsonb_agg(jsonb_build_object(
                       'id', i.item_id, 'name', i.name, 'storage', i.storage,
                       'qty', i.quantity, 'unit', i.unit, 'low', i.low_stock_level)
                   ORDER BY i.storage, i.item_id)               -- Hot first, like the original
            FROM inventory_items i), '[]'::jsonb),
        'orders', COALESCE((
            SELECT jsonb_agg(jsonb_strip_nulls(jsonb_build_object(
                       'id', o.order_id, 'customer', o.customer_name, 'status', o.status,
                       'createdAt', o.created_at, 'eta', o.eta, 'completedAt', o.completed_at,
                       'items', (SELECT jsonb_agg(jsonb_build_object(
                                     'itemId', oi.item_id, 'name', i.name,
                                     'qty', oi.quantity, 'unit', i.unit) ORDER BY i.name)
                                 FROM order_items oi JOIN inventory_items i USING (item_id)
                                 WHERE oi.order_id = o.order_id)))
                   ORDER BY o.created_at DESC, o.order_id DESC)
            FROM orders o), '[]'::jsonb));
$$;

-- Receptionist (or manager) places an order. p_items = [{"itemId":"I1","qty":2}, ...]
CREATE FUNCTION api_place_order(p_staff_id TEXT, p_customer TEXT, p_items JSONB) RETURNS TEXT
LANGUAGE plpgsql SECURITY DEFINER SET search_path = rims, public AS $$
DECLARE
    v_role  staff_role := staff_role_of(p_staff_id);
    v_order TEXT;
    v_count INTEGER;
    v_line  RECORD;
BEGIN
    IF v_role NOT IN ('receptionist', 'manager') THEN
        RAISE EXCEPTION 'Only receptionists can place orders' USING ERRCODE = '42501';
    END IF;
    IF p_items IS NULL OR jsonb_array_length(p_items) = 0 THEN
        RAISE EXCEPTION 'An order needs at least one item';
    END IF;

    -- merge duplicate lines and check each against current stock (rows locked meanwhile)
    FOR v_line IN
        SELECT x."itemId" AS item_id, SUM(x.qty)::int AS qty, i.quantity AS in_stock, i.name, i.unit
        FROM jsonb_to_recordset(p_items) AS x("itemId" TEXT, qty INTEGER)
        LEFT JOIN inventory_items i ON i.item_id = x."itemId"
        GROUP BY x."itemId", i.quantity, i.name, i.unit
    LOOP
        IF v_line.name IS NULL THEN
            RAISE EXCEPTION 'Unknown item %', v_line.item_id;
        END IF;
        IF v_line.qty IS NULL OR v_line.qty < 1 THEN
            RAISE EXCEPTION 'Quantity for % must be 1 or more', v_line.name;
        END IF;
        PERFORM 1 FROM inventory_items WHERE item_id = v_line.item_id FOR SHARE;
        IF v_line.qty > v_line.in_stock THEN
            RAISE EXCEPTION 'Only % % of % left', v_line.in_stock, v_line.unit, v_line.name;
        END IF;
    END LOOP;

    v_count := (SELECT count(DISTINCT x."itemId") FROM jsonb_to_recordset(p_items) AS x("itemId" TEXT));

    INSERT INTO orders (customer_name, created_by, eta)
    VALUES (trim(p_customer), p_staff_id, now() + make_interval(mins => 12 + 4 * v_count))
    RETURNING order_id INTO v_order;

    INSERT INTO order_items (order_id, item_id, quantity)
    SELECT v_order, x."itemId", SUM(x.qty)
    FROM jsonb_to_recordset(p_items) AS x("itemId" TEXT, qty INTEGER)
    GROUP BY x."itemId";

    RETURN v_order;
END $$;

-- Kitchen (or manager) moves an order along. Completing it deducts stock in the
-- same transaction, so the order and the deduction succeed or fail together.
CREATE FUNCTION api_update_order_status(p_staff_id TEXT, p_order_id TEXT, p_status TEXT) RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = rims, public AS $$
DECLARE
    v_role    staff_role := staff_role_of(p_staff_id);
    v_current order_status;
    v_new     order_status := p_status::order_status;
BEGIN
    IF v_role NOT IN ('kitchen', 'manager') THEN
        RAISE EXCEPTION 'Only kitchen staff can change order status' USING ERRCODE = '42501';
    END IF;

    SELECT status INTO v_current FROM orders WHERE order_id = p_order_id FOR UPDATE;  -- lock the order
    IF v_current IS NULL THEN
        RAISE EXCEPTION 'Order % not found', p_order_id;
    END IF;
    IF v_current = 'Completed' OR v_new = v_current THEN
        RETURN;                                   -- nothing to do (e.g. two kitchen screens clicked at once)
    END IF;
    IF v_new = 'Pending' THEN
        RAISE EXCEPTION 'An order cannot go back to Pending';
    END IF;

    UPDATE orders
    SET status       = v_new,
        completed_at = CASE WHEN v_new = 'Completed' THEN now() END,
        completed_by = CASE WHEN v_new = 'Completed' THEN p_staff_id END
    WHERE order_id = p_order_id;

    IF v_new = 'Completed' THEN
        WITH deducted AS (
            UPDATE inventory_items i
            SET quantity = GREATEST(0, i.quantity - oi.quantity)
            FROM order_items oi
            WHERE oi.order_id = p_order_id AND oi.item_id = i.item_id
            RETURNING i.item_id, i.quantity AS qty_after, oi.quantity AS ordered
        )
        INSERT INTO inventory_log (item_id, change, qty_after, reason, order_id, staff_id)
        SELECT item_id, -ordered, qty_after, 'ORDER_COMPLETED', p_order_id, p_staff_id FROM deducted;
    END IF;
END $$;

-- Restores the sample data (the "Reset demo data" button)
CREATE FUNCTION api_reset_demo(p_staff_id TEXT) RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = rims, public AS $$
BEGIN
    PERFORM staff_role_of(p_staff_id);
    PERFORM seed_demo_data();
END $$;

CREATE FUNCTION seed_demo_data() RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = rims, public AS $$
BEGIN
    TRUNCATE inventory_log, order_items, orders, inventory_items RESTART IDENTITY CASCADE;
    PERFORM setval('order_number_seq', 1025, false);

    INSERT INTO inventory_items (item_id, name, storage, quantity, unit, low_stock_level) VALUES
        ('I1', 'Spinach',         'Hot', 12, 'kg',    4),
        ('I2', 'Chicken Breast',  'Hot', 25, 'kg',    8),
        ('I3', 'Salmon Fillet',   'Hot',  3, 'kg',    4),
        ('I4', 'Lamb Mince',      'Hot',  9, 'kg',    4),
        ('I5', 'Fresh Coriander', 'Hot',  0, 'bunch', 5),
        ('I6', 'Prawns',          'Hot', 14, 'kg',    5),
        ('C1', 'Potatoes',        'Cold', 60, 'kg',   15),
        ('C2', 'Apples',          'Cold', 30, 'kg',    8),
        ('C3', 'Basmati Rice',    'Cold', 80, 'kg',   20),
        ('C4', 'Packaged Pasta',  'Cold', 45, 'pack', 10),
        ('C5', 'Canned Tomatoes', 'Cold',  6, 'can',  10),
        ('C6', 'Carrots',         'Cold', 22, 'kg',    6);

    INSERT INTO orders (order_id, customer_name, status, created_by, created_at, eta, completed_at, completed_by) VALUES
        ('ORD1021', 'Meera Iyer',    'Completed', 'REC001', now() - interval '95 min', now() - interval '75 min', now() - interval '70 min', 'KIT001'),
        ('ORD1022', 'Karan Shah',    'Completed', 'REC001', now() - interval '60 min', now() - interval '40 min', now() - interval '38 min', 'KIT001'),
        ('ORD1023', 'Anita D''Souza', 'Preparing', 'REC001', now() - interval '14 min', now() + interval '6 min',  NULL, NULL),
        ('ORD1024', 'Rohit Menon',   'Pending',   'REC001', now() - interval '4 min',  now() + interval '16 min', NULL, NULL);

    INSERT INTO order_items (order_id, item_id, quantity) VALUES
        ('ORD1021', 'C3', 2), ('ORD1021', 'I2', 3),
        ('ORD1022', 'I3', 1),
        ('ORD1023', 'C4', 4), ('ORD1023', 'C6', 2),
        ('ORD1024', 'I6', 2), ('ORD1024', 'I1', 1);
END $$;

-- ---------------------------------------------------------------------
--  Staff accounts (passwords stored as bcrypt hashes)
-- ---------------------------------------------------------------------
INSERT INTO staff (staff_id, full_name, role, password_hash) VALUES
    ('REC001', 'Priya Nair',     'receptionist', crypt('rec123', gen_salt('bf'))),
    ('KIT001', 'Chef Arjun Rao', 'kitchen',      crypt('kit123', gen_salt('bf')));
-- Public signup may create one initial inventory manager; provision additional managers as an administrator.

SELECT seed_demo_data();

-- ---------------------------------------------------------------------
--  Database login used by the app.
--  It can ONLY call the api_ functions - it cannot read or change the
--  tables directly, so every rule above is always enforced.
--  CHANGE THIS PASSWORD and put the same one in db-config.json.
-- ---------------------------------------------------------------------
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'rims_app') THEN
        CREATE ROLE rims_app LOGIN PASSWORD 'change_me_rims';
    END IF;
END $$;

REVOKE ALL ON ALL TABLES    IN SCHEMA rims FROM PUBLIC;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA rims FROM PUBLIC;
GRANT USAGE ON SCHEMA rims TO rims_app;
GRANT EXECUTE ON FUNCTION
    api_login(TEXT, TEXT),
    api_snapshot(),
    api_place_order(TEXT, TEXT, JSONB),
    api_update_order_status(TEXT, TEXT, TEXT),
    api_reset_demo(TEXT)
TO rims_app;

-- =====================================================================
--  Sign-up, inventory manager and stock-usage functions
--  (same as database/migrations/001_staff_signup.sql and
--   002_inventory_usage_recommendations.sql, included here so a fresh
--   database needs only this one file)
-- =====================================================================
CREATE UNIQUE INDEX IF NOT EXISTS staff_staff_id_lower_key
    ON rims.staff (lower(staff_id));

CREATE OR REPLACE FUNCTION rims.api_signup(
    p_staff_id TEXT,
    p_full_name TEXT,
    p_role TEXT,
    p_password TEXT
) RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path = rims, public AS $$
DECLARE
    v_staff_id  TEXT := upper(trim(coalesce(p_staff_id, '')));
    v_full_name TEXT := trim(coalesce(p_full_name, ''));
BEGIN
    IF v_staff_id !~ '^[A-Z][A-Z0-9]{2,9}$' THEN
        RAISE EXCEPTION 'Staff ID must be 3-10 letters or numbers and start with a letter';
    END IF;
    IF v_full_name = '' OR length(v_full_name) > 100 THEN
        RAISE EXCEPTION 'Name must be between 1 and 100 characters';
    END IF;
    IF p_role IS NULL OR p_role NOT IN ('receptionist', 'kitchen', 'manager') THEN
        RAISE EXCEPTION 'Choose Receptionist, Kitchen Staff, or Inventory Manager';
    END IF;
    IF p_password IS NULL OR length(p_password) < 8 THEN
        RAISE EXCEPTION 'Password must be at least 8 characters';
    END IF;

    IF p_role = 'manager' THEN
        PERFORM pg_advisory_xact_lock(74011, 1);
        IF EXISTS (SELECT 1 FROM rims.staff WHERE role = 'manager') THEN
            RAISE EXCEPTION 'An inventory manager account already exists. Contact the administrator to create another.';
        END IF;
    END IF;

    INSERT INTO rims.staff (staff_id, full_name, role, password_hash)
    VALUES (v_staff_id, v_full_name, p_role::rims.staff_role, crypt(p_password, gen_salt('bf')));

    RETURN jsonb_build_object('id', v_staff_id, 'name', v_full_name, 'role', p_role);
EXCEPTION
    WHEN unique_violation THEN
        RAISE EXCEPTION 'That staff ID is already registered' USING ERRCODE = '23505';
END;
$$;

CREATE OR REPLACE FUNCTION rims.api_inventory_manager_snapshot(p_staff_id TEXT)
RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path = rims, public AS $$
DECLARE
    v_snapshot JSONB;
    v_history  JSONB;
BEGIN
    IF rims.staff_role_of(p_staff_id) <> 'manager' THEN
        RAISE EXCEPTION 'Only the inventory manager can view stock history' USING ERRCODE = '42501';
    END IF;

    v_snapshot := rims.api_snapshot();

    SELECT COALESCE(jsonb_agg(
        jsonb_build_object(
            'id', recent.log_id,
            'itemId', recent.item_id,
            'itemName', recent.item_name,
            'change', recent.change,
            'qtyAfter', recent.qty_after,
            'reason', recent.reason,
            'staffName', recent.staff_name,
            'loggedAt', recent.logged_at
        ) ORDER BY recent.logged_at DESC
    ), '[]'::jsonb)
    INTO v_history
    FROM (
        SELECT l.log_id, l.item_id, i.name AS item_name, l.change, l.qty_after,
               l.reason, s.full_name AS staff_name, l.logged_at
        FROM rims.inventory_log l
        JOIN rims.inventory_items i ON i.item_id = l.item_id
        LEFT JOIN rims.staff s ON s.staff_id = l.staff_id
        ORDER BY l.logged_at DESC
        LIMIT 50
    ) recent;

    RETURN jsonb_build_object(
        'inventory', v_snapshot -> 'inventory',
        'history', v_history
    );
END;
$$;

CREATE OR REPLACE FUNCTION rims.api_update_inventory(
    p_staff_id TEXT,
    p_item_id TEXT,
    p_quantity INTEGER
) RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path = rims, public AS $$
DECLARE
    v_previous INTEGER;
BEGIN
    IF rims.staff_role_of(p_staff_id) <> 'manager' THEN
        RAISE EXCEPTION 'Only the inventory manager can adjust stock' USING ERRCODE = '42501';
    END IF;
    IF p_quantity IS NULL OR p_quantity < 0 THEN
        RAISE EXCEPTION 'Stock quantity must be zero or greater';
    END IF;

    SELECT quantity INTO v_previous
    FROM rims.inventory_items
    WHERE item_id = p_item_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Inventory item % not found', p_item_id;
    END IF;

    IF v_previous <> p_quantity THEN
        UPDATE rims.inventory_items
        SET quantity = p_quantity
        WHERE item_id = p_item_id;

        INSERT INTO rims.inventory_log (item_id, change, qty_after, reason, staff_id)
        VALUES (p_item_id, p_quantity - v_previous, p_quantity, 'MANUAL_ADJUSTMENT', p_staff_id);
    END IF;

    RETURN jsonb_build_object('itemId', p_item_id, 'previous', v_previous, 'quantity', p_quantity);
END;
$$;

REVOKE ALL ON FUNCTION rims.api_signup(TEXT, TEXT, TEXT, TEXT) FROM PUBLIC;
REVOKE ALL ON FUNCTION rims.api_inventory_manager_snapshot(TEXT) FROM PUBLIC;
REVOKE ALL ON FUNCTION rims.api_update_inventory(TEXT, TEXT, INTEGER) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION rims.api_signup(TEXT, TEXT, TEXT, TEXT) TO rims_app;
GRANT EXECUTE ON FUNCTION rims.api_inventory_manager_snapshot(TEXT) TO rims_app;
GRANT EXECUTE ON FUNCTION rims.api_update_inventory(TEXT, TEXT, INTEGER) TO rims_app;

CREATE INDEX IF NOT EXISTS idx_orders_completed_at
    ON rims.orders (completed_at DESC)
    WHERE status = 'Completed';

CREATE OR REPLACE FUNCTION rims.api_inventory_manager_snapshot(p_staff_id TEXT)
RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path = rims, public AS $$
DECLARE
    v_snapshot      JSONB;
    v_history       JSONB;
    v_usage_history JSONB;
    v_weekday_means JSONB;
BEGIN
    IF rims.staff_role_of(p_staff_id) <> 'manager' THEN
        RAISE EXCEPTION 'Only the inventory manager can view stock history' USING ERRCODE = '42501';
    END IF;

    v_snapshot := rims.api_snapshot();

    SELECT COALESCE(jsonb_agg(
        jsonb_build_object(
            'id', recent.log_id,
            'itemId', recent.item_id,
            'itemName', recent.item_name,
            'change', recent.change,
            'qtyAfter', recent.qty_after,
            'reason', recent.reason,
            'staffName', recent.staff_name,
            'loggedAt', recent.logged_at
        ) ORDER BY recent.logged_at DESC
    ), '[]'::jsonb)
    INTO v_history
    FROM (
        SELECT l.log_id, l.item_id, i.name AS item_name, l.change, l.qty_after,
               l.reason, s.full_name AS staff_name, l.logged_at
        FROM rims.inventory_log l
        JOIN rims.inventory_items i ON i.item_id = l.item_id
        LEFT JOIN rims.staff s ON s.staff_id = l.staff_id
        ORDER BY l.logged_at DESC
        LIMIT 50
    ) recent;

    WITH calendar AS (
        SELECT current_date - day_offset.n AS usage_date
        FROM generate_series(1, 56) AS day_offset(n)
    ),
    daily_usage AS (
        SELECT oi.item_id, o.completed_at::date AS usage_date,
               SUM(oi.quantity)::numeric AS quantity
        FROM rims.orders o
        JOIN rims.order_items oi ON oi.order_id = o.order_id
        WHERE o.status = 'Completed'
          AND o.completed_at >= (current_date - 56)::timestamp
          AND o.completed_at < current_date::timestamp
        GROUP BY oi.item_id, o.completed_at::date
    ),
    item_days AS (
        SELECT i.item_id, i.name AS item_name, i.unit, calendar.usage_date,
               COALESCE(daily_usage.quantity, 0)::numeric AS quantity
        FROM rims.inventory_items i
        CROSS JOIN calendar
        LEFT JOIN daily_usage
          ON daily_usage.item_id = i.item_id
         AND daily_usage.usage_date = calendar.usage_date
    )
    SELECT COALESCE(jsonb_agg(
        jsonb_build_object(
            'itemId', item_days.item_id,
            'itemName', item_days.item_name,
            'usageDate', item_days.usage_date,
            'quantity', item_days.quantity
        ) ORDER BY item_days.usage_date DESC, item_days.item_name
    ), '[]'::jsonb)
    INTO v_usage_history
    FROM item_days
    WHERE item_days.quantity > 0;

    WITH calendar AS (
        SELECT current_date - day_offset.n AS usage_date
        FROM generate_series(1, 56) AS day_offset(n)
    ),
    daily_usage AS (
        SELECT oi.item_id, o.completed_at::date AS usage_date,
               SUM(oi.quantity)::numeric AS quantity
        FROM rims.orders o
        JOIN rims.order_items oi ON oi.order_id = o.order_id
        WHERE o.status = 'Completed'
          AND o.completed_at >= (current_date - 56)::timestamp
          AND o.completed_at < current_date::timestamp
        GROUP BY oi.item_id, o.completed_at::date
    ),
    item_days AS (
        SELECT i.item_id, calendar.usage_date,
               COALESCE(daily_usage.quantity, 0)::numeric AS quantity
        FROM rims.inventory_items i
        CROSS JOIN calendar
        LEFT JOIN daily_usage
          ON daily_usage.item_id = i.item_id
         AND daily_usage.usage_date = calendar.usage_date
    )
    SELECT COALESCE(jsonb_agg(
        jsonb_build_object(
            'itemId', weekday_means.item_id,
            'weekday', weekday_means.weekday,
            'meanUsage', weekday_means.mean_usage,
            'daysWithUsage', weekday_means.days_with_usage
        ) ORDER BY weekday_means.item_id, weekday_means.weekday
    ), '[]'::jsonb)
    INTO v_weekday_means
    FROM (
        SELECT item_id, EXTRACT(DOW FROM usage_date)::integer AS weekday,
               ROUND(AVG(quantity), 2) AS mean_usage,
               COUNT(*) FILTER (WHERE quantity > 0) AS days_with_usage
        FROM item_days
        GROUP BY item_id, EXTRACT(DOW FROM usage_date)
    ) weekday_means;

    RETURN jsonb_build_object(
        'inventory', v_snapshot -> 'inventory',
        'history', v_history,
        'usageHistory', v_usage_history,
        'weekdayMeans', v_weekday_means,
        'currentWeekday', EXTRACT(DOW FROM current_date)::integer
    );
END;
$$;

REVOKE ALL ON FUNCTION rims.api_inventory_manager_snapshot(TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION rims.api_inventory_manager_snapshot(TEXT) TO rims_app;

-- =====================================================================
--  Included from database/migrations/003_email_password_reset.sql
-- 003: email addresses on accounts, and password reset with a 6-digit emailed code.
-- Safe to run on a database from version 1.2; keeps all data.
-- =====================================================================
SET search_path = rims, public;

ALTER TABLE rims.staff ADD COLUMN IF NOT EXISTS email VARCHAR(254);
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'staff_email_format') THEN
        ALTER TABLE rims.staff ADD CONSTRAINT staff_email_format
            CHECK (email IS NULL OR email ~ '^[^@\s]+@[^@\s]+\.[^@\s]+$');
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_type t JOIN pg_namespace n ON n.oid = t.typnamespace
                   WHERE t.typname = 'code_purpose' AND n.nspname = 'rims') THEN
        CREATE TYPE rims.code_purpose AS ENUM ('password_reset', 'login_2fa');
    END IF;
END $$;
CREATE UNIQUE INDEX IF NOT EXISTS staff_email_lower_key ON rims.staff (lower(email)) WHERE email IS NOT NULL;

-- 6-digit codes sent by email. Only a bcrypt hash of each code is stored.
CREATE TABLE IF NOT EXISTS rims.auth_codes (
    code_id    UUID              PRIMARY KEY DEFAULT gen_random_uuid(),
    staff_id   VARCHAR(10)       NOT NULL REFERENCES rims.staff(staff_id) ON DELETE CASCADE,
    purpose    rims.code_purpose NOT NULL,
    code_hash  TEXT              NOT NULL,
    expires_at TIMESTAMPTZ       NOT NULL,
    attempts   INTEGER           NOT NULL DEFAULT 0,
    used_at    TIMESTAMPTZ
);

-- Demo accounts get placeholder emails (change them to real ones to receive codes)
UPDATE rims.staff SET email = lower(staff_id) || '@restaurant.test'
WHERE email IS NULL AND staff_id IN ('REC001', 'KIT001');

CREATE OR REPLACE FUNCTION rims.new_code() RETURNS TEXT LANGUAGE sql AS $$
    SELECT lpad(((('x' || encode(gen_random_bytes(4), 'hex'))::bit(32)::bigint) % 1000000)::text, 6, '0');
$$;

-- Creates a code for one staff member and purpose; earlier unused codes stop working.
CREATE OR REPLACE FUNCTION rims.issue_code(p_staff_id TEXT, p_purpose rims.code_purpose, p_minutes INTEGER)
RETURNS JSONB LANGUAGE plpgsql AS $$
DECLARE v_code TEXT := rims.new_code(); v_id UUID;
BEGIN
    UPDATE rims.auth_codes SET used_at = now()
    WHERE staff_id = p_staff_id AND purpose = p_purpose AND used_at IS NULL;
    INSERT INTO rims.auth_codes (staff_id, purpose, code_hash, expires_at)
    VALUES (p_staff_id, p_purpose, crypt(v_code, gen_salt('bf')), now() + make_interval(mins => p_minutes))
    RETURNING code_id INTO v_id;
    RETURN jsonb_build_object('codeId', v_id, 'code', v_code);
END $$;

-- Checks a code. Returns the staff ID when right, NULL when wrong (the attempt is counted).
-- A wrong code must NOT raise an error: that would roll back the attempt counter.
CREATE OR REPLACE FUNCTION rims.check_code(p_code_id UUID, p_code TEXT) RETURNS TEXT
LANGUAGE plpgsql AS $$
DECLARE c rims.auth_codes;
BEGIN
    SELECT * INTO c FROM rims.auth_codes WHERE code_id = p_code_id FOR UPDATE;
    IF c.code_id IS NULL OR c.used_at IS NOT NULL OR c.expires_at < now() THEN
        RAISE EXCEPTION 'This code has expired. Request a new one.';
    END IF;
    IF c.attempts >= 5 THEN
        RAISE EXCEPTION 'Too many wrong attempts. Request a new code.';
    END IF;
    IF c.code_hash <> crypt(coalesce(trim(p_code), ''), c.code_hash) THEN
        UPDATE rims.auth_codes SET attempts = attempts + 1 WHERE code_id = p_code_id;
        RETURN NULL;
    END IF;
    UPDATE rims.auth_codes SET used_at = now() WHERE code_id = p_code_id;
    RETURN c.staff_id;
END $$;

-- Sign-up now asks for an email address (used for password reset codes).
DROP FUNCTION IF EXISTS rims.api_signup(TEXT, TEXT, TEXT, TEXT);
CREATE OR REPLACE FUNCTION rims.api_signup(
    p_staff_id TEXT,
    p_full_name TEXT,
    p_role TEXT,
    p_password TEXT,
    p_email TEXT
) RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path = rims, public AS $$
DECLARE
    v_staff_id  TEXT := upper(trim(coalesce(p_staff_id, '')));
    v_full_name TEXT := trim(coalesce(p_full_name, ''));
    v_email     TEXT := lower(trim(coalesce(p_email, '')));
BEGIN
    IF v_staff_id !~ '^[A-Z][A-Z0-9]{2,9}$' THEN
        RAISE EXCEPTION 'Staff ID must be 3-10 letters or numbers and start with a letter';
    END IF;
    IF v_full_name = '' OR length(v_full_name) > 100 THEN
        RAISE EXCEPTION 'Name must be between 1 and 100 characters';
    END IF;
    IF v_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' THEN
        RAISE EXCEPTION 'Enter a valid email address';
    END IF;
    IF p_role IS NULL OR p_role NOT IN ('receptionist', 'kitchen', 'manager') THEN
        RAISE EXCEPTION 'Choose Receptionist, Kitchen Staff, or Inventory Manager';
    END IF;
    IF p_password IS NULL OR length(p_password) < 8 THEN
        RAISE EXCEPTION 'Password must be at least 8 characters';
    END IF;
    IF EXISTS (SELECT 1 FROM rims.staff WHERE lower(email) = v_email) THEN
        RAISE EXCEPTION 'An account with this email already exists. Use Forgot password to reset it.';
    END IF;

    IF p_role = 'manager' THEN
        PERFORM pg_advisory_xact_lock(74011, 1);
        IF EXISTS (SELECT 1 FROM rims.staff WHERE role = 'manager') THEN
            RAISE EXCEPTION 'An inventory manager account already exists. Contact the administrator to create another.';
        END IF;
    END IF;

    INSERT INTO rims.staff (staff_id, full_name, role, password_hash, email)
    VALUES (v_staff_id, v_full_name, p_role::rims.staff_role, crypt(p_password, gen_salt('bf')), v_email);

    RETURN jsonb_build_object('id', v_staff_id, 'name', v_full_name, 'role', p_role);
EXCEPTION
    WHEN unique_violation THEN
        RAISE EXCEPTION 'That staff ID is already registered' USING ERRCODE = '23505';
END;
$$;

-- Step 1 of a reset: by staff ID or email. Returns NULL when there is no matching
-- account with an email (the app shows the same message either way).
CREATE OR REPLACE FUNCTION rims.api_request_password_reset(p_login TEXT) RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path = rims, public AS $$
DECLARE s rims.staff; v JSONB;
BEGIN
    SELECT * INTO s FROM rims.staff
    WHERE (lower(staff_id) = lower(trim(p_login)) OR lower(email) = lower(trim(p_login)))
      AND email IS NOT NULL AND is_active;
    IF s.staff_id IS NULL THEN RETURN NULL; END IF;
    v := rims.issue_code(s.staff_id, 'password_reset', 15);
    RETURN jsonb_build_object('email', s.email, 'name', s.full_name, 'code', v->>'code');
END $$;

-- Step 2: check the code and set the new password. Returns {"ok": true} or {"error": "..."}.
CREATE OR REPLACE FUNCTION rims.api_reset_password(p_login TEXT, p_code TEXT, p_new_password TEXT) RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path = rims, public AS $$
DECLARE v_code_id UUID; v_staff TEXT;
BEGIN
    IF length(coalesce(p_new_password, '')) < 8 THEN
        RAISE EXCEPTION 'Password must be at least 8 characters';
    END IF;
    SELECT c.code_id INTO v_code_id
    FROM rims.auth_codes c JOIN rims.staff s USING (staff_id)
    WHERE (lower(s.staff_id) = lower(trim(p_login)) OR lower(s.email) = lower(trim(p_login)))
      AND c.purpose = 'password_reset' AND c.used_at IS NULL
    ORDER BY c.expires_at DESC LIMIT 1;
    IF v_code_id IS NULL THEN
        RAISE EXCEPTION 'This code has expired. Request a new one.';
    END IF;
    v_staff := rims.check_code(v_code_id, p_code);
    IF v_staff IS NULL THEN
        RETURN jsonb_build_object('error', 'That code is not right. Check the email and try again.');
    END IF;
    UPDATE rims.staff SET password_hash = crypt(p_new_password, gen_salt('bf')) WHERE staff_id = v_staff;
    RETURN jsonb_build_object('ok', TRUE);
END $$;

-- Only the api_ functions may be called by the app's login
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA rims FROM PUBLIC;
DO $$
DECLARE f RECORD;
BEGIN
    FOR f IN SELECT p.oid::regprocedure AS sig FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
             WHERE n.nspname = 'rims' AND p.proname LIKE 'api\_%'
    LOOP
        EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO rims_app', f.sig);
    END LOOP;
END $$;

-- =====================================================================
--  Included from database/migrations/004_manager_two_step_login.sql
-- 004: inventory managers sign in with their password AND a 6-digit code sent to their email.
-- Needs 003. Safe to run on a database with data.
-- =====================================================================
SET search_path = rims, public;

-- Returns:
--   {id, name, role}                  receptionist / kitchen, or a manager with no email on file
--   {twoFactor: {challengeId, email, name, code}}   a manager: the code is emailed by the app
--   NULL                              wrong staff ID / email or password
-- Managers without an email can't receive a code, so they sign in with the password alone
-- until an email is added to their account.
CREATE OR REPLACE FUNCTION rims.api_login(p_staff_id TEXT, p_password TEXT) RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path = rims, public AS $$
DECLARE s rims.staff; v JSONB;
BEGIN
    SELECT * INTO s FROM rims.staff
    WHERE (lower(staff_id) = lower(trim(p_staff_id)) OR lower(email) = lower(trim(p_staff_id)))
      AND is_active
      AND password_hash = crypt(p_password, password_hash);
    IF s.staff_id IS NULL THEN RETURN NULL; END IF;

    IF s.role = 'manager' AND s.email IS NOT NULL THEN
        v := rims.issue_code(s.staff_id, 'login_2fa', 10);
        RETURN jsonb_build_object('twoFactor', jsonb_build_object(
            'challengeId', v->>'codeId', 'email', s.email, 'name', s.full_name, 'code', v->>'code'));
    END IF;
    RETURN jsonb_build_object('id', s.staff_id, 'name', s.full_name, 'role', s.role);
END $$;

-- Second step. Returns {id, name, role}, or {"error": "..."} for a wrong code (attempt counted).
CREATE OR REPLACE FUNCTION rims.api_verify_login_code(p_challenge UUID, p_code TEXT) RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path = rims, public AS $$
DECLARE v_staff TEXT; s rims.staff;
BEGIN
    IF NOT EXISTS (SELECT 1 FROM rims.auth_codes WHERE code_id = p_challenge AND purpose = 'login_2fa') THEN
        RAISE EXCEPTION 'This code has expired. Sign in again to get a new one.';
    END IF;
    v_staff := rims.check_code(p_challenge, p_code);
    IF v_staff IS NULL THEN
        RETURN jsonb_build_object('error', 'That code is not right. Check the email and try again.');
    END IF;
    SELECT * INTO s FROM rims.staff WHERE staff_id = v_staff AND is_active;
    IF s.staff_id IS NULL THEN RAISE EXCEPTION 'This account is not active.'; END IF;
    RETURN jsonb_build_object('id', s.staff_id, 'name', s.full_name, 'role', s.role);
END $$;

REVOKE ALL ON ALL FUNCTIONS IN SCHEMA rims FROM PUBLIC;
DO $$
DECLARE f RECORD;
BEGIN
    FOR f IN SELECT p.oid::regprocedure AS sig FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
             WHERE n.nspname = 'rims' AND p.proname LIKE 'api\_%'
    LOOP
        EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO rims_app', f.sig);
    END LOOP;
END $$;

-- =====================================================================
--  Included from database/migrations/005_staff_approval.sql
-- 005: more than one inventory manager, with approval; managers can approve, disable,
-- re-enable accounts and set email addresses. Needs 003 and 004. Keeps all data.
-- =====================================================================
SET search_path = rims, public;

ALTER TABLE rims.staff ADD COLUMN IF NOT EXISTS pending_approval BOOLEAN NOT NULL DEFAULT FALSE;
ALTER TABLE rims.staff ADD COLUMN IF NOT EXISTS approved_by VARCHAR(10) REFERENCES rims.staff(staff_id);

-- Account status shown in the app: active, pending (waiting for approval) or disabled
CREATE OR REPLACE FUNCTION rims.staff_status(s rims.staff) RETURNS TEXT LANGUAGE sql IMMUTABLE AS $$
    SELECT CASE WHEN s.pending_approval THEN 'pending' WHEN s.is_active THEN 'active' ELSE 'disabled' END;
$$;

-- Sign-up: the first inventory manager is active at once; later managers wait for approval.
CREATE OR REPLACE FUNCTION rims.api_signup(
    p_staff_id TEXT,
    p_full_name TEXT,
    p_role TEXT,
    p_password TEXT,
    p_email TEXT
) RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path = rims, public AS $$
DECLARE
    v_staff_id  TEXT := upper(trim(coalesce(p_staff_id, '')));
    v_full_name TEXT := trim(coalesce(p_full_name, ''));
    v_email     TEXT := lower(trim(coalesce(p_email, '')));
    v_pending   BOOLEAN := FALSE;
BEGIN
    IF v_staff_id !~ '^[A-Z][A-Z0-9]{2,9}$' THEN
        RAISE EXCEPTION 'Staff ID must be 3-10 letters or numbers and start with a letter';
    END IF;
    IF v_full_name = '' OR length(v_full_name) > 100 THEN
        RAISE EXCEPTION 'Name must be between 1 and 100 characters';
    END IF;
    IF v_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' THEN
        RAISE EXCEPTION 'Enter a valid email address';
    END IF;
    IF p_role IS NULL OR p_role NOT IN ('receptionist', 'kitchen', 'manager') THEN
        RAISE EXCEPTION 'Choose Receptionist, Kitchen Staff, or Inventory Manager';
    END IF;
    IF p_password IS NULL OR length(p_password) < 8 THEN
        RAISE EXCEPTION 'Password must be at least 8 characters';
    END IF;
    IF EXISTS (SELECT 1 FROM rims.staff WHERE lower(email) = v_email) THEN
        RAISE EXCEPTION 'An account with this email already exists. Use Forgot password to reset it.';
    END IF;

    IF p_role = 'manager' THEN
        PERFORM pg_advisory_xact_lock(74011, 1);
        -- an inventory manager has full access, so only the first one is approved automatically
        v_pending := EXISTS (SELECT 1 FROM rims.staff WHERE role = 'manager' AND is_active);
    END IF;

    INSERT INTO rims.staff (staff_id, full_name, role, password_hash, email, is_active, pending_approval)
    VALUES (v_staff_id, v_full_name, p_role::rims.staff_role, crypt(p_password, gen_salt('bf')), v_email,
            NOT v_pending, v_pending);

    RETURN jsonb_build_object('id', v_staff_id, 'name', v_full_name, 'role', p_role,
                              'status', CASE WHEN v_pending THEN 'pending' ELSE 'active' END);
EXCEPTION
    WHEN unique_violation THEN
        RAISE EXCEPTION 'That staff ID is already registered' USING ERRCODE = '23505';
END;
$$;

-- Login: as in 004, but a right password on a pending or disabled account gets a clear message.
CREATE OR REPLACE FUNCTION rims.api_login(p_staff_id TEXT, p_password TEXT) RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path = rims, public AS $$
DECLARE s rims.staff; v JSONB;
BEGIN
    SELECT * INTO s FROM rims.staff
    WHERE (lower(staff_id) = lower(trim(p_staff_id)) OR lower(email) = lower(trim(p_staff_id)))
      AND password_hash = crypt(p_password, password_hash);
    IF s.staff_id IS NULL THEN RETURN NULL; END IF;
    IF s.pending_approval THEN
        RAISE EXCEPTION 'Your account is waiting for an inventory manager to approve it.';
    END IF;
    IF NOT s.is_active THEN
        RAISE EXCEPTION 'This account has been disabled. Ask an inventory manager.';
    END IF;

    IF s.role = 'manager' AND s.email IS NOT NULL THEN
        v := rims.issue_code(s.staff_id, 'login_2fa', 10);
        RETURN jsonb_build_object('twoFactor', jsonb_build_object(
            'challengeId', v->>'codeId', 'email', s.email, 'name', s.full_name, 'code', v->>'code'));
    END IF;
    RETURN jsonb_build_object('id', s.staff_id, 'name', s.full_name, 'role', s.role);
END $$;

CREATE OR REPLACE FUNCTION rims.require_manager(p_staff_id TEXT) RETURNS VOID LANGUAGE plpgsql AS $$
BEGIN
    IF rims.staff_role_of(p_staff_id) <> 'manager' THEN
        RAISE EXCEPTION 'Only an inventory manager can do this.' USING ERRCODE = '42501';
    END IF;
END $$;

CREATE OR REPLACE FUNCTION rims.api_staff_list(p_staff_id TEXT) RETURNS JSONB
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = rims, public AS $$
BEGIN
    PERFORM rims.require_manager(p_staff_id);
    RETURN coalesce((
        SELECT jsonb_agg(jsonb_build_object(
            'id', s.staff_id, 'name', s.full_name, 'email', s.email, 'role', s.role,
            'status', rims.staff_status(s), 'createdAt', s.created_at)
            ORDER BY s.pending_approval DESC, s.role, s.staff_id)
        FROM rims.staff s), '[]'::jsonb);
END $$;

-- p_status: 'active' (approve or re-enable) or 'disabled' (decline or disable)
CREATE OR REPLACE FUNCTION rims.api_set_staff_status(p_staff_id TEXT, p_target TEXT, p_status TEXT) RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = rims, public AS $$
BEGIN
    PERFORM rims.require_manager(p_staff_id);
    IF upper(p_target) = upper(p_staff_id) THEN
        RAISE EXCEPTION 'You can''t change your own account here.';
    END IF;
    IF p_status NOT IN ('active', 'disabled') THEN
        RAISE EXCEPTION 'Unknown account status %', p_status;
    END IF;
    UPDATE rims.staff
    SET approved_by = CASE WHEN pending_approval AND p_status = 'active' THEN p_staff_id ELSE approved_by END,
        is_active = (p_status = 'active'),
        pending_approval = FALSE
    WHERE staff_id = upper(p_target);
    IF NOT FOUND THEN RAISE EXCEPTION 'Account % not found.', p_target; END IF;
END $$;

CREATE OR REPLACE FUNCTION rims.api_set_staff_email(p_staff_id TEXT, p_target TEXT, p_email TEXT) RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = rims, public AS $$
DECLARE v_email TEXT := nullif(lower(trim(coalesce(p_email, ''))), '');
BEGIN
    PERFORM rims.require_manager(p_staff_id);
    IF v_email IS NOT NULL AND v_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' THEN
        RAISE EXCEPTION 'Enter a valid email address';
    END IF;
    UPDATE rims.staff SET email = v_email WHERE staff_id = upper(p_target);
    IF NOT FOUND THEN RAISE EXCEPTION 'Account % not found.', p_target; END IF;
EXCEPTION
    WHEN unique_violation THEN
        RAISE EXCEPTION 'Another account already uses this email.';
END $$;

-- Live updates when accounts change (e.g. a new sign-up waiting for approval)
DROP TRIGGER IF EXISTS trg_staff_changed ON rims.staff;
CREATE TRIGGER trg_staff_changed AFTER INSERT OR UPDATE OR DELETE ON rims.staff
    FOR EACH STATEMENT EXECUTE FUNCTION rims.notify_change();

REVOKE ALL ON ALL FUNCTIONS IN SCHEMA rims FROM PUBLIC;
DO $$
DECLARE f RECORD;
BEGIN
    FOR f IN SELECT p.oid::regprocedure AS sig FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
             WHERE n.nspname = 'rims' AND p.proname LIKE 'api\_%'
    LOOP
        EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO rims_app', f.sig);
    END LOOP;
END $$;

-- =====================================================================
--  Included from database/migrations/006_batches_and_items.sql
-- 006: stock is kept in batches with expiry dates; restocking; adding, editing and removing items.
-- inventory_items.quantity stays, but is now always the sum of the item's batches
-- (kept up to date by a trigger), so every screen that reads it keeps working.
-- Needs 005. Keeps all data: each item's current stock becomes one batch.
-- =====================================================================
SET search_path = rims, public;

ALTER TABLE rims.inventory_items ADD COLUMN IF NOT EXISTS shelf_life_days INTEGER CHECK (shelf_life_days > 0);
ALTER TABLE rims.inventory_items ADD COLUMN IF NOT EXISTS is_edible BOOLEAN NOT NULL DEFAULT TRUE;
ALTER TABLE rims.inventory_items ADD COLUMN IF NOT EXISTS is_active BOOLEAN NOT NULL DEFAULT TRUE;

CREATE TABLE IF NOT EXISTS rims.stock_batches (
    batch_id    BIGSERIAL   PRIMARY KEY,
    item_id     VARCHAR(10) NOT NULL REFERENCES rims.inventory_items(item_id) ON DELETE CASCADE,
    quantity    INTEGER     NOT NULL CHECK (quantity >= 0),
    received_on DATE        NOT NULL DEFAULT current_date,
    expires_on  DATE        CHECK (expires_on IS NULL OR expires_on >= received_on),
    is_active   BOOLEAN     NOT NULL DEFAULT TRUE,   -- false once used up or moved out of stock
    created_by  VARCHAR(10) REFERENCES rims.staff(staff_id),
    created_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_batches_item ON rims.stock_batches (item_id) WHERE is_active;

-- Typical shelf lives for the demo items (only fills in blanks)
UPDATE rims.inventory_items i SET shelf_life_days = v.days, is_edible = v.edible
FROM (VALUES ('Spinach', 4, TRUE), ('Chicken Breast', 3, TRUE), ('Salmon Fillet', 2, TRUE),
             ('Lamb Mince', 3, TRUE), ('Fresh Coriander', 5, TRUE), ('Prawns', 2, TRUE),
             ('Potatoes', 30, TRUE), ('Apples', 21, TRUE), ('Basmati Rice', 365, TRUE),
             ('Packaged Pasta', 365, TRUE), ('Canned Tomatoes', 730, TRUE), ('Carrots', 21, TRUE))
     AS v(name, days, edible)
WHERE i.name = v.name AND i.shelf_life_days IS NULL;

-- Current stock becomes one batch per item
INSERT INTO rims.stock_batches (item_id, quantity, received_on, expires_on)
SELECT i.item_id, i.quantity, current_date,
       CASE WHEN i.shelf_life_days IS NOT NULL THEN current_date + i.shelf_life_days END
FROM rims.inventory_items i
WHERE i.quantity > 0 AND NOT EXISTS (SELECT 1 FROM rims.stock_batches b WHERE b.item_id = i.item_id);

-- Item stock = sum of its active batches
CREATE OR REPLACE FUNCTION rims.sync_item_quantity() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    UPDATE rims.inventory_items i
    SET quantity = coalesce((SELECT sum(quantity) FROM rims.stock_batches b
                             WHERE b.item_id = i.item_id AND b.is_active), 0)
    WHERE i.item_id IN (CASE WHEN TG_OP <> 'INSERT' THEN OLD.item_id END,
                        CASE WHEN TG_OP <> 'DELETE' THEN NEW.item_id END);
    RETURN NULL;
END $$;
DROP TRIGGER IF EXISTS trg_batches_sync ON rims.stock_batches;
CREATE TRIGGER trg_batches_sync AFTER INSERT OR UPDATE OR DELETE ON rims.stock_batches
    FOR EACH ROW EXECUTE FUNCTION rims.sync_item_quantity();

-- Takes up to p_qty from an item's batches, the soonest-expiring first. Returns how much it took.
-- For orders (p_for_order) expired batches are used last, so food isn't cooked from them.
CREATE OR REPLACE FUNCTION rims.take_from_batches(p_item_id TEXT, p_qty INTEGER, p_for_order BOOLEAN DEFAULT FALSE)
RETURNS INTEGER
LANGUAGE plpgsql AS $$
DECLARE b RECORD; v_left INTEGER := p_qty; v_take INTEGER;
BEGIN
    FOR b IN SELECT batch_id, quantity FROM rims.stock_batches
             WHERE item_id = p_item_id AND is_active AND quantity > 0
             ORDER BY (p_for_order AND expires_on < current_date), expires_on NULLS LAST, received_on, batch_id
             FOR UPDATE
    LOOP
        EXIT WHEN v_left <= 0;
        v_take := least(v_left, b.quantity);
        UPDATE rims.stock_batches SET quantity = quantity - v_take,
                                      is_active = (quantity - v_take) > 0
        WHERE batch_id = b.batch_id;
        v_left := v_left - v_take;
    END LOOP;
    RETURN p_qty - v_left;
END $$;

CREATE OR REPLACE FUNCTION rims.add_batch(p_item_id TEXT, p_qty INTEGER, p_received DATE, p_expires DATE, p_staff TEXT)
RETURNS BIGINT LANGUAGE plpgsql AS $$
DECLARE v_id BIGINT; v_received DATE := coalesce(p_received, current_date);
BEGIN
    INSERT INTO rims.stock_batches (item_id, quantity, received_on, expires_on, created_by)
    SELECT p_item_id, p_qty, v_received,
           coalesce(p_expires, CASE WHEN i.shelf_life_days IS NOT NULL THEN v_received + i.shelf_life_days END),
           p_staff
    FROM rims.inventory_items i WHERE i.item_id = p_item_id
    RETURNING batch_id INTO v_id;
    RETURN v_id;
END $$;

CREATE OR REPLACE FUNCTION rims.log_stock(p_item_id TEXT, p_change INTEGER, p_reason TEXT, p_staff TEXT, p_order TEXT DEFAULT NULL)
RETURNS VOID LANGUAGE sql AS $$
    INSERT INTO rims.inventory_log (item_id, change, qty_after, reason, order_id, staff_id)
    SELECT p_item_id, p_change, quantity, p_reason, p_order, p_staff
    FROM rims.inventory_items WHERE item_id = p_item_id AND p_change <> 0;
$$;

-- Removed items are hidden everywhere but kept for history
CREATE OR REPLACE FUNCTION rims.api_snapshot() RETURNS JSONB
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = rims, public AS $$
    SELECT jsonb_build_object(
        'inventory', COALESCE((
            SELECT jsonb_agg(jsonb_build_object(
                       'id', i.item_id, 'name', i.name, 'storage', i.storage,
                       'qty', i.quantity, 'unit', i.unit, 'low', i.low_stock_level)
                   ORDER BY i.storage, i.item_id)
            FROM inventory_items i WHERE i.is_active), '[]'::jsonb),
        'orders', COALESCE((
            SELECT jsonb_agg(jsonb_strip_nulls(jsonb_build_object(
                       'id', o.order_id, 'customer', o.customer_name, 'status', o.status,
                       'createdAt', o.created_at, 'eta', o.eta, 'completedAt', o.completed_at,
                       'items', (SELECT jsonb_agg(jsonb_build_object(
                                     'itemId', oi.item_id, 'name', i.name,
                                     'qty', oi.quantity, 'unit', i.unit) ORDER BY i.name)
                                 FROM order_items oi JOIN inventory_items i USING (item_id)
                                 WHERE oi.order_id = o.order_id)))
                   ORDER BY o.created_at DESC, o.order_id DESC)
            FROM orders o), '[]'::jsonb));
$$;

-- Same as before, but removed items can't be ordered
CREATE OR REPLACE FUNCTION rims.api_place_order(p_staff_id TEXT, p_customer TEXT, p_items JSONB) RETURNS TEXT
LANGUAGE plpgsql SECURITY DEFINER SET search_path = rims, public AS $$
DECLARE
    v_role  staff_role := staff_role_of(p_staff_id);
    v_order TEXT;
    v_count INTEGER;
    v_line  RECORD;
BEGIN
    IF v_role NOT IN ('receptionist', 'manager') THEN
        RAISE EXCEPTION 'Only receptionists can place orders' USING ERRCODE = '42501';
    END IF;
    IF p_items IS NULL OR jsonb_array_length(p_items) = 0 THEN
        RAISE EXCEPTION 'An order needs at least one item';
    END IF;

    FOR v_line IN
        SELECT x."itemId" AS item_id, SUM(x.qty)::int AS qty, i.quantity AS in_stock, i.name, i.unit
        FROM jsonb_to_recordset(p_items) AS x("itemId" TEXT, qty INTEGER)
        LEFT JOIN inventory_items i ON i.item_id = x."itemId" AND i.is_active
        GROUP BY x."itemId", i.quantity, i.name, i.unit
    LOOP
        IF v_line.name IS NULL THEN
            RAISE EXCEPTION 'Unknown item %', v_line.item_id;
        END IF;
        IF v_line.qty IS NULL OR v_line.qty < 1 THEN
            RAISE EXCEPTION 'Quantity for % must be 1 or more', v_line.name;
        END IF;
        PERFORM 1 FROM inventory_items WHERE item_id = v_line.item_id FOR SHARE;
        IF v_line.qty > v_line.in_stock THEN
            RAISE EXCEPTION 'Only % % of % left', v_line.in_stock, v_line.unit, v_line.name;
        END IF;
    END LOOP;

    v_count := (SELECT count(DISTINCT x."itemId") FROM jsonb_to_recordset(p_items) AS x("itemId" TEXT));

    INSERT INTO orders (customer_name, created_by, eta)
    VALUES (trim(p_customer), p_staff_id, now() + make_interval(mins => 12 + 4 * v_count))
    RETURNING order_id INTO v_order;

    INSERT INTO order_items (order_id, item_id, quantity)
    SELECT v_order, x."itemId", SUM(x.qty)
    FROM jsonb_to_recordset(p_items) AS x("itemId" TEXT, qty INTEGER)
    GROUP BY x."itemId";

    RETURN v_order;
END $$;

-- Completing an order now takes stock from batches, soonest-expiring first
CREATE OR REPLACE FUNCTION rims.api_update_order_status(p_staff_id TEXT, p_order_id TEXT, p_status TEXT) RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = rims, public AS $$
DECLARE
    v_role    staff_role := staff_role_of(p_staff_id);
    v_current order_status;
    v_new     order_status := p_status::order_status;
    v_line    RECORD;
BEGIN
    IF v_role NOT IN ('kitchen', 'manager') THEN
        RAISE EXCEPTION 'Only kitchen staff can change order status' USING ERRCODE = '42501';
    END IF;

    SELECT status INTO v_current FROM orders WHERE order_id = p_order_id FOR UPDATE;
    IF v_current IS NULL THEN
        RAISE EXCEPTION 'Order % not found', p_order_id;
    END IF;
    IF v_current = 'Completed' OR v_new = v_current THEN
        RETURN;
    END IF;
    IF v_new = 'Pending' THEN
        RAISE EXCEPTION 'An order cannot go back to Pending';
    END IF;

    UPDATE orders
    SET status       = v_new,
        completed_at = CASE WHEN v_new = 'Completed' THEN now() END,
        completed_by = CASE WHEN v_new = 'Completed' THEN p_staff_id END
    WHERE order_id = p_order_id;

    IF v_new = 'Completed' THEN
        FOR v_line IN SELECT item_id, quantity FROM order_items WHERE order_id = p_order_id ORDER BY item_id LOOP
            PERFORM rims.log_stock(v_line.item_id, -rims.take_from_batches(v_line.item_id, v_line.quantity, TRUE),
                                   'ORDER_COMPLETED', p_staff_id, p_order_id);
        END LOOP;
    END IF;
END $$;

-- "Save count" on the Stock tab: a lower count is taken from the soonest-expiring batches,
-- a higher count is added as a new batch received today.
CREATE OR REPLACE FUNCTION rims.api_update_inventory(p_staff_id TEXT, p_item_id TEXT, p_quantity INTEGER) RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path = rims, public AS $$
DECLARE v_previous INTEGER;
BEGIN
    IF rims.staff_role_of(p_staff_id) <> 'manager' THEN
        RAISE EXCEPTION 'Only the inventory manager can adjust stock' USING ERRCODE = '42501';
    END IF;
    IF p_quantity IS NULL OR p_quantity < 0 THEN
        RAISE EXCEPTION 'Stock quantity must be zero or greater';
    END IF;
    SELECT quantity INTO v_previous FROM rims.inventory_items
    WHERE item_id = p_item_id AND is_active FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Inventory item % not found', p_item_id;
    END IF;

    IF p_quantity < v_previous THEN
        PERFORM rims.take_from_batches(p_item_id, v_previous - p_quantity);
    ELSIF p_quantity > v_previous THEN
        PERFORM rims.add_batch(p_item_id, p_quantity - v_previous, current_date, NULL, p_staff_id);
    END IF;
    PERFORM rims.log_stock(p_item_id, p_quantity - v_previous, 'MANUAL_ADJUSTMENT', p_staff_id);
    RETURN jsonb_build_object('itemId', p_item_id, 'previous', v_previous, 'quantity', p_quantity);
END $$;

-- Items with their settings, and every batch in stock
CREATE OR REPLACE FUNCTION rims.api_stock_detail(p_staff_id TEXT) RETURNS JSONB
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = rims, public AS $$
BEGIN
    PERFORM rims.require_manager(p_staff_id);
    RETURN jsonb_build_object(
        'items', coalesce((SELECT jsonb_agg(jsonb_build_object(
                    'id', i.item_id, 'name', i.name, 'storage', i.storage, 'qty', i.quantity,
                    'unit', i.unit, 'low', i.low_stock_level, 'shelfLifeDays', i.shelf_life_days,
                    'edible', i.is_edible,
                    'nextExpiry', (SELECT min(expires_on) FROM rims.stock_batches b
                                   WHERE b.item_id = i.item_id AND b.is_active))
                    ORDER BY i.storage, i.name)
                  FROM rims.inventory_items i WHERE i.is_active), '[]'::jsonb),
        'batches', coalesce((SELECT jsonb_agg(jsonb_build_object(
                    'id', b.batch_id, 'itemId', b.item_id, 'itemName', i.name, 'unit', i.unit,
                    'qty', b.quantity, 'receivedOn', b.received_on, 'expiresOn', b.expires_on,
                    'daysLeft', b.expires_on - current_date)
                    ORDER BY b.expires_on NULLS LAST, i.name, b.batch_id)
                  FROM rims.stock_batches b JOIN rims.inventory_items i USING (item_id)
                  WHERE b.is_active AND i.is_active), '[]'::jsonb),
        'today', current_date);
END $$;

CREATE OR REPLACE FUNCTION rims.api_restock(p_staff_id TEXT, p_item_id TEXT, p_quantity INTEGER,
                                            p_received DATE, p_expires DATE) RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path = rims, public AS $$
DECLARE v_batch BIGINT;
BEGIN
    PERFORM rims.require_manager(p_staff_id);
    IF p_quantity IS NULL OR p_quantity < 1 THEN
        RAISE EXCEPTION 'Enter how much arrived (1 or more).';
    END IF;
    IF p_received > current_date THEN
        RAISE EXCEPTION 'The received date can''t be in the future.';
    END IF;
    IF p_expires IS NOT NULL AND p_expires < coalesce(p_received, current_date) THEN
        RAISE EXCEPTION 'The expiry date can''t be before the received date.';
    END IF;
    PERFORM 1 FROM rims.inventory_items WHERE item_id = p_item_id AND is_active FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Inventory item % not found', p_item_id; END IF;

    v_batch := rims.add_batch(p_item_id, p_quantity, p_received, p_expires, p_staff_id);
    PERFORM rims.log_stock(p_item_id, p_quantity, 'RESTOCK', p_staff_id);
    RETURN jsonb_build_object('batchId', v_batch);
END $$;

-- Correct a batch (for example a miscounted delivery or a wrong expiry date)
CREATE OR REPLACE FUNCTION rims.api_update_batch(p_staff_id TEXT, p_batch_id BIGINT, p_quantity INTEGER, p_expires DATE)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = rims, public AS $$
DECLARE b rims.stock_batches;
BEGIN
    PERFORM rims.require_manager(p_staff_id);
    SELECT * INTO b FROM rims.stock_batches WHERE batch_id = p_batch_id AND is_active FOR UPDATE;
    IF b.batch_id IS NULL THEN RAISE EXCEPTION 'That batch is no longer in stock.'; END IF;
    IF p_quantity IS NULL OR p_quantity < 0 THEN RAISE EXCEPTION 'Quantity must be zero or greater.'; END IF;
    IF p_expires IS NOT NULL AND p_expires < b.received_on THEN
        RAISE EXCEPTION 'The expiry date can''t be before the received date (%).', b.received_on;
    END IF;
    UPDATE rims.stock_batches SET quantity = p_quantity, expires_on = p_expires, is_active = p_quantity > 0
    WHERE batch_id = p_batch_id;
    PERFORM rims.log_stock(b.item_id, p_quantity - b.quantity, 'BATCH_CORRECTION', p_staff_id);
END $$;

-- Add a new item (p_item_id NULL) or change an existing one
CREATE OR REPLACE FUNCTION rims.api_save_item(p_staff_id TEXT, p_item_id TEXT, p_name TEXT, p_storage TEXT,
                                              p_unit TEXT, p_low INTEGER, p_shelf_life INTEGER, p_edible BOOLEAN)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = rims, public AS $$
DECLARE
    v_name TEXT := trim(coalesce(p_name, ''));
    v_unit TEXT := trim(coalesce(p_unit, ''));
    v_id   TEXT := p_item_id;
    v_prefix TEXT;
BEGIN
    PERFORM rims.require_manager(p_staff_id);
    IF v_name = '' OR length(v_name) > 100 THEN RAISE EXCEPTION 'Give the item a name (up to 100 characters).'; END IF;
    IF v_unit = '' OR length(v_unit) > 20 THEN RAISE EXCEPTION 'Give a unit such as kg, pack or bunch.'; END IF;
    IF p_storage NOT IN ('Hot', 'Cold') THEN RAISE EXCEPTION 'Storage must be Hot or Cold.'; END IF;
    IF p_low IS NULL OR p_low < 0 THEN RAISE EXCEPTION 'Low-stock level must be zero or greater.'; END IF;
    IF p_shelf_life IS NOT NULL AND p_shelf_life < 1 THEN RAISE EXCEPTION 'Shelf life must be at least 1 day.'; END IF;

    IF v_id IS NULL THEN
        -- re-adding a removed item brings it back with its history
        SELECT item_id INTO v_id FROM rims.inventory_items WHERE lower(name) = lower(v_name) AND NOT is_active;
        IF v_id IS NULL THEN
            IF EXISTS (SELECT 1 FROM rims.inventory_items WHERE lower(name) = lower(v_name)) THEN
                RAISE EXCEPTION 'An item called % already exists.', v_name;
            END IF;
            v_prefix := CASE WHEN p_storage = 'Hot' THEN 'I' ELSE 'C' END;
            PERFORM pg_advisory_xact_lock(74011, 2);
            SELECT v_prefix || (coalesce(max(substring(item_id FROM 2)::int), 0) + 1) INTO v_id
            FROM rims.inventory_items WHERE item_id ~ ('^' || v_prefix || '[0-9]+$');
            INSERT INTO rims.inventory_items (item_id, name, storage, quantity, unit, low_stock_level, shelf_life_days, is_edible)
            VALUES (v_id, v_name, p_storage::storage_type, 0, v_unit, p_low, p_shelf_life, coalesce(p_edible, TRUE));
            RETURN jsonb_build_object('id', v_id, 'created', TRUE);
        END IF;
    END IF;

    UPDATE rims.inventory_items
    SET name = v_name, storage = p_storage::storage_type, unit = v_unit, low_stock_level = p_low,
        shelf_life_days = p_shelf_life, is_edible = coalesce(p_edible, TRUE), is_active = TRUE
    WHERE item_id = v_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Inventory item % not found', v_id; END IF;
    RETURN jsonb_build_object('id', v_id, 'created', p_item_id IS NULL);
EXCEPTION
    WHEN unique_violation THEN RAISE EXCEPTION 'An item called % already exists.', v_name;
END $$;

-- Remove an item from the menu of stock. Its remaining stock is written off; history is kept.
CREATE OR REPLACE FUNCTION rims.api_delete_item(p_staff_id TEXT, p_item_id TEXT) RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = rims, public AS $$
DECLARE v_qty INTEGER;
BEGIN
    PERFORM rims.require_manager(p_staff_id);
    SELECT quantity INTO v_qty FROM rims.inventory_items WHERE item_id = p_item_id AND is_active FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Inventory item % not found', p_item_id; END IF;
    IF EXISTS (SELECT 1 FROM rims.order_items oi JOIN rims.orders o USING (order_id)
               WHERE oi.item_id = p_item_id AND o.status <> 'Completed') THEN
        RAISE EXCEPTION 'This item is in an order that isn''t finished yet. Try again once the kitchen completes it.';
    END IF;
    PERFORM rims.take_from_batches(p_item_id, v_qty);
    PERFORM rims.log_stock(p_item_id, -v_qty, 'ITEM_REMOVED', p_staff_id);
    UPDATE rims.inventory_items SET is_active = FALSE WHERE item_id = p_item_id;
END $$;

-- Demo data now comes in batches; Spinach and Salmon have a batch that is close to (or past) expiry
CREATE OR REPLACE FUNCTION rims.seed_demo_data() RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = rims, public AS $$
BEGIN
    TRUNCATE inventory_log, order_items, orders, stock_batches, inventory_items RESTART IDENTITY CASCADE;
    PERFORM setval('order_number_seq', 1025, false);

    INSERT INTO inventory_items (item_id, name, storage, quantity, unit, low_stock_level, shelf_life_days, is_edible) VALUES
        ('I1', 'Spinach',         'Hot', 0, 'kg',    4,   4, TRUE),
        ('I2', 'Chicken Breast',  'Hot', 0, 'kg',    8,   3, TRUE),
        ('I3', 'Salmon Fillet',   'Hot', 0, 'kg',    4,   2, TRUE),
        ('I4', 'Lamb Mince',      'Hot', 0, 'kg',    4,   3, TRUE),
        ('I5', 'Fresh Coriander', 'Hot', 0, 'bunch', 5,   5, TRUE),
        ('I6', 'Prawns',          'Hot', 0, 'kg',    5,   2, TRUE),
        ('C1', 'Potatoes',        'Cold', 0, 'kg',   15,  30, TRUE),
        ('C2', 'Apples',          'Cold', 0, 'kg',    8,  21, TRUE),
        ('C3', 'Basmati Rice',    'Cold', 0, 'kg',   20, 365, TRUE),
        ('C4', 'Packaged Pasta',  'Cold', 0, 'pack', 10, 365, TRUE),
        ('C5', 'Canned Tomatoes', 'Cold', 0, 'can',  10, 730, TRUE),
        ('C6', 'Carrots',         'Cold', 0, 'kg',    6,  21, TRUE);

    INSERT INTO stock_batches (item_id, quantity, received_on, expires_on) VALUES
        ('I1',  2, current_date - 5, current_date - 1),
        ('I1', 10, current_date - 1, current_date + 3),
        ('I2', 25, current_date - 1, current_date + 2),
        ('I3',  3, current_date - 1, current_date + 1),
        ('I4',  9, current_date,     current_date + 3),
        ('I6', 14, current_date,     current_date + 2),
        ('C1', 40, current_date - 10, current_date + 20),
        ('C1', 20, current_date - 2,  current_date + 28),
        ('C2', 30, current_date - 3,  current_date + 18),
        ('C3', 80, current_date - 30, current_date + 335),
        ('C4', 45, current_date - 20, current_date + 345),
        ('C5',  6, current_date - 60, current_date + 670),
        ('C6', 22, current_date - 4,  current_date + 17);

    INSERT INTO orders (order_id, customer_name, status, created_by, created_at, eta, completed_at, completed_by) VALUES
        ('ORD1021', 'Meera Iyer',    'Completed', 'REC001', now() - interval '95 min', now() - interval '75 min', now() - interval '70 min', 'KIT001'),
        ('ORD1022', 'Karan Shah',    'Completed', 'REC001', now() - interval '60 min', now() - interval '40 min', now() - interval '38 min', 'KIT001'),
        ('ORD1023', 'Anita D''Souza', 'Preparing', 'REC001', now() - interval '14 min', now() + interval '6 min',  NULL, NULL),
        ('ORD1024', 'Rohit Menon',   'Pending',   'REC001', now() - interval '4 min',  now() + interval '16 min', NULL, NULL);

    INSERT INTO order_items (order_id, item_id, quantity) VALUES
        ('ORD1021', 'C3', 2), ('ORD1021', 'I2', 3),
        ('ORD1022', 'I3', 1),
        ('ORD1023', 'C4', 4), ('ORD1023', 'C6', 2),
        ('ORD1024', 'I6', 2), ('ORD1024', 'I1', 1);
END $$;

DROP TRIGGER IF EXISTS trg_batches_changed ON rims.stock_batches;
CREATE TRIGGER trg_batches_changed AFTER INSERT OR UPDATE OR DELETE ON rims.stock_batches
    FOR EACH STATEMENT EXECUTE FUNCTION rims.notify_change();

REVOKE ALL ON ALL TABLES IN SCHEMA rims FROM PUBLIC;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA rims FROM PUBLIC;
DO $$
DECLARE f RECORD;
BEGIN
    FOR f IN SELECT p.oid::regprocedure AS sig FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
             WHERE n.nspname = 'rims' AND p.proname LIKE 'api\_%'
    LOOP
        EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO rims_app', f.sig);
    END LOOP;
END $$;

-- =====================================================================
--  Included from database/migrations/007_sustainability.sql
-- 007: sustainability section and the automatic inventory controller. Needs 006. Keeps all data.
--   * Stock that can't be used any more is moved out of a batch into the sustainability section.
--   * Each category has one use when the section is cleared:
--       edible -> charity, biodegradable -> fertilizer, non-biodegradable -> recycling
--   * The controller (run by the app every 5 minutes, and by "Close the day") moves:
--       hot-storage stock received on an earlier day      -> end of day
--       cold-storage batches on or past their expiry date -> expired (biodegradable)
--       cold-storage batches held 30 days or more         -> freshness rule
-- =====================================================================
SET search_path = rims, public;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_type WHERE typname = 'sust_category') THEN
        CREATE TYPE rims.sust_category AS ENUM ('edible', 'biodegradable', 'non_biodegradable');
        CREATE TYPE rims.sust_reason   AS ENUM ('manual', 'end_of_day', 'expired', 'max_hold_period');
        CREATE TYPE rims.sust_use      AS ENUM ('charity', 'fertilizer', 'recycling');
    END IF;
END $$;

CREATE TABLE IF NOT EXISTS rims.sustainability_items (
    sust_id     SERIAL        PRIMARY KEY,
    item_id     VARCHAR(10)   REFERENCES rims.inventory_items(item_id) ON DELETE CASCADE,  -- NULL for packaging etc.
    batch_id    BIGINT        REFERENCES rims.stock_batches(batch_id) ON DELETE SET NULL,
    description VARCHAR(150)  NOT NULL,
    quantity    INTEGER       NOT NULL CHECK (quantity > 0),
    unit        VARCHAR(20)   NOT NULL,
    category    rims.sust_category NOT NULL,
    reason      rims.sust_reason   NOT NULL,
    moved_at    TIMESTAMPTZ   NOT NULL DEFAULT now(),
    moved_by    VARCHAR(10)   REFERENCES rims.staff(staff_id),      -- NULL = moved automatically
    cleared_at  TIMESTAMPTZ,
    used_for    rims.sust_use,
    cleared_by  VARCHAR(10)   REFERENCES rims.staff(staff_id),
    CHECK ((cleared_at IS NULL) = (used_for IS NULL)),
    CHECK (used_for IS NULL
        OR (category = 'edible'            AND used_for = 'charity')
        OR (category = 'biodegradable'     AND used_for = 'fertilizer')
        OR (category = 'non_biodegradable' AND used_for = 'recycling'))
);
CREATE INDEX IF NOT EXISTS idx_sust_open ON rims.sustainability_items (moved_at) WHERE cleared_at IS NULL;

DROP TRIGGER IF EXISTS trg_sust_changed ON rims.sustainability_items;
CREATE TRIGGER trg_sust_changed AFTER INSERT OR UPDATE OR DELETE ON rims.sustainability_items
    FOR EACH STATEMENT EXECUTE FUNCTION rims.notify_change();

CREATE OR REPLACE FUNCTION rims.max_hold_days() RETURNS INTEGER LANGUAGE sql IMMUTABLE AS 'SELECT 30';

-- Move part (or all) of one batch into the sustainability section
CREATE OR REPLACE FUNCTION rims.move_batch(p_batch BIGINT, p_qty INTEGER, p_category rims.sust_category,
                                           p_reason rims.sust_reason, p_staff TEXT)
RETURNS VOID LANGUAGE plpgsql AS $$
DECLARE b RECORD;
BEGIN
    SELECT sb.*, i.name, i.unit INTO b
    FROM rims.stock_batches sb JOIN rims.inventory_items i USING (item_id)
    WHERE sb.batch_id = p_batch FOR UPDATE OF sb;
    IF b.batch_id IS NULL OR NOT b.is_active THEN
        RAISE EXCEPTION 'That batch has no stock left.';
    END IF;
    IF p_qty IS NULL OR p_qty < 1 OR p_qty > b.quantity THEN
        RAISE EXCEPTION 'Choose between 1 and % %.', b.quantity, b.unit;
    END IF;

    UPDATE rims.stock_batches
    SET quantity = quantity - p_qty, is_active = quantity - p_qty > 0
    WHERE batch_id = p_batch;

    INSERT INTO rims.sustainability_items (item_id, batch_id, description, quantity, unit, category, reason, moved_by)
    VALUES (b.item_id, p_batch,
            b.name || ' (received ' || to_char(b.received_on, 'DD Mon') || ')', p_qty, b.unit, p_category, p_reason, p_staff);

    PERFORM rims.log_stock(b.item_id, -p_qty, 'MOVED_TO_SUSTAINABILITY', p_staff);
END $$;

-- Open entries, totals and the last time the section was cleared
CREATE OR REPLACE FUNCTION rims.api_sustainability(p_staff_id TEXT) RETURNS JSONB
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = rims, public AS $$
BEGIN
    PERFORM rims.require_manager(p_staff_id);
    RETURN jsonb_build_object(
        'open', coalesce((
            SELECT jsonb_agg(jsonb_build_object(
                       'id', x.sust_id, 'description', x.description, 'qty', x.quantity, 'unit', x.unit,
                       'category', x.category, 'reason', x.reason, 'movedAt', x.moved_at,
                       'movedBy', coalesce(st.full_name, CASE WHEN x.reason = 'manual' THEN 'Staff' ELSE 'Automatic' END))
                   ORDER BY x.moved_at DESC, x.sust_id DESC)
            FROM rims.sustainability_items x LEFT JOIN rims.staff st ON st.staff_id = x.moved_by
            WHERE x.cleared_at IS NULL), '[]'::jsonb),
        'lastClearance', (SELECT max(cleared_at) FROM rims.sustainability_items));
END $$;

-- Move part of a batch by hand (spoiled, damaged, surplus)
CREATE OR REPLACE FUNCTION rims.api_move_to_sustainability(p_staff_id TEXT, p_batch_id BIGINT, p_qty INTEGER, p_category TEXT)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = rims, public AS $$
BEGIN
    PERFORM rims.require_manager(p_staff_id);
    IF p_category IS NULL OR p_category NOT IN ('edible', 'biodegradable', 'non_biodegradable') THEN
        RAISE EXCEPTION 'Choose a category.';
    END IF;
    PERFORM rims.move_batch(p_batch_id, p_qty, p_category::rims.sust_category, 'manual', p_staff_id);
END $$;

-- Log something that isn't a stock item, e.g. packaging for recycling
CREATE OR REPLACE FUNCTION rims.api_add_sustainability(p_staff_id TEXT, p_description TEXT, p_qty INTEGER,
                                                       p_unit TEXT, p_category TEXT)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = rims, public AS $$
BEGIN
    PERFORM rims.require_manager(p_staff_id);
    IF coalesce(trim(p_description), '') = '' THEN RAISE EXCEPTION 'Describe what is being added.'; END IF;
    IF length(trim(p_description)) > 150 THEN RAISE EXCEPTION 'Keep the description under 150 characters.'; END IF;
    IF coalesce(p_qty, 0) < 1 THEN RAISE EXCEPTION 'Enter a quantity of 1 or more.'; END IF;
    IF p_category IS NULL OR p_category NOT IN ('edible', 'biodegradable', 'non_biodegradable') THEN
        RAISE EXCEPTION 'Choose a category.';
    END IF;
    INSERT INTO rims.sustainability_items (description, quantity, unit, category, reason, moved_by)
    VALUES (trim(p_description), p_qty, coalesce(nullif(trim(p_unit), ''), 'pcs'),
            p_category::rims.sust_category, 'manual', p_staff_id);
END $$;

CREATE OR REPLACE FUNCTION rims.api_set_sustainability_category(p_staff_id TEXT, p_sust_id INTEGER, p_category TEXT)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = rims, public AS $$
BEGIN
    PERFORM rims.require_manager(p_staff_id);
    IF p_category IS NULL OR p_category NOT IN ('edible', 'biodegradable', 'non_biodegradable') THEN
        RAISE EXCEPTION 'Choose a category.';
    END IF;
    UPDATE rims.sustainability_items SET category = p_category::rims.sust_category
    WHERE sust_id = p_sust_id AND cleared_at IS NULL;
    IF NOT FOUND THEN RAISE EXCEPTION 'This entry has already been cleared.'; END IF;
END $$;

-- End of week: empty the section. Returns how many entries went to each use.
CREATE OR REPLACE FUNCTION rims.api_clear_sustainability(p_staff_id TEXT) RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path = rims, public AS $$
DECLARE v_result JSONB;
BEGIN
    PERFORM rims.require_manager(p_staff_id);
    WITH cleared AS (
        UPDATE rims.sustainability_items
        SET cleared_at = now(), cleared_by = p_staff_id,
            used_for = CASE category WHEN 'edible' THEN 'charity'::rims.sust_use
                                     WHEN 'biodegradable' THEN 'fertilizer'::rims.sust_use
                                     ELSE 'recycling'::rims.sust_use END
        WHERE cleared_at IS NULL
        RETURNING used_for
    )
    SELECT coalesce(jsonb_object_agg(used_for, n), '{}'::jsonb) INTO v_result
    FROM (SELECT used_for, count(*) AS n FROM cleared GROUP BY used_for) t;
    IF v_result = '{}'::jsonb THEN RAISE EXCEPTION 'The sustainability section is already empty.'; END IF;
    RETURN v_result;
END $$;

-- The automatic inventory controller. Safe to run at any time.
-- p_staff_id NULL = the app's timer. p_close_day = TRUE (a manager's "Close the day") also moves today's hot stock.
CREATE OR REPLACE FUNCTION rims.api_run_controller(p_staff_id TEXT, p_close_day BOOLEAN DEFAULT FALSE) RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path = rims, public AS $$
DECLARE
    b      RECORD;
    n_hot  INTEGER := 0;
    n_exp  INTEGER := 0;
    n_hold INTEGER := 0;
BEGIN
    IF p_staff_id IS NOT NULL THEN
        PERFORM rims.require_manager(p_staff_id);
    ELSIF p_close_day THEN
        RAISE EXCEPTION 'Only an inventory manager can close the day.';
    END IF;

    FOR b IN
        SELECT sb.batch_id, sb.quantity, sb.received_on, sb.expires_on, i.storage, i.is_edible
        FROM rims.stock_batches sb JOIN rims.inventory_items i USING (item_id)
        WHERE sb.is_active AND sb.quantity > 0 AND i.is_active
        ORDER BY sb.batch_id
        FOR UPDATE OF sb SKIP LOCKED
    LOOP
        IF b.storage = 'Hot' AND (b.received_on < current_date OR p_close_day) THEN
            PERFORM rims.move_batch(b.batch_id, b.quantity,
                CASE WHEN b.is_edible THEN 'edible'::rims.sust_category ELSE 'biodegradable' END,
                'end_of_day', p_staff_id);
            n_hot := n_hot + 1;
        ELSIF b.storage = 'Cold' AND b.expires_on <= current_date THEN
            PERFORM rims.move_batch(b.batch_id, b.quantity, 'biodegradable', 'expired', p_staff_id);
            n_exp := n_exp + 1;
        ELSIF b.storage = 'Cold' AND b.received_on + rims.max_hold_days() <= current_date THEN
            PERFORM rims.move_batch(b.batch_id, b.quantity,
                CASE WHEN b.is_edible THEN 'edible'::rims.sust_category ELSE 'biodegradable' END,
                'max_hold_period', p_staff_id);
            n_hold := n_hold + 1;
        END IF;
    END LOOP;
    RETURN jsonb_build_object('hotEndOfDay', n_hot, 'coldExpired', n_exp, 'coldHeld30Days', n_hold);
END $$;

-- Demo data: hot stock arrives today; one cold batch is past its date and one has been held 32 days,
-- so the controller has something to move. A few earlier entries fill the weekly report.
CREATE OR REPLACE FUNCTION rims.seed_demo_data() RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = rims, public AS $$
BEGIN
    TRUNCATE inventory_log, sustainability_items, order_items, orders, stock_batches, inventory_items RESTART IDENTITY CASCADE;
    PERFORM setval('order_number_seq', 1025, false);

    INSERT INTO inventory_items (item_id, name, storage, quantity, unit, low_stock_level, shelf_life_days, is_edible) VALUES
        ('I1', 'Spinach',         'Hot', 0, 'kg',    4,   4, TRUE),
        ('I2', 'Chicken Breast',  'Hot', 0, 'kg',    8,   3, TRUE),
        ('I3', 'Salmon Fillet',   'Hot', 0, 'kg',    4,   2, TRUE),
        ('I4', 'Lamb Mince',      'Hot', 0, 'kg',    4,   3, TRUE),
        ('I5', 'Fresh Coriander', 'Hot', 0, 'bunch', 5,   5, TRUE),
        ('I6', 'Prawns',          'Hot', 0, 'kg',    5,   2, TRUE),
        ('C1', 'Potatoes',        'Cold', 0, 'kg',   15,  60, TRUE),
        ('C2', 'Apples',          'Cold', 0, 'kg',    8,  21, TRUE),
        ('C3', 'Basmati Rice',    'Cold', 0, 'kg',   20, 365, TRUE),
        ('C4', 'Packaged Pasta',  'Cold', 0, 'pack', 10, 365, TRUE),
        ('C5', 'Canned Tomatoes', 'Cold', 0, 'can',  10, 730, TRUE),
        ('C6', 'Carrots',         'Cold', 0, 'kg',    6,  21, TRUE);

    INSERT INTO stock_batches (item_id, quantity, received_on, expires_on) VALUES
        ('I1', 12, current_date, current_date + 4),
        ('I2', 25, current_date, current_date + 3),
        ('I3',  3, current_date, current_date + 2),
        ('I4',  9, current_date, current_date + 3),
        ('I6', 14, current_date, current_date + 2),
        ('C1', 10, current_date - 32, current_date + 28),   -- held 32 days: freshness rule
        ('C1', 50, current_date - 2,  current_date + 58),
        ('C2',  4, current_date - 22, current_date - 1),    -- past its date
        ('C2', 26, current_date - 3,  current_date + 18),
        ('C3', 80, current_date - 20, current_date + 345),
        ('C4', 45, current_date - 20, current_date + 345),
        ('C5',  6, current_date - 25, current_date + 705),
        ('C6', 22, current_date - 4,  current_date + 17);

    INSERT INTO sustainability_items (item_id, description, quantity, unit, category, reason, moved_at, cleared_at, used_for) VALUES
        ('I2', 'Chicken Breast (end of day)', 3, 'kg', 'edible', 'end_of_day', now() - interval '5 days', now() - interval '4 days', 'charity'),
        ('C6', 'Carrots (expired)',           2, 'kg', 'biodegradable', 'expired', now() - interval '4 days', now() - interval '4 days', 'fertilizer'),
        (NULL, 'Cardboard delivery boxes',    6, 'pcs', 'non_biodegradable', 'manual', now() - interval '3 days', NULL, NULL),
        ('I1', 'Spinach (end of day)',        1, 'kg', 'edible', 'end_of_day', now() - interval '1 day', NULL, NULL);

    INSERT INTO orders (order_id, customer_name, status, created_by, created_at, eta, completed_at, completed_by) VALUES
        ('ORD1021', 'Meera Iyer',    'Completed', 'REC001', now() - interval '95 min', now() - interval '75 min', now() - interval '70 min', 'KIT001'),
        ('ORD1022', 'Karan Shah',    'Completed', 'REC001', now() - interval '60 min', now() - interval '40 min', now() - interval '38 min', 'KIT001'),
        ('ORD1023', 'Anita D''Souza', 'Preparing', 'REC001', now() - interval '14 min', now() + interval '6 min',  NULL, NULL),
        ('ORD1024', 'Rohit Menon',   'Pending',   'REC001', now() - interval '4 min',  now() + interval '16 min', NULL, NULL);

    INSERT INTO order_items (order_id, item_id, quantity) VALUES
        ('ORD1021', 'C3', 2), ('ORD1021', 'I2', 3),
        ('ORD1022', 'I3', 1),
        ('ORD1023', 'C4', 4), ('ORD1023', 'C6', 2),
        ('ORD1024', 'I6', 2), ('ORD1024', 'I1', 1);
END $$;

REVOKE ALL ON ALL TABLES IN SCHEMA rims FROM PUBLIC;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA rims FROM PUBLIC;
DO $$
DECLARE f RECORD;
BEGIN
    FOR f IN SELECT p.oid::regprocedure AS sig FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
             WHERE n.nspname = 'rims' AND p.proname LIKE 'api\_%'
    LOOP
        EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO rims_app', f.sig);
    END LOOP;
END $$;

-- =====================================================================
--  Included from database/migrations/008_reports.sql
-- 008: end-of-day inventory report and weekly sustainability report. Needs 007. Read-only; keeps all data.
-- =====================================================================
SET search_path = rims, public;

CREATE INDEX IF NOT EXISTS idx_log_time ON rims.inventory_log (logged_at);

-- One day: orders, and per item what came in, what orders used, what moved out, corrections and closing stock
CREATE OR REPLACE FUNCTION rims.api_daily_report(p_staff_id TEXT, p_date DATE) RETURNS JSONB
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = rims, public AS $$
DECLARE v_date DATE := coalesce(p_date, current_date);
BEGIN
    PERFORM rims.require_manager(p_staff_id);
    IF v_date > current_date THEN RAISE EXCEPTION 'Choose today or an earlier day.'; END IF;
    RETURN jsonb_build_object(
        'date', v_date,
        'ordersPlaced', (SELECT count(*) FROM rims.orders WHERE created_at::date = v_date),
        'ordersCompleted', (SELECT count(*) FROM rims.orders WHERE completed_at::date = v_date),
        'items', coalesce((
            SELECT jsonb_agg(row_to_json(r)::jsonb ORDER BY r.storage, r.name) FROM (
                SELECT i.item_id AS id, i.name, i.storage, i.unit, i.low_stock_level AS low,
                    coalesce(sum(l.change) FILTER (WHERE l.reason = 'RESTOCK' AND l.logged_at::date = v_date), 0) AS restocked,
                    -coalesce(sum(l.change) FILTER (WHERE l.reason = 'ORDER_COMPLETED' AND l.logged_at::date = v_date), 0) AS used,
                    -coalesce(sum(l.change) FILTER (WHERE l.reason = 'MOVED_TO_SUSTAINABILITY' AND l.logged_at::date = v_date), 0) AS "movedOut",
                    coalesce(sum(l.change) FILTER (WHERE l.reason IN ('MANUAL_ADJUSTMENT', 'BATCH_CORRECTION', 'ITEM_REMOVED')
                                                     AND l.logged_at::date = v_date), 0) AS adjusted,
                    i.quantity - coalesce(sum(l.change) FILTER (WHERE l.logged_at::date > v_date), 0) AS "closingStock"
                FROM rims.inventory_items i LEFT JOIN rims.inventory_log l USING (item_id)
                WHERE i.is_active
                   OR EXISTS (SELECT 1 FROM rims.inventory_log x WHERE x.item_id = i.item_id AND x.logged_at::date = v_date)
                GROUP BY i.item_id) r), '[]'::jsonb),
        'transfers', coalesce((
            SELECT jsonb_agg(jsonb_build_object('description', x.description, 'qty', x.quantity, 'unit', x.unit,
                                                'category', x.category, 'reason', x.reason, 'movedAt', x.moved_at)
                             ORDER BY x.moved_at)
            FROM rims.sustainability_items x WHERE x.moved_at::date = v_date), '[]'::jsonb));
END $$;

-- Seven days ending p_week_end: what went into the sustainability section, why, and where it went
CREATE OR REPLACE FUNCTION rims.api_weekly_report(p_staff_id TEXT, p_week_end DATE) RETURNS JSONB
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = rims, public AS $$
DECLARE v_end DATE := coalesce(p_week_end, current_date); v_start DATE := coalesce(p_week_end, current_date) - 6;
BEGIN
    PERFORM rims.require_manager(p_staff_id);
    RETURN jsonb_build_object(
        'from', v_start, 'to', v_end,
        'byCategory', coalesce((
            SELECT jsonb_agg(jsonb_build_object('category', category, 'entries', entries, 'quantities', quantities)
                             ORDER BY category)
            FROM (SELECT category, sum(n)::int AS entries, jsonb_object_agg(unit, qty) AS quantities
                  FROM (SELECT category, unit, count(*) AS n, sum(quantity) AS qty
                        FROM rims.sustainability_items WHERE moved_at::date BETWEEN v_start AND v_end
                        GROUP BY category, unit) u
                  GROUP BY category) c), '[]'::jsonb),
        'byReason', coalesce((
            SELECT jsonb_object_agg(reason, n) FROM (
                SELECT reason, count(*) AS n FROM rims.sustainability_items
                WHERE moved_at::date BETWEEN v_start AND v_end GROUP BY reason) t), '{}'::jsonb),
        'cleared', coalesce((
            SELECT jsonb_object_agg(used_for, n) FROM (
                SELECT used_for, count(*) AS n FROM rims.sustainability_items
                WHERE cleared_at::date BETWEEN v_start AND v_end GROUP BY used_for) t), '{}'::jsonb),
        'ordersCompleted', (SELECT count(*) FROM rims.orders WHERE completed_at::date BETWEEN v_start AND v_end),
        'entries', coalesce((
            SELECT jsonb_agg(jsonb_build_object('description', description, 'qty', quantity, 'unit', unit,
                       'category', category, 'reason', reason, 'movedAt', moved_at, 'usedFor', used_for)
                       ORDER BY moved_at)
            FROM rims.sustainability_items WHERE moved_at::date BETWEEN v_start AND v_end), '[]'::jsonb));
END $$;

REVOKE ALL ON ALL FUNCTIONS IN SCHEMA rims FROM PUBLIC;
DO $$
DECLARE f RECORD;
BEGIN
    FOR f IN SELECT p.oid::regprocedure AS sig FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
             WHERE n.nspname = 'rims' AND p.proname LIKE 'api\_%'
    LOOP
        EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO rims_app', f.sig);
    END LOOP;
END $$;

-- =====================================================================
--  Included from database/migrations/009_remove_manager_approval.sql
-- 009: remove the manager approval step for now. New inventory managers can sign in at once,
-- and anyone still waiting for approval is let in. Needs 005. Keeps all data.
-- (The pending_approval column stays, unused, so approval can come back later.)
-- =====================================================================
SET search_path = rims, public;

-- Sign-up: every account, including inventory managers, can sign in at once (no approval step).
CREATE OR REPLACE FUNCTION rims.api_signup(
    p_staff_id TEXT,
    p_full_name TEXT,
    p_role TEXT,
    p_password TEXT,
    p_email TEXT
) RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path = rims, public AS $$
DECLARE
    v_staff_id  TEXT := upper(trim(coalesce(p_staff_id, '')));
    v_full_name TEXT := trim(coalesce(p_full_name, ''));
    v_email     TEXT := lower(trim(coalesce(p_email, '')));
BEGIN
    IF v_staff_id !~ '^[A-Z][A-Z0-9]{2,9}$' THEN
        RAISE EXCEPTION 'Staff ID must be 3-10 letters or numbers and start with a letter';
    END IF;
    IF v_full_name = '' OR length(v_full_name) > 100 THEN
        RAISE EXCEPTION 'Name must be between 1 and 100 characters';
    END IF;
    IF v_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' THEN
        RAISE EXCEPTION 'Enter a valid email address';
    END IF;
    IF p_role IS NULL OR p_role NOT IN ('receptionist', 'kitchen', 'manager') THEN
        RAISE EXCEPTION 'Choose Receptionist, Kitchen Staff, or Inventory Manager';
    END IF;
    IF p_password IS NULL OR length(p_password) < 8 THEN
        RAISE EXCEPTION 'Password must be at least 8 characters';
    END IF;
    IF EXISTS (SELECT 1 FROM rims.staff WHERE lower(email) = v_email) THEN
        RAISE EXCEPTION 'An account with this email already exists. Use Forgot password to reset it.';
    END IF;

    INSERT INTO rims.staff (staff_id, full_name, role, password_hash, email, is_active, pending_approval)
    VALUES (v_staff_id, v_full_name, p_role::rims.staff_role, crypt(p_password, gen_salt('bf')), v_email, TRUE, FALSE);

    RETURN jsonb_build_object('id', v_staff_id, 'name', v_full_name, 'role', p_role,
                              'status', 'active');
EXCEPTION
    WHEN unique_violation THEN
        RAISE EXCEPTION 'That staff ID is already registered' USING ERRCODE = '23505';
END;
$$;

UPDATE rims.staff SET is_active = TRUE, pending_approval = FALSE WHERE pending_approval;

REVOKE ALL ON ALL FUNCTIONS IN SCHEMA rims FROM PUBLIC;
DO $$
DECLARE f RECORD;
BEGIN
    FOR f IN SELECT p.oid::regprocedure AS sig FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
             WHERE n.nspname = 'rims' AND p.proname LIKE 'api\_%'
    LOOP
        EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO rims_app', f.sig);
    END LOOP;
END $$;

-- =====================================================================
--  Included from database/migrations/010_remove_email.sql
-- 010: remove the email feature. Accounts are a staff ID and a password again:
-- no email address, no forgot-password codes and no emailed sign-in codes for managers.
-- Needs 009. Keeps every account and password; deletes stored email addresses and codes.
-- =====================================================================
SET search_path = rims, public;

-- Functions that used email
DROP FUNCTION IF EXISTS rims.api_request_password_reset(TEXT);
DROP FUNCTION IF EXISTS rims.api_reset_password(TEXT, TEXT, TEXT);
DROP FUNCTION IF EXISTS rims.api_verify_login_code(UUID, TEXT);
DROP FUNCTION IF EXISTS rims.api_set_staff_email(TEXT, TEXT, TEXT);
DROP FUNCTION IF EXISTS rims.api_signup(TEXT, TEXT, TEXT, TEXT, TEXT);
DROP FUNCTION IF EXISTS rims.issue_code(TEXT, rims.code_purpose, INTEGER);
DROP FUNCTION IF EXISTS rims.check_code(UUID, TEXT);
DROP FUNCTION IF EXISTS rims.new_code();

-- Codes and email addresses
DROP TABLE IF EXISTS rims.auth_codes;
DROP TYPE IF EXISTS rims.code_purpose;
DROP INDEX IF EXISTS rims.staff_email_lower_key;
ALTER TABLE rims.staff DROP CONSTRAINT IF EXISTS staff_email_format;
ALTER TABLE rims.staff DROP COLUMN IF EXISTS email;

-- Sign-up: staff ID (unique, any letter case), name, role and password. Signs in at once.
CREATE OR REPLACE FUNCTION rims.api_signup(
    p_staff_id TEXT,
    p_full_name TEXT,
    p_role TEXT,
    p_password TEXT
) RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path = rims, public AS $$
DECLARE
    v_staff_id  TEXT := upper(trim(coalesce(p_staff_id, '')));
    v_full_name TEXT := trim(coalesce(p_full_name, ''));
BEGIN
    IF v_staff_id !~ '^[A-Z][A-Z0-9]{2,9}$' THEN
        RAISE EXCEPTION 'Staff ID must be 3-10 letters or numbers and start with a letter';
    END IF;
    IF v_full_name = '' OR length(v_full_name) > 100 THEN
        RAISE EXCEPTION 'Name must be between 1 and 100 characters';
    END IF;
    IF p_role IS NULL OR p_role NOT IN ('receptionist', 'kitchen', 'manager') THEN
        RAISE EXCEPTION 'Choose Receptionist, Kitchen Staff, or Inventory Manager';
    END IF;
    IF p_password IS NULL OR length(p_password) < 8 THEN
        RAISE EXCEPTION 'Password must be at least 8 characters';
    END IF;

    INSERT INTO rims.staff (staff_id, full_name, role, password_hash, is_active, pending_approval)
    VALUES (v_staff_id, v_full_name, p_role::rims.staff_role, crypt(p_password, gen_salt('bf')), TRUE, FALSE);

    RETURN jsonb_build_object('id', v_staff_id, 'name', v_full_name, 'role', p_role, 'status', 'active');
EXCEPTION
    WHEN unique_violation THEN
        RAISE EXCEPTION 'That staff ID is already registered' USING ERRCODE = '23505';
END;
$$;

-- Sign-in with staff ID and password. A right password on a disabled account says why.
CREATE OR REPLACE FUNCTION rims.api_login(p_staff_id TEXT, p_password TEXT) RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path = rims, public AS $$
DECLARE s rims.staff;
BEGIN
    SELECT * INTO s FROM rims.staff
    WHERE lower(staff_id) = lower(trim(p_staff_id))
      AND password_hash = crypt(p_password, password_hash);
    IF s.staff_id IS NULL THEN RETURN NULL; END IF;
    IF NOT s.is_active THEN
        RAISE EXCEPTION 'This account has been disabled. Ask an inventory manager.';
    END IF;
    RETURN jsonb_build_object('id', s.staff_id, 'name', s.full_name, 'role', s.role);
END $$;

CREATE OR REPLACE FUNCTION rims.api_staff_list(p_staff_id TEXT) RETURNS JSONB
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = rims, public AS $$
BEGIN
    PERFORM rims.require_manager(p_staff_id);
    RETURN coalesce((
        SELECT jsonb_agg(jsonb_build_object(
            'id', s.staff_id, 'name', s.full_name, 'role', s.role,
            'status', rims.staff_status(s), 'createdAt', s.created_at)
            ORDER BY s.role, s.staff_id)
        FROM rims.staff s), '[]'::jsonb);
END $$;

REVOKE ALL ON ALL FUNCTIONS IN SCHEMA rims FROM PUBLIC;
DO $$
DECLARE f RECORD;
BEGIN
    FOR f IN SELECT p.oid::regprocedure AS sig FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
             WHERE n.nspname = 'rims' AND p.proname LIKE 'api\_%'
    LOOP
        EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO rims_app', f.sig);
    END LOOP;
END $$;

-- =====================================================================
--  Included from database/migrations/011_manager_password_reset.sql
-- 011: the inventory manager keeps track of every account: when each one last signed in,
-- and a new password can be set for anyone who forgets theirs. Needs 010. Keeps all data.
-- Passwords stay stored one-way (bcrypt): nobody can read a password back, only set a new one.
-- =====================================================================
SET search_path = rims, public;

ALTER TABLE rims.staff ADD COLUMN IF NOT EXISTS last_login_at TIMESTAMPTZ;
ALTER TABLE rims.staff ADD COLUMN IF NOT EXISTS password_changed_at TIMESTAMPTZ;

-- Sign-in with staff ID and password; remembers when each account last signed in
CREATE OR REPLACE FUNCTION rims.api_login(p_staff_id TEXT, p_password TEXT) RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path = rims, public AS $$
DECLARE s rims.staff;
BEGIN
    SELECT * INTO s FROM rims.staff
    WHERE lower(staff_id) = lower(trim(p_staff_id))
      AND password_hash = crypt(p_password, password_hash);
    IF s.staff_id IS NULL THEN RETURN NULL; END IF;
    IF NOT s.is_active THEN
        RAISE EXCEPTION 'This account has been disabled. Ask an inventory manager.';
    END IF;
    UPDATE rims.staff SET last_login_at = now() WHERE staff_id = s.staff_id;
    RETURN jsonb_build_object('id', s.staff_id, 'name', s.full_name, 'role', s.role);
END $$;

CREATE OR REPLACE FUNCTION rims.api_staff_list(p_staff_id TEXT) RETURNS JSONB
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = rims, public AS $$
BEGIN
    PERFORM rims.require_manager(p_staff_id);
    RETURN coalesce((
        SELECT jsonb_agg(jsonb_build_object(
            'id', s.staff_id, 'name', s.full_name, 'role', s.role,
            'status', rims.staff_status(s), 'createdAt', s.created_at,
            'lastLoginAt', s.last_login_at, 'passwordChangedAt', s.password_changed_at)
            ORDER BY s.role, s.staff_id)
        FROM rims.staff s), '[]'::jsonb);
END $$;

-- The manager sets a new password for any account (including their own)
CREATE OR REPLACE FUNCTION rims.api_reset_staff_password(p_staff_id TEXT, p_target TEXT, p_new_password TEXT) RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = rims, public AS $$
BEGIN
    PERFORM rims.require_manager(p_staff_id);
    IF p_new_password IS NULL OR length(p_new_password) < 8 THEN
        RAISE EXCEPTION 'Password must be at least 8 characters';
    END IF;
    UPDATE rims.staff
    SET password_hash = crypt(p_new_password, gen_salt('bf')), password_changed_at = now()
    WHERE staff_id = upper(p_target);
    IF NOT FOUND THEN RAISE EXCEPTION 'Account % not found.', p_target; END IF;
END $$;

REVOKE ALL ON ALL FUNCTIONS IN SCHEMA rims FROM PUBLIC;
DO $$
DECLARE f RECORD;
BEGIN
    FOR f IN SELECT p.oid::regprocedure AS sig FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
             WHERE n.nspname = 'rims' AND p.proname LIKE 'api\_%'
    LOOP
        EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO rims_app', f.sig);
    END LOOP;
END $$;

-- =====================================================================
--  Included from database/migrations/012_orders_drafts_suppliers.sql
-- 012: order visibility, order drafts and suppliers. Needs 011. Keeps all data.
--   * Receptionists and kitchen staff only receive orders that are still open, or were
--     completed in the last 2 hours. Older orders are kept, and only an inventory
--     manager can see them (Orders tab, api_order_history).
--   * Order drafts: a receptionist can save an unfinished order and continue it later.
--     Drafts are shared, so another receptionist can finish one at a shift change.
--   * Suppliers: optional "received from" on each delivery (batch).
-- =====================================================================
SET search_path = rims, public;

CREATE OR REPLACE FUNCTION rims.recent_completed_window() RETURNS INTERVAL LANGUAGE sql IMMUTABLE AS $$ SELECT interval '2 hours' $$;

-- ---------------------------------------------------------------------
--  What each role is sent
-- ---------------------------------------------------------------------
DROP FUNCTION IF EXISTS rims.api_snapshot();
CREATE OR REPLACE FUNCTION rims.api_snapshot(p_staff_id TEXT DEFAULT NULL) RETURNS JSONB
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = rims, public AS $$
DECLARE v_role staff_role;
BEGIN
    SELECT role INTO v_role FROM rims.staff WHERE staff_id = p_staff_id AND is_active;
    RETURN jsonb_build_object(
        'inventory', COALESCE((
            SELECT jsonb_agg(jsonb_build_object(
                       'id', i.item_id, 'name', i.name, 'storage', i.storage,
                       'qty', i.quantity, 'unit', i.unit, 'low', i.low_stock_level)
                   ORDER BY i.storage, i.item_id)
            FROM inventory_items i WHERE i.is_active), '[]'::jsonb),
        'orders', COALESCE((
            SELECT jsonb_agg(jsonb_strip_nulls(jsonb_build_object(
                       'id', o.order_id, 'customer', o.customer_name, 'status', o.status,
                       'createdAt', o.created_at, 'eta', o.eta, 'completedAt', o.completed_at,
                       'items', (SELECT jsonb_agg(jsonb_build_object(
                                     'itemId', oi.item_id, 'name', i.name,
                                     'qty', oi.quantity, 'unit', i.unit) ORDER BY i.name)
                                 FROM order_items oi JOIN inventory_items i USING (item_id)
                                 WHERE oi.order_id = o.order_id)))
                   ORDER BY o.created_at DESC, o.order_id DESC)
            FROM orders o
            WHERE v_role = 'manager'
               OR (v_role IS NOT NULL
                   AND (o.status <> 'Completed' OR o.completed_at > now() - rims.recent_completed_window()))
        ), '[]'::jsonb));
END $$;

-- Every order, for the manager's Orders tab. Filters are optional.
CREATE OR REPLACE FUNCTION rims.api_order_history(p_staff_id TEXT, p_from DATE, p_to DATE,
                                                  p_status TEXT, p_search TEXT) RETURNS JSONB
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = rims, public AS $$
DECLARE
    v_from DATE := coalesce(p_from, current_date - 6);
    v_to   DATE := coalesce(p_to, current_date);
    v_search TEXT := '%' || lower(trim(coalesce(p_search, ''))) || '%';
BEGIN
    PERFORM rims.require_manager(p_staff_id);
    IF v_to < v_from THEN RAISE EXCEPTION 'The "to" date is before the "from" date.'; END IF;
    RETURN jsonb_build_object(
        'from', v_from, 'to', v_to,
        'orders', coalesce((
            SELECT jsonb_agg(row ORDER BY (row->>'createdAt') DESC) FROM (
                SELECT jsonb_build_object(
                    'id', o.order_id, 'customer', o.customer_name, 'status', o.status,
                    'createdAt', o.created_at, 'completedAt', o.completed_at,
                    'takenBy', r.full_name, 'cookedBy', c.full_name,
                    'items', (SELECT string_agg(i.name || ' × ' || oi.quantity || ' ' || i.unit, ', ' ORDER BY i.name)
                              FROM rims.order_items oi JOIN rims.inventory_items i USING (item_id)
                              WHERE oi.order_id = o.order_id)) AS row
                FROM rims.orders o
                LEFT JOIN rims.staff r ON r.staff_id = o.created_by
                LEFT JOIN rims.staff c ON c.staff_id = o.completed_by
                WHERE o.created_at::date BETWEEN v_from AND v_to
                  AND (p_status IS NULL OR p_status = '' OR o.status::text = p_status)
                  AND lower(o.order_id || ' ' || o.customer_name) LIKE v_search
                ORDER BY o.created_at DESC
                LIMIT 2000) t), '[]'::jsonb),
        'counts', (SELECT jsonb_build_object(
                       'total', count(*),
                       'completed', count(*) FILTER (WHERE status = 'Completed'),
                       'open', count(*) FILTER (WHERE status <> 'Completed'))
                   FROM rims.orders WHERE created_at::date BETWEEN v_from AND v_to));
END $$;

-- ---------------------------------------------------------------------
--  Order drafts
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS rims.order_drafts (
    draft_id    SERIAL       PRIMARY KEY,
    customer    VARCHAR(100) NOT NULL DEFAULT '',
    items       JSONB        NOT NULL DEFAULT '[]'::jsonb,   -- [{itemId, name, qty, unit}]
    saved_by    VARCHAR(10)  REFERENCES rims.staff(staff_id) ON DELETE SET NULL,
    created_at  TIMESTAMPTZ  NOT NULL DEFAULT now(),
    updated_at  TIMESTAMPTZ  NOT NULL DEFAULT now(),
    CHECK (jsonb_typeof(items) = 'array')
);

CREATE OR REPLACE FUNCTION rims.require_order_taker(p_staff_id TEXT) RETURNS VOID LANGUAGE plpgsql AS $$
BEGIN
    IF rims.staff_role_of(p_staff_id) NOT IN ('receptionist', 'manager') THEN
        RAISE EXCEPTION 'Only receptionists can take orders' USING ERRCODE = '42501';
    END IF;
END $$;

CREATE OR REPLACE FUNCTION rims.api_list_drafts(p_staff_id TEXT) RETURNS JSONB
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = rims, public AS $$
BEGIN
    PERFORM rims.require_order_taker(p_staff_id);
    RETURN coalesce((
        SELECT jsonb_agg(jsonb_build_object(
                   'id', d.draft_id, 'customer', d.customer, 'items', d.items,
                   'savedBy', s.full_name, 'savedById', d.saved_by, 'updatedAt', d.updated_at)
               ORDER BY d.updated_at DESC)
        FROM rims.order_drafts d LEFT JOIN rims.staff s ON s.staff_id = d.saved_by), '[]'::jsonb);
END $$;

-- Saves a new draft (p_draft_id NULL) or updates one. Items are checked against the item
-- list, not against stock: stock is checked when the order is placed.
CREATE OR REPLACE FUNCTION rims.api_save_draft(p_staff_id TEXT, p_draft_id INTEGER, p_customer TEXT, p_items JSONB)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = rims, public AS $$
DECLARE
    v_items JSONB;
    v_id    INTEGER := p_draft_id;
BEGIN
    PERFORM rims.require_order_taker(p_staff_id);
    IF length(trim(coalesce(p_customer, ''))) > 100 THEN RAISE EXCEPTION 'Customer name is too long.'; END IF;
    SELECT coalesce(jsonb_agg(jsonb_build_object('itemId', i.item_id, 'name', i.name, 'qty', x.qty, 'unit', i.unit)
                              ORDER BY x.ord), '[]'::jsonb)
    INTO v_items
    FROM ROWS FROM (jsonb_to_recordset(coalesce(p_items, '[]'::jsonb)) AS ("itemId" TEXT, qty INTEGER))
         WITH ORDINALITY AS x("itemId", qty, ord)
    JOIN rims.inventory_items i ON i.item_id = x."itemId" AND i.is_active
    WHERE x.qty >= 1;
    IF trim(coalesce(p_customer, '')) = '' AND jsonb_array_length(v_items) = 0 THEN
        RAISE EXCEPTION 'Add a customer name or at least one item before saving a draft.';
    END IF;

    IF v_id IS NOT NULL THEN
        UPDATE rims.order_drafts
        SET customer = trim(coalesce(p_customer, '')), items = v_items, saved_by = p_staff_id, updated_at = now()
        WHERE draft_id = v_id;
        IF NOT FOUND THEN v_id := NULL; END IF;   -- deleted meanwhile: save as a new draft
    END IF;
    IF v_id IS NULL THEN
        INSERT INTO rims.order_drafts (customer, items, saved_by)
        VALUES (trim(coalesce(p_customer, '')), v_items, p_staff_id)
        RETURNING draft_id INTO v_id;
    END IF;
    RETURN jsonb_build_object('id', v_id);
END $$;

CREATE OR REPLACE FUNCTION rims.api_delete_draft(p_staff_id TEXT, p_draft_id INTEGER) RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = rims, public AS $$
BEGIN
    PERFORM rims.require_order_taker(p_staff_id);
    DELETE FROM rims.order_drafts WHERE draft_id = p_draft_id;
END $$;

DROP TRIGGER IF EXISTS trg_drafts_changed ON rims.order_drafts;
CREATE TRIGGER trg_drafts_changed AFTER INSERT OR UPDATE OR DELETE ON rims.order_drafts
    FOR EACH STATEMENT EXECUTE FUNCTION rims.notify_change();

-- ---------------------------------------------------------------------
--  Suppliers (optional) on deliveries
-- ---------------------------------------------------------------------
ALTER TABLE rims.stock_batches ADD COLUMN IF NOT EXISTS supplier VARCHAR(100);

DROP FUNCTION IF EXISTS rims.api_restock(TEXT, TEXT, INTEGER, DATE, DATE);
CREATE OR REPLACE FUNCTION rims.api_restock(p_staff_id TEXT, p_item_id TEXT, p_quantity INTEGER,
                                            p_received DATE, p_expires DATE, p_supplier TEXT DEFAULT NULL) RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path = rims, public AS $$
DECLARE
    v_batch BIGINT;
    v_supplier TEXT := nullif(trim(coalesce(p_supplier, '')), '');
BEGIN
    PERFORM rims.require_manager(p_staff_id);
    IF p_quantity IS NULL OR p_quantity < 1 THEN
        RAISE EXCEPTION 'Enter how much arrived (1 or more).';
    END IF;
    IF p_received > current_date THEN
        RAISE EXCEPTION 'The received date can''t be in the future.';
    END IF;
    IF p_expires IS NOT NULL AND p_expires < coalesce(p_received, current_date) THEN
        RAISE EXCEPTION 'The expiry date can''t be before the received date.';
    END IF;
    IF length(v_supplier) > 100 THEN RAISE EXCEPTION 'Supplier name is too long (100 characters at most).'; END IF;
    PERFORM 1 FROM rims.inventory_items WHERE item_id = p_item_id AND is_active FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Inventory item % not found', p_item_id; END IF;

    v_batch := rims.add_batch(p_item_id, p_quantity, p_received, p_expires, p_staff_id);
    UPDATE rims.stock_batches SET supplier = v_supplier WHERE batch_id = v_batch;
    PERFORM rims.log_stock(p_item_id, p_quantity, 'RESTOCK', p_staff_id);
    RETURN jsonb_build_object('batchId', v_batch);
END $$;

DROP FUNCTION IF EXISTS rims.api_update_batch(TEXT, BIGINT, INTEGER, DATE);
CREATE OR REPLACE FUNCTION rims.api_update_batch(p_staff_id TEXT, p_batch_id BIGINT, p_quantity INTEGER,
                                                 p_expires DATE, p_supplier TEXT DEFAULT NULL)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = rims, public AS $$
DECLARE b rims.stock_batches; v_supplier TEXT := nullif(trim(coalesce(p_supplier, '')), '');
BEGIN
    PERFORM rims.require_manager(p_staff_id);
    SELECT * INTO b FROM rims.stock_batches WHERE batch_id = p_batch_id AND is_active FOR UPDATE;
    IF b.batch_id IS NULL THEN RAISE EXCEPTION 'That batch is no longer in stock.'; END IF;
    IF p_quantity IS NULL OR p_quantity < 0 THEN RAISE EXCEPTION 'Quantity must be zero or greater.'; END IF;
    IF p_expires IS NOT NULL AND p_expires < b.received_on THEN
        RAISE EXCEPTION 'The expiry date can''t be before the received date (%).', b.received_on;
    END IF;
    IF length(v_supplier) > 100 THEN RAISE EXCEPTION 'Supplier name is too long (100 characters at most).'; END IF;
    UPDATE rims.stock_batches
    SET quantity = p_quantity, expires_on = p_expires, is_active = p_quantity > 0, supplier = v_supplier
    WHERE batch_id = p_batch_id;
    PERFORM rims.log_stock(b.item_id, p_quantity - b.quantity, 'BATCH_CORRECTION', p_staff_id);
END $$;

-- Items and batches for the manager, now with each batch's supplier and the list of
-- suppliers used before (suggested when restocking)
CREATE OR REPLACE FUNCTION rims.api_stock_detail(p_staff_id TEXT) RETURNS JSONB
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = rims, public AS $$
BEGIN
    PERFORM rims.require_manager(p_staff_id);
    RETURN jsonb_build_object(
        'items', coalesce((SELECT jsonb_agg(jsonb_build_object(
                    'id', i.item_id, 'name', i.name, 'storage', i.storage, 'qty', i.quantity,
                    'unit', i.unit, 'low', i.low_stock_level, 'shelfLifeDays', i.shelf_life_days,
                    'edible', i.is_edible,
                    'nextExpiry', (SELECT min(expires_on) FROM rims.stock_batches b
                                   WHERE b.item_id = i.item_id AND b.is_active),
                    'lastSupplier', (SELECT b.supplier FROM rims.stock_batches b
                                     WHERE b.item_id = i.item_id AND b.supplier IS NOT NULL
                                     ORDER BY b.received_on DESC, b.batch_id DESC LIMIT 1))
                    ORDER BY i.storage, i.name)
                  FROM rims.inventory_items i WHERE i.is_active), '[]'::jsonb),
        'batches', coalesce((SELECT jsonb_agg(jsonb_build_object(
                    'id', b.batch_id, 'itemId', b.item_id, 'itemName', i.name, 'unit', i.unit,
                    'qty', b.quantity, 'receivedOn', b.received_on, 'expiresOn', b.expires_on,
                    'daysLeft', b.expires_on - current_date, 'supplier', b.supplier)
                    ORDER BY b.expires_on NULLS LAST, i.name, b.batch_id)
                  FROM rims.stock_batches b JOIN rims.inventory_items i USING (item_id)
                  WHERE b.is_active AND i.is_active), '[]'::jsonb),
        'suppliers', coalesce((SELECT jsonb_agg(supplier ORDER BY lower(supplier))
                               FROM (SELECT DISTINCT supplier FROM rims.stock_batches WHERE supplier IS NOT NULL) s), '[]'::jsonb),
        'today', current_date);
END $$;

REVOKE ALL ON ALL TABLES IN SCHEMA rims FROM PUBLIC;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA rims FROM PUBLIC;
DO $$
DECLARE f RECORD;
BEGIN
    FOR f IN SELECT p.oid::regprocedure AS sig FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
             WHERE n.nspname = 'rims' AND p.proname LIKE 'api\_%'
    LOOP
        EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO rims_app', f.sig);
    END LOOP;
END $$;




-- =====================================================================
--  Restaurant IMS - presentation demo data (part 2 of restaurant_ims_demo.sql)
--
--  Users (staff ID / password):
--    Inventory managers : INV001 Kavya Menon      / manager123
--                         INV002 Rahul Verma      / manager456
--    Receptionists      : REC001 Priya Nair       / rec123
--                         REC002 Ananya Rao       / reception1
--                         REC003 Vikram Shetty    / reception2
--    Kitchen staff      : KIT001 Chef Arjun Rao   / kit123
--                         KIT002 Meena Pillai     / kitchen01
--                         KIT003 Rohan Das        / kitchen02
--                         KIT004 Farah Khan       / kitchen03   (disabled, to show that feature)
--
--  Food storage: 28 items (12 hot-storage fresh items, 16 cold-storage dry, packaged and
--  long-life items), each with a shelf life, current batches with expiry dates, and four
--  weeks of history: deliveries, completed orders, end-of-day moves to the sustainability
--  section and weekly clearances. Dates are relative to today, so the data always looks
--  current, and "Reset demo data" in the app rebuilds it.
-- =====================================================================
SET search_path = rims, public;

-- ---------------------------------------------------------------------
--  Users
-- ---------------------------------------------------------------------
-- clear the small built-in demo first (its orders point at the old demo users)
TRUNCATE rims.inventory_log, rims.sustainability_items, rims.order_items, rims.orders, rims.stock_batches RESTART IDENTITY CASCADE;
DELETE FROM rims.staff;
INSERT INTO rims.staff (staff_id, full_name, role, password_hash, is_active, created_at, last_login_at, password_changed_at) VALUES
    ('INV001', 'Kavya Menon',    'manager',      crypt('manager123', gen_salt('bf')), TRUE,  now() - interval '120 days', now() - interval '35 minutes', NULL),
    ('INV002', 'Rahul Verma',    'manager',      crypt('manager456', gen_salt('bf')), TRUE,  now() - interval '64 days',  now() - interval '1 day 3 hours', NULL),
    ('REC001', 'Priya Nair',     'receptionist', crypt('rec123',     gen_salt('bf')), TRUE,  now() - interval '118 days', now() - interval '20 minutes', NULL),
    ('REC002', 'Ananya Rao',     'receptionist', crypt('reception1', gen_salt('bf')), TRUE,  now() - interval '75 days',  now() - interval '2 days 6 hours', NULL),
    ('REC003', 'Vikram Shetty',  'receptionist', crypt('reception2', gen_salt('bf')), TRUE,  now() - interval '30 days',  now() - interval '1 day 1 hour', now() - interval '12 days'),
    ('KIT001', 'Chef Arjun Rao', 'kitchen',      crypt('kit123',     gen_salt('bf')), TRUE,  now() - interval '118 days', now() - interval '15 minutes', NULL),
    ('KIT002', 'Meena Pillai',   'kitchen',      crypt('kitchen01',  gen_salt('bf')), TRUE,  now() - interval '90 days',  now() - interval '5 hours', NULL),
    ('KIT003', 'Rohan Das',      'kitchen',      crypt('kitchen02',  gen_salt('bf')), TRUE,  now() - interval '41 days',  now() - interval '1 day 2 hours', NULL),
    ('KIT004', 'Farah Khan',     'kitchen',      crypt('kitchen03',  gen_salt('bf')), FALSE, now() - interval '200 days', now() - interval '47 days', NULL);

-- ---------------------------------------------------------------------
--  Food storage and four weeks of history
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION rims.seed_demo_data() RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = rims, public AS $$
DECLARE
    v_recs     TEXT[] := ARRAY(SELECT staff_id FROM rims.staff WHERE role = 'receptionist' AND is_active ORDER BY staff_id);
    v_cooks    TEXT[] := ARRAY(SELECT staff_id FROM rims.staff WHERE role = 'kitchen' AND is_active ORDER BY staff_id);
    v_mgrs     TEXT[] := ARRAY(SELECT staff_id FROM rims.staff WHERE role = 'manager' AND is_active ORDER BY staff_id);
    v_names    TEXT[] := ARRAY['Meera Iyer','Karan Shah','Anita D''Souza','Rohit Menon','Sneha Kulkarni','Arjun Nair',
                               'Divya Reddy','Imran Sheikh','Pooja Hegde','Sanjay Gupta','Lakshmi Iyer','Nikhil Jain',
                               'Ritu Malhotra','Aditya Bhat','Fatima Ali','Suresh Kumar','Neha Joshi','Rahul Desai',
                               'Kavitha Rao','Deepak Verma','Shreya Ghosh','Manoj Pillai','Asha Thomas','Varun Kapoor'];
    v_day      INTEGER;
    v_date     DATE;
    v_orders   INTEGER;
    v_order    TEXT;
    v_at       TIMESTAMPTZ;
    v_done     TIMESTAMPTZ;
    v_lines    INTEGER;
    v_item     RECORD;
    v_qty      INTEGER;
    v_left     INTEGER;
    v_restock  INTEGER;
    v_pop_total NUMERIC;
    v_newer    DATE;
    v_older    DATE;
    i          INTEGER;
    j          INTEGER;
BEGIN
    TRUNCATE inventory_log, sustainability_items, order_items, orders, stock_batches, inventory_items RESTART IDENTITY CASCADE;
    TRUNCATE order_drafts RESTART IDENTITY;
    PERFORM setval('order_number_seq', 1001, false);
    PERFORM setseed(0.42);   -- same "random" data every time

    -- Items. daily = typical delivery per day (hot) or per week (cold); use = most one order line takes
    CREATE TEMP TABLE demo_items (
        item_id TEXT, name TEXT, storage TEXT, unit TEXT, low INTEGER, shelf INTEGER, edible BOOLEAN,
        delivery INTEGER, use_max INTEGER, stock INTEGER, popular INTEGER
    ) ON COMMIT DROP;
    INSERT INTO demo_items VALUES
        -- hot storage: fresh, delivered every morning, leftovers leave at the end of the day
        ('I1',  'Spinach',           'Hot', 'kg',     4,   3, TRUE,  12, 2, 0, 3),
        ('I2',  'Chicken Breast',    'Hot', 'kg',     8,   2, TRUE,  24, 3, 0, 6),
        ('I3',  'Paneer',            'Hot', 'kg',     5,   3, TRUE,  14, 2, 0, 5),
        ('I4',  'Mutton',            'Hot', 'kg',     4,   2, TRUE,  10, 2, 0, 3),
        ('I5',  'Fresh Coriander',   'Hot', 'bunch',  5,   3, TRUE,  15, 2, 0, 4),
        ('I6',  'Prawns',            'Hot', 'kg',     3,   2, TRUE,   8, 2, 0, 2),
        ('I7',  'Tomatoes',          'Hot', 'kg',     6,   5, TRUE,  18, 3, 0, 5),
        ('I8',  'Fresh Cream',       'Hot', 'litre',  3,   4, TRUE,   8, 1, 0, 3),
        ('I9',  'Curd',              'Hot', 'kg',     4,   3, TRUE,  10, 2, 0, 3),
        ('I10', 'Green Chillies',    'Hot', 'kg',     1,   5, TRUE,   3, 1, 0, 2),
        ('I11', 'Seer Fish',         'Hot', 'kg',     3,   2, TRUE,   8, 2, 0, 2),
        ('I12', 'Mint',              'Hot', 'bunch',  3,   3, TRUE,   8, 1, 0, 2),
        -- cold storage: dry, packaged and long-life, delivered about once a week
        ('C1',  'Potatoes',          'Cold','kg',    15,  60, TRUE,  60, 3, 55, 4),
        ('C2',  'Onions',            'Cold','kg',    20,  30, TRUE,  80, 4, 70, 6),
        ('C3',  'Basmati Rice',      'Cold','kg',    25, 365, TRUE,  90, 3, 85, 7),
        ('C4',  'Atta (Wheat Flour)','Cold','kg',    20, 180, TRUE,  70, 3, 60, 5),
        ('C5',  'Toor Dal',          'Cold','kg',    10, 365, TRUE,  35, 2, 30, 4),
        ('C6',  'Sunflower Oil',     'Cold','litre', 15, 270, TRUE,  45, 2, 40, 4),
        ('C7',  'Ghee',              'Cold','kg',     5, 180, TRUE,  15, 1, 14, 3),
        ('C8',  'Garam Masala',      'Cold','pack',   5, 365, TRUE,  20, 1, 18, 3),
        ('C9',  'Canned Tomatoes',   'Cold','can',   12, 730, TRUE,  48, 2, 30, 2),
        ('C10', 'Packaged Pasta',    'Cold','pack',  10, 365, TRUE,  40, 2, 33, 2),
        ('C11', 'Sugar',             'Cold','kg',    10, 365, TRUE,  25, 1, 22, 2),
        ('C12', 'Salt',              'Cold','kg',     5, 730, TRUE,  10, 1,  9, 2),
        ('C13', 'Carrots',           'Cold','kg',     6,  21, TRUE,  25, 2, 18, 3),
        ('C14', 'Apples',            'Cold','kg',     8,  21, TRUE,  30, 2, 26, 2),
        ('C15', 'Cashews',           'Cold','kg',     3, 180, TRUE,  10, 1,  4, 2),
        ('C16', 'Paper Napkins',     'Cold','pack',  10, NULL, FALSE, 50, 2, 40, 0);

    SELECT sum(popular) INTO v_pop_total FROM demo_items;
    -- fresh items: low-stock level = about a quarter of a normal day's use
    UPDATE demo_items SET low = greatest(1, round(0.25 * 44.0 * popular / v_pop_total * (use_max + 1) / 2.0)::int)
    WHERE storage = 'Hot';
    INSERT INTO inventory_items (item_id, name, storage, quantity, unit, low_stock_level, shelf_life_days, is_edible)
    SELECT item_id, name, storage::storage_type, 0, unit, low, shelf, edible FROM demo_items;

    -- running stock while replaying history (cold items start where the simulation says)
    CREATE TEMP TABLE demo_stock (item_id TEXT PRIMARY KEY, qty INTEGER, last_restock DATE) ON COMMIT DROP;
    -- (+10 potatoes and +4 apples become the two old batches the controller moves at start-up)
    INSERT INTO demo_stock
    SELECT item_id, CASE WHEN storage = 'Cold' THEN stock + delivery + CASE item_id WHEN 'C1' THEN 10 WHEN 'C14' THEN 4 ELSE 0 END ELSE 0 END,
           current_date - 28
    FROM demo_items;
    -- opening stock four weeks ago
    INSERT INTO inventory_log (item_id, change, qty_after, reason, staff_id, logged_at)
    SELECT item_id, qty, qty, 'RESTOCK', v_mgrs[1], (current_date - 28) + time '09:00'
    FROM demo_stock WHERE qty > 0;

    FOR v_day IN REVERSE 27..0 LOOP
        v_date := current_date - v_day;

        -- 08:30 deliveries: every hot item, and cold items that are running low
        FOR v_item IN SELECT d.*, s.qty AS on_hand FROM demo_items d JOIN demo_stock s USING (item_id) ORDER BY d.item_id LOOP
            v_restock := 0;
            IF v_item.storage = 'Hot' THEN
                -- about 25% more than a day's expected use: ~44 order lines a day, shared by popularity
                v_restock := greatest(2, round(1.25 * 44.0 * v_item.popular / v_pop_total
                                               * (v_item.use_max + 1) / 2.0 * (0.85 + random() * 0.3))::int);
            ELSIF v_item.on_hand <= v_item.low * 1.6 AND v_day > 0 THEN
                v_restock := v_item.delivery;
            END IF;
            IF v_restock > 0 THEN
                UPDATE demo_stock SET qty = qty + v_restock, last_restock = v_date WHERE item_id = v_item.item_id;
                INSERT INTO inventory_log (item_id, change, qty_after, reason, staff_id, logged_at)
                SELECT v_item.item_id, v_restock, qty, 'RESTOCK',
                       v_mgrs[1 + floor(random() * greatest(array_length(v_mgrs, 1), 1))::int],
                       v_date + time '08:30' + random() * interval '40 minutes'
                FROM demo_stock WHERE item_id = v_item.item_id;
            END IF;
        END LOOP;

        -- orders through the day (fewer today, and only up to now)
        v_orders := CASE WHEN v_day = 0 THEN 12
                         WHEN extract(isodow FROM v_date) IN (6, 7) THEN 26 + floor(random() * 8)::int
                         ELSE 16 + floor(random() * 8)::int END;
        FOR i IN 1..v_orders LOOP
            v_at := CASE WHEN v_day = 0 THEN now() - (v_orders - i) * interval '14 minutes' - interval '3 minutes'
                         ELSE v_date + time '11:30' + (i - 1) * (interval '11 hours' / v_orders) + random() * interval '20 minutes' END;
            v_done := v_at + interval '12 minutes' + random() * interval '14 minutes';
            v_order := 'ORD' || nextval('order_number_seq');
            INSERT INTO orders (order_id, customer_name, status, created_by, created_at, eta, completed_at, completed_by)
            VALUES (v_order, v_names[1 + floor(random() * array_length(v_names, 1))::int],
                    CASE WHEN v_day = 0 AND i > v_orders - 2 THEN 'Pending'::order_status
                         WHEN v_day = 0 AND i > v_orders - 4 THEN 'Preparing'::order_status
                         ELSE 'Completed'::order_status END,
                    v_recs[1 + floor(random() * greatest(array_length(v_recs, 1), 1))::int],
                    v_at, v_at + interval '20 minutes',
                    CASE WHEN v_day = 0 AND i > v_orders - 4 THEN NULL ELSE v_done END,
                    CASE WHEN v_day = 0 AND i > v_orders - 4 THEN NULL
                         ELSE v_cooks[1 + floor(random() * greatest(array_length(v_cooks, 1), 1))::int] END);

            v_lines := 1 + floor(random() * 3)::int;
            FOR j IN 1..v_lines LOOP
                -- popular items come up more often
                SELECT d.*, s.qty AS on_hand INTO v_item
                FROM demo_items d JOIN demo_stock s USING (item_id)
                WHERE d.popular > 0 AND NOT EXISTS (SELECT 1 FROM order_items oi WHERE oi.order_id = v_order AND oi.item_id = d.item_id)
                ORDER BY -ln(1 - random()) / d.popular LIMIT 1;   -- picked in proportion to popularity
                v_qty := least(1 + floor(random() * v_item.use_max)::int, v_item.on_hand);
                CONTINUE WHEN v_qty < 1;
                INSERT INTO order_items (order_id, item_id, quantity) VALUES (v_order, v_item.item_id, v_qty);
                IF NOT (v_day = 0 AND i > v_orders - 4) THEN
                    UPDATE demo_stock SET qty = qty - v_qty WHERE item_id = v_item.item_id;
                    INSERT INTO inventory_log (item_id, change, qty_after, reason, order_id, staff_id, logged_at)
                    SELECT v_item.item_id, -v_qty, qty, 'ORDER_COMPLETED', v_order,
                           (SELECT completed_by FROM orders WHERE order_id = v_order), v_done
                    FROM demo_stock WHERE item_id = v_item.item_id;
                END IF;
            END LOOP;
            IF NOT EXISTS (SELECT 1 FROM order_items WHERE order_id = v_order) THEN
                INSERT INTO order_items (order_id, item_id, quantity) VALUES (v_order, 'C3', 1);
                UPDATE demo_stock SET qty = qty - 1 WHERE item_id = 'C3';
            END IF;
        END LOOP;

        -- Yesterday's closing stock count found less than the system showed (spillage, spoilage):
        -- three items end up low, so the Overview has something to flag
        IF v_day = 1 THEN
            FOR v_item IN SELECT s.item_id, s.qty, t.target FROM demo_stock s
                          JOIN (VALUES ('C15', 2), ('C7', 4), ('C12', 4)) AS t(item_id, target) USING (item_id) LOOP
                CONTINUE WHEN v_item.qty <= v_item.target;
                UPDATE demo_stock SET qty = v_item.target WHERE item_id = v_item.item_id;
                INSERT INTO inventory_log (item_id, change, qty_after, reason, staff_id, logged_at)
                VALUES (v_item.item_id, v_item.target - v_item.qty, v_item.target, 'MANUAL_ADJUSTMENT', v_mgrs[1], v_date + time '22:30');
            END LOOP;
        END IF;

        -- 23:00 end of day (not today yet): hot leftovers go to the sustainability section
        IF v_day > 0 THEN
            FOR v_item IN SELECT d.*, s.qty AS on_hand FROM demo_items d JOIN demo_stock s USING (item_id)
                          WHERE d.storage = 'Hot' AND s.qty > 0 ORDER BY d.item_id LOOP
                v_left := v_item.on_hand;
                UPDATE demo_stock SET qty = 0 WHERE item_id = v_item.item_id;
                INSERT INTO inventory_log (item_id, change, qty_after, reason, logged_at)
                VALUES (v_item.item_id, -v_left, 0, 'MOVED_TO_SUSTAINABILITY', v_date + time '23:00');
                INSERT INTO sustainability_items (item_id, description, quantity, unit, category, reason, moved_at)
                VALUES (v_item.item_id, v_item.name || ' (received ' || to_char(v_date, 'DD Mon') || ')', v_left, v_item.unit,
                        CASE WHEN random() < 0.8 THEN 'edible' ELSE 'biodegradable' END::sust_category,
                        'end_of_day', v_date + time '23:00');
            END LOOP;
            -- now and then: packaging and kitchen waste logged by hand
            IF random() < 0.35 THEN
                INSERT INTO sustainability_items (description, quantity, unit, category, reason, moved_at, moved_by)
                VALUES ((ARRAY['Cardboard delivery boxes','Used cooking oil','Vegetable peels','Plastic crates (damaged)','Glass jars'])[1 + floor(random() * 5)::int],
                        2 + floor(random() * 6)::int,
                        'pcs', (ARRAY['non_biodegradable','biodegradable','biodegradable','non_biodegradable','non_biodegradable'])[1 + floor(random() * 5)::int]::sust_category,
                        'manual', v_date + time '22:00', v_mgrs[1]);
            END IF;
        END IF;
    END LOOP;

    -- weekly clearances: everything moved before each clearance went to charity / fertilizer / recycling
    FOR i IN 1..3 LOOP
        UPDATE sustainability_items
        SET cleared_at = (current_date - (i * 7 - 4)) + time '10:00',
            cleared_by = v_mgrs[1],
            used_for = CASE category WHEN 'edible' THEN 'charity'::sust_use
                                     WHEN 'biodegradable' THEN 'fertilizer'::sust_use
                                     ELSE 'recycling'::sust_use END
        WHERE cleared_at IS NULL AND moved_at < (current_date - (i * 7 - 4)) + time '10:00'
          AND moved_at >= (current_date - (i * 7 + 3)) + time '10:00';
    END LOOP;
    UPDATE sustainability_items
    SET cleared_at = (current_date - 25) + time '10:00', cleared_by = v_mgrs[1],
        used_for = CASE category WHEN 'edible' THEN 'charity'::sust_use WHEN 'biodegradable' THEN 'fertilizer'::sust_use ELSE 'recycling'::sust_use END
    WHERE cleared_at IS NULL AND moved_at < (current_date - 25) + time '10:00';

    -- Batches now in stock. Hot: today's delivery minus today's use. Cold: what's left,
    -- split into an older and a newer delivery so expiry dates differ.
    FOR v_item IN SELECT d.*, s.qty AS on_hand, s.last_restock FROM demo_items d JOIN demo_stock s USING (item_id)
                  WHERE s.qty > 0 ORDER BY d.item_id LOOP
        IF v_item.storage = 'Hot' THEN
            INSERT INTO stock_batches (item_id, quantity, received_on, expires_on, created_by)
            VALUES (v_item.item_id, v_item.on_hand, current_date, current_date + v_item.shelf, v_mgrs[1]);
        ELSE
            -- the two old batches for the controller (counted in the history above)
            IF v_item.item_id = 'C1' THEN
                INSERT INTO stock_batches (item_id, quantity, received_on, expires_on, created_by)
                VALUES ('C1', 10, current_date - 32, current_date + 28, v_mgrs[1]);
                v_item.on_hand := v_item.on_hand - 10;
            ELSIF v_item.item_id = 'C14' THEN
                INSERT INTO stock_batches (item_id, quantity, received_on, expires_on, created_by)
                VALUES ('C14', 4, current_date - 22, current_date - 1, v_mgrs[1]);
                v_item.on_hand := v_item.on_hand - 4;
            END IF;
            v_qty := CASE WHEN v_item.on_hand >= 8 THEN v_item.on_hand / 3 ELSE 0 END;
            -- delivery dates: recent enough to be under 30 days old and still within shelf life
            v_newer := greatest(v_item.last_restock, current_date - 6);
            v_older := greatest(v_item.last_restock - 9, current_date - 25);
            IF v_item.shelf IS NOT NULL AND v_older + v_item.shelf < current_date + 5 THEN
                v_older := current_date + 5 - v_item.shelf;
            END IF;
            IF v_older >= v_newer THEN v_older := v_newer - 3; END IF;
            IF v_qty > 0 THEN
                INSERT INTO stock_batches (item_id, quantity, received_on, expires_on, created_by)
                VALUES (v_item.item_id, v_qty, v_older,
                        CASE WHEN v_item.shelf IS NOT NULL THEN v_older + v_item.shelf END, v_mgrs[1]);
            END IF;
            INSERT INTO stock_batches (item_id, quantity, received_on, expires_on, created_by)
            VALUES (v_item.item_id, v_item.on_hand - v_qty, v_newer,
                    CASE WHEN v_item.shelf IS NOT NULL THEN v_newer + v_item.shelf END, v_mgrs[1]);
        END IF;
    END LOOP;

    -- Suppliers (optional): most deliveries name one; paper napkins don't, to show it can be left empty
    UPDATE stock_batches SET supplier = CASE
        WHEN item_id IN ('I2', 'I4', 'I6', 'I11') THEN 'Coastal Fresh Meats & Seafood'
        WHEN item_id IN ('I3', 'I8', 'I9') THEN 'Sunrise Dairy Co-op'
        WHEN item_id IN ('I1', 'I5', 'I7', 'I10', 'I12', 'C13', 'C14') THEN 'Green Valley Farms'
        WHEN item_id IN ('C8', 'C15') THEN 'Spice Route Traders'
        WHEN item_id = 'C16' THEN NULL
        ELSE 'Metro Wholesale Traders' END;
    -- the older potato and onion deliveries came from the farm instead of the wholesaler
    UPDATE stock_batches SET supplier = 'Green Valley Farms'
    WHERE batch_id IN (SELECT min(batch_id) FROM stock_batches WHERE item_id IN ('C1', 'C2') GROUP BY item_id);

    -- Two unfinished orders, saved automatically: REC001 sees theirs restored on Take Order
    INSERT INTO order_drafts (customer, items, saved_by, created_at, updated_at) VALUES
        ('Table 4 - Sharma family',
         '[{"itemId":"I3","name":"Paneer","qty":2,"unit":"kg"},{"itemId":"C3","name":"Basmati Rice","qty":2,"unit":"kg"}]',
         v_recs[1], now() - interval '25 minutes', now() - interval '25 minutes'),
        ('Phone order - Ravi',
         '[{"itemId":"I2","name":"Chicken Breast","qty":1,"unit":"kg"}]',
         v_recs[array_length(v_recs, 1)], now() - interval '8 minutes', now() - interval '8 minutes');
END $$;

SELECT rims.seed_demo_data();

-- ---------------------------------------------------------------------
--  Views for presenting the data in pgAdmin (right-click a view → View/Edit Data)
-- ---------------------------------------------------------------------
CREATE OR REPLACE VIEW rims.demo_food_storage AS
SELECT i.item_id AS "ID", i.name AS "Item", i.storage AS "Storage", i.quantity AS "In stock", i.unit AS "Unit",
       i.low_stock_level AS "Low-stock level",
       CASE WHEN i.quantity = 0 THEN 'Out of stock' WHEN i.quantity <= i.low_stock_level THEN 'Low' ELSE 'OK' END AS "Status",
       i.shelf_life_days AS "Shelf life (days)", i.is_edible AS "Edible",
       (SELECT count(*) FROM rims.stock_batches b WHERE b.item_id = i.item_id AND b.is_active) AS "Batches",
       (SELECT min(expires_on) FROM rims.stock_batches b WHERE b.item_id = i.item_id AND b.is_active) AS "Next expiry"
FROM rims.inventory_items i WHERE i.is_active
ORDER BY i.storage, i.name;

CREATE OR REPLACE VIEW rims.demo_batches AS
SELECT b.batch_id AS "Batch", i.name AS "Item", i.storage AS "Storage", b.quantity AS "Quantity", i.unit AS "Unit",
       b.received_on AS "Received", coalesce(b.supplier, '-') AS "Supplier",
       b.expires_on AS "Expires", b.expires_on - current_date AS "Days left",
       s.full_name AS "Received by"
FROM rims.stock_batches b JOIN rims.inventory_items i USING (item_id) LEFT JOIN rims.staff s ON s.staff_id = b.created_by
WHERE b.is_active
ORDER BY b.expires_on NULLS LAST, i.name;

CREATE OR REPLACE VIEW rims.demo_users AS
SELECT s.staff_id AS "Staff ID", s.full_name AS "Name",
       CASE s.role WHEN 'manager' THEN 'Inventory manager' WHEN 'kitchen' THEN 'Kitchen staff' ELSE 'Receptionist' END AS "Role",
       CASE WHEN s.is_active THEN 'Active' ELSE 'Disabled' END AS "Status",
       s.created_at::date AS "Joined", s.last_login_at AS "Last signed in",
       (SELECT count(*) FROM rims.orders o WHERE o.created_by = s.staff_id) AS "Orders taken",
       (SELECT count(*) FROM rims.orders o WHERE o.completed_by = s.staff_id) AS "Orders completed",
       (SELECT count(*) FROM rims.inventory_log l WHERE l.staff_id = s.staff_id AND l.reason = 'RESTOCK') AS "Deliveries recorded"
FROM rims.staff s
ORDER BY s.role DESC, s.staff_id;

CREATE OR REPLACE VIEW rims.demo_orders AS
SELECT o.order_id AS "Order", o.customer_name AS "Customer", o.status AS "Status", o.created_at AS "Placed",
       o.completed_at AS "Completed", r.full_name AS "Taken by", k.full_name AS "Cooked by",
       (SELECT string_agg(i.name || ' x' || oi.quantity, ', ' ORDER BY i.name)
        FROM rims.order_items oi JOIN rims.inventory_items i USING (item_id) WHERE oi.order_id = o.order_id) AS "Items"
FROM rims.orders o LEFT JOIN rims.staff r ON r.staff_id = o.created_by LEFT JOIN rims.staff k ON k.staff_id = o.completed_by
ORDER BY o.created_at DESC;

CREATE OR REPLACE VIEW rims.demo_sustainability AS
SELECT x.moved_at::date AS "Moved on", x.description AS "What", x.quantity AS "Quantity", x.unit AS "Unit",
       x.category AS "Category", x.reason AS "Why", x.used_for AS "Went to", x.cleared_at::date AS "Cleared on"
FROM rims.sustainability_items x
ORDER BY x.moved_at DESC;

-- Quick summary
SELECT 'Items' AS "What", count(*)::text AS "Count" FROM rims.inventory_items
UNION ALL SELECT 'Batches in stock', count(*)::text FROM rims.stock_batches WHERE is_active
UNION ALL SELECT 'Orders (4 weeks)', count(*)::text FROM rims.orders
UNION ALL SELECT 'Stock movements', count(*)::text FROM rims.inventory_log
UNION ALL SELECT 'Sustainability entries', count(*)::text FROM rims.sustainability_items
UNION ALL SELECT 'Users', count(*)::text FROM rims.staff;
