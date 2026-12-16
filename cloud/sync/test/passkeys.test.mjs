import assert from "node:assert/strict";
import {cp,mkdtemp,readFile,readdir,rm,writeFile} from "node:fs/promises";
import {tmpdir} from "node:os";
import {join} from "node:path";
import {fileURLToPath} from "node:url";
import {test} from "node:test";
import {execFileSync} from "node:child_process";
import {createHash,generateKeyPairSync,sign} from "node:crypto";
import {build} from "esbuild";
import {Miniflare} from "miniflare";
import {isoCBOR} from "@simplewebauthn/server/helpers";
import {digest,secret} from "../src/http.mjs";
import {exportArchive,restoreStatements} from "../deploy/archive.mjs";
import {migrationStatements} from "../tools/local-workout.mjs";
import {publishWeek} from "../src/weeks.mjs";

const ORIGIN="https://rok.example-owner.workers.dev";
const OWNER=crypto.randomUUID();
const SETUP=secret();
const world=crypto.randomUUID();
const buf=value=>Buffer.from(value);
const b64=value=>buf(value).toString("base64url");
const sha=value=>createHash("sha256").update(value).digest();
const id=()=>crypto.randomUUID();
const challengeCookie="__Host-webauthn";
const sessionCookie="__Host-session";
const heads="/v2/game/head";

function authenticator() {
  const pair=generateKeyPairSync("ec",{namedCurve:"prime256v1"});
  const jwk=pair.publicKey.export({format:"jwk"});
  const key=isoCBOR.encode(new Map([[1,2],[3,-7],[-1,1],[-2,Buffer.from(jwk.x,"base64url")],[-3,Buffer.from(jwk.y,"base64url")]]));
  const credential=Buffer.from(crypto.getRandomValues(new Uint8Array(32)));
  let count=0;
  assert.equal(jwk.crv,"P-256");
  return (options,mode,changes={})=>{
    const register=mode!=="login";
    const type=register?"webauthn.create":"webauthn.get";
    const client=buf(JSON.stringify({type,challenge:options.challenge,origin:changes.origin ?? ORIGIN,crossOrigin:changes.cross ?? false}));
    const flags=(register ? 0x40 : 0) | (changes.noUV ? 1 : 5);
    const counter=Buffer.alloc(4);
    counter.writeUInt32BE(changes.counter ?? (register ? 0 : ++count));
    const data=Buffer.concat([sha(changes.rp ?? new URL(ORIGIN).hostname),buf([flags]),counter]);
    const response={clientDataJSON:b64(client)};
    if (register) {
      const authData=Buffer.concat([data,Buffer.alloc(16),buf([0,credential.length]),credential,key]);
      response.attestationObject=b64(isoCBOR.encode(new Map([["fmt","none"],["authData",authData],["attStmt",new Map()]])));
      response.transports=["internal"];
    } else {
      const signed=sign("sha256",Buffer.concat([data,sha(client)]),pair.privateKey);
      if (changes.badSig) signed[signed.length-1]^=1;
      Object.assign(response,{authenticatorData:b64(data),signature:b64(signed),userHandle:b64(changes.user ?? OWNER)});
    }
    return {id:b64(credential),rawId:b64(credential),type:"public-key",response,clientExtensionResults:{}};
  };
}

async function setup(t,{profile=false,kp,withAssets=false}={}) {
  const bundle=await build({entryPoints:[fileURLToPath(new URL("../src/worker-passkey.mjs",import.meta.url))],
    platform:"browser",bundle:true,write:false,format:"esm",external:["node:*"]});
  assert.ok(!bundle.outputFiles[0].text.includes("invalid_test_bootstrap"));
  kp ??= await crypto.subtle.generateKey({name:"ECDSA",namedCurve:"P-256"},true,["sign","verify"]);
  const env={SYNC_PROFILE:"passkey",PUBLIC_ORIGIN:ORIGIN,PASSKEY_OWNER_ID:OWNER,
    PASSKEY_ENROLLMENT_HASH:await digest(SETUP),SIGNING_PRIVATE_JWK:JSON.stringify(await crypto.subtle.exportKey("jwk",kp.privateKey))};
  let assets;
  if (withAssets) {
    const directory=await mkdtemp(join(tmpdir(),"rok-assets-"));
    await cp(new URL("../deploy/fixture/",import.meta.url),join(directory,"rpg"),{recursive:true});
    assets={directory,binding:"ASSETS",routerConfig:{has_user_worker:true,invoke_user_worker_ahead_of_assets:true},assetConfig:{html_handling:"auto-trailing-slash"}};
  }
  const mf=new Miniflare({modules:true,name:"passkey-test",script:bundle.outputFiles[0].text,compatibilityDate:"2025-12-10",compatibilityFlags:["nodejs_compat"],
    bindings:env,d1Databases:["SYNC_DB","WITNESS_DB"],...(profile ? {inspectorPort:0} : {}),...(assets ? {assets} : {})});
  t.after(async ()=>{
    await mf.dispose();
    if (assets) await rm(assets.directory,{recursive:true,force:true,maxRetries:4});
  });
  const db=await mf.getD1Database("SYNC_DB"), witness=await mf.getD1Database("WITNESS_DB");
  for (const [binding,folder] of [[db,"migrations"],[witness,"witness-migrations"]]) {
    const dir=new URL("../"+folder+"/",import.meta.url);
    for (const name of (await readdir(dir)).sort()) {
      await binding.batch(migrationStatements(await readFile(new URL(name,dir),"utf8")).map(s=>binding.prepare(s)));
    }
  }
  let requestNumber=0;
  const browser=()=>({jar:{},csrf:null});
  async function call(path,{browser,post,method,token,headers={},status,expectType="json",keep=true,ip}={}) {
    if (browser) headers={cookie:Object.entries(browser.jar).map(([k,v])=>k+"="+v).join("; "),
      ...(browser.csrf ? {"x-csrf-token":browser.csrf} : {}),...headers};
    if (token) headers={...headers,authorization:"Bearer "+token};
    if (post !== undefined) headers={"content-type":"application/json",origin:ORIGIN,...headers};
    const response=await mf.dispatchFetch(ORIGIN+path,{method:method ?? (post!==undefined?"POST":"GET"),redirect:"manual",
      headers:{"Idempotency-Key":id(),"CF-Connecting-IP":ip??"192.0.2."+(++requestNumber),...headers},
      body:post===undefined?undefined:JSON.stringify(post)});
    const value=expectType==="json" ? await response.json() : await response.text();
    assert.ok([status].flat().includes(response.status),typeof value==="string" ? value.slice(0,400) : JSON.stringify(value));
    if (keep && browser) {
      const line=response.headers.get("set-cookie");
      if (line) {
        const [name,token]=line.split(";")[0].split("=");
        browser.jar[name]=token;
        assert.match(line,/Secure; HttpOnly; SameSite=Strict/);
      }
      if (value.csrf) browser.csrf=value.csrf;
    }
    return {response,value};
  }
  const clean=()=>db.prepare("DELETE FROM request_counters").run();
  return {db,witness,call,browser,clean,mf,kp};
}

test("passkeys protect a single compact campaign across login, QR and recovery",async t=>{
  const {db,witness,call,browser,clean,kp}=await setup(t);
  const auth=(path,post,client,status=200,extra={})=>call("/v2/auth/"+path,{post,browser:client,status,...extra});
  const begin=async (mode,client,input={})=>(await auth(mode+"/options",input,client)).value;
  const finish=(mode,client,cred,options,status=201,changes={})=>auth(mode+"/finish",{response:cred(options,mode,changes)},client,status);
  const phone=browser(), stranger=browser(), attacker=authenticator(), apple=authenticator();
  await call("/v1/test/phone-session",{post:{},token:SETUP,status:404});
  const page=await call("/account",{status:200,expectType:"html"});
  assert.match(page.value,/navigator\.credentials/);
  assert.match(page.response.headers.get("content-security-policy"),/frame-ancestors 'none'/);
  await auth("enroll/options",{code:secret()},stranger,403);
  await auth("enroll/options",{code:SETUP,account_id:id()},stranger,422);
  await auth("enroll/options",{code:SETUP},stranger,403,{headers:{origin:"https://foreign.invalid"}});
  const start=await begin("enroll",phone,{code:SETUP});
  assert.equal(start.authenticatorSelection.userVerification,"required");
  assert.equal(start.authenticatorSelection.residentKey,"required");
  await finish("enroll",stranger,apple,start,403);
  const first=(await finish("enroll",phone,apple,start)).value;
  assert.equal(first.recovery_codes.length,8);
  assert.ok(first.recovery_codes.every(code=>code.length===22));
  await finish("enroll",phone,apple,start,409);
  await auth("enroll/options",{code:SETUP},stranger,403);
  assert.ok(!(await db.prepare("SELECT public_key FROM owner_passkeys").first()).public_key.includes("private"));
  assert.notEqual((await db.prepare("SELECT code_hash FROM owner_recovery_codes LIMIT 1").first()).code_hash,first.recovery_codes[0]);

  for (const changes of [{origin:"https://other.example.workers.dev"},{rp:"workers.dev"},{badSig:true},
      {noUV:true},{cross:true},{user:id()}]) {
    await finish("login",stranger,apple,await begin("login",stranger),changes.cross?403:401,changes);
  }
  await finish("login",stranger,attacker,await begin("login",stranger),401);
  let stale=await begin("login",stranger);
  await db.prepare("UPDATE owner_challenges SET expires_at_ms=0").run();
  await finish("login",stranger,apple,stale,409);
  await finish("login",stranger,apple,await begin("login",stranger));
  await finish("login",stranger,apple,await begin("login",stranger),401,{counter:1});

  await clean();
  const key2=authenticator();
  await auth("add/options",{},phone,403,{headers:{"x-csrf-token":"invalid"}});
  const add=await begin("add",phone);
  stranger.jar[challengeCookie]=phone.jar[challengeCookie];
  await finish("add",stranger,key2,add,403);
  await finish("add",phone,key2,await begin("add",phone));
  const status=(await auth("status",undefined,phone)).value;
  assert.equal(status.passkeys.length,2);
  assert.equal(status.sessions.length,2);
  await auth("sessions",{id:status.sessions.find(x=>x.session_id!==status.current_session).session_id},phone);
  await auth("status",undefined,stranger,401);

  const newPair=async()=> (await call("/v1/pairing",{post:{device_label:"Test PC"},status:201})).value;
  let pair=await newPair();
  await call("/pair?user_code="+pair.user_code,{status:303,expectType:"html"});
  await call("/v1/pairing/decision",{post:{user_code:pair.user_code,approve:true},browser:phone,status:403,headers:{"x-csrf-token":"invalid"}});
  const decide=(pair,status=200,client=phone)=>call("/v1/pairing/decision",{post:{user_code:pair.user_code,approve:true},browser:client,status});
  await db.prepare("UPDATE pairing_requests SET expires_at_ms=0").run();
  await decide(pair,409);
  pair=await newPair();
  await decide(pair);
  await auth("logout",{},phone);
  await call("/v1/pairing/token",{post:{device_code:pair.device_code},status:409});
  await finish("login",phone,key2,await begin("login",phone));
  pair=await newPair();
  await decide(pair);
  await decide(pair,409);
  const redemption=async pair=>(await call("/v1/pairing/token",{post:{device_code:pair.device_code},status:200})).value;
  const pc=await redemption(pair);
  assert.equal((await redemption(pair)).status,"expired_token");
  const source=(await call("/v1/source/session",{post:{device_id:id()},browser:phone,status:200})).value;
  await call(heads,{token:source.access_token,status:403});
  const otherAccount=id(), oldWriter=id(), fake=secret();
  await db.batch([db.prepare("INSERT INTO accounts(account_id,epoch) VALUES (?,1)").bind(otherAccount),
    db.prepare("INSERT INTO devices VALUES (?,?,'writer',0)").bind(otherAccount,oldWriter),
    db.prepare("INSERT INTO access_tokens VALUES (?,?,?,'writer',1,?)").bind(await digest(fake),otherAccount,oldWriter,Date.now()+100000),
    db.prepare("INSERT INTO owner_devices VALUES (?,?)").bind(otherAccount,oldWriter)]);
  await call(heads,{token:fake,status:401});
  const legacy=await call("/v1/game/enrollment",{post:{world_id:world,first_week:"2025-01-06"},token:pc.access_token,status:409});
  assert.equal(legacy.value.code,"compact_protocol_required");
  const before=(await call(heads,{token:pc.access_token,status:200})).value;
  const enrolled=(await call("/v2/game/enrollment",{post:{world_id:world,first_week:"2025-01-06",writer_epoch:before.writer_epoch},
    token:pc.access_token,status:200})).value;
  const rating=JSON.parse(await readFile(new URL("../../../docs/sync/v1/fixtures.json",import.meta.url),"utf8")).rated;
  rating.week_start="2025-01-06";
  rating.rating.days.forEach((day,i)=>{day.date="2025-01-"+String(6+i).padStart(2,"0");});
  await call("/v1/source/weeks",{post:rating,token:source.access_token,status:200});
  const settled=(await call("/v2/game/operations",{post:{world_id:world,expected_head:enrolled.receipt.head,writer_epoch:before.writer_epoch,
    operation_id:rating.event_id,intent:{kind:"week_close"},source_revision:1},token:pc.access_token,status:200})).value;
  const confirmed=(await call(heads,{token:pc.access_token,status:200})).value;
  await db.prepare("UPDATE deployment_control SET daily_limit=1").run();
  const limited=await call("/v2/game/recover",{post:{},token:pc.access_token,status:429});
  assert.equal(limited.value.code,"daily_sync_budget");
  assert.match(limited.response.headers.get("Retry-After"),/^\d+$/);
  await db.prepare("UPDATE deployment_control SET paused=1,reason='operator',daily_limit=1000").run();
  const blocked=await call("/v1/source/weeks",{post:rating,token:source.access_token,status:503});
  assert.equal(blocked.value.code,"deployment_paused");
  assert.deepEqual((await call(heads,{token:pc.access_token,status:200})).value.state,confirmed.state);
  const diag=(await call("/v2/ops/diagnostics",{browser:phone,status:200})).value;
  assert.equal(diag.paused,1);
  assert.ok(diag.compact_bytes>0);
  await call("/v2/ops/diagnostics",{status:401});
  const jwk=(await call("/v1/keys",{status:200})).value.keys[0];
  const trust={keyId:jwk.kid,expectedHead:confirmed.receipt.head};
  const switchDb={SYNC_DB:db,WITNESS_DB:witness};
  const archive=await exportArchive({account:OWNER,publicKey:jwk,trust,
    select:async (binding,sql)=>(await switchDb[binding].prepare(sql).all()).results});
  assert.equal(archive.records.length,2);
  assert.equal(archive.feed.length,1);
  const corrupt=structuredClone(archive);
  corrupt.records[1].record_json+=" ";
  await assert.rejects(restoreStatements(corrupt,trust),/Record digest mismatch/);
  await assert.rejects(restoreStatements(archive,{...trust,expectedHead:enrolled.receipt.head}),/expected head/);
  const plan=await restoreStatements(archive,trust);
  const workplace=await mkdtemp(join(tmpdir(),"rok-restore-plan-"));
  t.after(()=>rm(workplace,{recursive:true,force:true}));
  const archiveFile=join(workplace,"backup.json"), restoreDir=join(workplace,"restore");
  const content=JSON.stringify(archive);
  await writeFile(archiveFile,content);
  const cli=fileURLToPath(new URL("../deploy/owner.mjs",import.meta.url));
  execFileSync(process.execPath,[cli,"restore-plan",archiveFile,"--archive-sha",await digest(content),
    "--key-id",trust.keyId,"--head",trust.expectedHead,"--out",restoreDir]);
  assert.equal(await readFile(join(restoreDir,"primary.sql"),"utf8"),plan.primary.join("\n")+"\n");
  assert.equal(await readFile(join(restoreDir,"witness.sql"),"utf8"),plan.witness.join("\n")+"\n");
  const blank=await setup(t,{kp});
  for (const [store,statements] of [[blank.db,plan.primary],[blank.witness,plan.witness]]) {
    await store.batch(statements.map(sql=>store.prepare(sql)));
    await assert.rejects(store.batch(statements.map(sql=>store.prepare(sql))),/CHECK constraint failed/);
  }
  const old=(await blank.call(heads,{token:pc.access_token,status:401})).value;
  assert.equal(old.code,"invalid_access_token");
  const newPhone=blank.browser(), newKey=authenticator();
  const blankAuth=(path,post,status=200)=>blank.call("/v2/auth/"+path,{post,browser:newPhone,status});
  const newOptions=(await blankAuth("enroll/options",{code:SETUP})).value;
  await blankAuth("enroll/finish",{response:newKey(newOptions,"enroll")},201);
  const restoredPair=(await blank.call("/v1/pairing",{post:{device_label:"Restored PC"},status:201})).value;
  await blank.call("/v1/pairing/decision",{post:{user_code:restoredPair.user_code,approve:true},browser:newPhone,status:200});
  const newWriter=(await blank.call("/v1/pairing/token",{post:{device_code:restoredPair.device_code},status:200})).value.access_token;
  const reinstated=(await blank.call(heads,{token:newWriter,status:200})).value;
  assert.deepEqual(reinstated.receipt,confirmed.receipt);
  assert.deepEqual(reinstated.state,confirmed.state);
  assert.equal((await blank.db.prepare("SELECT count(*) n FROM publication_receipts").first()).n,1);
  await blank.call("/v2/game/recover",{post:{},token:newWriter,status:503});
  await db.prepare("UPDATE deployment_control SET paused=0,reason='ready'").run();

  await clean();
  const lostPhone=browser(), replacement=authenticator();
  await auth("recover/options",{code:secret(16)},lostPhone,403);
  const recover=await begin("recover",lostPhone,{code:first.recovery_codes[0]});
  const race=browser();
  const otherRecovery=await begin("recover",race,{code:first.recovery_codes[0]});
  const recovered=await Promise.all([
    finish("recover",lostPhone,replacement,recover,[201,409]),
    finish("recover",race,replacement,otherRecovery,[201,409])
  ]);
  assert.deepEqual(recovered.map(x=>x.response.status).sort(),[201,409]);
  const winner=recovered[0].response.status===201 ? lostPhone : race;
  const restored=recovered.find(x=>x.response.status===201).value;
  assert.equal(restored.recovery_codes.length,8);
  await auth("recover/options",{code:first.recovery_codes[0]},stranger,403);
  await auth("status",undefined,phone,401);
  await call(heads,{token:pc.access_token,status:401});
  await call("/v1/source/weeks",{post:rating,token:source.access_token,status:401});
  await call("/v1/tokens/refresh",{post:{refresh_token:pc.refresh_token},status:401});
  await finish("login",stranger,key2,await begin("login",stranger),401);
  pair=await newPair();
  await decide(pair,200,winner);
  const newPc=await redemption(pair);
  const after=(await call(heads,{token:newPc.access_token,status:200})).value;
  assert.deepEqual(after.state,confirmed.state);
  assert.equal(after.receipt.head,settled.receipt.head);
  assert.equal((await witness.prepare("SELECT count(*) n FROM compact_witness_records").first()).n,2);
  const controls=(await auth("status",undefined,winner)).value;
  assert.equal(controls.passkeys.length,1);
  await auth("passkeys",{id:controls.passkeys[0].credential_id},winner,409);
  await auth("devices",{id:controls.devices[0].device_id},winner);
  await call(heads,{token:newPc.access_token,status:401});
  const originalCodes=restored.recovery_codes;
  await auth("codes",{},winner);
  await auth("recover/options",{code:originalCodes[0]},stranger,403);
  const limit=()=>auth("login/options",{},stranger,200,{ip:"192.0.2.240"});
  await clean();
  for (let i=0;i<20;i++) await limit();
  await auth("login/options",{},stranger,429,{ip:"192.0.2.240"});
});

test("publication checks an already authenticated publisher again after logout",async t=>{
  const {db,call,browser}=await setup(t);
  const client=browser();
  const enrollment=(await call("/v2/auth/enroll/options",{post:{code:SETUP},browser:client,status:200})).value;
  const response=authenticator()(enrollment,"enroll");
  await call("/v2/auth/enroll/finish",{post:{response},browser:client,status:201});
  const {access_token}= (await call("/v1/source/session",{post:{device_id:id()},browser:client,status:200})).value;
  const tokenHash=await digest(access_token);
  const validated=await db.prepare("SELECT * FROM access_tokens WHERE token_hash=?").bind(tokenHash).first();
  await call("/v2/auth/logout",{post:{},browser:client,status:200});
  const packet={contract_version:1,policy:"synthetic-82-v1",timezone:"Asia/Almaty",origin_check:"clear",
    week_start:"2025-01-06",event_id:id(),revision:1,status:"frozen",reason:"explicit_freeze"};
  const request=new Request(ORIGIN+"/v1/source/weeks",{method:"POST",
    headers:{"Content-Type":"application/json","Idempotency-Key":id()},body:JSON.stringify(packet)});
  await assert.rejects(publishWeek(request,{SYNC_DB:db,PASSKEY_AUTH:true},validated),
    error=>error.status===401 && error.code==="publication_authority_changed");
  assert.equal((await db.prepare("SELECT count(*) n FROM weekly_revisions").first()).n,0);
  assert.equal((await db.prepare("SELECT count(*) n FROM publication_receipts").first()).n,0);
});

test("Chromium creates and uses a platform passkey through the owner page",
  {skip:!process.env.ROK_CHROMIUM,timeout:60000},async t=>{
    const {chromium}=await import("playwright-core");
    let browser;
    t.after(()=>browser?.close());
    const {mf,call}=await setup(t,{withAssets:true});
    browser=await chromium.launch({executablePath:process.env.ROK_CHROMIUM,headless:true,
      args:["--no-sandbox","--disable-background-networking"]});
    const context=await browser.newContext({serviceWorkers:"block"});
    await context.route("**/*",async route=>{
      const original=route.request();
      if (!original.url().startsWith(ORIGIN+"/")) return route.abort();
      const response=await mf.dispatchFetch(original.url(),{method:original.method(),
        headers:await original.allHeaders(),body:original.postData()??undefined,redirect:"manual"});
      await route.fulfill({status:response.status,headers:Object.fromEntries(response.headers),
        body:Buffer.from(await response.arrayBuffer())});
    });
    const page=await context.newPage(), cdp=await context.newCDPSession(page);
    await cdp.send("WebAuthn.enable");
    await cdp.send("WebAuthn.addVirtualAuthenticator",{options:{protocol:"ctap2",ctap2Version:"ctap2_1",transport:"internal",
      hasResidentKey:true,hasUserVerification:true,isUserVerified:true,automaticPresenceSimulation:true}});
    page.on("dialog",dialog=>dialog.accept());
    const manifest=await call("/rpg/manifest.webmanifest",{status:200,expectType:"text"});
    assert.equal(JSON.parse(manifest.value).scope,"/rpg/");
    const sw=await call("/rpg/sw.js",{status:200,expectType:"text"});
    assert.equal(sw.response.headers.get("service-worker-allowed"),null);
    assert.match(sw.value,/shell.includes/);
    await call("/v1/test/phone-session",{status:404});
    const redirect=await call("/rpg",{status:308,expectType:"text"});
    assert.equal(redirect.response.headers.get("location"),"/rpg/");
    await page.goto(ORIGIN+"/rpg/");
    await page.getByRole("heading",{name:"Стенд связи Workout RPG"}).waitFor();
    await page.getByRole("button",{name:"Проверить соединение"}).click();
    await page.getByText("Войдите с ключом доступа.").waitFor();
    await page.getByRole("link",{name:"Ключи доступа и устройства"}).click();
    await page.locator("summary").click();
    await page.locator("#code").fill(SETUP);
    await page.locator("[data-flow=enroll]").click();
    await page.locator("#use-key").click();
    await page.locator("#backup").waitFor();
    assert.match(await page.locator("#backup").innerText(),/одноразовые коды/);
    await page.locator("#logout").click();
    await page.locator("[data-flow=login]").click();
    await page.locator("#use-key").click();
    await page.locator("#logout").waitFor();
    const pair=(await call("/v1/pairing",{post:{device_label:"Virtual test PC"},status:201})).value;
    await page.goto(pair.verification_uri_complete);
    await page.locator("#yes").click();
    await page.waitForFunction(()=>document.querySelector("#status")?.textContent==="Привязка подтверждена");
    const approved=(await call("/v1/pairing/token",{post:{device_code:pair.device_code},status:200})).value;
    await call(heads,{token:approved.access_token,status:200});
  });

test("local workerd profiles the additional authorization CPU",
  {skip:!process.env.ROK_AUTH_PROFILE,timeout:120000},async t=>{
    const {writeFile}=await import("node:fs/promises");
    const {performance}=await import("node:perf_hooks");
    const {mf,call,browser,clean}=await setup(t,{profile:true});
    const owner=browser(), key=authenticator();
    const auth=(path,post,status=200)=>call("/v2/auth/"+path,{post,browser:owner,status,ip:"192.0.2.80"});
    const create=(await auth("enroll/options",{code:SETUP})).value;
    await auth("enroll/finish",{response:key(create,"enroll")},201);
    const pair=(await call("/v1/pairing",{post:{device_label:"CPU test"},status:201})).value;
    await call("/v1/pairing/decision",{post:{approve:true,user_code:pair.user_code},browser:owner,status:200});
    const writer=(await call("/v1/pairing/token",{post:{device_code:pair.device_code},status:200})).value.access_token;
    const empty=(await call(heads,{token:writer,status:200})).value;
    await call("/v2/game/enrollment",{post:{world_id:id(),first_week:"2025-01-06",writer_epoch:empty.writer_epoch},token:writer,status:200});
    const inspector=await mf.getInspectorURL();
    inspector.protocol="http:";
    const targets=await (await fetch(new URL("/json/list",inspector))).json();
    const ws=new WebSocket(targets.find(x=>x.id==="core:user:passkey-test").webSocketDebuggerUrl);
    t.after(()=>ws.close());
    await new Promise((resolve,reject)=>{
      ws.addEventListener("open",resolve,{once:true});
      ws.addEventListener("error",reject,{once:true});
    });
    const pending=new Map();
    let n=0;
    ws.addEventListener("message",event=>{
      const {id,result,error}=JSON.parse(event.data);
      const p=pending.get(id);
      if (!p) return;
      pending.delete(id);
      if (error) p.reject(Error(error.message)); else p.resolve(result);
    });
    const cdp=(method,params={})=>new Promise((resolve,reject)=>{
      const id=++n;
      pending.set(id,{resolve,reject});
      ws.send(JSON.stringify({id,method,params}));
    });
    await cdp("Profiler.enable");
    await cdp("Profiler.setSamplingInterval",{interval:200});
    async function measure(fn,samples) {
      await cdp("Profiler.start");
      const begin=performance.now();
      const reply=await fn();
      const wall=performance.now()-begin;
      const {profile}=await cdp("Profiler.stop");
      const names=new Map(profile.nodes.map(node=>[node.id,node.callFrame.functionName]));
      const cpu=profile.samples.reduce((sum,id,i)=>sum+(
        ["(idle)","(program)","(root)"].includes(names.get(id)) ? 0 : Math.min(400,profile.timeDeltas[i])),0)/1000;
      samples.push({cpu,wall,heap:(await cdp("Runtime.getHeapUsage")).usedSize});
      return reply.value;
    }
    const opts=[], finish=[], state=[], game=[];
    for (let i=0;i<36;i++) {
      if (i%6===0) await clean();
      const options=await measure(()=>auth("login/options",{}),opts);
      const response=key(options,"login");
      await measure(()=>auth("login/finish",{response},201),finish);
      await measure(()=>auth("status"),state);
      await measure(()=>call(heads,{token:writer,status:200}),game);
    }
    const percentile=(list,p)=>Math.round([...list].sort((a,b)=>a-b)[Math.ceil(list.length*p)-1]*1000)/1000;
    const summarize=rows=>({samples:rows.length,cpuP50ms:percentile(rows.map(x=>x.cpu),.5),
      cpuP95ms:percentile(rows.map(x=>x.cpu),.95),wallP95ms:percentile(rows.map(x=>x.wall),.95),
      maxHeapBytes:Math.max(...rows.map(x=>x.heap))});
    await writeFile(process.env.ROK_AUTH_PROFILE,JSON.stringify({
      method:"Miniflare real HTTP Worker through V8 sampler 200µs, idle/program/root excluded, cap each sample gap 400µs",
      node:process.version, loginOptions:summarize(opts.slice(4)), loginFinish:summarize(finish.slice(4)),
      sessionStatus:summarize(state.slice(4)), compactHead:summarize(game.slice(4))},null,2)+"\n");
  });
