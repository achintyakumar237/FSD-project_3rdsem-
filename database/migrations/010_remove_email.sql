-- 010: remove the email feature. Accounts are a staff ID and a password again:
-- no email address, no forgot-password codes and no emailed sign-in codes for managers.
-- Needs 009. Keeps every account and password; deletes stored email addresses and codes.
BEGIN;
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

COMMIT;
