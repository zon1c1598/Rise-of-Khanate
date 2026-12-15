import assert from "node:assert/strict";
import {readFile} from "node:fs/promises";
import {pathToFileURL} from "node:url";
import {UUID} from "../src/http.mjs";

export function summarize(records,{origin,version,route,method}) {
  const url=new URL(origin);
  assert.equal(url.origin,origin);
  assert.equal(url.protocol,"https:");
  assert.match(url.hostname,/^[a-z0-9-]+\.[a-z0-9-]+\.workers\.dev$/);
  assert.match(version,UUID);
  assert.match(route,/^\/[a-z0-9/_-]+$/);
  assert.match(method,/^(GET|POST)$/);
  const cpu=[],wall=[], outcomes={},seen=new Set();
  let serverErrors=0,missing=0;
  for (const row of records) {
    const worker=row.$workers;
    if (worker?.scriptVersion?.id!==version) continue;
    const request=worker.event?.request;
    if (request?.method!==method) continue;
    const requestUrl=new URL(request.url);
    if (requestUrl.origin!==origin || requestUrl.pathname!==route) continue;
    const requestId=row.$metadata?.requestId;
    if (requestId) {
      if (seen.has(requestId)) continue;
      seen.add(requestId);
    }
    const outcome=worker.outcome ?? "unknown";
    outcomes[outcome]=(outcomes[outcome] ?? 0)+1;
    if (worker.event?.response?.status>=500) serverErrors++;
    if (Number.isFinite(worker.cpuTimeMs) && worker.cpuTimeMs>=0) cpu.push(worker.cpuTimeMs);
    else missing++;
    if (Number.isFinite(worker.wallTimeMs) && worker.wallTimeMs>=0) wall.push(worker.wallTimeMs);
  }
  const percentile=(array,p)=>array.length ? [...array].sort((a,b)=>a-b)[Math.ceil(p*array.length)-1] : null;
  return {origin,version,route,method,count:cpu.length+missing,cpu_samples:cpu.length,missing_cpu:missing,
    cpu_ms:{p50:percentile(cpu,.5),p95:percentile(cpu,.95),max:percentile(cpu,1)},
    wall_ms:{p95:percentile(wall,.95)},outcomes,server_errors:serverErrors,free_cpu_limit_ms:10};
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const [file,origin,version,route,method] = process.argv.slice(2);
  const raw=(await readFile(file,"utf8")).trim();
  const records=raw.startsWith("[") ? JSON.parse(raw) : raw.split(/\r?\n/).filter(Boolean).map(line=>JSON.parse(line));
  console.log(JSON.stringify(summarize(records,{origin,version,route,method}),null,2));
}
