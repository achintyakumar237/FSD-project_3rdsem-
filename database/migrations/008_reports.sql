-- 008: end-of-day inventory report and weekly sustainability report. Needs 007. Read-only; keeps all data.
BEGIN;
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

COMMIT;
