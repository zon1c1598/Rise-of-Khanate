import assert from "node:assert/strict";
import {createReadStream} from "node:fs";
import {createInterface} from "node:readline";
import {initialPosition,recompute} from "../src/inline-rules.mjs";

function equal(expected,actual,path) {
  if (expected === actual) return;
  if (typeof expected === "number" && typeof actual === "number" && !Number.isInteger(expected) &&
      !Number.isInteger(actual) && Math.abs(expected-actual)<1e-12) return;
  assert.ok(expected && actual && typeof expected==="object" && typeof actual==="object",path+": "+expected+" != "+actual);
  assert.deepEqual(Object.keys(expected).sort(),Object.keys(actual).sort(),path);
  for (const key of Object.keys(expected)) equal(expected[key],actual[key],path+"."+key);
}

const input = process.argv[2];
if (!input) throw Error("Usage: node check-compact-parity.mjs GODOT.ndjson");
const stats = {profiles:[],operations:{},buildings:{},lostCells:0,retakenCells:0,lostFortresses:0,retakenFortresses:0,uniqueFortresses:[]};
const forts = new Set();
let state, statsProfile, report;
for await (const line of createInterface({input:createReadStream(input),crlfDelay:Infinity})) {
  const expected = JSON.parse(line);
  if (Object.hasOwn(expected,"profile")) {
    state = initialPosition(expected.first_day,expected.world);
    equal(expected.state,state,"genesis");
    statsProfile = {id:expected.profile,operations:0,weeks:0};
    stats.profiles.push(statsProfile);
    report = null;
    continue;
  }
  const next = recompute(state,expected.intent,expected.event,expected.id);
  equal(expected.state,next.state,expected.id+".state");
  equal(expected.ledger,next.rows,expected.id+".ledger");
  for (const [key,value] of Object.entries(next.action)) equal(expected.action[key],value,expected.id+".action."+key);
  const kind = expected.intent.kind;
  statsProfile.operations++;
  stats.operations[kind] = (stats.operations[kind] ?? 0)+1;
  if (kind === "week_close") {
    statsProfile.weeks++;
    stats.lostCells += next.report.lost_cells.length;
    stats.lostFortresses += next.report.lost_fortresses.length;
    for (const [key,value] of Object.entries(next.report)) equal(expected.report[key],value,expected.id+".report."+key);
  } else if (kind === "capture") {
    stats.retakenCells += next.action.cells.filter(id=>state.lost.includes(id)).length;
    stats.retakenFortresses += next.report.returned_fortresses.length;
    equal(expected.report.returned_fortresses,[...report.returned_fortresses,...next.report.returned_fortresses],expected.id+".retaken");
  } else if (kind === "construction") {
    const {building,target_level} = expected.intent;
    stats.buildings[building] = Math.max(stats.buildings[building] ?? 0,target_level);
  }
  for (const id of Object.keys(next.state.first)) forts.add(id);
  state = next.state;
  report = expected.report;
}
stats.uniqueFortresses = [...forts].sort();
assert.ok(stats.profiles.reduce((sum,x)=>sum+x.operations,0)>=2000);
assert.equal(Object.keys(stats.buildings).length,6);
assert.equal(stats.uniqueFortresses.length,11);
console.log(JSON.stringify(stats,null,2));
