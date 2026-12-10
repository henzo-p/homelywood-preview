import {createHmac,timingSafeEqual} from 'node:crypto';
const uuid=/^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/;
export function verifiedEvent(x,secret,now=Math.floor(Date.now()/1000)){
 if(!x||!uuid.test(x.event||'')||!Number.isSafeInteger(x.issued)||x.issued>now+5||now-x.issued>75||!(/^[a-f0-9]{64}$/.test(x.signature||''))||!(/^[A-Za-z0-9_-]{43,}$/.test(secret||'')))return null;
 const expected=createHmac('sha256',secret).update(x.event+'.'+x.issued).digest();
 return timingSafeEqual(expected,Buffer.from(x.signature,'hex'))?x.event:null;
}
export function trustedSubscription(x,android){
 if(!x||typeof x.endpoint!=='string'||x.endpoint.length>2500||
  !/^[A-Za-z0-9_-]{87}$/.test(x.keys?.p256dh||'')||!/^[A-Za-z0-9_-]{22}$/.test(x.keys?.auth||''))return false;
 const a=/^https:\/\/([a-z0-9-]+[.])+push[.]apple[.]com\/[A-Za-z0-9_./?&=%+~:-]+$/;
 const g=/^https:\/\/fcm[.]googleapis[.]com\/fcm\/send\/[A-Za-z0-9_-]+(:[A-Za-z0-9_-]+)*$/;
 return a.test(x.endpoint)||(android===true&&g.test(x.endpoint));
}
