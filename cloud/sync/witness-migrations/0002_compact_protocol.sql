CREATE TABLE compact_witness_heads (
  account_id TEXT PRIMARY KEY,
  seq INTEGER NOT NULL,
  head TEXT NOT NULL
);

CREATE TABLE compact_witness_records (
  account_id TEXT NOT NULL,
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

CREATE TABLE compact_witness_size (id INTEGER PRIMARY KEY CHECK(id=1), octets INTEGER NOT NULL);
INSERT INTO compact_witness_size VALUES (1,0);

CREATE TRIGGER compact_witness_append BEFORE INSERT ON compact_witness_records BEGIN
  SELECT RAISE(ABORT,'compact_witness_head') WHERE
    NEW.seq<>COALESCE((SELECT seq+1 FROM compact_witness_heads WHERE account_id=NEW.account_id),0)
    OR COALESCE(NEW.parent,'')<>COALESCE((SELECT head FROM compact_witness_heads WHERE account_id=NEW.account_id),'');
END;

CREATE TRIGGER compact_witness_persist AFTER INSERT ON compact_witness_records BEGIN
  UPDATE compact_witness_size SET octets=octets+length(NEW.record_json)+length(NEW.receipt_json)+256 WHERE id=1;
  SELECT RAISE(ABORT,'compact_witness_budget') WHERE
    (SELECT octets FROM compact_witness_size WHERE id=1)+(SELECT octets FROM storage_budget WHERE id=1)>400000000;
  INSERT INTO compact_witness_heads VALUES (NEW.account_id,NEW.seq,NEW.head)
    ON CONFLICT(account_id) DO UPDATE SET seq=excluded.seq,head=excluded.head;
END;
