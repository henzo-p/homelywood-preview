const {RealtimeClient}=require('@supabase/realtime-js');
const WebSocket=require('ws');
const {createHmac}=require('node:crypto');
const assert=require('node:assert/strict');

const topic='manager-catalog-private';
const password='Local-only-manager-fixture-2026!';
const secret='local-manager-validation-jwt-secret-minimum-length';
const auth='http://127.0.0.1:55431';
const rest='http://127.0.0.1:55432';
class LocalSocket extends WebSocket{
 constructor(address,protocols){super(address,protocols,{headers:{Host:'realtime-dev.supabase-realtime'}});}
}
function anonToken(){
 const encode=value=>Buffer.from(JSON.stringify(value)).toString('base64url');
 const data=encode({alg:'HS256',typ:'JWT'})+'.'+encode({role:'anon',exp:Math.floor(Date.now()/1000)+600});
 return data+'.'+createHmac('sha256',secret).update(data).digest('base64url');
}
async function tokenFor(role){
 if(role==='anon')return anonToken();
 const response=await fetch(auth+'/token?grant_type=password',{method:'POST',
  headers:{'content-type':'application/json'},body:JSON.stringify({email:role+'@example.test',password})});
 assert.equal(response.status,200);
 return (await response.json()).access_token;
}

async function main(){
 const clients=[];
 try{
  const subscriptions=Object.fromEntries(await Promise.all(['manager','admin','viewer','inactive','anon'].map(async role=>{
   const token=await tokenFor(role);
   const client=new RealtimeClient('ws://127.0.0.1:55433/socket',{transport:LocalSocket,params:{apikey:token},timeout:5000});
   clients.push(client);
   await client.setAuth(token);
   const channel=client.channel(topic,{config:{private:true,broadcast:{ack:true}}});
   const received=[];
   const status=await new Promise((resolve,reject)=>{
    const deadline=setTimeout(()=>reject(new Error('No subscription response for '+role)),7000);
    channel.on('broadcast',{event:'catalog_changed'},message=>received.push(message)).subscribe(status=>{
     clearTimeout(deadline);
     resolve(status);
    });
   });
   return [role,{status,received,channel,token}];
  })));
  assert.equal(subscriptions.manager.status,'SUBSCRIBED');
  assert.equal(subscriptions.admin.status,'SUBSCRIBED');
  for(const role of ['viewer','inactive','anon'])assert.equal(subscriptions[role].status,'CHANNEL_ERROR',role);

  const {token,channel}=subscriptions.manager;
  const forged=await channel.send({type:'broadcast',event:'catalog_changed',payload:{forged:true}},{timeout:2000});
  assert.notEqual(forged,'ok');

  const headers={authorization:'Bearer '+token,'content-type':'application/json'};
  const read=await fetch(rest+'/manager_pricing_settings?select=afterparty_percent',{headers});
  const [{afterparty_percent:original}]=await read.json();
  const response=await fetch(rest+'/rpc/manager_apply_checked_batch',{method:'POST',headers,body:JSON.stringify({
   p_kind:'afterparty',p_changes:[{id:true,patch:{afterparty_percent:original===47?48:47},expected:{afterparty_percent:original}}]
  })});
  assert.equal(response.status,200);
  for(let tries=0;tries<40&&!['manager','admin'].every(role=>subscriptions[role].received.length);tries++){
   await new Promise(resolve=>setTimeout(resolve,150));
  }
  for(const role of ['manager','admin']){
   const messages=subscriptions[role].received;
   assert.equal(messages.length,1,role);
   assert.equal(messages[0].event,'catalog_changed');
   assert(Object.keys(messages[0].payload).every(key=>key==='id'));
  }
  for(const role of ['viewer','inactive','anon'])assert.equal(subscriptions[role].received.length,0);
  console.log('PASS real Realtime WebSocket: Manager/Admin receive only invalidation, other roles and client send denied');
 }finally{
  await Promise.all(clients.map(async client=>{await client.removeAllChannels();client.disconnect();}));
 }
}
main().catch(error=>{console.error(error);process.exitCode=1;});
