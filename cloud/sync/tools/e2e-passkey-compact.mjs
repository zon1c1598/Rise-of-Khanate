import assert from "node:assert/strict";
import {execFileSync,spawn} from "node:child_process";
import {randomUUID} from "node:crypto";
import {existsSync} from "node:fs";
import {mkdir,mkdtemp,readFile,writeFile,rename,rm} from "node:fs/promises";
import {tmpdir} from "node:os";
import {isAbsolute,join,relative,resolve} from "node:path";
import {setTimeout as delay} from "node:timers/promises";
import {fileURLToPath} from "node:url";
import {chromium} from "playwright-core";
import {expireTemporary} from "../src/limits.mjs";
import {canonical,digest} from "../src/http.mjs";
import {verifyWeek} from "../src/weeks.mjs";
import {localPasskeyStand} from "./local-passkey.mjs";

const project=fileURLToPath(new URL("../../../",import.meta.url));
const workout=resolve(process.env.ROK_WORKOUT ?? "");
const godot=process.env.ROK_GODOT;
const chrome=process.env.ROK_CHROMIUM ?? ["C:/Program Files/Google/Chrome/Application/chrome.exe",
  "C:/Program Files (x86)/Microsoft/Edge/Application/msedge.exe"].find(existsSync);
assert.ok(godot && chrome && existsSync(join(workout,"package.json")),"Set ROK_GODOT and ROK_WORKOUT");
const scratch=await mkdtemp(join(tmpdir(),"rok872-e2e-"));
const appdata=join(scratch,"godot");
const profile=join(scratch,"browser");
const evidence=process.env.ROK_EVIDENCE ? resolve(process.env.ROK_EVIDENCE) : scratch;
const first="2015-01-05";
const children=[];
let stand,browser,pc,offline=false,dropCommit=false,dropped=false;
let recoveryReads=null;
let dropHistory=false;
let historyDropAfter=0;

async function until(check,label,ms=25000) {
  const end=Date.now()+ms;
  while (Date.now()<end) {
    const value=await check();
    if (value) return value;
    await delay(125);
  }
  throw Error("Deadline: "+label);
}

async function startGame(width,height) {
  const mailbox=await mkdtemp(join(scratch,"mailbox-"));
  const mode=width===1920 ? ["--fullscreen"] : ["--windowed","--position","0,0"];
  const args=["--path",project,...mode,"--resolution",width+"x"+height,
    "--script","res://tests/linked_sync_driver.gd","--","--driver="+mailbox,"--sync-manual","--sync-compact",
    "--sync-origin="+stand.origin,"--sync-key-id="+stand.keyId,"--sync-ca="+stand.cert];
  const game=spawn(godot,args,{env:{...process.env,APPDATA:appdata},windowsHide:false});
  children.push(game);
  let n=0,diagnostics="";
  for (const stream of [game.stdout,game.stderr]) stream.setEncoding("utf8").on("data",part=>{diagnostics+=part;});
  return async (action,extra={})=>{
    const id=++n;
    const request=join(mailbox,"request-"+id+".json");
    const response=join(mailbox,"response-"+id+".json");
    await writeFile(request+".tmp",JSON.stringify({action,...extra}));
    await rename(request+".tmp",request);
    try {
      await until(()=>{
        assert.equal(game.exitCode,null,diagnostics);
        return existsSync(response);
      },"Godot "+action,300000);
    } catch(error) { throw Error(error.message+"\n"+diagnostics,{cause:error}); }
    const result=JSON.parse(await readFile(response,"utf8"));
    if (action==="quit") {
      await until(()=>game.exitCode!==null,"Godot shutdown");
      assert.equal(game.exitCode,0,diagnostics);
      assert.doesNotMatch(diagnostics,/SCRIPT ERROR|ERROR:/,diagnostics);
    }
    return result;
  };
}

async function startBrowser() {
  return chromium.launchPersistentContext(profile,{executablePath:chrome,headless:true,ignoreHTTPSErrors:true,
    args:["--ignore-certificate-errors-spki-list="+stand.pin]});
}

async function check(response,status,label) {
  if (response.status()!==status) {
    const problem=await response.json().catch(()=>null);
    assert.equal(response.status(),status,label+": "+(problem?.code ?? "unexpected_response"));
  }
  return response.json();
}

async function retryDelay(response) {
  const {code}=await response.json();
  if (code !== "rate_limit") throw Error("Unexpected rate-limit bucket: "+code);
  const seconds=Number(response.headers()["retry-after"]);
  assert.ok(Number.isInteger(seconds) && seconds>0 && seconds<=60,"bounded Retry-After");
  await response.dispose();
  await delay(seconds*1000+150);
  return seconds;
}

const date=(monday,days)=>new Date(Date.parse(monday)+days*86400000).toISOString().slice(0,10);
const size=async (db,table)=>(await db.prepare("SELECT count(*) n FROM "+table).first()).n;

async function capture(name,width,height) {
  const image=await pc("shot",{path:join(evidence,name+".png")});
  assert.deepEqual(image.shot,[width,height]);
  assert.equal(image.shot_ok,true);
}

try {
  await mkdir(evidence,{recursive:true});
  const csc=join(process.env.SystemRoot,"Microsoft.NET/Framework64/v4.0.30319/csc.exe");
  execFileSync(csc,["/nologo","/target:exe","/reference:System.Security.dll","/reference:System.Web.Extensions.dll",
    "/out:"+join(project,".godot/linked-authority.exe"),join(project,"src/sync/windows_authority.cs")],{windowsHide:true});
  stand=await localPasskeyStand(workout,scratch,{dropResponse:(method,url,status)=>{
    if (offline && url.startsWith("/v2/game/")) return true;
    if (recoveryReads && url.startsWith("/v2/game/history?")) {
      const after=Number(new URL(url,"http://localhost").searchParams.get("after"));
      recoveryReads.push({after,status});
      if (dropHistory && status===200 && historyDropAfter-- <= 0) {
        return true;
      }
    }
    if (dropCommit && method==="POST" && url==="/v2/game/operations" && status===200) {
      dropped=true;
      dropCommit=false;
      return true;
    }
    return false;
  }});
  const settings=stand.origin+"/rpg/#settings";
  browser=await startBrowser();
  let page=browser.pages()[0] ?? await browser.newPage();
  const api=(path,options)=>browser.request.fetch(stand.origin+path,options);
  const getStatus=text=>page.getByText(text,{exact:true}).waitFor();
  const writerApi=(token,path,data,key=randomUUID())=>api("/v2/game/"+path,{
    method:data===undefined?"GET":"POST",data,headers:{Authorization:"Bearer "+token,"Idempotency-Key":key}
  });
  const pub=(token,data,key=randomUUID())=>api("/v1/source/weeks",{
    method:"POST",data,headers:{Authorization:"Bearer "+token,"Idempotency-Key":key}
  });
  const pairPage=async challenge=>{
    await page.getByLabel("Код или QR-ссылка компьютера").fill(challenge);
    await page.getByRole("button",{name:"Открыть подтверждение QR"}).click();
    await page.locator("#yes").click();
    await getStatus("Привязка подтверждена");
    await page.goto(settings);
  };
  const pairGame=async ()=>{
    const challenge=await pc("pair");
    assert.ok(challenge.qr && challenge.code,"Godot QR: "+challenge.message);
    await pairPage(challenge.code);
    let state;
    try {
    await until(async ()=>{state=await pc("state");return state.linked && !state.busy;},"Windows pairing",240000);
    } catch (error) {
      throw Error(error.message+": "+(state?.message ?? "no Windows status"),{cause:error});
    }
    await getStatus("Устройство подключено");
  };
  const virtual=await browser.newCDPSession(page);
  await virtual.send("WebAuthn.enable");
  const {authenticatorId}=await virtual.send("WebAuthn.addVirtualAuthenticator",{options:{protocol:"ctap2",
    ctap2Version:"ctap2_1",transport:"internal",hasResidentKey:true,hasUserVerification:true,isUserVerified:true,automaticPresenceSimulation:true}});
  await page.goto(settings);
  await page.getByRole("link",{name:"Войти с ключом доступа"}).click();
  const denied=await api("/v1/test/phone-session",{method:"POST",data:{}});
  assert.equal(denied.status(),404);
  await page.locator("summary").click();
  await page.locator("#code").fill(stand.bootstrap);
  await page.locator("[data-flow=enroll]").click();
  await page.locator("#use-key").click();
  await page.locator("#backup").waitFor();
  await page.locator("#logout").click();
  await page.locator("[data-flow=login]").click();
  await page.locator("#use-key").click();
  await page.locator("#logout").waitFor();
  await page.getByRole("link",{name:"Вернуться в Workout RPG"}).click();
  await getStatus("Ожидаем подключения компьютера");
  const registration=await page.evaluate(async()=>{
    const worker=await navigator.serviceWorker.ready;
    const manifest=await (await fetch("/rpg/manifest.webmanifest")).json();
    return {scope:new URL(worker.scope).pathname,manifest:manifest.scope,start:manifest.start_url,
      scripts:[...document.scripts].filter(x=>x.src).map(x=>new URL(x.src).pathname)};
  });
  assert.equal(registration.scope,"/rpg/");
  assert.equal(registration.manifest,"/rpg/");
  assert.equal(registration.start,"/rpg/");
  assert.ok(registration.scripts.length && registration.scripts.every(path=>path.startsWith("/rpg/assets/")));
  await page.goto(stand.origin+"/rpg/#food");
  await page.getByRole("button",{name:/Запись питания/}).click();
  await page.getByLabel("Название записи").fill("Синтетическая запись 8.7.2");
  await page.getByRole("button",{name:"Сохранить питание",exact:true}).click();
  await page.getByText("Синтетическая запись 8.7.2").waitFor();
  await page.reload();
  await until(()=>page.evaluate(()=>Boolean(navigator.serviceWorker.controller)),"active service worker");
  await browser.setOffline(true);
  await page.reload();
  await page.getByText("Синтетическая запись 8.7.2").waitFor();
  await browser.setOffline(false);
  await page.goto(settings);
  console.log("Вход, поворот сессии, /rpg/, офлайн и изолированная IndexedDB проверены");

  pc=await startGame(1366,768);
  const keyResponse=await pc("key_check");
  assert.ok(keyResponse.key_matches,JSON.stringify(keyResponse));
  await pairGame();
  const genesis=await pc("enroll",{monday:first});
  assert.equal(genesis.holdings,5,genesis.message);
  const originalBytes=await readFile(genesis.slot);
  let publisher,event,eventKey;
  page.on("request",request=>{
    if (request.url()===stand.origin+"/v1/source/weeks") {
      publisher=request.headers().authorization?.split(" ")[1];
      event=request.postDataJSON();
      eventKey=request.headers()["idempotency-key"];
    }
  });
  const addWeek=async (monday,type)=>{
    await page.getByLabel("Понедельник недели").fill(monday);
    await page.getByLabel("Тестовый сценарий").selectOption(type);
    await page.getByRole("button",{name:"Добавить тестовую неделю"}).click();
    await page.getByRole("list",{name:"История отправки"}).getByText(new RegExp(monday)).first().waitFor();
  };
  await addWeek(first,"rated");
  await until(async()=>event && await page.getByTestId("rise-pending").textContent()==="0","publication from Workout");
  const accepted=await pc("sync");
  assert.equal(accepted.weeks,1,accepted.message);
  assert.ok(accepted.resources.gold>genesis.resources.gold);
  await capture("week-summary-1366",1366,768);
  assert.equal((await pub(publisher,event,eventKey)).status(),200);
  assert.equal((await pc("sync")).head,accepted.head);
  await pc("map");
  dropCommit=true;
  const interrupted=await pc("capture",{quantity:1});
  assert.ok(dropped);
  assert.equal(interrupted.head,accepted.head);
  assert.equal(interrupted.pending,true);
  const captured=await pc("sync");
  assert.equal(captured.holdings,6,captured.message);
  assert.equal(captured.sequence,accepted.sequence+1);
  assert.equal(captured.pending,false);
  await pc("quit");
  offline=true;
  pc=await startGame(1920,1080);
  const cached=await pc("state");
  assert.equal(cached.head,captured.head);
  assert.equal(cached.online,false);
  assert.equal(cached.linked,true);
  assert.equal(cached.summary_week,0);
  offline=false;
  assert.equal((await pc("sync")).head,captured.head);
  // Only these in-memory test databases are faulted. The witnessed database remains intact.
  await stand.db.batch([stand.db.prepare("DELETE FROM compact_heads"),stand.db.prepare("DELETE FROM compact_records")]);
  const recoveredServer=await pc("sync");
  assert.equal(recoveredServer.head,captured.head,recoveredServer.message);
  assert.equal(await size(stand.db,"compact_records"),await size(stand.archive,"compact_witness_records"));
  assert.equal((await pc("refresh")).refreshed,true);
  await stand.db.prepare("UPDATE pairing_requests SET expires_at_ms=0 WHERE state='redeemed'").run();
  await expireTemporary({SYNC_DB:stand.db,PASSKEY_AUTH:true});
  assert.equal((await check(await api("/v1/source/connection"),200,"maintenance retains active writer")).writer.label,
    "Rise of Khanate · Windows");
  await pc("quit");
  assert.ok(!isAbsolute(relative(scratch,captured.slot)) && !relative(scratch,captured.slot).startsWith(".."));
  await writeFile(captured.slot,originalBytes);
  offline=true;
  pc=await startGame(1366,768);
  assert.equal((await pc("state")).holdings,0,"older v6 does not appear as confirmed while offline");
  offline=false;
  assert.equal((await pc("sync")).head,captured.head);
  console.log("Восстановление локального v6, DPAPI, отсутствие повторной выдачи и потеря ответа проверены");

  // Use normal limits for the entire run. A retry uses the same operation and idempotency key.
  const throttles={count:0,seconds:0};
  const paced=async send=>{
    for (let attempt=0;attempt<4;attempt++) {
      const response=await send();
      if (response.status()!==429) return response;
      throttles.count++;
      throttles.seconds+=await retryDelay(response);
    }
    throw Error("Rate limit did not clear");
  };
  async function fixtureWriter() {
    const setupPair=await check(await api("/v1/pairing",{method:"POST",data:{device_label:"Синтетический стенд"}}),201,"fixture writer");
    await pairPage(setupPair.user_code);
    const proof=await check(await api("/v1/pairing/token",{method:"POST",data:{device_code:setupPair.device_code}}),200,"writer exchange");
    assert.equal(proof.status,"approved");
    return proof.access_token;
  }
  let writer=await fixtureWriter();
  const now=await check(await writerApi(writer,"head"),200,"current server head");
  let epoch=now.writer_epoch;
  const span=Number(process.env.ROK_WEEK_COUNT ?? 157);
  // The 521-week case needs more than 1000 combined publish/close requests.
  // Bootstrap a historical source feed in these new fixture databases. The
  // Worker still validates, computes and signs every campaign operation.
  const seededSourceWeeks=span>=521 ? (process.env.ROK_ONLY_FINAL === "1" ? span-1 : 64) : 0;
  const milestones=[];
  let head=now.receipt.head;
  for (let week=1;week<span;week++) {
    const monday=date(first,week*7);
    const packet={...event,event_id:randomUUID(),week_start:monday,rating:{...event.rating,
      days:event.rating.days.map((day,index)=>({...day,date:date(monday,index)}))}};
    if (week<=seededSourceWeeks) {
      const end=verifyWeek(packet);
      const json=canonical(packet);
      await stand.db.prepare("INSERT INTO weekly_revisions(account_id,week_start,revision,event_id,policy,status,closes_at_ms,event_hash,payload_json) VALUES (?,?,?,?,?,?,?,?,?)")
        .bind(now.receipt.account_ref,monday,packet.revision,packet.event_id,packet.policy,packet.status,end,await digest(json),json).run();
    } else {
      await check(await paced(()=>pub(publisher,packet,packet.event_id)),200,"synthetic publication "+week);
    }
    const settled=await check(await paced(()=>writerApi(writer,"operations",{
      world_id:now.world_id,expected_head:head,writer_epoch:epoch,operation_id:packet.event_id,
      intent:{kind:"week_close"},source_revision:1
    },packet.event_id)),200,"synthetic week "+week);
    head=settled.receipt.head;
    if (process.env.ROK_ONLY_FINAL !== "1" && [157,261].includes(week+1) && week+1<span) {
      await pc("sync");
      await pairGame();
      const checkpoint=await pc("sync");
      assert.equal(checkpoint.weeks,week+1);
      assert.equal(checkpoint.head,head);
      await pc("quit");
      await writeFile(checkpoint.slot,originalBytes);
      offline=true;
      pc=await startGame(1920,1080);
      assert.equal((await pc("state")).holdings,0);
      offline=false;
      const started=performance.now();
      historyDropAfter=2;
      dropHistory=true;
      recoveryReads=[];
      const broken=await pc("sync");
      dropHistory=false;
      assert.match(broken.message,/нет связи/i,JSON.stringify(recoveryReads));
      const partial=await pc("recovery");
      const prefix=await readFile(checkpoint.slot);
      assert.deepEqual(prefix,originalBytes);
      assert.equal(partial.recovery_sequence,15);
      const child=children.at(-1);
      child.kill();
      await until(()=>child.exitCode!==null || child.signalCode!==null,"forced Windows shutdown");
      offline=true;
      pc=await startGame(1920,1080);
      assert.equal((await pc("state")).holdings,0);
      offline=false;
      recoveryReads=[];
      const restored=await pc("sync");
      assert.equal(recoveryReads[0].after,partial.recovery_sequence);
      assert.equal(restored.head,head);
      assert.deepEqual(restored.resources,checkpoint.resources);
      const milestone={weeks:week+1,from:partial.recovery_sequence,requests:recoveryReads.length,
        elapsedMs:Math.round(performance.now()-started)};
      console.log(JSON.stringify(milestone));
      milestones.push(milestone);
      recoveryReads=null;
      writer=await fixtureWriter();
      epoch=(await check(await paced(()=>writerApi(writer,"head")),200,"new writer head")).writer_epoch;
    }
  }
  assert.equal(await size(stand.db,"compact_records"),span+2);
  assert.equal(await size(stand.archive,"compact_witness_records"),span+2);
  const wrong={...event,event_id:randomUUID()};
  assert.equal((await paced(()=>pub(publisher,wrong,wrong.event_id))).status(),409);
  await addWeek(date(first,7),"recovery");
  await page.getByText("Очередь остановлена для сверки",{exact:true}).waitFor();
  const conflict=await page.getByRole("alert").filter({hasText:"Очередь остановлена"}).innerText();
  assert.match(conflict,/редакция 1/);
  const credentials=(await virtual.send("WebAuthn.getCredentials",{authenticatorId})).credentials;
  await page.goto(stand.origin+"/account");
  await page.locator("#logout").click();
  await page.locator("[data-flow=login]").waitFor();
  assert.equal((await pub(publisher,event,eventKey)).status(),401,"logout fences old publisher token");
  await browser.close();
  browser=await startBrowser();
  page=browser.pages()[0] ?? await browser.newPage();
  const restart=await browser.newCDPSession(page);
  await restart.send("WebAuthn.enable");
  const nextVirtual=await restart.send("WebAuthn.addVirtualAuthenticator",{options:{protocol:"ctap2",transport:"internal",
    hasResidentKey:true,hasUserVerification:true,isUserVerified:true,automaticPresenceSimulation:true}});
  for (const credential of credentials) await restart.send("WebAuthn.addCredential",{authenticatorId:nextVirtual.authenticatorId,credential});
  await page.goto(settings);
  await page.getByRole("link",{name:"Войти с ключом доступа"}).click();
  await page.locator("[data-flow=login]").click();
  await page.locator("#use-key").click();
  await page.locator("#logout").waitFor();
  await page.goto(stand.origin+"/rpg/#food");
  await page.getByText("Синтетическая запись 8.7.2").waitFor();
  await page.goto(settings);
  await page.getByText("Очередь остановлена для сверки",{exact:true}).waitFor();
  const revoked=await pc("sync");
  assert.equal(revoked.linked,false);
  assert.match(revoked.message,/отозван/i);
  await pairGame();
  const long=await pc("sync");
  assert.equal(long.weeks,span,long.message);
  assert.equal(long.head,head);
  assert.equal(long.sequence,span+1);
  const archiveSize=(await readFile(long.slot)).length;
  await pc("map");
  await pc("quit");
  offline=true;
  pc=await startGame(1920,1080);
  assert.equal((await pc("state")).head,head);
  offline=false;
  assert.equal((await pc("sync")).head,head);
  await pc("quit");
  await writeFile(long.slot,originalBytes);
  const recovery=[];
  if (span >= 20 && process.env.ROK_CORRUPT_RECOVERY === "1") {
    offline=true;
    pc=await startGame(1920,1080);
    assert.equal((await pc("state")).holdings,0);
    offline=false;
    recoveryReads=[];
    historyDropAfter=2;
    dropHistory=true;
    const broken=await pc("sync");
    dropHistory=false;
    assert.match(broken.message,/нет связи/i,JSON.stringify(recoveryReads));
    const partial=await pc("recovery");
    assert.equal(partial.recovery_sequence,15);
    const child=children.at(-1);
    child.kill();
    await until(()=>child.exitCode!==null || child.signalCode!==null,"forced Windows shutdown");
    const staged=relative(scratch,partial.recovery_path);
    assert.ok(!isAbsolute(staged) && !staged.startsWith(".."));
    await writeFile(partial.recovery_path,Buffer.concat([await readFile(partial.recovery_path),Buffer.from(" ")]));
    offline=true;
    pc=await startGame(1920,1080);
    assert.equal((await pc("state")).holdings,0);
    offline=false;
    recoveryReads=[];
    const resumedAt=performance.now();
    assert.equal((await pc("sync")).head,head);
    assert.equal(recoveryReads[0].after,7,"last authentic recovery checkpoint");
    recovery.push({corruption:true,from:7,requests:recoveryReads.length,elapsedMs:Math.round(performance.now()-resumedAt)});
    recoveryReads=null;
    await pc("quit");
    await writeFile(long.slot,originalBytes);
  }
  if (span >= 120) {
    offline=true;
    pc=await startGame(1920,1080);
    assert.equal((await pc("state")).holdings,0);
    const started=performance.now();
    let previous=-1;
    // Use consecutive real server windows. Leave four reads for synchronization
    // so each 429 arrives after verified history was received, not on the head.
    for (let pass=0;pass<2;pass++) {
      const remaining=60-Math.floor(Date.now()/1000)%60;
      const persisted=await pc("recovery");
      await delay(Math.max(remaining*1000, persisted.retry_at-Date.now())+250);
      offline=false;
      assert.equal((await pc("fill_read_quota",{requests:116})).http,200);
      recoveryReads=[];
      const blocked=await pc("sync");
      assert.match(blocked.message,/лимит/i);
      assert.notEqual(blocked.head,head);
      assert.equal(blocked.holdings,0);
      assert.equal(recoveryReads[0].after,previous);
      assert.equal(recoveryReads.at(-1).status,429);
      const saved=await pc("recovery");
      assert.ok(saved.recovery_sequence>previous);
      assert.ok(saved.retry_at>Date.now());
      assert.deepEqual(await readFile(long.slot),originalBytes);
      recovery.push({from:previous,through:saved.recovery_sequence,requests:recoveryReads.length,reason:429});
      previous=saved.recovery_sequence;
      const child=children.at(-1);
      child.kill();
      await until(()=>child.exitCode!==null || child.signalCode!==null,"forced Windows shutdown");
      offline=true;
      pc=await startGame(1920,1080);
      assert.equal((await pc("state")).holdings,0);
      assert.equal((await pc("recovery")).retry_at,saved.retry_at);
      recoveryReads=null;
    }
    const resume=await pc("recovery");
    await delay(Math.max(0,resume.retry_at-Date.now()+180));
    offline=false;
    recoveryReads=[];
    historyDropAfter=0;
    dropHistory=true;
    const networkFailure=await pc("sync");
    dropHistory=false;
    assert.match(networkFailure.message,/нет связи/i,JSON.stringify(recoveryReads));
    assert.equal(recoveryReads[0].after,previous);
    assert.equal((await pc("recovery")).recovery_sequence,previous);
    recoveryReads=[];
    const afterQuota=await pc("sync");
    assert.equal(recoveryReads[0].after,previous);
    assert.equal(afterQuota.head,head);
    assert.deepEqual(afterQuota.resources,long.resources);
    recovery.push({from:previous,through:long.sequence,requests:recoveryReads.length,
      repeatPages:1,elapsedMs:Math.round(performance.now()-started)});
    recoveryReads=null;
    await pc("quit");
    await writeFile(long.slot,originalBytes);
  }
  offline=true;
  pc=await startGame(1920,1080);
  assert.equal((await pc("state")).holdings,0);
  offline=false;
  recoveryReads=[];
  const rebuiltAt=performance.now();
  const rebuilt=await pc("sync");
  const cold={from:recoveryReads[0]?.after,requests:recoveryReads.length,elapsedMs:Math.round(performance.now()-rebuiltAt)};
  assert.equal(cold.from,-1);
  recoveryReads=null;
  assert.equal(rebuilt.head,head,rebuilt.message);
  assert.equal(rebuilt.weeks,span);
  assert.deepEqual(rebuilt.resources,long.resources);
  assert.equal(rebuilt.summary_week,0);
  await pc("map");
  await pc("chronicle");
  await pc("chart");
  await capture("restored-chart-1920",1920,1080);
  await pc("quit");
  console.log(JSON.stringify({result:"passed",weeks:span,sequence:long.sequence,portableV6Bytes:archiveSize,
    holdings:long.holdings,primary:await size(stand.db,"compact_records"),witness:await size(stand.archive,"compact_witness_records"),
    throttles,seededSourceWeeks,milestones,recovery,cold}));
} finally {
  for (const game of children) if (game.exitCode===null && game.signalCode===null) game.kill();
  await browser?.close();
  await stand?.close();
  await rm(scratch,{recursive:true,force:true,maxRetries:8,retryDelay:250});
}
