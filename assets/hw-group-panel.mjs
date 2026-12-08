const euro=n=>new Intl.NumberFormat('it-IT',{style:'currency',currency:'EUR'}).format(Number(n)/100);
const elem=(tag,text,kind)=>{const e=document.createElement(tag);if(text!=null)e.textContent=text;if(kind)e.className=kind;return e};
const err=e=>{const s=String(e?.message||'Azione non confermata');return s.includes('confirm in Sala')?'Ci sono comande pronte da servire. Segnale come servite in Sala.':s};
export function mountGroupPanel({host,client,role,canEdit,canPay,canClose,onChange,selected}){
 const cash=role==='cash', css=cash?'hw-button':'btn';
 let state={groups:[],tables:[],history:[]}, ready=false,busy=false,open=false,preview=null,note='',alert=false,signature='',timer=0,epoch=0;
 let second='', confirmRecord=null;const receiptDrafts=new Map();const attempts=new Map();
 let permissionRefreshers=[];
 const syncPermissions=()=>permissionRefreshers.forEach(f=>f());
 const permissionButton=(label,action,allowed)=>{
  const button=btn(label,action,true);
  const sync=()=>{button.disabled=busy||!ready||!allowed()};
  permissionRefreshers.push(sync);sync();return button;
 };
 const closed=id=>!!id&&Array.isArray(state.closed_members)&&state.closed_members.includes(id);
 const has=id=>!!id&&(closed(id)||state.groups.some(g=>g.bill.tables.some(t=>t.session_id===id)));
 async function rpc(name,args){const {data,error}=await client.rpc(name,args);if(error)throw error;return data}
 const btn=(text,cb,disabled=false)=>{const b=elem('button',text,css);b.type='button';b.disabled=busy||disabled;b.onclick=cb;return b};
 function signal(text,isError){note=text;alert=!!isError;const el=host.querySelector('[data-group-status]');if(el){el.textContent=note;el.setAttribute('role',alert?'alert':'status');}}
 async function update(force=false){
  if(document.hidden||busy&&!force)return;
  const revision=++epoch;
  try{
   const next=await rpc('hw_lab_preview_state');
   if(!next||!Array.isArray(next.groups)||!Array.isArray(next.tables))throw Error('Stato conti uniti non verificabile');
   if(revision!==epoch||busy&&!force)return;
   const sig=JSON.stringify(next);
   if(sig!==signature||!ready||force){signature=sig;state=next;ready=true;render();onChange?.();}
  }catch(e){
   if(revision!==epoch||busy&&!force)return;
   ready=false;
   // Never erase the last known memberships because a refresh failed.
   signal('Conti uniti non aggiornati. Riprova prima di incassare.',true);render();
  }
 }
 async function run(name,args,result,allow){
  if(busy||!ready||!allow())return;
  busy=true;render();
  try{await rpc(name,args);preview=null;signal(result,false);}
  catch(e){signal(err(e),true);}
  finally{busy=false;await update(true);}
 }
 const controls=(parent,...buttons)=>{const n=elem('div',null,'hw-group-controls');n.style.cssText='display:flex;flex-wrap:wrap;gap:8px;margin:8px 0';n.append(...buttons);parent.append(n)}
 function select(label,selected,cb,other){
  const outer=elem('label',label), menu=elem('select');menu.setAttribute('aria-label',label);
  menu.add(new Option('Seleziona',''));for(const t of state.tables){if(t.id!==other)menu.add(new Option('Tavolo '+t.table_number,t.id))}
  menu.value=selected;menu.disabled=busy||!ready||!canEdit();menu.onchange=()=>{cb(menu.value);preview=null;render()};outer.append(menu);return outer;
 }
 function textInput(title,max=80){
  const label=elem('label',title+' '),input=elem('input');input.maxLength=max;input.autocomplete='off';label.append(input);return [label,input];
 }
 const byTable=id=>state.groups.find(g=>g.bill.tables.some(t=>t.session_id===id));
 const directions=g=>{
  const main=g.bill.tables.find(t=>t.session_id===g.master_session_id);
  return [main,g.bill.tables.find(t=>t.session_id!==g.master_session_id)];
 };
 const labelOf=id=>{
   const g=id&&byTable(id);if(!g)return '';
   const [master,linked]=directions(g);if(!master||!linked)return '';
   return id===master.session_id?'Principale · collegato '+linked.table_number:'Collegato al '+master.table_number;
 };
 function render(){
  permissionRefreshers=[];host.hidden=false;host.replaceChildren();
  if(cash)host.append(elem('h2','Conti dei tavoli principali'));
  const status=elem('p',note);status.dataset.groupStatus='';status.setAttribute('role',alert?'alert':'status');host.append(status);
  if(!ready){controls(host,btn('Verifica collegamenti',()=>update(true)));return}
  if(!cash){
   const id=selected?.(), active=byTable(id);
   if(active){
    const [main,satellite]=directions(active);
    if(!main||!satellite){host.hidden=true;return}
    const isMaster=id===main.session_id;
    const card=elem('article');card.append(elem('strong',isMaster?'Tavolo principale '+main.table_number:'Collegato al tavolo '+main.table_number));
    if(isMaster)card.append(elem('p','Tavolo collegato: '+satellite.table_number));
    card.append(elem('small','Il conto si incassa sul tavolo '+main.table_number+'. Entrambi i QR restano attivi.'));
    if(isMaster&&!active.reserve_pending&&!active.recorded_at){
      const confirming=preview?.kind==='undo';
      if(confirming)controls(card,btn('Conferma scollegamento',()=>run('hw_lab_preview_undo',{p_id:active.id},'Tavolo scollegato.',canEdit),!canEdit()),btn('Annulla',()=>{preview=null;render()}));
      else controls(card,btn('Scollega '+satellite.table_number,()=>{preview={kind:'undo'};render()},!canEdit()));
    }
    host.append(card);return;
   }
   const main=state.tables.find(t=>t.id===id);
   if(!main||!state.allow_new){host.hidden=true;return}
   if(!open){controls(host,btn('Collega tavolo',()=>{open=true;render()},!canEdit()));return;}
   const linked=state.tables.find(t=>t.id===second&&t.id!==id);
   host.append(elem('p','Tavolo principale: '+main.table_number));
   host.append(select('Tavolo da collegare',second,v=>{second=v},id));
   controls(host,btn('Conferma collegamento',async()=>{
    preview ||= {kind:'link',id:crypto.randomUUID()};
    await run('hw_lab_merge',{p_id:preview.id,p_first:id,p_second:linked.id,p_first_rev:main.revision,p_second_rev:linked.revision},
      'Collegamento salvato.',canEdit);
    if(!alert){open=false;second='';render();}
   },!linked||!canEdit()),btn('Annulla',()=>{open=false;second='';preview=null;render()}));
   return;
  }
  for(const g of state.groups){
   const [main,satellite]=directions(g);if(!main||!satellite)continue;
   const a=elem('article');a.append(elem('h3','Conto tavolo '+main.table_number),elem('p','Tavolo collegato: '+satellite.table_number));
   a.append(elem('p',euro(g.bill.total_cents)+(g.recorded_at?' · Saldato':' · '+g.bill.covers+' coperti')));
   const d=elem('details'), list=elem('ul');d.append(elem('summary','Dettaglio per tavolo e persona'),list);
   for(const t of g.bill.tables){
    list.append(elem('li','Tavolo '+t.table_number+' · '+euro(t.bill.total_cents)));
    for(const p of t.bill.people||[]){
     if(!p.person&&!p.total_cents)continue;
     list.append(elem('li',(p.person_label||(p.person?'Persona '+p.person:'Non assegnato'))+' · Tavolo '+t.table_number+(p.person?' · Coperto '+p.person:'')+' · '+euro(p.total_cents)));
    }
   }
   a.append(d);host.append(a);
   if(cash&&!g.attempt&&!g.recorded_at){
    for(const method of ['cash','pos']){
     const key=g.id+':'+method;
     controls(a,permissionButton(method==='cash'?'Contanti':'POS',()=>{
      if(!attempts.has(key))attempts.set(key,crypto.randomUUID());
      return run('hw_lab_merge_reserve',{p_id:g.id,p_attempt:attempts.get(key),p_total:g.bill.total_cents,p_method:method},'Riserva confermata. Verifica e incassa una sola volta tramite Bacco/POS.',canPay);
     },canPay));
    }
   }
   if(cash&&g.reserve_pending){
    a.append(elem('p',g.mine?'Conto riservato da questa Cassa':'Conto riservato da un’altra Cassa'));
    if(g.mine||g.admin){
     const [label,input]=textInput('Riferimento ricevuta');
     const ownConfirm=confirmRecord?.id===g.id&&confirmRecord.attempt===g.attempt;
     input.value=receiptDrafts.get(g.attempt)||'';
     const submit=btn(g.mine?'Registra incasso ricevuto':'Recupera incasso già ricevuto',()=>{
      confirmRecord={id:g.id,attempt:g.attempt,reference:input.value};render();
     },true);
     const final=btn('Conferma incasso già ricevuto',()=>run(g.mine?'hw_lab_merge_record':'hw_lab_merge_recover',
      {p_id:g.id,p_attempt:g.attempt,p_receipt:input.value},'Incasso ricevuto registrato una sola volta.',canPay),true);
     const sync=()=>{receiptDrafts.set(g.attempt,input.value);submit.disabled=final.disabled=busy||!canPay()||input.value.trim().length<5};
     input.oninput=sync;permissionRefreshers.push(sync);sync();a.append(label);
     if(!ownConfirm)a.append(submit);
     else{
      a.append(elem('p','Verifica la ricevuta originale del pagamento già ricevuto. Questa conferma non addebita il cliente.'));
      controls(a,final,btn('Torna al conto',()=>{confirmRecord=null;render()}));
     }
     const no=elem('input'),confirm=elem('label');no.type='checkbox';confirm.append(no,document.createTextNode(' Confermo che non è stato incassato nulla.'));
     const [reasonLabel,reason]=textInput('Motivo annullamento',500);
     const cb=btn('Annulla riserva',async()=>{await run('hw_lab_merge_cancel',{p_id:g.id,p_attempt:g.attempt,p_not_collected:no.checked,p_reason:reason.value},'Riserva annullata. Nessun incasso registrato.',canPay);
      if(!alert){attempts.delete(g.id+':cash');attempts.delete(g.id+':pos');}},true);
     const syncCancel=()=>{cb.disabled=busy||!canPay()||!no.checked||!reason.value.trim()};
     no.onchange=reason.oninput=syncCancel;permissionRefreshers.push(syncCancel);syncCancel();
     a.append(confirm,reasonLabel,cb);
    }
   }
   if(cash&&g.recorded_at)controls(a,permissionButton('Chiudi entrambi i tavoli',()=>run('hw_lab_merge_close',{p_id:g.id},'Entrambi i tavoli chiusi.',canClose),canClose));
  }
  if(cash&&!state.groups.length&&!state.history?.length){host.hidden=true;return;}
  if(cash&&state.history?.length){
   const d=elem('details'),l=elem('ul');d.append(elem('summary','Storico ricevute unificate'),l);
   for(const r of state.history)l.append(elem('li','Tavolo '+(r.master_table??r.allocations.map(o=>o.table_number).join(' + '))+(r.master_table?' · Collegato '+r.allocations.filter(o=>String(o.table_number)!==String(r.master_table)).map(o=>o.table_number).join(', '):'')+' · '+euro(r.cents)+' · '+r.receipt));
   host.append(d);
  }
  controls(host,btn('Aggiorna conti uniti',()=>update(true)));
 }
 // No continuous re-render while a form is being edited: status checks still run server-side on every action.
 timer=setInterval(()=>{if(!host.contains(document.activeElement)||document.activeElement?.tagName==='BUTTON')void update();},12000);
 void update();
 const bills=()=>state.groups.map(g=>{const parts=g.bill.tables.map(t=>t.bill);const add=k=>parts.reduce((sum,t)=>sum+Number(t[k]),0);return {id:g.id,bill:{table_number:'unito',remaining_cents:add('remaining_cents'),paid_cents:add('paid_cents'),overpaid_cents:add('overpaid_cents'),reconciliation_required:parts.some(t=>t.reconciliation_required)}}});
 return {contains:has,closed,bills,syncPermissions,tableLabel:labelOf,selectedChanged:()=>{open=false;second='';preview=null;note='';render()},refresh:()=>update(true),dispose:()=>clearInterval(timer)};
}
