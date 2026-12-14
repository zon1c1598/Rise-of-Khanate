export class Problem extends Error {
  constructor(status, code, message = code) {
    super(message);
    this.status = status;
    this.code = code;
  }
}

export const uuid = () => crypto.randomUUID();
export const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/;
export const HEX = /^[0-9a-f]{64}$/;
export const DAY = 86400000;
const utf8 = new TextEncoder();

export function requireThat(condition, status, code) {
  if (!condition) throw new Problem(status, code);
}

export function json(value, status = 200, headers = {}) {
  return Response.json(value, {status, headers: {"Cache-Control": "no-store", ...headers}});
}

export function fields(value, needed, optional = []) {
  requireThat(value && typeof value === "object" && !Array.isArray(value) &&
    needed.every(key => Object.hasOwn(value, key)) &&
    Object.keys(value).every(key => needed.includes(key) || optional.includes(key)), 422, "invalid_fields");
}

export function match(value, pattern, code = "invalid_identifier") {
  requireThat(typeof value === "string" && pattern.test(value), 422, code);
  return value;
}

export function key(request) {
  return match(request.headers.get("Idempotency-Key"), UUID, "invalid_request_id");
}

export async function bytes(request, max) {
  if (!request.body) throw new Problem(422, "missing_body");
  const announced = request.headers.get("content-length");
  requireThat(announced === null || Number(announced) <= max, 413, "body_too_large");
  const reader = request.body.getReader();
  const chunks = [];
  let length = 0;
  while (true) {
    const {done, value} = await reader.read();
    if (done) break;
    length += value.byteLength;
    if (length > max) {
      await reader.cancel();
      throw new Problem(413, "body_too_large");
    }
    chunks.push(value);
  }
  const result = new Uint8Array(length);
  let index = 0;
  for (const chunk of chunks) {
    result.set(chunk, index);
    index += chunk.length;
  }
  return result;
}

export async function body(request, max = 65536) {
  requireThat(request.headers.get("content-type")?.split(";")[0] === "application/json", 415, "expected_json");
  try {
    return JSON.parse(new TextDecoder("utf-8", {fatal: true}).decode(await bytes(request, max)));
  } catch (error) {
    if (error instanceof Problem) throw error;
    throw new Problem(422, "invalid_json");
  }
}

// RFC 8785 ordering for the bounded JSON data used by this contract.
export function canonical(value) {
  if (value === null || typeof value !== "object") return JSON.stringify(value);
  if (Array.isArray(value)) return "[" + value.map(canonical).join(",") + "]";
  return "{" + Object.keys(value).sort().map(k => JSON.stringify(k) + ":" + canonical(value[k])).join(",") + "}";
}

export function b64(data) {
  let string = "";
  for (const byte of new Uint8Array(data)) string += String.fromCharCode(byte);
  return btoa(string).replaceAll("+", "-").replaceAll("/", "_").replace(/=+$/, "");
}

export function unb64(string) {
  return Uint8Array.from(atob(string.replaceAll("-", "+").replaceAll("_", "/")), char => char.charCodeAt(0));
}

export function secret(length = 32) {
  return b64(crypto.getRandomValues(new Uint8Array(length)));
}

export async function digest(data) {
  const hash = await crypto.subtle.digest("SHA-256", typeof data === "string" ? utf8.encode(data) : data);
  return Array.from(new Uint8Array(hash), byte => byte.toString(16).padStart(2, "0")).join("");
}

export async function sameSecret(a, b) {
  if (typeof a !== "string" || typeof b !== "string") return false;
  const [left, right] = await Promise.all([digest(a), digest(b)]);
  let diff = 0;
  for (let i = 0; i < left.length; i++) diff |= left.charCodeAt(i) ^ right.charCodeAt(i);
  return diff === 0;
}

export const query = (db, sql, ...values) => db.prepare(sql).bind(...values);
export const one = (db, sql, ...values) => query(db, sql, ...values).first();
export const rows = async (db, sql, ...values) => (await query(db, sql, ...values).all()).results;

export function utcDate(day) {
  requireThat(typeof day === "string" && /^\d{4}-\d{2}-\d{2}$/.test(day), 422, "invalid_date");
  const value = Date.parse(day + "T00:00:00Z");
  requireThat(Number.isFinite(value) && new Date(value).toISOString().slice(0, 10) === day, 422, "invalid_date");
  return value;
}

const almaty = new Intl.DateTimeFormat("en-GB", {
  timeZone: "Asia/Almaty", year: "numeric", month: "2-digit", day: "2-digit",
  hour: "2-digit", minute: "2-digit", second: "2-digit", hourCycle: "h23"
});

export function monday(day) {
  const value = utcDate(day);
  requireThat(new Date(value).getUTCDay() === 1, 422, "not_monday");
  return value;
}

export function closesAt(day) {
  const date = new Date(monday(day) + 7 * DAY).toISOString().slice(0, 10);
  const localMidnight = utcDate(date);
  let guess = localMidnight;
  for (let step = 0; step < 4; step++) {
    const parts = Object.fromEntries(almaty.formatToParts(guess).map(part => [part.type, part.value]));
    const projected = Date.parse(parts.year + "-" + parts.month + "-" + parts.day + "T" +
      parts.hour + ":" + parts.minute + ":" + parts.second + "Z");
    if (projected === localMidnight) return guess;
    guess += localMidnight - projected;
  }
  throw new Problem(422, "unresolvable_calendar_boundary");
}
