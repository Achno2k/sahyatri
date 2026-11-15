-- +goose Up
CREATE TYPE gender AS ENUM ('male', 'female', 'other');
CREATE TYPE auth_provider AS ENUM ('phone', 'google', 'apple');
CREATE TYPE otp_purpose AS ENUM ('login', 'link_phone');
CREATE TYPE session_platform AS ENUM ('ios', 'android');

CREATE TABLE users (
  id                uuid PRIMARY KEY,
  phone             text UNIQUE CHECK (phone ~ '^\+[1-9][0-9]{6,14}$'),
  phone_verified_at timestamptz,
  name              text NOT NULL,
  gender            gender,
  email             text,
  dob               date,
  bio               text,
  photo_key         text,
  onboarded_at      timestamptz,
  rating_avg        numeric(2,1) CHECK (rating_avg BETWEEN 1 AND 5),
  rating_count      int NOT NULL DEFAULT 0 CHECK (rating_count >= 0),
  deleted_at        timestamptz,
  created_at        timestamptz NOT NULL DEFAULT now(),
  updated_at        timestamptz NOT NULL DEFAULT now()
);
CREATE TRIGGER users_updated_at BEFORE UPDATE ON users FOR EACH ROW EXECUTE FUNCTION set_updated_at();

-- onboarded_at is set once, by the server, when name, gender and a verified phone all exist.
-- +goose StatementBegin
CREATE FUNCTION set_onboarded_at() RETURNS trigger AS $$
BEGIN
  IF NEW.onboarded_at IS NULL AND NEW.name <> '' AND NEW.gender IS NOT NULL AND NEW.phone_verified_at IS NOT NULL THEN
    NEW.onboarded_at = now();
  END IF;
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;
-- +goose StatementEnd
CREATE TRIGGER users_onboarded BEFORE INSERT OR UPDATE ON users FOR EACH ROW EXECUTE FUNCTION set_onboarded_at();

CREATE TABLE auth_identities (
  id           uuid PRIMARY KEY,
  user_id      uuid NOT NULL REFERENCES users(id),
  provider     auth_provider NOT NULL,
  provider_uid text NOT NULL,
  created_at   timestamptz NOT NULL DEFAULT now(),
  updated_at   timestamptz NOT NULL DEFAULT now(),
  UNIQUE (provider, provider_uid)
);
CREATE INDEX auth_identities_user_id_idx ON auth_identities (user_id);
CREATE TRIGGER auth_identities_updated_at BEFORE UPDATE ON auth_identities FOR EACH ROW EXECUTE FUNCTION set_updated_at();

-- request_ip is not in the LLD table list; it backs the "20 sends per IP per hour" limit.
CREATE TABLE otp_challenges (
  id          uuid PRIMARY KEY,
  phone       text NOT NULL,
  purpose     otp_purpose NOT NULL,
  code_hash   text NOT NULL,
  attempts    int NOT NULL DEFAULT 0 CHECK (attempts >= 0),
  expires_at  timestamptz NOT NULL,
  consumed_at timestamptz,
  request_ip  inet,
  created_at  timestamptz NOT NULL DEFAULT now(),
  updated_at  timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX otp_challenges_phone_created_idx ON otp_challenges (phone, created_at);
CREATE INDEX otp_challenges_ip_created_idx ON otp_challenges (request_ip, created_at);
CREATE TRIGGER otp_challenges_updated_at BEFORE UPDATE ON otp_challenges FOR EACH ROW EXECUTE FUNCTION set_updated_at();

CREATE TABLE sessions (
  id           uuid PRIMARY KEY,
  user_id      uuid NOT NULL REFERENCES users(id),
  platform     session_platform NOT NULL,
  fcm_token    text,
  expires_at   timestamptz NOT NULL,
  last_used_at timestamptz,
  revoked_at   timestamptz,
  created_at   timestamptz NOT NULL DEFAULT now(),
  updated_at   timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX sessions_user_id_idx ON sessions (user_id);
CREATE TRIGGER sessions_updated_at BEFORE UPDATE ON sessions FOR EACH ROW EXECUTE FUNCTION set_updated_at();

CREATE TABLE refresh_tokens (
  id          uuid PRIMARY KEY,
  session_id  uuid NOT NULL REFERENCES sessions(id),
  token_hash  text NOT NULL UNIQUE,
  consumed_at timestamptz,
  retry_used  boolean NOT NULL DEFAULT false,
  created_at  timestamptz NOT NULL DEFAULT now(),
  updated_at  timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX refresh_tokens_session_id_idx ON refresh_tokens (session_id);
CREATE TRIGGER refresh_tokens_updated_at BEFORE UPDATE ON refresh_tokens FOR EACH ROW EXECUTE FUNCTION set_updated_at();

-- +goose Down
DROP TABLE refresh_tokens;
DROP TABLE sessions;
DROP TABLE otp_challenges;
DROP TABLE auth_identities;
DROP TABLE users;
DROP FUNCTION set_onboarded_at();
DROP TYPE session_platform;
DROP TYPE otp_purpose;
DROP TYPE auth_provider;
DROP TYPE gender;
