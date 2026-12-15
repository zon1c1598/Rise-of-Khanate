import assert from "node:assert/strict";
import {execFileSync} from "node:child_process";
import {createReadStream} from "node:fs";
import {readdir,readFile} from "node:fs/promises";
import {createInterface} from "node:readline";
import {fileURLToPath} from "node:url";
import {performance} from "node:perf_hooks";
import {Miniflare} from "miniflare";
import {build} from "esbuild";
import {compactRulesVersion} from "../src/inline-rules.mjs";
import {canonical,digest} from "../src/http.mjs";
import {seal} from "../src/witness.mjs";
import {migrationStatements} from "./local-workout.mjs";

const input = process.argv[2];
if (!input) throw Error("Usage: node profile-compact-worker.mjs GODOT.ndjson");
const origin = "https://compact-profile.invalid", name = "compact-profile";
const horizons = [52,156,260,520];
const fixtures = new Map();
let world, previous, sequence = 0;
for await (const line of createInterface({input:createReadStream(input),crlfDelay:Infinity})) {
  const sample = JSON.parse(line);
  if (Object.hasOwn(sample,"profile")) {
    if (sample.profile !== 0) break;
    world = sample.world;
    previous = sample.state;
    continue;
  }
  if (sample.intent.kind !== "week_close") {
    for (const n of horizons) if (previous.lastWeek <= n && previous.lastWeek >= n-5) {
      fixtures.set(n,{state:previous,intent:sample.intent,sequence,world});
    }
  }
  sequence++;
  previous = sample.state;
}
assert.equal(fixtures.size,4);

const bundle = await build({entryPoints:[fileURLToPath(new URL("../src/worker.mjs",import.meta.url))],bundle:true,write:false,
  platform:"browser",format:"esm"});
const key = await crypto.subtle.generateKey({name:"ECDSA",namedCurve:"P-256"},true,["sign","verify"]);
const env = {SIGNING_PRIVATE_JWK:JSON.stringify(await crypto.subtle.exportKey("jwk",key.privateKey))};
const instance = new Miniflare({modules:true,name,script:bundle.outputFiles[0].text,inspectorPort:0,compatibilityDate:"2025-12-10",
  compatibilityFlags:["nodejs_compat"],d1Databases:["SYNC_DB","WITNESS_DB"],
  bindings:{...env,SYNC_PROFILE:"synthetic",PUBLIC_ORIGIN:origin,CURSOR_SECRET:"test-profiling-test-profiling-secret"}});
function workerdPid() {
  if (process.platform !== "linux") return null;
  try {
    const children = execFileSync("ps",["--ppid",String(process.pid),"-o","pid=,comm="],{encoding:"utf8"});
    return /^\s*(\d+)\s+workerd$/m.exec(children)?.[1] ?? null;
  } catch {
    return null;
  }
}

async function processCpuMs(pid) {
  if (!pid) return null;
  const root = "/proc/"+pid+"/task/";
  try {
    const times = await Promise.all((await readdir(root)).map(async tid=>
      Number((await readFile(root+tid+"/schedstat","utf8")).split(" ")[0])));
    return times.reduce((sum,ns)=>sum+ns,0)/1e6;
  } catch {
    return null;
  }
}

let ws;
try {
  const db = await instance.getD1Database("SYNC_DB"), witness = await instance.getD1Database("WITNESS_DB");
  for (const [store,loc] of [[db,"../migrations/"],[witness,"../witness-migrations/"]]) {
    const dir = new URL(loc,import.meta.url);
    for (const file of (await readdir(dir)).sort()) {
      await store.batch(migrationStatements(await readFile(new URL(file,dir),"utf8")).map(sql=>store.prepare(sql)));
    }
  }
  const inspector = await instance.getInspectorURL();
  inspector.protocol="http:";
  const tabs = await (await fetch(new URL("/json/list",inspector))).json();
  ws = new WebSocket(tabs.find(x=>x.id==="core:user:"+name).webSocketDebuggerUrl);
  await new Promise((resolve,reject)=>{
    ws.addEventListener("open",resolve,{once:true});
    ws.addEventListener("error",reject,{once:true});
  });
  const waiting = new Map();
  let id=0;
  ws.addEventListener("message",({data})=>{
    const reply = JSON.parse(data);
    const promise = waiting.get(reply.id);
    if (!promise) return;
    waiting.delete(reply.id);
    if (reply.error) promise.reject(Error(JSON.stringify(reply.error)));
    else promise.resolve(reply.result);
  });
  const cdp = (method,params={}) => new Promise((resolve,reject)=>{
    const request=++id;
    waiting.set(request,{resolve,reject});
    ws.send(JSON.stringify({id:request,method,params}));
  });
  await cdp("Profiler.enable");
  await cdp("Profiler.setSamplingInterval",{interval:200});
  const results=[];
  const pid=workerdPid();
  for (const [horizon,fixture] of fixtures) {
    const account=crypto.randomUUID(), device=crypto.randomUUID(), head=crypto.randomUUID(), parent=crypto.randomUUID();
    const token=Buffer.from(crypto.getRandomValues(new Uint8Array(32))).toString("base64url");
    const {state,world,sequence,intent}=fixture;
    const stateJson=canonical(state);
    const record={version:2,rules:compactRulesVersion,account,world_id:world,kind:"profile_anchor",sequence,parent_head:parent,
      request_id:crypto.randomUUID(),operation_id:crypto.randomUUID()};
    const sharp=canonical(record);
    const proof=await seal(env,{contract_version:2,account_ref:account,world_id:world,sequence,head,parent_head:parent,
      request_id:record.request_id,operation_id:record.operation_id,record_sha256:await digest(sharp),state_sha256:await digest(stateJson)});
    await db.batch([
      db.prepare("INSERT INTO accounts(account_id,epoch) VALUES (?,1)").bind(account),
      db.prepare("INSERT INTO devices VALUES (?,?,'writer',0)").bind(account,device),
      db.prepare("INSERT INTO access_tokens VALUES (?,?,?,'writer',1,?)").bind(await digest(token),account,device,Date.now()+600000),
      db.prepare("INSERT INTO compact_heads VALUES (?,?,?,?,?,?,NULL,NULL)").bind(account,world,sequence,head,head,stateJson)
    ]);
    await witness.batch([
      witness.prepare("INSERT INTO compact_witness_heads VALUES (?,?,?)").bind(account,sequence-1,parent),
      witness.prepare("INSERT INTO compact_witness_records VALUES (?,?,?,?,?,?,?,?,?)").bind(account,sequence,head,parent,
        record.request_id,record.operation_id,null,sharp,canonical(proof))
    ]);
    const cpu=[], elapsed=[], aggregate=[];
    let heap=0;
    for (let i=-5;i<32;i++) {
      const req = {world_id:world,expected_head:head,writer_epoch:1,operation_id:crypto.randomUUID(),intent};
      if (i>=0) await cdp("Profiler.start");
      const startCpu=await processCpuMs(pid);
      const start=performance.now();
      const reply=await instance.dispatchFetch(origin+"/v2/game/operations",{method:"POST",
        headers:{Authorization:"Bearer "+token,"Content-Type":"application/json","Idempotency-Key":crypto.randomUUID()},
        body:JSON.stringify(req)});
      const receipt=await reply.json();
      const ms=performance.now()-start;
      const endCpu=await processCpuMs(pid);
      assert.equal(reply.status,200,JSON.stringify(receipt));
      if (i>=0) {
        const {profile} = await cdp("Profiler.stop");
        const names = new Map(profile.nodes.map(node=>[node.id,node.callFrame.functionName]));
        const used=profile.samples.reduce((sum,node,index)=>sum+(
          ["(idle)","(program)","(root)"].includes(names.get(node)) ? 0 : Math.min(400,profile.timeDeltas[index])),0);
        cpu.push(used/1000);
        if (startCpu !== null && endCpu !== null && endCpu >= startCpu) aggregate.push(endCpu-startCpu);
        elapsed.push(ms);
        heap=Math.max(heap,(await cdp("Runtime.getHeapUsage")).usedSize);
      }
      // Repeat the same ordinary operation on the same already verified synthetic position.
      await db.batch([
        db.prepare("DELETE FROM compact_records WHERE account_id=?").bind(account),
        db.prepare("UPDATE compact_heads SET seq=?,head=?,confirmed=?,state_json=? WHERE account_id=?")
          .bind(sequence,head,head,stateJson,account)
      ]);
      await witness.batch([
        witness.prepare("DELETE FROM compact_witness_records WHERE account_id=? AND seq>?").bind(account,sequence),
        witness.prepare("UPDATE compact_witness_heads SET seq=?,head=? WHERE account_id=?").bind(sequence,head,account)
      ]);
    }
    const p=(values,q)=>Math.round([...values].sort((a,b)=>a-b)[Math.ceil(values.length*q)-1]*1000)/1000;
    results.push({horizon,actualWeek:state.lastWeek,kind:intent.kind,operations:cpu.length,
      sampledJsCpuP50ms:p(cpu,.5),sampledJsCpuP95ms:p(cpu,.95),wallP95ms:p(elapsed,.95),workerdProcessCpuP95ms:aggregate.length ? p(aggregate,.95) : null,v8UsedHeapBytes:heap});
    await db.prepare("DELETE FROM compact_heads WHERE account_id=?").bind(account).run();
  }
  console.log(JSON.stringify({method:"Local full HTTP, seeded checkpoints. V8 sampler 200 µs excluding idle/program/root and capping sampling gaps at 400 µs. Linux schedstat counts entire workerd process, including emulated D1.",
    results},null,2));
} finally {
  ws?.close();
  await instance.dispose();
}
