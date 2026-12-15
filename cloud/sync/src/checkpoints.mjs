import { body, bytes, canonical, digest, fields, HEX, json, key, match, one, query, requireThat, rows, uuid, UUID } from "./http.mjs";

import {checkpointPart, checkpointParts, witnessedReceipt} from "./witness.mjs";

const CAP = 8 * 1024 * 1024;
const CHUNK = 256 * 1024;
const integer = (value, min, max) => Number.isSafeInteger(value) && value >= min && value <= max;

export async function databaseManifest(db, account, id) {
  return one(db, "SELECT m.*, c.sha256,c.verified FROM backend_manifests m JOIN checkpoints c USING(account_id,checkpoint_id) " +
    "WHERE m.account_id=? AND m.checkpoint_id=?", account,id);
}

export async function stageManifest(request, env, auth) {
  const requestId = key(request);
  const input = await body(request);
  fields(input,["save_version","world_id","sha256","octets","parts"]);
  match(input.world_id,UUID);
  match(input.sha256,HEX);
  requireThat(input.save_version === 6 && integer(input.octets,1,CAP) &&
    Array.isArray(input.parts) && integer(input.parts.length,1,32),422,"invalid_manifest");
  let count = 0;
  for (const [index, part] of input.parts.entries()) {
    fields(part,["index","octets","sha256"]);
    match(part.sha256,HEX);
    requireThat(part.index === index && integer(part.octets,1,CHUNK),422,"invalid_part");
    count += part.octets;
  }
  requireThat(count === input.octets,422,"manifest_size_mismatch");
  const db = env.SYNC_DB;
  const campaign = await one(db, "SELECT world_id FROM campaigns WHERE account_id=?", auth.account_id);
  requireThat(campaign?.world_id === input.world_id,409,"world_not_enrolled");
  const payload = canonical(input);
  const read = () => one(db,"SELECT checkpoint_id,manifest_json FROM backend_manifests WHERE account_id=? AND request_id=?",
    auth.account_id,requestId);
  let prior = await read();
  if (!prior) {
    const id = uuid();
    try {
      await db.batch([
        query(db,"INSERT INTO checkpoints VALUES (?,?,?,?,?,?,0)",auth.account_id,id,input.sha256,6,input.octets,input.parts.length),
        query(db,"INSERT INTO backend_manifests VALUES (?,?,?,?,?)",auth.account_id,id,requestId,input.world_id,payload)
      ]);
    } catch (error) {
      if (!await read()) {
        requireThat(!String(error).includes("checkpoint_cache_full"),503,"checkpoint_cache_full");
        throw error;
      }
    }
    prior = await read();
  }
  requireThat(prior?.manifest_json === payload,409,"request_body_mismatch");
  return json({checkpoint_id:prior.checkpoint_id},201);
}

export async function putPart(request, env, auth, id, index) {
  const db = env.SYNC_DB;
  const stored = await databaseManifest(db,auth.account_id,id);
  requireThat(stored,404,"unknown_checkpoint");
  const part = JSON.parse(stored.manifest_json).parts[index];
  requireThat(part,404,"unknown_part");
  const expected = match(request.headers.get("x-chunk-sha256"),HEX,"missing_chunk_sha256");
  requireThat(expected === part.sha256,422,"manifest_hash_mismatch");
  requireThat(request.headers.get("content-type")?.split(";")[0] === "application/octet-stream",415,"expected_octets");
  const content = await bytes(request,part.octets);
  requireThat(content.length === part.octets && await digest(content) === part.sha256,422,"invalid_chunk_bytes");
  const saved = () => one(db,"SELECT sha256 FROM checkpoint_chunks WHERE account_id=? AND checkpoint_id=? AND part=?",
    auth.account_id,id,index);
  if (!await saved()) {
    try {
      await query(db,"INSERT INTO checkpoint_chunks VALUES (?,?,?,?,?)",auth.account_id,id,index,expected,content.buffer).run();
    } catch (error) {
      if (!await saved()) throw error;
    }
  }
  requireThat((await saved())?.sha256 === expected,409,"chunk_conflict");
  return json({sha256:expected});
}

async function readParts(env, account, id) {
  return rows(env.SYNC_DB,"SELECT part,sha256,bytes FROM checkpoint_chunks WHERE account_id=? AND checkpoint_id=? ORDER BY part",account,id);
}

export function compactCheckpointStatements(db, receipt) {
  const id = receipt.checkpoint_id, account = receipt.account_ref;
  return [
    query(db,"INSERT OR IGNORE INTO checkpoint_cold VALUES (?,?,?)",account,id,receipt.commit_id),
    query(db,"DELETE FROM checkpoint_chunks WHERE account_id=? AND checkpoint_id=?",account,id)
  ];
}

export async function compactPredecessor(env, receipt) {
  if (!receipt.parent_head) return;
  const previous = await witnessedReceipt(env,receipt.account_ref,receipt.parent_head);
  requireThat(previous?.world_id === receipt.world_id,503,"witness_checkpoint_missing");
  const db = env.SYNC_DB;
  if (await one(db,"SELECT 1 FROM checkpoint_cold WHERE account_id=? AND checkpoint_id=?",
    receipt.account_ref,previous.checkpoint_id)) return;
  const manifest = await checkpointPart(env,previous,null);
  await checkpointParts(env,previous,manifest);
  await db.batch(compactCheckpointStatements(db,previous));
}

export async function checkedPayload(env, stored) {
  const manifest = JSON.parse(stored.manifest_json);
  let found = await readParts(env, stored.account_id, stored.checkpoint_id);
  if (!found.length) {
    const cold = await one(env.SYNC_DB,"SELECT commit_id FROM checkpoint_cold WHERE account_id=? AND checkpoint_id=?",
      stored.account_id,stored.checkpoint_id);
    if (cold) {
      const receipt = await witnessedReceipt(env,stored.account_id,cold.commit_id);
      requireThat(receipt?.checkpoint_id === stored.checkpoint_id,503,"witness_checkpoint_missing");
      const archived = await checkpointParts(env,receipt,manifest);
      found = archived.map((buffer,part) => ({part,bytes:buffer}));
    }
  }
  requireThat(found.length === manifest.parts.length,409,"checkpoint_parts_incomplete");
  const joined = new Uint8Array(manifest.octets);
  let offset = 0;
  for (const [index,row] of found.entries()) {
    const part = manifest.parts[index];
    const chunk = new Uint8Array(row.bytes);
    requireThat(row.part === index && chunk.length === part.octets &&
      await digest(chunk) === part.sha256,422,"invalid_stored_chunk");
    joined.set(chunk,offset);
    offset += chunk.length;
  }
  requireThat(offset === joined.length && await digest(joined) === manifest.sha256,422,"invalid_checkpoint_root");
  let payload;
  try {
    const envelope = JSON.parse(new TextDecoder("utf-8",{fatal:true}).decode(joined));
    requireThat(typeof envelope.payload === "string" && await digest(envelope.payload) === envelope.sha256,422,"invalid_save_envelope");
    payload = JSON.parse(envelope.payload);
  } catch (error) {
    if (error.status) throw error;
    requireThat(false,422,"invalid_save_json");
  }
  requireThat(payload && payload.save_version === 6 && payload.world_id === manifest.world_id &&
    payload.campaign?.campaign_id === manifest.world_id && payload.weekly?.version === 1 &&
    Array.isArray(payload.weekly.actions) && Array.isArray(payload.weekly.archive) &&
    Object.getPrototypeOf(payload.campaign.operation_ids ?? []) === Object.prototype &&
    Number.isSafeInteger(payload.weekly.snapshot?.last_week) && payload.weekly.snapshot.last_week >= 0,
    422,"invalid_v6_shape");
  return {payload, manifest, chunks:found.map(row=>new Uint8Array(row.bytes))};
}

export async function verifyManifest(request, env, auth, id) {
  key(request);
  const stored = await databaseManifest(env.SYNC_DB,auth.account_id,id);
  requireThat(stored,404,"unknown_checkpoint");
  await checkedPayload(env,stored);
  if (stored.verified !== 1) {
    await query(env.SYNC_DB,"UPDATE checkpoints SET verified=1 WHERE account_id=? AND checkpoint_id=? AND verified=0",auth.account_id,id).run();
  }
  return json({verified:true});
}
