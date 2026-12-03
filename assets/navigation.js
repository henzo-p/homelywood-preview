/* Homelywood Navigation V5 — preserve existing authorization and transaction handlers. */
(() => {
  "use strict";
  const page=document.currentScript.dataset.page, root="./";
  let db=null,guard=()=>({}),refreshId=0,dialog,links,back,heading,trigger,opener,header,logged=false,allowed=new Set(),confirmedDeparture=false,quick,identity,loading=false,authSubscription=null,profileRole="",navLogout=false,navigationIntent=0;
  const url={home:"index.html#home",menu:"index.html#menu",booking:"index.html#prenota",beer:"index.html#borsa",info:"index.html#info",account:"account.html",workspace:"workspace.html",waiter:"area-sala-live-preview.html",kitchen:"staff.html",bar:"bar.html",cash:"cash-preview.html",management:"manager-preview.html",catalog:"manager-menu-preview.html",staffAccess:"staff-access.html"};
  const labels={home:["Home","Home"],menu:["Menù digitale","Digital menu"],booking:["Prenota","Book a table"],beer:["Borsa della Birra","Beer exchange"],info:["Informazioni","Information"],account:["Homelywood ID","Homelywood ID"],workspace:["Workspace","Workspace"],waiter:["Sala","Floor"],kitchen:["Cucina","Kitchen"],bar:["Bar","Bar"],cash:["Cassa","Cashier"],management:["Management","Management"],catalog:["Menu Manager","Menu Manager"],staffAccess:["Gestione Staff","Staff accounts"]};
  const parents={account:"home",workspace:"home",waiter:"workspace",kitchen:"workspace",bar:"workspace",cash:"workspace",management:"workspace",catalog:"management",staffAccess:"management"};
  const staffPage=!["public","account"].includes(page);
  const en=()=>{if(staffPage)return false;try{return localStorage.getItem("hw_lang")==="en"}catch(_){return document.documentElement.lang==="en"}};
  const label=k=>labels[k]?.[en()?1:0]||k;
  const paths={back:"M15 18l-6-6 6-6",menu:"M4 6h16M4 12h16M4 18h16",close:"M6 6l12 12M18 6L6 18",home:"M3 10l9-7 9 7v10H3z",account:"M20 21v-2a7 7 0 0 0-7-7h-2a7 7 0 0 0-7 7v2M12 9a4 4 0 1 0 0-8 4 4 0 0 0 0 8",workspace:"M3 3h7v7H3zM14 3h7v7h-7zM3 14h7v7H3zM14 14h7v7h-7z",waiter:"M3 19h18M5 16a7 7 0 0 1 14 0M12 6V3",kitchen:"M7 16a5 5 0 1 1-3-9 5 5 0 0 1 8-3 5 5 0 0 1 8 3 5 5 0 1 1-3 9v5H7zM7 17h10",bar:"M5 20V4h11v16zM16 7h3a2 2 0 0 1 2 2v5a2 2 0 0 1-2 2h-3M9 8v8M12 8v8",cash:"M3 5h18v14H3zM3 9h18M7 15h4",management:"M3 21V10h4v11M10 21V3h4v18M17 21v-7h4v7",catalog:"M4 3h16v18H4zM8 8h8M8 12h8M8 16h5",staffAccess:"M16 21v-2a5 5 0 0 0-5-5H9a5 5 0 0 0-5 5v2M10 10a4 4 0 1 0 0-8 4 4 0 0 0 0 8M19 8v8M15 12h8",booking:"M3 5h18v16H3zM3 10h18M7 2v6M17 2v6",beer:"M5 20V4h11v16zM16 7h3a2 2 0 0 1 2 2v5a2 2 0 0 1-2 2h-3M9 8v8M12 8v8",info:"M12 22a10 10 0 1 0 0-20 10 10 0 0 0 0 20M12 11v6M12 7h.01",exit:"M10 17l5-5-5-5M15 12H3M14 3h7v18h-7",chevron:"M9 18l6-6-6-6"};
  function icon(key){const ns="http://www.w3.org/2000/svg",s=document.createElementNS(ns,"svg"),p=document.createElementNS(ns,"path");s.setAttribute("viewBox","0 0 24 24");s.setAttribute("aria-hidden","true");s.setAttribute("fill","none");s.setAttribute("stroke","currentColor");s.setAttribute("stroke-width","1.7");s.setAttribute("stroke-linecap","round");s.setAttribute("stroke-linejoin","round");p.setAttribute("d",paths[key]||paths.info);s.append(p);return s}
  const publicKeys=["home","menu","booking","beer","info","account"];
  function operationalKeys(){const priority=page==="catalog"||page==="staffAccess"?["management","catalog","staffAccess","workspace"]:page==="management"?["management","catalog","staffAccess","workspace"]:["workspace",page,"waiter","kitchen","bar","cash","management","catalog","staffAccess"];return [...new Set([...priority,"waiter","kitchen","bar","cash","management","catalog","staffAccess","workspace"])].filter(k=>allowed.has(k))}

  const section=()=>page==="public"?({menu:"menu",prenota:"booking",borsa:"beer",info:"info"}[location.hash.slice(1)]||"home"):page;
  const state=()=>{try{return guard()||{}}catch(_){return {block:true}}};
  window.hwNavBind=(client,check)=>{if(authSubscription)authSubscription.unsubscribe();db=client;if(typeof check==="function")guard=check;if(db?.auth?.onAuthStateChange){const {data}=db.auth.onAuthStateChange((event)=>{if(event==="SIGNED_OUT"){++refreshId;allowed.clear();logged=false;profileRole="";loading=false;render()}else if(event==="SIGNED_IN"&&header&&(staffPage||dialog?.open))setTimeout(refresh,0)});authSubscription=data.subscription}if(header&&staffPage)refresh();};
  const notice=(it,eng)=>window.alert(en()?eng:it);
  function mayLeave(same=false){const s=state();if(s.block||(!same&&s.uncertain)){notice("Operazione in corso o da verificare. Completa la procedura prima di cambiare pagina.","An operation is in progress or needs verification. Complete it before leaving.");return false}if(!same&&s.dirty&&!confirm(en()?"Unsaved changes may be lost. Leave this page?":"Le modifiche o bozze non salvate potrebbero andare perse. Vuoi uscire?"))return false;return true}
  async function go(key){
    if(!url[key])return;
    const intent=++navigationIntent,same=page==="public"&&url[key].startsWith("index.html#");
    if(!publicKeys.includes(key)){
      await refresh();
      if(intent!==navigationIntent)return;
      if(!allowed.has(key)){
        if(key==="workspace"&&!logged){go("account");return}
        notice("Destinazione non autorizzata o verifica non disponibile.","Destination not authorized or verification unavailable.");return;
      }
    }
    if(!mayLeave(same))return;
    close();if(same){location.hash=url[key].split("#")[1];return}
    confirmedDeparture=true;location.href=root+url[key];setTimeout(()=>{confirmedDeparture=false},800);
  }
  function node(tag,cls,text){const e=document.createElement(tag);if(cls)e.className=cls;if(text)e.textContent=text;return e}
  function button(cls,text,labelText,fn){const b=node("button",cls,text);b.type="button";b.setAttribute("aria-label",labelText);b.addEventListener("click",fn);return b}
  function close(){if(dialog?.open)dialog.close()}
  function makeLink(k,cls){const a=node("a",cls);a.href=root+url[k];a.append(icon(k),node("span","hwn-link-label",label(k)));if(cls==="hwn-link")a.append(icon("chevron"));if(section()===k)a.setAttribute("aria-current","page");a.addEventListener("click",e=>{e.preventDefault();go(k)});return a}
  function addLink(k){links.append(makeLink(k,"hwn-link"))}
  function renderQuick(){if(!quick)return;quick.replaceChildren();let keys=page==="public"?["menu","booking","beer"]:page==="account"?["home","menu"]:[];if(staffPage&&!loading){const p=section();const fast=["waiter","cash","bar","kitchen"].includes(p)?["waiter","cash","bar","kitchen","workspace",...operationalKeys()]:operationalKeys();keys=[...new Set(fast)].filter(k=>k!==p&&allowed.has(k)).slice(0,2)}for(const k of keys)quick.append(makeLink(k,"hwn-quick-link"))}
  function group(it,eng){links.append(node("p","hwn-group",en()?eng:it))}
  function render(){if(!links)return;links.replaceChildren();renderQuick();
    if(staffPage){group("IL TUO WORKSPACE","YOUR WORKSPACE");if(loading)links.append(node("p","hwn-status","Verifica autorizzazioni…"));else if(!allowed.size)links.append(node("p","hwn-status","Nessuna destinazione operativa verificata."));else operationalKeys().forEach(addLink);group("HOMELYWOOD","HOMELYWOOD");addLink("home");addLink("account")}
    else{group("ESPLORA HOMELYWOOD","EXPLORE HOMELYWOOD");publicKeys.forEach(addLink);if(allowed.has("workspace")){group("AREE OPERATIVE","WORKSPACES");operationalKeys().forEach(addLink)}}
    if(logged){group("SESSIONE","SESSION");const b=button("hwn-link hwn-exit","",en()?"Sign out":"Esci",logout);b.append(icon("exit"),node("span","hwn-link-label",en()?"Sign out":"Esci"));links.append(b)}
    if(identity)identity.textContent=staffPage?(logged&&profileRole?profileRole:"HOMELYWOOD DIGITAL"):"THE MOUNTAIN STAGE";
  }
  async function logout(){if(!mayLeave())return;const existing=["logout","mgrLogout","logoutBtn","staffLogoutBtn"].map(id=>document.getElementById(id)).find(e=>e&&!e.hidden&&!e.classList.contains("hidden")&&!e.disabled&&(!e.closest(".hidden,.mgr-hidden,[hidden]")));
    close();if(existing){navLogout=true;try{existing.click()}finally{navLogout=false}return}if(!db)return;try{const {error}=await db.auth.signOut();if(error)throw error;location.href=root+url.account}catch(_){notice("Uscita non riuscita.","Could not sign out.")}}
  async function refresh(){const id=++refreshId;allowed=new Set();logged=false;profileRole="";loading=true;render();if(!db){loading=false;render();return;}
    try{const {data:sessionData,error:sessionError}=await db.auth.getSession();if(sessionError||!sessionData.session)return;
      const {data,error}=await db.auth.getUser();if(error||!data?.user)return;
      const profile=await db.from("profiles").select("role,active,is_admin,is_manager").eq("id",data.user.id).maybeSingle();
      if(id!==refreshId)return;logged=true;
      if(profile.error||profile.data?.active!==true){render();return}
      const rpc=async(name,args)=>{try{const r=await db.rpc(name,args);return !r.error&&r.data===true}catch(_){return false}};
      const area=k=>rpc("staff_has_area_access",{p_area_key:k});
      const operation=(k,o)=>rpc("staff_has_operation_access",{p_area_key:k,p_operation_key:o});
      const [w,k,c,m,delivery,community,manager,admin,bar]=await Promise.all([Promise.all([area("waiter"),operation("waiter","view_tables")]).then(v=>v.every(Boolean)),Promise.all([area("kitchen"),operation("kitchen","view_orders")]).then(v=>v.every(Boolean)),operation("cash","view_orders"),area("management"),area("delivery"),area("community"),rpc("is_homelywood_manager"),rpc("is_homelywood_admin"),(async()=>{if(!await area("bar")||!await operation("bar","view_orders"))return false;try{const r=await db.rpc("hw53_department_queue",{p_department:"bar"});return !r.error&&Array.isArray(r.data)}catch{return false}})()]);
      if(id!==refreshId)return;
      if(w)allowed.add("waiter");if(k)allowed.add("kitchen");if(bar)allowed.add("bar");if(c)allowed.add("cash");if(manager){allowed.add("management");allowed.add("catalog")}if(admin)allowed.add("staffAccess");profileRole=admin?"ADMIN":manager?"MANAGER":({waiter:"STAFF · SALA",cashier:"STAFF · CASSA",kitchen:"STAFF · CUCINA",delivery:"STAFF · DELIVERY"}[profile.data.role]||"HOMELYWOOD DIGITAL");
      if(allowed.size||m||delivery||community||["manager","kitchen","waiter","cashier","delivery"].includes(profile.data.role)||profile.data.is_admin||profile.data.is_manager)allowed.add("workspace");
      render();
    }catch(_){if(id===refreshId)allowed.clear()}finally{if(id===refreshId){loading=false;render()}}
  }
  function update(){if(!back)return;const here=section();heading.textContent=label(here);back.disabled=here==="home";back.setAttribute("aria-label",en()?"Back":"Indietro");trigger.setAttribute("aria-label",en()?"Navigation menu":"Menu di navigazione");renderQuick();if(dialog?.open)render()}
  function open(){opener=document.activeElement;update();dialog.showModal();document.body.classList.add("hwn-menu-open");trigger.setAttribute("aria-expanded","true");refresh()}
  // V3 presentation only: mirror visible data and reuse existing control nodes.
  function contextUX(){
    const $=id=>document.getElementById(id);
    const textOf=(el)=>el?.textContent?.trim()||"";
    function mirror(host,items,updateFn){
      if(!host||items.some(x=>!x))return;
      const sync=()=>updateFn();
      const observer=new MutationObserver(sync);
      for(const item of items)observer.observe(item,{childList:true,subtree:true,characterData:true,attributes:true,attributeFilter:["hidden","class"]});
      sync();
    }
    function contextBlock(kicker){const box=node("div","hwc-context"),copy=node("div","hwc-copy"),small=node("span","hwc-kicker",kicker),title=node("strong","hwc-title"),sub=node("span","hwc-sub");copy.append(small,title,sub);box.append(copy);return {box,title,sub}}
    if(page==="public"){
      function footerActive(){const hash=location.hash||"#home";document.querySelectorAll("nav.bt a").forEach(a=>{let current=false;try{current=new URL(a.href,location.href).hash===hash}catch(_){}a.classList.toggle("on",current);if(current)a.setAttribute("aria-current","page");else a.removeAttribute("aria-current")})}
      footerActive();addEventListener("hashchange",()=>queueMicrotask(footerActive));
    }
    if(page==="waiter"){
      const host=document.querySelector("#salaLayout .scanbar"),table=$("title"),detail=$("tableStatus"),count=$("itemCount"),order=$("orderArea");
      if(host&&table&&detail&&count&&order){
        const c=contextBlock("SERVIZIO · SALA");
        const draft=node("button","hwc-draft");draft.type="button";draft.append(icon("catalog"),node("span","hwc-draft-label","Riepilogo"));draft.addEventListener("click",()=>{const summary=order.querySelector(".summary");if(!order.hidden&&summary){summary.scrollIntoView({block:"start"});const first=summary.querySelector("#send");if(first&&!first.disabled)first.focus({preventScroll:true})}});c.box.append(draft);host.before(c.box);
        mirror(c.box,[table,detail,count,order],()=>{c.title.textContent=textOf(table);c.sub.textContent=[!order.hidden?textOf(detail):"",!order.hidden?textOf(count):""].filter(x=>x&&x!=="—").join(" · ")||"Scansiona il QR o seleziona un tavolo";draft.hidden=order.hidden;});
      }
    }
    if(page==="cash"){
      const host=document.querySelector("#app .hw-tablebar"),select=$("table"),summary=$("summary"),bill=$("bill");
      if(host&&select&&summary&&bill){
        const c=contextBlock("CONTO · INCASSI");host.prepend(c.box);
        const sync=()=>{c.title.textContent=select.selectedOptions[0]?.textContent?.trim()||"Seleziona un tavolo";c.sub.textContent="Consulta il residuo nel conto sottostante";};
        mirror(c.box,[select,summary,bill],sync);select.addEventListener("change",sync);
      }
    }
    if(page==="kitchen"){
      const tools=document.querySelector(".kitchen-tools");if(tools){const b=button("btn hwc-fullscreen","","Schermo intero",async()=>{try{if(document.fullscreenElement)await document.exitFullscreen();else await document.documentElement.requestFullscreen()}catch(_){}});b.append(icon("workspace"),node("span","hwc-fullscreen-label","Schermo intero"));if(document.fullscreenEnabled&&document.documentElement.requestFullscreen){tools.append(b);document.addEventListener("fullscreenchange",()=>{const active=!!document.fullscreenElement;b.setAttribute("aria-pressed",String(active));b.querySelector("span").textContent=active?"Esci da schermo intero":"Schermo intero"})}}
    }
    if(page==="account"){
      const panel=$("accountPanel");if(panel){const box=node("div","hwc-account-links");const title=node("p","hwc-kicker","HOMELYWOOD");box.append(title,makeLink("menu","hwn-link"),makeLink("booking","hwn-link"),makeLink("beer","hwn-link"));const out=$("logoutBtn");if(out)out.before(box)}
    }
  }
  function init(){
    header=document.querySelector("header");if(!header||typeof HTMLDialogElement==="undefined"||typeof HTMLDialogElement.prototype.showModal!=="function")return;
    const legacy=node("div","hwn-legacy");while(header.firstChild)legacy.append(header.firstChild);header.append(legacy);
    // Keep original interactive nodes alive; never clone or change their IDs.
    if(page==="staffAccess"){const title=legacy.firstElementChild;if(title)header.after(title)}
    const bar=node("div","hwn-bar"),left=node("div","hwn-left"),center=node("div","hwn-middle"),right=node("div","hwn-right");
    back=button("hwn-icon hwn-back","","Indietro",()=>{const key=section();if(key!=="home")go(parents[key]||"home")});back.append(icon("back"));
    const brand=node("a","hwn-brand");brand.href=root+url.home;brand.setAttribute("aria-label","Homelywood — Home");const img=node("img");img.src=root+"assets/logo-header.png";img.alt="";const brandCopy=node("span","hwn-brand-copy");identity=node("small","hwn-tagline",staffPage?"HOMELYWOOD DIGITAL":"THE MOUNTAIN STAGE");brandCopy.append(node("strong","hwn-word","HOMELYWOOD"),identity);brand.append(img,brandCopy);brand.addEventListener("click",e=>{e.preventDefault();go("home")});left.append(back,brand);
    heading=node("div","hwn-context");quick=node("div","hwn-quick");center.append(heading,quick);
    if(page==="public"){const account=legacy.querySelector(".hdr-account");if(account){account.classList.add("hwn-original-account");right.append(account)}const lang=legacy.querySelector(".lang-dd");if(lang){right.append(lang);lang.addEventListener("click",()=>setTimeout(update,0))}const hours=legacy.querySelector("#hoy");if(hours){hours.classList.add("hwn-hours");}}
    trigger=button("hwn-icon hwn-menu","","Menu di navigazione",open);trigger.append(icon("menu"),node("span","hwn-menu-label","Menu"));trigger.setAttribute("aria-expanded","false");trigger.setAttribute("aria-controls","hwn-dialog");right.append(trigger);bar.append(left,center,right);header.append(bar);
    dialog=node("dialog","hwn-dialog");dialog.id="hwn-dialog";dialog.setAttribute("aria-label","Homelywood");
    const top=node("div","hwn-dtop"),topCopy=node("div","hwn-dbrand");topCopy.append(node("small","hwn-tagline",staffPage?"HOMELYWOOD DIGITAL":"THE MOUNTAIN STAGE"),node("strong","hwn-word","NAVIGATION."));const x=button("hwn-icon","","Chiudi / Close",close);x.append(icon("close"));top.append(topCopy,x);
    links=node("div","hwn-links");dialog.append(top,links);
    if(page==="public"){const hours=legacy.querySelector("#hoy");if(hours){const aux=node("div","hwn-aux");aux.append(hours);dialog.append(aux)}}
    if(page==="waiter"){const who=legacy.querySelector("#who");if(who){const aux=node("div","hwn-aux hwn-operator");aux.append(who);dialog.append(aux)}}
    document.body.append(dialog);dialog.addEventListener("close",()=>{++navigationIntent;document.body.classList.remove("hwn-menu-open");trigger.setAttribute("aria-expanded","false");opener?.focus()});dialog.addEventListener("click",e=>{if(e.target===dialog){const r=dialog.getBoundingClientRect();if(e.clientX<r.left||e.clientX>r.right||e.clientY<r.top||e.clientY>r.bottom)close()}});
    document.body.classList.add("hwn-v2",staffPage?"hwn-staff":"hwn-public","hwn-page-"+page);
    header.classList.add("hwn-ready");update();render();if(staffPage)refresh();contextUX();
    const measureHeader=()=>document.body.style.setProperty("--hwn-header-height",Math.ceil(header.getBoundingClientRect().height)+"px");
    measureHeader();if(typeof ResizeObserver!=="undefined")new ResizeObserver(measureHeader).observe(header);else addEventListener("resize",measureHeader);
    document.addEventListener("visibilitychange",()=>{if(document.visibilityState==="visible"&&(staffPage||dialog?.open))refresh()});
    addEventListener("pageshow",e=>{if(e.persisted&&(staffPage||dialog?.open))refresh()});
    addEventListener("hashchange",update);new MutationObserver(update).observe(document.documentElement,{attributes:true,attributeFilter:["lang"]});
    addEventListener("beforeunload",e=>{const s=state();if(!confirmedDeparture&&(s.block||s.uncertain||s.dirty)){e.preventDefault();e.returnValue=""}});
    // Existing direct links retain their handlers; guard only real page departures.
    document.addEventListener("click",e=>{
      const logoutControl=e.target.closest?.("#logout,#mgrLogout,#logoutBtn,#staffLogoutBtn");
      if(logoutControl&&!navLogout&&!mayLeave()){e.preventDefault();e.stopImmediatePropagation();return}
      const a=e.target.closest?.("a[href]");if(!a||a.closest(".hwn-dialog,.hwc-account-links")||a.closest(".hwn-bar")&&!a.classList.contains("hwn-original-account")||e.defaultPrevented)return;
      let dest;try{dest=new URL(a.href,location.href)}catch(_){return}
      const same=dest.origin===location.origin&&dest.pathname===location.pathname&&dest.search===location.search;
      if(!same||dest.hash!==location.hash){
        if(!mayLeave(same)){e.preventDefault();e.stopImmediatePropagation()}
        else if(!same&&!e.metaKey&&!e.ctrlKey&&!e.shiftKey&&a.target!=="_blank"){confirmedDeparture=true;setTimeout(()=>{confirmedDeparture=false},800)}
      }
    },true);
  }
  if(document.readyState==="loading")document.addEventListener("DOMContentLoaded",init,{once:true});else init();
})();