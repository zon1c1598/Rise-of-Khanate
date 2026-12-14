import { execFile, spawn } from "node:child_process";
import { existsSync } from "node:fs";
import { mkdir, mkdtemp, rm } from "node:fs/promises";
import { createRequire } from "node:module";
import { homedir, tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";
import { once } from "node:events";
import { promisify, parseArgs } from "node:util";

const run = promisify(execFile);
const project = fileURLToPath(new URL("../../../", import.meta.url));
const desktop = join(homedir(), "Desktop", "my_projects");
const { values } = parseArgs({ options: { godot: { type: "string" }, workout: { type: "string" }, smoke: { type: "boolean" } } });
const godot = resolve(values.godot ?? join(desktop, "Godot_v4.8-stable_win64.exe", "Godot_v4.8-stable_win64_console.exe"));
const workout = resolve(values.workout ?? join(desktop, "WORKOUT_2", "workout-tracker-r023-remarks-8-9", "workout-tracker-r018-pwa"));
const csc = join(process.env.SystemRoot ?? "C:/Windows", "Microsoft.NET/Framework64/v4.0.30319/csc.exe");
const chrome = ["C:/Program Files/Google/Chrome/Application/chrome.exe",
  "C:/Program Files (x86)/Microsoft/Edge/Application/msedge.exe"].find(existsSync);
let scratch, worker, vite, browser, game, stopped;

async function cleanUp() {
  if (stopped) return stopped;
  stopped = (async () => {
    if (game && game.exitCode === null && game.signalCode === null) {
      const exited = once(game, "exit");
      game.kill();
      await exited.catch(() => {});
    }
    await browser?.close();
    if (vite) await new Promise(resolveClose => vite.httpServer.close(resolveClose));
    await worker?.close();
    process.chdir(project);
    if (scratch) await rm(scratch, { recursive: true, force: true, maxRetries: 5, retryDelay: 150 });
  })();
  return stopped;
}

for (const signal of ["SIGINT", "SIGTERM"]) process.on(signal, () => {
  void cleanUp().then(() => process.exit(0), () => process.exit(1));
});

try {
  if (process.platform !== "win32" || Number(process.versions.node.split(".")[0]) < 22) {
    throw new Error("Для стенда требуются Windows и Node.js 22 или новее.");
  }
  if (!existsSync(godot)) throw new Error("Godot 4.8 не найден. Укажите полный путь через --godot.");
  if (!existsSync(join(workout, "src/rpg/rise/panel.tsx"))) {
    throw new Error("Рабочая копия Workout RPG не найдена. Укажите её каталог через --workout.");
  }
  if (!existsSync(csc)) throw new Error("Не найден компилятор .NET Framework 4.x (csc.exe).");
  if (!chrome) throw new Error("Для изолированного браузера установите Chrome или Microsoft Edge.");
  if (!existsSync(join(project, "cloud/sync/node_modules/miniflare/package.json"))) {
    throw new Error("В каталоге Rise/cloud/sync выполните npm install --no-audit --no-fund --package-lock=false.");
  }
  const requireWorkout = createRequire(join(workout, "package.json"));
  for (const dependency of ["playwright", "vite"]) {
    try { requireWorkout.resolve(dependency); }
    catch { throw new Error("В каталоге Workout RPG не установлены зависимости npm. Выполните npm ci."); }
  }
  scratch = await mkdtemp(join(tmpdir(), "rok86-stand-"));
  const env = { ...process.env, APPDATA: join(scratch, "godot-profile") };
  await mkdir(join(project, ".godot"), { recursive: true });
  await run(csc, ["/nologo", "/target:exe", "/reference:System.Security.dll", "/reference:System.Web.Extensions.dll",
    "/out:" + join(project, ".godot/linked-authority.exe"), join(project, "src/sync/windows_authority.cs")], { windowsHide: true });
  console.log("Подготавливаем игру и специальную сборку Workout RPG…");
  const imported = await run(godot, ["--headless", "--path", project, "--editor", "--import", "--quit"],
    { env, windowsHide: true, maxBuffer: 1024 * 1024 * 8 });
  if (imported.stderr.includes("SCRIPT ERROR")) throw new Error("Godot обнаружил ошибку скрипта при импорте.");
  const { ORIGIN, startWorkoutWorker } = await import("./local-workout.mjs");
  const { build, preview } = await import(pathToFileURL(requireWorkout.resolve("vite")).href);
  const { chromium } = requireWorkout("playwright");
  process.chdir(scratch);
  worker = await startWorkoutWorker();
  process.chdir(workout);
  const outDir = join(scratch, "workout");
  const options = { mode: "rok-sync", logLevel: "error", build: { outDir } };
  await build(options);
  vite = await preview(options);
  browser = await chromium.launch({ executablePath: chrome, headless: false });
  const context = await browser.newContext();
  const session = await context.request.post(ORIGIN + "/v1/test/phone-session",
    { headers: { Authorization: "Bearer " + worker.bootstrap } });
  if (session.status() !== 201) throw new Error("Не удалось открыть синтетическую сессию Workout RPG.");
  const page = await context.newPage();
  await page.goto(ORIGIN + "/rpg/#settings");
  const flags = values.smoke ? ["--quit-after", "420"] : [];
  game = spawn(godot, ["--path", project, ...flags, "res://scenes/atlas_sync.tscn", "--", "--sync-key-id=" + worker.keyId],
    { env, stdio: "inherit", windowsHide: false });
  console.log("Стенд готов. Закройте Rise of Khanate, чтобы завершить тестовый запуск.");
  const [code] = await once(game, "exit");
  if (code !== 0) throw new Error("Godot завершился с ошибкой.");
} catch (error) {
  const message = error.code === "EADDRINUSE" ? "Порт стенда занят. Закройте другой тестовый запуск." : error.message;
  // Tool diagnostics may include local paths. No session, header, or bootstrap value is printed.
  console.error("Запуск стенда остановлен. " + String(message).split(/\r?\n/, 1)[0]);
  process.exitCode = 1;
} finally {
  await cleanUp().catch(() => { console.error("Завершение стенда требует проверки."); process.exitCode = 1; });
}
