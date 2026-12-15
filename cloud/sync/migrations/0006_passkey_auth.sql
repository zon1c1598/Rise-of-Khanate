CREATE TABLE owner_identity (
  account_id TEXT PRIMARY KEY REFERENCES accounts(account_id),
  generation INTEGER NOT NULL
);
CREATE TABLE owner_passkeys (
  account_id TEXT NOT NULL REFERENCES owner_identity(account_id),
  credential_id TEXT PRIMARY KEY,
  public_key TEXT NOT NULL,
  counter INTEGER NOT NULL,
  label TEXT NOT NULL,
  created_ms INTEGER NOT NULL
);
CREATE INDEX owner_passkeys_account ON owner_passkeys(account_id);
CREATE TABLE owner_sessions (
  token_hash TEXT PRIMARY KEY,
  account_id TEXT NOT NULL REFERENCES owner_identity(account_id),
  session_id TEXT NOT NULL UNIQUE,
  credential_id TEXT NOT NULL REFERENCES owner_passkeys(credential_id) ON DELETE CASCADE,
  csrf TEXT NOT NULL,
  created_ms INTEGER NOT NULL,
  expires_at_ms INTEGER NOT NULL
);
CREATE INDEX owner_sessions_account ON owner_sessions(account_id);
CREATE INDEX owner_sessions_expiry ON owner_sessions(expires_at_ms);
CREATE TABLE owner_recovery_codes (
  account_id TEXT NOT NULL REFERENCES owner_identity(account_id),
  code_hash TEXT NOT NULL,
  PRIMARY KEY(account_id,code_hash)
);
CREATE TABLE owner_challenges (
  challenge_hash TEXT PRIMARY KEY,
  browser_hash TEXT NOT NULL,
  account_id TEXT NOT NULL,
  mode TEXT NOT NULL,
  generation INTEGER NOT NULL,
  evidence TEXT,
  expires_at_ms INTEGER NOT NULL
);
CREATE INDEX owner_challenges_expiry ON owner_challenges(expires_at_ms);
CREATE TABLE owner_devices (
  account_id TEXT NOT NULL,
  device_id TEXT NOT NULL,
  PRIMARY KEY(account_id,device_id),
  FOREIGN KEY(account_id,device_id) REFERENCES devices(account_id,device_id) ON DELETE CASCADE
);
CREATE TABLE owner_publisher_sessions (
  token_hash TEXT PRIMARY KEY REFERENCES access_tokens(token_hash) ON DELETE CASCADE,
  session_hash TEXT NOT NULL REFERENCES owner_sessions(token_hash) ON DELETE CASCADE
);
CREATE INDEX owner_publisher_session_lookup ON owner_publisher_sessions(session_hash);
ALTER TABLE pairing_requests ADD COLUMN owner_approval TEXT;

-- A reservation exists only inside one D1 transaction. A competing login, recovery
-- or revocation cannot pass the same generation/session fence after it changes.
CREATE TABLE owner_gate (
  account_id TEXT PRIMARY KEY,
  mode TEXT NOT NULL CHECK(mode IN ('enroll','login','recover','add','manage')),
  generation INTEGER NOT NULL,
  evidence TEXT,
  counter INTEGER
);
CREATE TRIGGER owner_gate_checks BEFORE INSERT ON owner_gate BEGIN
  SELECT RAISE(ABORT,'owner_race') WHERE NEW.mode='enroll' AND EXISTS(
    SELECT 1 FROM owner_identity WHERE account_id=NEW.account_id);
  SELECT RAISE(ABORT,'owner_race') WHERE NEW.mode<>'enroll' AND NOT EXISTS(
    SELECT 1 FROM owner_identity WHERE account_id=NEW.account_id AND generation=NEW.generation);
  SELECT RAISE(ABORT,'owner_race') WHERE NEW.mode='recover' AND NOT EXISTS(
    SELECT 1 FROM owner_recovery_codes WHERE account_id=NEW.account_id AND code_hash=NEW.evidence);
  SELECT RAISE(ABORT,'owner_race') WHERE NEW.mode='login' AND NOT EXISTS(
    SELECT 1 FROM owner_passkeys WHERE account_id=NEW.account_id AND credential_id=NEW.evidence AND counter=NEW.counter);
  SELECT RAISE(ABORT,'owner_race') WHERE NEW.mode IN ('add','manage') AND NOT EXISTS(
    SELECT 1 FROM owner_sessions WHERE account_id=NEW.account_id AND token_hash=NEW.evidence
      AND expires_at_ms>unixepoch('now')*1000 AND created_ms>=unixepoch('now')*1000-600000);
  SELECT RAISE(ABORT,'owner_key_limit') WHERE NEW.mode='add' AND
    (SELECT count(*) FROM owner_passkeys WHERE account_id=NEW.account_id)>=8;
END;
