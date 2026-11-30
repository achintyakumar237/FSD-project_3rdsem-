BEGIN;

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

COMMIT;
