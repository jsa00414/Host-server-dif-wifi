const C='interchat-v28';
self.addEventListener('install',e=>{self.skipWaiting()});
self.addEventListener('activate',e=>e.waitUntil(
  caches.keys().then(keys=>Promise.all(keys.filter(k=>k!==C).map(k=>caches.delete(k))))
  .then(()=>self.clients.claim())));
self.addEventListener('fetch',e=>{
  const url=new URL(e.request.url);
  if(url.pathname.startsWith('/api/'))return;
  // Network-first so design updates always show; cache is only an offline fallback.
  e.respondWith(fetch(e.request).then(r=>{
    const copy=r.clone(); caches.open(C).then(c=>c.put(e.request,copy)); return r;
  }).catch(()=>caches.match(e.request)));
});
self.addEventListener('push',e=>{
  let data={};
  try{data=e.data?e.data.json():{}}catch{}
  e.waitUntil(self.registration.showNotification(data.title||'Interchat',{
    body:data.body||'New activity',
    icon:'/icon.svg',
    badge:'/icon.svg',
    data:{url:data.url||'/'}
  }));
});
self.addEventListener('notificationclick',e=>{
  e.notification.close();
  const url=(e.notification.data&&e.notification.data.url)||'/';
  e.waitUntil(clients.matchAll({type:'window',includeUncontrolled:true}).then(list=>{
    for(const c of list){if('focus' in c) return c.focus()}
    if(clients.openWindow) return clients.openWindow(url);
  }));
});
