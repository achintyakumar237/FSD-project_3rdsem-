-- 009: remove the manager approval step for now. New inventory managers can sign in at once,
-- and anyone still waiting for approval is let in. Needs 005. Keeps all data.
-- (The pending_approval column stays, unused, so approval can come back later.)
BEGIN;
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

COMMIT;
