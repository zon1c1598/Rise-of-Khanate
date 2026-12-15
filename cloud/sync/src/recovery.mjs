import {canonical,digest,json,one,query,requireThat} from "./http.mjs";
import {checkedPayload,compactCheckpointStatements,databaseManifest} from "./checkpoints.mjs";
import {checkpointPart,checkpointParts,registryRecord,witnessedReceipt,witnessHead} from "./witness.mjs";

const COMMIT_FIELDS = ["account_id","commit_id","parent_head","expected_epoch","writer_id","request_id",
  "request_hash","operation_id","kind","assigned_week","source_revision","checkpoint_id","committed_at_ms"];
const REVISION_FIELDS = ["feed_seq","account_id","week_start","revision","event_id","policy","status",
  "closes_at_ms","event_hash","payload_json"];
const MAX_STEPS = 8;
const MAX_BYTES = 16*1024*1024;
const same = (a,b) => canonical(a) === canonical(b);
const placeholders = length => Array(length).fill("?").join(",");

export async function recoverLedger(env,auth) {
  const db = env.SYNC_DB, account = auth.account_id;
  const current = await one(db,"SELECT * FROM campaigns WHERE account_id=?",account);
  const latest = (await witnessHead(env,account))?.receipt;
  requireThat(current && latest && current.writer_id === auth.device_id && current.writer_epoch === auth.epoch &&
    current.world_id === latest.world_id && current.head === current.witnessed_head,409,"recovery_hold");

  const chain = [];
  let point = latest;
  while (point.commit_id !== current.head) {
    requireThat(chain.length < MAX_STEPS && point.parent_head && point.world_id === current.world_id,409,"recovery_prefix_unknown");
    chain.push(point);
    point = await witnessedReceipt(env,account,point.parent_head);
    requireThat(point,409,"recovery_prefix_unknown");
  }
  requireThat(point.world_id === current.world_id && point.next_week === current.next_week,409,"recovery_prefix_unknown");
  if (point.parent_head) {
    requireThat(await one(db,"SELECT commit_id FROM game_commits WHERE account_id=? AND commit_id=?",account,point.commit_id),
      409,"recovery_prefix_unknown");
  }
  if (!chain.length) return json({status:"ready",restored:0,witnessed_head:latest.commit_id});

  const statements = [query(db,"INSERT INTO restore_locks VALUES (?,?,?,?)",account,current.head,auth.device_id,auth.epoch)];
  let total = 0;
  for (const receipt of chain.reverse()) {
    const record = await registryRecord(env,account,receipt.commit_id);
    const row = record?.row;
    requireThat(row && record.world_id === current.world_id && record.checkpoint_sha256 === receipt.checkpoint_sha256 &&
      row.account_id === account && row.commit_id === receipt.commit_id && row.parent_head === receipt.parent_head &&
      row.operation_id === receipt.operation_id && row.request_id === receipt.request_id && row.checkpoint_id === receipt.checkpoint_id,
      409,"recovery_record_unverified");

    const manifest = await checkpointPart(env,receipt,null);
    total += manifest.octets;
    requireThat(total <= MAX_BYTES,409,"recovery_batch_too_large");
    const bytes = new Uint8Array(manifest.octets);
    const chunks = await checkpointParts(env,receipt,manifest);
    let offset = 0;
    for (const part of manifest.parts) {
      const chunk = chunks[part.index];
      bytes.set(new Uint8Array(chunk),offset);
      offset += chunk.byteLength;
    }
    requireThat(offset === bytes.length && await digest(bytes) === receipt.checkpoint_sha256,409,"recovery_checkpoint_unverified");
    const existing = await databaseManifest(db,account,receipt.checkpoint_id);
    if (existing) {
      requireThat(existing.verified === 1 && same(JSON.parse(existing.manifest_json),manifest),409,"recovery_checkpoint_conflict");
      await checkedPayload(env,existing);
    } else {
      statements.push(query(db,"INSERT INTO checkpoints VALUES (?,?,?,?,?,?,0)",
        account,receipt.checkpoint_id,manifest.sha256,6,manifest.octets,manifest.parts.length));
      statements.push(query(db,"INSERT INTO backend_manifests VALUES (?,?,?,?,?)",
        account,receipt.checkpoint_id,receipt.checkpoint_id,manifest.world_id,canonical(manifest)));
      for (const part of manifest.parts) {
        statements.push(query(db,"INSERT INTO checkpoint_chunks VALUES (?,?,?,?,?)",
          account,receipt.checkpoint_id,part.index,part.sha256,chunks[part.index]));
      }
      statements.push(query(db,"UPDATE checkpoints SET verified=1 WHERE account_id=? AND checkpoint_id=?",
        account,receipt.checkpoint_id));
    }

    for (const revision of record.revisions) {
      requireThat(revision.account_id === account && revision.week_start === row.assigned_week &&
        await digest(revision.payload_json) === revision.event_hash,409,"recovery_revision_unverified");
      const prior = await one(db,"SELECT * FROM weekly_revisions WHERE account_id=? AND week_start=? AND revision=?",
        account,revision.week_start,revision.revision);
      requireThat(!prior || same(prior,revision),409,"recovery_revision_conflict");
      if (!prior) statements.push(query(db,"INSERT INTO weekly_revisions ("+REVISION_FIELDS.join(",")+") VALUES ("+
        placeholders(REVISION_FIELDS.length)+")",...REVISION_FIELDS.map(name=>revision[name])));
    }

    const found = await one(db,"SELECT * FROM game_commits WHERE account_id=? AND commit_id=?",account,receipt.commit_id);
    requireThat(!found || same(found,row),409,"recovery_commit_conflict");
    if (found && row.kind === "week_close") {
      const marked = await one(db,"SELECT * FROM settled_weeks WHERE account_id=? AND week_start=?",account,row.assigned_week);
      requireThat(!marked || marked.commit_id === row.commit_id && marked.revision === row.source_revision,409,"recovery_week_conflict");
      if (!marked) statements.push(query(db,"INSERT INTO settled_weeks VALUES (?,?,?,?)",
        account,row.assigned_week,row.source_revision,row.commit_id));
    }
    if (!found) statements.push(query(db,"INSERT INTO game_commits ("+COMMIT_FIELDS.join(",")+") VALUES ("+
      placeholders(COMMIT_FIELDS.length)+")",...COMMIT_FIELDS.map(name=>row[name])));
    statements.push(query(db,"UPDATE campaigns SET head=?,witnessed_head=?,next_week=? WHERE account_id=?",
      receipt.commit_id,receipt.commit_id,receipt.next_week,account));
    if (receipt.commit_id !== latest.commit_id) statements.push(...compactCheckpointStatements(db,receipt));
  }
  requireThat((await witnessHead(env,account))?.receipt.commit_id === latest.commit_id,409,"recovery_head_changed");
  statements.push(query(db,"DELETE FROM restore_locks WHERE account_id=?",account));
  await db.batch(statements);
  return json({status:"ready",restored:chain.length,witnessed_head:latest.commit_id});
}
