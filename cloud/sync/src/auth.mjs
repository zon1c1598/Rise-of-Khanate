import QRCode from "qrcode/lib/browser.js";
import { body, digest, fields, json, key, match, one, query, requireThat, sameSecret, secret, uuid, UUID } from "./http.mjs";

const ACCESS_SECONDS = 900;
const REFRESH_MS = 30 * 86400000;
const PAIR_MS = 300000;
const POLL_MS = 2000;
const TOKEN = /^[A-Za-z0-9_-]{43}$/;

const bearer = request => request.headers.get("authorization")?.match(/^Bearer ([A-Za-z0-9_-]+)$/)?.[1];

export async function authorize(request, env, role) {
  const token = bearer(request);
  requireThat(token && TOKEN.test(token), 401, "missing_access_token");
  const row = await one(env.SYNC_DB,
    "SELECT t.* FROM access_tokens t JOIN devices d USING(account_id,device_id) JOIN accounts a USING(account_id) " +
    "WHERE token_hash=? AND t.expires_at_ms>? AND d.revoked=0 AND t.role=d.role AND (t.role='publisher' OR t.epoch=a.epoch)" +
    (env.PASSKEY_AUTH ? " AND t.account_id=? AND EXISTS (SELECT 1 FROM owner_devices m WHERE m.account_id=t.account_id AND m.device_id=t.device_id)" +
      " AND (t.role='writer' OR EXISTS(SELECT 1 FROM owner_publisher_sessions p JOIN owner_sessions s ON s.token_hash=p.session_hash "+
      "WHERE p.token_hash=t.token_hash AND s.expires_at_ms>?))" : ""),
    await digest(token), Date.now(), ...(env.PASSKEY_AUTH ? [env.PASSKEY_OWNER_ID,Date.now()] : []));
  requireThat(row, 401, "invalid_access_token");
  requireThat(row.role === role, 403, "wrong_role");
  return row;
}

export async function phone(request, env, csrf = true) {
  const token = request.headers.get("cookie")?.match(/(?:^|;\s*)__Host-session=([^;]+)/)?.[1];
  requireThat(token && TOKEN.test(token), 401, "missing_phone_session");
  const sql = env.PASSKEY_AUTH
    ? "SELECT s.*,o.generation FROM owner_sessions s JOIN owner_identity o USING(account_id) WHERE token_hash=? AND expires_at_ms>? AND account_id=?"
    : "SELECT * FROM phone_sessions WHERE token_hash=? AND expires_at_ms>?";
  const session = await one(env.SYNC_DB,sql,await digest(token),Date.now(),...(env.PASSKEY_AUTH ? [env.PASSKEY_OWNER_ID] : []));
  requireThat(session, 401, "expired_phone_session");
  if (csrf) {
    requireThat(request.headers.get("origin") === env.PUBLIC_ORIGIN &&
      await sameSecret(request.headers.get("x-csrf-token"), session.csrf), 403, "csrf");
  }
  return session;
}

export async function startPairing(request, env) {
  const input = await body(request, 4096);
  fields(input, ["device_label"]);
  requireThat(typeof input.device_label === "string" && input.device_label.length >= 1 &&
    input.device_label.length <= 80, 422, "invalid_device_label");
  const deviceCode = secret();
  const userCode = secret(9);
  await query(env.SYNC_DB,
    "INSERT INTO pairing_requests(device_code_hash,user_code_hash,expires_at_ms,state,device_id,label) VALUES (?,?,?,'pending',?,?)",
    await digest(deviceCode), await digest(userCode), Date.now() + PAIR_MS, uuid(), input.device_label).run();
  const verification = new URL("/pair", env.PUBLIC_ORIGIN);
  const uri = verification.href;
  verification.searchParams.set("user_code", userCode);
  const complete = verification.href;
  const qr = await QRCode.toString(complete, {type: "svg", margin: 3, errorCorrectionLevel: "M"});
  return json({device_code: deviceCode, user_code: userCode, verification_uri: uri,
    verification_uri_complete: complete, expires_in: PAIR_MS / 1000, interval: POLL_MS / 1000, qr_svg: qr}, 201);
}

export async function pairingPage(request, env) {
  const session = await phone(request, env, false);
  const code = new URL(request.url).searchParams.get("user_code") ?? "";
  const row = await one(env.SYNC_DB,
    "SELECT label FROM pairing_requests WHERE user_code_hash=? AND state='pending' AND expires_at_ms>?",
    await digest(code), Date.now());
  if (!row) {
    return new Response('<!doctype html><html lang="ru"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">' +
      '<title>Код привязки недействителен</title><main><h1>Код больше не действует</h1>' +
      '<p>Откройте синхронизацию в игре и создайте новый код.</p><a href="/rpg/#settings">Вернуться в Workout RPG</a></main></html>',
      {status:404,headers:{"Content-Type":"text/html; charset=utf-8","Cache-Control":"no-store","Referrer-Policy":"no-referrer",
        "Content-Security-Policy":"default-src 'none'; frame-ancestors 'none'; base-uri 'none'"}});
  }
  const escape = value => value.replaceAll("&", "&amp;").replaceAll("<", "&lt;").replaceAll(">", "&gt;").replaceAll('"', "&quot;");
  const nonce = secret(18);
  return new Response('<!doctype html><html lang="ru"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">' +
    '<title>Привязка Rise of Khanate</title><style nonce="' + nonce + '">' +
    'body{margin:0;padding:24px;background:#12151b;color:#edf0f5;font:16px/1.5 system-ui,sans-serif}' +
    'main{max-width:34rem;margin:24px auto;border:1px solid #364050;border-radius:14px;background:#202630;padding:20px}' +
    'h1{margin:0;font-size:1.45rem}code{font-size:1.15rem;overflow-wrap:anywhere}' +
    'button{min-height:44px;margin:0 4px 8px 0;padding:8px 14px;border:0;border-radius:8px;font:inherit;font-weight:650}' +
    '#yes{background:#d5b161;color:#171309}#no{background:#343d4a;color:#edf0f5}</style>' +
    '<main id="pair" data-code="' + escape(code) + '" data-csrf="' + escape(session.csrf) +
    '"><h1>Привязка компьютера</h1><p>Сверьте код на компьютере.</p><p>' + escape(row.label) +
    '<br><code>' + escape(code) + '</code></p><button id="yes">Подтвердить</button> <button id="no">Отклонить</button>' +
    '<p id="status" role="status"></p><a href="/rpg/#settings" style="color:inherit">Вернуться в Workout RPG</a></main><script nonce="' + nonce + '">' +
    'const root = document.querySelector("#pair"); async function decide(approve) {' +
    'document.querySelectorAll("button").forEach(b=>b.disabled=true); let message="Не удалось отправить решение";' +
    'try { const r=await fetch("/v1/pairing/decision",{method:"POST",headers:{"Content-Type":"application/json","X-CSRF-Token":root.dataset.csrf},' +
    'body:JSON.stringify({user_code:root.dataset.code,approve})}); if(r.ok) message=approve?"Привязка подтверждена":"Привязка отклонена";' +
    'else if(r.status===409 || r.status===404) message="Код больше не действует. Создайте новый код в игре.";' +
    '} catch {} document.querySelector("#status").textContent=message; }' +
    'document.querySelector("#yes").onclick=()=>decide(true);document.querySelector("#no").onclick=()=>decide(false);</script></html>', {
    headers: {"Content-Type": "text/html; charset=utf-8", "Cache-Control": "no-store", "Referrer-Policy": "no-referrer",
      "Content-Security-Policy": "default-src 'none'; script-src 'nonce-" + nonce + "'; style-src 'nonce-" + nonce +
        "'; connect-src 'self'; frame-ancestors 'none'; base-uri 'none'"}
  });
}

export async function decidePairing(request, env) {
  const session = await phone(request, env);
  const input = await body(request, 4096);
  fields(input, ["user_code","approve"], ["world_id"]);
  match(input.user_code, /^[A-Za-z0-9_-]{12}$/, "invalid_user_code");
  requireThat(typeof input.approve === "boolean", 422, "invalid_decision");
  if (input.world_id !== undefined) match(input.world_id, UUID);
  const found = await one(env.SYNC_DB,"SELECT world_id FROM compact_heads WHERE account_id=? UNION ALL SELECT world_id FROM campaigns WHERE account_id=? LIMIT 1", session.account_id, session.account_id);
  requireThat(!found || input.world_id === undefined || found.world_id === input.world_id, 409, "wrong_world");
  const status = input.approve ? "approved" : "denied";
  const live = env.PASSKEY_AUTH ? " AND EXISTS(SELECT 1 FROM owner_sessions WHERE token_hash=? AND expires_at_ms>?)" : "";
  const result = await query(env.SYNC_DB,
    "UPDATE pairing_requests SET state=?,account_id=?,target_world_id=?,owner_approval=? WHERE user_code_hash=? AND expires_at_ms>? AND state='pending'" + live,
    status, session.account_id, found?.world_id ?? input.world_id ?? null,env.PASSKEY_AUTH ? session.token_hash : null,
    await digest(input.user_code), Date.now(),...(env.PASSKEY_AUTH ? [session.token_hash,Date.now()] : [])).run();
  requireThat(result.meta.changes === 1, 409, "pairing_not_pending");
  return json({status});
}

export async function pollPairing(request, env) {
  const input = await body(request, 4096);
  fields(input, ["device_code"]);
  match(input.device_code, TOKEN, "invalid_device_code");
  const db = env.SYNC_DB;
  const tokenHash = await digest(input.device_code);
  const now = Date.now();
  const row = await one(db, "SELECT * FROM pairing_requests WHERE device_code_hash=?", tokenHash);
  if (!row || row.expires_at_ms <= now || row.state === "redeemed") return json({status:"expired_token"});
  if (row.state === "denied") return json({status:"access_denied"});
  const polled = await query(db,
    "UPDATE pairing_requests SET poll_after_ms=? WHERE device_code_hash=? AND poll_after_ms<=? AND state<>'redeemed'",
    now + POLL_MS, tokenHash, now).run();
  if (!polled.meta.changes) return json({status:"slow_down"}, 200, {"Retry-After":"2"});
  if (row.state === "pending") return json({status:"authorization_pending"});
  const claim = uuid();
  const access = secret(), refresh = secret();
  const claimExists = " EXISTS(SELECT 1 FROM pairing_requests WHERE device_code_hash=? AND redeem_claim=?)";
  const ownerApproval = env.PASSKEY_AUTH ?
    " AND account_id=? AND EXISTS(SELECT 1 FROM owner_sessions s WHERE s.account_id=pairing_requests.account_id AND s.token_hash=owner_approval AND s.expires_at_ms>?)" : "";
  const [accepted] = await db.batch([
    query(db, "UPDATE pairing_requests SET state='redeemed',redeem_claim=? WHERE device_code_hash=? AND state='approved' AND expires_at_ms>?" + ownerApproval,
      claim, tokenHash, now,...(env.PASSKEY_AUTH ? [env.PASSKEY_OWNER_ID,now] : [])),
    query(db, "UPDATE devices SET revoked=1 WHERE account_id=? AND role='writer' AND" + claimExists, row.account_id, tokenHash, claim),
    query(db, "UPDATE accounts SET epoch=epoch+1,approved_world=? WHERE account_id=? AND" + claimExists, row.target_world_id, row.account_id, tokenHash, claim),
    query(db, "INSERT INTO devices SELECT ?,?,'writer',0 WHERE" + claimExists, row.account_id, row.device_id, tokenHash, claim),
    ...(env.PASSKEY_AUTH ? [query(db,"INSERT INTO owner_devices SELECT ?,? WHERE"+claimExists,
      row.account_id,row.device_id,tokenHash,claim)] : []),
    query(db, "UPDATE campaigns SET writer_id=?,writer_epoch=(SELECT epoch FROM accounts WHERE account_id=?) WHERE account_id=? AND" + claimExists,
      row.device_id, row.account_id, row.account_id, tokenHash, claim),
    query(db, "INSERT INTO access_tokens SELECT ?,account_id,?,'writer',epoch,? FROM accounts WHERE account_id=? AND" + claimExists,
      await digest(access), row.device_id, now + ACCESS_SECONDS * 1000, row.account_id, tokenHash, claim),
    query(db, "INSERT INTO refresh_tokens(token_hash,account_id,device_id,family_id,ordinal,writer_epoch,expires_at_ms)" +
      " SELECT ?,account_id,?,?,0,epoch,? FROM accounts WHERE account_id=? AND" + claimExists,
      await digest(refresh), row.device_id, uuid(), now + REFRESH_MS, row.account_id, tokenHash, claim)
  ]);
  requireThat(accepted.meta.changes === 1, 409, "pairing_already_redeemed");
  return json({status:"approved",access_token:access,refresh_token:refresh,expires_in:ACCESS_SECONDS});
}

export async function issuePublisher(request, env) {
  const session = await phone(request, env);
  const input = await body(request, 4096);
  fields(input, ["device_id"]);
  match(input.device_id, UUID);
  const db = env.SYNC_DB;
  const token = secret(), hash = await digest(token);
  const live = env.PASSKEY_AUTH ? " AND EXISTS(SELECT 1 FROM owner_sessions WHERE token_hash=? AND expires_at_ms>?)" : "";
  const args = env.PASSKEY_AUTH ? [session.token_hash,Date.now()] : [];
  const registered = await db.batch([
    query(db, "INSERT OR IGNORE INTO devices SELECT ?,?,'publisher',0 WHERE 1"+live, session.account_id, input.device_id,...args),
    ...(env.PASSKEY_AUTH ? [query(db,"INSERT OR IGNORE INTO owner_devices SELECT account_id,device_id FROM devices "+
      "WHERE account_id=? AND device_id=? AND role='publisher' AND revoked=0"+live,session.account_id,input.device_id,...args)] : []),
    query(db, "INSERT INTO access_tokens SELECT ?,account_id,device_id,'publisher',0,? FROM devices " +
      "WHERE account_id=? AND device_id=? AND role='publisher' AND revoked=0"+live,
      hash, Date.now() + ACCESS_SECONDS * 1000, session.account_id, input.device_id,...args),
    ...(env.PASSKEY_AUTH ? [query(db,"INSERT INTO owner_publisher_sessions SELECT token_hash,? FROM access_tokens WHERE token_hash=?",
      session.token_hash,hash)] : [])
  ]);
  requireThat(registered.at(-1).meta.changes === 1, 409, "publisher_already_bound");
  return json({access_token:token, expires_in:ACCESS_SECONDS});
}

export async function sourceConnection(request, env) {
  const origin = request.headers.get("origin");
  const site = request.headers.get("sec-fetch-site");
  requireThat((!origin || origin === env.PUBLIC_ORIGIN) && (!site || site === "same-origin" || site === "none"),
    403, "unexpected_origin");
  const session = await phone(request, env, false);
  const writer = await one(env.SYNC_DB,
    "SELECT d.device_id,p.label FROM devices d JOIN pairing_requests p ON d.device_id=p.device_id AND d.account_id=p.account_id " +
    "WHERE d.account_id=? AND d.role='writer' AND d.revoked=0 AND p.state='redeemed'", session.account_id);
  return json({account_id:session.account_id,csrf:session.csrf,writer:writer ?? null});
}

export async function refreshWriter(request, env) {
  const input = await body(request, 4096);
  fields(input, ["refresh_token"]);
  match(input.refresh_token, TOKEN, "invalid_refresh_token");
  const db = env.SYNC_DB, hash = await digest(input.refresh_token), now = Date.now(), claim = uuid();
  const access = secret(), refresh = secret();
  const [changed] = await db.batch([
    query(db, "UPDATE refresh_tokens AS t SET consumed_at_ms=?,claim=? WHERE token_hash=? AND consumed_at_ms IS NULL AND expires_at_ms>? " +
      "AND EXISTS(SELECT 1 FROM accounts a JOIN devices d USING(account_id) WHERE a.account_id=t.account_id AND d.device_id=t.device_id " +
      "AND d.revoked=0 AND d.role='writer' AND a.epoch=t.writer_epoch)" +
      (env.PASSKEY_AUTH ? " AND account_id=? AND EXISTS(SELECT 1 FROM owner_devices m WHERE m.account_id=t.account_id AND m.device_id=t.device_id)" : ""),
      now, claim, hash, now,...(env.PASSKEY_AUTH ? [env.PASSKEY_OWNER_ID] : [])),
    query(db, "INSERT INTO access_tokens SELECT ?,account_id,device_id,'writer',writer_epoch,? FROM refresh_tokens WHERE token_hash=? AND claim=?",
      await digest(access), now + ACCESS_SECONDS * 1000, hash, claim),
    query(db, "INSERT INTO refresh_tokens(token_hash,account_id,device_id,family_id,ordinal,writer_epoch,expires_at_ms)" +
      " SELECT ?,account_id,device_id,family_id,ordinal+1,writer_epoch,expires_at_ms FROM refresh_tokens WHERE token_hash=? AND claim=?",
      await digest(refresh), hash, claim)
  ]);
  if (changed.meta.changes !== 1) {
    const current = await one(db,"SELECT d.revoked,a.epoch,t.writer_epoch FROM refresh_tokens t " +
      "JOIN devices d USING(account_id,device_id) JOIN accounts a USING(account_id) WHERE t.token_hash=?",hash);
    requireThat(current && !current.revoked && current.epoch === current.writer_epoch,401,
      current ? "writer_revoked" : "expired_or_consumed_refresh");
    requireThat(false,401,"expired_or_consumed_refresh");
  }
  return json({status:"approved",access_token:access,refresh_token:refresh,expires_in:ACCESS_SECONDS});
}

export async function currentWriter(env, auth) {
  const row = await one(env.SYNC_DB,"SELECT p.label FROM pairing_requests p JOIN devices d ON " +
    "d.device_id=p.device_id AND d.account_id=p.account_id WHERE d.account_id=? AND d.device_id=? AND d.revoked=0",
    auth.account_id,auth.device_id);
  requireThat(row,401,"writer_revoked");
  return json({label:row.label});
}

export async function revoke(request, env, role) {
  const session = await phone(request, env);
  const requestId = key(request);
  const db = env.SYNC_DB;
  const expected = role === "writer" ? request.headers.get("x-writer-id") : null;
  if (expected !== null) match(expected,UUID,"invalid_device");
  await query(db, "INSERT OR IGNORE INTO revocations SELECT account_id,?,?,epoch+? FROM accounts WHERE account_id=? " +
    "AND (? IS NULL OR EXISTS(SELECT 1 FROM devices d WHERE d.account_id=accounts.account_id AND d.device_id=? " +
    "AND d.role='writer' AND d.revoked=0))" +
    (env.PASSKEY_AUTH ? " AND EXISTS(SELECT 1 FROM owner_sessions WHERE token_hash=? AND expires_at_ms>?)" : ""),
    requestId, role, role === "writer" ? 1 : 0, session.account_id, expected, expected,
    ...(env.PASSKEY_AUTH ? [session.token_hash,Date.now()] : [])).run();
  const result = await one(db,"SELECT role,target_epoch FROM revocations WHERE account_id=? AND request_id=?", session.account_id, requestId);
  requireThat(result?.role === role,409,"request_body_mismatch");
  return json({writer_epoch:result.target_epoch});
}

export async function revokeCurrentWriter(request, env, auth) {
  const id = key(request);
  await query(env.SYNC_DB,
    "INSERT INTO revocations SELECT a.account_id,?,'writer',a.epoch+1 FROM accounts a " +
    "JOIN devices d USING(account_id) WHERE a.account_id=? AND a.epoch=? " +
    "AND d.device_id=? AND d.role='writer' AND d.revoked=0",
    id,auth.account_id,auth.epoch,auth.device_id).run();
  const result = await one(env.SYNC_DB,"SELECT role,target_epoch FROM revocations WHERE account_id=? AND request_id=?",auth.account_id,id);
  requireThat(result?.role === "writer" && result.target_epoch === auth.epoch+1,409,"writer_epoch_mismatch");
  return json({writer_epoch:result.target_epoch});
}
