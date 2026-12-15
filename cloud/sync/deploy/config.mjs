import assert from "node:assert/strict";
import {copyFile,mkdir,readdir,readFile,stat,writeFile} from "node:fs/promises";
import {join,resolve} from "node:path";
import {fileURLToPath} from "node:url";
import {UUID} from "../src/http.mjs";

export const root=fileURLToPath(new URL("../",import.meta.url));
const slug=/^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$/;
const account=/^[0-9a-f]{32}$/;
const denied=/^(?:\.|_|node_modules$)|\.(?:map|pem|key|pfx|sql|sqlite|zip)$/i;
const fixturePath=fileURLToPath(new URL("./fixture",import.meta.url));

export function artifactDir(label) {
  assert.match(label ?? "",slug,"Invalid artifact label");
  return join(root,".owner",label);
}

export function workerConfig(spec) {
  assert.match(spec.worker ?? "",slug);
  assert.match(spec.subdomain ?? "",slug);
  assert.match(spec.account_id ?? "",account);
  assert.match(spec.owner_id ?? "",UUID);
  assert.ok(typeof spec.fixture==="boolean");
  for (const [name,db] of Object.entries({primary:spec.primary,witness:spec.witness})) {
    assert.match(db?.id ?? "",UUID,name+" D1 ID");
    assert.match(db?.name ?? "",slug,name+" D1 name");
  }
  assert.notEqual(spec.primary.id,spec.witness.id,"Use two distinct databases");
  assert.notEqual(spec.primary.name,spec.witness.name);
  const base = "https://"+spec.worker+"."+spec.subdomain+".workers.dev";
  return {
    name:spec.worker,main:"../../src/worker-passkey.mjs",account_id:spec.account_id,
    compatibility_date:"2025-12-10",compatibility_flags:["nodejs_compat"],
    workers_dev:!spec.fixture,preview_urls:false,
    vars:{SYNC_PROFILE:"passkey",PUBLIC_ORIGIN:base,PASSKEY_OWNER_ID:spec.owner_id},
    assets:{directory:"./assets",binding:"ASSETS",run_worker_first:true,html_handling:"auto-trailing-slash"},
    observability:{enabled:true,head_sampling_rate:1,logs:{enabled:true,invocation_logs:true}},
    triggers:{crons:["19 3 * * *"]},
    d1_databases:[
      {binding:"SYNC_DB",database_name:spec.primary.name,database_id:spec.primary.id,migrations_dir:"../../migrations"},
      {binding:"WITNESS_DB",database_name:spec.witness.name,database_id:spec.witness.id,migrations_dir:"../../witness-migrations"}
    ]
  };
}

async function copyAssets(input,output,counts) {
  await mkdir(output);
  for (const entry of await readdir(input,{withFileTypes:true})) {
    assert.ok(!denied.test(entry.name) && /^[a-zA-Z0-9][a-zA-Z0-9._-]*$/.test(entry.name),
      "Unsupported or private-looking asset path: "+entry.name);
    if (entry.isDirectory()) await copyAssets(join(input,entry.name),join(output,entry.name),counts);
    else {
      assert.ok(entry.isFile(),"Symlinks and special files are excluded");
      assert.ok(++counts.files<=20000,"Workers Free asset count exceeded");
      assert.ok((await stat(join(input,entry.name))).size<=25*1024*1024,"Asset exceeds the Free per-file limit");
      await copyFile(join(input,entry.name),join(output,entry.name));
    }
  }
}

export async function prepare(label,spec) {
  const specFields=["worker","subdomain","account_id","owner_id","primary","witness","pwa_dir","rollback_versions"];
  for (const name of Object.keys(spec)) assert.ok(specFields.includes(name),"Unexpected input field "+name);
  const normalized={...spec,fixture:!spec.pwa_dir,rollback_versions:spec.rollback_versions ?? []};
  assert.ok(Array.isArray(normalized.rollback_versions) && normalized.rollback_versions.every(id=>UUID.test(id)));
  const config=workerConfig(normalized), dir=artifactDir(label);
  const source=normalized.fixture ? fixturePath : resolve(spec.pwa_dir);
  assert.ok((await stat(join(source,"index.html"))).isFile(),"PWA needs index.html");
  await mkdir(join(root,".owner"),{recursive:true,mode:0o700});
  await mkdir(dir,{mode:0o700});
  await mkdir(join(dir,"assets"));
  await copyAssets(source,join(dir,"assets","rpg"),{files:0});
  await writeFile(join(dir,"wrangler.json"),JSON.stringify(config,null,2)+"\n",{flag:"wx",mode:0o600});
  // Retain deployment identities only. No path to the operator's source tree or secrets.
  delete normalized.pwa_dir;
  await writeFile(join(dir,"target.json"),JSON.stringify(normalized,null,2)+"\n",{flag:"wx",mode:0o600});
  return {config,dir,fixture:normalized.fixture};
}

export async function target(label) {
  const dir=artifactDir(label);
  const spec=JSON.parse(await readFile(join(dir,"target.json"),"utf8"));
  const config=workerConfig(spec);
  assert.deepEqual(JSON.parse(await readFile(join(dir,"wrangler.json"),"utf8")),config,
    "Wrangler configuration must match the generated target");
  return {dir,spec,config,origin:config.vars.PUBLIC_ORIGIN,file:join(dir,"wrangler.json")};
}
