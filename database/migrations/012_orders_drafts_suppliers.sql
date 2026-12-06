-- 012: order visibility, order drafts and suppliers. Needs 011. Keeps all data.
--   * Receptionists and kitchen staff only receive orders that are still open, or were
--     completed in the last 2 hours. Older orders are kept, and only an inventory
--     manager can see them (Orders tab, api_order_history).
--   * Order drafts: a receptionist can save an unfinished order and continue it later.
--     Drafts are shared, so another receptionist can finish one at a shift change.
--   * Suppliers: optional "received from" on each delivery (batch).
BEGIN;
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

COMMIT;
