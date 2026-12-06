-- 011: the inventory manager keeps track of every account: when each one last signed in,
-- and a new password can be set for anyone who forgets theirs. Needs 010. Keeps all data.
-- Passwords stay stored one-way (bcrypt): nobody can read a password back, only set a new one.
BEGIN;
SET search_path = rims, public;

ALTER TABLE rims.staff ADD COLUMN IF NOT EXISTS last_login_at TIMESTAMPTZ;
ALTER TABLE rims.staff ADD COLUMN IF NOT EXISTS password_changed_at TIMESTAMPTZ;

-- Sign-in with staff ID and password; remembers when each account last signed in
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
    UPDATE rims.staff SET last_login_at = now() WHERE staff_id = s.staff_id;
    RETURN jsonb_build_object('id', s.staff_id, 'name', s.full_name, 'role', s.role);
END $$;

CREATE OR REPLACE FUNCTION rims.api_staff_list(p_staff_id TEXT) RETURNS JSONB
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = rims, public AS $$
BEGIN
    PERFORM rims.require_manager(p_staff_id);
    RETURN coalesce((
        SELECT jsonb_agg(jsonb_build_object(
            'id', s.staff_id, 'name', s.full_name, 'role', s.role,
            'status', rims.staff_status(s), 'createdAt', s.created_at,
            'lastLoginAt', s.last_login_at, 'passwordChangedAt', s.password_changed_at)
            ORDER BY s.role, s.staff_id)
        FROM rims.staff s), '[]'::jsonb);
END $$;

-- The manager sets a new password for any account (including their own)
CREATE OR REPLACE FUNCTION rims.api_reset_staff_password(p_staff_id TEXT, p_target TEXT, p_new_password TEXT) RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = rims, public AS $$
BEGIN
    PERFORM rims.require_manager(p_staff_id);
    IF p_new_password IS NULL OR length(p_new_password) < 8 THEN
        RAISE EXCEPTION 'Password must be at least 8 characters';
    END IF;
    UPDATE rims.staff
    SET password_hash = crypt(p_new_password, gen_salt('bf')), password_changed_at = now()
    WHERE staff_id = upper(p_target);
    IF NOT FOUND THEN RAISE EXCEPTION 'Account % not found.', p_target; END IF;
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
