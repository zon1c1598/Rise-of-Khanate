import assert from "node:assert/strict";
import {test} from "node:test";
import {readFile} from "node:fs/promises";
import {workerConfig} from "../deploy/config.mjs";
import {summarize} from "../deploy/cpu-log.mjs";

test("generated artifact has isolated assets, two D1s and no billable bindings",async()=>{
  const fixture=JSON.parse(await readFile(new URL("../deploy/fixture-target.json",import.meta.url)));
  const config=workerConfig({...fixture,fixture:true});
  assert.equal(config.workers_dev,false);
  assert.equal(config.preview_urls,false);
  assert.equal(config.main,"../../src/worker-passkey.mjs");
  assert.equal(config.assets.run_worker_first,true);
  assert.deepEqual(config.d1_databases.map(db=>db.binding),["SYNC_DB","WITNESS_DB"]);
  assert.equal(config.r2_buckets,undefined);
  assert.equal(config.services,undefined);
  assert.equal(config.routes,undefined);
  assert.equal(config.vars.BOOTSTRAP_TOKEN,undefined);
  assert.equal(config.limits,undefined);
  assert.throws(()=>workerConfig({...fixture,fixture:true,witness:fixture.primary}),/distinct databases/);
});

test("Workers Logs report separates CPU from wall time, errors and missing samples",()=>{
  const origin="https://rok.example.workers.dev",version="00000000-0000-4000-8000-000000000001";
  const method="POST", route="/v2/game/operations";
  const log=(n,cpu,outcome="ok")=>({$metadata:{requestId:String(n)},$workers:{
    scriptVersion:{id:version},cpuTimeMs:cpu,wallTimeMs:156,outcome,
    event:{request:{url:origin+route,method},response:{status:outcome==="ok"?200:503}}
  }});
  const other=log(7,99);
  other.$workers.event.request.url=origin+"/v2/game/head";
  const report=summarize([log(1,3),log(1,3),log(2,7),log(3,undefined,"exceededCpu"),other],{origin,version,route,method});
  assert.deepEqual(report.cpu_ms,{p50:3,p95:7,max:7});
  assert.equal(report.wall_ms.p95,156);
  assert.equal(report.missing_cpu,1);
  assert.equal(report.server_errors,1);
  assert.equal(report.outcomes.exceededCpu,1);
});
