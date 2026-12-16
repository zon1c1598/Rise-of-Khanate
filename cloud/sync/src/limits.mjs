import {digest, Problem, one, query} from "./http.mjs";

export async function rateLimit(request, env, category, allowance, account) {
  const minute = Math.floor(Date.now()/60000);
  // This header is supplied by the Cloudflare edge. Local requests without it share a bucket.
  const origin = request.headers.get("cf-connecting-ip") ?? "local";
  const bucket = await digest(category + ":" + (account ?? origin));
  const row = await one(env.SYNC_DB,"INSERT INTO request_counters VALUES (?,?,1) " +
    "ON CONFLICT(bucket,minute) DO UPDATE SET used=used+1 WHERE used<? RETURNING used",bucket,minute,allowance);
  if (!row) throw new Problem(429,"rate_limit");
}

export async function expireTemporary(env) {
  const minute = Math.floor(Date.now()/60000);
  const db = env.SYNC_DB;
  const now = Date.now();
  const expired = "(SELECT account_id,checkpoint_id FROM staged_at JOIN checkpoints USING(account_id,checkpoint_id) "+
    "WHERE created_ms<? AND NOT EXISTS (SELECT 1 FROM genesis_points g WHERE g.account_id=checkpoints.account_id AND g.checkpoint_id=checkpoints.checkpoint_id) "+
    "AND NOT EXISTS (SELECT 1 FROM game_commits c WHERE c.account_id=checkpoints.account_id AND c.checkpoint_id=checkpoints.checkpoint_id) "+
    "AND NOT EXISTS (SELECT 1 FROM checkpoint_cold a WHERE a.account_id=checkpoints.account_id AND a.checkpoint_id=checkpoints.checkpoint_id) "+
    "ORDER BY created_ms LIMIT 50)";
  await db.batch([
    ...(env.PASSKEY_AUTH ? [
      query(db,"DELETE FROM owner_challenges WHERE challenge_hash IN (SELECT challenge_hash FROM owner_challenges WHERE expires_at_ms<? LIMIT 1000)",now),
      query(db,"DELETE FROM owner_sessions WHERE token_hash IN (SELECT token_hash FROM owner_sessions WHERE expires_at_ms<? LIMIT 200)",now)
    ] : []),
    query(db,"DELETE FROM request_counters WHERE (bucket,minute) IN "+
      "(SELECT bucket,minute FROM request_counters WHERE minute<? ORDER BY minute LIMIT 500)",minute-60),
    ...["checkpoint_chunks","backend_manifests","checkpoints"].map(table=>query(db,
      "DELETE FROM "+table+" WHERE (account_id,checkpoint_id) IN "+expired,Math.floor(now/1000)*1000-86400000)),
    query(db,"DELETE FROM pairing_requests WHERE device_code_hash IN "+
      "(SELECT p.device_code_hash FROM pairing_requests p WHERE p.expires_at_ms<? AND "+
      "(p.state<>'redeemed' OR NOT EXISTS (SELECT 1 FROM devices d WHERE d.account_id=p.account_id "+
      "AND d.device_id=p.device_id AND d.role='writer' AND d.revoked=0)) LIMIT 200)",now),
    query(db,"DELETE FROM phone_sessions WHERE token_hash IN "+
      "(SELECT token_hash FROM phone_sessions WHERE expires_at_ms<? LIMIT 200)",now),
    query(db,"DELETE FROM access_tokens WHERE token_hash IN "+
      "(SELECT token_hash FROM access_tokens WHERE expires_at_ms<? LIMIT 200)",now),
    query(db,"DELETE FROM refresh_tokens WHERE token_hash IN "+
      "(SELECT token_hash FROM refresh_tokens WHERE expires_at_ms<? LIMIT 200)",now)
  ]);
}
