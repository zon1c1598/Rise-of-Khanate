import {execFileSync} from "node:child_process";
import {X509Certificate,createHash} from "node:crypto";
import {mkdtemp,readFile,rm} from "node:fs/promises";
import {createRequire} from "node:module";
import {tmpdir} from "node:os";
import {join,resolve} from "node:path";
import {fileURLToPath,pathToFileURL} from "node:url";
import {startWorkoutWorker} from "./local-workout.mjs";

export async function localPasskeyStand(workout,scratch,{dropResponse,port=48187}={}) {
  const workoutRequire=createRequire(join(workout,"package.json"));
  const {build}=await import(pathToFileURL(workoutRequire.resolve("vite")).href);
  const assets=join(scratch,"app");
  await build({root:workout,configFile:join(workout,"vite.passkey.config.js"),
    mode:"rok-passkey",logLevel:"error",build:{outDir:assets}});
  const key=join(scratch,"localhost.key");
  const cert=join(scratch,"localhost.crt");
  execFileSync(process.env.ROK_OPENSSL ?? "C:/Program Files/Git/usr/bin/openssl.exe",[
    "req","-x509","-newkey","rsa:2048","-nodes","-days","1","-subj","/CN=localhost",
    "-addext","subjectAltName=DNS:localhost","-keyout",key,"-out",cert
  ],{env:{...process.env,MSYS2_ARG_CONV_EXCL:"*"},stdio:"ignore",windowsHide:true});
  const pem=await readFile(cert);
  const pin=createHash("sha256").update(new X509Certificate(pem).publicKey.export({type:"spki",format:"der"})).digest("base64");
  const origin="https://localhost:"+port;
  const previous=process.cwd();
  process.chdir(scratch);
  try {
    const worker=await startWorkoutWorker({origin,port,witnessD1:true,compactOnly:true,dropResponse,
      passkey:{assets,tls:{key:await readFile(key),cert:pem}}});
    return {...worker,origin,cert,pin,assets};
  } finally {
    process.chdir(previous);
  }
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const path=process.argv[2] ?? process.env.ROK_WORKOUT;
  if (!path) throw Error("Укажите путь к рабочей копии Workout RPG.");
  const scratch=await mkdtemp(join(tmpdir(),"rok872-stand-"));
  try {
    const stand=await localPasskeyStand(resolve(path),scratch);
    console.log("Workout RPG:",stand.origin+"/rpg/#settings");
    console.log("Отпечаток публичного ключа TLS для изолированного Chromium:",stand.pin);
    console.log("Одноразовый код регистрации локального владельца:",stand.bootstrap);
    console.log("Аргументы Godot:",["--sync-compact","--sync-origin="+stand.origin,
      "--sync-key-id="+stand.keyId,"--sync-ca="+stand.cert].map(x=>JSON.stringify(x)).join(" "));
    await new Promise(done=>{
      process.once("SIGINT",done);
      process.once("SIGTERM",done);
    });
    await stand.close();
  } finally {
    await rm(scratch,{recursive:true,force:true,maxRetries:5,retryDelay:200});
  }
}
