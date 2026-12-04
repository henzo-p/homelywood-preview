import { createClient } from "https://cdn.jsdelivr.net/npm/@supabase/supabase-js@2/+esm";

const SUPABASE_URL = "https://osilbdyogneeeaeaudns.supabase.co";
const SUPABASE_PUBLISHABLE_KEY = "sb_publishable_i5gE_OXFEhtzLRRjgs5eIA_LCHaOoYg";
const sb = createClient(SUPABASE_URL, SUPABASE_PUBLISHABLE_KEY);

const $=id=>document.getElementById(id);
const VARIATION_EN_LABELS={3401:"Buffalo style",3402:"Mexican style",3405:"+ BBQ sauce",3406:"+ Homelywood sauce",3407:"+ Pesto sauce",3408:"+ Cheese sauce",3501:"Wheat bun",3502:"+ Extra jalapeños",3503:"+ Extra cheese",3504:"+ Extra bacon",3505:"+ Fried egg",3506:"+ BBQ sauce",3507:"+ Pesto sauce",3508:"+ Homelywood sauce",3509:"+ Pickles",3510:"Grilled chicken",3511:"Crispy chicken",3512:"+ Onion ring",3513:"+ Fried onions",3514:"+ Onion",3515:"+ Mushroom sauce",3516:"Very hot",3517:"+ Mozzarella",3518:"+ Scamorza",3519:"+ Pepper sauce",3520:"Sausage burger",3521:"Double burger",3524:"Vegetarian burger",3525:"+ Fried peppers",3527:"+ Aubergine",3528:"+ Courgette",3529:"+ Gorgonzola",3530:"+ Potato rösti",3531:"+ Spicy salami",3532:"+ Rocket",3533:"+ Parmesan",3534:"+ Swiss cheese",3535:"+ Ham",3536:"+ Grilled chicken",3537:"+ Fried chicken",3538:"No bun",3539:"No side dish",3540:"No garnish",3541:"- Ketchup",3542:"- Mustard",3543:"- Pickles",3544:"- Onion",3545:"- Cheese",3546:"- BBQ sauce",3547:"- Onion rings",3554:"- Chilli",3555:"+ Chilli",3557:"- Mozzarella",3559:"- Lettuce",3560:"- Tomatoes",3561:"- Cucumber",3562:"- Bacon",3563:"- Fried egg",3566:"- Scamorza",3572:"- Oregano",3573:"+ Chilli beef",3574:"Not very hot",3580:"- Rocket",3584:"With fries",3585:"With potato wedges",3586:"With salad",3587:"With onion rings",3588:"Takeaway",3589:"+ Brie",3590:"+ Buffalo mozzarella",3591:"- Brie",3592:"- Buffalo mozzarella",3594:"+ Extra cheese sauce",3595:"With rösti",3596:"- Cured ham",3597:"- Lardo",3599:"- Brie",3601:"+ Cooked ham",3602:"+ Mushrooms",3603:"+ Spicy salami",3604:"+ Anchovies",3605:"+ Capers",3606:"+ Tuna",3607:"- Anchovies",3608:"- Capers",3609:"- Cooked ham",3610:"- Mushrooms",3611:"- Spicy salami",3612:"- Chilli",3613:"- Tuna",3614:"+ Onion",3615:"- Onion",3616:"+ Pineapple",3617:"+ Sausage",3618:"- Pineapple",3619:"- Sausage",3620:"+ Peppers",3621:"- Peppers",3622:"+ Gorgonzola",3623:"- Gorgonzola",3624:"+ Scamorza",3625:"- Scamorza",3626:"+ Fontina",3627:"- Fontina",3628:"+ Cheddar",3629:"- Cheddar",3630:"+ Olives",3631:"- Olives",3632:"Double mozzarella",3633:"No tomato sauce",3634:"No cheese",3635:"Cut into wedges",3636:"Well done",3637:"Double dough",3638:"Takeaway",3639:"+ Frankfurter",3640:"- Frankfurter",3641:"+ Smoked ham",3642:"- Smoked ham",3643:"With garlic",3644:"With chilli",3645:"Very hot",3646:"+ Rocket",3647:"- Rocket",3648:"+ Fries",3649:"- Fries",3650:"+ Porcini mushrooms",3651:"- Porcini mushrooms",3652:"+ Parma ham",3653:"- Parma ham",3654:"+ Parmesan",3655:"- Parmesan",3656:"+ Tomatoes",3657:"Extra tomato sauce",3658:"+ Bacon",3659:"- Bacon",3660:"Mild",3661:"+ BBQ sauce",3662:"- BBQ sauce",3663:"+ Pesto sauce",3664:"- Pesto sauce",3665:"+ Homelywood sauce",3666:"- Homelywood sauce",3667:"+ Chicken",3668:"- Chicken",3669:"- Cream",3670:"- Prawns",3671:"+ Sweetcorn",3672:"- Sweetcorn",3673:"+ Potato rösti",3674:"- Potato rösti",3676:"- Beans",3677:"+ Bresaola",3678:"- Bresaola",3679:"+ Aubergine",3680:"- Aubergine",3681:"+ Courgette",3682:"- Courgette",3683:"+ Fried chicken",3684:"+ Jalapeños",3685:"- Jalapeños",3686:"- Garlic",3687:"Small portion",3688:"Less tomato sauce",3689:"Less mozzarella",3690:"Italian style",3691:"American style",3901:"Rare",3903:"Medium rare",3904:"Medium",3905:"Well done",3906:"2 plates",3907:"3 plates",3908:"4 plates",3909:"Chicken",3910:"Beef",9015:"- Courgette",9016:"- Caramelised onion",9017:"- Coppa",9018:"- Honey mustard",9021:"- Chicken fillet",9023:"- Cooked ham"};
const schemas={
 products:{keys:["bacco_code"],refs:["name","bacco_group_code","price"],fields:{display_name:"nullableText",display_description:"nullableText",display_price:"nullableMoney",available:"bool",dine_in_override:"nullableBool",takeaway_override:"nullableBool",delivery_override:"nullableBool",afterparty_eligible:"bool"}},
 categories:{keys:["bacco_code"],refs:["name"],fields:{active:"bool",dine_in_allowed:"bool",takeaway_allowed:"bool",delivery_allowed:"bool"}},
 variants:{keys:["code"],refs:["direct"],fields:{label:"text",en:"optionalText",price:"signedMoney",groups:"groups",active:"bool"}},
 rules:{keys:["product_code","variant_code"],refs:[],fields:{rule:"rule"}}
};
const copy=x=>structuredClone(x);
const own=(o,k)=>Object.prototype.hasOwnProperty.call(o,k);
const equal=(a,b)=>JSON.stringify(a)===JSON.stringify(b);
const codeOf=x=>{const s=String(x??"").trim();if(!/^[1-9]\d{0,9}$/.test(s)||Number(s)>2147483647)throw Error("codice numerico non valido");return Number(s)};
function cast(value,type){
 if(value==="__NULL__")value=null;
 if(value===null){if(type.startsWith("nullable"))return null;throw Error("valore obbligatorio")}
 if(type==="bool"||type==="nullableBool"){if(typeof value==="boolean")return value;const v=String(value).trim().toLowerCase();if(["true","1","si","sì"].includes(v))return true;if(["false","0","no"].includes(v))return false;if(type==="nullableBool"&&v==="eredita")return null;throw Error("flag non valido")}
 if(["nullableMoney","signedMoney"].includes(type)){const s=String(value).trim().replace(",",".");if(!/^-?\d+(?:\.\d{1,2})?$/.test(s)||Math.abs(Number(s))>99999.99||type==="nullableMoney"&&Number(s)<0)throw Error("prezzo non valido");return Math.round(Number(s)*100)/100}
 if(type==="groups"){const arr=Array.isArray(value)?value:String(value).trim()?String(value).split("|"):[];return [...new Set(arr.map(codeOf))].sort((a,b)=>a-b)}
 if(type==="rule"){if(!["default","include","exclude"].includes(value))throw Error("regola non valida (default/include/exclude)");return value}
 if(typeof value!=="string")throw Error("testo non valido");
 const limit=type==="nullableText"?5000:160;if(value.length>limit||type==="text"&&!value.trim())throw Error("testo mancante o troppo lungo");return value;
}
function csvParse(text){
 text=text.replace(/^\uFEFF/,"");let delim=";",first=text.split(/\r?\n/)[0];if(!first.includes(";")&&first.includes(","))delim=",";else if(!first.includes(";")&&first.includes("\t"))delim="\t";
 let rows=[],row=[],val="",quoted=false,closed=false;
 const endCell=()=>{row.push(val);val="";closed=false};
 const endRow=()=>{endCell();if(row.some(x=>x!==""))rows.push(row);row=[]};
 for(let i=0;i<text.length;i++){const ch=text[i];
 if(quoted){if(ch==='"'&&text[i+1]==='"'){val+='"';i++}else if(ch==='"'){quoted=false;closed=true}else val+=ch;continue}
 if(ch===delim){endCell();continue}
 if(ch==="\n"||ch==="\r"){if(ch==="\r"&&text[i+1]==="\n")i++;endRow();continue}
 if(closed)throw Error("CSV: caratteri dopo virgolette di chiusura");
 if(ch==='"'){if(val!=="")throw Error("CSV: virgolette non valide");quoted=true;continue}val+=ch;
 }
 if(quoted)throw Error("CSV: virgolette non chiuse");
 if(val!==""||row.length||closed)endRow();
 if(!rows.length)throw Error("CSV vuoto");
 const head=rows.shift().map(x=>x.trim());if(head.some(x=>!x)||new Set(head).size!==head.length)throw Error("Intestazioni mancanti o duplicate");
 return rows.map((r,i)=>{if(r.length!==head.length)throw Error("CSV: numero colonne errato alla riga "+(i+2));return Object.fromEntries(head.map((k,j)=>[k,r[j]]))});
}
function csvEncode(rows,columns){const cell=x=>{let s=x===null?"__NULL__":Array.isArray(x)?x.join("|"):String(x??"");if(/^[=+@\t\r]/.test(s)||/^-([^\d]|$)/.test(s))s="'"+s;return '"'+s.replace(/"/g,'""')+'"'};return "\uFEFF"+[columns.map(cell).join(";"),...rows.map(r=>columns.map(k=>cell(r[k])).join(";"))].join("\r\n")}
function parseFile(text,name,kind){
 if(name.toLowerCase().endsWith(".json")){
 const x=JSON.parse(text.replace(/^\uFEFF/,""));if(Array.isArray(x))return {[kind]:x};
 if(!x||typeof x!=="object")throw Error("JSON non valido");
 if(x.format==="homelywood-catalog-v1"&&x.tables)return x.tables;
 if(Object.keys(x).every(k=>own(schemas,k)))return x;
 throw Error("JSON non riconosciuto: usa il formato esportato oppure un array di righe");
 }
 return {[kind]:csvParse(text)};
}

function extract(state){
 const project=(row,fields)=>Object.fromEntries(fields.map(k=>[k,row[k]??null]));
 const fields=k=>[...schemas[k].keys,...schemas[k].refs,...Object.keys(schemas[k].fields)];
 return {products:state.c.products.map(p=>project(p,fields("products"))),categories:state.c.categories.map(p=>project(p,fields("categories"))),variants:state.v.variants.map(p=>project(p,fields("variants"))),rules:state.v.rules.map(p=>project(p,fields("rules")))};
}
function plan(tables,current){
 if(!tables||typeof tables!=="object"||Array.isArray(tables))throw Error("Tabelle non valide");
 const next=copy(current),diff=[],errors=[],seen=new Set();let unchanged=0,newCount=0,rows=0;
 const err=(kind,i,e)=>errors.push(kind+" · riga "+(i+1)+": "+e.message);
 for(const k of Object.keys(tables))if(!own(schemas,k))errors.push("Tabella sconosciuta: "+k);
 // Fixed order: variants before rules, so rules can refer to a new variant.
 for(const kind of ["products","categories","variants","rules"]){
 if(!own(tables,kind))continue;const list=tables[kind],s=schemas[kind];
 if(!Array.isArray(list)){errors.push(kind+": atteso elenco di righe");continue}rows+=list.length;if(rows>5000)throw Error("Massimo 5.000 righe per importazione");
 list.forEach((input,i)=>{try{
 if(!input||typeof input!=="object"||Array.isArray(input))throw Error("riga non valida");
 const allowed=[...s.keys,...s.refs,...Object.keys(s.fields)];for(const k of Object.keys(input))if(!allowed.includes(k))throw Error("campo sconosciuto "+k);
 const keys=s.keys.map(k=>codeOf(input[k])),key=kind+":"+keys.join(":");if(seen.has(key))throw Error("codice/associazione duplicata nel file");seen.add(key);
 const target=kind==="products"?next.c.products:kind==="categories"?next.c.categories:kind==="variants"?next.v.variants:next.v.rules;
 const existing=target.find(x=>s.keys.every((k,j)=>x[k]===keys[j]));
 if(!existing&&["products","categories"].includes(kind))throw Error("codice "+keys[0]+" non presente: creazione articolo/categoria non ancora abilitata");
 let row=existing?copy(existing):kind==="variants"?{code:keys[0],label:"",en:"",price:null,groups:[],direct:[],active:true}:{product_code:keys[0],variant_code:keys[1],rule:"default"};
 if(!existing&&kind==="variants"){
 const n=keys[0],p=next.c.products.find(p=>p.bacco_code===n),c=next.c.categories.find(p=>p.bacco_code===n);
 if(p)throw Error("Codice occupato: art. n."+n+" "+p.name);
 if(c)throw Error("Codice occupato: gruppo n."+n+" "+c.name);
 if(next.v.reserved.includes(n))throw Error("Codice occupato: art. n."+n+" (associazione Bacco)");
 }
 if(kind==="rules"&&(!next.c.products.some(p=>p.bacco_code===keys[0])||!next.v.variants.some(v=>v.code===keys[1])))throw Error("articolo o variante inesistente");
 for(const k of s.refs)if(own(input,k)){
 // Read-only reference fields: exported CSV values may be strings.
 let a=input[k],b=row[k];if(Array.isArray(b))a=Array.isArray(a)?a.map(codeOf):String(a).trim()?String(a).split("|").map(codeOf):[];else if(typeof b==="number")a=Number(a);else if(a==="__NULL__")a=null;
 if(!equal(a,b))throw Error("riferimento originale non modificabile: "+k);
 }
 const changes=[];
 for(const [k,type] of Object.entries(s.fields))if(own(input,k)){
 let val=input[k];
 // Text fields exported to CSV with spreadsheet-formula protection.
 if(typeof val==="string"&&val.startsWith("'")&&/^[=+@\t\r-]/.test(val.slice(1)))val=val.slice(1);
 val=cast(val,type);
 if(k==="groups"){const known=new Set([...next.c.categories.map(c=>c.bacco_code),...current.v.variants.flatMap(v=>v.groups)]);if(val.some(g=>!known.has(g)))throw Error("gruppo non riconosciuto")}
 if(!equal(row[k]??null,val)){changes.push({kind,key:keys.join(" / "),field:k,before:row[k]??null,after:val});row[k]=val}
 }
 if(!existing&&kind==="variants"&&(!row.label.trim()||!row.en.trim()||row.price===null))throw Error("nuova variante: IT, EN e prezzo obbligatori");
 if(kind==="rules"&&row.rule==="include"){
 const p=next.c.products.find(p=>p.bacco_code===keys[0]),v=next.v.variants.find(v=>v.code===keys[1]);
 if([9054,2215,2216,2217].includes(p.bacco_code)||[3588,3638].includes(v.code)||v.price===null||!v.label.trim()||p.bacco_group_code===2300&&v.code===3521&&![2301,2317,2307,2308,9071,2315,9072,2314,9073,2328].includes(p.bacco_code))throw Error("variante incompatibile con le regole operative");
 }
 if(!changes.length){unchanged++;return}
 if(existing){target[target.indexOf(existing)]=row}else{target.push(row);newCount++;changes.unshift({kind,key:keys.join(" / "),field:"Nuova riga",before:null,after:kind==="rules"?row.rule:row.label})}
 if(kind==="rules"&&row.rule==="default"){const index=target.findIndex(x=>x.product_code===keys[0]&&x.variant_code===keys[1]);if(index>=0)target.splice(index,1)}
 diff.push(...changes)
 }catch(e){err(kind,i,e)}});
 }
 return {next,diff,errors,unchanged,newCount,rows};
}

let busy=false,loaded=null,authorized=false;
function status(s,error=false){$("status").textContent=s;$("status").classList.toggle("error",error)}
async function gate(){
 const {data:{session},error}=await sb.auth.getSession();
 if(error||!session?.user)throw Error("Accedi con il tuo account Manager per consultare i dati.");
 const m=await sb.rpc("is_homelywood_manager");if(m.error||m.data!==true)throw Error("Accesso riservato ai Manager.");
 authorized=true;
}
async function liveRead(){
 await gate();
 const res=await Promise.all([
 sb.from("products").select("id,bacco_code,bacco_group_code,category_id,name,price,display_name,display_description,display_price,available,dine_in_override,takeaway_override,delivery_override,afterparty_eligible").order("bacco_code"),
 sb.from("categories").select("id,bacco_code,name,active,dine_in_allowed,takeaway_allowed,delivery_allowed").order("bacco_code"),
 sb.from("variations").select("bacco_code,short_description,description1,description2,price").order("bacco_code"),
 sb.from("bacco_group_variations").select("group_code,variation_code").order("group_code"),
 sb.from("bacco_product_variations").select("product_code,variation_code").order("product_code")]);
 for(const x of res)if(x.error)throw x.error;
 const [products,categories,vars,groupLinks,directLinks]=res.map(x=>x.data||[]);
 if(!products.length||!categories.length||!vars.length)throw Error("Catalogo non disponibile o incompleto.");
 const variants=vars.map(v=>({code:v.bacco_code,label:v.short_description||v.description1||v.description2||"",en:VARIATION_EN_LABELS[v.bacco_code]||"",price:v.price,groups:groupLinks.filter(x=>x.variation_code===v.bacco_code).map(x=>x.group_code),direct:directLinks.filter(x=>x.variation_code===v.bacco_code).map(x=>x.product_code),active:true}));
 return {c:{products,categories},v:{variants,rules:[],reserved:[...new Set(directLinks.map(x=>x.product_code))],products:products.map(p=>({code:p.bacco_code,name:p.name,group:p.bacco_group_code})),categories:categories.map(c=>({code:c.bacco_code,name:c.name}))}};
}
function show(v){return v===null?"— / eredita":Array.isArray(v)?v.join(" | ")||"Nessuno":typeof v==="boolean"?v?"Sì":"No":String(v)}
function esc(s){return String(s).replace(/[&<>"']/g,c=>({"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#39;"}[c]))}
function resetReview(){$("summary").textContent="";$("errors").textContent="";$("rows").innerHTML="";$("diff").hidden=true}
async function refresh(){loaded=await liveRead();$("counts").textContent=loaded.c.products.length+" prodotti · "+loaded.c.categories.length+" categorie · "+loaded.v.variants.length+" varianti";$("controls").hidden=false;status("Lettura del catalogo riuscita · nessun salvataggio abilitato.")}
async function run(fn){if(busy)return;busy=true;for(const id of ["refresh","analyze","download"])$(id).disabled=true;try{await fn()}catch(e){status(e.message||"Operazione non riuscita.",true)}finally{busy=false;for(const id of ["refresh","analyze","download"])$(id).disabled=false}}
$("refresh").onclick=()=>run(async()=>{resetReview();await refresh()});
$("file").onchange=$("kind").onchange=resetReview;
$("download").onclick=()=>run(async()=>{await refresh();const kind=$("format").value,tables=extract(loaded),s=schemas[kind],all=kind==="all";const out=all?JSON.stringify({format:"homelywood-catalog-v1",tables},null,2):csvEncode(tables[kind],[...s.keys,...s.refs,...Object.keys(s.fields)]);const blob=new Blob([out],{type:all?"application/json":"text/csv;charset=utf-8"}),url=URL.createObjectURL(blob),a=document.createElement("a");a.href=url;a.download="homelywood-"+kind+"-"+new Date().toISOString().slice(0,10)+(all?".json":".csv");a.click();URL.revokeObjectURL(url)});
$("analyze").onclick=()=>run(async()=>{resetReview();const file=$("file").files[0];if(!file||file.size>5*1024*1024)throw Error("Seleziona un file fino a 5 MB.");await refresh();const result=plan(parseFile(await file.text(),file.name,$("kind").value),loaded);$("summary").textContent=file.name+" · "+result.rows+" righe · "+result.diff.length+" differenze · "+result.errors.length+" errori";$("errors").textContent=result.errors.join("\n");$("rows").innerHTML=result.diff.map(d=>"<tr><td>"+esc(d.kind+" · "+d.key)+"</td><td>"+esc(d.field)+"</td><td>"+esc(show(d.before))+"</td><td>"+esc(show(d.after))+"</td></tr>").join("");$("diff").hidden=!result.diff.length;status("Analisi terminata. Nessuna modifica applicata.")});
run(refresh);
