import assert from "node:assert/strict";
import { execFileSync, spawn } from "node:child_process";
import { randomUUID } from "node:crypto";
import { existsSync } from "node:fs";
import { mkdir, mkdtemp, readFile, rename, rm, writeFile } from "node:fs/promises";
import { createRequire } from "node:module";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import { fileURLToPath, pathToFileURL } from "node:url";
import { ORIGIN, startWorkoutWorker } from "./local-workout.mjs";

const project = fileURLToPath(new URL("../../../", import.meta.url));
const workout = resolve(process.env.ROK_WORKOUT ?? "");
const godot = process.env.ROK_GODOT;
assert.ok(godot && existsSync(join(workout, "package.json")), "Укажите ROK_GODOT и ROK_WORKOUT");
const evidence = process.env.ROK_EVIDENCE ? resolve(process.env.ROK_EVIDENCE) : null;
const scratch = await mkdtemp(join(tmpdir(), "rok85-e2e-"));
const requireWorkout = createRequire(join(workout, "package.json"));
const { chromium, devices } = requireWorkout("playwright");
const { build, preview } = await import(pathToFileURL(requireWorkout.resolve("vite")).href);
const children = [];
const observations = [];
let worker, vite, browser, replyLost = false, dropCommit = false, offline = false;

async function until(check, label, timeout = 25000) {
  const end = Date.now() + timeout;
  while (Date.now() < end) {
    const result = await check();
    if (result) return result;
    await delay(120);
  }
  throw new Error("Истекло ожидание: " + label);
}

async function launch(width, height) {
  const mailbox = await mkdtemp(join(scratch, "mailbox-"));
  const mode = width === 1920 ? ["--fullscreen"] : ["--windowed", "--position", "0,0"];
  const flags = ["--path", project, ...mode, "--resolution", width + "x" + height,
    "--script", "res://tests/linked_sync_driver.gd", "--", "--driver=" + mailbox, "--sync-manual", "--sync-key-id=" + worker.keyId];
  const game = spawn(godot, flags, { windowsHide: false, env: { ...process.env, APPDATA: join(scratch, "appdata") } });
  children.push(game);
  let diagnostic = "";
  for (const stream of [game.stdout, game.stderr]) stream.setEncoding("utf8").on("data", (chunk) => { diagnostic += chunk; });
  let serial = 0;
  return async (action, extra = {}) => {
    serial++;
    const name = join(mailbox, "request-" + serial + ".json");
    await writeFile(name + ".tmp", JSON.stringify({ action, ...extra }));
    await rename(name + ".tmp", name);
    const output = join(mailbox, "response-" + serial + ".json");
    try {
      await until(() => {
        if (existsSync(output)) return true;
        assert.equal(game.exitCode, null, diagnostic);
        return false;
      }, "Godot " + action, 45000);
    } catch (error) { throw new Error(error.message + "\n" + diagnostic, { cause: error }); }
    const response = JSON.parse(await readFile(output, "utf8"));
    if (action === "quit") {
      await until(() => game.exitCode !== null, "завершение Godot");
      assert.equal(game.exitCode, 0, diagnostic);
      assert.doesNotMatch(diagnostic, /SCRIPT ERROR|ERROR:/, diagnostic);
    }
    return response;
  };
}

function observe(label, response) {
  const { holdings, resources, weeks, quota, online, generation, message, fortresses } = response;
  observations.push({ label, holdings, resources, weeks, quota, online, generation, fortresses, message });
  console.log(label, JSON.stringify({ holdings, resources, weeks, quota, online, generation, message }));
  return response;
}

async function shot(pc, name, width, height) {
  if (!evidence) return;
  const result = await pc("shot", { path: join(evidence, name + ".png") });
  assert.equal(result.shot_ok, true);
  assert.deepEqual(result.shot, [width, height]);
}

try {
  if (evidence) await mkdir(evidence, { recursive: true });
  const csc = join(process.env.SystemRoot, "Microsoft.NET/Framework64/v4.0.30319/csc.exe");
  execFileSync(csc, ["/nologo", "/target:exe", "/reference:System.Security.dll", "/reference:System.Web.Extensions.dll",
    "/out:" + join(project, ".godot/linked-authority.exe"), join(project, "src/sync/windows_authority.cs")], { windowsHide: true });
  process.chdir(scratch);
  worker = await startWorkoutWorker({ dropResponse: (method, url, code) => {
    if (offline && url.startsWith("/v1/game/")) return true;
    if (dropCommit && method === "POST" && url === "/v1/game/commits" && code === 200) {
      replyLost = true;
      dropCommit = false;
      return true;
    }
    return false;
  } });
  process.chdir(workout);
  const outDir = join(scratch, "browser-build");
  await build({ mode: "rok-sync", logLevel: "error", build: { outDir, emptyOutDir: true } });
  vite = await preview({ mode: "rok-sync", logLevel: "error", build: { outDir } });
  const chrome = ["C:/Program Files/Google/Chrome/Application/chrome.exe",
    "C:/Program Files (x86)/Microsoft/Edge/Application/msedge.exe"].find(existsSync);
  browser = await chromium.launch(chrome ? { executablePath: chrome } : {});
  const context = await browser.newContext({ ...devices["iPhone 13"], defaultBrowserType: undefined });
  const page = await context.newPage();
  const settings = ORIGIN + "/rpg/#settings";
  const status = (text) => page.getByText(text, { exact: true }).waitFor();
  let publisher;
  let delivered;
  page.on("request", (request) => {
    if (request.url() === ORIGIN + "/v1/source/weeks") {
      publisher = request.headers().authorization;
      delivered = { data: request.postDataJSON(), key: request.headers()["idempotency-key"] };
    }
  });
  const add = async (date, type, activity) => {
    await page.getByLabel("Понедельник недели").fill(date);
    await page.getByLabel("Тестовый сценарий").selectOption(type);
    if (activity) await page.getByLabel("Бонус активности").selectOption(activity);
    await page.getByRole("button", { name: "Добавить тестовую неделю" }).click();
    await page.getByRole("list", { name: "История отправки" }).getByText(new RegExp(date)).first().waitFor();
    await until(async () => await page.getByTestId("rise-pending").textContent() === "0", "доставка недели " + date);
  };
  const publish = (data, key = randomUUID()) => page.request.post(ORIGIN + "/v1/source/weeks", {
    headers: { Authorization: publisher, "Idempotency-Key": key }, data
  });
  await page.goto(settings);
  await status("Войдите в локальный тестовый аккаунт");
  await page.getByLabel("Ключ тестового входа").fill(worker.bootstrap);
  await page.getByRole("button", { name: "Войти в тестовый аккаунт" }).click();
  await status("Ожидаем подключения компьютера");

  let pc = await launch(1366, 768);
  const pair = async () => {
    const challenge = await pc("pair");
    assert.ok(challenge.qr && /^[\w-]{12}$/.test(challenge.code), challenge.message);
    await page.getByLabel("Код или QR-ссылка компьютера").fill(challenge.code);
    await page.getByRole("button", { name: "Открыть подтверждение QR" }).click();
    await page.getByRole("button", { name: "Подтвердить", exact: true }).click();
    await status("Привязка подтверждена");
    await until(async () => {
      const state = await pc("state");
      assert.doesNotMatch(state.message, /Полномочия не сохранены|Код истёк|Привязка отклонена/);
      return state.linked && !state.busy;
    }, "подтверждение привязки в Godot");
    await page.goto(settings);
    await status("Устройство подключено");
  };
  await pair();
  const genesis = observe("Основание", await pc("enroll", { monday: "2025-01-06" }));
  assert.equal(genesis.holdings, 5);
  assert.equal(genesis.weeks, 0);
  const oldBytes = await readFile(genesis.slot);
  await pc("map");
  await shot(pc, "01-godot-genesis-1366", 1366, 768);
  assert.equal((await pc("refresh")).refreshed, true, "rotation of writer credentials");

  await add("2025-01-06", "rated", "cardio");
  const firstEvent = delivered;
  const rated = observe("Недельный рост", await pc("sync"));
  assert.equal(rated.weeks, 1);
  assert.equal(rated.quota, 12);
  assert.ok(rated.resources.gold > genesis.resources.gold);
  if (evidence) {
    const viewport = page.viewportSize();
    await page.setViewportSize({ width: viewport.width, height: 940 });
    await page.getByTestId("rise-panel").evaluate(panel => panel.scrollIntoView({ block: "start" }));
    await page.screenshot({ path: join(evidence, "02-workout-delivered.png"), scale: "css" });
    await page.setViewportSize(viewport);
  }
  assert.equal((await publish(firstEvent.data, firstEvent.key)).status(), 200);
  assert.equal((await pc("sync")).hash, rated.hash);
  const capture = observe("Завоевание", await pc("capture", { quantity: 5 }));
  assert.equal(capture.holdings, 10);
  const farm = observe("Строительство", await pc("build"));
  assert.ok(farm.quote && farm.resources.gold < capture.resources.gold);
  assert.equal(farm.generation, capture.generation + 1);
  dropCommit = true;
  const lost = observe("Обоз после потери ответа", await pc("convoy"));
  assert.ok(replyLost);
  assert.equal(lost.hash, farm.hash);
  assert.equal(lost.pending, true);
  const recovered = observe("Обоз после сверки", await pc("sync"));
  assert.equal(recovered.pending, false);
  assert.equal(recovered.generation, farm.generation + 1);
  assert.ok(recovered.resources.logistics > farm.resources.logistics);
  const checkpoint = observe("Сохранение контрольной точки", await pc("checkpoint"));
  assert.equal(checkpoint.hash, recovered.hash);
  assert.match(checkpoint.message, /сохранена и подтверждена/);
  const stale = await pc("stale_quote");
  assert.equal(stale.accepted, false);
  assert.equal(stale.hash, recovered.hash);
  await pc("map");
  await shot(pc, "03-godot-expansion-1366", 1366, 768);

  // The 8.4 UI has no adverse fixture. Send an explicit v1 exercise through
  // the same synthetic publisher and Worker; the PWA diary is never opened.
  const failure = structuredClone(firstEvent.data);
  failure.week_start = "2025-01-13";
  failure.event_id = randomUUID();
  failure.rating.t_bp = -10000;
  failure.rating.cardio_credited = false;
  failure.rating.valid_sets = Object.fromEntries(Object.keys(failure.rating.valid_sets).map(key => [key, 0]));
  failure.rating.days = Array.from({ length: 7 }, (_, index) =>
    ({ date: "2025-01-" + (13 + index), mode: "ordinary", s_bp: -10000 }));
  await add("2025-01-20", "recovery");
  assert.equal((await pc("sync")).hash, recovered.hash, "missing week blocks a later neutral result");
  assert.equal((await publish(failure)).status(), 200);
  await add("2025-01-27", "coverage");
  await add("2025-02-03", "rated", "none");
  const backlog = observe("Потери и нейтральная неделя", await pc("sync"));
  assert.equal(backlog.weeks, 3);
  assert.ok(backlog.archive[1].lost.length > 0);
  assert.ok(backlog.holdings < recovered.holdings);
  assert.deepEqual(backlog.archive[2].start, backlog.archive[2].end);
  assert.equal(backlog.archive[2].status, "frozen");
  assert.match(backlog.message, /2025-01-27/);
  observations.push({ label:"Отчёты", archive:backlog.archive });

  offline = true;
  const readOnly = observe("Офлайн", await pc("sync"));
  assert.equal(readOnly.online, false);
  assert.equal(readOnly.hash, backlog.hash);
  assert.equal((await pc("capture", { quantity: 1 })).hash, backlog.hash);
  await pc("chronicle");
  await shot(pc, "04-godot-offline-chronicle-1366", 1366, 768);
  await pc("quit");
  await writeFile(genesis.slot, oldBytes);

  pc = await launch(1920, 1080);
  const rolledBack = observe("Перезапуск со старым файлом без сети", await pc("state"));
  assert.equal(rolledBack.hash, genesis.hash);
  assert.equal(rolledBack.online, false);
  offline = false;
  const restored = observe("Восстановление из R2", await pc("sync"));
  assert.equal(restored.hash, backlog.hash);
  assert.equal(restored.weeks, 3);
  await pc("map");
  await shot(pc, "05-godot-recovered-1920", 1920, 1080);
  await pc("chronicle");
  await shot(pc, "06-godot-chronicle-1920", 1920, 1080);
  await pc("map");
  await pc("menu");
  await shot(pc, "07-godot-sync-1920", 1920, 1080);

  await page.getByRole("button", { name: "Отключить компьютер" }).click();
  await status("Ожидаем подключения компьютера");
  const revoked = observe("Отзыв в Workout RPG", await pc("sync"));
  assert.equal(revoked.linked, false);
  assert.equal(revoked.hash, backlog.hash);
  await pair();
  assert.equal((await pc("sync")).hash, backlog.hash);
  const disconnected = observe("Отключение из Godot", await pc("disconnect"));
  assert.equal(disconnected.linked, false);
  assert.equal(disconnected.hash, backlog.hash);
  await pc("quit");
  if (evidence) await writeFile(join(evidence, "states.json"), JSON.stringify(observations, null, 2) + "\n");
  console.log("Stage 8.5 browser → Worker/D1/R2 → Godot: passed");
} finally {
  process.chdir(project);
  for (const child of children) if (child.exitCode === null) child.kill();
  if (browser) await browser.close();
  if (vite) await new Promise(resolve => vite.httpServer.close(resolve));
  if (worker) await worker.close();
  await rm(scratch, { recursive: true, force: true, maxRetries: 5, retryDelay: 150 });
}
