CREATE TABLE accounts (account_id TEXT PRIMARY KEY, epoch INTEGER NOT NULL DEFAULT 0, approved_world TEXT);
ALTER TABLE pairing_requests ADD COLUMN device_id TEXT;
ALTER TABLE pairing_requests ADD COLUMN label TEXT;
ALTER TABLE pairing_requests ADD COLUMN poll_after_ms INTEGER NOT NULL DEFAULT 0;
ALTER TABLE pairing_requests ADD COLUMN redeem_claim TEXT;
ALTER TABLE refresh_tokens ADD COLUMN claim TEXT;
CREATE TABLE phone_sessions (
  token_hash TEXT PRIMARY KEY,
  account_id TEXT NOT NULL REFERENCES accounts(account_id),
  csrf TEXT NOT NULL,
  expires_at_ms INTEGER NOT NULL
);
CREATE TABLE access_tokens (
  token_hash TEXT PRIMARY KEY,
  account_id TEXT NOT NULL,
  device_id TEXT NOT NULL,
  role TEXT NOT NULL CHECK (role IN ('publisher','writer')),
  epoch INTEGER NOT NULL,
  expires_at_ms INTEGER NOT NULL,
  FOREIGN KEY (account_id, device_id) REFERENCES devices(account_id, device_id)
);
CREATE TABLE revocations (
  account_id TEXT NOT NULL REFERENCES accounts(account_id),
  request_id TEXT NOT NULL,
  role TEXT NOT NULL CHECK (role IN ('publisher','writer')),
  target_epoch INTEGER NOT NULL,
  PRIMARY KEY (account_id, request_id)
);
CREATE TRIGGER revoke_session AFTER INSERT ON revocations BEGIN
  UPDATE devices SET revoked = 1 WHERE account_id = NEW.account_id AND role = NEW.role AND revoked = 0;
  UPDATE accounts SET epoch = NEW.target_epoch WHERE account_id = NEW.account_id AND NEW.role = 'writer';
  UPDATE campaigns SET writer_epoch = NEW.target_epoch WHERE account_id = NEW.account_id AND NEW.role = 'writer';
END;
CREATE TABLE backend_manifests (
  account_id TEXT NOT NULL,
  checkpoint_id TEXT NOT NULL,
  request_id TEXT NOT NULL,
  world_id TEXT NOT NULL,
  manifest_json TEXT NOT NULL,
  PRIMARY KEY (account_id, checkpoint_id),
  UNIQUE (account_id, request_id),
  FOREIGN KEY (account_id, checkpoint_id) REFERENCES checkpoints(account_id, checkpoint_id)
);
CREATE TABLE genesis_points (
  account_id TEXT PRIMARY KEY REFERENCES campaigns(account_id),
  checkpoint_id TEXT NOT NULL,
  first_week TEXT NOT NULL,
  request_id TEXT NOT NULL,
  committed_at_ms INTEGER NOT NULL,
  writer_epoch INTEGER NOT NULL,
  FOREIGN KEY (account_id, checkpoint_id) REFERENCES checkpoints(account_id, checkpoint_id)
);
CREATE TRIGGER manifest_verify_world BEFORE INSERT ON game_commits BEGIN
  SELECT RAISE(ABORT, 'foreign_checkpoint') WHERE NOT EXISTS (
    SELECT 1 FROM backend_manifests m JOIN campaigns c ON c.account_id=m.account_id AND c.world_id=m.world_id
    WHERE m.account_id=NEW.account_id AND m.checkpoint_id=NEW.checkpoint_id
  );
END;
