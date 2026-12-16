import { body, canonical, closesAt, DAY, digest, fields, json, key, match, monday, one, query, requireThat, rows, UUID } from "./http.mjs";

const GROUPS = {back:12,chest:12,legs:13,shoulders:6,biceps:4,triceps:5,abs:6};
const inRange = (value,min,max) => Number.isInteger(value) && value >= min && value <= max;
const PENDING = ["coverage","source_conflict","classifier_pending","revision_review"];
const POLICY = "synthetic-82-v1";

export function verifyWeek(week, now = Date.now()) {
  fields(week,["contract_version","event_id","week_start","timezone","revision","policy","status","origin_check"],["rating","reason"]);
  match(week.event_id,UUID);
  requireThat(week.contract_version === 1 && week.timezone === "Asia/Almaty" && inRange(week.revision,1,2147483647) &&
    ["rated","frozen","pending"].includes(week.status) && ["clear","review"].includes(week.origin_check),422,"invalid_week_schema");
  const rated = week.status === "rated";
  requireThat(rated === Object.hasOwn(week,"rating") &&
    (rated ? !Object.hasOwn(week,"reason") : week.status === "frozen" ? week.reason === "explicit_freeze" : PENDING.includes(week.reason)) &&
    (week.status === "pending" || week.origin_check === "clear"),422,"invalid_week_status");
  requireThat(week.policy === POLICY, 422, "unsupported_synthetic_policy");
  const first = monday(week.week_start);
  const end = closesAt(week.week_start);
  requireThat(now >= end, 422, "week_still_open");
  if (week.status === "rated") {
    fields(week.rating,["days","t_bp","valid_sets","cardio_credited","nutrition_threshold_exceeded"]);
    const {days,t_bp,valid_sets,cardio_credited,nutrition_threshold_exceeded} = week.rating;
    fields(valid_sets,Object.keys(GROUPS));
    requireThat(inRange(t_bp,-10000,10000) && typeof cardio_credited === "boolean" &&
      typeof nutrition_threshold_exceeded === "boolean" && Array.isArray(days) && days.length === 7 &&
      Object.entries(GROUPS).every(([g,max])=>inRange(valid_sets[g],0,max)),422,"invalid_rating");
    let flex = 0;
    for (let index = 0; index < 7; index++) {
      const day = days[index];
      fields(day,["date","mode"],["s_bp"]);
      requireThat(["ordinary","flex_neutral","flex_rated"].includes(day.mode) &&
        (day.mode === "flex_neutral" ? !Object.hasOwn(day,"s_bp") : inRange(day.s_bp,-10000,day.mode === "flex_rated" ? -1 : 10000)),
        422,"invalid_daily_score");
      requireThat(day.date === new Date(first + index * DAY).toISOString().slice(0,10),422,"day_order");
      if (day.mode !== "ordinary") flex += 1;
    }
    requireThat(flex <= 1,422,"multiple_flex_days");
  }
  return end;
}

export async function publishWeek(request, env, auth) {
  const requestId = key(request);
  const event = await body(request);
  const end = verifyWeek(event);
  const db = env.SYNC_DB;
  const payload = canonical(event);
  const hash = await digest(payload);
  const accepted = () => one(db,
    "SELECT p.request_hash,w.event_id,w.revision,w.feed_seq,w.event_hash FROM publication_receipts p " +
    "JOIN weekly_revisions w USING(account_id,event_id) WHERE p.account_id=? AND p.request_id=?",
    auth.account_id, requestId);
  const prior = await accepted();
  if (!prior) {
    const liveSession = env.PASSKEY_AUTH ? " AND EXISTS(SELECT 1 FROM owner_publisher_sessions a " +
      "JOIN owner_sessions s ON s.token_hash=a.session_hash WHERE a.token_hash=? AND s.account_id=? AND s.expires_at_ms>?)" : "";
    const sessionArgs = env.PASSKEY_AUTH ? [auth.token_hash,auth.account_id,Date.now()] : [];
    try {
      const [written] = await db.batch([
        query(db, "INSERT INTO weekly_revisions(account_id,week_start,revision,event_id,policy,status,closes_at_ms,event_hash,payload_json)" +
          " SELECT ?,?,?,?,?,?,?,?,? WHERE EXISTS(SELECT 1 FROM devices WHERE account_id=? AND device_id=? AND role='publisher' AND revoked=0)"+liveSession,
          auth.account_id,event.week_start,event.revision,event.event_id,event.policy,event.status,end,hash,payload,auth.account_id,auth.device_id,...sessionArgs),
        query(db, "INSERT INTO publication_receipts SELECT account_id,?,?,event_id FROM weekly_revisions WHERE changes()=1 AND account_id=? AND event_id=?",
          requestId,hash,auth.account_id,event.event_id)
      ]);
      requireThat(written.meta.changes === 1,401,"publication_authority_changed");
    } catch (error) {
      const race = await accepted();
      if (!race) {
        if (/revision_gap|UNIQUE constraint failed/.test(String(error))) requireThat(false,409,"revision_or_event_conflict");
        throw error;
      }
    }
  }
  const result = await accepted();
  requireThat(result && result.request_hash === hash,409,"request_body_mismatch");
  return json({feed_seq:result.feed_seq,event_id:result.event_id,revision:result.revision,event_hash:result.event_hash});
}

async function cursorMac(env, account, seq) {
  const encoder = new TextEncoder();
  const key = await crypto.subtle.importKey("raw",encoder.encode(env.CURSOR_SECRET),{name:"HMAC",hash:"SHA-256"},false,["sign"]);
  const bytes = await crypto.subtle.sign("HMAC",key,encoder.encode(account + ":" + seq));
  return Array.from(new Uint8Array(bytes),byte=>byte.toString(16).padStart(2,"0")).join("");
}

export async function readWeeks(request, env, auth) {
  requireThat(typeof env.CURSOR_SECRET === "string" && env.CURSOR_SECRET.length >= 32,503,"missing_cursor_secret");
  const url = new URL(request.url);
  const limit = Number(url.searchParams.get("limit") ?? 20);
  requireThat(Number.isInteger(limit) && limit >= 1 && limit <= 50,422,"invalid_limit");
  const cursor = url.searchParams.get("cursor");
  let after = 0;
  if (cursor !== null) {
    const match = /^(\d{1,15})\.([a-f0-9]{64})$/.exec(cursor);
    requireThat(match && match[2] === await cursorMac(env, auth.account_id, match[1]),422,"invalid_cursor");
    after = Number(match[1]);
  }
  const selected = await rows(env.SYNC_DB,
    "SELECT feed_seq,event_hash,payload_json FROM weekly_revisions WHERE account_id=? AND feed_seq>? ORDER BY feed_seq LIMIT ?",
    auth.account_id,after,limit);
  const last = selected.at(-1)?.feed_seq ?? after;
  return json({items:selected.map(row=>({feed_seq:row.feed_seq,event_hash:row.event_hash,result:JSON.parse(row.payload_json)})),
    next_cursor:last ? last + "." + await cursorMac(env,auth.account_id,last) : null});
}
