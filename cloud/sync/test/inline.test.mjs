import assert from "node:assert/strict";
import {execFileSync} from "node:child_process";
import {mkdtemp,readFile,rm} from "node:fs/promises";
import {tmpdir} from "node:os";
import {join} from "node:path";
import {fileURLToPath} from "node:url";
import {test} from "node:test";
import {build} from "esbuild";
import {Miniflare} from "miniflare";
import {checkTransition,project,recompute} from "../src/inline-rules.mjs";

const godot = process.env.ROK_GODOT;
const root = fileURLToPath(new URL("../../../",import.meta.url));

test("generated inline policy and topology match the checked-in game data", () => {
  execFileSync(process.execPath,["cloud/sync/tools/build-inline-rules.mjs","--check"],{cwd:root});
});

test("independent rules compare with Godot and reject altered operations", {skip:!godot && "Set ROK_GODOT to the Godot binary"}, async t => {
  const directory = await mkdtemp(join(tmpdir(),"rok-inline-"));
  t.after(() => rm(directory,{recursive:true,force:true}));
  const file = join(directory,"reference.json");
  execFileSync(godot,["--headless","--path",root,"--script","cloud/sync/test/rules_reference.gd","--",file],
    {cwd:root,timeout:60000});
  const states = JSON.parse(await readFile(file,"utf8"));
  for (const fixture of Object.values(states)) if (fixture.previous) assert.equal(checkTransition(fixture),true);
  const forged = structuredClone(states.capture);
  forged.candidate.campaign.resources.power++;
  assert.throws(() => checkTransition(forged),/state_mismatch/);
  forged.candidate.campaign.resources.power--;
  forged.candidate.weekly.actions.at(-1).cells[0] = "far-away";
  assert.throws(() => checkTransition(forged),/action_mismatch/);
  const weekly = structuredClone(states.week_close);
  weekly.candidate.weekly.snapshot.limits.hold++;
  assert.throws(() => checkTransition(weekly),/state_mismatch/);
  weekly.candidate.weekly.snapshot.limits.hold--;
  weekly.candidate.weekly.actions.at(-1).source_event = "different-synthetic-event";
  assert.throws(() => checkTransition(weekly),/action_mismatch/);
  const cap = project(states.tight_capture.previous);
  assert.throws(() => recompute(cap,{kind:"capture",quantity:3,use_logistics:true},null,"new"),/weekly_limit/);
  assert.throws(() => recompute(cap,{kind:"capture",quantity:6,use_logistics:true},null,"new"),/quantity/);
  assert.throws(() => checkTransition({...states.capture,previous:states.capture.candidate}),/duplicate/);
  const week = states.week_close;
  const prepared = project(week.previous);
  const invalidFlex = structuredClone(week.event);
  invalidFlex.rating.days[0].mode = "flex_neutral";
  invalidFlex.rating.days[2].mode = "flex_neutral";
  assert.throws(() => recompute(prepared,week.proposal.intent,invalidFlex,week.proposal.operation_id),/flex_limit/);
  assert.throws(() => recompute({...cap,resources:{gold:0,power:0,provisions:0,logistics:0}},
    {kind:"capture",quantity:1,use_logistics:false},null,"no-funds"),/funds/);

  const bundle = await build({stdin:{contents:`import {recompute} from "./src/inline-rules.mjs";
    export default { async fetch(request) {
      const {parent,intent,event,id} = await request.json();
      return Response.json(recompute(parent,intent,event,id));
    }}`,resolveDir:fileURLToPath(new URL("../",import.meta.url))},bundle:true,format:"esm",write:false});
  const worker = new Miniflare({modules:true,script:bundle.outputFiles[0].text,compatibilityDate:"2025-12-10"});
  t.after(() => worker.dispose());
  const response = await worker.dispatchFetch("http://local/",{method:"POST",body:JSON.stringify({
    parent:prepared,intent:week.proposal.intent,event:week.event,id:week.proposal.operation_id})});
  assert.equal(response.status,200);
  assert.deepEqual((await response.json()).state.resources,week.candidate.campaign.resources);
});
