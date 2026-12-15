"use strict";
const status = document.querySelector("[role=status]");
document.querySelector("button").onclick = async () => {
  try {
    const response=await fetch("/v1/source/connection", {cache:"no-store"});
    if (response.status === 401) status.textContent="Войдите с ключом доступа.";
    else if (response.ok) {
      const connection=await response.json();
      status.textContent=connection.writer ? "Компьютер привязан." : "Аккаунт подключён. Компьютер пока не привязан.";
    } else status.textContent="Синхронизация временно недоступна.";
  } catch { status.textContent="Нет соединения с сервером."; }
};
if ("serviceWorker" in navigator) void navigator.serviceWorker.register("./sw.js").catch(() => {});
