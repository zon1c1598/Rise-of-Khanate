-- Only confirmation of an independently readable archive allows reclaiming a verified staging copy.
CREATE TABLE checkpoint_cold (
  account_id TEXT NOT NULL,
  checkpoint_id TEXT NOT NULL,
  commit_id TEXT NOT NULL,
  PRIMARY KEY (account_id, checkpoint_id),
  FOREIGN KEY (account_id, checkpoint_id) REFERENCES checkpoints(account_id, checkpoint_id)
);

CREATE INDEX game_commits_checkpoint ON game_commits(account_id,checkpoint_id);

DROP TRIGGER checkpoint_parts_no_delete;
CREATE TRIGGER checkpoint_parts_no_delete BEFORE DELETE ON checkpoint_chunks
WHEN EXISTS (SELECT 1 FROM checkpoints WHERE account_id = OLD.account_id
  AND checkpoint_id = OLD.checkpoint_id AND verified = 1)
  AND NOT EXISTS (SELECT 1 FROM checkpoint_cold WHERE account_id = OLD.account_id
    AND checkpoint_id = OLD.checkpoint_id)
  AND NOT EXISTS (SELECT 1 FROM staged_at s WHERE s.account_id = OLD.account_id
    AND s.checkpoint_id = OLD.checkpoint_id AND s.created_ms < (unixepoch('now')-86400)*1000
    AND NOT EXISTS (SELECT 1 FROM genesis_points g WHERE g.account_id = OLD.account_id
      AND g.checkpoint_id = OLD.checkpoint_id)
    AND NOT EXISTS (SELECT 1 FROM game_commits c WHERE c.account_id = OLD.account_id
      AND c.checkpoint_id = OLD.checkpoint_id)) BEGIN
  SELECT RAISE(ABORT, 'checkpoint_immutable');
END;

-- Reserve staging space up front. Failed archive checks keep their copy and eventually
-- stop uploads instead of letting unfinished or uncompactable files fill D1.
CREATE TABLE checkpoint_cache_budget (
  account_id TEXT PRIMARY KEY REFERENCES accounts(account_id),
  octets INTEGER NOT NULL CHECK(octets >= 0)
);
INSERT INTO checkpoint_cache_budget SELECT account_id,SUM(octets) FROM checkpoints GROUP BY account_id;

CREATE TRIGGER checkpoint_cache_reserve AFTER INSERT ON checkpoints BEGIN
  INSERT INTO checkpoint_cache_budget VALUES (NEW.account_id,NEW.octets)
    ON CONFLICT(account_id) DO UPDATE SET octets=octets+excluded.octets;
  SELECT CASE WHEN (SELECT octets FROM checkpoint_cache_budget WHERE account_id=NEW.account_id)>50331648
    THEN RAISE(ABORT,'checkpoint_cache_full') END;
END;

CREATE TRIGGER checkpoint_cache_archive AFTER INSERT ON checkpoint_cold BEGIN
  UPDATE checkpoint_cache_budget SET octets=octets-(SELECT octets FROM checkpoints WHERE account_id=NEW.account_id
    AND checkpoint_id=NEW.checkpoint_id) WHERE account_id=NEW.account_id;
END;

CREATE TRIGGER checkpoint_cache_release AFTER DELETE ON checkpoints BEGIN
  UPDATE checkpoint_cache_budget SET octets=octets-OLD.octets WHERE account_id=OLD.account_id;
END;
