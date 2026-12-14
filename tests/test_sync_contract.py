"""Local contract checks. No Worker, network, real account or device is used."""
import copy
import datetime as dt
import json
import sqlite3
import unittest
from pathlib import Path
from zoneinfo import ZoneInfo

from jsonschema import Draft202012Validator, FormatChecker

ROOT = Path(__file__).resolve().parents[1] / "docs" / "sync" / "v1"
SCHEMA = json.loads((ROOT / "weekly-result.schema.json").read_text())
FIXTURES = json.loads((ROOT / "fixtures.json").read_text())
SQL = (ROOT / "d1.sql").read_text()
ZONE = ZoneInfo("Asia/Almaty")
HASH = "0" * 64
FIRST = "2027-01-04"
SECOND = "2027-01-11"
CLOSED = int(dt.datetime(2027, 2, 1, tzinfo=dt.UTC).timestamp() * 1000)
VALIDATE = Draft202012Validator(SCHEMA, format_checker=FormatChecker()).validate


def close_at(start):
    monday = dt.date.fromisoformat(start)
    if monday.weekday() != 0:
        raise ValueError("not Monday")
    return dt.datetime.combine(monday + dt.timedelta(days=7), dt.time(), ZONE).astimezone(dt.UTC)


def week_semantics(event, now):
    VALIDATE(event)
    if now < close_at(event["week_start"]):
        raise ValueError("still open")
    if event["status"] == "rated":
        first = dt.date.fromisoformat(event["week_start"])
        days = event["rating"]["days"]
        if [day["date"] for day in days] != [str(first + dt.timedelta(days=i)) for i in range(7)]:
            raise ValueError("noncanonical days")
        if sum(day["mode"] != "ordinary" for day in days) > 1:
            raise ValueError("too many flex days")


class WireTests(unittest.TestCase):
    def test_valid_fixtures_and_schema(self):
        Draft202012Validator.check_schema(SCHEMA)
        now = dt.datetime(2027, 2, 1, tzinfo=dt.UTC)
        for name, event in FIXTURES.items():
            with self.subTest(name=name):
                week_semantics(event, now)

    def test_strict_day_and_no_medical_data(self):
        row = copy.deepcopy(FIXTURES["rated"])
        row["rating"]["days"][0]["calories"] = 2100
        self.assertFalse(Draft202012Validator(SCHEMA).is_valid(row))
        del row["rating"]["days"][0]["calories"]
        row["rating"]["days"][0]["s_bp"] = 20000
        self.assertFalse(Draft202012Validator(SCHEMA).is_valid(row))

    def test_pending_has_no_rewards_payload(self):
        row = FIXTURES["pending"] | {"rating": FIXTURES["rated"]["rating"]}
        self.assertFalse(Draft202012Validator(SCHEMA).is_valid(row))

    def test_flex_modes(self):
        row = copy.deepcopy(FIXTURES["rated_after_pending"])
        row["rating"]["days"][-1]["s_bp"] = 0
        self.assertFalse(Draft202012Validator(SCHEMA).is_valid(row))
        row["rating"]["days"][-1]["mode"] = "flex_rated"
        self.assertFalse(Draft202012Validator(SCHEMA).is_valid(row))
        row["rating"]["days"][-1]["s_bp"] = -1
        VALIDATE(row)

    def test_calendar_boundary(self):
        target = dt.datetime(2027, 1, 10, 19, tzinfo=dt.UTC)
        self.assertEqual(close_at(FIRST), target)
        with self.assertRaisesRegex(ValueError, "still open"):
            week_semantics(FIXTURES["rated"], target - dt.timedelta(microseconds=1))
        week_semantics(FIXTURES["rated"], target)

    def test_historical_timezone_by_date(self):
        self.assertEqual(close_at("2024-02-19"), dt.datetime(2024, 2, 25, 18, tzinfo=dt.UTC))
        self.assertEqual(close_at("2024-02-26"), dt.datetime(2024, 3, 3, 19, tzinfo=dt.UTC))

    def test_wrong_order_and_non_monday(self):
        row = copy.deepcopy(FIXTURES["rated"])
        row["rating"]["days"].reverse()
        with self.assertRaisesRegex(ValueError, "noncanonical"):
            week_semantics(row, dt.datetime(2027, 2, 1, tzinfo=dt.UTC))
        with self.assertRaisesRegex(ValueError, "not Monday"):
            close_at("2027-01-05")

    def test_openapi_references(self):
        spec = json.loads((ROOT / "openapi.json").read_text())
        def walk(node):
            if isinstance(node, dict):
                if "$ref" in node:
                    ref = node["$ref"]
                    if ref.startswith("#/"):
                        target = spec
                        for part in ref[2:].split("/"):
                            target = target[part]
                    else:
                        self.assertTrue((ROOT / ref).is_file())
                for value in node.values():
                    walk(value)
            elif isinstance(node, list):
                for item in node:
                    walk(item)
        walk(spec)
        for schema in spec["components"]["schemas"].values():
            Draft202012Validator.check_schema(schema)


class LedgerTests(unittest.TestCase):
    def setUp(self):
        self.db = sqlite3.connect(":memory:", isolation_level=None)
        self.addCleanup(self.db.close)
        self.db.executescript(SQL)
        self.db.execute("INSERT INTO devices VALUES ('a','writer-1','writer',0)")
        self.db.execute("INSERT INTO campaigns VALUES ('a','world-1','writer-1',1,'genesis','genesis',?)", (FIRST,))
        self.stage_checkpoint("cp")
        self.db.execute("INSERT INTO checkpoint_chunks VALUES ('a','cp',0,?,?)", (HASH, b'{}'))
        self.db.execute("UPDATE checkpoints SET verified=1 WHERE checkpoint_id='cp'")
        self.publish(FIXTURES["rated"])
        self.publish(FIXTURES["frozen"])
        self.publish(FIXTURES["pending"])

    def stage_checkpoint(self, key):
        self.db.execute("INSERT INTO checkpoints VALUES ('a',?,?,6,2,1,0)", (key,HASH))

    def publish(self, event):
        end = int(close_at(event["week_start"]).timestamp() * 1000)
        self.db.execute(
            "INSERT INTO weekly_revisions(account_id,week_start,revision,event_id,policy,status,closes_at_ms,event_hash,payload_json)"
            " VALUES ('a',?,?,?,?,?,?,?,?)",
            (event["week_start"],event["revision"],event["event_id"],event["policy"],event["status"],end,HASH,json.dumps(event)),
        )

    def commit(self, *, ident="c1", request="r1", operation="o1", week=FIRST, rev=1, epoch=1,
               parent="genesis", writer="writer-1", at=CLOSED, kind="week_close", checkpoint="cp"):
        self.db.execute(
            "INSERT INTO game_commits VALUES ('a',?,?,?,?,?,?,?,?,?,?,?,?)",
            (ident,parent,epoch,writer,request,HASH,operation,kind,week,rev,checkpoint,at),
        )

    def head(self):
        return self.db.execute("SELECT head,witnessed_head,next_week FROM campaigns").fetchone()

    def witness(self, value):
        self.db.execute("UPDATE campaigns SET witnessed_head=? WHERE head=?", (value,value))

    def test_atomic_week_and_witness_gate(self):
        self.commit()
        self.assertEqual(self.head(), ("c1","genesis",SECOND))
        self.assertEqual(self.db.execute("SELECT week_start,commit_id FROM settled_weeks").fetchall(),[(FIRST,"c1")])
        with self.assertRaisesRegex(sqlite3.IntegrityError,"writer_or_head_mismatch"):
            self.commit(ident="c2",request="r2",operation="o2",parent="c1",week=SECOND)
        self.witness("c1")
        self.commit(ident="c2",request="r2",operation="o2",parent="c1",week=SECOND)
        self.assertEqual(self.head(),("c2","c1","2027-01-18"))

    def test_stale_restore_and_duplicate_operation(self):
        self.commit()
        self.witness("c1")
        with self.assertRaisesRegex(sqlite3.IntegrityError,"writer_or_head_mismatch"):
            self.commit(ident="fork",request="fresh")
        with self.assertRaisesRegex(sqlite3.IntegrityError,"operation_id"):
            self.commit(ident="old-op",request="r2",kind="capture",rev=None,parent="c1")
        with self.assertRaisesRegex(sqlite3.IntegrityError,"week_not_ready"):
            self.commit(ident="old-week",request="r3",operation="o3",parent="c1")
        self.assertEqual(self.head(), ("c1","c1",SECOND))
        self.assertEqual(self.db.execute("SELECT count(*) FROM game_commits").fetchone()[0],1)

    def test_request_id_unique_and_old_outcome_addressable(self):
        self.commit()
        self.witness("c1")
        self.assertEqual(self.db.execute("SELECT commit_id,request_hash FROM game_commits WHERE request_id='r1'").fetchone(),("c1",HASH))
        with self.assertRaisesRegex(sqlite3.IntegrityError,"request_id"):
            self.commit(ident="c2",operation="o2",week=SECOND,parent="c1")

    def test_revision_race_before_and_after_close(self):
        correction=FIXTURES["correction_after_commit"]
        self.publish(correction)
        with self.assertRaisesRegex(sqlite3.IntegrityError,"week_not_ready"):
            self.commit()
        self.assertEqual(self.head(),("genesis","genesis",FIRST))
        self.db.execute("DELETE FROM weekly_revisions WHERE event_id=?", (correction["event_id"],))
        self.commit()
        self.publish(correction)
        self.assertEqual(self.db.execute("SELECT revision FROM settled_weeks").fetchall(),[(1,)])
        self.assertEqual(self.head(),("c1","genesis",SECOND))

    def test_pending_cannot_be_skipped_or_closed(self):
        self.commit()
        self.witness("c1")
        self.commit(ident="c2",request="r2",operation="o2",parent="c1",week=SECOND)
        self.witness("c2")
        later = copy.deepcopy(FIXTURES["rated"])
        later["event_id"] = "00000000-0000-4000-8000-000000000006"
        later["week_start"] = "2027-01-25"
        for day in later["rating"]["days"]:
            day["date"] = str(dt.date.fromisoformat(day["date"]) + dt.timedelta(days=21))
        self.publish(later)
        with self.assertRaisesRegex(sqlite3.IntegrityError,"week_not_ready"):
            self.commit(ident="c3",request="r3",operation="o3",parent="c2",week=later["week_start"])
        with self.assertRaisesRegex(sqlite3.IntegrityError,"week_not_ready"):
            self.commit(ident="c3",request="r3",operation="o3",parent="c2",week="2027-01-18")
        with self.assertRaisesRegex(sqlite3.IntegrityError,"operation_week_mismatch"):
            self.commit(ident="c3",request="r3",operation="o3",parent="c2",week=SECOND,rev=None,kind="capture")
        self.publish(FIXTURES["rated_after_pending"])
        self.commit(ident="c3",request="r3",operation="o3",parent="c2",week="2027-01-18",rev=2)

    def test_early_commit_and_incomplete_chunk(self):
        with self.assertRaisesRegex(sqlite3.IntegrityError,"week_not_ready"):
            self.commit(at=1)
        self.stage_checkpoint("partial")
        with self.assertRaisesRegex(sqlite3.IntegrityError,"checkpoint_parts_incomplete"):
            self.db.execute("UPDATE checkpoints SET verified=1 WHERE checkpoint_id='partial'")
        with self.assertRaisesRegex(sqlite3.IntegrityError,"checkpoint_unverified"):
            self.commit(checkpoint="partial")
        self.assertEqual(self.head(), ("genesis","genesis",FIRST))

    def test_source_publication_receipt_is_atomic(self):
        self.db.execute("INSERT INTO publication_receipts VALUES ('a','req',?,?)", (HASH,FIXTURES["rated"]["event_id"]))
        self.db.execute("BEGIN")
        self.publish(FIXTURES["correction_after_commit"])
        with self.assertRaisesRegex(sqlite3.IntegrityError, "request_id"):
            self.db.execute("INSERT INTO publication_receipts VALUES ('a','req',?,?)",
                            ("1" * 64,FIXTURES["correction_after_commit"]["event_id"]))
        self.db.execute("ROLLBACK")
        self.assertEqual(self.db.execute("SELECT count(*) FROM weekly_revisions").fetchone()[0],3)
        self.assertEqual(self.db.execute("SELECT request_hash FROM publication_receipts").fetchone()[0],HASH)

    def test_verified_parts_are_immutable(self):
        with self.assertRaisesRegex(sqlite3.IntegrityError,"checkpoint_immutable"):
            self.db.execute("UPDATE checkpoint_chunks SET bytes=?", (b'[]',))

    def test_revoked_writer_and_old_epoch(self):
        self.db.execute("UPDATE devices SET revoked=1")
        self.db.execute("INSERT INTO devices VALUES ('a','writer-2','writer',0)")
        self.db.execute("UPDATE campaigns SET writer_epoch=2, writer_id='writer-2'")
        with self.assertRaisesRegex(sqlite3.IntegrityError,"writer_or_head_mismatch"):
            self.commit()
        with self.assertRaisesRegex(sqlite3.IntegrityError,"writer_or_head_mismatch"):
            self.commit(writer="writer-2")
        self.commit(writer="writer-2",epoch=2)


if __name__ == "__main__":
    unittest.main(verbosity=2)
