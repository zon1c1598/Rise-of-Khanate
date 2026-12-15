import {deploymentMaintenance,diagnostics,requireWriteBudget,secureAsset} from "./deployment.mjs";
import {compactRoute} from "./compact.mjs";
import { authorize, currentWriter, decidePairing, issuePublisher, pairingPage, pollPairing, refreshWriter, revoke, revokeCurrentWriter, sourceConnection, startPairing } from "./auth.mjs";
import { commitByRequest, confirmCheckpoint, finishEnrollment, readBackedPart, readHead, startEnrollment, submitCommit } from "./campaign.mjs";
import { putPart, stageManifest, verifyManifest } from "./checkpoints.mjs";
import { json, one, requireThat, UUID } from "./http.mjs";
import { publicKeys } from "./witness.mjs";
import { publishWeek, readWeeks } from "./weeks.mjs";

import { rateLimit, expireTemporary } from "./limits.mjs";
import { recoverLedger } from "./recovery.mjs";

function pathMatch(path, prefix, suffix = "") {
  if (!path.startsWith(prefix) || !path.endsWith(suffix)) return null;
  const middle = path.slice(prefix.length, suffix.length ? -suffix.length : path.length);
  return UUID.test(middle) ? middle : null;
}

async function route(request, env, auth) {
  const url = new URL(request.url);
  requireThat(env.SYNC_PROFILE === auth.profile,503,"sync_profile_mismatch");
  requireThat(url.origin === env.PUBLIC_ORIGIN,403,"unexpected_origin");
  const {pathname:path} = url;
  const {method} = request;
  const endpoint = method + " " + path;
  if (auth.passkeys && path === "/rpg") {
    return new Response(null,{status:308,headers:{Location:"/rpg/"}});
  }
  if (auth.passkeys && path.startsWith("/rpg/") && env.ASSETS && ["GET","HEAD"].includes(method)) {
    return secureAsset(await env.ASSETS.fetch(request),path);
  }
  if (auth.passkeys && endpoint === "GET /v2/ops/diagnostics") return diagnostics(request,env);
  if (auth.passkeys && (path === "/account" || path.startsWith("/v2/auth/"))) {
    const response = await auth.passkeys(request,env,path);
    if (response) return response;
  }
  if (endpoint === "POST /v1/test/phone-session" && !auth.testPhone) return json({code:"not_found"},404);
  const edgeLimits = {"POST /v1/test/phone-session": 12, "POST /v1/pairing": 24,
    "POST /v1/pairing/token": 45, "POST /v1/pairing/decision": 24, "POST /v1/tokens/refresh": 24};
  if (edgeLimits[endpoint]) await rateLimit(request,env,endpoint,edgeLimits[endpoint]);
  if (endpoint === "POST /v1/source/weeks") {
    const auth = await authorize(request,env,"publisher");
    await rateLimit(request,env,"publication",90,auth.account_id);
    if (env.PASSKEY_AUTH) {
      const denied=await requireWriteBudget(env);
      if (denied) return denied;
    }
    return publishWeek(request,env,auth);
  }
  switch (endpoint) {
    case "POST /v1/test/phone-session": return auth.testPhone ? auth.testPhone(request,env) : json({code:"not_found"},404);
    case "POST /v1/pairing": return startPairing(request,env);
    case "GET /pair":
      try { return await pairingPage(request,env); }
      catch (error) {
        const code=url.searchParams.get("user_code") ?? "";
        if (!auth.passkeys || error.status !== 401 || !/^[A-Za-z0-9_-]{12}$/.test(code)) throw error;
        return new Response(null,{status:303,headers:{Location:"/account?pair="+code,"Cache-Control":"no-store","Referrer-Policy":"no-referrer"}});
      }
    case "POST /v1/pairing/decision": return decidePairing(request,env);
    case "POST /v1/pairing/token": return pollPairing(request,env);
    case "POST /v1/tokens/refresh": return refreshWriter(request,env);
    case "POST /v1/source/session": return issuePublisher(request,env);
    case "GET /v1/source/connection": return sourceConnection(request,env);
    case "DELETE /v1/devices/writer": return revoke(request,env,"writer");
    case "DELETE /v1/devices/publisher": return revoke(request,env,"publisher");
    case "GET /v1/keys": return json(await publicKeys(env));
  }
  if (path.startsWith("/v2/game/")) {
    const auth = await authorize(request,env,"writer");
    await rateLimit(request,env,method === "GET" ? "compact_read" : "compact_write",120,auth.account_id);
    if (env.PASSKEY_AUTH && method === "POST") {
      const denied=await requireWriteBudget(env);
      if (denied) return denied;
    }
    return compactRoute(request,env,auth,path);
  }
  if (path.startsWith("/v1/game/")) {
    const auth = await authorize(request,env,"writer");
    if (method !== "GET") {
      requireThat(!env.PASSKEY_AUTH || endpoint === "DELETE /v1/game/device",409,"compact_protocol_required");
      await rateLimit(request,env,"writer",600,auth.account_id);
      if (endpoint !== "DELETE /v1/game/device") requireThat(!await one(env.SYNC_DB,
        "SELECT 1 FROM compact_heads WHERE account_id=?",auth.account_id),409,"compact_world_enrolled");
    }
    switch (endpoint) {
      case "POST /v1/game/recover": return recoverLedger(env,auth);
      case "GET /v1/game/weeks": return readWeeks(request,env,auth);
      case "GET /v1/game/head": return readHead(env,auth);
      case "GET /v1/game/device": return currentWriter(env,auth);
      case "DELETE /v1/game/device": return revokeCurrentWriter(request,env,auth);
      case "POST /v1/game/checkpoint/confirm": return confirmCheckpoint(request,env,auth);
      case "POST /v1/game/enrollment": return startEnrollment(request,env,auth);
      case "POST /v1/game/enrollment/complete": return finishEnrollment(request,env,auth);
      case "POST /v1/game/checkpoints": return stageManifest(request,env,auth);
      case "POST /v1/game/commits": return submitCommit(request,env,auth);
    }
    const prefix = "/v1/game/checkpoints/";
    const verify = pathMatch(path,prefix,"/verify");
    if (method === "POST" && verify) return verifyManifest(request,env,auth,verify);
    const byId = pathMatch(path,"/v1/game/commits/by-request/");
    if (method === "GET" && byId) return commitByRequest(env,auth,byId);
    if (path.startsWith(prefix)) {
      const [id, parts, part, extra] = path.slice(prefix.length).split("/");
      if (UUID.test(id) && !extra && parts === "parts" && /^(0|[1-9]\d{0,2})$/.test(part) && Number(part)<256) {
        if (method === "PUT") return putPart(request,env,auth,id,Number(part));
        if (method === "GET") return readBackedPart(env,auth,id,Number(part));
      }
      if (UUID.test(id) && method === "GET" && parts === undefined) return readBackedPart(env,auth,id);
    }
  }
  return json({code:"not_found",message:"not_found"},404);
}

export function createWorker(auth) {
  return {
    async scheduled(_event,bindings) {
      if (bindings.SYNC_PROFILE === auth.profile) {
        auth.configure?.(bindings);
        await expireTemporary({...bindings,PASSKEY_AUTH:Boolean(auth.passkeys)});
        if (auth.passkeys) await deploymentMaintenance(bindings);
      }
    },
    async fetch(request, bindings) {
      try {
        requireThat(bindings.SYNC_DB && (Boolean(bindings.WITNESS) !== Boolean(bindings.WITNESS_DB)),503,"missing_storage_bindings");
        auth.configure?.(bindings);
        const env = {...bindings,SYNC_DB:bindings.SYNC_DB.withSession("first-primary"),PASSKEY_AUTH:Boolean(auth.passkeys)};
        return await route(request,env,auth);
      } catch (error) {
        if (String(error).includes("deployment_paused")) return json({code:"deployment_paused",message:"deployment_paused"},503,
          {"Retry-After":"60"});
        const status = Number.isInteger(error.status) ? error.status : 503;
        const code = typeof error.code === "string" && error.status ? error.code : "temporarily_unavailable";
        return json({code,message:code},status,status === 429 ? {"Retry-After":String(60-Math.floor(Date.now()/1000)%60)} :
          status === 503 ? {"Retry-After":code === "deployment_paused" ? "60" : "2"} : {});
      }
    }
  };
}
