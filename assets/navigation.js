/* Homelywood Navigation v1 — presentation and existing permissions only. */
(() => {
  "use strict";
  const page=document.currentScript.dataset.page, root="./";
  let db=null,guard=()=>({}),refreshId=0,dialog,links,back,heading,trigger,opener,header,logged=false,allowed=new Set(),confirmedDeparture=false;
  const url={home:"index.html#home",menu:"index.html#menu",booking:"index.html#prenota",beer:"index.html#borsa",info:"index.html#info",account:"account.html",workspace:"workspace.html",waiter:"area-sala-live-preview.html",kitchen:"staff.html",cash:"cash-preview.html",management:"manager-preview.html",catalog:"manager-menu-preview.html",staffAccess:"staff-access.html"};
  const labels={home:["Home","Home"],menu:["Menù digitale","Digital menu"],booking:["Prenota","Book a table"],beer:["Borsa della Birra","Beer exchange"],info:["Informazioni","Information"],account:["Homelywood ID","Homelywood ID"],workspace:["Workspace","Workspace"],waiter:["Sala","Floor"],kitchen:["Cucina","Kitchen"],cash:["Cassa","Cashier"],management:["Management","Management"],catalog:["Menu Manager","Menu Manager"],staffAccess:["Gestione Staff","Staff accounts"]};
  const parents={account:"home",workspace:"home",waiter:"workspace",kitchen:"workspace",cash:"workspace",management:"workspace",catalog:"management",staffAccess:"management"};
  const staffPage=!["public","account"].includes(page);
  const en=()=>{if(staffPage)return false;try{return localStorage.getItem("hw_lang")==="en"}catch(_){return document.documentElement.lang==="en"}};
  const label=k=>labels[k]?.[en()?1:0]||k;
  const section=()=>page==="public"?({menu:"menu",prenota:"booking",borsa:"beer",info:"info"}[location.hash.slice(1)]||"home"):page;
  const state=()=>{try{return guard()||{}}catch(_){return {block:true}}};
  window.hwNavBind=(client,check)=>{db=client;if(typeof check==="function")guard=check;};
  const notice=(it,eng)=>window.alert(en()?eng:it);
  function mayLeave(same=false){const s=state();if(s.block){notice("Operazione in corso o da verificare. Completa la procedura prima di cambiare pagina.","An operation is in progress or needs verification. Complete it before leaving.");return false}if(!same&&s.dirty&&!confirm(en()?"Unsaved changes may be lost. Leave this page?":"Le modifiche o bozze non salvate potrebbero andare perse. Vuoi uscire?"))return false;return true}
  function go(key){if(!url[key])return;const same=page==="public"&&url[key].startsWith("index.html#");if(!mayLeave(same))return;close();if(!same)confirmedDeparture=true;location.href=root+url[key];setTimeout(()=>{confirmedDeparture=false},800);}
  function node(tag,cls,text){const e=document.createElement(tag);if(cls)e.className=cls;if(text)e.textContent=text;return e}
  function button(cls,text,labelText,fn){const b=node("button",cls,text);b.type="button";b.setAttribute("aria-label",labelText);b.addEventListener("click",fn);return b}
  function close(){if(dialog?.open)dialog.close()}
  function addLink(k){const a=node("a","hwn-link",label(k));a.href=root+url[k];if(section()===k)a.setAttribute("aria-current","page");a.addEventListener("click",e=>{e.preventDefault();go(k)});links.append(a)}
  function group(it,eng){links.append(node("p","hwn-group",en()?eng:it))}
  function render(){if(!links)return;links.replaceChildren();if(!staffPage){group("ESPLORA HOMELYWOOD","EXPLORE HOMELYWOOD");["home","menu","booking","beer","info","account"].forEach(addLink)}
    if(allowed.has("workspace")){group("AREE OPERATIVE","WORKSPACES");["workspace","waiter","kitchen","cash","management","catalog","staffAccess"].filter(k=>allowed.has(k)).forEach(addLink)}
    if(staffPage){group("HOMELYWOOD","HOMELYWOOD");addLink("home");if(!allowed.has("workspace"))addLink("account")}
    if(logged){const b=button("hwn-link hwn-exit",en()?"Sign out":"Esci",en()?"Sign out":"Esci",logout);links.append(b)}
  }
  async function logout(){if(!mayLeave())return;const existing=["logout","mgrLogout","logoutBtn","staffLogoutBtn"].map(id=>document.getElementById(id)).find(e=>e&&!e.hidden&&!e.classList.contains("hidden")&&!e.disabled&&(!e.closest(".hidden,[hidden]")||e.closest(".hwn-legacy")));
    close();if(existing){existing.click();return}if(!db)return;try{const {error}=await db.auth.signOut();if(error)throw error;location.href=root+url.account}catch(_){notice("Uscita non riuscita.","Could not sign out.")}}
  async function refresh(){const id=++refreshId;allowed=new Set();logged=false;render();if(!db)return;
    try{const {data:sessionData,error:sessionError}=await db.auth.getSession();if(sessionError||!sessionData.session)return;
      const {data,error}=await db.auth.getUser();if(error||!data?.user)return;
      const profile=await db.from("profiles").select("role,active,is_admin,is_manager").eq("id",data.user.id).maybeSingle();
      if(id!==refreshId)return;logged=true;
      if(profile.error||profile.data?.active!==true){render();return}
      const rpc=async(name,args)=>{try{const r=await db.rpc(name,args);return !r.error&&r.data===true}catch(_){return false}};
      const area=k=>rpc("staff_has_area_access",{p_area_key:k});
      const operation=(k,o)=>rpc("staff_has_operation_access",{p_area_key:k,p_operation_key:o});
      const [w,k,c,m,manager,admin]=await Promise.all([Promise.all([area("waiter"),operation("waiter","view_tables")]).then(v=>v.every(Boolean)),Promise.all([area("kitchen"),operation("kitchen","view_orders")]).then(v=>v.every(Boolean)),operation("cash","view_orders"),area("management"),rpc("is_homelywood_manager"),rpc("is_homelywood_admin")]);
      if(id!==refreshId)return;
      if(w)allowed.add("waiter");if(k)allowed.add("kitchen");if(c)allowed.add("cash");if(manager||admin){allowed.add("management");allowed.add("catalog")}if(admin)allowed.add("staffAccess");
      if(allowed.size||["manager","kitchen","waiter","cashier","delivery"].includes(profile.data.role)||profile.data.is_admin||profile.data.is_manager)allowed.add("workspace");
      render();
    }catch(_){if(id===refreshId){allowed.clear();render()}}
  }
  function update(){if(!back)return;const here=section();heading.textContent=label(here);back.disabled=here==="home";back.setAttribute("aria-label",en()?"Back":"Indietro");trigger.setAttribute("aria-label",en()?"Navigation menu":"Menu di navigazione");if(dialog?.open)render()}
  function open(){opener=document.activeElement;update();dialog.showModal();trigger.setAttribute("aria-expanded","true");refresh()}
  function init(){
    header=document.querySelector("header");if(!header||typeof HTMLDialogElement==="undefined"||typeof HTMLDialogElement.prototype.showModal!=="function")return;
    const legacy=node("div","hwn-legacy");while(header.firstChild)legacy.append(header.firstChild);header.append(legacy);
    // Keep original interactive nodes alive; never clone or change their IDs.
    if(page==="staffAccess"){const title=legacy.firstElementChild;if(title)header.after(title)}
    const bar=node("div","hwn-bar");
    back=button("hwn-icon","‹","Indietro",()=>{const key=section();if(key!=="home")go(parents[key]||"home")});
    const brand=node("a","hwn-brand");brand.href=root+url.home;brand.setAttribute("aria-label","Homelywood — Home");const img=node("img");img.src=root+"assets/logo-header.png";img.alt="";brand.append(img,node("span","hwn-word","HOMELYWOOD"));brand.addEventListener("click",e=>{e.preventDefault();go("home")});
    trigger=button("hwn-icon hwn-menu","☰","Menu di navigazione",open);trigger.setAttribute("aria-expanded","false");trigger.setAttribute("aria-controls","hwn-dialog");
    bar.append(back,brand,trigger);heading=node("div","hwn-context");header.append(bar,heading);
    dialog=node("dialog","hwn-dialog");dialog.id="hwn-dialog";dialog.setAttribute("aria-label","Homelywood");
    const top=node("div","hwn-dtop");top.append(node("strong","hwn-word","HOMELYWOOD"),button("hwn-icon","×","Chiudi / Close",close));
    links=node("div","hwn-links");dialog.append(top,links);
    if(page==="public"){const aux=node("div","hwn-aux");for(const sel of ["#hoy",".lang-dd"]){const el=legacy.querySelector(sel);if(el)aux.append(el)}aux.addEventListener("click",()=>setTimeout(update,0));dialog.append(aux)}
    header.append(dialog);dialog.addEventListener("close",()=>{trigger.setAttribute("aria-expanded","false");opener?.focus()});dialog.addEventListener("click",e=>{if(e.target===dialog){const r=dialog.getBoundingClientRect();if(e.clientX<r.left||e.clientX>r.right||e.clientY<r.top||e.clientY>r.bottom)close()}});
    header.classList.add("hwn-ready");update();render();
    addEventListener("hashchange",update);new MutationObserver(update).observe(document.documentElement,{attributes:true,attributeFilter:["lang"]});
    addEventListener("beforeunload",e=>{const s=state();if(!confirmedDeparture&&(s.block||s.dirty)){e.preventDefault();e.returnValue=""}});
    // Existing direct links retain their handlers; guard only real page departures.
    document.addEventListener("click",e=>{const a=e.target.closest?.("a[href]");if(!a||a.closest(".hwn-bar,.hwn-dialog")||e.defaultPrevented)return;let dest;try{dest=new URL(a.href,location.href)}catch(_){return}if(dest.origin!==location.origin||dest.pathname!==location.pathname){if(!mayLeave()){e.preventDefault();e.stopImmediatePropagation()}else{confirmedDeparture=true;setTimeout(()=>{confirmedDeparture=false},800)}}},true);
  }
  if(document.readyState==="loading")document.addEventListener("DOMContentLoaded",init,{once:true});else init();
})();