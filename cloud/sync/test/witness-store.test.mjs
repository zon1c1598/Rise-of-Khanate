import assert from "node:assert/strict";
import {readFile} from "node:fs/promises";
import {test} from "node:test";
import {Miniflare} from "miniflare";
import {digest,canonical} from "../src/http.mjs";
import {attest,checkpointPart,witnessHead,preserveRegistry,registryRecord} from "../src/witness.mjs";
import {migrationStatements} from "../tools/local-workout.mjs";
import {witnessStore} from "../src/witness-store.mjs";

test("second D1 stores signed witnesses with deduplication, reserve and compare-and-swap", async t => {
  const mf = new Miniflare({modules:true,script:"export default {fetch() {return new Response()}}",d1Databases:["WITNESS_DB"]});
  t.after(() => mf.dispose());
  const db = await mf.getD1Database("WITNESS_DB");
  const migration = await readFile(new URL("../witness-migrations/0001_objects.sql",import.meta.url),"utf8");
  await db.batch(migrationStatements(migration).map(sql => db.prepare(sql)));
  const pair = await crypto.subtle.generateKey({name:"ECDSA",namedCurve:"P-256"},true,["sign","verify"]);
  const env = {WITNESS_DB:db,SIGNING_PRIVATE_JWK:JSON.stringify(await crypto.subtle.exportKey("jwk",pair.privateKey))};
  const data = new TextEncoder().encode("Test checkpoint with repeated records ".repeat(200));
  const sha256 = await digest(data);
  const account = "synthetic-a", world = "fixture";
  const manifest = {world_id:world,sha256,octets:data.length,parts:[{index:0,sha256,octets:data.length}]};
  const descriptor = {account_ref:account,world_id:world,commit_id:"first",parent_head:null,checkpoint_id:"first-point",
    checkpoint_sha256:sha256,manifest_sha256:await digest(canonical(manifest))};
  const point = {manifest,chunks:[data]};
  const first = await attest(env,account,descriptor,point);
  assert.deepEqual(await attest(env,account,descriptor,point),first);
  assert.deepEqual(await checkpointPart(env,first,0),data.buffer);
  await preserveRegistry(env,descriptor,{operation_id:"protected"},[]);
  assert.equal((await registryRecord(env,account,"first")).row.operation_id,"protected");
  assert.equal(await registryRecord(env,"other","first"),null);
  const desc = id => ({...descriptor,commit_id:id,checkpoint_id:id+"-point",parent_head:"first"});
  const results = await Promise.allSettled(["second","third"].map(id => attest(env,account,desc(id),point)));
  assert.equal(results.filter(r=>r.status === "fulfilled").length,1);
  assert.equal((await db.prepare("SELECT count(*) n FROM witness_objects WHERE object_key LIKE 'blocks-v1/%'").first()).n,1);
  const latest = (await witnessHead(env,account)).receipt;
  assert.notEqual(latest.commit_id,"first");
  assert.deepEqual(await checkpointPart(env,latest,0),data.buffer);
  await db.prepare("UPDATE storage_budget SET octets=399999999 WHERE id=1").run();
  await assert.rejects(witnessStore(env).put("overflow","immutable",{onlyIf:new Headers({"If-None-Match":"*"})}),/witness_budget_exceeded/);
  assert.equal(await witnessStore(env).get("overflow"),null);
  assert.deepEqual((await witnessHead(env,account)).receipt,latest);
  await db.prepare("UPDATE witness_objects SET data=? WHERE object_key=?").bind([1,2,3],
    "blocks-v1/"+account+"/"+sha256).run();
  await assert.rejects(checkpointPart(env,latest,0),/witness_checkpoint_corrupt/);
  await db.prepare("UPDATE storage_budget SET octets=100000 WHERE id=1").run();
  await witnessStore(env).put("checkpoints/"+account+"/"+latest.checkpoint_id+"/0",data,{
    onlyIf:new Headers({"If-None-Match":"*"})
  });
  await db.prepare("DELETE FROM witness_objects WHERE object_key=?").bind("blocks-v1/"+account+"/"+sha256).run();
  assert.deepEqual(await checkpointPart(env,latest,0),data.buffer);
  assert.deepEqual((await witnessHead(env,account)).receipt,latest);
});
