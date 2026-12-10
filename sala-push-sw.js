const destination='/area-sala-live-preview.html';
self.addEventListener('push',event=>{
 let p;
 try{p=event.data?.json();}catch{return;}
 if(p?.type!=='sala.bill_requested'||!/^sala-bill-[a-f0-9-]{36}$/.test(p.tag||''))return;
 event.waitUntil(self.registration.showNotification('Conto richiesto',{
  body:'Apri Area Sala per vedere la richiesta.',icon:'/assets/sala-push-icon-192.png',tag:p.tag
 }));
});
self.addEventListener('notificationclick',event=>{
 event.notification.close();
 event.waitUntil((async()=>{
  const url=new URL(destination,self.location.origin).href;
  const tabs=await self.clients.matchAll({type:'window',includeUncontrolled:true});
  const tab=tabs.find(x=>x.url===url);return tab?tab.focus():self.clients.openWindow(url);
 })());
});
