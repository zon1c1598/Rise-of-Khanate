import {createWorker} from "../src/worker-core.mjs";
import {passkeyOrigin,passkeyRoute} from "../src/passkeys.mjs";
import {requireThat} from "../src/http.mjs";

// This entry is bundled only by the localhost test runner.
export default createWorker({profile:"passkey",passkeys:passkeyRoute,configure(env) {
  passkeyOrigin(env,true);
  requireThat(env.WITNESS_DB && !env.WITNESS && !env.VERIFIER,503,"passkey_requires_two_d1");
}});
