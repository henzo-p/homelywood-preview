// Trusted worker only. Transport may be injected for fixture tests.
export async function dispatchOne({claim,finish,send,endpointFor},device) {
 const event=await claim(device);
 if(!event)return 'empty';
 let result='skipped';
 try {
  const sub=await endpointFor(event.device_id,event.event_id);
  if(sub) {
   await send(sub,JSON.stringify({type:'sala.bill_requested',title:'Conto richiesto',body:'Apri Area Sala per vedere la richiesta.',tag:'sala-bill-'+event.event_id}),{TTL:60,urgency:'normal',topic:event.event_id.replaceAll('-','')});
   result='accepted';
  }
 } catch(e) {result=[404,410].includes(e?.statusCode)?'expired':'failed';}
 // No re-send after an ambiguous transport failure, or after a worker crash post-claim.
 await finish(event.event_id,event.device_id,result);
 return result;
}
