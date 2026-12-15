import { createHash, randomBytes, randomUUID, webcrypto } from "node:crypto";
import { readFile } from "node:fs/promises";
import { createServer } from "node:http";
import { Readable } from "node:stream";
import { fileURLToPath, pathToFileURL } from "node:url";
import { build } from "esbuild";
import { Miniflare } from "miniflare";
import { canonical } from "../src/http.mjs";

import { godotVerifier } from "./verifier-service.mjs";

export const ORIGIN = "http://localhost:48184";

export function migrationStatements(sql) {
  const statements = [];
  let pending = [];
  for (const line of sql.split(/\r?\n/)) {
    if (!line.trim() || line.trimStart().startsWith("--") || /^PRAGMA/.test(line)) continue;
    pending.push(line);
    const trigger = /^CREATE TRIGGER/.test(pending[0]);
    if (trigger ? /^END;\s*$/.test(line) : line.trimEnd().endsWith(";")) {
      statements.push(pending.join("\n"));
      pending = [];
    }
  }
  if (pending.length) throw new Error("Incomplete migration");
  return statements;
}

export async function startWorkoutWorker({ origin = ORIGIN, port = 8787, dropResponse = () => false, witnessD1 = false, compactOnly = false } = {}) {
  if (compactOnly && !witnessD1) throw Error("Compact protocol needs two D1 databases");
  const publicUrl = new URL(origin);
  if (publicUrl.hostname !== "localhost" || !["http:", "https:"].includes(publicUrl.protocol)
      || publicUrl.origin !== origin) throw new Error("Use a localhost origin for the synthetic Worker");
  const bootstrap = randomBytes(32).toString("base64url");
  const [bundle, keys] = await Promise.all([
    build({ entryPoints: [fileURLToPath(new URL("../src/worker.mjs", import.meta.url))],
      bundle: true, write: false, platform: "browser", format: "esm", target: "es2022" }),
    webcrypto.subtle.generateKey({ name: "ECDSA", namedCurve: "P-256" }, true, ["sign", "verify"]),
  ]);
  const privateKey = await webcrypto.subtle.exportKey("jwk", keys.privateKey);
  const {kty, crv, x, y} = privateKey;
  const keyId = createHash("sha256").update(canonical({kty, crv, x, y})).digest("hex").slice(0,32);
  const mf = new Miniflare({
    modules: true, script: bundle.outputFiles[0].text, compatibilityDate: "2025-12-10",
    serviceBindings: compactOnly ? {} : {VERIFIER:godotVerifier()},
    compatibilityFlags: ["nodejs_compat"],
    d1Databases: witnessD1 ? ["SYNC_DB", "WITNESS_DB"] : ["SYNC_DB"], r2Buckets: witnessD1 ? [] : ["WITNESS"],
    bindings: {
      SYNC_PROFILE: "synthetic", PUBLIC_ORIGIN: origin, BOOTSTRAP_ACCOUNT: randomUUID(),
      INLINE_RULES_CROSSCHECK: witnessD1 ? "1" : "0",
      BOOTSTRAP_TOKEN: bootstrap, CURSOR_SECRET: randomBytes(32).toString("base64url"),
      SIGNING_PRIVATE_JWK: JSON.stringify(privateKey),
    },
  });
  try {
    const db = await mf.getD1Database("SYNC_DB");
    for (const name of ["0001_contract.sql", "0002_backend.sql", "0003_security.sql", "0004_checkpoint_cache.sql", "0005_compact_protocol.sql", "0006_passkey_auth.sql", "0007_deployment_control.sql"]) {
      const sql = await readFile(new URL("../migrations/" + name, import.meta.url), "utf8");
      await db.batch(migrationStatements(sql).map((statement) => db.prepare(statement)));
    }
    if (witnessD1) {
      const archive = await mf.getD1Database("WITNESS_DB");
      for (const name of ["0001_objects.sql","0002_compact_protocol.sql"]) {
        const sql = await readFile(new URL("../witness-migrations/"+name,import.meta.url),"utf8");
        await archive.batch(migrationStatements(sql).map(statement => archive.prepare(statement)));
      }
    }
    const server = createServer(async (request, reply) => {
      if (request.headers.host !== publicUrl.host) {
        reply.writeHead(403).end();
        return;
      }
      try {
        const { method, headers, url } = request;
        const init = { method, headers };
        if (method !== "GET" && method !== "HEAD" && (Number(headers["content-length"] ?? 0) > 0 || headers["transfer-encoding"])) {
          init.body = Readable.toWeb(request);
          init.duplex = "half";
        }
        const response = await mf.dispatchFetch(origin + url, init);
        if (dropResponse(method, url, response.status)) {
          await response.arrayBuffer();
          reply.destroy();
          return;
        }
        reply.writeHead(response.status, Object.fromEntries(response.headers));
        if (response.body) Readable.fromWeb(response.body).pipe(reply);
        else reply.end();
      } catch {
        if (!reply.headersSent) reply.writeHead(503, { "Content-Type": "application/json" });
        reply.end('{"code":"local_worker_unavailable"}');
      }
    });
    await new Promise((resolve, reject) => {
      server.once("error", reject);
      server.listen(port, "127.0.0.1", resolve);
    });
    return { bootstrap, db, keyId, dispatch: mf.dispatchFetch.bind(mf), close: async () => {
      await new Promise((resolve) => server.close(resolve));
      await mf.dispose();
    } };
  } catch (error) {
    await mf.dispose();
    throw error;
  }
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const local = await startWorkoutWorker({witnessD1:process.argv.includes("--two-d1"),compactOnly:process.argv.includes("--compact-only")});
  console.log("Изолированный Worker для " + ORIGIN);
  console.log("Открытый идентификатор ключа Godot (--sync-key-id=): " + local.keyId);
  console.log("Тестовый ключ этого запуска: " + local.bootstrap);
  for (const signal of ["SIGINT", "SIGTERM"]) process.once(signal, () => void local.close());
}
