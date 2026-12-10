module.exports=function(req,res){
 res.setHeader('Cache-Control','no-store');
 const {HW_SALA_PUSH_ENABLED,HW_SALA_PUSH_ANDROID,HW_SALA_PUSH_VAPID_PUBLIC,VERCEL_ENV}=process.env;
 const enabled=req.method==='GET'&&VERCEL_ENV==='production'&&HW_SALA_PUSH_ENABLED==='1'&&/^[A-Za-z0-9_-]{87}$/.test(HW_SALA_PUSH_VAPID_PUBLIC||'');
 return res.status(200).json(enabled?{enabled:true,publicKey:HW_SALA_PUSH_VAPID_PUBLIC,androidEnabled:HW_SALA_PUSH_ANDROID==='1'}:{enabled:false});
};
