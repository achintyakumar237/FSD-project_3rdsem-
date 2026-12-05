-- 005: more than one inventory manager, with approval; managers can approve, disable,
-- re-enable accounts and set email addresses. Needs 003 and 004. Keeps all data.
BEGIN;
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

COMMIT;
