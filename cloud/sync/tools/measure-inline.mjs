import {createReadStream,readFileSync} from "node:fs";
import {createInterface} from "node:readline";
import {createHash} from "node:crypto";
import {gzipSync} from "node:zlib";
import {performance} from "node:perf_hooks";
import assert from "node:assert/strict";
import {checkTransition,project,recompute} from "../src/inline-rules.mjs";

const [path,wasmPath] = process.argv.slice(2);
if (!path || !process.threadCpuUsage) throw Error("Usage (Node 24+): node measure-inline.mjs REFERENCE.ndjson [rated-limit.wasm]");
const hash = value => createHash("sha256").update(value).digest("hex");
const format = value => Math.round(value*10000)/10000;
const percentile = (sorted,p) => sorted[Math.ceil(p*sorted.length)-1];
function measure(fn, iterations, batch = 1) {
  for (let i=0; i<Math.min(10,iterations); i++) fn();
  const cpu = [], wall = [];
  for (let i=0; i<iterations; i++) {
    const start = process.threadCpuUsage(), wallStart = performance.now();
    for (let j=0;j<batch;j++) fn();
    const used = process.threadCpuUsage(start);
    cpu.push((used.user+used.system)/1000/batch);
    wall.push((performance.now()-wallStart)/batch);
  }
  cpu.sort((a,b)=>a-b);
  wall.sort((a,b)=>a-b);
  return {iterations,batch,cpuP50ms:format(percentile(cpu,.5)),cpuP95ms:format(percentile(cpu,.95)),
    wallP50ms:format(percentile(wall,.5)),wallP95ms:format(percentile(wall,.95))};
}
function jsLimit(input) {
  const ratio = Math.max(0,Math.min(1,input/.9));
  const value = 5+155*ratio*ratio, rounded=Math.round(value);
  return Math.abs(value-rounded)<=1e-9 ? rounded : Math.floor(value);
}

const requested = new Set([52,156,260,520]);
const unique = new Map();
const horizons = [];
const covered = {operations:0,kinds:{},buildingLevels:{}};
let previousGeneration = 0, naiveRaw = 0, archiveBound = 0;
for await (const line of createInterface({input:createReadStream(path),crlfDelay:Infinity})) {
  const packet = JSON.parse(line);
  checkTransition(packet);
  covered.operations++;
  const kind = packet.proposal.kind;
  covered.kinds[kind] = 1+(covered.kinds[kind] ?? 0);
  if (kind === "construction") {
    const {building,target_level} = packet.proposal.intent;
    covered.buildingLevels[building] = Math.max(covered.buildingLevels[building] ?? 0,target_level);
  }
  const payload = JSON.stringify(packet.candidate);
  const encoded = Buffer.from(JSON.stringify({payload,sha256:hash(payload)}));
  let gzipped = 0, parts = 0;
  for (let i=0; i<encoded.length; i+=262144) {
    const part = encoded.subarray(i,i+262144);
    const size = Math.min(gzipSync(part).length,part.length);
    unique.set(hash(part),size);
    gzipped += size;
    parts++;
  }
  const generation = packet.candidate.generation;
  const interval = generation-previousGeneration;
  naiveRaw += interval*encoded.length;
  // Allow 4 KiB per signed receipt, registry row, manifest and storage overhead plus 128 B per block.
  archiveBound += interval*(gzipped+4096+128*parts);
  previousGeneration = generation;
  const week = packet.candidate.weekly.snapshot.last_week;
  if (kind !== "week_close" || !requested.has(week)) continue;
  const parent = project(packet.previous);
  const parse = () => {
    const outer = JSON.parse(encoded.toString("utf8"));
    assert.equal(hash(outer.payload),outer.sha256);
    return JSON.parse(outer.payload);
  };
  horizons.push({week,generation,encodedBytes:encoded.length,gzippedPartsBytes:gzipped,parts,
    holdings:parent.holdings.length,ledgerRows:packet.candidate.campaign.economy.ledger.length,
    forecastNoReuseD1OldBytes:naiveRaw,forecastNoReuseArchiveBytes:archiveBound,
    sampledUniqueCompressedBytes:[...unique.values()].reduce((sum,n)=>sum+n,0),
    compactRules:measure(()=>recompute(parent,packet.proposal.intent,packet.event,packet.proposal.operation_id),50,64),
    rulesThroughV6Objects:measure(()=>checkTransition(packet),50,32),
    decodeAndHashOneV6:measure(parse,30),
    compressParts:measure(()=>{for (let offset=0;offset<encoded.length;offset+=262144) gzipSync(encoded.subarray(offset,offset+262144));},8)});
}
assert.equal(horizons.length,requested.size,"Missing sampled horizons");
const micro = {};
if (wasmPath) {
  const {instance} = await WebAssembly.instantiate(readFileSync(wasmPath));
  const wasm = instance.exports.rated_limit;
  const inputs = Float64Array.from({length:10000},(_,i) => (i-1000)/9000);
  for (const input of inputs) assert.equal(jsLimit(input),wasm(input));
  let sentinel = 0;
  const run = fn => () => {
    let total = 0;
    for (const value of inputs) total += fn(value);
    sentinel = total;
  };
  micro.javascriptK10000 = measure(run(jsLimit),40,24);
  micro.wasmK10000 = measure(run(wasm),40,24);
  micro.sentinel = sentinel;
}
console.log(JSON.stringify({node:process.version,kind:"thread CPU from OS; not Cloudflare billing CPU",
  platform:process.platform,architecture:process.arch,coverage:covered,horizons,micro,maxRssKiB:process.resourceUsage().maxRSS},null,2));
