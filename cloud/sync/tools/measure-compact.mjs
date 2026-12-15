import assert from "node:assert/strict";
import {createReadStream} from "node:fs";
import {readdir,readFile} from "node:fs/promises";
import {createInterface} from "node:readline";
import {performance} from "node:perf_hooks";
import {Miniflare} from "miniflare";
import {compactRoute} from "../src/compact.mjs";
import {verifyWeek} from "../src/weeks.mjs";
import {canonical,digest} from "../src/http.mjs";
import {migrationStatements} from "./local-workout.mjs";

const input = process.argv[2];
if (!input || !process.threadCpuUsage) throw Error("Usage (Node 24+): node measure-compact.mjs GODOT.ndjson");
const mf = new Miniflare({modules:true,script:"export default {fetch() {return new Response()}}",
  d1Databases:["SYNC_DB","WITNESS_DB"]});
const format = x => Math.round(x*1000)/1000;
const perc = (list,p) => format([...list].sort((a,b)=>a-b)[Math.ceil(list.length*p)-1]);
const mib = x => format(x/1048576);
try {
  const main = await mf.getD1Database("SYNC_DB"), saved = await mf.getD1Database("WITNESS_DB");
  for (const [db,loc] of [[main,"../migrations/"],[saved,"../witness-migrations/"]]) {
    const dir = new URL(loc,import.meta.url);
    for (const name of (await readdir(dir)).sort()) {
      const sql = await readFile(new URL(name,dir),"utf8");
      await db.batch(migrationStatements(sql).map(statement=>db.prepare(statement)));
    }
  }
  const signing = await crypto.subtle.generateKey({name:"ECDSA",namedCurve:"P-256"},true,["sign","verify"]);
  const auth = {account_id:crypto.randomUUID(),device_id:crypto.randomUUID(),epoch:1};
  await main.batch([
    main.prepare("INSERT INTO accounts(account_id,epoch) VALUES (?,1)").bind(auth.account_id),
    main.prepare("INSERT INTO devices VALUES (?,?,'writer',0)").bind(auth.account_id,auth.device_id)
  ]);
  const queries = {primary:0,witness:0};
  const counted = (db,label) => ({
    prepare(sql) { queries[label]++; return db.prepare(sql); },
    batch(statements) { return db.batch(statements); }
  });
  const env = {SYNC_DB:counted(main,"primary"),WITNESS_DB:counted(saved,"witness"),
    SIGNING_PRIVATE_JWK:JSON.stringify(await crypto.subtle.exportKey("jwk",signing.privateKey))};
  let head,world,measures=[],peakRSS=process.memoryUsage().rss;
  const horizons=[];
  const baseline = peakRSS;
  async function execute(operation,body) {
    const section = "/v2/game/"+operation;
    const raw = JSON.stringify(body);
    const req = new Request("https://compact.invalid"+section,{method:"POST",body:raw,
      headers:{"Content-Type":"application/json","Idempotency-Key":crypto.randomUUID()}});
    queries.primary=0;
    queries.witness=0;
    const start = process.threadCpuUsage(), at = performance.now();
    const result = await compactRoute(req,env,auth,section);
    const text = await result.text();
    const elapsed = performance.now()-at, cpu = process.threadCpuUsage(start);
    peakRSS = Math.max(peakRSS,process.memoryUsage().rss);
    assert.equal(result.status,200,text);
    const row = {cpu:(cpu.user+cpu.system)/1000,wall:elapsed,queries:queries.primary+queries.witness,
      primary:queries.primary,witness:queries.witness,in:Buffer.byteLength(raw),out:Buffer.byteLength(text),kind:body.intent?.kind};
    measures.push(row);
    return JSON.parse(text);
  }
  for await (const line of createInterface({input:createReadStream(input),crlfDelay:Infinity})) {
    const sample = JSON.parse(line);
    if (Object.hasOwn(sample,"profile")) {
      if (sample.profile !== 0) break;
      world = sample.world;
      head = (await execute("enrollment",{world_id:world,writer_epoch:1,first_week:new Date(sample.first_day*86400000).toISOString().slice(0,10)})).receipt.head;
      measures=[];
      continue;
    }
    const body = {world_id:world,writer_epoch:1,expected_head:head,operation_id:sample.id,intent:sample.intent};
    if (sample.event) {
      const event = {...sample.event,contract_version:1,policy:"synthetic-82-v1",timezone:"Asia/Almaty",revision:1,origin_check:"clear"};
      if (event.status === "frozen") event.reason="explicit_freeze";
      const source=canonical(event);
      await main.prepare("INSERT INTO weekly_revisions(account_id,week_start,revision,event_id,policy,status,closes_at_ms,event_hash,payload_json) VALUES (?,?,?,?,?,?,?,?,?)")
        .bind(auth.account_id,event.week_start,1,event.event_id,event.policy,event.status,verifyWeek(event),await digest(source),source).run();
      body.source_revision=1;
    }
    const result = await execute("operations",body);
    head = result.receipt.head;
    const week = sample.state.lastWeek;
    if (sample.intent.kind !== "week_close" || ![52,156,260,520].includes(week)) continue;
    const sized = await main.prepare("SELECT length(state_json) AS bytes,seq FROM compact_heads").first();
    const journal = await saved.prepare("SELECT octets FROM compact_witness_size").first();
    const ordinary = measures.filter(x=>x.kind!=="week_close");
    const weekly = measures.filter(x=>x.kind==="week_close");
    horizons.push({week,sequence:sized.seq,checkpointBytes:sized.bytes,witnessEstimateBytes:journal.octets,
      primaryJournalBytes:(await main.prepare("SELECT sum(length(record_json)+length(receipt_json)+256) bytes FROM compact_records").first()).bytes,
      cases:measures.length,ordinaryCpuP50ms:perc(ordinary.map(x=>x.cpu),.5),ordinaryCpuP95ms:perc(ordinary.map(x=>x.cpu),.95),
      weeklyCpuP95ms:perc(weekly.map(x=>x.cpu),.95),p95WallMs:perc(measures.map(x=>x.wall),.95),
      maxQueries:Math.max(...measures.map(x=>x.queries)),maxPrimaryQueries:Math.max(...measures.map(x=>x.primary)),
      maxWitnessQueries:Math.max(...measures.map(x=>x.witness)),
      requestBytesP95:perc(measures.map(x=>x.in),.95),responseBytesP95:perc(measures.map(x=>x.out),.95)});
    measures=[];
    console.error("checkpoint",week);
  }
  assert.equal(horizons.length,4);
  console.log(JSON.stringify({method:"Node 24 process.threadCpuUsage, JS executed in Node with live local Miniflare D1; auth/HTTP edge excluded",
    node:process.version,baselineNodeRSSMiB:mib(baseline),peakNodeRSSMiB:mib(peakRSS),horizons},null,2));
} finally {
  await mf.dispose();
}
