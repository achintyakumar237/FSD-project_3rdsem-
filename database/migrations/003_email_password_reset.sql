-- 003: email addresses on accounts, and password reset with a 6-digit emailed code.
-- Safe to run on a database from version 1.2; keeps all data.
BEGIN;
SET search_path = rims, public;

ALTER TABLE rims.staff ADD COLUMN IF NOT EXISTS email VARCHAR(254);
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'staff_email_format') THEN
        ALTER TABLE rims.staff ADD CONSTRAINT staff_email_format
            CHECK (email IS NULL OR email ~ '^[^@\s]+@[^@\s]+\.[^@\s]+$');
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_type t JOIN pg_namespace n ON n.oid = t.typnamespace
                   WHERE t.typname = 'code_purpose' AND n.nspname = 'rims') THEN
        CREATE TYPE rims.code_purpose AS ENUM ('password_reset', 'login_2fa');
    END IF;
END $$;
CREATE UNIQUE INDEX IF NOT EXISTS staff_email_lower_key ON rims.staff (lower(email)) WHERE email IS NOT NULL;

-- 6-digit codes sent by email. Only a bcrypt hash of each code is stored.
CREATE TABLE IF NOT EXISTS rims.auth_codes (
    code_id    UUID              PRIMARY KEY DEFAULT gen_random_uuid(),
    staff_id   VARCHAR(10)       NOT NULL REFERENCES rims.staff(staff_id) ON DELETE CASCADE,
    purpose    rims.code_purpose NOT NULL,
    code_hash  TEXT              NOT NULL,
    expires_at TIMESTAMPTZ       NOT NULL,
    attempts   INTEGER           NOT NULL DEFAULT 0,
    used_at    TIMESTAMPTZ
);

-- Demo accounts get placeholder emails (change them to real ones to receive codes)
UPDATE rims.staff SET email = lower(staff_id) || '@restaurant.test'
WHERE email IS NULL AND staff_id IN ('REC001', 'KIT001');

CREATE OR REPLACE FUNCTION rims.new_code() RETURNS TEXT LANGUAGE sql AS $$
    SELECT lpad(((('x' || encode(gen_random_bytes(4), 'hex'))::bit(32)::bigint) % 1000000)::text, 6, '0');
$$;

-- Creates a code for one staff member and purpose; earlier unused codes stop working.
CREATE OR REPLACE FUNCTION rims.issue_code(p_staff_id TEXT, p_purpose rims.code_purpose, p_minutes INTEGER)
RETURNS JSONB LANGUAGE plpgsql AS $$
DECLARE v_code TEXT := rims.new_code(); v_id UUID;
BEGIN
    UPDATE rims.auth_codes SET used_at = now()
    WHERE staff_id = p_staff_id AND purpose = p_purpose AND used_at IS NULL;
    INSERT INTO rims.auth_codes (staff_id, purpose, code_hash, expires_at)
    VALUES (p_staff_id, p_purpose, crypt(v_code, gen_salt('bf')), now() + make_interval(mins => p_minutes))
    RETURNING code_id INTO v_id;
    RETURN jsonb_build_object('codeId', v_id, 'code', v_code);
END $$;

-- Checks a code. Returns the staff ID when right, NULL when wrong (the attempt is counted).
-- A wrong code must NOT raise an error: that would roll back the attempt counter.
CREATE OR REPLACE FUNCTION rims.check_code(p_code_id UUID, p_code TEXT) RETURNS TEXT
LANGUAGE plpgsql AS $$
DECLARE c rims.auth_codes;
BEGIN
    SELECT * INTO c FROM rims.auth_codes WHERE code_id = p_code_id FOR UPDATE;
    IF c.code_id IS NULL OR c.used_at IS NOT NULL OR c.expires_at < now() THEN
        RAISE EXCEPTION 'This code has expired. Request a new one.';
    END IF;
    IF c.attempts >= 5 THEN
        RAISE EXCEPTION 'Too many wrong attempts. Request a new code.';
    END IF;
    IF c.code_hash <> crypt(coalesce(trim(p_code), ''), c.code_hash) THEN
        UPDATE rims.auth_codes SET attempts = attempts + 1 WHERE code_id = p_code_id;
        RETURN NULL;
    END IF;
    UPDATE rims.auth_codes SET used_at = now() WHERE code_id = p_code_id;
    RETURN c.staff_id;
END $$;

-- Sign-up now asks for an email address (used for password reset codes).
DROP FUNCTION IF EXISTS rims.api_signup(TEXT, TEXT, TEXT, TEXT);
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

    IF p_role = 'manager' THEN
        PERFORM pg_advisory_xact_lock(74011, 1);
        IF EXISTS (SELECT 1 FROM rims.staff WHERE role = 'manager') THEN
            RAISE EXCEPTION 'An inventory manager account already exists. Contact the administrator to create another.';
        END IF;
    END IF;

    INSERT INTO rims.staff (staff_id, full_name, role, password_hash, email)
    VALUES (v_staff_id, v_full_name, p_role::rims.staff_role, crypt(p_password, gen_salt('bf')), v_email);

    RETURN jsonb_build_object('id', v_staff_id, 'name', v_full_name, 'role', p_role);
EXCEPTION
    WHEN unique_violation THEN
        RAISE EXCEPTION 'That staff ID is already registered' USING ERRCODE = '23505';
END;
$$;

-- Step 1 of a reset: by staff ID or email. Returns NULL when there is no matching
-- account with an email (the app shows the same message either way).
CREATE OR REPLACE FUNCTION rims.api_request_password_reset(p_login TEXT) RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path = rims, public AS $$
DECLARE s rims.staff; v JSONB;
BEGIN
    SELECT * INTO s FROM rims.staff
    WHERE (lower(staff_id) = lower(trim(p_login)) OR lower(email) = lower(trim(p_login)))
      AND email IS NOT NULL AND is_active;
    IF s.staff_id IS NULL THEN RETURN NULL; END IF;
    v := rims.issue_code(s.staff_id, 'password_reset', 15);
    RETURN jsonb_build_object('email', s.email, 'name', s.full_name, 'code', v->>'code');
END $$;

-- Step 2: check the code and set the new password. Returns {"ok": true} or {"error": "..."}.
CREATE OR REPLACE FUNCTION rims.api_reset_password(p_login TEXT, p_code TEXT, p_new_password TEXT) RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path = rims, public AS $$
DECLARE v_code_id UUID; v_staff TEXT;
BEGIN
    IF length(coalesce(p_new_password, '')) < 8 THEN
        RAISE EXCEPTION 'Password must be at least 8 characters';
    END IF;
    SELECT c.code_id INTO v_code_id
    FROM rims.auth_codes c JOIN rims.staff s USING (staff_id)
    WHERE (lower(s.staff_id) = lower(trim(p_login)) OR lower(s.email) = lower(trim(p_login)))
      AND c.purpose = 'password_reset' AND c.used_at IS NULL
    ORDER BY c.expires_at DESC LIMIT 1;
    IF v_code_id IS NULL THEN
        RAISE EXCEPTION 'This code has expired. Request a new one.';
    END IF;
    v_staff := rims.check_code(v_code_id, p_code);
    IF v_staff IS NULL THEN
        RETURN jsonb_build_object('error', 'That code is not right. Check the email and try again.');
    END IF;
    UPDATE rims.staff SET password_hash = crypt(p_new_password, gen_salt('bf')) WHERE staff_id = v_staff;
    RETURN jsonb_build_object('ok', TRUE);
END $$;

-- Only the api_ functions may be called by the app's login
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
