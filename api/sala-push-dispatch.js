const {createHmac}=require('node:crypto');
const webPush=require('web-push');
module.exports=async function(req,res){
 res.setHeader('Cache-Control','no-store');
 const env=process.env;
 if(req.method!=='POST'||env.HW_SALA_PUSH_ENABLED!=='1'||env.VERCEL_ENV!=='production')return res.status(404).end();
 const {verifiedEvent,trustedSubscription}=await import('../lib/guard.mjs');
 const event=verifiedEvent(req.body,env.HW_SALA_PUSH_WEBHOOK_HMAC);
 if(!event)return res.status(401).end();
 if(!/^https:\/\/[a-z0-9]{20}\.supabase\.co$/.test(env.HW_SALA_PUSH_DB_URL||'')||
 !/^sb_publishable_[A-Za-z0-9_-]+$/.test(env.HW_SALA_PUSH_DB_KEY||'')||!env.HW_SALA_PUSH_VAPID_PUBLIC||!env.HW_SALA_PUSH_VAPID_PRIVATE)return res.status(503).end();
 const {dispatchOne}=await import('../lib/dispatcher.mjs');
 async function rpc(action,device=null,result=null){
  const key=env.HW_SALA_PUSH_DB_KEY;
  const issued=Math.floor(Date.now()/1000);
  const scope=['homelywood-push-rpc-v1',event,action,device||'',result||'',issued].join('|');
  const signature=createHmac('sha256',env.HW_SALA_PUSH_WEBHOOK_HMAC).update(scope).digest('hex');
  const r=await fetch(env.HW_SALA_PUSH_DB_URL+'/rest/v1/rpc/hw_sala_push_signed_job',{
   method:'POST',headers:{apikey:key,'Content-Type':'application/json'},
   body:JSON.stringify({p_event:event,p_action:action,p_device:device,p_result:result,p_issued:issued,p_signature:signature}),signal:AbortSignal.timeout(2500),redirect:'error'
  });
  if(!r.ok)throw Error('rpc_failed');
  return r.json();
 }
 try {
  webPush.setVapidDetails('mailto:push@homelywood.app',env.HW_SALA_PUSH_VAPID_PUBLIC,env.HW_SALA_PUSH_VAPID_PRIVATE);
  const state=await dispatchOne({
   claim:()=>rpc('claim'),
   endpointFor:async d=>{const s=await rpc('target',d);return trustedSubscription(s,env.HW_SALA_PUSH_ANDROID==='1')?s:null;},
   finish:(_event,d,outcome)=>rpc('finish',d,outcome),
   send:(s,p,opt)=>webPush.sendNotification(s,p,{...opt,timeout:3800})
  },null);
  console.info('Sala push job',event,state); // No subscription, account or bill.
  return res.status(204).end();
 }catch {
  console.error('Sala push job failed',event);
  return res.status(503).end();
 }
};
