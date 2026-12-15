CREATE TABLE deployment_control (
  id INTEGER PRIMARY KEY CHECK(id=1),
  paused INTEGER NOT NULL CHECK(paused IN (0,1)),
  reason TEXT NOT NULL CHECK(reason IN ('ready','operator','quota','storage')),
  daily_limit INTEGER NOT NULL CHECK(daily_limit BETWEEN 1 AND 5000)
);
INSERT INTO deployment_control VALUES (1,0,'ready',1000);

CREATE TABLE deployment_usage (
  day TEXT PRIMARY KEY,
  writes INTEGER NOT NULL CHECK(writes>0)
);

-- Covers an in-flight request that passed the HTTP guard before maintenance began.
CREATE TRIGGER deployment_fence_compact BEFORE INSERT ON compact_writes
WHEN (SELECT paused FROM deployment_control WHERE id=1)=1 BEGIN
  SELECT RAISE(ABORT,'deployment_paused');
END;

CREATE TRIGGER deployment_fence_source BEFORE INSERT ON weekly_revisions
WHEN (SELECT paused FROM deployment_control WHERE id=1)=1 BEGIN
  SELECT RAISE(ABORT,'deployment_paused');
END;
