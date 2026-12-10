const keyOf=s=>Uint8Array.from(atob(s.replace(/-/g,'+').replace(/_/g,'/').padEnd(Math.ceil(s.length/4)*4,'=')),b=>b.charCodeAt(0));
export function bindPushPanel(host,{rpc,registration,vapidKey,deviceId,compatible=true,permission=()=>Notification.permission,requestPermission=()=>Notification.requestPermission()}) {
 const on=host.querySelector('[data-push-on]'), off=host.querySelector('[data-push-off]'), msg=host.querySelector('[data-push-status]');
 let busy=false,current=null;
 const render=()=>{
  on.hidden=!compatible||current?.state!=='off';off.hidden=current?.state!=='on';
  on.disabled=busy||!registration||!vapidKey;off.disabled=busy;
 };
 function show(s){current=s;msg.textContent=s.state==='on'?(s.live?'Push attive su questo telefono.':'Telefono abilitato. Il servizio push non è ancora attivo.'):(s.state==='another_device'?'Le push sono configurate su un altro telefono.':'Le push sono disattivate su questo telefono.');}
 const refresh=async()=>{
  if(!compatible){msg.textContent='Su iPhone, apri Sala dall’icona sulla schermata Home.';render();return;}
  if(busy)return;
  try {show(await rpc(deviceId,'status'));}catch {current=null;msg.textContent='Impostazioni push non disponibili per questo account.';}
  render();
 };
 on.addEventListener('click',async()=>{
  if(busy||on.disabled||current?.state!=='off')return;
  busy=true;render();
  try{
   if((permission()==='default'?await requestPermission():permission())!=='granted'){
    msg.textContent='Permesso non concesso. Le push restano spente.';return;
   }
   const sub=await registration.pushManager.getSubscription()||await registration.pushManager.subscribe({userVisibleOnly:true,applicationServerKey:keyOf(vapidKey)});
   show(await rpc(deviceId,'enable',sub.toJSON()));
  }catch{msg.textContent='Attivazione non confermata. Riapri la sezione per verificare lo stato.';}finally{busy=false;render();}
 });
 off.addEventListener('click',async()=>{
  if(busy||current?.state!=='on')return;
  busy=true;render();
  try{
   const next=await rpc(deviceId,'disable');show(next);
   try{const local=await registration?.pushManager.getSubscription();await local?.unsubscribe();}catch{} // server is authoritative on disable
  }catch{msg.textContent='Disattivazione non confermata. Riprova.';}finally{busy=false;render();}
 });
 render();return {refresh};
}
