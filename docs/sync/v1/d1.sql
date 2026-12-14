-- Proposed Workers/D1 contract schema. Executed as a local SQLite fixture in tests.
PRAGMA foreign_keys = ON;

CREATE TABLE devices (
  account_id TEXT NOT NULL,
  device_id TEXT NOT NULL,
  role TEXT NOT NULL CHECK (role IN ('publisher', 'writer')),
  revoked INTEGER NOT NULL DEFAULT 0 CHECK (revoked IN (0, 1)),
  PRIMARY KEY (account_id, device_id)
);

CREATE UNIQUE INDEX one_active_device_per_role ON devices(account_id, role) WHERE revoked = 0;

CREATE TABLE pairing_requests (
  device_code_hash TEXT PRIMARY KEY,
  user_code_hash TEXT NOT NULL UNIQUE,
  expires_at_ms INTEGER NOT NULL,
  state TEXT NOT NULL CHECK (state IN ('pending','approved','denied','redeemed')),
  account_id TEXT,
  target_world_id TEXT,
  UNIQUE (device_code_hash, state)
);

CREATE TABLE refresh_tokens (
  token_hash TEXT PRIMARY KEY,
  account_id TEXT NOT NULL,
  device_id TEXT NOT NULL,
  family_id TEXT NOT NULL,
  ordinal INTEGER NOT NULL CHECK (ordinal >= 0),
  writer_epoch INTEGER NOT NULL CHECK (writer_epoch > 0),
  expires_at_ms INTEGER NOT NULL,
  consumed_at_ms INTEGER,
  UNIQUE (family_id, ordinal),
  FOREIGN KEY (account_id, device_id) REFERENCES devices(account_id, device_id)
);

CREATE TABLE campaigns (
  account_id TEXT PRIMARY KEY,
  world_id TEXT NOT NULL UNIQUE,
  writer_id TEXT NOT NULL,
  writer_epoch INTEGER NOT NULL CHECK (writer_epoch > 0),
  head TEXT NOT NULL,
  witnessed_head TEXT NOT NULL,
  next_week TEXT NOT NULL,
  FOREIGN KEY (account_id, writer_id) REFERENCES devices(account_id, device_id)
);

CREATE TABLE weekly_revisions (
  feed_seq INTEGER PRIMARY KEY AUTOINCREMENT,
  account_id TEXT NOT NULL,
  week_start TEXT NOT NULL,
  revision INTEGER NOT NULL CHECK (revision > 0),
  event_id TEXT NOT NULL,
  policy TEXT NOT NULL,
  status TEXT NOT NULL CHECK (status IN ('rated', 'frozen', 'pending')),
  closes_at_ms INTEGER NOT NULL,
  event_hash TEXT NOT NULL CHECK (length(event_hash) = 64),
  payload_json TEXT NOT NULL,
  UNIQUE (account_id, week_start, revision),
  UNIQUE (account_id, event_id)
);

CREATE INDEX weekly_feed ON weekly_revisions(account_id, feed_seq);

-- The publication and this receipt are written in one transactional D1 batch.
CREATE TABLE publication_receipts (
  account_id TEXT NOT NULL,
  request_id TEXT NOT NULL,
  request_hash TEXT NOT NULL CHECK (length(request_hash) = 64),
  event_id TEXT NOT NULL,
  PRIMARY KEY (account_id, request_id),
  FOREIGN KEY (account_id, event_id) REFERENCES weekly_revisions(account_id, event_id)
);

CREATE TRIGGER revision_order BEFORE INSERT ON weekly_revisions BEGIN
  SELECT RAISE(ABORT, 'revision_gap') WHERE NEW.revision <> COALESCE((
    SELECT MAX(revision) + 1 FROM weekly_revisions
    WHERE account_id = NEW.account_id AND week_start = NEW.week_start
  ), 1);
END;

-- Chunk SHA and ordered root are verified by the Worker before verified becomes 1.
CREATE TABLE checkpoints (
  account_id TEXT NOT NULL REFERENCES campaigns(account_id),
  checkpoint_id TEXT NOT NULL,
  sha256 TEXT NOT NULL CHECK (length(sha256) = 64),
  save_version INTEGER NOT NULL CHECK (save_version = 6),
  octets INTEGER NOT NULL CHECK (octets BETWEEN 1 AND 67108864),
  parts INTEGER NOT NULL CHECK (parts BETWEEN 1 AND 256),
  verified INTEGER NOT NULL DEFAULT 0 CHECK (verified IN (0, 1)),
  PRIMARY KEY (account_id, checkpoint_id)
);

CREATE TABLE checkpoint_chunks (
  account_id TEXT NOT NULL,
  checkpoint_id TEXT NOT NULL,
  part INTEGER NOT NULL CHECK (part BETWEEN 0 AND 255),
  sha256 TEXT NOT NULL CHECK (length(sha256) = 64),
  bytes BLOB NOT NULL CHECK (length(bytes) BETWEEN 1 AND 262144),
  PRIMARY KEY (account_id, checkpoint_id, part),
  FOREIGN KEY (account_id, checkpoint_id) REFERENCES checkpoints(account_id, checkpoint_id)
);

CREATE TABLE game_commits (
  account_id TEXT NOT NULL REFERENCES campaigns(account_id),
  commit_id TEXT NOT NULL,
  parent_head TEXT NOT NULL,
  expected_epoch INTEGER NOT NULL,
  writer_id TEXT NOT NULL,
  request_id TEXT NOT NULL,
  request_hash TEXT NOT NULL CHECK (length(request_hash) = 64),
  operation_id TEXT NOT NULL,
  kind TEXT NOT NULL CHECK (kind IN ('week_close', 'capture', 'construction', 'convoy')),
  assigned_week TEXT NOT NULL,
  source_revision INTEGER,
  checkpoint_id TEXT NOT NULL,
  committed_at_ms INTEGER NOT NULL,
  PRIMARY KEY (account_id, commit_id),
  UNIQUE (account_id, request_id),
  UNIQUE (account_id, operation_id),
  UNIQUE (account_id, parent_head),
  CHECK ((kind = 'week_close') = (source_revision IS NOT NULL)),
  FOREIGN KEY (account_id, checkpoint_id) REFERENCES checkpoints(account_id, checkpoint_id)
);

-- Monotone registry independent of the local save, revision, device and writer epoch.
CREATE TABLE settled_weeks (
  account_id TEXT NOT NULL,
  week_start TEXT NOT NULL,
  revision INTEGER NOT NULL,
  commit_id TEXT NOT NULL,
  PRIMARY KEY (account_id, week_start),
  FOREIGN KEY (account_id, week_start, revision) REFERENCES weekly_revisions(account_id, week_start, revision),
  FOREIGN KEY (account_id, commit_id) REFERENCES game_commits(account_id, commit_id)
);

CREATE TRIGGER game_commit_guard BEFORE INSERT ON game_commits BEGIN
  SELECT RAISE(ABORT, 'writer_or_head_mismatch') WHERE NOT EXISTS (
    SELECT 1 FROM campaigns c JOIN devices d
    ON d.account_id = c.account_id AND d.device_id = c.writer_id
    WHERE c.account_id = NEW.account_id AND c.writer_id = NEW.writer_id
      AND c.writer_epoch = NEW.expected_epoch AND c.head = NEW.parent_head
      AND c.witnessed_head = c.head AND d.role = 'writer' AND d.revoked = 0
  );
  SELECT RAISE(ABORT, 'checkpoint_unverified') WHERE NOT EXISTS (
    SELECT 1 FROM checkpoints WHERE account_id = NEW.account_id
      AND checkpoint_id = NEW.checkpoint_id AND verified = 1
  );
  SELECT RAISE(ABORT, 'week_not_ready') WHERE NEW.kind = 'week_close' AND NOT EXISTS (
    SELECT 1 FROM campaigns c JOIN weekly_revisions w
    ON w.account_id = c.account_id AND w.week_start = c.next_week
    WHERE c.account_id = NEW.account_id AND c.next_week = NEW.assigned_week
      AND w.revision = NEW.source_revision AND w.status IN ('rated', 'frozen')
      AND w.closes_at_ms <= NEW.committed_at_ms
      AND w.revision = (SELECT MAX(r.revision) FROM weekly_revisions r
        WHERE r.account_id = w.account_id AND r.week_start = w.week_start)
  );
  SELECT RAISE(ABORT, 'operation_week_mismatch') WHERE NEW.kind <> 'week_close' AND NOT EXISTS (
    SELECT 1 FROM campaigns c JOIN settled_weeks s
    ON s.account_id = c.account_id AND s.week_start = date(c.next_week, '-7 days')
    JOIN weekly_revisions w ON w.account_id = s.account_id AND w.week_start = s.week_start AND w.revision = s.revision
    WHERE c.account_id = NEW.account_id AND s.week_start = NEW.assigned_week AND w.status = 'rated'
  );
END;

CREATE TRIGGER game_commit_publish AFTER INSERT ON game_commits BEGIN
  INSERT INTO settled_weeks (account_id, week_start, revision, commit_id)
    SELECT NEW.account_id, NEW.assigned_week, NEW.source_revision, NEW.commit_id WHERE NEW.kind = 'week_close';
  UPDATE campaigns SET head = NEW.commit_id,
    next_week = CASE WHEN NEW.kind = 'week_close' THEN date(next_week, '+7 days') ELSE next_week END
    WHERE account_id = NEW.account_id;
END;

CREATE TRIGGER checkpoint_verify_parts BEFORE UPDATE OF verified ON checkpoints
WHEN OLD.verified = 0 AND NEW.verified = 1 BEGIN
  SELECT RAISE(ABORT, 'checkpoint_parts_incomplete') WHERE NOT EXISTS (
    SELECT count(*) FROM checkpoint_chunks WHERE account_id = NEW.account_id AND checkpoint_id = NEW.checkpoint_id
    HAVING count(*) = NEW.parts AND min(part) = 0 AND max(part) = NEW.parts - 1
      AND sum(length(bytes)) = NEW.octets
  );
END;

CREATE TRIGGER checkpoint_unverified_on_insert BEFORE INSERT ON checkpoints
WHEN NEW.verified <> 0 BEGIN
  SELECT RAISE(ABORT, 'checkpoint_must_stage');
END;

CREATE TRIGGER checkpoint_manifest_immutable BEFORE UPDATE ON checkpoints
WHEN OLD.verified = 1 BEGIN
  SELECT RAISE(ABORT, 'checkpoint_immutable');
END;

CREATE TRIGGER checkpoint_parts_no_add BEFORE INSERT ON checkpoint_chunks
WHEN EXISTS (SELECT 1 FROM checkpoints WHERE account_id = NEW.account_id
  AND checkpoint_id = NEW.checkpoint_id AND verified = 1) BEGIN
  SELECT RAISE(ABORT, 'checkpoint_immutable');
END;

CREATE TRIGGER checkpoint_parts_no_update BEFORE UPDATE ON checkpoint_chunks
WHEN EXISTS (SELECT 1 FROM checkpoints WHERE verified = 1 AND (
  (account_id = OLD.account_id AND checkpoint_id = OLD.checkpoint_id)
  OR (account_id = NEW.account_id AND checkpoint_id = NEW.checkpoint_id))) BEGIN
  SELECT RAISE(ABORT, 'checkpoint_immutable');
END;

CREATE TRIGGER checkpoint_parts_no_delete BEFORE DELETE ON checkpoint_chunks
WHEN EXISTS (SELECT 1 FROM checkpoints WHERE account_id = OLD.account_id
  AND checkpoint_id = OLD.checkpoint_id AND verified = 1) BEGIN
  SELECT RAISE(ABORT, 'checkpoint_immutable');
END;
