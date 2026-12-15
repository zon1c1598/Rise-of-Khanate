-- Apply only in a separate Workers Free D1 database. Keep room for indexes and SQLite pages.
CREATE TABLE witness_objects (
  object_key TEXT PRIMARY KEY,
  etag TEXT NOT NULL,
  metadata TEXT NOT NULL,
  data BLOB NOT NULL
) WITHOUT ROWID;

CREATE TABLE storage_budget (id INTEGER PRIMARY KEY CHECK(id=1), octets INTEGER NOT NULL);
INSERT INTO storage_budget VALUES (1,0);

CREATE TRIGGER witness_insert_budget AFTER INSERT ON witness_objects BEGIN
  UPDATE storage_budget SET octets=octets+length(NEW.data)+length(NEW.object_key)+length(NEW.metadata)+128 WHERE id=1;
  SELECT CASE WHEN (SELECT octets FROM storage_budget WHERE id=1)>400000000
    THEN RAISE(ABORT,'witness_budget_exceeded') END;
END;

CREATE TRIGGER witness_update_budget AFTER UPDATE ON witness_objects BEGIN
  UPDATE storage_budget SET octets=octets+length(NEW.data)+length(NEW.metadata)-length(OLD.data)-length(OLD.metadata) WHERE id=1;
  SELECT CASE WHEN (SELECT octets FROM storage_budget WHERE id=1)>400000000
    THEN RAISE(ABORT,'witness_budget_exceeded') END;
END;
