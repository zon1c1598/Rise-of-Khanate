import { b64, canonical, digest, requireThat, unb64 } from "./http.mjs";

const encoder = new TextEncoder();
const algorithm = {name:"ECDSA",namedCurve:"P-256"};
const signature = {name:"ECDSA",hash:"SHA-256"};

async function keys(env, privateNeeded = false) {
  let raw;
  try { raw = JSON.parse(env.SIGNING_PRIVATE_JWK); } catch {}
  requireThat(raw?.kty === "EC" && raw.crv === "P-256" && raw.x && raw.y && raw.d,503,"signing_key_not_configured");
  const publicJwk = {kty:"EC",crv:"P-256",x:raw.x,y:raw.y};
  const kid = (await digest(canonical(publicJwk))).slice(0,32);
  return {publicJwk,kid,privateKey:privateNeeded ? await crypto.subtle.importKey("jwk",raw,algorithm,false,["sign"]) : null};
}

export async function publicKeys(env) {
  const {publicJwk,kid} = await keys(env);
  return {keys:[{...publicJwk,kid,use:"sig",alg:"ES256"}]};
}

async function seal(env, fields) {
  const {privateKey,kid} = await keys(env,true);
  const signed = {...fields,key_id:kid};
  const sig = await crypto.subtle.sign(signature,privateKey,encoder.encode(canonical(signed)));
  return {...signed,signature:b64(sig)};
}

async function checkedReceipt(env, receipt, account) {
  const {publicJwk,kid} = await keys(env);
  requireThat(receipt?.account_ref === account && receipt.key_id === kid && typeof receipt.signature === "string",
    503,"witness_invalid");
  const {signature:encoded,...fields} = receipt;
  const key = await crypto.subtle.importKey("jwk",publicJwk,algorithm,false,["verify"]);
  requireThat(await crypto.subtle.verify(signature,key,unb64(encoded),encoder.encode(canonical(fields))),503,"witness_invalid");
  return receipt;
}

const pointerKey = account => "heads/" + account;
const receiptKey = (account, id) => "receipts/" + account + "/" + id;
const checkpointKey = (account, id, part) => "checkpoints/" + account + "/" + id + "/" + part;

export async function witnessHead(env, account) {
  const object = await env.WITNESS.get(pointerKey(account));
  if (!object) return null;
  return {etag:object.httpEtag ?? '"' + object.etag + '"', receipt:await checkedReceipt(env,await object.json(),account)};
}

export async function witnessedReceipt(env, account, id) {
  const object = await env.WITNESS.get(receiptKey(account,id));
  return object ? checkedReceipt(env,await object.json(),account) : null;
}

async function immutable(env, path, value) {
  await env.WITNESS.put(path,value,{onlyIf:new Headers({"If-None-Match":"*"})});
  const object = await env.WITNESS.get(path);
  requireThat(object && await digest(await object.arrayBuffer()) === await digest(value),503,"witness_object_conflict");
}

export async function attest(env, account, descriptor, checkpoint) {
  const existing = await witnessHead(env,account);
  if (existing?.receipt.commit_id === descriptor.commit_id) return existing.receipt;
  requireThat((existing?.receipt.commit_id ?? null) === descriptor.parent_head,409,"witness_head_mismatch");
  const checkpointId = descriptor.checkpoint_id;
  for (const [i,part] of checkpoint.chunks.entries()) {
    await immutable(env,checkpointKey(account,checkpointId,i),part);
  }
  await immutable(env,checkpointKey(account,checkpointId,"manifest"),encoder.encode(canonical(checkpoint.manifest)));
  let receipt = await witnessedReceipt(env,account,descriptor.commit_id);
  if (!receipt) {
    const proposed = await seal(env,descriptor);
    await env.WITNESS.put(receiptKey(account,descriptor.commit_id),canonical(proposed),{onlyIf:new Headers({"If-None-Match":"*"})});
    receipt = await witnessedReceipt(env,account,descriptor.commit_id);
  }
  requireThat(receipt && Object.keys(descriptor).every(key => receipt[key] === descriptor[key]),503,"witness_descriptor_conflict");
  await env.WITNESS.put(pointerKey(account),canonical(receipt),{
    onlyIf: new Headers(existing ? {"If-Match":existing.etag} : {"If-None-Match":"*"})
  });
  const final = await witnessHead(env,account);
  requireThat(final?.receipt.commit_id === descriptor.commit_id,409,"witness_head_mismatch");
  return final.receipt;
}

export async function backedPart(env, account, id, index) {
  const head = await witnessHead(env,account);
  requireThat(head?.receipt.checkpoint_id === id,404,"checkpoint_not_current");
  return checkpointPart(env,head.receipt,index);
}

export async function checkpointPart(env, receipt, index) {
  const account = receipt.account_ref, id = receipt.checkpoint_id;
  const manifestObject = await env.WITNESS.get(checkpointKey(account,id,"manifest"));
  requireThat(manifestObject,503,"witness_checkpoint_missing");
  const manifest = await manifestObject.json();
  requireThat(manifest.world_id === receipt.world_id && manifest.sha256 === receipt.checkpoint_sha256 &&
    await digest(canonical(manifest)) === receipt.manifest_sha256,503,"witness_checkpoint_corrupt");
  if (index === null) return manifest;
  requireThat(manifest.parts[index],404,"unknown_part");
  const object = await env.WITNESS.get(checkpointKey(account,id,index));
  requireThat(object,503,"witness_checkpoint_missing");
  const buffer = await object.arrayBuffer();
  requireThat(buffer.byteLength === manifest.parts[index].octets &&
    await digest(buffer) === manifest.parts[index].sha256,503,"witness_checkpoint_corrupt");
  return buffer;
}


const registryKey = (account,id) => "registry/" + account + "/" + id;

export async function registryRecord(env,account,id) {
  const object = await env.WITNESS.get(registryKey(account,id));
  return object ? checkedReceipt(env,await object.json(),account) : null;
}

export async function preserveRegistry(env, descriptor, row, revisions) {
  const data = {account_ref:descriptor.account_ref, commit_id:descriptor.commit_id,
    world_id:descriptor.world_id, checkpoint_sha256:descriptor.checkpoint_sha256, row, revisions};
  const path = registryKey(data.account_ref,data.commit_id);
  if (!await registryRecord(env,data.account_ref,data.commit_id)) {
    await env.WITNESS.put(path,canonical(await seal(env,data)),{onlyIf:new Headers({"If-None-Match":"*"})});
  }
  const recorded = await registryRecord(env,data.account_ref,data.commit_id);
  requireThat(recorded && Object.keys(data).every(k => canonical(recorded[k]) === canonical(data[k])),
    503,"registry_record_conflict");
}
