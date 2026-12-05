-- 007: sustainability section and the automatic inventory controller. Needs 006. Keeps all data.
--   * Stock that can't be used any more is moved out of a batch into the sustainability section.
--   * Each category has one use when the section is cleared:
--       edible -> charity, biodegradable -> fertilizer, non-biodegradable -> recycling
--   * The controller (run by the app every 5 minutes, and by "Close the day") moves:
--       hot-storage stock received on an earlier day      -> end of day
--       cold-storage batches on or past their expiry date -> expired (biodegradable)
--       cold-storage batches held 30 days or more         -> freshness rule
BEGIN;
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

COMMIT;
