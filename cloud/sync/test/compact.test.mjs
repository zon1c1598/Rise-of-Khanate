import assert from "node:assert/strict";
import {randomUUID} from "node:crypto";
import {readFile,readdir,writeFile} from "node:fs/promises";
import {fileURLToPath} from "node:url";
import test from "node:test";
import {build} from "esbuild";
import {Miniflare} from "miniflare";
import {canonical,digest} from "../src/http.mjs";
import {migrationStatements} from "../tools/local-workout.mjs";

const origin = "https://compact.invalid";
const digestToken = token => digest(token);
const HERE = new URL("../",import.meta.url);
const WEEK = "2025-01-06";
const NEXT = "2025-01-13";
const LAST = "2025-01-20";

async function testWorker(t) {
  const pair = await crypto.subtle.generateKey({name:"ECDSA",namedCurve:"P-256"},true,["sign","verify"]);
  const bundle = await build({entryPoints:[fileURLToPath(new URL("src/worker.mjs",HERE))],bundle:true,write:false,platform:"browser",format:"esm"});
  const mf = new Miniflare({modules:true,script:bundle.outputFiles[0].text,compatibilityDate:"2025-12-10",compatibilityFlags:["nodejs_compat"],
    d1Databases:["SYNC_DB","WITNESS_DB"],bindings:{
      SYNC_PROFILE:"synthetic",PUBLIC_ORIGIN:origin,CURSOR_SECRET:"synthetic-compact-cursor-"+randomUUID(),
      SIGNING_PRIVATE_JWK:JSON.stringify(await crypto.subtle.exportKey("jwk",pair.privateKey))
    }});
  t.after(()=>mf.dispose());
  const db = await mf.getD1Database("SYNC_DB"), witness = await mf.getD1Database("WITNESS_DB");
  for (const [destination,dir] of [[db,"migrations/"],[witness,"witness-migrations/"]]) {
    const root = new URL(dir,HERE);
    for (const file of (await readdir(root)).sort()) {
      const sql = await readFile(new URL(file,root),"utf8");
      await destination.batch(migrationStatements(sql).map(statement=>destination.prepare(statement)));
    }
  }
  async function token(role,account,epoch) {
    const device = randomUUID(), raw = Buffer.from(crypto.getRandomValues(new Uint8Array(32))).toString("base64url");
    await db.batch([
      db.prepare("INSERT OR IGNORE INTO accounts(account_id,epoch) VALUES (?,?)").bind(account,epoch),
      db.prepare("INSERT INTO devices VALUES (?,?,?,0)").bind(account,device,role),
      db.prepare("INSERT INTO access_tokens VALUES (?,?,?,?,?,?)").bind(await digestToken(raw),account,device,role,epoch,Date.now()+600000)
    ]);
    return {raw,device};
  }
  async function call(method,path,data,who,id = randomUUID()) {
    const headers = {"Idempotency-Key":id,"Authorization":"Bearer "+who.raw};
    const options = {method,headers};
    if (data !== undefined) {
      options.body = JSON.stringify(data);
      headers["content-type"] = "application/json";
    }
    const response = await mf.dispatchFetch(origin+path,options);
    return {status:response.status,data:await response.json()};
  }
  const account = randomUUID();
  const writer = await token("writer",account,1), phone = await token("publisher",account,1);
  return {db,witness,account,writer,phone,call,token,pair};
}

function expect(reply,status) {
  assert.equal(reply.status,status,JSON.stringify(reply.data));
  return reply.data;
}

const rated = (week,t=10000,revision=1) => ({contract_version:1,event_id:randomUUID(),week_start:week,
  timezone:"Asia/Almaty",revision,policy:"synthetic-82-v1",status:"rated",origin_check:"clear",rating:{
    days:Array.from({length:7},(_,i)=>({date:new Date(Date.parse(week)+i*86400000).toISOString().slice(0,10),mode:"ordinary",s_bp:t})),
    t_bp:t,valid_sets:{back:12,chest:12,legs:13,shoulders:6,biceps:4,triceps:5,abs:6},
    cardio_credited:true,nutrition_threshold_exceeded:false}});

test("two real D1 databases execute and restore compact campaigns without a Godot binding",async t=>{
  const {db,witness,account,writer,phone,call,token,pair} = await testWorker(t);
  const world = randomUUID();
  const fromWriter = (method,section,body,id) => call(method,"/v2/game/"+section,body,writer,id);
  const enrollment = {world_id:world,first_week:WEEK,writer_epoch:1};
  expect(await call("POST","/v2/game/enrollment",enrollment,phone),403);
  expect(await fromWriter("POST","enrollment",{...enrollment,resources:{power:999999}}),422);
  expect(await fromWriter("GET","head"),200);
  const genesisId = randomUUID();
  const genesis = expect(await fromWriter("POST","enrollment",enrollment,genesisId),200);
  assert.equal(genesis.receipt.sequence,0);
  assert.deepEqual(expect(await fromWriter("POST","enrollment",enrollment,genesisId),200),genesis);
  expect(await fromWriter("POST","enrollment",{...enrollment,first_week:NEXT},genesisId),409);
  const original = expect(await fromWriter("GET","head"),200);
  assert.equal(original.state.holdings.length,5);
  assert.equal(original.world_id,world);
  assert.equal(original.writer_epoch,1);
  const cmd = (head,intent,operationId = randomUUID(),revision) => ({world_id:world,writer_epoch:1,expected_head:head,
    operation_id:operationId,intent,...(revision ? {source_revision:revision} : {})});
  expect(await fromWriter("POST","operations",cmd(genesis.receipt.head,{kind:"capture",quantity:1,use_logistics:false})),422);

  const week = rated(WEEK);
  expect(await call("POST","/v1/source/weeks",week,phone),200);
  const weeklyInput = cmd(genesis.receipt.head,{kind:"week_close"},week.event_id,1);
  const weeklyKey = randomUUID();
  const settled = expect(await fromWriter("POST","operations",weeklyInput,weeklyKey),200);
  assert.equal(settled.record.source.event_id,week.event_id);
  assert.deepEqual(expect(await fromWriter("POST","operations",weeklyInput,weeklyKey),200),settled);
  expect(await fromWriter("POST","operations",weeklyInput),409);
  const cap = {kind:"capture",quantity:5,use_logistics:true};
  expect(await fromWriter("POST","operations",cmd(settled.receipt.head,{...cap,state:{power:5000}})),422);
  expect(await fromWriter("POST","operations",cmd(genesis.receipt.head,cap)),409);
  const raced = await Promise.all([1,2].map(()=>fromWriter("POST","operations",cmd(settled.receipt.head,cap))));
  const won = expect(raced.find(x=>x.status===200),200);
  assert.deepEqual(raced.map(x=>x.status).sort(),[200,409]);
  const captureState = expect(await fromWriter("GET","head"),200);
  assert.equal(captureState.state.holdings.length,10);
  assert.equal(captureState.state.limits.remaining,15);
  assert.equal(captureState.state.first.kz_pvl_atameken.reward_keys.length,1);
  expect(await fromWriter("POST","operations",cmd(won.receipt.head,cap,won.receipt.operation_id)),409);

  const building = {kind:"construction",city_id:"kz_pvl_pavlodar",building:"farm",target_level:1};
  const farm = expect(await fromWriter("POST","operations",cmd(won.receipt.head,building)),200);
  const convoy = expect(await fromWriter("POST","operations",cmd(farm.receipt.head,{kind:"convoy"})),200);
  expect(await fromWriter("POST","operations",cmd(convoy.receipt.head,{kind:"convoy"})),422);
  const adverse = rated(NEXT,-10000);
  expect(await call("POST","/v1/source/weeks",adverse,phone),200);
  const lost = expect(await fromWriter("POST","operations",cmd(convoy.receipt.head,{kind:"week_close"},adverse.event_id,1)),200);
  assert.ok(expect(await fromWriter("GET","head"),200).state.holdings.length < 10);

  // Quota interruption happens after primary reservation and before any signed archive publication.
  const beforeQuota = (await witness.prepare("SELECT octets FROM compact_witness_size").first()).octets;
  await witness.prepare("UPDATE compact_witness_size SET octets=400000000").run();
  const positive = rated(LAST);
  expect(await call("POST","/v1/source/weeks",positive,phone),200);
  const pending = cmd(lost.receipt.head,{kind:"week_close"},positive.event_id,1), pendingKey = randomUUID();
  expect(await fromWriter("POST","operations",pending,pendingKey),503);
  assert.equal(expect(await fromWriter("GET","head"),200).status,"pending_witness");
  await witness.prepare("UPDATE compact_witness_size SET octets=?").bind(beforeQuota).run();
  const recovered = expect(await fromWriter("POST","recover",{}),200);
  assert.equal(recovered.receipt.operation_id,positive.event_id);
  assert.deepEqual(expect(await fromWriter("POST","operations",pending,pendingKey),200),recovered);

  const retake = expect(await fromWriter("POST","operations",cmd(recovered.receipt.head,cap)),200);
  const restored = expect(await fromWriter("GET","head"),200);
  const done = restored.state;
  const signed = expect(await fromWriter("GET","history?after=-1&limit=8"),200).items;
  const tail = expect(await fromWriter("GET","history?after="+signed.at(-1).receipt.sequence),200).items;
  for (const row of [...signed,...tail]) {
    const {signature,...fields} = row.receipt;
    assert.equal(await digest(row.record_json),fields.record_sha256);
    assert.ok(await crypto.subtle.verify({name:"ECDSA",hash:"SHA-256"},pair.publicKey,Buffer.from(signature,"base64url"),
      new TextEncoder().encode(canonical(fields))));
  }
  if (process.env.ROK_COMPACT_TRANSCRIPT) {
    await writeFile(process.env.ROK_COMPACT_TRANSCRIPT,JSON.stringify({items:[...signed,...tail],state_json:restored.state_json}));
  }

  // A forged primary state blocks gameplay. No state is accepted from an HTTP writer.
  const beforeCorruption = (await db.prepare("SELECT state_json FROM compact_heads").first()).state_json;
  await db.prepare("UPDATE compact_heads SET state_json='{}'").run();
  expect(await fromWriter("GET","head"),503);
  await db.prepare("UPDATE compact_heads SET state_json=?").bind(beforeCorruption).run();

  // Losing primary data forces a bounded replay through the independent index.
  await db.batch([db.prepare("DELETE FROM compact_heads"),db.prepare("DELETE FROM compact_records")]);
  assert.equal(expect(await fromWriter("GET","head"),200).status,"recovery_hold");
  const corrupt = await witness.prepare("SELECT record_json FROM compact_witness_records WHERE seq=0").first();
  await witness.prepare("UPDATE compact_witness_records SET record_json='{}' WHERE seq=0").run();
  expect(await fromWriter("POST","recover",{}),503);
  assert.equal((await db.prepare("SELECT count(*) n FROM compact_heads").first()).n,0);
  await witness.prepare("UPDATE compact_witness_records SET record_json=? WHERE seq=0").bind(corrupt.record_json).run();
  for (let seq=0; seq<=retake.receipt.sequence; seq++) {
    const step = expect(await fromWriter("POST","recover",{}),200);
    assert.equal(step.receipt.sequence,seq);
  }
  assert.deepEqual(expect(await fromWriter("GET","head"),200).state,done);
  const other = await token("writer",randomUUID(),1);
  assert.deepEqual(expect(await call("GET","/v2/game/history",undefined,other),200).items,[]);
  expect(await fromWriter("POST","recover",{}),200);
  await db.prepare("UPDATE devices SET revoked=1 WHERE account_id=? AND device_id=?").bind(account,writer.device).run();
  expect(await fromWriter("POST","operations",cmd(retake.receipt.head,cap)),401);
});
