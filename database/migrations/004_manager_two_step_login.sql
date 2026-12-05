-- 004: inventory managers sign in with their password AND a 6-digit code sent to their email.
-- Needs 003. Safe to run on a database with data.
BEGIN;
SET search_path = rims, public;

-- Returns:
--   {id, name, role}                  receptionist / kitchen, or a manager with no email on file
--   {twoFactor: {challengeId, email, name, code}}   a manager: the code is emailed by the app
--   NULL                              wrong staff ID / email or password
-- Managers without an email can't receive a code, so they sign in with the password alone
-- until an email is added to their account.
CREATE OR REPLACE FUNCTION rims.api_login(p_staff_id TEXT, p_password TEXT) RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path = rims, public AS $$
DECLARE s rims.staff; v JSONB;
BEGIN
    SELECT * INTO s FROM rims.staff
    WHERE (lower(staff_id) = lower(trim(p_staff_id)) OR lower(email) = lower(trim(p_staff_id)))
      AND is_active
      AND password_hash = crypt(p_password, password_hash);
    IF s.staff_id IS NULL THEN RETURN NULL; END IF;

    IF s.role = 'manager' AND s.email IS NOT NULL THEN
        v := rims.issue_code(s.staff_id, 'login_2fa', 10);
        RETURN jsonb_build_object('twoFactor', jsonb_build_object(
            'challengeId', v->>'codeId', 'email', s.email, 'name', s.full_name, 'code', v->>'code'));
    END IF;
    RETURN jsonb_build_object('id', s.staff_id, 'name', s.full_name, 'role', s.role);
END $$;

-- Second step. Returns {id, name, role}, or {"error": "..."} for a wrong code (attempt counted).
CREATE OR REPLACE FUNCTION rims.api_verify_login_code(p_challenge UUID, p_code TEXT) RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path = rims, public AS $$
DECLARE v_staff TEXT; s rims.staff;
BEGIN
    IF NOT EXISTS (SELECT 1 FROM rims.auth_codes WHERE code_id = p_challenge AND purpose = 'login_2fa') THEN
        RAISE EXCEPTION 'This code has expired. Sign in again to get a new one.';
    END IF;
    v_staff := rims.check_code(p_challenge, p_code);
    IF v_staff IS NULL THEN
        RETURN jsonb_build_object('error', 'That code is not right. Check the email and try again.');
    END IF;
    SELECT * INTO s FROM rims.staff WHERE staff_id = v_staff AND is_active;
    IF s.staff_id IS NULL THEN RAISE EXCEPTION 'This account is not active.'; END IF;
    RETURN jsonb_build_object('id', s.staff_id, 'name', s.full_name, 'role', s.role);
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
