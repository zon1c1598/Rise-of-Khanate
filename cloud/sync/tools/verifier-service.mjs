import {execFile} from "node:child_process";
import {mkdtemp, readFile, rm, writeFile} from "node:fs/promises";
import {tmpdir} from "node:os";
import {join} from "node:path";
import {promisify} from "node:util";
import {fileURLToPath} from "node:url";

const run = promisify(execFile);
const project = fileURLToPath(new URL("../../../", import.meta.url));

// Local Miniflare binding. A deployed Worker cannot start Godot and needs a private evaluator.
export function godotVerifier(binary = process.env.ROK_GODOT ?? "godot") {
  let running = 0;
  return async request => {
    if (running >= 2) return new Response(null, {status:503});
    running++;
    let scratch;
    try {
      const input = await request.text();
      if (input.length > 18 * 1024 * 1024) return new Response(null, {status:413});
      scratch = await mkdtemp(join(tmpdir(), "rok-verify-"));
      const packet = join(scratch, "packet.json"), result = join(scratch,"result.json");
      await writeFile(packet,input,{mode:0o600});
      const job = await run(binary,["--headless","--path",project,"--script",
        "res://cloud/sync/tools/rules_probe.gd","--",packet,result],
        {timeout:45000,maxBuffer:1024*1024,env:{...process.env,XDG_DATA_HOME:scratch}});
      if (/SCRIPT ERROR|ERROR:/.test(job.stderr)) return new Response(null,{status:503});
      const verdict = JSON.parse(await readFile(result,"utf8"));
      return Response.json({valid:verdict.valid === true});
    } catch {
      return new Response(null,{status:503});
    } finally {
      running--;
      if (scratch) await rm(scratch,{recursive:true,force:true});
    }
  };
}
