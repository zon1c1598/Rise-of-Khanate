import assert from "node:assert/strict";
import {canonical, DAY, digest, HEX, monday, unb64, UUID} from "../src/http.mjs";
import {compactRulesVersion, initialPosition, recompute} from "../src/inline-rules.mjs";
import {verifyWeek} from "../src/weeks.mjs";

const signedId = /^[0-9a-f]{32}$/;
function unique(set, value) {
  assert.ok(!set.has(value),"Duplicate identifier or week in archive");
  set.add(value);
}

export async function verifyArchive(archive,{keyId,expectedHead}) {
  assert.match(keyId,signedId);
  assert.match(expectedHead,UUID);
  assert.equal(archive.format,1);
  assert.match(archive.account,UUID);
  const jwk=archive.public_key;
  const key={kty:"EC",crv:"P-256",x:jwk?.x,y:jwk?.y};
  assert.match(key.x ?? "",/^[A-Za-z0-9_-]{43}$/);
  assert.match(key.y ?? "",/^[A-Za-z0-9_-]{43}$/);
  assert.equal((await digest(canonical(key))).slice(0,32),keyId,"Pinned public key mismatch");
  const verifier=await crypto.subtle.importKey("jwk",key,{name:"ECDSA",namedCurve:"P-256"},false,["verify"]);
  assert.ok(Array.isArray(archive.records) && archive.records.length>0);
  const operations=new Set(), requests=new Set(), heads=new Set(), closedWeeks=new Set();
  const acceptedEvents=new Map();
  let previous=null, next;
  for (const [seq,entry] of archive.records.entries()) {
    const {signature,...proof}=JSON.parse(entry.receipt_json);
    assert.match(signature,/^[A-Za-z0-9_-]{86}$/);
    assert.equal(proof.key_id,keyId);
    assert.equal(proof.contract_version,2);
    assert.equal(proof.account_ref,archive.account);
    assert.equal(proof.sequence,seq);
    assert.equal(proof.parent_head,previous?.head ?? null);
    assert.match(proof.head,UUID);
    assert.match(proof.world_id,UUID);
    assert.match(proof.request_id,UUID);
    assert.match(proof.operation_id,UUID);
    if (previous) assert.equal(proof.world_id,previous.world_id);
    for (const [set,id] of [[heads,proof.head],[requests,proof.request_id],[operations,proof.operation_id]]) unique(set,id);
    assert.ok(await crypto.subtle.verify({name:"ECDSA",hash:"SHA-256"},verifier,unb64(signature),
      new TextEncoder().encode(canonical(proof))),"Invalid signed receipt");
    assert.equal(await digest(entry.record_json),proof.record_sha256,"Record digest mismatch");
    const record=JSON.parse(entry.record_json);
    assert.equal(record.version,2);
    assert.equal(record.rules,compactRulesVersion);
    assert.equal(record.account,archive.account);
    assert.equal(record.world_id,proof.world_id);
    assert.equal(record.sequence,seq);
    assert.equal(record.parent_head,proof.parent_head);
    assert.equal(record.request_id,proof.request_id);
    assert.equal(record.operation_id,proof.operation_id);
    if (seq===0) {
      assert.equal(record.kind,"genesis");
      next=initialPosition(monday(record.first_week)/DAY,proof.world_id);
    } else {
      assert.equal(record.intent.kind,record.kind);
      if (record.kind==="week_close") {
        verifyWeek(record.source);
        assert.equal(record.source.event_id,record.operation_id);
        const payload=canonical(record.source);
        assert.equal(await digest(payload),record.source_hash);
        unique(closedWeeks,record.source.week_start);
        acceptedEvents.set(record.source.event_id,payload);
      } else assert.equal(record.source,null);
      const result=recompute(next,record.intent,record.source,record.operation_id);
      next=result.state;
      assert.equal(canonical(record.action),canonical({kind:record.kind,id:record.operation_id,week:next.lastWeek,...result.action}));
    }
    assert.equal(await digest(canonical(next)),proof.state_sha256,"State replay mismatch");
    previous=proof;
  }
  assert.equal(previous.head,expectedHead,"Archived head differs from the operator's expected head");
  assert.equal(archive.head,expectedHead);
  const records=archive.records.map(({receipt_json,record_json})=>({record:JSON.parse(record_json),proof:JSON.parse(receipt_json),record_json,receipt_json}));
  const last=records.at(-1).record;
  assert.equal(last.legacy_cursor ?? null,last.legacy_target ?? null,"Migration must be completed before export");
  assert.ok(Array.isArray(archive.feed));
  const feedIds=new Set(), feedRequests=new Set(), revisions=new Map();
  let lastSeq=0;
  for (const row of archive.feed) {
    const event=JSON.parse(row.payload_json);
    verifyWeek(event);
    assert.equal(row.account_id,archive.account);
    assert.ok(Number.isSafeInteger(row.feed_seq) && row.feed_seq>lastSeq);
    lastSeq=row.feed_seq;
    assert.equal(row.event_id,event.event_id);
    assert.equal(row.week_start,event.week_start);
    assert.equal(row.revision,event.revision);
    assert.equal(row.policy,event.policy);
    assert.equal(row.status,event.status);
    assert.equal(row.closes_at_ms,verifyWeek(event));
    assert.equal(row.event_hash,await digest(row.payload_json));
    assert.match(row.event_hash,HEX);
    if (row.request_id) {
      assert.match(row.request_id,UUID);
      assert.equal(row.request_hash,row.event_hash);
      unique(feedRequests,row.request_id);
    } else assert.equal(row.request_hash,null);
    assert.equal(row.revision,(revisions.get(row.week_start) ?? 0)+1);
    revisions.set(row.week_start,row.revision);
    unique(feedIds,row.event_id);
    if (acceptedEvents.has(row.event_id)) {
      assert.equal(row.payload_json,acceptedEvents.get(row.event_id),"Signed week does not match the feed backup");
      acceptedEvents.delete(row.event_id);
    }
  }
  assert.equal(acceptedEvents.size,0,"The feed backup is missing signed weeks");
  return {records,state:next,head:previous};
}

function literal(value) {
  if (value === null) return "NULL";
  if (Number.isSafeInteger(value)) return String(value);
  assert.equal(typeof value,"string");
  assert.ok(!value.includes("\0"));
  return "'"+value.replaceAll("'","''")+"'";
}
const insert = (table,columns,values) => "INSERT INTO "+table+" ("+columns.join(",")+") VALUES ("+values.map(literal).join(",")+");";

export async function restoreStatements(archive, trust) {
  const {state,head,records}=await verifyArchive(archive,trust);
  const account=archive.account;
  const primary=[
    // A deliberately failing CHECK prevents importing over any existing account.
    "CREATE TABLE deployment_restore_primary_guard (empty_target INTEGER CHECK(empty_target=1));",
    "INSERT INTO deployment_restore_primary_guard SELECT NOT EXISTS(SELECT 1 FROM accounts) AND NOT EXISTS(SELECT 1 FROM weekly_revisions);",
    insert("accounts",["account_id","epoch","approved_world"],[account,0,head.world_id]),
    "UPDATE deployment_control SET paused=0,reason='ready' WHERE id=1;"
  ];
  const witness=[
    "CREATE TABLE deployment_restore_witness_guard (empty_target INTEGER CHECK(empty_target=1));",
    "INSERT INTO deployment_restore_witness_guard SELECT NOT EXISTS(SELECT 1 FROM compact_witness_records) AND NOT EXISTS(SELECT 1 FROM witness_objects);"
  ];
  const feedCols=["feed_seq","account_id","week_start","revision","event_id","policy","status","closes_at_ms","event_hash","payload_json"];
  for (const row of archive.feed) {
    primary.push(insert("weekly_revisions",feedCols,feedCols.map(key=>row[key])));
    if (row.request_id) primary.push(insert("publication_receipts",["account_id","request_id","request_hash","event_id"],
      [account,row.request_id,row.request_hash,row.event_id]));
  }
  primary.push("UPDATE deployment_control SET paused=1,reason='operator' WHERE id=1;");
  const columns=["account_id","seq","head","parent","request_id","operation_id","week","record_json","receipt_json"];
  for (const {record,proof,record_json,receipt_json} of records) {
    const data=[account,proof.sequence,proof.head,proof.parent_head,proof.request_id,proof.operation_id,
      record.source?.week_start ?? null,record_json,receipt_json];
    primary.push(insert("compact_records",columns,data));
    witness.push(insert("compact_witness_records",columns,data));
  }
  const legacy=records.at(-1).record;
  primary.push(insert("compact_heads",["account_id","world_id","seq","head","confirmed","state_json","legacy_cursor","legacy_target"],
    [account,head.world_id,head.sequence,head.head,head.head,canonical(state),legacy.legacy_cursor ?? null,legacy.legacy_target ?? null]));
  primary.push("DROP TABLE deployment_restore_primary_guard;");
  witness.push("DROP TABLE deployment_restore_witness_guard;");
  return {primary,witness,state,head};
}

export async function exportArchive({select,account,publicKey,trust}) {
  assert.match(account,UUID);
  // Confirm both databases stayed at this cut, with gameplay writes paused.
  const current=async()=>{
    const [p]=await select("SYNC_DB","SELECT h.head,h.confirmed,h.seq,c.paused FROM compact_heads h "+
      "CROSS JOIN deployment_control c WHERE h.account_id='"+account+"' AND c.id=1");
    const [w]=await select("WITNESS_DB","SELECT head,seq FROM compact_witness_heads WHERE account_id='"+account+"'");
    assert.ok(p?.paused===1 && p.head===p.confirmed && p.head===w?.head && p.seq===w?.seq,
      "Pause and confirm both journal heads before backup");
    assert.equal(p.head,trust.expectedHead,"Unexpected current head");
    return p;
  };
  const start=await current();
  const records=[],feed=[];
  for (;;) {
    const items=await select("WITNESS_DB","SELECT seq,record_json,receipt_json FROM compact_witness_records WHERE account_id='"+
      account+"' AND seq>="+records.length+" AND seq<="+start.seq+" ORDER BY seq LIMIT 128");
    for (const item of items) {
      assert.equal(item.seq,records.length);
      records.push({record_json:item.record_json,receipt_json:item.receipt_json});
    }
    if (items.length<128) break;
  }
  assert.equal(records.length,start.seq+1);
  for (;;) {
    const last=feed.at(-1)?.feed_seq ?? 0;
    assert.ok(Number.isSafeInteger(last));
    const items=await select("SYNC_DB","SELECT w.*,p.request_id,p.request_hash FROM weekly_revisions w "+
      "LEFT JOIN publication_receipts p USING(account_id,event_id) WHERE w.account_id='"+account+
      "' AND w.feed_seq>"+last+" ORDER BY w.feed_seq LIMIT 128");
    feed.push(...items);
    if (items.length<128) break;
  }
  await current();
  const archive={format:1,account,public_key:publicKey,head:start.head,records,feed};
  await verifyArchive(archive,trust);
  return archive;
}
