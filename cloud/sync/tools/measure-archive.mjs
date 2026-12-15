import assert from "node:assert/strict";
import {createReadStream} from "node:fs";
import {mkdtemp,readFile,rm} from "node:fs/promises";
import {tmpdir} from "node:os";
import {join} from "node:path";
import {performance} from "node:perf_hooks";
import {createInterface} from "node:readline";
import {Miniflare} from "miniflare";
import {canonical,digest} from "../src/http.mjs";
import {attest,checkpointPart,checkpointParts,witnessHead} from "../src/witness.mjs";
import {migrationStatements} from "./local-workout.mjs";

function countQueries(db) {
  let queries = 0;
  return {binding:{prepare(sql) {queries++;return db.prepare(sql);}}, total:()=>queries};
}

const path = process.argv[2];
if (!path) throw Error("Usage: node measure-archive.mjs REFERENCE.ndjson");
const directory = await mkdtemp(join(tmpdir(),"rok-archive-"));
try {
  const migration = await readFile(new URL("../witness-migrations/0001_objects.sql",import.meta.url),"utf8");
  const options = {modules:true,script:"export default {fetch() {return new Response()}}",
    d1Databases:{WITNESS_DB:"local-benchmark-witness"},d1Persist:directory};
  const pair = await crypto.subtle.generateKey({name:"ECDSA",namedCurve:"P-256"},true,["sign","verify"]);
  const key = JSON.stringify(await crypto.subtle.exportKey("jwk",pair.privateKey));
  const account = "local-benchmark";
  const results = [];
  let previous = null;
  for await (const line of createInterface({input:createReadStream(path),crlfDelay:Infinity})) {
    const {candidate,proposal} = JSON.parse(line);
    const week = candidate.weekly.snapshot.last_week;
    if (proposal.kind !== "week_close" || ![52,156,260,520].includes(week)) continue;
    const payload = JSON.stringify(candidate);
    const file = Buffer.from(JSON.stringify({payload,sha256:await digest(payload)}));
    const parts = [], chunks = [];
    for (let i=0; i<file.length; i+=262144) {
      const part = file.subarray(i,i+262144);
      parts.push({index:parts.length,sha256:await digest(part),octets:part.length});
      chunks.push(part);
    }
    const manifest = {world_id:candidate.world_id,sha256:await digest(file),octets:file.length,parts};
    const desc = {account_ref:account,world_id:candidate.world_id,commit_id:"commit-"+week,parent_head:previous,
      checkpoint_id:"checkpoint-"+week,checkpoint_sha256:manifest.sha256,manifest_sha256:await digest(canonical(manifest))};
    const writer = new Miniflare(options);
    let writeWallMs, writeQueries;
    try {
      const db = await writer.getD1Database("WITNESS_DB");
      if (!previous) await db.batch(migrationStatements(migration).map(sql=>db.prepare(sql)));
      const measured = countQueries(db);
      const start = performance.now();
      await attest({WITNESS_DB:measured.binding,SIGNING_PRIVATE_JWK:key},account,desc,{manifest,chunks});
      writeWallMs = Math.round(performance.now()-start);
      writeQueries = measured.total();
    } finally {await writer.dispose();}
    const reader = new Miniflare(options);
    try {
      const db = await reader.getD1Database("WITNESS_DB");
      const measured = countQueries(db);
      const env = {WITNESS_DB:measured.binding,SIGNING_PRIVATE_JWK:key};
      // The second emulator must reopen persisted data. There is no file passed from the writer.
      await reader.ready;
      const start = performance.now();
      const {receipt} = await witnessHead(env,account);
      assert.equal(receipt.commit_id,desc.commit_id);
      const root = await checkpointPart(env,receipt,null);
      const restored = Buffer.concat((await checkpointParts(env,receipt,root)).map(x=>Buffer.from(x)));
      assert.equal(await digest(restored),root.sha256);
      assert.deepEqual(restored,file);
      const readWallMs = Math.round(performance.now()-start);
      results.push({week,octets:file.length,parts:parts.length,writeWallMs,readWallMs,writeQueries,readQueries:measured.total(),
        persistentWitnessBytes:(await db.prepare("SELECT octets FROM storage_budget").first()).octets});
    } finally {await reader.dispose();}
    previous = desc.commit_id;
  }
  assert.equal(results.length,4);
  console.log(JSON.stringify({mode:"local Miniflare second D1, persisted with restart, wall time",results},null,2));
} finally {await rm(directory,{recursive:true,force:true});}
