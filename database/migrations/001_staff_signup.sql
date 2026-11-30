BEGIN;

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

COMMIT;
