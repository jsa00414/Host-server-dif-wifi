/* Phone Gateway — caches only the public icon/manifest assets.
   Pages and /api/* always go to the network so signed-out sessions never see stale data. */
const CACHE = "sms-gateway-v1";
const ASSETS = [
  "/static/sms-app.webmanifest?v=1",
  "/static/sms-app-icon-180.png",
  "/static/sms-app-icon-192.png",
  "/static/sms-app-icon-512.png",
];

self.addEventListener("install", (event) => {
  event.waitUntil(
    caches.open(CACHE).then((cache) => cache.addAll(ASSETS)).then(() => self.skipWaiting())
  );
});

self.addEventListener("activate", (event) => {
  event.waitUntil(
    caches
      .keys()
      .then((keys) => Promise.all(keys.filter((k) => k !== CACHE).map((k) => caches.delete(k))))
      .then(() => self.clients.claim())
  );
});

self.addEventListener("fetch", (event) => {
  const url = new URL(event.request.url);
  if (event.request.method !== "GET" || url.origin !== self.location.origin) return;
  if (!url.pathname.startsWith("/static/sms-app")) return;
  event.respondWith(
    caches.match(event.request).then((hit) => hit || fetch(event.request))
  );
});
