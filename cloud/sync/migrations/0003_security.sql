CREATE TABLE request_counters (
  bucket TEXT NOT NULL,
  minute INTEGER NOT NULL,
  used INTEGER NOT NULL,
  PRIMARY KEY (bucket,minute)
);
CREATE INDEX request_counters_minute ON request_counters(minute);
CREATE TABLE restore_locks (
  account_id TEXT PRIMARY KEY,
  head TEXT NOT NULL,
  writer_id TEXT NOT NULL,
  epoch INTEGER NOT NULL
);
CREATE TRIGGER restore_lock_cas BEFORE INSERT ON restore_locks BEGIN
  SELECT RAISE(ABORT, 'restore_stale_head') WHERE NOT EXISTS (
    SELECT 1 FROM campaigns c JOIN devices d ON d.account_id=c.account_id AND d.device_id=c.writer_id
    WHERE c.account_id=NEW.account_id AND c.writer_id=NEW.writer_id AND c.writer_epoch=NEW.epoch
      AND c.head=NEW.head AND c.witnessed_head=c.head AND d.revoked=0 AND d.role='writer'
  );
END;
DROP TRIGGER game_commit_guard;
CREATE TRIGGER game_commit_guard BEFORE INSERT ON game_commits BEGIN
  SELECT RAISE(ABORT, 'writer_or_head_mismatch') WHERE NOT EXISTS (
    SELECT 1 FROM campaigns c JOIN devices d
    ON d.account_id = c.account_id AND d.device_id = c.writer_id
    WHERE c.account_id = NEW.account_id AND c.writer_id = NEW.writer_id
      AND c.writer_epoch = NEW.expected_epoch AND c.head = NEW.parent_head
      AND c.witnessed_head = c.head AND d.role = 'writer' AND d.revoked = 0
  ) AND NOT EXISTS(SELECT 1 FROM restore_locks WHERE account_id=NEW.account_id);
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
      AND (w.revision = (SELECT MAX(r.revision) FROM weekly_revisions r
        WHERE r.account_id = w.account_id AND r.week_start = w.week_start) OR EXISTS(SELECT 1 FROM restore_locks WHERE account_id=NEW.account_id))
  );
  SELECT RAISE(ABORT, 'operation_week_mismatch') WHERE NEW.kind <> 'week_close' AND NOT EXISTS (
    SELECT 1 FROM campaigns c JOIN settled_weeks s
    ON s.account_id = c.account_id AND s.week_start = date(c.next_week, '-7 days')
    JOIN weekly_revisions w ON w.account_id = s.account_id AND w.week_start = s.week_start AND w.revision = s.revision
    WHERE c.account_id = NEW.account_id AND s.week_start = NEW.assigned_week AND w.status = 'rated'
  );
END;
CREATE TABLE staged_at (
  account_id TEXT NOT NULL,
  checkpoint_id TEXT NOT NULL,
  created_ms INTEGER NOT NULL,
  PRIMARY KEY (account_id,checkpoint_id),
  FOREIGN KEY (account_id,checkpoint_id) REFERENCES checkpoints(account_id,checkpoint_id) ON DELETE CASCADE
);
CREATE INDEX staged_at_time ON staged_at(created_ms);
CREATE TRIGGER checkpoint_staging_time AFTER INSERT ON checkpoints BEGIN
  INSERT INTO staged_at VALUES (NEW.account_id,NEW.checkpoint_id,unixepoch('now')*1000);
END;
