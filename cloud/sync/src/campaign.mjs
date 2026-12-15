import { body, canonical, DAY, digest, fields, HEX, json, key, match, monday, one, query, requireThat, rows, uuid, UUID } from "./http.mjs";
import { checkedPayload, compactPredecessor, databaseManifest } from "./checkpoints.mjs";
import { attest, backedPart, preserveRegistry, witnessHead, witnessedReceipt } from "./witness.mjs";

import { verifyRules } from "./verification.mjs";

const KINDS = ["week_close","capture","construction","convoy"];
const readCampaign = (db,account) => one(db,"SELECT * FROM campaigns WHERE account_id=?",account);
const nextMonday = mondayDate => new Date(monday(mondayDate) + 7*DAY).toISOString().slice(0,10);

function validWriter(campaign, auth) {
  requireThat(campaign?.writer_id === auth.device_id && campaign.writer_epoch === auth.epoch,409,"writer_epoch_mismatch");
}

async function readyCommit(env, auth, input, row, checkpoint) {
  const descriptor = {
    account_ref:auth.account_id,world_id:input.world_id,commit_id:row.commit_id,parent_head:row.parent_head,
    request_id:row.request_id,operation_id:row.operation_id,week_start:row.assigned_week,writer_epoch:row.expected_epoch,
    checkpoint_id:row.checkpoint_id,checkpoint_sha256:checkpoint.manifest.sha256,manifest_sha256:await digest(canonical(checkpoint.manifest)),
    next_week:nextMonday(row.assigned_week),
    contract_version:1,issued_at:new Date(row.committed_at_ms).toISOString()
  };
  const revisions = row.kind === "week_close" ? await rows(env.SYNC_DB,
    "SELECT * FROM weekly_revisions WHERE account_id=? AND week_start=? AND revision<=? ORDER BY revision",
    row.account_id,row.assigned_week,row.source_revision) : [];
  await preserveRegistry(env,descriptor,row,revisions);
  const receipt = await attest(env,auth.account_id,descriptor,checkpoint);
  await query(env.SYNC_DB, "UPDATE campaigns SET witnessed_head=? WHERE account_id=? AND head=? AND witnessed_head IN (?,?)",
    row.commit_id,auth.account_id,row.commit_id,row.parent_head,row.commit_id).run();
  return receipt;
}

export async function startEnrollment(request, env, auth) {
  key(request);
  const input = await body(request);
  fields(input,["world_id","first_week"]);
  match(input.world_id,UUID);
  monday(input.first_week);
  const db = env.SYNC_DB, account = auth.account_id;
  let current = await readCampaign(db,account);
  if (!current) {
    requireThat(!await witnessHead(env,account),409,"recovery_hold");
    const inserted = await query(db,
      "INSERT OR IGNORE INTO campaigns SELECT account_id,?, ?,epoch,?,'',? FROM accounts " +
      "WHERE account_id=? AND epoch=? AND (approved_world IS NULL OR approved_world=?)",
      input.world_id,auth.device_id,uuid(),input.first_week,account,auth.epoch,input.world_id).run();
    current = await readCampaign(db,account);
    requireThat(inserted.meta.changes || current,409,"enrollment_not_authorized");
  }
  validWriter(current,auth);
  requireThat(!current.witnessed_head && current.world_id === input.world_id && current.next_week === input.first_week,
    409,"world_already_enrolled");
  return json({genesis_id:current.head});
}

export async function finishEnrollment(request, env, auth) {
  const requestId = key(request);
  const input = await body(request);
  fields(input,["genesis_id","checkpoint_id"]);
  match(input.genesis_id,UUID);
  match(input.checkpoint_id,UUID);
  const db = env.SYNC_DB, account = auth.account_id;
  const campaign = await readCampaign(db,account);
  validWriter(campaign,auth);
  requireThat(campaign.head === input.genesis_id,409,"genesis_mismatch");
  const manifest = await databaseManifest(db,account,input.checkpoint_id);
  requireThat(manifest?.verified === 1 && manifest.world_id === campaign.world_id,409,"checkpoint_unverified");
  const checkpoint = await checkedPayload(env,manifest);
  requireThat(checkpoint.payload.weekly.monday === campaign.next_week && checkpoint.payload.weekly.snapshot.last_week === 0 &&
    checkpoint.payload.weekly.actions.length === 0 && checkpoint.payload.weekly.archive.length === 0,422,"invalid_genesis");
  await verifyRules(env,{mode:"genesis",candidate:checkpoint.payload,proposal:{week_start:campaign.next_week}});
  const witness = await witnessHead(env,account);
  requireThat(!witness || witness.receipt.commit_id === input.genesis_id,409,"recovery_hold");
  await query(db,"INSERT OR IGNORE INTO genesis_points VALUES (?,?,?,?,?,?)",account,input.checkpoint_id,campaign.next_week,requestId,Date.now(),auth.epoch).run();
  const chosen = await one(db,"SELECT * FROM genesis_points WHERE account_id=?",account);
  requireThat(chosen.checkpoint_id === input.checkpoint_id,409,"genesis_checkpoint_conflict");
  const persisted = witness?.receipt;
  if (persisted) requireThat(persisted.checkpoint_id === input.checkpoint_id,409,"genesis_checkpoint_conflict");
  const receipt = persisted ?? await attest(env,account,{
    account_ref:account,world_id:campaign.world_id,commit_id:input.genesis_id,parent_head:null,request_id:chosen.request_id,
    operation_id:input.genesis_id,week_start:campaign.next_week,next_week:campaign.next_week,writer_epoch:chosen.writer_epoch,
    checkpoint_id:input.checkpoint_id,checkpoint_sha256:checkpoint.manifest.sha256,
    manifest_sha256:await digest(canonical(checkpoint.manifest)),contract_version:1,issued_at:new Date(chosen.committed_at_ms).toISOString()
  },checkpoint);
  await query(db,"UPDATE campaigns SET witnessed_head=? WHERE account_id=? AND head=? AND witnessed_head IN ('',?)",
    receipt.commit_id,account,receipt.commit_id,receipt.commit_id).run();
  return readHead(env,auth);
}

export async function readHead(env, auth) {
  const account = auth.account_id;
  const [campaign, independent] = await Promise.all([readCampaign(env.SYNC_DB,account),witnessHead(env,account)]);
  const receipt = independent?.receipt;
  requireThat(campaign || receipt,404,"no_enrollment");
  const aligned = campaign && receipt && campaign.world_id === receipt.world_id && campaign.head === receipt.commit_id && campaign.witnessed_head === receipt.commit_id;
  const waiting = campaign && campaign.head !== campaign.witnessed_head &&
    (receipt?.commit_id ?? "") === campaign.witnessed_head;
  const status = aligned ? "ready" : waiting ? "pending_witness" : "recovery_hold";
  return json({world_id:receipt?.world_id ?? campaign.world_id,writer_epoch:auth.epoch,
    witnessed_head:receipt?.commit_id ?? null,next_week:receipt?.next_week ?? campaign.next_week,
    checkpoint_id:receipt?.checkpoint_id ?? null,status,receipt:receipt ?? null});
}

// Gameplay always has a backed checkpoint. A manual save confirms the current
// checkpoint without inventing a gameplay action or advancing the campaign.
export async function confirmCheckpoint(request, env, auth) {
  key(request);
  const input = await body(request);
  fields(input,["world_id","expected_head","writer_epoch","checkpoint_id"]);
  for (const name of ["world_id","expected_head","checkpoint_id"]) match(input[name],UUID);
  const campaign = await readCampaign(env.SYNC_DB,auth.account_id);
  validWriter(campaign,auth);
  const witness = await witnessHead(env,auth.account_id);
  const receipt = witness?.receipt;
  requireThat(receipt?.commit_id === input.expected_head && campaign.head === input.expected_head &&
    campaign.witnessed_head === campaign.head && campaign.world_id === input.world_id &&
    campaign.writer_epoch === input.writer_epoch && receipt.checkpoint_id === input.checkpoint_id,
    409,"stale_checkpoint");
  // Also check that the backed manifest is still available and bound to the receipt.
  await backedPart(env,auth.account_id,input.checkpoint_id,null);
  return json({status:"witnessed",receipt});
}

function proposal(input) {
  fields(input,["world_id","expected_head","writer_epoch","operation_id","kind","week_start","checkpoint_id","checkpoint_sha256","intent"],
    ["revision"]);
  for (const name of ["world_id","expected_head","operation_id","checkpoint_id"]) match(input[name],UUID);
  match(input.checkpoint_sha256,HEX);
  monday(input.week_start);
  requireThat(KINDS.includes(input.kind) && Number.isInteger(input.writer_epoch) && input.writer_epoch > 0,422,"invalid_operation");
  const intent = input.intent;
  const extra = {
    week_close:[], capture:["quantity","use_logistics"], construction:["city_id","building","target_level"], convoy:[]
  }[input.kind];
  fields(intent,["kind",...extra]);
  requireThat(input.kind === intent.kind,422,"intent_mismatch");
  if (input.kind === "week_close") requireThat(Number.isInteger(input.revision) && input.revision > 0,422,"missing_revision");
  else requireThat(input.revision === undefined,422,"unexpected_revision");
  if (input.kind === "capture") requireThat(Number.isInteger(intent.quantity) && intent.quantity >= 1 &&
    intent.quantity <= 5 && typeof intent.use_logistics === "boolean",422,"capture_intent");
  if (input.kind === "construction") requireThat(typeof intent.city_id === "string" && intent.city_id.length <= 80 &&
    typeof intent.building === "string" && intent.building.length <= 80 && Number.isInteger(intent.target_level) &&
    intent.target_level >= 1 && intent.target_level <= 5,422,"construction_intent");
}

// Cheap binding checks precede the independent evaluator.
function checkSyntheticBinding(input, checkpoint) {
  const payload = checkpoint.payload;
  const action = payload.weekly.actions.at(-1);
  const ordinal = (monday(input.week_start) - monday(payload.weekly.monday))/(7*DAY) + 1;
  requireThat(payload.weekly.snapshot.last_week === ordinal && action?.id === input.operation_id &&
    Object.hasOwn(payload.campaign.operation_ids,input.operation_id) && action.kind === input.kind && action.week === ordinal,
    422,"operation_not_bound_to_checkpoint");
  if (input.kind === "week_close") requireThat(action.synthetic === true && action.monday === input.week_start,422,"synthetic_week_only");
  if (input.kind === "capture") requireThat(action.quantity === input.intent.quantity &&
    action.use_logistics === input.intent.use_logistics,422,"checkpoint_intent_mismatch");
  if (input.kind === "construction") requireThat(action.city === input.intent.city_id && action.building === input.intent.building &&
    action.target_level === input.intent.target_level,422,"checkpoint_intent_mismatch");
  return action;
}

async function compactAfterCommit(env, receipt) {
  try {
    await compactPredecessor(env,receipt);
  } catch (error) {
    // The commit is already durable. A failed cache cleanup must preserve the older copy.
    console.warn("checkpoint_cache_retained",error.code ?? "storage_error");
  }
}

const byRequest = (db,account,id) => one(db,"SELECT * FROM game_commits WHERE account_id=? AND request_id=?",account,id);

async function commitStatus(env, auth, row) {
  const current = await readCampaign(env.SYNC_DB,auth.account_id);
  validWriter(current,auth);
  const ext = await witnessHead(env,auth.account_id);
  const extId = ext?.receipt.commit_id;
  requireThat(extId === current.witnessed_head || extId === current.head,409,"recovery_hold");
  if (extId === row.commit_id) {
    await query(env.SYNC_DB,"UPDATE campaigns SET witnessed_head=? WHERE account_id=? AND head=? AND witnessed_head IN (?,?)",
      row.commit_id,auth.account_id,row.commit_id,row.parent_head,row.commit_id).run();
    await compactAfterCommit(env,ext.receipt);
    return json({status:"witnessed",receipt:ext.receipt});
  }
  if (current.head !== row.commit_id) {
    // A later accepted head implies the predecessor chain passed the witness.
    const previous = await witnessedReceipt(env,auth.account_id,row.commit_id);
    requireThat(previous,409,"commit_not_witnessed");
    return json({status:"witnessed",receipt:previous});
  }
  const manifest = await databaseManifest(env.SYNC_DB,auth.account_id,row.checkpoint_id);
  try {
    const checkpoint = await checkedPayload(env,manifest);
    const receipt = await readyCommit(env,auth,{world_id:current.world_id},row,checkpoint);
    await compactAfterCommit(env,receipt);
    return json({status:"witnessed",receipt});
  } catch (error) {
    if (error.status === 409) throw error;
    return json({status:"pending_witness",commit_id:row.commit_id},202);
  }
}

export async function submitCommit(request,env,auth) {
  const requestId = key(request);
  const input = await body(request);
  proposal(input);
  const db = env.SYNC_DB,account = auth.account_id;
  const hash = await digest(canonical(input));
  let row = await byRequest(db,account,requestId);
  if (!row) {
    const [campaign,independent,manifest] = await Promise.all([
      readCampaign(db,account),witnessHead(env,account),databaseManifest(db,account,input.checkpoint_id)
    ]);
    validWriter(campaign,auth);
    requireThat(campaign.world_id === input.world_id && input.writer_epoch === auth.epoch,409,"world_or_epoch_mismatch");
    requireThat(independent?.receipt.commit_id === campaign.witnessed_head && campaign.head === campaign.witnessed_head,
      409,"recovery_hold_or_pending");
    requireThat(campaign.head === input.expected_head,409,"stale_head");
    if (independent.receipt.parent_head) {
      const sealed = await one(db,"SELECT kind,assigned_week FROM game_commits WHERE account_id=? AND commit_id=?",account,campaign.head);
      const prior = sealed && await one(db,"SELECT commit_id FROM settled_weeks WHERE account_id=? AND week_start=?",account,sealed.assigned_week);
      requireThat(sealed && prior && (sealed.kind !== "week_close" || prior.commit_id === campaign.head),409,"recovery_hold");
    }
    requireThat(manifest?.verified === 1 && input.checkpoint_sha256 === manifest.sha256 && manifest.world_id === input.world_id,
      409,"checkpoint_unverified");
    const checkpoint = await checkedPayload(env,manifest);
    const action = checkSyntheticBinding(input,checkpoint);
    let event = null;
    if (input.kind === "week_close") {
      const revision = await one(db,"SELECT status,event_id,payload_json FROM weekly_revisions WHERE account_id=? AND week_start=? AND revision=?",
        account,input.week_start,input.revision);
      requireThat(revision && action.status === (revision.status === "rated" ? "active" : revision.status),422,"checkpoint_week_status_mismatch");
      if (Object.hasOwn(action,"source_event")) {
        requireThat(action.source_event === revision.event_id,422,"checkpoint_week_event_mismatch");
      }
      event = JSON.parse(revision.payload_json);
    }
    const base = await databaseManifest(db,account,independent.receipt.checkpoint_id);
    requireThat(base?.verified === 1 && base.sha256 === independent.receipt.checkpoint_sha256,409,"recovery_hold");
    const parent = await checkedPayload(env,base);
    await verifyRules(env,{mode:"operation",previous:parent.payload,candidate:checkpoint.payload,proposal:input,event});
    try {
      await query(db,"INSERT INTO game_commits VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?)",account,uuid(),input.expected_head,
        auth.epoch,auth.device_id,requestId,hash,input.operation_id,input.kind,input.week_start,input.revision ?? null,
        input.checkpoint_id,Date.now()).run();
    } catch (error) {
      if (!await byRequest(db,account,requestId)) {
        if (/UNIQUE constraint failed|writer_or_head_mismatch|week_not_ready|operation_week_mismatch|checkpoint_unverified|foreign_checkpoint/.test(String(error))) {
          requireThat(false,409,"commit_conflict");
        }
        throw error;
      }
    }
    row = await byRequest(db,account,requestId);
  }
  requireThat(row?.request_hash === hash,409,"request_body_mismatch");
  return commitStatus(env,auth,row);
}

export async function commitByRequest(env,auth,id) {
  const row = await byRequest(env.SYNC_DB,auth.account_id,id);
  requireThat(row,404,"unknown_request");
  return commitStatus(env,auth,row);
}

export async function readBackedPart(env,auth,id,part = null) {
  const value = await backedPart(env,auth.account_id,id,part);
  return part === null ? json(value) : new Response(value,{headers:{"Content-Type":"application/octet-stream","Cache-Control":"no-store"}});
}
