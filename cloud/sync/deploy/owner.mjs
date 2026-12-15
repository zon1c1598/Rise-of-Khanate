import assert from "node:assert/strict";
import {execFileSync} from "node:child_process";
import {mkdir,readFile,writeFile} from "node:fs/promises";
import {join,resolve} from "node:path";
import {exportArchive,restoreStatements,verifyArchive} from "./archive.mjs";
import {prepare,root,target} from "./config.mjs";
import {canonical,digest,HEX,secret,UUID} from "../src/http.mjs";

const [operation,label,...args]=process.argv.slice(2);
const value=flag=>{const index=args.indexOf(flag); return index<0 ? undefined : args[index+1];};
const has=flag=>args.includes(flag);
const jsonFile=async path=>JSON.parse(await readFile(path,"utf8"));
async function readArchive(path,sha) {
  assert.match(sha ?? "",HEX,"Supply the separately saved backup SHA-256");
  const bytes=await readFile(path);
  assert.equal(await digest(bytes),sha,"Backup file digest mismatch");
  return JSON.parse(bytes);
}
const output=(path,value)=>writeFile(path,value,{flag:"wx",mode:0o600});
const envelope=value=>JSON.stringify(value,null,2)+"\n";
const client=join(root,"node_modules","wrangler","bin","wrangler.js");
const bindings=["SYNC_DB","WITNESS_DB"];
const storage=[
  "SELECT paused,reason,daily_limit,COALESCE((SELECT writes FROM deployment_usage WHERE day=date('now')),0) AS writes_today FROM deployment_control WHERE id=1",
  "SELECT compact_witness_size.octets AS compact_bytes,storage_budget.octets AS legacy_bytes FROM compact_witness_size CROSS JOIN storage_budget"
];
const pause="UPDATE deployment_control SET paused=1,reason='operator' WHERE id=1";
const resume="UPDATE deployment_control SET paused=0,reason='ready' WHERE id=1";
const plans={
  init:[...bindings.map(binding=>["d1","migrations","apply",binding,"--remote"]),["d1","execute","SYNC_DB","--remote","--command",pause],["deploy"]],
  update:[["d1","execute","SYNC_DB","--remote","--command",pause],...bindings.map(binding=>["d1","migrations","apply",binding,"--remote"]),["deploy"]],
  pause:[["d1","execute","SYNC_DB","--remote","--command",pause]],
  resume:[["d1","execute","SYNC_DB","--remote","--command",resume]]
};

function call(t,commands,{capture=false}={}) {
  return execFileSync(process.execPath,[client,...commands,"--config",t.file],{
    cwd:root,encoding:"utf8",maxBuffer:12*1024*1024,env:{...process.env,WRANGLER_SEND_METRICS:"false"},
    stdio:capture ? ["ignore","pipe","inherit"] : "inherit"
  });
}

function sql(t,binding,statement,remote) {
  const place=remote ? ["--remote"] : ["--local","--persist-to",join(t.dir,"local-state")];
  const raw=call(t,["d1","execute",binding,...place,"--command",statement,"--json"],{capture:true});
  const json=raw.replace(/^Proxy environment variables detected\. We'll use your proxy for fetch requests\.\r?\n/,"");
  const result=JSON.parse(json);
  assert.ok(result.every(row=>row.success!==false),"D1 query failed");
  return result[0];
}

function verifiedHeads(t) {
  const owner=t.spec.owner_id;
  const p=sql(t,"SYNC_DB","SELECT head,seq,confirmed FROM compact_heads WHERE account_id='"+owner+"'",true).results[0];
  const w=sql(t,"WITNESS_DB","SELECT head,seq FROM compact_witness_heads WHERE account_id='"+owner+"'",true).results[0];
  assert.ok((!p && !w) || (p?.head && p.head===p.confirmed && p.head===w?.head && p.seq===w?.seq),
    "The two journals are not aligned. Keep writes paused until the discrepancy is resolved");
  return p?.head ?? null;
}

function remoteApproval(t) {
  assert.ok(!t.spec.fixture,"Fixture artifacts are local-only");
  assert.equal(value("--confirm-origin"),t.origin,"Provide --confirm-origin with the exact workers.dev origin");
  assert.equal(process.env.CLOUDFLARE_ACCOUNT_ID,t.spec.account_id,"CLOUDFLARE_ACCOUNT_ID must match the artifact");
}

if (operation === "prepare") {
  const result=await prepare(label,await jsonFile(args[0]));
  console.log(result.dir);
} else if (operation === "restore-plan") {
  const archive=await readArchive(label,value("--archive-sha"));
  const plan=await restoreStatements(archive,{keyId:value("--key-id"),expectedHead:value("--head")});
  const dir=resolve(value("--out"));
  await mkdir(dir,{mode:0o700});
  await output(join(dir,"primary.sql"),plan.primary.join("\n")+"\n");
  await output(join(dir,"witness.sql"),plan.witness.join("\n")+"\n");
  await output(join(dir,"receipt.json"),envelope(plan.head));
  console.log("Verified restore plan for head "+plan.head.head);
} else {
  const t=await target(label);
  if (operation==="credentials") {
    const dir=resolve(value("--out"));
    await mkdir(dir,{mode:0o700});
    const keys=await crypto.subtle.generateKey({name:"ECDSA",namedCurve:"P-256"},true,["sign","verify"]);
    const pub=await crypto.subtle.exportKey("jwk",keys.publicKey);
    const key={kty:pub.kty,crv:pub.crv,x:pub.x,y:pub.y};
    const privateKey=await crypto.subtle.exportKey("jwk",keys.privateKey);
    const code=secret();
    await output(join(dir,"worker-secrets.json"),envelope({
      SIGNING_PRIVATE_JWK:JSON.stringify(privateKey),CURSOR_SECRET:secret(),PASSKEY_ENROLLMENT_HASH:await digest(code)
    }));
    await output(join(dir,"enrollment.txt"),code+"\n");
    await output(join(dir,"public-key.json"),envelope(key));
    console.log("Account "+t.spec.owner_id+" · public key ID "+(await digest(canonical(key))).slice(0,32));
  } else if (operation==="dry-run") {
    call(t,["deploy","--dry-run","--outdir",join(t.dir,"dry-build")]);
  } else if (operation==="local-migrate") {
    for (const binding of bindings) call(t,["d1","migrations","apply",binding,"--local","--persist-to",join(t.dir,"local-state")]);
  } else if (operation==="diagnose") {
    if (has("--remote-read")) remoteApproval(t);
    const result=Object.fromEntries(bindings.map((binding,i)=>{
      const read=sql(t,binding,storage[i],has("--remote-read"));
      return [binding,{values:read.results[0],physical_bytes:read.meta?.size_after ?? null}];
    }));
    console.log(envelope(result));
  } else if (operation==="backup") {
    if (has("--remote-read")) remoteApproval(t);
    const exported=await exportArchive({
      select:(binding,query)=>sql(t,binding,query,has("--remote-read")).results,
      account:t.spec.owner_id,publicKey:await jsonFile(value("--public-key")),
      trust:{keyId:value("--key-id"),expectedHead:value("--head")}
    });
    const data=envelope(exported);
    await output(resolve(value("--out")),data);
    console.log("Verified backup at head "+exported.head+"\nSave SHA-256 separately: "+await digest(data));
  } else {
    let plan=plans[operation];
    if (operation==="rollback") {
      const version=args[0];
      assert.match(version ?? "",UUID);
      assert.ok(t.spec.rollback_versions.includes(version),"Rollback target was not explicitly approved for the current schema");
      plan=[...plans.pause,["rollback",version,"--yes"]];
    }
    assert.ok(plan,"Use prepare, credentials, dry-run, local-migrate, diagnose, backup, restore-plan, init, update, pause, resume or rollback");
    if (!has("--apply")) console.log(envelope({origin:t.origin,fixture:t.spec.fixture,plan}));
    else {
      remoteApproval(t);
      if (["init","update"].includes(operation)) call(t,["deploy","--dry-run","--outdir",join(t.dir,"dry-build")]);
      if (operation==="resume") verifiedHeads(t);
      if (operation==="update" || operation==="rollback") {
        call(t,plan.shift()); // Stay paused if the saved point is missing or stale.
        const head=verifiedHeads(t);
        if (head) {
          const archive=await readArchive(value("--backup"),value("--archive-sha"));
          assert.equal(archive.account,t.spec.owner_id);
          await verifyArchive(archive,{keyId:value("--key-id"),expectedHead:head});
        }
      }
      for (const command of plan) {
        if (operation==="init" && command[0]==="deploy") {
          assert.equal(verifiedHeads(t),null,"Use update with a verified backup for an existing campaign");
        }
        call(t,command);
      }
    }
  }
}
