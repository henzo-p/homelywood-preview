/* Shared staff price keypad. No catalog or accounting writes. */
(function(){
 'use strict';
 const fmt=c=>new Intl.NumberFormat('it-IT',{style:'currency',currency:'EUR'}).format(c/100);
 const standard=c=>(c/100).toFixed(2).replace('.',',');
 function parse(value){
  const s=String(value??'').trim().replace(',','.');
  if(!/^\d{1,3}(\.\d{0,2})?$/.test(s))return null;
  const c=Math.round(Number(s)*100);
  return Number.isSafeInteger(c)&&c>=1&&c<=99999?c:null;
 }
 function press(state,key){
  const {value,fresh}=state;
  if(key==='del')return {value:fresh?'0':value.slice(0,-1)||'0',fresh:false};
  if(key===',')return {value:fresh?'0,':value.includes(',')?value:value+',',fresh:false};
  if(!/^\d$/.test(key))return state;
  const next=fresh||value==='0'?key:value+key;
  return /^\d{1,3}(,\d{0,2})?$/.test(next)?{value:next,fresh:false}:state;
 }
 let active=false;
 function open(name,initial,defaultCents=initial){
  if(active||!Number.isSafeInteger(initial)||initial<1||initial>99999||!Number.isSafeInteger(defaultCents)||defaultCents<1||defaultCents>99999)return Promise.resolve(null);
  active=true;
  return new Promise(resolve=>{
   let state={value:standard(initial),fresh:true},result=null;
   const dlg=document.createElement('dialog');dlg.className='hw-quick-keypad';dlg.setAttribute('aria-label','Prezzo unitario '+name);
   const node=(tag,text,cls,parent=dlg)=>{const e=document.createElement(tag);if(text!=null)e.textContent=text;if(cls)e.className=cls;parent.append(e);return e};
   node('h2',name+' · prezzo unitario');
   const amount=node('output','','hw-quick-amount');amount.setAttribute('aria-live','polite');
   const keys=node('div',null,'hw-quick-grid');
   const controls=node('div',null,'hw-quick-actions');
   const btn=(label,cls,parent,handler)=>{const b=node('button',label,cls,parent);b.type='button';b.addEventListener('click',handler);return b};
   const reset=btn('Prezzo standard','hw-quick-reset',controls,()=>{state={value:standard(defaultCents),fresh:true};render()});
   const cancel=btn('Annulla','',controls,()=>dlg.close());
   const confirm=btn('Conferma','hw-quick-confirm',dlg,finish);
   function render(){amount.textContent='€ '+state.value;const cents=parse(state.value);confirm.disabled=cents===null;confirm.textContent=cents===null?'Inserisci prezzo valido':'Conferma · '+fmt(cents)}
   function finish(){const cents=parse(state.value);if(cents===null)return;result=cents;dlg.close()}
   for(const k of ['7','8','9','4','5','6','1','2','3',',','0','del']){const b=btn(k==='del'?'⌫':k,'hw-quick-key',keys,()=>{state=press(state,k);render()});if(k==='del')b.setAttribute('aria-label','Cancella ultima cifra')}
   dlg.addEventListener('keydown',e=>{if(e.ctrlKey||e.altKey||e.metaKey)return;let k=e.key;if(k==='Enter'){e.preventDefault();finish();return}if(k==='Backspace')k='del';if(k==='.')k=',';if(k==='del'||k===','||/^\d$/.test(k)){e.preventDefault();state=press(state,k);render()}});
   dlg.addEventListener('close',()=>{active=false;dlg.remove();resolve(result)},{once:true});
   document.body.append(dlg);render();
   try{dlg.showModal();confirm.focus()}catch{active=false;dlg.remove();resolve(null)}
  });
 }
 window.HWQuickPrice=Object.freeze({open,isOpen:()=>active,parse,press});
})();
