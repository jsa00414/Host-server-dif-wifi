const C='interchat-v31';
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
  const isCall=data.kind==='call'||data.title==='Incoming call';
  e.waitUntil((async()=>{
    const windows=await clients.matchAll({type:'window',includeUncontrolled:true});
    const visible=windows.some(c=>c.visibilityState==='visible');
    // WhatsApp rings inside the open app instead of also posting a banner.
    if(isCall&&visible){
      windows.forEach(c=>c.postMessage({type:'incoming-call'}));
      return;
    }
    await self.registration.showNotification(data.title||'Interchat',{
      body:data.body||'New activity',
      icon:'/icon.svg',
      badge:'/icon.svg',
      tag:isCall?'incoming-call':'interchat-message',
      renotify:true,
      requireInteraction:isCall,
      vibrate:isCall?[500,220,500,220,500]:[140],
      data:{url:data.url||'/',kind:isCall?'call':'message'},
      actions:isCall?[{action:'decline',title:'Decline'},{action:'accept',title:'Accept'}]:[]
    });
  })());
});
self.addEventListener('notificationclick',e=>{
  e.notification.close();
  const data=e.notification.data||{};
  const action=e.action||'';
  const url=data.url||'/';
  e.waitUntil(clients.matchAll({type:'window',includeUncontrolled:true}).then(async list=>{
    const target=list.find(c=>'focus' in c);
    if(target){
      await target.focus();
      target.postMessage({type:data.kind==='call'?'call-action':'focus',action});
      return;
    }
    const open=action&&data.kind==='call'?`/?incoming=1&call=${encodeURIComponent(action)}`:url;
    if(clients.openWindow) return clients.openWindow(open);
  }));
});
