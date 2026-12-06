(function(){
const reasons={order_error:'Errore in comanda',customer_changed_mind:'Ripensamento cliente',unavailable:'Articolo terminato',preparation_error:'Errore di preparazione',other:'Altro'};
window.hwVoidNotices=function({host,department,rpc,canAck,refresh}){
 let busy=false;
 const panel=document.createElement('section'),title=document.createElement('h3'),status=document.createElement('p'),rows=document.createElement('div');
 panel.className='void-notice-panel';panel.hidden=true;title.textContent='Storni da confermare';status.setAttribute('role','status');
 panel.append(title,status,rows);host.before(panel);
 async function read(){try{const data=await rpc('hw_department_void_notices',{p_department:department});return Array.isArray(data)?data:null}catch{return null}}
 function render(data){
  if(busy)return;
  panel.hidden=Array.isArray(data)&&data.length===0;status.textContent=data===null?'Avvisi storno non disponibili. Aggiorna prima di avanzare la preparazione.':'';
  rows.replaceChildren();
  for(const n of data||[]){
   const row=document.createElement('div'),line=document.createElement('p');
   const name=window.hwStaffOrderLanguage?.name(n.product_name,'it')||n.product_name;
   line.textContent='Tavolo '+n.table_number+' · #'+n.order_number+' · Storna '+n.void_quantity+' × '+name+' · '+(reasons[n.reason]||'Storno')+(n.reason_note?' · '+n.reason_note:'');
   row.append(line);
   if(canAck()){
    const b=document.createElement('button');b.type='button';b.className='hw-void-ack';b.textContent='Conferma presa visione';
    b.onclick=async()=>{
     if(busy||!canAck())return;busy=true;rows.querySelectorAll('button').forEach(x=>x.disabled=true);
     try{
      const data=await rpc('hw_department_ack_void',{p_request:n.request_id,p_department:department});
      if(data?.request_id!==n.request_id||!data.acknowledged_at)throw Error('Esito non confermato');
      row.remove();panel.hidden=!rows.childElementCount;
     }catch(e){status.textContent='Presa visione da verificare. Premi Aggiorna o riprova.';}
     finally{busy=false;rows.querySelectorAll('button').forEach(x=>x.disabled=false);void refresh();}
    };
    row.append(b);
   }
   rows.append(row);
  }
 }
 return {read,render,hide(){panel.hidden=true;rows.replaceChildren();}};
};
}());
