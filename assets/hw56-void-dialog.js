/* V5.6 reusable void dialog. No network calls, no backend access. */
(function(){
"use strict";
function voidModel(line,quantity=1,reason="",note=""){
 if(!Number.isSafeInteger(line.remaining)||line.remaining<1||line.remaining>99||!Number.isSafeInteger(line.unitCents)||line.unitCents<0||!Number.isSafeInteger(line.remaining*line.unitCents))throw Error("Riga non valida");
 const reasons=["customer_changed_mind","order_error","unavailable","preparation_error","other"];
 const validQuantity=Number.isSafeInteger(quantity)&&quantity>=1&&quantity<=line.remaining;
 const validReason=reasons.includes(reason)&&(reason!=="other"||String(note).trim().length>0)&&String(note).trim().length<=500;
 return {valid:validQuantity&&validReason,quantity,reason,note:String(note).trim(),voidCents:validQuantity?quantity*line.unitCents:0,remaining:validQuantity?line.remaining-quantity:line.remaining,remainingCents:validQuantity?(line.remaining-quantity)*line.unitCents:line.remaining*line.unitCents};
}
const reasons=[["customer_changed_mind","Ripensamento"],["order_error","Errore ordine"],["unavailable","Non disponibile"],["preparation_error","Errore preparazione"],["other","Altro"]];
const money=c=>new Intl.NumberFormat("it-IT",{style:"currency",currency:"EUR"}).format(c/100);
function el(tag,props={},text){const n=document.createElement(tag);for(const [k,v] of Object.entries(props)){if(k==="class")n.className=v;else n.setAttribute(k,v)}if(text!==undefined)n.textContent=text;return n}
function open(line,options={}){
 const previous=document.activeElement;let qty=1,reason="",busy=false;
 voidModel(line);
 const dialog=el("dialog",{class:"hw56-void-dialog","aria-labelledby":"hw56-void-heading"});
 const header=el("header");header.append(el("small",{},"TAVOLO "+line.table),el("h2",{id:"hw56-void-heading"},"Storna consumazione"),el("strong",{},line.name),el("small",{},line.remaining+" pz disponibili · "+money(line.unitCents)+" / pz"));
 const body=el("div",{class:"hw56-void-body"}),footer=el("footer");
 const note=el("textarea",{rows:"2",maxlength:"500",placeholder:"Specifica il motivo","aria-label":"Specifica il motivo"});note.hidden=true;
 const status=el("p",{role:"status",class:"hw56-void-status"});
 const summary=el("div",{class:"hw56-void-summary","aria-live":"polite"});
 const cancel=el("button",{type:"button",class:"hw56-void-button"},"Annulla");
 const confirm=el("button",{type:"button",class:"hw56-void-button hw56-void-confirm"},"Conferma storno");
 const quantityButtons=[],reasonButtons=[];let numberInput;
 function update(){
 const model=voidModel(line,qty,reason,note.value);
 for(const b of quantityButtons)b.setAttribute("aria-pressed",String(Number(b.dataset.qty)===qty));
 for(const b of reasonButtons)b.setAttribute("aria-pressed",String(b.dataset.reason===reason));
 note.hidden=reason!=="other";note.disabled=busy;
 summary.replaceChildren(el("span",{},"Importo da stornare"),el("b",{},money(model.voidCents)),el("span",{},"Quantità residua"),el("b",{},model.remaining+" pz"),el("span",{},"Importo residuo riga"),el("b",{},money(model.remainingCents)));
 confirm.disabled=!model.valid||busy||typeof options.onConfirm!=="function";cancel.disabled=busy;
 for(const b of [...quantityButtons,...reasonButtons])b.disabled=busy;
 if(numberInput)numberInput.disabled=busy;
 return model;
 }
 if(line.remaining>1){
  body.append(el("h3",{},"Quanti pezzi?"));const controls=el("div",{class:"hw56-void-options"});
  function quantityButton(n,label){const b=el("button",{type:"button",class:"hw56-void-button","data-qty":String(n),"aria-pressed":"false"},label);b.onclick=()=>{qty=n;if(numberInput)numberInput.value=String(n);update()};quantityButtons.push(b);controls.append(b)}
  if(line.remaining<=6){for(let n=1;n<line.remaining;n++)quantityButton(n,String(n))}
  else{numberInput=el("input",{type:"number",min:"1",max:String(line.remaining),step:"1",value:"1","aria-label":"Quantità da stornare"});numberInput.oninput=()=>{qty=numberInput.valueAsNumber;update()};controls.append(numberInput)}
  quantityButton(line.remaining,"Tutti ("+line.remaining+")");body.append(controls);
 }
 body.append(el("h3",{},"Motivo dello storno"));const reasonGrid=el("div",{class:"hw56-void-options"});
 for(const [key,label] of reasons){const b=el("button",{type:"button",class:"hw56-void-button","data-reason":key,"aria-pressed":"false"},label);b.onclick=()=>{reason=key;update();if(key==="other")note.focus()};reasonButtons.push(b);reasonGrid.append(b)}
 note.oninput=update;body.append(reasonGrid,note,summary,status);
 footer.append(cancel,confirm);dialog.append(header,body,footer);
 cancel.onclick=()=>dialog.close();dialog.addEventListener("cancel",e=>{if(busy)e.preventDefault()});
 dialog.addEventListener("close",()=>{dialog.remove();if(previous&&previous.isConnected)previous.focus()},{once:true});
 confirm.onclick=async()=>{const model=update();if(!model.valid||busy||typeof options.onConfirm!=="function")return;busy=true;status.textContent="Verifica in corso…";update();try{await options.onConfirm(model);dialog.close()}catch(e){status.textContent="Storno non confermato. Verifica prima di riprovare.";busy=false;update()}};
 document.body.append(dialog);dialog.showModal();update();return dialog;
}
window.HW56Void=Object.freeze({model:voidModel,open,money});
})();
