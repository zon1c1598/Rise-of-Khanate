import {createWorker} from "./worker-core.mjs";
import {passkeyOrigin,passkeyRoute} from "./passkeys.mjs";
import {requireThat} from "./http.mjs";

export default createWorker({profile:"passkey",passkeys:passkeyRoute,configure(env) {
  passkeyOrigin(env);
  requireThat(env.WITNESS_DB && !env.WITNESS && !env.VERIFIER,503,"passkey_requires_two_d1");
}});
