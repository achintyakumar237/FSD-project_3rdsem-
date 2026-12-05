-- 006: stock is kept in batches with expiry dates; restocking; adding, editing and removing items.
-- inventory_items.quantity stays, but is now always the sum of the item's batches
-- (kept up to date by a trigger), so every screen that reads it keeps working.
-- Needs 005. Keeps all data: each item's current stock becomes one batch.
BEGIN;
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

COMMIT;
