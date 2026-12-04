/* V5.6 persistent department notices. No void creation. */
(function(){
"use strict";
const labels={customer_changed_mind:"Ripensamento",order_error:"Errore ordine",unavailable:"Non disponibile",preparation_error:"Errore preparazione",other:"Altro"};
function node(tag,text,cls){const n=document.createElement(tag);if(text!=null)n.textContent=String(text);if(cls)n.className=cls;return n}
function mount({host,db,department,canAck,onAck,onNew}){
 if(!host||!["bar","kitchen"].includes(department))throw Error("Invalid notice panel");
 let notices=[],fresh=false,busy=false,loading=false,seen=new Set(),generation=0,signature="";
 const request=async(name,args)=>{const {data,error}=await db.rpc(name,args);if(error)throw error;return data};
 function render(){
  const key=JSON.stringify([notices,fresh,busy,!!canAck()]);
  if(key===signature)return;signature=key;host.replaceChildren();
  host.hidden=fresh&&!notices.length;if(host.hidden)return;
  host.append(node("h2","STORNI DA VISIONARE","hw56-notice-heading"));
  if(!fresh)host.append(node("p","Avvisi non aggiornati. Aggiorna prima di procedere.","hw56-notice-error"));
  for(const n of notices){
   const card=node("article",null,"hw56-notice-card");
   const title=node("strong",String(n.table_number||"").startsWith("B-")?"Banco "+String(n.table_number).slice(2,10).toUpperCase()+" · #"+n.order_number:"Tavolo "+n.table_number+" · #"+n.order_number);
   card.append(title,node("div","−"+n.void_quantity+" × "+n.product_name,"hw56-notice-item"),node("p","Motivo: "+(labels[n.reason]||"Da verificare")+(n.reason_note?" · "+n.reason_note:"")));
   if(canAck()){const b=node("button","PRESA VISIONE","hw56-notice-ack");b.type="button";b.disabled=busy||!fresh;b.onclick=async()=>{if(busy||!fresh||!canAck())return;busy=true;render();try{await request("hw56_ack_void_notice",{p_request:n.request_id,p_department:department});notices=notices.filter(x=>x.request_id!==n.request_id);fresh=false;}catch(e){fresh=false;}finally{busy=false;render();await refresh();if(typeof onAck==="function")await onAck();}};card.append(b)}else card.append(node("small","Solo lettura · conferma riservata al reparto autorizzato"));
   host.append(card);
  }
 }
 async function refresh(){
  if(loading||busy)return fresh;loading=true;const epoch=++generation;
  try{const data=await request("hw56_department_void_notices",{p_department:department});if(!Array.isArray(data))throw Error("Invalid notice data");if(epoch!==generation)return false;
  const arrivals=data.filter(n=>!seen.has(n.request_id));seen=new Set(data.map(n=>n.request_id));notices=data;fresh=true;if(arrivals.length&&typeof onNew==="function")onNew();
  }catch(e){if(epoch===generation)fresh=false;}finally{loading=false;render()}return fresh;
 }
 function clear(){generation++;notices=[];fresh=true;seen.clear();signature="";host.replaceChildren();host.hidden=true}
 return {refresh,clear,blocks:orderId=>!fresh||notices.some(n=>n.order_id===orderId)};
}
window.HW56Notices=Object.freeze({mount});
})();