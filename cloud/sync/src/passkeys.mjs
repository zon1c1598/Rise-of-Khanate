import {generateAuthenticationOptions, generateRegistrationOptions, verifyAuthenticationResponse,
  verifyRegistrationResponse} from "@simplewebauthn/server";
import {phone} from "./auth.mjs";
import {b64,body,digest,fields,HEX,json,match,one,Problem,query,requireThat,rows,sameSecret,secret,unb64,uuid,UUID} from "./http.mjs";
import {rateLimit} from "./limits.mjs";
import {accountPage} from "./passkey-page.mjs";

const TOKEN = /^[A-Za-z0-9_-]{43}$/;
const RECOVERY = /^[A-Za-z0-9_-]{22}$/;
const CREDENTIAL = /^[A-Za-z0-9_-]{8,1400}$/;
const MODES = ["enroll","login","add","recover"];
const SESSION_MS = 3600000;
const CHALLENGE_MS = 180000;
const ES256 = -7;

export function passkeyOrigin(env, local = false) {
  const url = new URL(env.PUBLIC_ORIGIN);
  const expected = local ? url.hostname === "localhost" && Boolean(url.port)
    : !url.port && /^[a-z0-9-]+\.[a-z0-9-]+\.workers\.dev$/.test(url.hostname);
  requireThat(url.origin === env.PUBLIC_ORIGIN && url.protocol === "https:" && expected &&
    !env.BOOTSTRAP_ACCOUNT && !env.BOOTSTRAP_TOKEN && UUID.test(env.PASSKEY_OWNER_ID ?? ""),
    503,"passkey_configuration");
  return url;
}

const identity = (env,account) => one(env.SYNC_DB,"SELECT generation FROM owner_identity WHERE account_id=?",account);
const credential = (env,account,id) => one(env.SYNC_DB,
  "SELECT * FROM owner_passkeys WHERE account_id=? AND credential_id=?",account,id);
const cookie = (value,age) => "__Host-session="+value+"; Path=/; Secure; HttpOnly; SameSite=Strict; Max-Age="+age;
const userId = account => new TextEncoder().encode(account);
const currentOnly = (request,env) => requireThat(request.headers.get("origin") === env.PUBLIC_ORIGIN &&
  !["cross-site","same-site"].includes(request.headers.get("sec-fetch-site")),403,"unexpected_origin");

async function options(request,env,mode) {
  const account = env.PASSKEY_OWNER_ID, db = env.SYNC_DB, input = await body(request,4096);
  fields(input,mode === "enroll" || mode === "recover" ? ["code"] : []);
  const owner = await identity(env,account);
  let evidence = null;
  if (mode === "enroll") {
    requireThat(!owner && typeof input.code === "string" && TOKEN.test(input.code) && HEX.test(env.PASSKEY_ENROLLMENT_HASH ?? "") &&
      await sameSecret(await digest(input.code),env.PASSKEY_ENROLLMENT_HASH),403,"owner_enrollment_closed");
    evidence=env.PASSKEY_ENROLLMENT_HASH;
  } else {
    requireThat(owner,403,"owner_unavailable");
    if (mode === "add") evidence = (await phone(request,env)).token_hash;
    if (mode === "recover") {
      match(input.code,RECOVERY,"invalid_recovery_code");
      evidence = await digest(input.code);
      requireThat(await one(db,"SELECT 1 FROM owner_recovery_codes WHERE account_id=? AND code_hash=?",account,evidence),
        403,"invalid_recovery_code");
    }
  }
  const rpID = new URL(env.PUBLIC_ORIGIN).hostname;
  const result = mode === "login" ? await generateAuthenticationOptions({rpID,userVerification:"required",timeout:CHALLENGE_MS})
    : await generateRegistrationOptions({rpName:"Rise of Khanate",rpID,userID:userId(account),
      userName:"Владелец Rise of Khanate",attestationType:"none",timeout:CHALLENGE_MS,supportedAlgorithmIDs:[ES256],
      authenticatorSelection:{residentKey:"required",userVerification:"required"},
      excludeCredentials:(await rows(db,"SELECT credential_id FROM owner_passkeys WHERE account_id=?",account)).map(x=>({id:x.credential_id}))});
  const browser=secret();
  await query(db,"INSERT INTO owner_challenges VALUES (?,?,?,?,?,?,?)",
    await digest(result.challenge),await digest(browser),account,mode,owner?.generation ?? 0,evidence,Date.now()+CHALLENGE_MS).run();
  return json(result,200,{"Set-Cookie":"__Host-webauthn="+browser+"; Path=/; Secure; HttpOnly; SameSite=Strict; Max-Age=180"});
}

function inputProof(input,mode) {
  fields(input,["response"], mode === "login" ? [] : ["label"]);
  const r = input.response;
  requireThat(r && typeof r === "object" && r.type === "public-key" &&
    typeof r.id === "string" && CREDENTIAL.test(r.id) && r.id === r.rawId &&
    typeof r.response?.clientDataJSON === "string",422,"invalid_credential");
  let client;
  try { client=JSON.parse(new TextDecoder("utf-8",{fatal:true}).decode(unb64(r.response.clientDataJSON))); }
  catch { throw new Problem(422,"invalid_client_data"); }
  requireThat(client && typeof client.challenge === "string" && TOKEN.test(client.challenge) &&
    (client.crossOrigin === undefined || client.crossOrigin === false) && client.topOrigin === undefined,403,"invalid_client_data");
  return {r,challenge:client.challenge};
}

async function transact(env,session,mode,statements,counter=null) {
  const {account_id:account,generation,evidence} = session, db = env.SYNC_DB;
  try {
    return await db.batch([
      query(db,"INSERT INTO owner_gate VALUES (?,?,?,?,?)",account,mode,generation,evidence,counter),
      ...statements,query(db,"DELETE FROM owner_gate WHERE account_id=?",account)
    ]);
  } catch (error) {
    if (/owner_race|owner_key_limit|UNIQUE constraint/.test(String(error))) throw new Problem(409,"owner_conflict");
    throw error;
  }
}

function rotateCodes(db,account) {
  const codes = Array.from({length:8},()=>secret(16));
  return Promise.all(codes.map(async code=> query(db,"INSERT INTO owner_recovery_codes VALUES (?,?)",account,await digest(code))))
    .then(statements=>({codes,statements:[query(db,"DELETE FROM owner_recovery_codes WHERE account_id=?",account),...statements]}));
}

function fenceDevices(db,account) {
  return [
    query(db,"UPDATE devices SET revoked=1 WHERE account_id=? AND revoked=0",account),
    query(db,"DELETE FROM owner_devices WHERE account_id=?",account),
    query(db,"UPDATE accounts SET epoch=epoch+1 WHERE account_id=?",account),
    query(db,"UPDATE campaigns SET writer_epoch=(SELECT epoch FROM accounts WHERE account_id=?) WHERE account_id=?",account,account),
    query(db,"UPDATE pairing_requests SET state='denied' WHERE account_id=? AND state='approved'",account)
  ];
}

async function finish(request,env,mode) {
  const db = env.SYNC_DB, account=env.PASSKEY_OWNER_ID, input=await body(request,16384);
  const {r,challenge} = inputProof(input,mode);
  const label = input.label ?? "Ключ доступа";
  requireThat(typeof label === "string" && label.trim().length > 0 && label.length <= 64,422,"invalid_key_label");
  const browser=request.headers.get("cookie")?.match(/(?:^|;\s*)__Host-webauthn=([^;]+)/)?.[1];
  requireThat(typeof browser === "string" && TOKEN.test(browser),403,"missing_challenge_cookie");
  const claim=await one(db,"DELETE FROM owner_challenges WHERE challenge_hash=? AND browser_hash=? AND account_id=? AND mode=? AND expires_at_ms>? RETURNING *",
    await digest(challenge),await digest(browser),account,mode,Date.now());
  requireThat(claim,409,"challenge_consumed_or_expired");
  if (mode === "enroll") requireThat(await sameSecret(claim.evidence,env.PASSKEY_ENROLLMENT_HASH),403,"owner_enrollment_closed");
  if (mode === "add") requireThat((await phone(request,env)).token_hash === claim.evidence,403,"challenge_session_mismatch");
  const verification={response:r,expectedChallenge:challenge,expectedOrigin:env.PUBLIC_ORIGIN,
    expectedRPID:new URL(env.PUBLIC_ORIGIN).hostname,requireUserVerification:true};
  const now=Date.now(), token=secret(), csrf=secret();
  const statements=[];
  let keyId, counter=null, recoveryCodes;
  if (mode === "login") {
    const old=await credential(env,account,r.id);
    requireThat(old && r.response.userHandle === b64(userId(account)),401,"invalid_passkey");
    let proof;
    try {
      proof=await verifyAuthenticationResponse({...verification,
        credential:{id:old.credential_id,publicKey:unb64(old.public_key),counter:old.counter}});
    } catch { throw new Problem(401,"invalid_passkey"); }
    requireThat(proof.verified,401,"invalid_passkey");
    keyId=old.credential_id;
    claim.evidence=keyId;
    counter=old.counter;
    statements.push(query(db,"UPDATE owner_passkeys SET counter=? WHERE credential_id=?",proof.authenticationInfo.newCounter,keyId));
  } else {
    let proof;
    try { proof=await verifyRegistrationResponse({...verification,supportedAlgorithmIDs:[ES256],requireUserPresence:true}); }
    catch { throw new Problem(401,"invalid_passkey"); }
    requireThat(proof.verified && proof.registrationInfo?.fmt === "none",401,"invalid_passkey");
    const {credential:key} = proof.registrationInfo;
    requireThat(key.id === r.id,401,"invalid_passkey");
    keyId=key.id;
    if (mode === "enroll" || mode === "recover") {
      if (mode === "enroll") {
        statements.push(query(db,"INSERT OR IGNORE INTO accounts(account_id) VALUES (?)",account),
          query(db,"INSERT INTO owner_identity VALUES (?,1)",account));
      } else {
        statements.push(query(db,"UPDATE owner_identity SET generation=generation+1 WHERE account_id=?",account),
          query(db,"DELETE FROM owner_passkeys WHERE account_id=?",account));
      }
      statements.push(...fenceDevices(db,account));
      const backup=await rotateCodes(db,account);
      recoveryCodes=backup.codes;
      statements.push(...backup.statements);
    }
    statements.push(query(db,"INSERT INTO owner_passkeys VALUES (?,?,?,?,?,?)",account,key.id,b64(key.publicKey),key.counter,label.trim(),now));
  }
  if (mode === "add") {
    await transact(env,claim,mode,statements);
    return json({credential_id:keyId},201);
  }
  statements.push(query(db,"DELETE FROM owner_sessions WHERE account_id=? AND session_id IN "+
    "(SELECT session_id FROM owner_sessions WHERE account_id=? ORDER BY created_ms DESC,session_id DESC LIMIT -1 OFFSET 15)",account,account),
    query(db,"INSERT INTO owner_sessions VALUES (?,?,?,?,?,?,?)",await digest(token),account,uuid(),keyId,csrf,now,now+SESSION_MS));
  await transact(env,claim,mode,statements,counter);
  return json({csrf,...(recoveryCodes ? {recovery_codes:recoveryCodes} : {})},201,{"Set-Cookie":cookie(token,3600)});
}

async function manage(request,env,action) {
  const db=env.SYNC_DB;
  const session=await phone(request,env,request.method!=="GET");
  const account=session.account_id;
  if (action === "status") {
    await rateLimit(request,env,"passkey_status",120,account);
    const [passkeys,sessions,devices]=await Promise.all([
      rows(db,"SELECT credential_id,label,created_ms FROM owner_passkeys WHERE account_id=? ORDER BY created_ms",account),
      rows(db,"SELECT session_id,credential_id,created_ms,expires_at_ms FROM owner_sessions WHERE account_id=? AND expires_at_ms>? ORDER BY created_ms DESC",account,Date.now()),
      rows(db,"SELECT d.device_id,d.role,p.label FROM owner_devices m JOIN devices d USING(account_id,device_id) "+
        "LEFT JOIN pairing_requests p ON p.device_id=d.device_id AND p.account_id=d.account_id "+
        "WHERE m.account_id=? AND d.revoked=0",account)
    ]);
    return json({csrf:session.csrf,current_session:session.session_id,passkeys,sessions,devices});
  }
  if (action === "logout") {
    await query(db,"DELETE FROM owner_sessions WHERE token_hash=?",session.token_hash).run();
    return json({ok:true},200,{"Set-Cookie":cookie("",0)});
  }
  const input=await body(request,4096);
  const statements=[];
  let output={ok:true};
  if (action === "codes") {
    fields(input,[]);
    const backup=await rotateCodes(db,account);
    statements.push(...backup.statements);
    output={recovery_codes:backup.codes};
  } else {
    fields(input,["id"]);
    if (action==="passkeys") {
      match(input.id,CREDENTIAL);
      statements.push(query(db,"DELETE FROM owner_passkeys WHERE account_id=? AND credential_id=? "+
        "AND (SELECT count(*) FROM owner_passkeys WHERE account_id=?)>1",account,input.id,account));
    } else if (action==="sessions") {
      match(input.id,UUID);
      statements.push(query(db,"DELETE FROM owner_sessions WHERE account_id=? AND session_id=?",account,input.id));
    } else {
      match(input.id,UUID);
      const target=await one(db,"SELECT d.role FROM devices d JOIN owner_devices m USING(account_id,device_id) "+
        "WHERE d.account_id=? AND d.device_id=? AND d.revoked=0",account,input.id);
      requireThat(target,404,"device_not_found");
      if (target.role==="writer") statements.push(
        query(db,"UPDATE accounts SET epoch=epoch+1 WHERE account_id=? AND EXISTS(SELECT 1 FROM devices "+
          "WHERE account_id=? AND device_id=? AND revoked=0)",account,account,input.id),
        query(db,"UPDATE campaigns SET writer_epoch=(SELECT epoch FROM accounts WHERE account_id=?) WHERE account_id=?",account,account),
        query(db,"UPDATE pairing_requests SET state='denied' WHERE account_id=? AND state='approved'",account));
      statements.push(query(db,"UPDATE devices SET revoked=1 WHERE account_id=? AND device_id=? AND revoked=0",account,input.id));
    }
  }
  const results=await transact(env,{...session,evidence:session.token_hash},"manage",statements);
  requireThat(action !== "passkeys" || results[1].meta.changes === 1,409,"last_or_missing_passkey");
  return json(output);
}

export async function passkeyRoute(request,env,path) {
  if (path === "/account" && request.method === "GET") return accountPage();
  if (!path.startsWith("/v2/auth/")) return null;
  const segments=path.slice(9).split("/");
  if (request.method === "GET" && segments.join("/")==="status") {
    requireThat(!["cross-site","same-site"].includes(request.headers.get("sec-fetch-site")),403,"unexpected_origin");
    return manage(request,env,"status");
  }
  if (request.method !== "POST") return json({code:"not_found"},404);
  currentOnly(request,env);
  await rateLimit(request,env,"passkeys_account",40,env.PASSKEY_OWNER_ID);
  await rateLimit(request,env,"passkeys_origin",20);
  const [mode,step]=segments;
  if (segments.length === 2 && MODES.includes(mode)) {
    if (step==="options") return options(request,env,mode);
    if (step==="finish") return finish(request,env,mode);
  }
  if (segments.length === 1 && ["logout","codes","passkeys","sessions","devices"].includes(mode)) return manage(request,env,mode);
  return json({code:"not_found"},404);
}
