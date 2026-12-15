import {expireTemporary} from "../src/limits.mjs";
import assert from "node:assert/strict";
import {randomUUID, webcrypto, createHash} from "node:crypto";
import {readFile} from "node:fs/promises";
import test from "node:test";
import {fileURLToPath} from "node:url";
import {build} from "esbuild";
import {Miniflare} from "miniflare";
import {closesAt} from "../src/http.mjs";
import {verifyWeek} from "../src/weeks.mjs";
import {afterDelivery} from "../src/outbox.mjs";
import {migrationStatements} from "../tools/local-workout.mjs";

const HERE = new URL("../",import.meta.url);
const ORIGIN = "https://sync.invalid";
const BOOT = "test-only-" + randomUUID();
const ACCOUNT = randomUUID();
const WORLD = randomUUID();
const SOURCE = randomUUID();
const SHA = value => createHash("sha256").update(value).digest("hex");
const WEEK = "2025-01-06";
const NEXT = "2025-01-13";
const LATER = "2025-01-20";

function scored(week, revision = 1) {
  return {contract_version:1,event_id:randomUUID(),week_start:week,timezone:"Asia/Almaty",revision,
    policy:"synthetic-82-v1",status:"rated",origin_check:"clear",rating:{
      days:Array.from({length:7},(_,index)=>({date:new Date(Date.parse(week)+index*86400000).toISOString().slice(0,10),
        mode:"ordinary",s_bp:8000})),t_bp:6000,valid_sets:{back:12,chest:12,legs:13,shoulders:6,biceps:4,triceps:5,abs:6},
      cardio_credited:true,nutrition_threshold_exceeded:false
    }};
}

function checkpoint(actions) {
  const weeks = actions.filter(action=>action.kind==="week_close").length;
  const payload = JSON.stringify({save_version:6,world_id:WORLD,
    campaign:{campaign_id:WORLD,operation_ids:Object.fromEntries(actions.map(row=>[row.id,true]))},
    weekly:{version:1,monday:WEEK,actions,archive:Array.from({length:weeks},(_,i)=>({week:i+1})),snapshot:{last_week:weeks}}});
  const file = Buffer.from(JSON.stringify({sha256:SHA(payload),payload}));
  const split = Math.floor(file.length / 2);
  const parts = [file.subarray(0,split),file.subarray(split)];
  return {file,parts,manifest:{save_version:6,world_id:WORLD,sha256:SHA(file),octets:file.length,
    parts:parts.map((part,index)=>({index,octets:part.length,sha256:SHA(part)}))}};
}

test("Almaty named-zone boundary, invalid weeks, and durable outbox retry decisions",()=>{
  assert.equal(new Date(closesAt("2024-02-19")).toISOString(),"2024-02-25T18:00:00.000Z");
  assert.equal(new Date(closesAt("2024-02-26")).toISOString(),"2024-03-03T19:00:00.000Z");
  assert.equal(new Date(closesAt(WEEK)).toISOString(),"2025-01-12T19:00:00.000Z");
  assert.throws(()=>verifyWeek(scored(WEEK),closesAt(WEEK)-1),{code:"week_still_open"});
  assert.equal(verifyWeek(scored(WEEK),closesAt(WEEK)),closesAt(WEEK));
  const bad = scored(WEEK);
  bad.rating.days.reverse();
  assert.throws(()=>verifyWeek(bad),{code:"day_order"});
  const raw = scored(WEEK);
  raw.rating.days[0].calories = 2100;
  assert.throws(()=>verifyWeek(raw),{code:"invalid_fields"});
  const queued = {id:randomUUID(),attempts:0,payload:JSON.stringify(scored(WEEK))};
  const lost = afterDelivery(queued,{status:0},10);
  assert.equal(lost.id,queued.id);
  assert.equal(lost.payload,queued.payload);
  assert.equal(lost.nextAt,2010);
  assert.equal(afterDelivery(lost,{status:429,retryAfterSeconds:30},2010).nextAt,32010);
  assert.equal(afterDelivery(lost,{status:409},2010).state,"review");
  assert.equal(afterDelivery(lost,{status:200},2010).state,"delivered");
});

for (const witnessD1 of [false,true]) {
test("Worker HTTP integration against local Miniflare "+(witnessD1 ? "two D1 databases" : "D1 and R2"),async t=>{
  const [bundle,keyPair] = await Promise.all([
    build({entryPoints:[fileURLToPath(new URL("src/worker.mjs",HERE))],bundle:true,write:false,
      platform:"browser",format:"esm",target:"es2022"}),
    webcrypto.subtle.generateKey({name:"ECDSA",namedCurve:"P-256"},true,["sign","verify"])
  ]);
  const privateJwk = await webcrypto.subtle.exportKey("jwk",keyPair.privateKey);
  const bindings = {SYNC_PROFILE:"synthetic",PUBLIC_ORIGIN:ORIGIN,BOOTSTRAP_TOKEN:BOOT,BOOTSTRAP_ACCOUNT:ACCOUNT,
    CURSOR_SECRET:"test-only-" + randomUUID(),SIGNING_PRIVATE_JWK:JSON.stringify(privateJwk)};
  let rulesVerdict = true;
  const mf = new Miniflare({modules:true,script:bundle.outputFiles[0].text,compatibilityDate:"2025-12-10",
    compatibilityFlags:["nodejs_compat"],bindings,serviceBindings:{VERIFIER:()=>Response.json({valid:rulesVerdict})},d1Databases:witnessD1 ? ["SYNC_DB","WITNESS_DB"] : ["SYNC_DB"],r2Buckets:witnessD1 ? [] : ["WITNESS"]});
  t.after(()=>mf.dispose());
  const db = await mf.getD1Database("SYNC_DB");
  for (const name of ["0001_contract.sql","0002_backend.sql", "0003_security.sql", "0004_checkpoint_cache.sql", "0005_compact_protocol.sql", "0006_passkey_auth.sql", "0007_deployment_control.sql"]) {
    const sql = await readFile(new URL("migrations/"+name,HERE),"utf8");
    await db.batch(migrationStatements(sql).map(row=>db.prepare(row)));
  }
  const witness = witnessD1 ? await mf.getD1Database("WITNESS_DB") : await mf.getR2Bucket("WITNESS");
  if (witnessD1) {
    const sql = await readFile(new URL("witness-migrations/0001_objects.sql",HERE),"utf8");
    await witness.batch(migrationStatements(sql).map(row=>witness.prepare(row)));
  }
  async function overwriteArchive(path,value) {
    if (witnessD1) {
      const content = typeof value === "string" ? new TextEncoder().encode(value) : new Uint8Array(value);
      await witness.prepare("INSERT INTO witness_objects VALUES (?,?,?,?) ON CONFLICT(object_key) "+
        "DO UPDATE SET etag=excluded.etag,metadata=excluded.metadata,data=excluded.data").bind(
        path,SHA(content),"{}",content.buffer).run();
    } else await witness.put(path,value);
  }
  async function call(method,path,input,headers = {}) {
    const init = {method,headers:{...headers}};
    if (input !== undefined) {
      init.body = Buffer.isBuffer(input) ? input : JSON.stringify(input);
      init.headers["content-type"] = Buffer.isBuffer(input) ? "application/octet-stream" : "application/json";
    }
    const response = await mf.dispatchFetch(ORIGIN+path,init);
    const type = response.headers.get("content-type") ?? "";
    const data = type.includes("json") ? await response.json() : type.startsWith("text/html") ?
      await response.text() : Buffer.from(await response.arrayBuffer());
    return {status:response.status,data,headers:response.headers};
  }
  const requestId = id=>({"Idempotency-Key":id ?? randomUUID()});
  const bearer = token=>({Authorization:"Bearer "+token});
  const expect = (result,status) => { assert.equal(result.status,status,JSON.stringify(result.data)); return result.data; };
  let phone, publisher, writer, refresh, genesis, genesisPoint, firstPoint, firstOperation, firstReceipt, queueItem, laterItem;
  const committedActions = [];

  async function pair() {
    const challenge = expect(await call("POST","/v1/pairing",{device_label:"Synthetic PC"}),201);
    assert.match(challenge.qr_svg,/^<svg/);
    assert.ok(!challenge.verification_uri_complete.includes(challenge.device_code));
    assert.equal(expect(await call("POST","/v1/pairing/decision",{user_code:challenge.user_code,approve:true,world_id:WORLD},phone),200).status,"approved");
    const tokens = expect(await call("POST","/v1/pairing/token",{device_code:challenge.device_code}),200);
    assert.equal(tokens.status,"approved");
    const connection = expect(await call("GET","/v1/source/connection",undefined,phone),200);
    assert.equal(connection.writer.label,"Synthetic PC");
    assert.equal(connection.account_id,ACCOUNT);
    expect(await call("GET","/v1/source/connection",undefined,bearer(tokens.access_token)),401);
    assert.equal(expect(await call("POST","/v1/pairing/token",{device_code:challenge.device_code}),200).status,"expired_token");
    return tokens;
  }

  async function stage(fixture, corrupt = false) {
    const {checkpoint_id:id}=expect(await call("POST","/v1/game/checkpoints",fixture.manifest,{...writer,...requestId()}),201);
    if (corrupt) expect(await call("POST","/v1/game/checkpoints/"+id+"/verify",undefined,{...writer,...requestId()}),409);
    for (const [index,part] of fixture.parts.entries()) {
      const path="/v1/game/checkpoints/"+id+"/parts/"+index;
      const headers={...writer,"X-Chunk-SHA256":SHA(part)};
      if (corrupt) {
        const changed=Buffer.from(part);
        changed[0]^=1;
        expect(await call("PUT",path,changed,headers),422);
      }
      expect(await call("PUT",path,part,headers),200);
      expect(await call("PUT",path,part,headers),200);
    }
    expect(await call("POST","/v1/game/checkpoints/"+id+"/verify",undefined,{...writer,...requestId()}),200);
    return id;
  }

  function commitInput(parent, week, operation, point, epoch=1, revision=1) {
    return {world_id:WORLD,expected_head:parent,writer_epoch:epoch,operation_id:operation.id,kind:operation.kind,
      week_start:week,revision,checkpoint_id:point.id,checkpoint_sha256:point.manifest.sha256,intent:{kind:operation.kind}};
  }

  await t.test("phone authentication, CSRF, QR, one-use exchange and separate scopes",async()=>{
    expect(await call("POST","/v1/test/phone-session",undefined,bearer("incorrect")),401);
    const login = await call("POST","/v1/test/phone-session",undefined,bearer(BOOT));
    const result = expect(login,201);
    const cookie = login.headers.get("set-cookie");
    assert.match(cookie,/Secure; HttpOnly; SameSite=Strict/);
    phone = {Cookie:cookie.split(";")[0],Origin:ORIGIN,"X-CSRF-Token":result.csrf};
    expect(await call("POST","/v1/source/session",{device_id:SOURCE},{...phone,Origin:"https://foreign.invalid"}),403);
    publisher = bearer(expect(await call("POST","/v1/source/session",{device_id:SOURCE},phone),200).access_token);
    const challenge=expect(await call("POST","/v1/pairing",{device_label:'<script>synthetic</script>'}),201);
    const page=expect(await call("GET","/pair?user_code="+challenge.user_code,undefined,phone),200);
    assert.ok(page.includes("&lt;script&gt;"));
    assert.equal(expect(await call("POST","/v1/pairing/token",{device_code:challenge.device_code}),200).status,"authorization_pending");
    assert.equal(expect(await call("POST","/v1/pairing/token",{device_code:challenge.device_code}),200).status,"slow_down");
    expect(await call("POST","/v1/pairing/decision",{user_code:challenge.user_code,approve:false},phone),200);
    assert.equal(expect(await call("POST","/v1/pairing/token",{device_code:challenge.device_code}),200).status,"access_denied");
    const tokens=await pair();
    writer=bearer(tokens.access_token); refresh=tokens.refresh_token;
    expect(await call("GET","/v1/game/weeks",undefined,publisher),403);
    expect(await call("POST","/v1/source/weeks",scored(WEEK),{...writer,...requestId()}),403);
  });

  await t.test("offline retry, changed request body, ordered pagination and pending late revision",async()=>{
    const rated=scored(WEEK);
    queueItem={id:randomUUID(),payload:rated};
    const accepted=expect(await call("POST","/v1/source/weeks",rated,{...publisher,...requestId(queueItem.id)}),200);
    assert.deepEqual(expect(await call("POST","/v1/source/weeks",rated,{...publisher,...requestId(queueItem.id)}),200),accepted);
    expect(await call("POST","/v1/source/weeks",{...rated,event_id:randomUUID()},{...publisher,...requestId(queueItem.id)}),409);
    expect(await call("POST","/v1/source/weeks",scored(NEXT,2),{...publisher,...requestId()}),409);
    const pending={...scored(NEXT),status:"pending",reason:"coverage"};
    delete pending.rating;
    expect(await call("POST","/v1/source/weeks",pending,{...publisher,...requestId()}),200);
    laterItem=scored(LATER);
    expect(await call("POST","/v1/source/weeks",laterItem,{...publisher,...requestId()}),200);
    const page=expect(await call("GET","/v1/game/weeks?limit=1",undefined,writer),200);
    assert.deepEqual(page.items.map(item=>item.result.event_id),[rated.event_id]);
    const tail=expect(await call("GET","/v1/game/weeks?cursor="+page.next_cursor,undefined,writer),200);
    assert.deepEqual(tail.items.map(item=>item.result.status),["pending","rated"]);
    expect(await call("GET","/v1/game/weeks?cursor=1."+"0".repeat(64),undefined,writer),422);
  });

  await t.test("world binding, v6 chunks, genesis witness, concurrent week and stale saves",async()=>{
    expect(await call("POST","/v1/game/enrollment",{world_id:randomUUID(),first_week:WEEK},{...writer,...requestId()}),409);
    genesis=expect(await call("POST","/v1/game/enrollment",{world_id:WORLD,first_week:WEEK},{...writer,...requestId()}),200).genesis_id;
    const empty=checkpoint([]);
    genesisPoint=await stage(empty,true);
    const head=expect(await call("POST","/v1/game/enrollment/complete",{genesis_id:genesis,checkpoint_id:genesisPoint},{...writer,...requestId()}),200);
    assert.equal(head.witnessed_head,genesis);
    assert.equal(head.status,"ready");
    firstOperation={id:randomUUID(),kind:"week_close",status:"active",monday:WEEK,week:1,synthetic:true};
    const fixture=checkpoint([firstOperation]);
    firstPoint={id:await stage(fixture),...fixture};
    const input=commitInput(genesis,WEEK,firstOperation,firstPoint);
    rulesVerdict=false;
    expect(await call("POST","/v1/game/commits",input,{...writer,...requestId()}),422);
    assert.equal((await db.prepare("SELECT count(*) n FROM settled_weeks").first()).n,0);
    rulesVerdict=true;
    const id=randomUUID();
    const results=await Promise.all([id,randomUUID()].map(key=>call("POST","/v1/game/commits",input,{...writer,...requestId(key)})));
    assert.deepEqual(results.map(result=>result.status).sort((a,b)=>a-b),[200,409],JSON.stringify(results));
    const index=results.findIndex(result=>result.status===200);
    firstReceipt=expect(results[index],200).receipt;
    committedActions.push(firstOperation);
    const retry=expect(await call("POST","/v1/game/commits",input,{...writer,...requestId(firstReceipt.request_id)}),200);
    assert.deepEqual(retry.receipt,firstReceipt);
    assert.deepEqual(expect(await call("GET","/v1/game/commits/by-request/"+firstReceipt.request_id,undefined,writer),200),retry);
    expect(await call("POST","/v1/game/commits",{...input,expected_head:firstReceipt.commit_id},
      {...writer,...requestId(firstReceipt.request_id)}),409);
    expect(await call("POST","/v1/game/commits",input,{...writer,...requestId()}),409);
    const recovered=expect(await call("GET","/v1/game/checkpoints/"+firstPoint.id,undefined,writer),200);
    assert.equal(recovered.sha256,fixture.manifest.sha256);
    const bytes=await Promise.all(fixture.parts.map((_,i)=>call("GET","/v1/game/checkpoints/"+firstPoint.id+"/parts/"+i,undefined,writer)));
    assert.deepEqual(Buffer.concat(bytes.map(data=>expect(data,200))),fixture.file);
    assert.equal((await db.prepare("SELECT count(*) n FROM checkpoint_chunks WHERE checkpoint_id!=?")
      .bind(firstPoint.id).first()).n,0);
    const path = "blocks-v1/"+ACCOUNT+"/"+fixture.manifest.parts[0].sha256;
    if (witnessD1) {
      const archived = await witness.prepare("SELECT length(data) octets,metadata FROM witness_objects WHERE object_key=?").bind(path).first();
      assert.equal(JSON.parse(archived.metadata).codec,"gzip");
      assert.ok(archived.octets < fixture.parts[0].length);
    } else {
      const archived = await witness.head(path);
      assert.equal(archived.customMetadata.codec,"gzip");
      assert.ok(archived.size < fixture.parts[0].length);
    }
    const {signature,...fields}=firstReceipt;
    const canonical=value=>value===null||typeof value!=="object" ? JSON.stringify(value) : Array.isArray(value) ?
      "["+value.map(canonical).join(",")+"]" : "{"+Object.keys(value).sort().map(k=>JSON.stringify(k)+":"+canonical(value[k])).join(",")+"}";
    assert.equal(await webcrypto.subtle.verify({name:"ECDSA",hash:"SHA-256"},keyPair.publicKey,Buffer.from(signature,"base64url"),
      Buffer.from(canonical(fields))),true);
    assert.equal((await db.prepare("SELECT count(*) n FROM settled_weeks").first()).n,1);
  });

  await t.test("capture, building and convoy extend the same settled week, without reopening it",async()=>{
    const variants = [
      {kind:"capture",quantity:1,use_logistics:true},
      {kind:"construction",city_id:"pavlodar",building:"farm",target_level:1},
      {kind:"convoy"}
    ];
    for (const intent of variants) {
      const action = {id:randomUUID(),kind:intent.kind,week:1,
        ...(intent.kind==="construction" ? {city:intent.city_id,building:intent.building,target_level:intent.target_level} :
          intent.kind==="capture" ? {quantity:1,use_logistics:true} : {})};
      const fixture = checkpoint([...committedActions,action]);
      const point = {id:await stage(fixture),...fixture};
      const input = commitInput(firstReceipt.commit_id,WEEK,action,point);
      delete input.revision;
      input.intent = intent;
      const wrong = {...input,intent:{kind:"week_close"}};
      expect(await call("POST","/v1/game/commits",wrong,{...writer,...requestId()}),422);
      firstReceipt=expect(await call("POST","/v1/game/commits",input,{...writer,...requestId()}),200).receipt;
      committedActions.push(action);
    }
    assert.equal((await db.prepare("SELECT count(*) n FROM settled_weeks").first()).n,1);
    assert.equal(expect(await call("GET","/v1/game/head",undefined,writer),200).next_week,NEXT);
  });

  await t.test("late source edits, pending weeks, and recovery of a commit interrupted before witness",async()=>{
    const correction=scored(WEEK,2);
    expect(await call("POST","/v1/source/weeks",correction,{...publisher,...requestId()}),200);
    assert.equal((await db.prepare("SELECT revision FROM settled_weeks").first()).revision,1);
    const waiting={id:randomUUID(),kind:"week_close",status:"active",monday:LATER,week:3,synthetic:true};
    // Keep the v6 structural week index at 3 so the ordered week guard, not JSON validation, rejects the skip.
    const later=checkpoint([...committedActions,{...firstOperation,id:randomUUID(),week:2,monday:NEXT},waiting]);
    const skip=commitInput(firstReceipt.commit_id,LATER,waiting,{id:await stage(later),...later});
    expect(await call("POST","/v1/game/commits",skip,{...writer,...requestId()}),409);
    const frozen={...scored(NEXT,2),status:"frozen",reason:"explicit_freeze"};
    delete frozen.rating;
    expect(await call("POST","/v1/source/weeks",frozen,{...publisher,...requestId()}),200);
    const op={id:randomUUID(),kind:"week_close",status:"frozen",monday:NEXT,week:2,synthetic:true};
    const fixture=checkpoint([...committedActions,op]);
    const point={id:await stage(fixture),...fixture};
    const campaign=await db.prepare("SELECT writer_id,writer_epoch FROM campaigns").first();
    const pending=commitInput(firstReceipt.commit_id,NEXT,op,point,campaign.writer_epoch,2);
    const request=randomUUID();
    const broken="blocks-v1/"+ACCOUNT+"/"+fixture.manifest.parts[0].sha256;
    await overwriteArchive(broken,"injected failure after D1 commit");
    const provisional=expect(await call("POST","/v1/game/commits",pending,{...writer,...requestId(request)}),202);
    const commitId=provisional.commit_id;
    assert.equal(expect(await call("GET","/v1/game/head",undefined,writer),200).status,"pending_witness");
    assert.equal((await db.prepare("SELECT count(*) n FROM settled_weeks").first()).n,2);
    assert.deepEqual(expect(await call("POST","/v1/game/commits",pending,{...writer,...requestId(request)}),202),provisional);
    if (witnessD1) await overwriteArchive(broken,Uint8Array.from(fixture.parts[0]).buffer);
    else await witness.delete(broken);
    assert.equal(expect(await call("GET","/v1/game/commits/by-request/"+request,undefined,writer),200).receipt.commit_id,commitId);
    assert.equal(expect(await call("GET","/v1/game/head",undefined,writer),200).next_week,LATER);
    // Restore only D1's pointer, simulating a stale server snapshot. Independent R2 stays ahead.
    await db.prepare("UPDATE campaigns SET head=?,witnessed_head=?,next_week=? WHERE account_id=?").bind(
      firstReceipt.commit_id,firstReceipt.commit_id,NEXT,ACCOUNT).run();
    const hold=expect(await call("GET","/v1/game/head",undefined,writer),200);
    assert.equal(hold.status,"recovery_hold");
    assert.equal(hold.witnessed_head,commitId);
    expect(await call("POST","/v1/game/commits",pending,{...writer,...requestId()}),409);
    assert.equal(expect(await call("GET","/v1/game/checkpoints/"+point.id,undefined,writer),200).sha256,fixture.manifest.sha256);
    await db.batch([
      db.prepare("DELETE FROM settled_weeks WHERE commit_id=?").bind(commitId),
      db.prepare("DELETE FROM game_commits WHERE commit_id=?").bind(commitId)
    ]);
    await overwriteArchive(broken,"damaged backed bytes");
    expect(await call("POST","/v1/game/recover",undefined,writer),503);
    assert.equal((await db.prepare("SELECT head FROM campaigns").first()).head,firstReceipt.commit_id);
    assert.equal((await db.prepare("SELECT count(*) n FROM settled_weeks").first()).n,1);
    await overwriteArchive(broken,Uint8Array.from(fixture.parts[0]).buffer);
    const recovered=expect(await call("POST","/v1/game/recover",undefined,writer),200);
    assert.equal(recovered.restored,1);
    assert.equal(recovered.witnessed_head,commitId);
    const staged=(await call("POST","/v1/game/checkpoints",fixture.manifest,{...writer,...requestId()})).data.checkpoint_id;
    const orphan=await stage(checkpoint([...committedActions,op]));
    await db.prepare("UPDATE staged_at SET created_ms=0 WHERE checkpoint_id IN (?,?,?)").bind(staged,point.id,orphan).run();
    const beforeCleanup=(await db.prepare("SELECT octets FROM checkpoint_cache_budget").first()).octets;
    await expireTemporary({SYNC_DB:db});
    assert.equal(await db.prepare("SELECT checkpoint_id FROM checkpoints WHERE checkpoint_id=?").bind(staged).first(),null);
    assert.equal(await db.prepare("SELECT checkpoint_id FROM checkpoints WHERE checkpoint_id=?").bind(orphan).first(),null);
    const afterCleanup=(await db.prepare("SELECT octets FROM checkpoint_cache_budget").first()).octets;
    assert.ok(afterCleanup < beforeCleanup);
    await db.prepare("UPDATE checkpoint_cache_budget SET octets=50331648").run();
    const overBudget=expect(await call("POST","/v1/game/checkpoints",fixture.manifest,{...writer,...requestId()}),503);
    assert.equal(overBudget.code,"checkpoint_cache_full");
    await db.prepare("UPDATE checkpoint_cache_budget SET octets=?").bind(afterCleanup).run();
    assert.equal((await db.prepare("SELECT verified FROM checkpoints WHERE checkpoint_id=?").bind(point.id).first()).verified,1);

    assert.equal((await db.prepare("SELECT count(*) n FROM settled_weeks").first()).n,2);
    assert.equal(expect(await call("POST","/v1/game/commits",pending,{...writer,...requestId(request)}),200).receipt.commit_id,commitId);
    const other=randomUUID(), otherDevice=randomUUID(), token=Buffer.alloc(32,17).toString("base64url");
    await db.batch([
      db.prepare("INSERT INTO accounts(account_id) VALUES (?)").bind(other),
      db.prepare("INSERT INTO devices VALUES (?,?,'writer',0)").bind(other,otherDevice),
      db.prepare("INSERT INTO access_tokens VALUES (?,?,?,'writer',0,?)").bind(SHA(token),other,otherDevice,Date.now()+15000)
    ]);
    expect(await call("GET","/v1/game/checkpoints/"+point.id,undefined,bearer(token)),404);
    expect(await call("GET","/v1/game/commits/by-request/"+request,undefined,bearer(token)),404);
    await db.prepare("UPDATE access_tokens SET role='publisher' WHERE token_hash=?").bind(SHA(token)).run();
    expect(await call("POST","/v1/source/weeks",scored(LATER),{...bearer(token),...requestId()}),401);
    const address="192.0.2.42";
    await db.prepare("INSERT INTO request_counters VALUES (?,?,24)")
      .bind(SHA("POST /v1/pairing:"+address),Math.floor(Date.now()/60000)).run();
    expect(await call("POST","/v1/pairing",{device_label:"rate test"},{"CF-Connecting-IP":address}),429);

  });

  await t.test("refresh rotation, token replay and revocation fence",async()=>{
    const tokens=expect(await call("POST","/v1/tokens/refresh",{refresh_token:refresh}),200);
    expect(await call("POST","/v1/tokens/refresh",{refresh_token:refresh}),401);
    const id=randomUUID();
    expect(await call("DELETE","/v1/devices/writer",undefined,{...phone,...requestId(id)}),200);
    expect(await call("GET","/v1/game/head",undefined,bearer(tokens.access_token)),401);
    expect(await call("POST","/v1/tokens/refresh",{refresh_token:tokens.refresh_token}),401);
    const newTokens=await pair();
    expect(await call("DELETE","/v1/devices/writer",undefined,{...phone,...requestId(id)}),200);
    expect(await call("GET","/v1/game/head",undefined,bearer(newTokens.access_token)),200);
  });
});
}
