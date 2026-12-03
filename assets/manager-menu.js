import { createClient } from "https://cdn.jsdelivr.net/npm/@supabase/supabase-js@2/+esm";

const SUPABASE_URL = "https://szteaeceblbxplnpnrpt.supabase.co";
const SUPABASE_PUBLISHABLE_KEY = "sb_publishable_09weQ9HSLsnBu5OmmOMiRA_UTil1tk6";
const sb = createClient(SUPABASE_URL, SUPABASE_PUBLISHABLE_KEY);
let hwNavCatalogWrites=0;
window.hwNavBind?.(sb,()=>({block:saving||hwNavCatalogWrites>0,dirty:hasEdits()}));

const $ = id => document.getElementById(id);
const money = n => new Intl.NumberFormat("it-IT",{style:"currency",currency:"EUR"}).format(Number(n)||0);
const esc = v => String(v??"").replace(/[&<>"']/g,c=>({"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#39;"}[c]));
let isAdmin=false,products=[],categories=[],settings={},groups=[],addons=[],catLinks=[],productLinks=[],drafts=new Map(),categoryDrafts=new Map(),addonDrafts=new Map(),sortDirection=1,editingProductId=null,assignmentGroupId=null,liveChannel=null,toastTimer=null;

const addonFields=["name","price","active","afterparty_eligible"];
let saving=false,refreshPending=false,refreshRunning=false,saveVersion=0;
let savedSettings={},afterpartyBaseline={},afterpartyPatch={};
const reviewedConflicts=new Map();
const addonDeleteFields=["group_id","name","description","price","active","afterparty_eligible","sort_order","updated_at"];

function message(text,error=false){$("mmMessage").textContent=text;$("mmMessage").classList.toggle("error",error);$("mmMessage").hidden=false}
function hideMessage(){$("mmMessage").hidden=true}
function toast(text){const el=$("mmToast");el.textContent=text;el.classList.add("show");clearTimeout(toastTimer);toastTimer=setTimeout(()=>el.classList.remove("show"),2800)}
function currentProduct(p){return drafts.get(p.id)||{id:p.id,display_name:p.display_name,display_description:p.display_description,display_price:p.display_price,available:p.available,dine_in_override:p.dine_in_override,takeaway_override:p.takeaway_override,delivery_override:p.delivery_override,afterparty_eligible:p.afterparty_eligible};}
function currentCategory(c){return categoryDrafts.get(c.id)||{id:c.id,active:c.active,dine_in_allowed:c.dine_in_allowed,takeaway_allowed:c.takeaway_allowed,delivery_allowed:c.delivery_allowed};}
function currentAddon(a){return addonDrafts.get(a.id)||{id:a.id,group_id:a.group_id,name:a.name,description:a.description,price:a.price,active:a.active,afterparty_eligible:a.afterparty_eligible,sort_order:a.sort_order};}
function productName(p){const d=currentProduct(p);return d.display_name||p.name;}
function productPrice(p){const d=currentProduct(p);return d.display_price===null||d.display_price===undefined?p.price:d.display_price;}
function categoryName(id){return categories.find(c=>c.id===id)?.name||"Senza categoria";}
function modeOptions(value){return '<option value="inherit" '+(value===null||value===undefined?'selected':'')+'>Eredita</option><option value="true" '+(value===true?'selected':'')+'>Sì</option><option value="false" '+(value===false?'selected':'')+'>No</option>';}
function changedCount(){return drafts.size+categoryDrafts.size+addonDrafts.size;}
function updateKpis(){
 $("kpiProducts").textContent=products.length;$("kpiCategories").textContent=categories.length;$("kpiDirty").textContent=changedCount();
 $("saveProducts").disabled=drafts.size===0;$("saveProductCount").textContent=drafts.size;
 $("saveCategories").disabled=categoryDrafts.size===0;$("saveCategoryCount").textContent=categoryDrafts.size;
 $("saveAddons").disabled=saving||addonDrafts.size===0;$("saveAddonCount").textContent=addonDrafts.size;
 const active=isAfterpartyActive();$("kpiAfterparty").textContent=active?"ON":"OFF";$("kpiAfterpartyMeta").textContent=(settings.afterparty_start_time||"02:00").slice(0,5)+" — "+(settings.afterparty_end_time||"11:00").slice(0,5);
 $("kpiAfterparty").parentElement.classList.toggle("is-on",active);
 if(refreshPending&&!hasEdits()&&!saving&&!refreshRunning)queueMicrotask(flushRefresh);
}
function showPanel(name){
 document.querySelectorAll(".mm-tab").forEach(b=>{const on=b.dataset.tab===name;b.classList.toggle("active",on);b.setAttribute("aria-selected",String(on));});
 document.querySelectorAll(".mm-panel").forEach(p=>{const on=p.id==="panel-"+name;p.classList.toggle("active",on);p.hidden=!on;});
}
function isAfterpartyActive(){
 if(!settings.afterparty_enabled)return false;
 if(settings.afterparty_manual_override==="force_on")return true;
 if(settings.afterparty_manual_override==="force_off")return false;
 try{
  const parts=new Intl.DateTimeFormat("en-GB",{timeZone:settings.timezone||"Europe/Rome",hour:"2-digit",minute:"2-digit",hourCycle:"h23"}).formatToParts(new Date());
  const now=Number(parts.find(x=>x.type==="hour")?.value||0)*60+Number(parts.find(x=>x.type==="minute")?.value||0);
  const start=(settings.afterparty_start_time||"02:00").split(":").map(Number),end=(settings.afterparty_end_time||"11:00").split(":").map(Number);
  const s=start[0]*60+start[1],e=end[0]*60+end[1];
  return s<=e?now>=s&&now<e:now>=s||now<e;
 }catch{return false;}
}
function roundedPrice(base){
 const raw=Number(base)*(1+(Number(settings.afterparty_percent)||0)/100);
 let step=0;
 if(settings.rounding_mode==="none")return Math.round(raw*100)/100;
 if(settings.rounding_mode==="fixed")step=Number(settings.rounding_step_fixed)||.5;
 else step=Number(base)<Number(settings.rounding_threshold??10)?Number(settings.rounding_step_below)||.5:Number(settings.rounding_step_at_or_above)||1;
 return Math.ceil((raw-1e-9)/step)*step;
}
function renderProductRows(){
 const q=$("productSearch").value.trim().toLowerCase(),cat=$("categoryFilter").value,pub=$("publishedFilter").value;
 let rows=products.filter(p=>{
  const d=currentProduct(p),text=[p.name,d.display_name,p.description,d.display_description,p.bacco_code,p.bacco_group_code].join(" ").toLowerCase();
  return (!q||text.includes(q))&&(cat==="all"||p.category_id===cat)&&(pub==="all"||(pub==="yes"?d.available:!d.available));
 });
 rows.sort((a,b)=>{const x=Number(a.bacco_code)||Number.MAX_SAFE_INTEGER,y=Number(b.bacco_code)||Number.MAX_SAFE_INTEGER;return (x-y)*sortDirection;});
 $("productResultCount").textContent=rows.length+" articoli";
 const rowHtml=p=>{
  const d=currentProduct(p),catInfo=categories.find(c=>c.id===p.category_id),catBlocked=catInfo&&!catInfo.active;
  return '<tr data-product-row="'+p.id+'" class="'+(drafts.has(p.id)?'mm-unsaved':'')+'">'+
   '<td><span class="mm-code"><button type="button" data-copy-code="'+esc(p.bacco_code??"")+'" title="Copia codice Bacco">'+esc(p.bacco_code??"—")+'</button></span></td>'+
   '<td><input class="mm-product-name" type="text" data-product-field="display_name" data-id="'+p.id+'" value="'+esc(d.display_name??p.name)+'" aria-label="Nome visibile"></td>'+
   '<td><span class="mm-cat-name">'+esc(catInfo?.name||"Senza categoria")+'<small class="mm-sub">Gruppo '+esc(p.bacco_group_code??"—")+'</small></span></td>'+
   '<td><input type="number" min="0" step="0.01" data-product-field="display_price" data-id="'+p.id+'" value="'+esc(productPrice(p))+'" aria-label="Prezzo base"></td>'+
   '<td><select data-product-field="dine_in_override" data-id="'+p.id+'" aria-label="Disponibilità locale">'+modeOptions(d.dine_in_override)+'</select></td>'+
   '<td><select data-product-field="takeaway_override" data-id="'+p.id+'" aria-label="Disponibilità asporto">'+modeOptions(d.takeaway_override)+'</select></td>'+
   '<td><select data-product-field="delivery_override" data-id="'+p.id+'" aria-label="Disponibilità delivery">'+modeOptions(d.delivery_override)+'</select></td>'+
   '<td><input class="mm-check" type="checkbox" data-product-field="available" data-id="'+p.id+'" '+(d.available?'checked':'')+' aria-label="Pubblicato"></td>'+
   '<td><input class="mm-check" type="checkbox" data-product-field="afterparty_eligible" data-id="'+p.id+'" '+(d.afterparty_eligible?'checked':'')+' aria-label="Idoneo AFTERPARTY"></td>'+
   '<td><button class="mm-desc-btn" type="button" data-edit-description="'+p.id+'">TESTO ↗</button></td></tr>';
 };
 $("productsTableBody").innerHTML=rows.length?rows.map(rowHtml).join(""):'<tr><td colspan="10" class="mm-empty">Nessun prodotto corrisponde ai filtri.</td></tr>';
 $("productsCards").innerHTML=rows.length?rows.map(p=>{
  const d=currentProduct(p);
  return '<article class="mm-product-card '+(drafts.has(p.id)?'mm-unsaved':'')+'" data-product-row="'+p.id+'">'+
   '<div class="mm-product-card-head"><div><div class="mm-card-code">BACCO #'+esc(p.bacco_code??"—")+'</div><h3>'+esc(productName(p))+'</h3><div class="mm-card-cat">'+esc(categoryName(p.category_id))+' · gruppo '+esc(p.bacco_group_code??"—")+'</div></div>'+
   '<input class="mm-card-price" type="number" min="0" step="0.01" data-product-field="display_price" data-id="'+p.id+'" value="'+esc(productPrice(p))+'" aria-label="Prezzo base"></div>'+
   '<label class="mm-mobile-name">Nome visibile<input type="text" data-product-field="display_name" data-id="'+p.id+'" value="'+esc(d.display_name??p.name)+'"></label>'+
   '<div class="mm-card-grid"><label>LOCALE<select data-product-field="dine_in_override" data-id="'+p.id+'">'+modeOptions(d.dine_in_override)+'</select></label><label>ASPORTO<select data-product-field="takeaway_override" data-id="'+p.id+'">'+modeOptions(d.takeaway_override)+'</select></label><label>DELIVERY<select data-product-field="delivery_override" data-id="'+p.id+'">'+modeOptions(d.delivery_override)+'</select></label><label>TESTO<button class="mm-desc-btn" type="button" data-edit-description="'+p.id+'">MODIFICA NOME / DESCRIZIONE</button></label></div>'+
   '<div class="mm-card-flags"><label><input type="checkbox" class="mm-check" data-product-field="available" data-id="'+p.id+'" '+(d.available?'checked':'')+'> Pubblicato</label><label><input type="checkbox" class="mm-check" data-product-field="afterparty_eligible" data-id="'+p.id+'" '+(d.afterparty_eligible?'checked':'')+'> AFTERPARTY</label></div></article>';
 }).join(""):'<div class="mm-empty">Nessun prodotto corrisponde ai filtri.</div>';
 updateKpis();
}
function renderCategories(){
 $("categoriesList").innerHTML=categories.map(c=>{
  const d=currentCategory(c);
  return '<article class="mm-category-card '+(categoryDrafts.has(c.id)?'mm-unsaved':'')+'" data-category-row="'+c.id+'"><div><h3>'+esc(c.name)+'</h3><small>Codice Bacco: '+esc(c.bacco_code??"—")+' · '+products.filter(p=>p.category_id===c.id).length+' prodotti</small></div>'+
  '<label class="mm-category-flag"><input type="checkbox" data-category-field="dine_in_allowed" data-id="'+c.id+'" '+(d.dine_in_allowed?'checked':'')+'> LOCALE</label>'+
  '<label class="mm-category-flag"><input type="checkbox" data-category-field="takeaway_allowed" data-id="'+c.id+'" '+(d.takeaway_allowed?'checked':'')+'> ASPORTO</label>'+
  '<label class="mm-category-flag"><input type="checkbox" data-category-field="delivery_allowed" data-id="'+c.id+'" '+(d.delivery_allowed?'checked':'')+'> DELIVERY</label>'+
  '<label class="mm-category-flag mm-pub"><input type="checkbox" data-category-field="active" data-id="'+c.id+'" '+(d.active?'checked':'')+'> PUBBLICATA</label></article>';
 }).join("");
 updateKpis();
}
function renderAddons(){
 const selectedGroup=$("newAddonGroup").value;
 $("newAddonGroup").innerHTML='<option value="">Seleziona gruppo</option>'+groups.map(g=>'<option value="'+g.id+'">'+esc(g.name)+'</option>').join("");
 if(groups.some(g=>g.id===selectedGroup))$("newAddonGroup").value=selectedGroup;
 $("addonsList").innerHTML=groups.length?groups.map(g=>{
  const list=addons.filter(a=>a.group_id===g.id);
  return '<section class="mm-addon-group"><div class="mm-addon-group-head"><div><h3>'+esc(g.name)+'</h3><small>'+list.length+' aggiunte · '+(g.active?'Gruppo attivo':'Gruppo disattivato')+'</small></div><div class="mm-addon-group-actions"><button class="mm-secondary-btn" data-assign-group="'+g.id+'">ASSEGNA ↗</button><button class="mm-ghost-btn" data-toggle-group="'+g.id+'">'+(g.active?'DISATTIVA':'ATTIVA')+'</button></div></div>'+
  '<div class="mm-addon-headrow"><span>NOME AGGIUNTA</span><span>PREZZO €</span><span>ATTIVA</span><span>AFTERPARTY</span><span>—</span></div>'+
  (list.length?list.map(a=>{const d=currentAddon(a);return '<div class="mm-addon-row '+(addonDrafts.has(a.id)?'mm-unsaved':'')+'" data-addon-row="'+a.id+'"><input type="text" data-addon-field="name" data-id="'+a.id+'" value="'+esc(d.name)+'" aria-label="Nome aggiunta"><input type="number" min="0" step="0.01" data-addon-field="price" data-id="'+a.id+'" value="'+esc(d.price)+'" aria-label="Prezzo"><label><input type="checkbox" data-addon-field="active" data-id="'+a.id+'" '+(d.active?'checked':'')+'> Attiva</label><label><input type="checkbox" data-addon-field="afterparty_eligible" data-id="'+a.id+'" '+(d.afterparty_eligible?'checked':'')+'> +'+(Number(settings.afterparty_percent)||30)+'%</label><button class="mm-desc-btn mm-addon-delete" data-delete-addon="'+a.id+'">ELIMINA</button></div>';}).join(""):'<div class="mm-empty">Nessuna aggiunta in questo gruppo.</div>')+
  '</section>';
 }).join(""):'<div class="mm-empty">Crea il primo gruppo di aggiunte per iniziare.</div>';
 updateKpis();
}
function renderAfterparty(syncInputs=true){
 if(syncInputs){
  $("afterpartyEnabled").checked=!!settings.afterparty_enabled;
  $("afterpartyStart").value=(settings.afterparty_start_time||"02:00").slice(0,5);
  $("afterpartyEnd").value=(settings.afterparty_end_time||"11:00").slice(0,5);
  $("afterpartyPercent").value=Number(settings.afterparty_percent??30);
  $("afterpartyOverride").value=settings.afterparty_manual_override||"";
  $("roundingMode").value=settings.rounding_mode||"tiered";
  $("roundingThreshold").value=Number(settings.rounding_threshold??10);
  $("roundingBelow").value=String(settings.rounding_step_below??.5);
  $("roundingAbove").value=String(settings.rounding_step_at_or_above??1);
  $("roundingFixed").value=String(settings.rounding_step_fixed??.5);
 }
 $("tieredRoundingFields").hidden=settings.rounding_mode!=="tiered";
 $("fixedRoundingFields").hidden=settings.rounding_mode!=="fixed";
 $("afterpartyState").textContent=isAfterpartyActive()?"AFTERPARTY ATTIVO":"AFTERPARTY DISATTIVATO";
 $("afterpartyState").classList.toggle("on",isAfterpartyActive());
 $("afterpartyPreview").textContent=money(roundedPrice(10));
 const examples=[5,6,8,9,10,12];
 $("roundingExamples").innerHTML='<div class="mm-example-row"><span>PREZZO BASE</span><span>DOPO %</span><span>SCATTO</span><strong>FINALE</strong></div>'+examples.map(base=>{
  const raw=base*(1+(Number(settings.afterparty_percent)||0)/100);
  const final=roundedPrice(base);
  let step=settings.rounding_mode==="none"?"—":settings.rounding_mode==="fixed"?Number(settings.rounding_step_fixed):base<Number(settings.rounding_threshold??10)?Number(settings.rounding_step_below):Number(settings.rounding_step_at_or_above);
  return '<div class="mm-example-row"><span>'+money(base)+'</span><span>'+money(raw)+'</span><span>'+ (step==="—"?"—":money(step))+'</span><strong>'+money(final)+'</strong></div>';
 }).join("");
 updateKpis();
}
async function loadData(canApply=()=>true){
 const [p,c,s,g,a,cg,pg]=await Promise.all([
  sb.from("products").select("id,category_id,name,description,price,display_name,display_description,display_price,available,takeaway_allowed,delivery_allowed,sort_order,bacco_code,bacco_group_code,dine_in_override,takeaway_override,delivery_override,afterparty_eligible").order("sort_order").order("bacco_code"),
  sb.from("categories").select("id,name,slug,sort_order,active,bacco_code,dine_in_allowed,takeaway_allowed,delivery_allowed").order("sort_order"),
  sb.from("manager_pricing_settings").select("*").eq("id",true).single(),
  sb.from("manager_addon_groups").select("*").order("sort_order").order("name"),
  sb.from("manager_addons").select("*").order("sort_order").order("name"),
  sb.from("manager_category_addon_groups").select("category_id,group_id"),
  sb.from("manager_product_addon_groups").select("product_id,group_id")
 ]);
 for(const x of [p,c,s,g,a,cg,pg])if(x.error)throw x.error;
 if(!canApply())return false;
 reviewedConflicts.clear();
 const selectedCategory=$("categoryFilter").value;
 products=p.data||[];categories=c.data||[];settings=savedSettings=s.data||{};groups=g.data||[];addons=a.data||[];catLinks=cg.data||[];productLinks=pg.data||[];
 $("categoryFilter").innerHTML='<option value="all">Tutte le categorie</option>'+categories.map(c=>'<option value="'+c.id+'">'+esc(c.name)+'</option>').join("");
 if(categories.some(c=>c.id===selectedCategory))$("categoryFilter").value=selectedCategory;
 $("catalogSync").textContent="Ultimo caricamento: "+new Date().toLocaleTimeString("it-IT",{hour:"2-digit",minute:"2-digit"});
 renderProductRows();renderCategories();renderAddons();renderAfterparty();
 afterpartyBaseline=afterpartyValues();
 return true;
}
function updateProductDraft(id,field,value){
 const p=products.find(x=>x.id===id);if(!p)return;
 const d={...currentProduct(p)};
 const previous=d[field];
 if(field.endsWith("_override"))d[field]=value==="inherit"?null:value==="true"?true:value==="false"?false:value;
 else if(field==="display_price")d[field]=value===""?null:Number(value);
 else d[field]=value;
 if(!sameValue(previous,d[field]))reviewedConflicts.delete("product");
 const base={display_name:p.display_name,display_description:p.display_description,display_price:p.display_price,available:p.available,dine_in_override:p.dine_in_override,takeaway_override:p.takeaway_override,delivery_override:p.delivery_override,afterparty_eligible:p.afterparty_eligible};
 const equal=Object.keys(base).every(k=>String(d[k]??"")===String(base[k]??""));
 if(equal)drafts.delete(id);else drafts.set(id,d);
 updateKpis();$("saveProducts").disabled=drafts.size===0;$("saveProductCount").textContent=drafts.size;
 document.querySelectorAll('[data-product-row="'+id+'"]').forEach(el=>el.classList.toggle("mm-unsaved",drafts.has(id)));
}
function updateCategoryDraft(id,field,value){
 const c=categories.find(x=>x.id===id);if(!c)return;
 if(!sameValue(currentCategory(c)[field],value))reviewedConflicts.delete("category");
 const d={...currentCategory(c),[field]:value};
 const equal=["active","dine_in_allowed","takeaway_allowed","delivery_allowed"].every(k=>d[k]===c[k]);
 if(equal)categoryDrafts.delete(id);else categoryDrafts.set(id,d);
 updateKpis();$("saveCategories").disabled=categoryDrafts.size===0;$("saveCategoryCount").textContent=categoryDrafts.size;
 document.querySelectorAll('[data-category-row="'+id+'"]').forEach(el=>el.classList.toggle("mm-unsaved",categoryDrafts.has(id)));
}
function updateAddonDraft(id,field,value){
 const a=addons.find(x=>x.id===id);if(!a)return;
 if(!sameValue(currentAddon(a)[field],value))reviewedConflicts.delete("addon");
 const d={...currentAddon(a),[field]:value};
 const equal=addonFields.every(k=>sameValue(d[k],a[k]));
 if(equal)addonDrafts.delete(id);else addonDrafts.set(id,d);
 updateKpis();document.querySelectorAll('[data-addon-row="'+id+'"]').forEach(el=>el.classList.toggle("mm-unsaved",addonDrafts.has(id)));
}
function sameValue(a,b){return String(a??"")===String(b??"");}

function changedFields(draft,base,fields){
 return Object.fromEntries(fields.filter(key=>!sameValue(draft[key],base[key])).map(key=>[key,draft[key]]));
}

async function checkedWrite(key,request,baseline,commit,readLatest,describe){
 const fingerprint=JSON.stringify([request,baseline]);
 const previous=reviewedConflicts.get(key);
 reviewedConflicts.delete(key);
 const expected=previous?.fingerprint===fingerprint?previous.expected:baseline;
 const {data,error}=await commit(expected);
 if(!error)return {data};
 if(error.code!=="PT409")throw error;

 message("Conflitto con un’altra sessione. Le modifiche locali sono state conservate.",true);
 const latest=await readLatest(expected);
 if(!latest)return null;
 const differences=describe(expected,latest,request);
 const summary=differences.length?differences.join("\n"):"I valori coincidono di nuovo. Verifica le modifiche prima di riprovare.";
 if(confirm(summary+"\n\nUsare questi valori come base? Le tue modifiche restano in bozza. Premi di nuovo Salva, o ripeti il comando, per applicarle.")){
  reviewedConflicts.set(key,{fingerprint,expected:latest});
  message("Base aggiornata per questo tentativo. Rivedi le modifiche locali e ripeti il comando per salvarle.");
 }
 return null;
}

function snapshot(row,fields){
 return Object.fromEntries(fields.map(field=>[field,row[field]??null]));
}

function checkedBatch(kind,table,payload,rows){
 const changes=payload.map(({id,...patch})=>{
  const fields=kind==="addon_delete"?addonDeleteFields:Object.keys(patch);
  if(kind==="product"&&patch.display_price===null)fields.push("price");
  return {id,patch,expected:snapshot(rows.find(row=>row.id===id),fields)};
 });
 return checkedWrite(kind,changes,changes.map(change=>change.expected),
  expected=>sb.rpc("manager_apply_checked_batch",{p_kind:kind,
   p_changes:changes.map(({id,patch},i)=>({id,patch,expected:expected[i]}))}),
  async expected=>{
   const fields=[...new Set(expected.flatMap(row=>Object.keys(row)))];
   const query=sb.from(table).select(["id",...fields].join(","));
   const {data,error}=await (kind==="afterparty"?query.eq("id",true):query.in("id",changes.map(change=>change.id)));
   if(error)throw error;
   if(changes.some(({id})=>!data.some(row=>row.id===id))){
    message("Un elemento non è più disponibile. La bozza resta visibile: annulla la modifica per aggiornare il catalogo.",true);
    return null;
   }
   return changes.map(({id},i)=>snapshot(data.find(row=>row.id===id),Object.keys(expected[i])));
  },
  (expected,latest)=>latest.flatMap((row,i)=>Object.keys(row)
   .filter(field=>!sameValue(row[field],expected[i][field]))
   .map(field=>{
    const item=rows.find(base=>base.id===changes[i].id);
    const label=item.display_name||item.name||item.bacco_code||"Configurazione AFTERPARTY";
    const pending=Object.hasOwn(changes[i].patch,field)?JSON.stringify(changes[i].patch[field]):"—";
    return label+" · "+field+": remoto "+JSON.stringify(row[field])+", bozza "+pending;
   })));
}

function applyChanges(rows,changes){
 for(const change of changes)Object.assign(rows.find(row=>row.id===change.id),change);
}

async function runSave(save){
 if(saving)return;
 saving=true;
 saveVersion++;
 hideMessage();
 const editingAreas=[document.querySelector(".mm-shell"),$("descriptionModal"),$("assignmentModal")];
 editingAreas.forEach(area=>area.inert=true);
 updateKpis();
 try{await save();}
 catch(error){console.error(error);message("Operazione non riuscita: "+error.message,true);}
 finally{
  saving=false;
  editingAreas.forEach(area=>area.inert=false);
  updateKpis();
 }
}

async function saveProducts(){
 if(!drafts.size)return;
 const payload=[...drafts.values()].map(d=>{
  const o={id:d.id},p=products.find(x=>x.id===d.id);
  for(const k of ["display_name","display_description","display_price","available","dine_in_override","takeaway_override","delivery_override","afterparty_eligible"]){
   if(String(d[k]??"")!==String((p||{})[k]??""))o[k]=d[k]===undefined?null:d[k];
  }
  if("display_price" in o&&o.display_price!==null)o.display_price=Number(o.display_price);
  return o;
 }).filter(o=>Object.keys(o).length>1);
 if(!payload.length){drafts.clear();renderProductRows();return;}
 $("saveProducts").disabled=true;
 try{
  const result=await checkedBatch("product","products",payload,products);
  if(!result)return;
  const {data:batchId}=result;
  applyChanges(products,payload);drafts.clear();renderProductRows();queueRefresh();
  if(batchId)message("Modifiche salvate. Rilevata una variazione di prezzo: registrata nel riepilogo email Admin. Invio email da completare con il servizio di posta.",false);
  else toast("Modifiche prodotto salvate.");
 }catch(e){console.error(e);message("Salvataggio non riuscito: "+(e.message||"verifica la connessione e i permessi."),true);$("saveProducts").disabled=false;}
 finally{updateKpis();}
}
async function saveCategories(){
 if(!categoryDrafts.size)return;
 const payload=[...categoryDrafts.values()].map(d=>{
  const base=categories.find(c=>c.id===d.id);
  return {id:d.id,...changedFields(d,base,Object.keys(d).filter(key=>key!=="id"))};
 });
 try{
  if(!await checkedBatch("category","categories",payload,categories))return;
  applyChanges(categories,payload);categoryDrafts.clear();queueRefresh();
  toast("Regole categoria salvate.");
 }catch(e){console.error(e);message("Non è stato possibile salvare le categorie: "+(e.message||""),true);}
 finally{renderCategories();}
}
async function saveAddons(){
 if(!addonDrafts.size)return;
 const payload=[...addonDrafts.values()].map(d=>({
  id:d.id,...changedFields(d,addons.find(a=>a.id===d.id),addonFields)
 }));
 if(payload.some(change=>"price" in change&&(!Number.isFinite(change.price)||change.price<0))){
  message("Inserisci un prezzo valido per le aggiunte modificate.",true);
  return;
 }
 try{
  const result=await checkedBatch("addon","manager_addons",payload,addons);
  if(!result)return;
  const {data:batchId}=result;
  applyChanges(addons,payload);
  addonDrafts.clear();renderAddons();queueRefresh();
  if(batchId)message("Aggiunte salvate. La variazione prezzo è registrata nel riepilogo email Admin; invio email da completare con il servizio di posta.",false);
  else toast("Aggiunte salvate.");
 }catch(e){console.error(e);message("Salvataggio aggiunte non riuscito: "+(e.message||""),true);}
}
async function saveAfterparty(){
 try{
  if(!Object.keys(afterpartyPatch).length)return;
  if(!await checkedBatch("afterparty","manager_pricing_settings",[{id:true,...afterpartyPatch}],[savedSettings]))return;
  savedSettings=settings={...savedSettings,...afterpartyPatch};afterpartyPatch={};
  renderAfterparty();afterpartyBaseline=afterpartyValues();queueRefresh();toast("Configurazione AFTERPARTY aggiornata.");
 }catch(e){console.error(e);message("Configurazione AFTERPARTY non salvata: "+(e.message||""),true);}
}
function openDescription(id){
 const p=products.find(x=>x.id===id);if(!p)return;
 editingProductId=id;const d=currentProduct(p);
 $("modalProductName").value=d.display_name??p.name;
 $("modalProductDescription").value=d.display_description??p.description??"";
 $("descriptionModal").hidden=false;
}
function saveDescription(){
 if(!editingProductId)return;
 updateProductDraft(editingProductId,"display_name",$("modalProductName").value);
 updateProductDraft(editingProductId,"display_description",$("modalProductDescription").value);
 $("descriptionModal").hidden=true;renderProductRows();
}
async function createGroup(){
 hwNavCatalogWrites++;try{
 const name=$("newGroupName").value.trim();if(!name)return toast("Inserisci il nome del gruppo.");
 const {error}=await sb.from("manager_addon_groups").insert({name,sort_order:groups.length+1});if(error){message("Creazione gruppo non riuscita: "+error.message,true);return;}
 $("newGroupName").value="";queueRefresh();toast("Gruppo creato.");
 }finally{hwNavCatalogWrites--}
}
async function createAddon(){
 hwNavCatalogWrites++;try{
 const groupId=$("newAddonGroup").value,name=$("newAddonName").value.trim(),price=Number($("newAddonPrice").value);
 if(!groupId||!name||!Number.isFinite(price)||price<0)return toast("Completa gruppo, nome e prezzo.");
 const {error}=await sb.from("manager_addons").insert({group_id:groupId,name,price,afterparty_eligible:true,sort_order:addons.filter(a=>a.group_id===groupId).length+1});if(error){message("Creazione aggiunta non riuscita: "+error.message,true);return;}
 $("newAddonName").value="";$("newAddonPrice").value="";queueRefresh();toast("Aggiunta creata.");
 }finally{hwNavCatalogWrites--}
}
async function toggleGroup(id){
 hwNavCatalogWrites++;try{
 const g=groups.find(x=>x.id===id);if(!g)return;
 const active=!g.active;
 if(!await checkedBatch("addon_group","manager_addon_groups",[{id,active}],groups))return;
 g.active=active;renderAddons();queueRefresh();toast(active?"Gruppo riattivato.":"Gruppo disattivato.");
 }finally{hwNavCatalogWrites--}
}
async function deleteAddon(id){
 hwNavCatalogWrites++;try{
 const a=addons.find(x=>x.id===id);if(!a||!confirm('Eliminare l\'aggiunta "'+a.name+'"?'))return;
 if(!await checkedBatch("addon_delete","manager_addons",[{id}],addons))return;
 addonDrafts.delete(id);addons=addons.filter(addon=>addon.id!==id);renderAddons();
 queueRefresh();toast("Aggiunta eliminata.");
 }finally{hwNavCatalogWrites--}
}
function openAssignments(groupId){
 reviewedConflicts.delete("assignments");
 assignmentGroupId=groupId;
 const g=groups.find(x=>x.id===groupId);$("assignmentTitle").textContent="ASSEGNA: "+(g?.name||"GRUPPO");
 const catIds=new Set(catLinks.filter(x=>x.group_id===groupId).map(x=>x.category_id));
 const productIds=new Set(productLinks.filter(x=>x.group_id===groupId).map(x=>x.product_id));
 $("assignmentCategories").innerHTML=categories.map(c=>'<label class="mm-check-item"><input type="checkbox" data-assignment-category="'+c.id+'" '+(catIds.has(c.id)?'checked':'')+'><span>'+esc(c.name)+'</span><small>#'+esc(c.bacco_code??"—")+'</small></label>').join("");
 $("assignmentProducts").innerHTML=products.map(p=>'<label class="mm-check-item" data-assignment-product-row="'+p.id+'"><input type="checkbox" data-assignment-product="'+p.id+'" '+(productIds.has(p.id)?'checked':'')+'><span>'+esc(productName(p))+'</span><small>#'+esc(p.bacco_code??"—")+'</small></label>').join("");
 $("assignmentSearch").value="";$("assignmentModal").hidden=false;
}
async function saveAssignments(){
 hwNavCatalogWrites++;try{
 if(!assignmentGroupId)return;
 const catIds=[...document.querySelectorAll("[data-assignment-category]:checked")].map(x=>x.dataset.assignmentCategory);
 const productIds=[...document.querySelectorAll("[data-assignment-product]:checked")].map(x=>x.dataset.assignmentProduct);
 try{
  const groupLinks=(rows,key)=>rows.filter(row=>row.group_id===assignmentGroupId).map(row=>row[key]).sort();
  const baseline=[groupLinks(catLinks,"category_id"),groupLinks(productLinks,"product_id")];
  const result=await checkedWrite("assignments",[assignmentGroupId,catIds,productIds],baseline,
   ([expectedCategories,expectedProducts])=>sb.rpc("manager_set_checked_addon_assignments",{
    p_group_id:assignmentGroupId,p_expected_category_ids:expectedCategories,p_expected_product_ids:expectedProducts,
    p_category_ids:catIds,p_product_ids:productIds
   }),
   async()=>{
    const [remoteCategories,remoteProducts]=await Promise.all([
     sb.from("manager_category_addon_groups").select("category_id,group_id").eq("group_id",assignmentGroupId),
     sb.from("manager_product_addon_groups").select("product_id,group_id").eq("group_id",assignmentGroupId)
    ]);
    if(remoteCategories.error||remoteProducts.error)throw remoteCategories.error||remoteProducts.error;
    return [groupLinks(remoteCategories.data,"category_id"),groupLinks(remoteProducts.data,"product_id")];
   },
   (_expected,[remoteCategories,remoteProducts])=>{
    const labels=(ids,rows)=>ids.map(id=>rows.find(row=>row.id===id)?.name||id).join(", ")||"nessuno";
    return ["Categorie remote: "+labels(remoteCategories,categories)+" · bozza: "+labels(catIds,categories),
     "Prodotti remoti: "+labels(remoteProducts,products)+" · bozza: "+labels(productIds,products)];
   });
  if(!result)return;
  catLinks=[...catLinks.filter(row=>row.group_id!==assignmentGroupId),...catIds.map(category_id=>({category_id,group_id:assignmentGroupId}))];
  productLinks=[...productLinks.filter(row=>row.group_id!==assignmentGroupId),...productIds.map(product_id=>({product_id,group_id:assignmentGroupId}))];
  $("assignmentModal").hidden=true;queueRefresh();toast("Associazioni aggiornate.");
 }catch(e){console.error(e);message("Errore nel salvataggio delle associazioni: "+e.message,true);}
 }finally{hwNavCatalogWrites--}
}
function bindRealtime(){
 liveChannel=sb.channel("manager-menu-live")
  .on("postgres_changes",{event:"*",schema:"public",table:"products"},()=>refreshRemote("prodotti"))
  .on("postgres_changes",{event:"*",schema:"public",table:"categories"},()=>refreshRemote("categorie"))
  .subscribe(status=>$("connectionStatus").classList.toggle("online",status==="SUBSCRIBED"));
 sb.channel("manager-catalog-private",{config:{private:true}})
  .on("broadcast",{event:"catalog_changed"},()=>refreshRemote("catalogo Manager"))
  .subscribe();
}
function hasEdits(){
 return changedCount()>0||Object.keys(afterpartyPatch).length>0||
  !$("descriptionModal").hidden||!$("assignmentModal").hidden||
  ["newGroupName","newAddonName","newAddonPrice"].some(id=>$(id).value!=="");
}
function queueRefresh(){
 refreshPending=true;
 if(!saving&&!hasEdits())queueMicrotask(flushRefresh);
}
function refreshRemote(what){
 if(hasEdits()){
  $("mmRefreshStatus").textContent="Aggiornamenti "+what+" rilevati da un’altra sessione. Saranno caricati dopo la risoluzione delle modifiche locali.";
  $("mmRefreshStatus").hidden=false;
 }
 queueRefresh();
}
async function flushRefresh(){
 if(!refreshPending||refreshRunning||saving||hasEdits())return;
 refreshPending=false;
 refreshRunning=true;
 const version=saveVersion;
 try{
  if(!await loadData(()=>!saving&&!hasEdits()&&saveVersion===version))refreshPending=true;
  else if(!refreshPending)$("mmRefreshStatus").hidden=true;
 }catch(error){
  console.warn(error);
  refreshPending=true;
  message("Aggiornamento del catalogo non riuscito. Riprova sincronizzando la pagina.",true);
  return;
 }finally{refreshRunning=false;}
 if(refreshPending&&!saving&&!hasEdits())queueMicrotask(flushRefresh);
}
function afterpartyValues(){
 return {
  afterparty_enabled:$("afterpartyEnabled").checked,
  afterparty_percent:Number($("afterpartyPercent").value),
  afterparty_start_time:$("afterpartyStart").value,
  afterparty_end_time:$("afterpartyEnd").value,
  afterparty_manual_override:$("afterpartyOverride").value||null,
  rounding_mode:$("roundingMode").value,
  rounding_threshold:Number($("roundingThreshold").value),
  rounding_step_below:Number($("roundingBelow").value),
  rounding_step_at_or_above:Number($("roundingAbove").value),
  rounding_step_fixed:Number($("roundingFixed").value)
 };
}
function bindEvents(){
 document.querySelectorAll(".mm-tab").forEach(b=>b.addEventListener("click",()=>showPanel(b.dataset.tab)));
 $("productSearch").addEventListener("input",renderProductRows);$("categoryFilter").addEventListener("change",renderProductRows);$("publishedFilter").addEventListener("change",renderProductRows);
 $("sortBacco").addEventListener("click",()=>{sortDirection*=-1;$("sortArrow").textContent=sortDirection===1?"↑":"↓";renderProductRows();});
 for(const [id,save] of Object.entries({saveProducts,saveCategories,saveAddons,saveAfterparty,createGroup,createAddon,saveAssignments})){
  $(id).addEventListener("click",()=>runSave(save));
 }
 ["newGroupName","newAddonName","newAddonPrice"].forEach(id=>$(id).addEventListener("input",updateKpis));
 $("productsTableBody").addEventListener("input",productFieldEvent);$("productsTableBody").addEventListener("change",productFieldEvent);
 $("productsCards").addEventListener("input",productFieldEvent);$("productsCards").addEventListener("change",productFieldEvent);
 function productFieldEvent(e){const el=e.target.closest("[data-product-field]");if(!el)return;let value=el.type==="checkbox"?el.checked:el.value;updateProductDraft(el.dataset.id,el.dataset.productField,value);if(el.dataset.productField==="display_name"){document.querySelectorAll('[data-product-row="'+el.dataset.id+'"] .mm-product-card h3').forEach(x=>x.textContent=value||products.find(p=>p.id===el.dataset.id)?.name||"");}}
 $("productsTableBody").addEventListener("click",productClick);$("productsCards").addEventListener("click",productClick);
 function productClick(e){const copy=e.target.closest("[data-copy-code]");if(copy){navigator.clipboard?.writeText(copy.dataset.copyCode).then(()=>toast("Codice Bacco copiato."));return;}const edit=e.target.closest("[data-edit-description]");if(edit)openDescription(edit.dataset.editDescription);}
 $("categoriesList").addEventListener("change",e=>{const el=e.target.closest("[data-category-field]");if(el)updateCategoryDraft(el.dataset.id,el.dataset.categoryField,el.checked);});
 $("addonsList").addEventListener("input",e=>{const el=e.target.closest("[data-addon-field]");if(el)updateAddonDraft(el.dataset.id,el.dataset.addonField,el.type==="checkbox"?el.checked:el.type==="number"?el.valueAsNumber:el.value);});
 $("addonsList").addEventListener("change",e=>{const el=e.target.closest("[data-addon-field]");if(el)updateAddonDraft(el.dataset.id,el.dataset.addonField,el.type==="checkbox"?el.checked:el.type==="number"?el.valueAsNumber:el.value);});
 $("addonsList").addEventListener("click",e=>{const a=e.target.closest("[data-assign-group]");if(a)openAssignments(a.dataset.assignGroup);const t=e.target.closest("[data-toggle-group]");if(t)runSave(()=>toggleGroup(t.dataset.toggleGroup));const d=e.target.closest("[data-delete-addon]");if(d)runSave(()=>deleteAddon(d.dataset.deleteAddon));});
 $("assignmentModal").addEventListener("change",()=>reviewedConflicts.delete("assignments"));
 $("assignmentSearch").addEventListener("input",()=>{const q=$("assignmentSearch").value.trim().toLowerCase();document.querySelectorAll("[data-assignment-product-row]").forEach(row=>row.hidden=!row.textContent.toLowerCase().includes(q));});
 $("afterpartyEnabled").addEventListener("change",renderAfterpartyPreview);$("afterpartyPercent").addEventListener("input",renderAfterpartyPreview);$("roundingMode").addEventListener("change",renderAfterpartyPreview);
 ["afterpartyStart","afterpartyEnd","afterpartyOverride","roundingThreshold","roundingBelow","roundingAbove","roundingFixed"].forEach(id=>$(id).addEventListener("input",renderAfterpartyPreview));
 function renderAfterpartyPreview(){
  const form=afterpartyValues();
  const patch=changedFields(form,afterpartyBaseline,Object.keys(form));
  if(JSON.stringify(patch)!==JSON.stringify(afterpartyPatch))reviewedConflicts.delete("afterparty");
  afterpartyPatch=patch;
  settings={...savedSettings,...form};
  renderAfterparty(false);
 }
 document.querySelectorAll("[data-close-modal]").forEach(x=>x.addEventListener("click",()=>{ $("descriptionModal").hidden=true;$("assignmentModal").hidden=true;updateKpis(); }));
 $("saveDescription").addEventListener("click",saveDescription);
 $("assignmentModal").addEventListener("click",e=>{if(e.target.classList.contains("mm-modal-backdrop")){$("assignmentModal").hidden=true;updateKpis();}});
 $("descriptionModal").addEventListener("click",e=>{if(e.target.classList.contains("mm-modal-backdrop")){$("descriptionModal").hidden=true;updateKpis();}});
}
async function boot(){
 try{
  const {data:{session}}=await sb.auth.getSession();
  if(!session?.user){location.replace("./account.html");return;}
  const [m,a]=await Promise.all([sb.rpc("is_homelywood_manager"),sb.rpc("is_homelywood_admin")]);
  if(m.error||!m.data){location.replace("./manager-preview.html?denied=1");return;}
  isAdmin=!a.error&&!!a.data;
  $("roleLabel").textContent=isAdmin?"ADMIN":"MANAGER";
  await loadData();bindEvents();bindRealtime();
  setInterval(()=>{const active=isAfterpartyActive();$("kpiAfterparty").textContent=active?"ON":"OFF";$("kpiAfterpartyMeta").textContent=(settings.afterparty_start_time||"02:00").slice(0,5)+" — "+(settings.afterparty_end_time||"11:00").slice(0,5);$("kpiAfterparty").parentElement.classList.toggle("is-on",active);$("afterpartyState").textContent=active?"AFTERPARTY ATTIVO":"AFTERPARTY DISATTIVATO";$("afterpartyState").classList.toggle("on",active);},30000);
 }catch(e){console.error(e);$("connectionStatus").textContent="NON DISPONIBILE";message("Impossibile inizializzare Menu Manager. "+(e.message||"Verifica la sessione e riprova."),true);}
}
boot();
