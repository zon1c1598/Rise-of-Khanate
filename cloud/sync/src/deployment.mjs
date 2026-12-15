import {phone} from "./auth.mjs";
import {json,one,query,requireThat} from "./http.mjs";

const date = () => new Date().toISOString().slice(0,10);
const control = db => one(db,"SELECT paused,reason,daily_limit FROM deployment_control WHERE id=1");
const RETRY_SECONDS = () => Math.max(1,86400-Math.floor(Date.now()/1000)%86400);

// Count only attempted gameplay writes. Reading the world, authenticating and
// inspecting diagnostics remain available during a maintenance window.
export async function requireWriteBudget(env) {
  const row = await one(env.SYNC_DB,"INSERT INTO deployment_usage(day,writes) "+
    "SELECT ?,1 FROM deployment_control WHERE id=1 AND paused=0 "+
    "ON CONFLICT(day) DO UPDATE SET writes=writes+1 "+
    "WHERE writes<(SELECT daily_limit FROM deployment_control WHERE id=1) RETURNING writes",date());
  if (row) return null;
  const current = await control(env.SYNC_DB);
  requireThat(current && !current.paused,503,"deployment_paused");
  return json({code:"daily_sync_budget",message:"daily_sync_budget"},429,{"Retry-After":String(RETRY_SECONDS())});
}

async function sizes(env) {
  const [primary,independent] = await Promise.all([
    query(env.SYNC_DB,"SELECT 1").all(),
    query(env.WITNESS_DB,"SELECT s.octets compact_bytes,l.octets legacy_bytes FROM compact_witness_size s "+
      "CROSS JOIN storage_budget l WHERE s.id=1 AND l.id=1").all()
  ]);
  const size = res => Number.isSafeInteger(res.meta?.size_after) ? res.meta.size_after : null;
  const witness = independent.results[0];
  requireThat(witness,503,"missing_witness_budget");
  return {primary_bytes:size(primary),witness_bytes:size(independent),...witness};
}

export async function diagnostics(request,env) {
  requireThat(!["cross-site","same-site"].includes(request.headers.get("sec-fetch-site")),403,"unexpected_origin");
  await phone(request,env,false);
  const [state,usage,storage] = await Promise.all([
    control(env.SYNC_DB),one(env.SYNC_DB,"SELECT writes FROM deployment_usage WHERE day=?",date()),sizes(env)
  ]);
  requireThat(state,503,"missing_deployment_control");
  return json({day_utc:date(),...state,writes:usage?.writes ?? 0,...storage,
    cpu_source:"cloudflare_workers_invocation_logs",quota_source:"cloudflare_account_dashboard"});
}

export async function deploymentMaintenance(env) {
  const storage=await sizes(env);
  if (storage.primary_bytes >= 400000000 || storage.witness_bytes >= 400000000 ||
      storage.compact_bytes + storage.legacy_bytes >= 400000000) {
    await query(env.SYNC_DB,"UPDATE deployment_control SET paused=1,reason='storage' WHERE id=1 AND paused=0").run();
  }
  await query(env.SYNC_DB,"DELETE FROM deployment_usage WHERE day<date('now','-30 days')").run();
}

export function secureAsset(response,path) {
  const result=new Response(response.body,response);
  result.headers.set("X-Content-Type-Options","nosniff");
  result.headers.set("Referrer-Policy","no-referrer");
  result.headers.set("X-Frame-Options","DENY");
  result.headers.set("Content-Security-Policy","default-src 'self'; connect-src 'self'; object-src 'none'; "+
    "base-uri 'none'; frame-ancestors 'none'; form-action 'self'; worker-src 'self'; img-src 'self' data:");
  if (path === "/rpg/sw.js" || result.headers.get("content-type")?.startsWith("text/html")) {
    result.headers.set("Cache-Control","no-cache");
  }
  return result;
}
