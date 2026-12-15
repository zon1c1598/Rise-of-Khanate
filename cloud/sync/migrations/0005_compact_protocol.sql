CREATE TABLE compact_heads (
  account_id TEXT PRIMARY KEY REFERENCES accounts(account_id),
  world_id TEXT NOT NULL UNIQUE,
  seq INTEGER NOT NULL,
  head TEXT NOT NULL,
  confirmed TEXT,
  state_json TEXT NOT NULL CHECK(length(state_json)<=65536),
  legacy_cursor TEXT,
  legacy_target TEXT
);

CREATE TABLE compact_records (
  account_id TEXT NOT NULL REFERENCES accounts(account_id),
  seq INTEGER NOT NULL CHECK(seq>=0),
  head TEXT NOT NULL,
  parent TEXT,
  request_id TEXT NOT NULL,
  operation_id TEXT NOT NULL,
  week TEXT,
  record_json TEXT NOT NULL CHECK(length(record_json)<=12288),
  receipt_json TEXT NOT NULL,
  PRIMARY KEY(account_id,seq),
  UNIQUE(account_id,head),
  UNIQUE(account_id,request_id),
  UNIQUE(account_id,operation_id),
  UNIQUE(account_id,week)
) WITHOUT ROWID;

-- This reservation is transaction-scoped. Other requests never see a partial update.
CREATE TABLE compact_writes (
  account_id TEXT PRIMARY KEY,
  device_id TEXT NOT NULL,
  epoch INTEGER NOT NULL,
  parent TEXT,
  source_hash TEXT,
  week TEXT,
  legacy_target TEXT,
  restoring INTEGER NOT NULL CHECK(restoring IN (0,1))
);

CREATE TRIGGER compact_write_fence BEFORE INSERT ON compact_writes BEGIN
  SELECT RAISE(ABORT,'compact_writer') WHERE NOT EXISTS (
    SELECT 1 FROM accounts a JOIN devices d ON a.account_id=d.account_id
    WHERE a.account_id=NEW.account_id AND a.epoch=NEW.epoch AND d.device_id=NEW.device_id
      AND d.role='writer' AND d.revoked=0
  );
  SELECT RAISE(ABORT,'compact_head') WHERE
    COALESCE((SELECT head FROM compact_heads WHERE account_id=NEW.account_id AND confirmed=head),'')
      <> COALESCE(NEW.parent,'')
    OR (NEW.parent IS NULL AND EXISTS (SELECT 1 FROM compact_heads WHERE account_id=NEW.account_id));
  SELECT RAISE(ABORT,'compact_legacy_head') WHERE NEW.parent IS NULL AND NEW.restoring=0 AND (
    (NEW.legacy_target IS NULL AND EXISTS(SELECT 1 FROM campaigns WHERE account_id=NEW.account_id))
    OR (NEW.legacy_target IS NOT NULL AND NOT EXISTS(SELECT 1 FROM campaigns WHERE account_id=NEW.account_id
      AND head=NEW.legacy_target AND witnessed_head=head))
  );
  SELECT RAISE(ABORT,'compact_source') WHERE NEW.source_hash IS NOT NULL AND NOT EXISTS (
    SELECT 1 FROM weekly_revisions w
    WHERE w.account_id=NEW.account_id AND w.week_start=NEW.week AND w.event_hash=NEW.source_hash
      AND w.status IN ('rated','frozen') AND w.closes_at_ms<=unixepoch('now')*1000
      AND w.revision=(SELECT MAX(r.revision) FROM weekly_revisions r WHERE r.account_id=w.account_id AND r.week_start=w.week_start)
  );
END;

CREATE INDEX compact_legacy_parent ON game_commits(account_id,parent_head);

CREATE TRIGGER compact_disables_legacy_ops BEFORE INSERT ON game_commits
WHEN EXISTS(SELECT 1 FROM compact_heads WHERE account_id=NEW.account_id) BEGIN
  SELECT RAISE(ABORT,'compact_world_enrolled');
END;

CREATE TRIGGER compact_disables_legacy_enrollment BEFORE INSERT ON campaigns
WHEN EXISTS(SELECT 1 FROM compact_heads WHERE account_id=NEW.account_id) BEGIN
  SELECT RAISE(ABORT,'compact_world_enrolled');
END;
