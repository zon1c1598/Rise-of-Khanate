import { b64, bytes, canonical, digest, requireThat, unb64 } from "./http.mjs";

import {witnessStore} from "./witness-store.mjs";

const encoder = new TextEncoder();
const algorithm = {name:"ECDSA",namedCurve:"P-256"};
const signature = {name:"ECDSA",hash:"SHA-256"};

let cachedSigning;

async function signingMaterial(source) {
  let raw;
  try { raw = JSON.parse(source); } catch {}
  requireThat(raw?.kty === "EC" && raw.crv === "P-256" && raw.x && raw.y && raw.d,503,"signing_key_not_configured");
  const publicJwk = {kty:"EC",crv:"P-256",x:raw.x,y:raw.y};
  return {raw,publicJwk,kid:(await digest(canonical(publicJwk))).slice(0,32)};
}

async function keys(env) {
  const source = env.SIGNING_PRIVATE_JWK;
  if (!cachedSigning || cachedSigning.source !== source) cachedSigning = {source,material:signingMaterial(source)};
  return cachedSigning.material;
}

export async function publicKeys(env) {
  const {publicJwk,kid} = await keys(env);
  return {keys:[{...publicJwk,kid,use:"sig",alg:"ES256"}]};
}

export async function seal(env, fields) {
  const material = await keys(env);
  material.signer ??= crypto.subtle.importKey("jwk",material.raw,algorithm,false,["sign"]);
  const {kid} = material;
  const signed = {...fields,key_id:kid};
  const sig = await crypto.subtle.sign(signature,await material.signer,encoder.encode(canonical(signed)));
  return {...signed,signature:b64(sig)};
}

export async function checkedReceipt(env, receipt, account) {
  const material = await keys(env);
  const {publicJwk,kid} = material;
  requireThat(receipt?.account_ref === account && receipt.key_id === kid && typeof receipt.signature === "string",
    503,"witness_invalid");
  const {signature:encoded,...fields} = receipt;
  material.verifier ??= crypto.subtle.importKey("jwk",publicJwk,algorithm,false,["verify"]);
  requireThat(await crypto.subtle.verify(signature,await material.verifier,unb64(encoded),encoder.encode(canonical(fields))),503,"witness_invalid");
  return receipt;
}

const pointerKey = account => "heads/" + account;
const receiptKey = (account, id) => "receipts/" + account + "/" + id;
const blockKey = (account, hash) => "blocks-v1/" + account + "/" + hash;
const checkpointKey = (account, id, part) => "checkpoints/" + account + "/" + id + "/" + part;

export async function witnessHead(env, account) {
  const object = await witnessStore(env).get(pointerKey(account));
  if (!object) return null;
  return {etag:object.httpEtag ?? '"' + object.etag + '"', receipt:await checkedReceipt(env,await object.json(),account)};
}

export async function witnessedReceipt(env, account, id) {
  const object = await witnessStore(env).get(receiptKey(account,id));
  return object ? checkedReceipt(env,await object.json(),account) : null;
}

async function immutable(env, path, value) {
  await witnessStore(env).put(path,value,{onlyIf:new Headers({"If-None-Match":"*"})});
  const object = await witnessStore(env).get(path);
  requireThat(object && await digest(await object.arrayBuffer()) === await digest(value),503,"witness_object_conflict");
}

async function archivedChunk(object, length) {
  requireThat(object,503,"witness_checkpoint_missing");
  if (object.customMetadata?.codec === "gzip") {
    try {
      return (await bytes(new Response(object.body.pipeThrough(new DecompressionStream("gzip"))),length)).buffer;
    } catch {
      requireThat(false,503,"witness_checkpoint_corrupt");
    }
  }
  requireThat(!object.customMetadata?.codec && object.size === length,503,"witness_checkpoint_corrupt");
  return object.arrayBuffer();
}

async function packChunk(original) {
  const stream = new Blob([original]).stream().pipeThrough(new CompressionStream("gzip"));
  const packed = await new Response(stream).arrayBuffer();
  return packed.byteLength < original.length ? {content:packed,metadata:{codec:"gzip"}} : {content:original};
}

async function validateChunk(object, part) {
  const saved = await archivedChunk(object,part.octets);
  requireThat(saved.byteLength === part.octets && await digest(saved) === part.sha256,503,"witness_checkpoint_corrupt");
  return saved;
}

async function archiveChunks(env, account, checkpoint) {
  const store = witnessStore(env);
  const parts = new Map(checkpoint.manifest.parts.map(part => [blockKey(account,part.sha256),part]));
  const existing = store.getMany ? await store.getMany([...parts.keys()]) : null;
  const staged = [];
  for (const [path,part] of parts) {
    const already = existing ? existing.get(path) : await store.get(path);
    if (already) {
      await validateChunk(already,part);
      continue;
    }
    const {content,metadata} = await packChunk(checkpoint.chunks[part.index]);
    if (store.putMany) {
      staged.push({path,content,metadata,part});
    } else {
      await store.put(path,content,{onlyIf:new Headers({"If-None-Match":"*"}),
        ...(metadata ? {customMetadata:metadata} : {})});
      await validateChunk(await store.get(path),part);
    }
  }
  if (staged.length) {
    await store.putMany(staged);
    const found = await store.getMany(staged.map(object => object.path));
    for (const {path,part} of staged) await validateChunk(found.get(path),part);
  }
}

export async function attest(env, account, descriptor, checkpoint) {
  const existing = await witnessHead(env,account);
  if (existing?.receipt.commit_id === descriptor.commit_id) return existing.receipt;
  requireThat((existing?.receipt.commit_id ?? null) === descriptor.parent_head,409,"witness_head_mismatch");
  const checkpointId = descriptor.checkpoint_id;
  await archiveChunks(env,account,checkpoint);
  await immutable(env,checkpointKey(account,checkpointId,"manifest"),encoder.encode(canonical(checkpoint.manifest)));
  let receipt = await witnessedReceipt(env,account,descriptor.commit_id);
  if (!receipt) {
    const proposed = await seal(env,descriptor);
    await witnessStore(env).put(receiptKey(account,descriptor.commit_id),canonical(proposed),{onlyIf:new Headers({"If-None-Match":"*"})});
    receipt = await witnessedReceipt(env,account,descriptor.commit_id);
  }
  requireThat(receipt && Object.keys(descriptor).every(key => receipt[key] === descriptor[key]),503,"witness_descriptor_conflict");
  await witnessStore(env).put(pointerKey(account),canonical(receipt),{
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

async function checkpointManifest(env, receipt) {
  const account = receipt.account_ref, id = receipt.checkpoint_id;
  const manifestObject = await witnessStore(env).get(checkpointKey(account,id,"manifest"));
  requireThat(manifestObject,503,"witness_checkpoint_missing");
  const manifest = await manifestObject.json();
  requireThat(manifest.world_id === receipt.world_id && manifest.sha256 === receipt.checkpoint_sha256 &&
    await digest(canonical(manifest)) === receipt.manifest_sha256,503,"witness_checkpoint_corrupt");
  return manifest;
}

async function readChunk(env, receipt, manifest, index) {
  requireThat(manifest.parts[index],404,"unknown_part");
  const store = witnessStore(env);
  const object = await store.get(blockKey(receipt.account_ref,manifest.parts[index].sha256)) ??
    await store.get(checkpointKey(receipt.account_ref,receipt.checkpoint_id,index));
  return validateChunk(object,manifest.parts[index]);
}


export async function checkpointPart(env, receipt, index) {
  const manifest = await checkpointManifest(env,receipt);
  return index === null ? manifest : readChunk(env,receipt,manifest,index);
}

export async function checkpointParts(env, receipt, manifest) {
  requireThat(manifest.world_id === receipt.world_id && manifest.sha256 === receipt.checkpoint_sha256 &&
    await digest(canonical(manifest)) === receipt.manifest_sha256,503,"witness_checkpoint_corrupt");
  const store = witnessStore(env);
  const chunks = [];
  const key = part => blockKey(receipt.account_ref,part.sha256);
  const batch = store.getMany && await store.getMany(manifest.parts.map(key));
  for (const part of manifest.parts) {
    const object = batch?.get(key(part));
    chunks.push(object ? await validateChunk(object,part) : await readChunk(env,receipt,manifest,part.index));
  }
  return chunks;
}

const registryKey = (account,id) => "registry/" + account + "/" + id;

export async function registryRecord(env,account,id) {
  const object = await witnessStore(env).get(registryKey(account,id));
  return object ? checkedReceipt(env,await object.json(),account) : null;
}

export async function preserveRegistry(env, descriptor, row, revisions) {
  const data = {account_ref:descriptor.account_ref, commit_id:descriptor.commit_id,
    world_id:descriptor.world_id, checkpoint_sha256:descriptor.checkpoint_sha256, row, revisions};
  const path = registryKey(data.account_ref,data.commit_id);
  if (!await registryRecord(env,data.account_ref,data.commit_id)) {
    await witnessStore(env).put(path,canonical(await seal(env,data)),{onlyIf:new Headers({"If-None-Match":"*"})});
  }
  const recorded = await registryRecord(env,data.account_ref,data.commit_id);
  requireThat(recorded && Object.keys(data).every(k => canonical(recorded[k]) === canonical(data[k])),
    503,"registry_record_conflict");
}
