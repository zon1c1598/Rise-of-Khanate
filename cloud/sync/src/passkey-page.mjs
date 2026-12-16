import {secret} from "./http.mjs";

function client() {
  const $ = id => document.getElementById(id);
  const message = value => { $("message").textContent = value; };
  const from64 = value => Uint8Array.from(atob(value.replace(/-/g,"+").replace(/_/g,"/")),c=>c.charCodeAt(0));
  const to64 = value => btoa(String.fromCharCode(...new Uint8Array(value))).replace(/\+/g,"-").replace(/\//g,"_").replace(/=+$/g,"");
  const qr = new URL(location.href).searchParams.get("pair") || "";
  if (/^[A-Za-z0-9_-]{12}$/.test(qr)) $("pair").href="/pair?user_code="+qr;
  let active, prepared, csrf;
  async function api(path, data) {
    const r = await fetch("/v2/auth/"+path, data === undefined ? {} : {method:"POST",
      headers:{"Content-Type":"application/json",...(csrf ? {"X-CSRF-Token":csrf} : {})},body:JSON.stringify(data)});
    const doc = await r.json();
    if (!r.ok) throw Error("Операция отклонена ("+r.status+"). При необходимости войдите снова.");
    return doc;
  }
  function renderItems(id, items, label, group, idField) {
    $(id).replaceChildren(...items.map(item=>{
      const line = document.createElement("li"), button=document.createElement("button");
      line.append(label(item)+" ");
      button.textContent="Отозвать";
      button.onclick=()=>manage(group,{id:item[idField]});
      line.append(button);
      return line;
    }));
  }
  async function status() {
    try { active=await api("status"); } catch { active=null; }
    csrf=active?.csrf;
    $("signed-out").hidden=!!active;
    $("signed-in").hidden=!active;
    $("pair").hidden=!active || !/^[A-Za-z0-9_-]{12}$/.test(qr);
    if (active) {
      renderItems("keys",active.passkeys,row=>row.label,"passkeys","credential_id");
      renderItems("sessions",active.sessions,row=>new Date(row.created_ms).toLocaleString()+
        (row.session_id===active.current_session ? " · текущая" : ""),"sessions","session_id");
      renderItems("devices",active.devices,row=>row.label || (row.role==="writer" ? "Компьютер" : "Издатель Workout RPG"),"devices","device_id");
    }
  }
  function showCodes(response) {
    if (!response.recovery_codes) return;
    $("backup").hidden=false;
    $("backup").textContent="Сохраните одноразовые коды отдельно от телефона.\n"+response.recovery_codes.join("\n");
  }
  async function manage(action,data={}) {
    if (["codes","passkeys","sessions","devices"].includes(action) && !confirm("Подтвердить действие?")) return;
    try {
      const response=await api(action,data);
      if (action==="logout") {
        $("backup").textContent="";
        $("backup").hidden=true;
      }
      showCodes(response);
      await status();
      message("Готово.");
    } catch (err) { message(err.message); }
  }
  async function prepare(mode) {
    $("use-key").hidden=true;
    prepared=null;
    try {
      if (!window.PublicKeyCredential || !navigator.credentials) throw Error("Для входа нужен браузер с поддержкой ключей доступа.");
      const code=$("code").value.trim();
      const options=await api(mode+"/options",["recover","enroll"].includes(mode)?{code}:{});
      $("code").value="";
      options.challenge=from64(options.challenge);
      if (options.user) options.user.id=from64(options.user.id);
      for (const key of ["excludeCredentials","allowCredentials"]) {
        if (options[key]) options[key]=options[key].map(x=>({...x,id:from64(x.id)}));
      }
      prepared={mode, options};
      $("use-key").hidden=false;
      message("Продолжите с ключом доступа.");
    } catch(err) { message(err.message); }
  }
  // Call the WebAuthn API during the new click, before any network await.
  $("use-key").onclick=async ()=>{
    if (!prepared) return;
    const {mode,options}=prepared;
    prepared=null;
    $("use-key").hidden=true;
    try {
      const key=await (mode==="login" ? navigator.credentials.get({publicKey:options}) :
        navigator.credentials.create({publicKey:options}));
      const response={clientDataJSON:to64(key.response.clientDataJSON)};
      for (const field of ["attestationObject","authenticatorData","signature","userHandle"]) {
        if (key.response[field]) response[field]=to64(key.response[field]);
      }
      if (key.response.getTransports) response.transports=key.response.getTransports();
      const result=await api(mode+"/finish",{response:{id:key.id,rawId:to64(key.rawId),type:key.type,response,
        clientExtensionResults:key.getClientExtensionResults()},...(mode==="login" ? {} : {label:$("label").value||"Ключ доступа"})});
      showCodes(result);
      await status();
      message("Ключ подтверждён.");
    } catch(err) { message(err.name==="NotAllowedError" ? "Подтверждение отменено или истекло. Начните снова." : err.message); }
  };
  for (const item of document.querySelectorAll("[data-flow]")) item.onclick=()=>prepare(item.dataset.flow);
  $("codes").onclick=()=>manage("codes");
  $("logout").onclick=()=>manage("logout");
  void status();
}

export function accountPage() {
  const nonce=secret(18);
  return new Response(`<!doctype html><html lang="ru"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1"><title>Аккаунт Rise of Khanate</title>
<style nonce="${nonce}">body{color:#f3eee1;background:#151715;font:16px/1.5 system-ui;margin:0;padding:24px}main{max-width:38rem;margin:auto}
h1,h2{color:#e5be73}button,input{box-sizing:border-box;font:inherit;padding:8px;margin:4px 0;min-height:44px}button{background:#e5be73;
color:#19150d;border:0;border-radius:5px;margin-right:8px}input{max-width:100%}a{color:#f5cf85}li{margin-bottom:4px}pre{white-space:pre-wrap}</style>
</head><body><main><h1>Аккаунт Rise of Khanate</h1>
<section id="signed-out"><button data-flow="login">Войти с ключом доступа</button>
<details><summary>Регистрация или восстановление</summary>
<label>Одноразовый код <input id="code" type="password" autocomplete="off" autocapitalize="off" spellcheck="false"></label><br>
<button data-flow="enroll">Зарегистрировать владельца</button><button data-flow="recover">Восстановить доступ</button></details></section>
<section id="signed-in" hidden>
<a id="pair" hidden>Вернуться к подтверждению компьютера</a>
<h2>Ключи доступа</h2><ul id="keys"></ul><label>Имя нового ключа <input id="label" maxlength="64"></label>
<button data-flow="add">Добавить ключ доступа</button>
<h2>Сессии</h2><ul id="sessions"></ul><button id="logout">Выйти</button>
<h2>Устройства</h2><ul id="devices"></ul><button id="codes">Заменить резервные коды</button>
</section>
<p><a href="/rpg/#settings">Вернуться в Workout RPG</a></p>
<button id="use-key" hidden>Продолжить с ключом доступа</button><p role="status" id="message"></p><pre id="backup" hidden></pre>
</main><script nonce="${nonce}">(${client.toString()})();</script></body></html>`,{headers:{
    "Content-Type":"text/html; charset=utf-8","Cache-Control":"no-store","Referrer-Policy":"no-referrer",
    "X-Content-Type-Options":"nosniff","Permissions-Policy":"publickey-credentials-create=(self), publickey-credentials-get=(self)",
    "Content-Security-Policy":"default-src 'none'; script-src 'nonce-"+nonce+"'; style-src 'nonce-"+nonce+
      "'; connect-src 'self'; base-uri 'none'; frame-ancestors 'none'; form-action 'none'"
  }});
}
