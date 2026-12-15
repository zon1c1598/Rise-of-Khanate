import {checkTransition} from "./inline-rules.mjs";
import {requireThat} from "./http.mjs";

export async function verifyRules(env, packet) {
  requireThat(env.VERIFIER,503,"independent_verifier_unavailable");
  if (env.INLINE_RULES_CROSSCHECK === "1" && packet.mode === "operation") {
    try {
      checkTransition(packet);
    } catch {
      requireThat(false,422,"inline_rules_mismatch");
    }
  }
  let result;
  try {
    result = await env.VERIFIER.fetch(new Request("https://verifier.internal/replay", {
      method:"POST",headers:{"content-type":"application/json"},body:JSON.stringify(packet)
    }));
  } catch {
    requireThat(false,503,"independent_verifier_unavailable");
  }
  requireThat(result.ok,503,"independent_verifier_unavailable");
  let verdict;
  try { verdict = await result.json(); } catch {}
  requireThat(verdict && typeof verdict.valid === "boolean",503,"independent_verifier_unavailable");
  requireThat(verdict.valid,422,"gameplay_replay_mismatch");
}
