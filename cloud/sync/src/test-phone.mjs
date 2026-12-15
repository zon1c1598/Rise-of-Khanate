import {digest,json,match,query,requireThat,sameSecret,secret,UUID} from "./http.mjs";

const PHONE_MS = 3600000;

export async function startPhone(request, env) {
  const bearer = request => request.headers.get("authorization")?.match(/^Bearer ([A-Za-z0-9_-]+)$/)?.[1];
  requireThat(typeof env.BOOTSTRAP_TOKEN === "string" && env.BOOTSTRAP_TOKEN.length >= 32 &&
    await sameSecret(bearer(request), env.BOOTSTRAP_TOKEN), 401, "invalid_test_bootstrap");
  const account = match(env.BOOTSTRAP_ACCOUNT, UUID, "invalid_test_account");
  const token = secret();
  const csrf = secret();
  await env.SYNC_DB.batch([
    query(env.SYNC_DB, "INSERT OR IGNORE INTO accounts(account_id) VALUES (?)", account),
    query(env.SYNC_DB, "INSERT INTO phone_sessions VALUES (?,?,?,?)", await digest(token), account, csrf, Date.now() + PHONE_MS)
  ]);
  return json({csrf}, 201, {"Set-Cookie": "__Host-session=" + token + "; Path=/; Secure; HttpOnly; SameSite=Strict; Max-Age=3600"});
}
