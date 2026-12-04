(() => {
  "use strict";
  const url = new URL(location.href);
  if ((!url.hostname.endsWith(".vercel.app") && !["localhost", "127.0.0.1"].includes(url.hostname)) || url.searchParams.get("prova") !== "1") return;
  const key = "homelywood-ux-prova-20261204-v1";
  const id = n => "00000000-0000-4000-8000-" + String(n).padStart(12, "0");
  const account = {id:id(700), email:"operatore.prova@example.invalid"};
  const sessions = [5,8,12].map(n => ({id:id(n), table_number:String(n), covers:2, responsible_id:account.id, revision:1, opened_at:"2026-12-04T16:30:00Z"}));
  const started = Date.now();
  const fresh = () => ({
    orders:[{id:id(701),order_number:701,table_number:"5",status:"confirmed",payment_status:"unpaid",assigned_waiter:account.id,order_type:"dine_in",total:19,created_at:new Date(started-60000).toISOString(),notes:"",session_id:id(5)}],
    departments:[
      {id:id(701),order_id:id(701),order_number:701,table_number:"5",department:"kitchen",status:"ready",revision:1,items:[{quantity:1,product_name:"Cheese Burger"}]},
      {id:id(701),order_id:id(701),order_number:701,table_number:"5",department:"bar",status:"received",revision:1,items:[{quantity:1,product_name:"Birra"}]}
    ], requests:[{id:id(909),session_id:id(8),table_number:"8",created_at:new Date(started-120000).toISOString(),status:"pending",quote:{total:13,items:[{quantity:1,product_name:"Cheese Burger",selected_options:[]}]}}],
    next:702, fail:null, hideUntil:0, failedOrder:null
  });
  const state = () => {try {const s=JSON.parse(localStorage.getItem(key));if(s) return s;} catch{} return fresh();};
  const save = s => localStorage.setItem(key,JSON.stringify(s));
  const hash = () => new Date().toISOString();
  const category = {id:id(2300),bacco_code:2300,name:"Burger",active:true,dine_in_allowed:true,takeaway_allowed:false,delivery_allowed:false,sort_order:1};
  const products = [
    {id:id(2301),bacco_code:2301,name:"CHEESE BURGER",price:13,description:"Ricetta dimostrativa.",category_id:category.id,available:true,options:[]},
    {id:id(9990),bacco_code:9990,name:"BIRRA DIMOSTRATIVA",price:6,description:"Articolo di prova.",category_id:category.id,available:true,options:[],text:{name_it:"Birra dimostrativa",name_en:"Demo beer",description_it:"Birra di prova",description_en:"Demo draft beer",subtitle_it:"",subtitle_en:"",allergens:[1]}}
  ];
  const yes = data => ({data,error:null});
  const no = (message,code="PREVIEW_ONLY") => ({data:null,error:{message,code}});
  const billing = s => {
    const n=s?.table_number||"5", bill=n==="5"?2200:n==="8"?1650:1000, paid=n==="5"?1000:0;
    return {session_id:s?.id||id(5),session_revision:1,cover_revision:1,table_number:n,covers:2,people:[{person:0,total_cents:bill,paid_cents:paid,remaining_cents:bill-paid,cover_cents:0}],total_cents:bill,paid_cents:paid,remaining_cents:bill-paid,consumption_cents:bill-300,cover_cents:300,payment_enabled:false,reconciliation_required:false,overpaid_cents:0};
  };
  const visibleOrders=s=>s.orders.filter(o=>o.id!==s.failedOrder||Date.now()>=s.hideUntil);
  function from(name) {
    let rows=() => name==="orders"?visibleOrders(state()):name==="sala_table_sessions"?sessions:name==="profiles"?[{id:account.id,role:"manager",is_manager:true}]:name==="sala_payments"?[{session_id:id(5),amount_cents:1000,method:"cash",created_at:hash()}]:[];
    let chain={};
    for (const op of ["select","order","in","not","limit","range","or","filter","neq","gt","gte","lt","lte","ilike"]) chain[op]=()=>chain;
    chain.eq=(col,val)=>{const prev=rows;rows=()=>prev().filter(r=>r[col]===val);return chain;};
    chain.is=(col,val)=>{const prev=rows;rows=()=>prev().filter(r=>(r[col]??null)===val);return chain;};
    chain.like=(col,val)=>{const prev=rows;rows=()=>prev().filter(r=>String(r[col]??"").endsWith(String(val).replace(/^%/,"")));return chain;};
    chain.then=(resolve,reject)=>Promise.resolve(yes(rows())).then(resolve,reject);
    chain.maybeSingle=chain.single=async()=>yes(rows()[0]||null);
    return chain;
  }
  async function rpc(name,args={}) {
    const s=state(), session=sessions.find(x=>x.id===args.p_session||x.id===args.p_session_id), order=s.orders.find(x=>x.id===args.p_order);
    switch(name) {
      case "staff_has_area_access": return yes(true);
      case "staff_has_operation_access": return yes(!["register_payment","close_cash","create_counter_sale"].includes(args.p_operation_key));
      case "hw_catalog_v1_public_catalog": return yes({categories:[category],products,revision:1});
      case "get_staff_product_variations": case "sala_transfer_targets": return yes([]);
      case "hw53_join_table": return args.p_qr===id(505)?yes({access:id(606),session_id:id(5),table_number:"5"}):no("QR non valido");
      case "hw53_staff_resolve_qr": return yes({table_number:"5"});
      case "sala_payment_summary": return yes(billing(session));
      case "hw53_cash_detail": return yes({bill:billing(session),lines:[{quantity:1,product_name:"Cheese Burger",line_cents:1300,base_cents:1300,bacco_code:2301,order_number:701,options:[],person:0}]});
      case "hw53_checkout_status": return yes({reserved:false});
      case "hw53_inbox": return yes(s.requests);
      case "hw53_resolve":
        s.requests=s.requests.filter(x=>x.id!==args.p_request);save(s);return yes({status:args.p_action,order_id:id(701)});
      case "hw53_sala_department_status":
        return yes(s.departments.filter(x=>visibleOrders(s).some(o=>o.id===x.order_id&&o.session_id===args.p_session)));
      case "hw53_department_queue": return yes(s.departments.filter(x=>x.department===args.p_department&&visibleOrders(s).some(o=>o.id===x.order_id)));
      case "hw_sala_ready_to_serve": return yes(s.departments.filter(x=>x.status==="ready"&&!x.served).map(x=>({...x,ready_at:hash()})));
      case "hw_sala_confirm_served":
        for(const x of s.departments) if(x.order_id===args.p_order&&x.department===args.p_department)x.served=true;
        save(s); return yes(true);
      case "hw53_department_advance":
        if(args.p_department!=="bar"||args.p_status!=="ready"||!order)return no("Azione non simulata");
        for(const x of s.departments) if(x.order_id===args.p_order&&x.department==="bar") { x.status="ready"; x.revision++; }
        save(s);return yes(true);
      case "sala_send_assigned_order": {
        if(!session)return no("Tavolo di prova non disponibile","22023");
        if(s.fail==="not-saved") {s.fail=null;save(s); return no("Connessione simulata interrotta","08006");}
        const n=s.next++, items=args.p_items||[], total=items.reduce((sum,x)=>sum+Number(x.line_total||0),0);
        const o={id:id(n),order_number:n,table_number:session.table_number,status:"confirmed",payment_status:"unpaid",assigned_waiter:account.id,order_type:"dine_in",total,created_at:hash(),notes:args.p_notes||"",session_id:session.id};
        s.orders.unshift(o);
        for(const d of ["kitchen","bar"]){
          const part=items.filter(x=>(x.quick_kind||x.product_id===id(9990)?"bar":"kitchen")===d).map(x=>({quantity:x.quantity,product_name:x.quick_kind?"Birra":products.find(p=>p.id===x.product_id)?.name||"Articolo di prova"}));
          if(part.length)s.departments.push({id:o.id,order_id:o.id,order_number:n,table_number:o.table_number,department:d,status:"received",revision:1,items:part});
        }
        if(s.fail==="saved"){
          s.fail=null;s.failedOrder=o.id;s.hideUntil=Date.now()+1500;save(s);
          return no("Risposta simulata persa","08006");
        }
        save(s);return yes(o.id);
      }
      default: return no("Operazione non abilitata nella simulazione");
    }
  }
  function createClient(){
    const realtime={on(){return realtime},subscribe(){return realtime},unsubscribe(){return Promise.resolve()}};
    return {from,rpc,channel:()=>realtime,removeChannel:async()=>null,auth:{getUser:async()=>yes({user:account}),getSession:async()=>yes({session:{user:account}}),onAuthStateChange:()=>({data:{subscription:{unsubscribe(){}}}}),signOut:async()=>yes(null)}};
  }
  window.HWOperatorPreview={createClient,billRequests:()=>[{id:id(951),table_number:"12",created_at:new Date(started-50000).toISOString()}]};
  window.addEventListener("DOMContentLoaded",()=>{
    const bar=document.createElement("aside");
    bar.style.cssText="padding:8px 12px;background:#ffe5a0;color:#171204;display:flex;gap:12px;flex-wrap:wrap;align-items:center;font:700 14px system-ui;position:relative;z-index:5";
    const label=document.createElement("span"); label.textContent="ANTEPRIMA · DATI SIMULATI · NESSUN ORDINE O INCASSO REALE"; bar.append(label);
    const a=document.createElement("a");a.href="./operator-ux-preview.html";a.style.color="#211300";a.textContent="Scenari di prova";bar.append(a);
    if(url.pathname.includes("area-sala")){
      const b=document.createElement("button"),m=document.createElement("span");
      b.type="button";b.textContent="Simula perdita della risposta al prossimo invio";
      b.onclick=()=>{const s=state();s.fail="saved";save(s);m.textContent="Attivo per la prossima comanda";};
      bar.append(b,m);
    }
    document.body.prepend(bar);
  },{once:true});
})();
