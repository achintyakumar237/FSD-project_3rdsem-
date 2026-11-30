-- =====================================================================
--  Restaurant IMS - PostgreSQL database
--  Run once as the postgres superuser, connected to the rims database:
--      psql -U postgres -d restaurant_ims -f schema.sql
--  (Re-running it drops and rebuilds everything in the "rims" schema.)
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
ALTER ROLE rims_app PASSWORD 'change_me_rims';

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
