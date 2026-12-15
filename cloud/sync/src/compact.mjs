import {body, canonical, DAY, digest, fields, json, key, match, monday, one, Problem, query, requireThat, rows, uuid, UUID} from "./http.mjs";
import {compactRulesVersion,initialPosition,recompute} from "./inline-rules.mjs";
import {checkedPayload,databaseManifest} from "./checkpoints.mjs";
import {checkedReceipt,registryRecord,seal,witnessedReceipt,witnessHead} from "./witness.mjs";

const VERSION = 2;
const INTENTS = ["week_close","capture","construction","convoy"];
const iso = day => new Date(day * DAY).toISOString().slice(0,10);
const nextWeek = state => iso(state.firstDay+state.lastWeek*7);
const primary = (env,account) => one(env.SYNC_DB,"SELECT * FROM compact_heads WHERE account_id=?",account);
const byRequest = (env,account,id) => one(env.SYNC_DB,
  "SELECT * FROM compact_records WHERE account_id=? AND request_id=?",account,id);
const witnessRow = (env,account,seq) => one(env.WITNESS_DB,
  "SELECT * FROM compact_witness_records WHERE account_id=? AND seq=?",account,seq);

async function checkedEntry(env, account, row) {
  requireThat(row,503,"compact_archive_missing");
  const receipt = await checkedReceipt(env,JSON.parse(row.receipt_json),account);
  const record = JSON.parse(row.record_json);
  requireThat(receipt.contract_version === VERSION && receipt.sequence === row.seq && receipt.head === row.head &&
    receipt.parent_head === row.parent && record.version === VERSION && record.rules === compactRulesVersion && record.account === account &&
    record.request_id === receipt.request_id && record.operation_id === receipt.operation_id &&
    row.request_id === record.request_id && row.operation_id === record.operation_id &&
    row.week === (record.source?.week_start ?? null) &&
    record.world_id === receipt.world_id && record.sequence === row.seq && record.parent_head === row.parent &&
    await digest(row.record_json) === receipt.record_sha256,503,"compact_archive_corrupt");
  return {receipt,record,record_json:row.record_json};
}

async function latest(env,account) {
  const row = await one(env.WITNESS_DB,
    "SELECT r.* FROM compact_witness_heads h JOIN compact_witness_records r USING(account_id,seq) WHERE h.account_id=? AND h.head=r.head",account);
  if (row) return checkedEntry(env,account,row);
  requireThat(!await one(env.WITNESS_DB,"SELECT 1 FROM compact_witness_records WHERE account_id=? LIMIT 1",account) &&
    !await one(env.WITNESS_DB,"SELECT 1 FROM compact_witness_heads WHERE account_id=?",account),503,"compact_archive_missing");
  return null;
}

async function status(env,account) {
  const [local,sealed] = await Promise.all([primary(env,account),latest(env,account)]);
  if (!local && !sealed) return {local,sealed,status:"empty"};
  if (local && sealed && sealed.receipt.head === local.head && sealed.receipt.world_id === local.world_id) {
    const state = JSON.parse(local.state_json);
    requireThat(await digest(local.state_json) === sealed.receipt.state_sha256 &&
      local.seq === sealed.receipt.sequence &&
      local.legacy_cursor === (sealed.record.legacy_cursor ?? null) &&
      local.legacy_target === (sealed.record.legacy_target ?? null),503,"compact_state_corrupt");
    if (local.confirmed !== local.head) await confirm(env,account,local.head);
    return {local,sealed,state,status:local.legacy_cursor === local.legacy_target ? "ready" : "migrating"};
  }
  const pending = local && local.confirmed !== local.head && local.seq === (sealed?.receipt.sequence ?? -1)+1 &&
    (local.confirmed ?? null) === (sealed?.receipt.head ?? null);
  return {local,sealed,status:pending ? "pending_witness" : "recovery_hold"};
}

function view(result) {
  const receipt = result.sealed?.receipt ?? null;
  return {version:VERSION,status:result.status,world_id:receipt?.world_id ?? result.local?.world_id ?? null,
    next_week:result.state ? nextWeek(result.state) : null,receipt,state:result.state ?? null,
    state_json:result.state ? result.local.state_json : null,
    legacy_cursor:result.local?.legacy_cursor ?? null};
}

function confirm(env,account,head) {
  return query(env.SYNC_DB,"UPDATE compact_heads SET confirmed=? WHERE account_id=? AND head=?",head,account,head).run();
}

function advance(parent,record) {
  if (record.kind === "genesis") return {state:initialPosition(monday(record.first_week)/DAY,record.world_id),action:null};
  return recompute(parent,record.intent,record.source,record.operation_id);
}

async function createEntry(env, record, stateJson) {
  const recordJson = canonical(record);
  requireThat(recordJson.length <= 12288 && stateJson.length <= 65536,503,"compact_budget");
  const receipt = await seal(env,{
    contract_version:VERSION,account_ref:record.account,world_id:record.world_id,head:uuid(),parent_head:record.parent_head,
    sequence:record.sequence,request_id:record.request_id,operation_id:record.operation_id,
    record_sha256:await digest(recordJson),state_sha256:await digest(stateJson)
  });
  return {recordJson,receiptJson:canonical(receipt),receipt,record};
}

async function applyPrimary(env,auth,entry,stateJson,checkSource,restoring = false) {
  const {record,recordJson,receipt,receiptJson} = entry, db = env.SYNC_DB;
  const week = record.source?.week_start ?? null;
  await db.batch([
    query(db,"INSERT INTO compact_writes VALUES (?,?,?,?,?,?,?,?)",auth.account_id,auth.device_id,auth.epoch,
      record.parent_head,checkSource ? record.source_hash : null,week,record.legacy_target ?? null,restoring ? 1 : 0),
    query(db,"INSERT INTO compact_records VALUES (?,?,?,?,?,?,?,?,?)",record.account,record.sequence,receipt.head,record.parent_head,
      record.request_id,record.operation_id,week,recordJson,receiptJson),
    query(db,"INSERT INTO compact_heads VALUES (?,?,?,?,?,?,?,?) ON CONFLICT(account_id) DO UPDATE SET " +
      "seq=excluded.seq,head=excluded.head,state_json=excluded.state_json,legacy_cursor=excluded.legacy_cursor,legacy_target=excluded.legacy_target",
      record.account,record.world_id,record.sequence,receipt.head,record.parent_head,stateJson,record.legacy_cursor ?? null,record.legacy_target ?? null),
    query(db,"DELETE FROM compact_writes WHERE account_id=?",record.account)
  ]);
}

async function publish(env,account,row,fresh = null) {
  const {receipt,record} = fresh ?? await checkedEntry(env,account,row);
  let archived = fresh ? null : await witnessRow(env,account,receipt.sequence);
  if (!archived) {
    const p = await primary(env,account);
    if (p?.head !== receipt.head || (p.confirmed ?? null) !== receipt.parent_head) {
      // An identical retry may have confirmed the record while this request was waiting.
      archived = await witnessRow(env,account,receipt.sequence);
      requireThat(archived,503,"compact_pending_corrupt");
    } else {
      requireThat(await digest(p.state_json) === receipt.state_sha256,503,"compact_pending_corrupt");
      try {
        await query(env.WITNESS_DB,"INSERT INTO compact_witness_records VALUES (?,?,?,?,?,?,?,?,?)",account,row.seq,row.head,row.parent,
          record.request_id,record.operation_id,record.source?.week_start ?? null,row.record_json,row.receipt_json).run();
      } catch (error) {
        archived = await witnessRow(env,account,receipt.sequence);
        if (!archived) {
          if (String(error).includes("compact_witness_budget")) requireThat(false,503,"compact_witness_budget");
          throw error;
        }
      }
    }
  }
  const proof = await checkedEntry(env,account,archived ?? await witnessRow(env,account,receipt.sequence));
  requireThat(proof.receipt.head === receipt.head,409,"compact_head_conflict");
  await confirm(env,account,receipt.head);
  return json({version:VERSION,status:"witnessed",...proof});
}

async function execute(env,auth,record,state,checkSource = false) {
  const stateJson = canonical(state);
  const entry = await createEntry(env,record,stateJson);
  try {
    await applyPrimary(env,auth,entry,stateJson,checkSource);
  } catch (error) {
    const retry = await byRequest(env,auth.account_id,record.request_id);
    if (!retry) {
      if (/compact_head|compact_legacy_head|compact_source|compact_writer|UNIQUE constraint failed/.test(String(error))) {
        requireThat(false,409,"compact_conflict");
      }
      throw error;
    }
    requireThat(JSON.parse(retry.record_json).request_hash === record.request_hash,409,"request_body_mismatch");
    return publish(env,auth.account_id,retry);
  }
  return publish(env,auth.account_id,{seq:record.sequence,head:entry.receipt.head,parent:record.parent_head,
    record_json:entry.recordJson,receipt_json:entry.receiptJson},entry);
}

function checkedIntent(intent) {
  requireThat(INTENTS.includes(intent?.kind),422,"invalid_intent");
  if (intent.kind === "capture") {
    fields(intent,["kind","quantity","use_logistics"]);
    requireThat(Number.isInteger(intent.quantity) && intent.quantity >= 1 && intent.quantity <= 5 &&
      typeof intent.use_logistics === "boolean",422,"invalid_intent");
  } else if (intent.kind === "construction") {
    fields(intent,["kind","city_id","building","target_level"]);
    requireThat(/^kz_pvl_[a-z0-9_]{1,30}$/.test(intent.city_id) && /^[a-z]{1,16}$/.test(intent.building) &&
      Number.isInteger(intent.target_level) && intent.target_level >= 1 && intent.target_level <= 5,422,"invalid_intent");
  } else fields(intent,["kind"]);
}

function calculate(parent,record) {
  try { return advance(parent,record); }
  catch (error) { throw new Problem(422,"compact_rules_rejected",error.message); }
}

async function newCampaign(request,env,auth) {
  const id = key(request), input = await body(request,4096);
  fields(input,["world_id","first_week","writer_epoch"]);
  match(input.world_id,UUID);
  monday(input.first_week);
  requireThat(input.writer_epoch === auth.epoch,409,"writer_epoch_mismatch");
  const account = auth.account_id, hash = await digest(canonical(input));
  const retry = await byRequest(env,account,id);
  if (retry) {
    requireThat(JSON.parse(retry.record_json).request_hash === hash,409,"request_body_mismatch");
    return publish(env,account,retry);
  }
  const [current,legacy,oldWitness,owner] = await Promise.all([status(env,account),
    one(env.SYNC_DB,"SELECT world_id FROM campaigns WHERE account_id=?",account),witnessHead(env,account),
    one(env.SYNC_DB,"SELECT approved_world FROM accounts WHERE account_id=?",account)]);
  requireThat(current.status === "empty" && !legacy && !oldWitness,409,"compact_enrollment_exists");
  requireThat(owner && (!owner.approved_world || owner.approved_world === input.world_id),409,"world_not_authorized");
  const record = {version:VERSION,rules:compactRulesVersion,account,kind:"genesis",world_id:input.world_id,first_week:input.first_week,
    parent_head:null,sequence:0,request_id:id,operation_id:id,request_hash:hash,created_at:new Date().toISOString().slice(0,19)+"Z"};
  return execute(env,auth,record,calculate(null,record).state);
}

async function operate(request,env,auth) {
  const id = key(request), input = await body(request,4096);
  fields(input,["world_id","expected_head","writer_epoch","operation_id","intent"],["source_revision"]);
  for (const field of ["world_id","expected_head","operation_id"]) match(input[field],UUID);
  requireThat(input.writer_epoch === auth.epoch,409,"writer_epoch_mismatch");
  checkedIntent(input.intent);
  requireThat(input.operation_id !== input.world_id,422,"invalid_operation_id");
  const close = input.intent.kind === "week_close";
  requireThat(close ? Number.isSafeInteger(input.source_revision) && input.source_revision > 0 :
    !Object.hasOwn(input,"source_revision"),422,"invalid_source_revision");
  const account = auth.account_id, hash = await digest(canonical(input));
  const retry = await byRequest(env,account,id);
  if (retry) {
    requireThat(JSON.parse(retry.record_json).request_hash === hash,409,"request_body_mismatch");
    return publish(env,account,retry);
  }
  const current = await status(env,account);
  requireThat(current.status === "ready",409,current.status);
  const head = current.sealed.receipt;
  requireThat(input.world_id === head.world_id && input.expected_head === head.head,409,"stale_head");
  let source = null, sourceHash = null;
  if (close) {
    const row = await one(env.SYNC_DB,"SELECT * FROM weekly_revisions WHERE account_id=? AND week_start=? ORDER BY revision DESC LIMIT 1",
      account,nextWeek(current.state));
    requireThat(row && row.status !== "pending" && row.revision === input.source_revision && row.event_id === input.operation_id &&
      row.closes_at_ms <= Date.now(),409,"week_not_ready");
    requireThat(await digest(row.payload_json) === row.event_hash,503,"weekly_source_corrupt");
    source = JSON.parse(row.payload_json);
    sourceHash = row.event_hash;
  }
  const duplicate = await one(env.WITNESS_DB,"SELECT 1 FROM compact_witness_records WHERE account_id=? AND operation_id=?",account,input.operation_id);
  requireThat(!duplicate,409,"duplicate_operation");
  const record = {version:VERSION,rules:compactRulesVersion,account,kind:input.intent.kind,world_id:head.world_id,sequence:head.sequence+1,parent_head:head.head,
    request_id:id,request_hash:hash,operation_id:input.operation_id,intent:input.intent,source,source_hash:sourceHash,
    legacy_cursor:current.local.legacy_cursor,legacy_target:current.local.legacy_target};
  const result = calculate(current.state,record);
  record.action = {kind:record.kind,id:record.operation_id,week:result.state.lastWeek,...result.action};
  return execute(env,auth,record,result.state,close);
}

// Legacy conversion anchors to the already witnessed ledger. Restoring a v6 file
// supplied by the writer cannot create authenticated progress on its own.
async function migrate(request,env,auth) {
  const id = key(request), input = await body(request,4096);
  fields(input,["world_id","writer_epoch","legacy_head"],["genesis_id","intent"]);
  match(input.world_id,UUID);
  match(input.legacy_head,UUID);
  requireThat(input.writer_epoch === auth.epoch && Object.hasOwn(input,"genesis_id") !== Object.hasOwn(input,"intent"),
    409,"invalid_migration_step");
  const account = auth.account_id, hash = await digest(canonical(input));
  const retry = await byRequest(env,account,id);
  if (retry) {
    requireThat(JSON.parse(retry.record_json).request_hash === hash,409,"request_body_mismatch");
    return publish(env,account,retry);
  }
  const current = await status(env,account);
  const legacy = await one(env.SYNC_DB,"SELECT * FROM campaigns WHERE account_id=?",account);
  const anchored = (await witnessHead(env,account))?.receipt;
  requireThat(legacy?.world_id === input.world_id && legacy.head === input.legacy_head &&
    legacy.witnessed_head === input.legacy_head && anchored?.commit_id === input.legacy_head &&
    anchored.world_id === input.world_id,409,"legacy_head_unconfirmed");
  if (Object.hasOwn(input,"genesis_id")) {
    match(input.genesis_id,UUID);
    requireThat(current.status === "empty",409,"compact_enrollment_exists");
    const [genesis,point] = await Promise.all([witnessedReceipt(env,account,input.genesis_id),
      one(env.SYNC_DB,"SELECT * FROM genesis_points WHERE account_id=?",account)]);
    requireThat(genesis?.parent_head === null && genesis.world_id === input.world_id &&
      point?.checkpoint_id === genesis.checkpoint_id && point.first_week === genesis.week_start,409,"legacy_genesis_unconfirmed");
    const manifest = await databaseManifest(env.SYNC_DB,account,genesis.checkpoint_id);
    requireThat(manifest?.verified === 1 && manifest.sha256 === genesis.checkpoint_sha256 && JSON.parse(manifest.manifest_json).octets <= 65536,
      503,"legacy_genesis_unavailable");
    const {payload} = await checkedPayload(env,manifest);
    const state = initialPosition(monday(genesis.week_start)/DAY,input.world_id);
    requireThat(payload.world_id === input.world_id && payload.weekly.monday === genesis.week_start &&
      payload.weekly.actions.length === 0 && canonical(payload.campaign.resources) === canonical(state.resources),
      409,"legacy_genesis_mismatch");
    const record = {version:VERSION,rules:compactRulesVersion,account,kind:"genesis",world_id:input.world_id,first_week:genesis.week_start,
      parent_head:null,sequence:0,request_id:id,operation_id:genesis.commit_id,request_hash:hash,
      created_at:payload.created_at,legacy_cursor:genesis.commit_id,legacy_target:input.legacy_head};
    return execute(env,auth,record,state);
  }
  checkedIntent(input.intent);
  requireThat(current.status === "migrating" && current.local.legacy_target === input.legacy_head &&
    current.local.world_id === input.world_id,409,"migration_not_open");
  const row = await one(env.SYNC_DB,"SELECT * FROM game_commits WHERE account_id=? AND parent_head=?",account,current.local.legacy_cursor);
  requireThat(row?.kind === input.intent.kind,409,"legacy_operation_missing");
  const [old,registered] = await Promise.all([witnessedReceipt(env,account,row.commit_id),registryRecord(env,account,row.commit_id)]);
  requireThat(old?.parent_head === current.local.legacy_cursor && old.world_id === input.world_id &&
    registered?.row && canonical(registered.row) === canonical(row) && registered.checkpoint_sha256 === old.checkpoint_sha256,
    503,"legacy_operation_unconfirmed");
  const original = {world_id:input.world_id,expected_head:row.parent_head,writer_epoch:row.expected_epoch,
    operation_id:row.operation_id,kind:row.kind,week_start:row.assigned_week,checkpoint_id:row.checkpoint_id,
    checkpoint_sha256:old.checkpoint_sha256,intent:input.intent};
  if (row.kind === "week_close") original.revision = row.source_revision;
  requireThat(await digest(canonical(original)) === row.request_hash,422,"legacy_intent_mismatch");
  const revision = registered.revisions.find(x => x.revision === row.source_revision);
  if (row.kind === "week_close") requireThat(revision?.event_id === row.operation_id &&
    await digest(revision.payload_json) === revision.event_hash,503,"legacy_week_unconfirmed");
  const record = {version:VERSION,rules:compactRulesVersion,account,kind:row.kind,world_id:input.world_id,sequence:current.local.seq+1,parent_head:current.local.head,
    request_id:id,request_hash:hash,operation_id:row.operation_id,intent:input.intent,
    source:revision ? JSON.parse(revision.payload_json) : null,source_hash:revision?.event_hash ?? null,
    legacy_cursor:row.commit_id,legacy_target:input.legacy_head};
  const result = calculate(current.state,record);
  record.action = {kind:record.kind,id:record.operation_id,week:result.state.lastWeek,...result.action};
  return execute(env,auth,record,result.state);
}

async function upcoming(env,auth) {
  const current = await status(env,auth.account_id);
  requireThat(current.status === "ready",409,current.status);
  const row = await one(env.SYNC_DB,"SELECT feed_seq,event_hash,payload_json FROM weekly_revisions "+
    "WHERE account_id=? AND week_start=? ORDER BY revision DESC LIMIT 1",auth.account_id,nextWeek(current.state));
  if (!row) return json({item:null});
  requireThat(await digest(row.payload_json) === row.event_hash,503,"weekly_source_corrupt");
  return json({item:{feed_seq:row.feed_seq,event_hash:row.event_hash,result:JSON.parse(row.payload_json)}});
}

async function history(request,env,auth) {
  const {searchParams} = new URL(request.url);
  const after = Number(searchParams.get("after") ?? -1), limit = Number(searchParams.get("limit") ?? 8);
  requireThat(Number.isSafeInteger(after) && after >= -1 && Number.isInteger(limit) && limit >= 1 && limit <= 8,422,"invalid_page");
  const account = auth.account_id;
  const found = await rows(env.WITNESS_DB,"SELECT r.* FROM compact_witness_records r JOIN compact_witness_heads h USING(account_id) " +
    "WHERE r.account_id=? AND r.seq>? AND r.seq<=h.seq ORDER BY r.seq LIMIT ?",account,after,limit);
  const items = [];
  for (const row of found) {
    const item = await checkedEntry(env,account,row);
    requireThat(item.record.sequence === after+1+items.length &&
      (!items.length || item.receipt.parent_head === items.at(-1).receipt.head),503,"compact_archive_gap");
    items.push(item);
  }
  return json({version:VERSION,items});
}

async function recover(env,auth) {
  const account = auth.account_id;
  const current = await status(env,account);
  if (current.status === "pending_witness") {
    const pending = await one(env.SYNC_DB,"SELECT * FROM compact_records WHERE account_id=? AND seq=?",account,current.local.seq);
    return publish(env,account,pending);
  }
  if (current.status !== "recovery_hold") return json(view(current));
  const p = current.local, w = current.sealed;
  requireThat(w && (p?.seq ?? -1) < w.receipt.sequence,409,"recovery_hold");
  let state = null;
  if (p) {
    const trusted = await checkedEntry(env,account,await witnessRow(env,account,p.seq));
    requireThat(trusted.receipt.head === p.head && trusted.receipt.world_id === p.world_id &&
      await digest(p.state_json) === trusted.receipt.state_sha256,409,"recovery_hold");
    state = JSON.parse(p.state_json);
    if (p.confirmed !== p.head) await confirm(env,account,p.head);
  }
  const row = await witnessRow(env,account,(p?.seq ?? -1)+1);
  const {record,receipt} = await checkedEntry(env,account,row);
  requireThat(record.parent_head === (p?.head ?? null) && record.world_id === w.receipt.world_id,409,"recovery_hold");
  const result = calculate(state,record);
  const stateJson = canonical(result.state);
  requireThat(await digest(stateJson) === receipt.state_sha256,503,"compact_replay_mismatch");
  await applyPrimary(env,auth,{record,receipt,recordJson:row.record_json,receiptJson:row.receipt_json},stateJson,false,true);
  await confirm(env,account,receipt.head);
  return json({version:VERSION,status:receipt.head === w.receipt.head ? "ready" : "recovery_hold",receipt});
}

export async function compactRoute(request,env,auth,path) {
  requireThat(env.WITNESS_DB && !env.WITNESS,503,"compact_requires_two_d1");
  switch (request.method+" "+path) {
    case "GET /v2/game/head": return json({...view(await status(env,auth.account_id)),writer_epoch:auth.epoch});
    case "GET /v2/game/history": return history(request,env,auth);
    case "GET /v2/game/next-week": return upcoming(env,auth);
    case "POST /v2/game/enrollment": return newCampaign(request,env,auth);
    case "POST /v2/game/operations": return operate(request,env,auth);
    case "POST /v2/game/migration": return migrate(request,env,auth);
    case "POST /v2/game/recover": return recover(env,auth);
    default: return json({code:"not_found"},404);
  }
}
