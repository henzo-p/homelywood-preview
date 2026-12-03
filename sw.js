/* Homelywood Connect: no fetch interception, no caches, no database writes. */
self.addEventListener("push", event => {
  let payload = {};
  try { payload = event.data ? event.data.json() : {}; } catch (_) {}
  if (!payload || typeof payload !== "object") payload = {};
  const title = typeof payload.title === "string" ? payload.title.slice(0,100) : "Homelywood";
  const body = typeof payload.body === "string" ? payload.body.slice(0,240) : "Hai un nuovo aggiornamento.";
  event.waitUntil(self.registration.showNotification(title || "Homelywood", {
    body, icon: "/assets/pwa/icon-192.png", data: {url:"/connect.html"}
  }));
});
self.addEventListener("notificationclick", event => {
  event.notification.close();
  event.waitUntil((async () => {
    const target = new URL("/connect.html", self.location.origin).href;
    const windows = await self.clients.matchAll({type:"window",includeUncontrolled:true});
    const existing = windows.find(client => client.url === target);
    if (existing) return existing.focus();
    return self.clients.openWindow(target);
  })());
});
