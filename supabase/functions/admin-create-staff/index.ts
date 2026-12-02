import { createClient } from "npm:@supabase/supabase-js@2";
const corsHeaders = {"Access-Control-Allow-Origin":"https://homelywood-staging-preview.vercel.app","Access-Control-Allow-Headers":"authorization, x-client-info, apikey, content-type","Access-Control-Allow-Methods":"POST, OPTIONS","Vary":"Origin"};
const AREAS=["management","kitchen","cash","waiter","delivery","community"];
const OPERATIONS:Record<string,string[]>={management:["view_dashboard","manage_staff","manage_settings","view_reports"],kitchen:["view_orders","acknowledge_orders","update_order_status","manage_stock"],cash:["view_orders","register_payment","issue_refund","close_cash"],waiter:["view_tables","create_order","edit_order","cancel_order","manage_reservations"],delivery:["view_deliveries","assign_delivery","update_delivery_status"],community:["view_customers","manage_customer_profiles","manage_promotions"]};
const reply=(body:unknown,status=200)=>new Response(JSON.stringify(body),{status,headers:{...corsHeaders,"Content-Type":"application/json"}});
Deno.serve(async(req:Request)=>{
 if(req.method==="OPTIONS")return new Response("ok",{headers:corsHeaders});
 if(req.method!=="POST")return reply({error:"method_not_allowed"},405);
 if(req.headers.get("origin")&&req.headers.get("origin")!=="https://homelywood-staging-preview.vercel.app")return reply({error:"origin_not_allowed"},403);
 try{
  const url=Deno.env.get("SUPABASE_URL")!, anon=Deno.env.get("SUPABASE_ANON_KEY")||Deno.env.get("SUPABASE_PUBLISHABLE_KEY")!, serviceKey=Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
  const auth=req.headers.get("Authorization")||"",token=auth.replace(/^Bearer\s+/i,"");if(!token||token===auth)return reply({error:"missing_auth"},401);
  const caller=createClient(url,anon,{global:{headers:{Authorization:`Bearer ${token}`}},auth:{persistSession:false}});
  const {data:{user:admin},error:authError}=await caller.auth.getUser(token);if(authError||!admin)return reply({error:"invalid_session"},401);
  const {data:isAdmin,error:adminError}=await caller.rpc("is_homelywood_admin");if(adminError||!isAdmin)return reply({error:"admin_only"},403);
  const body=await req.json(),email=String(body.email||"").trim().toLowerCase(),name=String(body.full_name||"").trim(),role=String(body.role||"");
  const areas=Array.isArray(body.areas)?body.areas.filter((x:string)=>AREAS.includes(x)):[];
  const ops=body.operations&&typeof body.operations==="object"?body.operations:{};
  if(!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email))return reply({error:"email_invalid"},400);
  if(name.length<2||name.length>100)return reply({error:"name_invalid"},400);
  if(!["waiter","cashier","kitchen","delivery","manager"].includes(role))return reply({error:"role_invalid"},400);
  if(!areas.length)return reply({error:"select_at_least_one_area"},400);
  const service=createClient(url,serviceKey,{auth:{persistSession:false,autoRefreshToken:false}});
  const {data:invited,error:inviteError}=await service.auth.admin.inviteUserByEmail(email,{data:{full_name:name,role,account_type:"staff"},redirectTo:"https://homelywood-staging-preview.vercel.app/account.html"});
  if(inviteError||!invited.user)return reply({error:inviteError?.message||"invite_failed"},400);
  const id=invited.user.id,parts=name.split(/\s+/),now=new Date().toISOString();
  const {error:profileError}=await service.from("profiles").upsert({id,full_name:name,first_name:parts[0],last_name:parts.slice(1).join(" "),role,active:true,is_manager:false,is_admin:false,updated_at:now},{onConflict:"id"});
  if(profileError)throw profileError;
  const areaRows=AREAS.map(area=>({user_id:id,area_key:area,can_access:areas.includes(area),granted_by:admin.id,updated_at:now}));
  const {error:areaError}=await service.from("staff_area_permissions").upsert(areaRows,{onConflict:"user_id,area_key"});if(areaError)throw areaError;
  const operationRows=AREAS.flatMap(area=>OPERATIONS[area].map(operation=>({user_id:id,area_key:area,operation_key:operation,can_execute:areas.includes(area)&&Array.isArray(ops[area])&&ops[area].includes(operation),granted_by:admin.id,updated_at:now})));
  const {error:operationError}=await service.from("staff_operation_permissions").upsert(operationRows,{onConflict:"user_id,area_key,operation_key"});if(operationError)throw operationError;
  await service.from("staff_activity_logs").insert({actor_id:admin.id,target_user_id:id,action:"staff_account_created",area_key:"management",description:`Creato account staff ${email}, ruolo ${role}, aree ${areas.join(", ")}`,device_info:body.device_info||{}});
  return reply({success:true,user_id:id,email,invited:true});
 }catch(e){console.error(e);return reply({error:e instanceof Error?e.message:"internal_error"},500)}
});