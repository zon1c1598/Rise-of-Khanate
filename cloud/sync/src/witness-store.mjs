import {digest, one, query, rows, requireThat} from "./http.mjs";

class D1Witness {
  constructor(db) {
    this.db = db;
  }

  async get(path) {
    const row = await one(this.db,"SELECT etag,metadata,data FROM witness_objects WHERE object_key=?",path);
    return row ? this.object(row) : null;
  }

  async getMany(paths) {
    if (!paths.length) return new Map();
    const found = await rows(this.db,"SELECT object_key,etag,metadata,data FROM witness_objects WHERE object_key IN ("+
      paths.map(() => "?").join(",")+")",...paths);
    return new Map(found.map(row => [row.object_key,this.object(row)]));
  }

  object(row) {
    const buffer = Uint8Array.from(row.data);
    return {etag:row.etag,httpEtag:'"'+row.etag+'"',size:buffer.length,
      customMetadata:JSON.parse(row.metadata),arrayBuffer:async () => buffer.buffer,
      body:new Response(buffer).body,json:async () => JSON.parse(new TextDecoder().decode(buffer))};
  }

  async statementValues(path,input,metadata) {
    const content = typeof input === "string" ? new TextEncoder().encode(input) : new Uint8Array(input);
    const value = content.buffer.slice(content.byteOffset,content.byteOffset+content.byteLength);
    // All checkpoint parts are bounded by 256 KiB. Leave space for envelopes and signed metadata.
    requireThat(content.length <= 1024*1024,503,"witness_object_too_large");
    return [path,await digest(content),JSON.stringify(metadata ?? {}),value];
  }

  async putMany(objects) {
    for (let i=0;i<objects.length;i+=24) {
      // D1 allows 100 bound parameters. Each object needs four.
      const batch = objects.slice(i,i+24);
      const values = await Promise.all(batch.map(({path,content,metadata}) => this.statementValues(path,content,metadata)));
      await this.write(() => query(this.db,"INSERT INTO witness_objects VALUES "+batch.map(()=>"(?,?,?,?)").join(",")+
        " ON CONFLICT(object_key) DO NOTHING",...values.flat()).run());
    }
  }

  async put(path, input, options) {
    const [,tag,metadata,value] = await this.statementValues(path,input,options.customMetadata);
    const previous = options.onlyIf?.get("if-match");
    const head = path.startsWith("heads/");
    await this.write(async () => {
      if (!previous) {
        requireThat(options.onlyIf?.get("if-none-match") === "*",503,"witness_precondition_required");
        await query(this.db,"INSERT INTO witness_objects VALUES (?,?,?,?) ON CONFLICT(object_key) DO NOTHING",
          path,tag,metadata,value).run();
      } else {
        requireThat(head && /^"[0-9a-f]{64}"$/.test(previous),503,"witness_precondition_required");
        await query(this.db,"UPDATE witness_objects SET etag=?,metadata=?,data=? WHERE object_key=? AND etag=?",
          tag,metadata,value,path,previous.slice(1,-1)).run();
      }
    });
  }

  async write(run) {
    try {
      await run();
    } catch (error) {
      if (String(error).includes("witness_budget_exceeded")) requireThat(false,503,"witness_budget_exceeded");
      throw error;
    }
  }
}

export function witnessStore(env) {
  requireThat(Boolean(env.WITNESS) !== Boolean(env.WITNESS_DB),503,"witness_backend_not_configured");
  return env.WITNESS ?? new D1Witness(env.WITNESS_DB);
}
