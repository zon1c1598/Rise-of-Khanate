"use strict";
const cacheName="rok-rpg-fixture-v1";
const shell=["/rpg/","/rpg/style.css","/rpg/app.js","/rpg/manifest.webmanifest","/rpg/icon-192.png","/rpg/icon-512.png"];
self.addEventListener("install",event=>event.waitUntil(caches.open(cacheName).then(cache=>cache.addAll(shell))));
self.addEventListener("activate",event=>event.waitUntil(caches.keys().then(keys=>
  Promise.all(keys.filter(key=>key.startsWith("rok-rpg-fixture-") && key!==cacheName).map(key=>caches.delete(key))))));
self.addEventListener("fetch",event=>{
  const url=new URL(event.request.url);
  if (event.request.method === "GET" && url.origin === self.location.origin && !url.search && shell.includes(url.pathname)) {
    event.respondWith(fetch(event.request).catch(async ()=>await caches.match(event.request) ?? Response.error()));
  }
});
