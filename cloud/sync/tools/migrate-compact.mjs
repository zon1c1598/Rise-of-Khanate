import assert from "node:assert/strict";
import {readFile,stat} from "node:fs/promises";
import {randomUUID} from "node:crypto";
import {digest,UUID} from "../src/http.mjs";

const [file,genesisId,mode] = process.argv.slice(2);
if (!file || !UUID.test(genesisId ?? "") || mode !== "--execute") {
  throw Error("Usage: node migrate-compact.mjs CONFIRMED_SYNTHETIC_V6 GENESIS_ID --execute");
}
const origin = new URL(process.env.ROK_MIGRATION_ORIGIN ?? "http://localhost:48184");
assert.ok(origin.hostname === "localhost" && ["http:","https:"].includes(origin.protocol) &&
  origin.pathname === "/" && !origin.search && !origin.hash,"Use the isolated localhost migration endpoint");
const token = process.env.ROK_WRITER_TOKEN;
assert.match(token ?? "",/^[A-Za-z0-9_-]{43}$/,"Set a short-lived synthetic ROK_WRITER_TOKEN");
assert.ok((await stat(file)).size <= 8*1024*1024,"Legacy sync accepts files up to 8 MiB");
const content = await readFile(file);
const envelope = JSON.parse(content);
assert.equal(await digest(envelope.payload),envelope.sha256);
const doc = JSON.parse(envelope.payload);
assert.equal(doc.save_version,6);
assert.ok(Array.isArray(doc.weekly?.actions) && doc.world_id === doc.campaign?.campaign_id);

async function call(path,input) {
  const options = {headers:{Authorization:"Bearer "+token},redirect:"error",signal:AbortSignal.timeout(15000)};
  if (input !== undefined) {
    options.method = "POST";
    options.headers["Content-Type"] = "application/json";
    options.headers["Idempotency-Key"] = randomUUID();
    options.body = JSON.stringify(input);
  }
  const response = await fetch(new URL(path,origin),options), body = await response.json();
  if (!response.ok) throw Error(path+" "+response.status+" "+body.code);
  return body;
}

const legacy = await call("/v1/game/head");
assert.equal(legacy.status,"ready");
assert.equal(legacy.world_id,doc.world_id);
assert.equal(legacy.receipt.checkpoint_sha256,await digest(content),"Use the exact confirmed v6 bytes");
const base = {world_id:doc.world_id,writer_epoch:legacy.writer_epoch,legacy_head:legacy.witnessed_head};
let current = await call("/v2/game/head");
if (current.status === "pending_witness") {
  await call("/v2/game/recover",{});
  current = await call("/v2/game/head");
}
if (current.status === "empty") {
  await call("/v2/game/migration",{...base,genesis_id:genesisId});
  current = await call("/v2/game/head");
}
assert.equal(current.world_id,doc.world_id);
assert.ok(["migrating","ready"].includes(current.status));
for (let i=current.receipt.sequence;i<doc.weekly.actions.length;i++) {
  const a = doc.weekly.actions[i], intent = {kind:a.kind};
  if (a.kind === "capture") Object.assign(intent,{quantity:a.quantity,use_logistics:a.use_logistics});
  if (a.kind === "construction") Object.assign(intent,{city_id:a.city,building:a.building,target_level:a.target_level});
  const accepted = await call("/v2/game/migration",{...base,intent});
  assert.equal(accepted.receipt.operation_id,a.id);
}
const final = await call("/v2/game/head");
assert.equal(final.status,"ready");
assert.equal(final.legacy_cursor,legacy.witnessed_head);
assert.equal(final.receipt.sequence,doc.weekly.actions.length);
console.log("Verified actions transferred: "+final.receipt.sequence);
