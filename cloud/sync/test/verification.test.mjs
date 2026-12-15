import assert from "node:assert/strict";
import {createHash,randomUUID} from "node:crypto";
import {startWorkoutWorker} from "../tools/local-workout.mjs";
import {execFile} from "node:child_process";
import {mkdtemp, readFile, rm} from "node:fs/promises";
import {tmpdir} from "node:os";
import {join} from "node:path";
import {test} from "node:test";
import {fileURLToPath} from "node:url";
import {promisify} from "node:util";
import {godotVerifier} from "../tools/verifier-service.mjs";

test("independent Godot evaluator matches normal campaign and rejects modified v6", async t=>{
  const dir = await mkdtemp(join(tmpdir(),"rok871-reference-"));
  t.after(()=>rm(dir,{recursive:true,force:true}));
  const project = fileURLToPath(new URL("../../../",import.meta.url));
  const output = join(dir,"reference.json");
  const env = {...process.env,XDG_DATA_HOME:dir};
  const binary = process.env.ROK_GODOT ?? "godot";
  const fixture = await promisify(execFile)(binary,["--headless","--path",project,"--script",
    "res://cloud/sync/test/rules_reference.gd","--",output],{env,timeout:30000});
  assert.doesNotMatch(fixture.stderr,/SCRIPT ERROR|ERROR:/);
  const original = JSON.parse(await readFile(output,"utf8"));
  const verifier = godotVerifier(binary);
  async function request(sample,expected){
    const response=await verifier(new Request("https://verifier.internal/replay",{method:"POST",body:JSON.stringify(sample)}));
    assert.equal(response.status,200);
    assert.deepEqual(await response.json(),{valid:expected});
  }
  for (const [id,sample] of Object.entries(original)) await t.test("valid "+id,()=>request(sample,true));
  const mutations = {
    "forged resources": ["week_close", p => p.candidate.campaign.resources.gold += 1],
    "forged territorial ceiling": ["week_close",p=>p.candidate.weekly.snapshot.limits.hold=160],
    "forged quota": ["week_close",p=>p.candidate.weekly.snapshot.limits.remaining+=1],
    "wrong source": ["week_close",p=>p.event.rating.t_bp=10000],
    "illegal capture": ["capture",p=>p.candidate.weekly.actions.at(-1).cells=["unowned-nonfrontier"]],
    "over weekly allowance": ["tight_capture",p=>{p.proposal.intent.quantity=3;p.candidate.weekly.actions.at(-1).quantity=3;}],
    "over batch maximum": ["capture",p=>{p.proposal.intent.quantity=20;p.candidate.weekly.actions.at(-1).quantity=20;}],
    "forged holdings": ["capture",p=>p.candidate.campaign.holdings.push("unknown-cell")],
    "substituted earlier checkpoint": ["capture",p=>p.previous=original.genesis.candidate],
    "forged building": ["construction",p=>p.candidate.weekly.actions.at(-1).target_level=5],
    "forged convoy cost": ["convoy",p=>p.candidate.campaign.resources.gold+=1],
  };
  for (const [id,[key,mutate]] of Object.entries(mutations)) {
    const sample=structuredClone(original[key]);mutate(sample);
    await t.test(id,()=>request(sample,false));
  }
  await t.test("actual Worker uses the independent evaluator before committing a week",async()=>{
    const origin = "http://localhost:48184";
    const backend = await startWorkoutWorker({origin,port:0,witnessD1:true});
    try {
      const world = original.genesis.candidate.world_id;
      const week = original.week_close.event.week_start;
      const sha = data=>createHash("sha256").update(data).digest("hex");
      const nonce = ()=>({"Idempotency-Key":randomUUID()});
      const auth = token=>({Authorization:"Bearer "+token});
      async function send(method,path,input,headers,status) {
        const init={method,headers:{...headers}};
        if (input !== undefined) {
          init.body = typeof input === "string" ? input : JSON.stringify(input);
          init.headers["Content-Type"] = typeof input === "string" ? "application/octet-stream" : "application/json";
        }
        const result=await backend.dispatch(origin+path,init);
        const data=await result.json();
        assert.equal(result.status,status,JSON.stringify(data));
        return {data,headers:result.headers};
      }
      const phone=await send("POST","/v1/test/phone-session",undefined,auth(backend.bootstrap),201);
      const phoneHeaders={cookie:phone.headers.get("set-cookie").split(";")[0],origin,"X-CSRF-Token":phone.data.csrf};
      const publisher=auth((await send("POST","/v1/source/session",{device_id:randomUUID()},phoneHeaders,200)).data.access_token);
      const pair=(await send("POST","/v1/pairing",{device_label:"verifier test"},{},201)).data;
      await send("POST","/v1/pairing/decision",{user_code:pair.user_code,approve:true,world_id:world},phoneHeaders,200);
      const writer=auth((await send("POST","/v1/pairing/token",{device_code:pair.device_code},{},200)).data.access_token);
      const genesis=(await send("POST","/v1/game/enrollment",{world_id:world,first_week:week},{...writer,...nonce()},200)).data.genesis_id;
      async function upload(document) {
        const payload=JSON.stringify(document), file=JSON.stringify({payload,sha256:sha(payload)});
        const hash=sha(file), octets=Buffer.byteLength(file);
        const manifest={save_version:6,world_id:world,sha256:hash,octets,parts:[{index:0,octets,sha256:hash}]};
        const id=(await send("POST","/v1/game/checkpoints",manifest,{...writer,...nonce()},201)).data.checkpoint_id;
        await send("PUT","/v1/game/checkpoints/"+id+"/parts/0",file,{...writer,"X-Chunk-SHA256":hash},200);
        await send("POST","/v1/game/checkpoints/"+id+"/verify",undefined,{...writer,...nonce()},200);
        return {checkpoint_id:id,checkpoint_sha256:hash};
      }
      const start=await upload(original.genesis.candidate);
      const head=(await send("POST","/v1/game/enrollment/complete",{genesis_id:genesis,checkpoint_id:start.checkpoint_id},
        {...writer,...nonce()},200)).data;
      await send("POST","/v1/source/weeks",original.week_close.event,{...publisher,...nonce()},200);
      const forged=structuredClone(original.week_close.candidate);
      forged.campaign.resources.gold+=1;
      const input={...original.week_close.proposal,world_id:world,expected_head:genesis,
        writer_epoch:head.writer_epoch,week_start:week,revision:1};
      await send("POST","/v1/game/commits",{...input,...await upload(forged)},{...writer,...nonce()},422);
      assert.equal((await backend.db.prepare("SELECT count(*) n FROM settled_weeks").first()).n,0);
      const oldClose = (await send("POST","/v1/game/commits",{...input,...await upload(original.week_close.candidate)},
        {...writer,...nonce()},200)).data.receipt;
      assert.equal((await backend.db.prepare("SELECT count(*) n FROM settled_weeks").first()).n,1);
      const oldCapture = (await send("POST","/v1/game/commits",{...original.capture.proposal,world_id:world,expected_head:oldClose.commit_id,
        writer_epoch:head.writer_epoch,week_start:week,...await upload(original.capture.candidate)},{...writer,...nonce()},200)).data.receipt;
      const migration = {world_id:world,writer_epoch:head.writer_epoch,legacy_head:oldCapture.commit_id};
      await send("POST","/v2/game/migration",{...migration,genesis_id:genesis},{...writer,...nonce()},200);
      await send("POST","/v2/game/migration",{...migration,intent:{kind:"convoy"}},{...writer,...nonce()},409);
      const blocked = (await send("GET","/v2/game/head",undefined,writer,200)).data;
      assert.equal(blocked.status,"migrating");
      await send("POST","/v1/game/commits",input,{...writer,...nonce()},409);
      await send("POST","/v2/game/migration",{...migration,intent:{kind:"week_close"}},{...writer,...nonce()},200);
      await send("POST","/v2/game/migration",{...migration,intent:{...original.capture.proposal.intent,quantity:4}},
        {...writer,...nonce()},422);
      await send("POST","/v2/game/migration",{...migration,intent:original.capture.proposal.intent},{...writer,...nonce()},200);
      const compact = (await send("GET","/v2/game/head",undefined,writer,200)).data;
      assert.equal(compact.status,"ready");
      assert.deepEqual(compact.state.resources,original.capture.candidate.campaign.resources);
      const captured = (await send("POST","/v2/game/operations",{world_id:world,writer_epoch:head.writer_epoch,
        expected_head:compact.receipt.head,operation_id:randomUUID(),intent:{kind:"capture",quantity:2,use_logistics:true}},
        {...writer,...nonce()},200)).data;
      assert.equal(captured.record.action.cells.length,2);
    } finally { await backend.close(); }
  });
});
