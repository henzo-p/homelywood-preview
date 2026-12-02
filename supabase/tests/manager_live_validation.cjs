// Run with the isolated fixture loaded, local GoTrue/PostgREST, and a local
// supabase-js UMD file. All application network requests are intercepted.
const {chromium,expect}=require('playwright/test');
const assert=require('node:assert/strict');
const fs=require('node:fs/promises');
const path=require('node:path');
const root=path.resolve(__dirname,'../..');
const auth='http://127.0.0.1:55431';
const rest='http://127.0.0.1:55432';
const host='http://homelywood-fixture.test';
const password='Local-only-manager-fixture-2026!';
const product='20000000-0000-0000-0000-000000000001';
const category='10000000-0000-0000-0000-000000000001';
const group='30000000-0000-0000-0000-000000000001';
const addon='40000000-0000-0000-0000-000000000001';

async function request(base,url,{method='GET',token,body,prefer}={}){
 const response=await fetch(base+url,{method,headers:{
  ...(token?{authorization:'Bearer '+token}:{}),
  ...(body?{'content-type':'application/json'}:{}),
  ...(prefer?{prefer}:{})
 },body:body?JSON.stringify(body):undefined});
 const content=await response.text();
 return {status:response.status,body:content?JSON.parse(content):null};
}

async function login(role){
 const response=await request(auth,'/token?grant_type=password',{method:'POST',body:{email:role+'@example.test',password}});
 assert.equal(response.status,200);
 const token=response.body.access_token;
 const user=await request(auth,'/user',{token});
 assert.equal(user.body.email,role+'@example.test');
 const claims=JSON.parse(Buffer.from(token.split('.')[1],'base64url'));
 assert.equal(claims.sub,user.body.id);
 assert.equal(claims.role,'authenticated');
 return {token,id:claims.sub};
}

async function main(){
 assert(process.env.MANAGER_SUPABASE_UMD,'Set MANAGER_SUPABASE_UMD to a local supabase-js UMD bundle');
 const sdk=await fs.readFile(process.env.MANAGER_SUPABASE_UMD,'utf8');
 const roles=Object.fromEntries(await Promise.all(['manager','admin','viewer','inactive'].map(async role=>[role,await login(role)])));
 const rpc=(name,body,role='manager')=>request(rest,'/rpc/'+name,{method:'POST',token:roles[role]?.token,body});
 for(const role of Object.keys(roles)){
  const permitted=role==='manager'||role==='admin';
  const gate=await rpc('is_homelywood_manager',{},role);
  assert.deepEqual(gate,{status:200,body:permitted});
  const read=await request(rest,'/products?select=id',{token:roles[role].token});
  assert.equal(read.status,200);
  assert.equal(read.body.length,permitted?2:1);
 }
 const rejected={p_kind:'product',p_changes:[{id:product,expected:{available:true},patch:{available:false}}]};
 for(const role of ['viewer','inactive']){
  const denied=await rpc('manager_apply_checked_batch',rejected,role);
  assert.equal(denied.status,403);
  assert.equal(denied.body.code,'42501');
 }
 assert.equal((await rpc('manager_apply_checked_batch',rejected,'anon')).status,401);
 const validToken=roles.manager.token;
 const tampered=validToken.split('.');
 tampered[2]=(tampered[2][0]==='A'?'B':'A')+tampered[2].slice(1);
 assert.equal((await request(rest,'/products',{token:tampered.join('.')})).status,401);
 console.log('PASS GoTrue login, JWT validation, PostgREST, role gates and RLS');

 const browser=await chromium.launch({executablePath:process.env.MANAGER_CHROMIUM||'/usr/bin/chromium',args:['--no-sandbox']});
 try{
  async function open(role){
   const context=await browser.newContext({serviceWorkers:'block'});
   await context.routeWebSocket('**/*',ws=>ws.close());
   const page=await context.newPage();
   page.on('pageerror',error=>console.error('Fixture browser:',error.message));
   await page.route('**/*',async route=>{
    const incoming=route.request(),u=new URL(incoming.url());
    if(u.hostname==='cdn.jsdelivr.net'&&u.pathname.includes('supabase-js')){
     const wrapped='\nexport const createClient=()=>supabase.createClient('+JSON.stringify(host)+', "fixture-public-key");';
     return route.fulfill({contentType:'text/javascript',headers:{'access-control-allow-origin':'*'},body:sdk+wrapped});
    }
    if(u.origin!==host)return route.abort();
    const prefix=['/auth/v1','/rest/v1'].find(candidate=>u.pathname.startsWith(candidate+'/'));
    if(prefix){
     const result=await route.fetch({url:(prefix==='/auth/v1'?auth:rest)+u.pathname.slice(prefix.length)+u.search,maxRedirects:0});
     return route.fulfill({response:result});
    }
    if(u.pathname==='/fixture-login'){
     return route.fulfill({contentType:'text/html',body:`<script type="module">
       import {createClient} from "https://cdn.jsdelivr.net/npm/@supabase/supabase-js@2/+esm";
       const {error}=await createClient().auth.signInWithPassword({email:${JSON.stringify(role+'@example.test')},password:${JSON.stringify(password)}});
       if(error)document.body.textContent=error.message;
       else location.replace('/manager-menu-preview.html');
      </script>`});
    }
    let file;
    try{file=await fs.realpath(path.join(root,u.pathname));}
    catch{return route.fulfill({status:404});}
    if(!file.startsWith(root+path.sep))return route.abort();
    return route.fulfill({path:file});
   });
   await page.goto(host+'/fixture-login');
   return page;
  }
  for(const role of ['viewer','inactive']){
   const page=await open(role);
   await expect(page).toHaveURL(host+'/manager-preview.html?denied=1');
   await page.close();
  }
  const [first,second]=await Promise.all([open('manager'),open('admin')]);
  const tab=(page,name)=>page.locator('[data-tab='+name+']').click();
  const field=(page,name)=>page.locator('[data-id="'+addon+'"][data-addon-field='+name+']');
  for(const [page,label] of [[first,'MANAGER'],[second,'ADMIN']]){
   await expect(page.locator('#roleLabel')).toHaveText(label);
   await expect(page.locator('#kpiProducts')).toHaveText('2');
   await tab(page,'addons');
  }
  const patchA=first.locator('#saveAddons'),patchB=second.locator('#saveAddons');
  await field(first,'price').fill('2');
  await field(second,'price').fill('3');
  await Promise.all([
   first.waitForResponse(r=>r.url().endsWith('/rpc/manager_apply_checked_batch')&&r.status()===200),
   patchA.click()
  ]);
  let dialog;
  second.once('dialog',async value=>{dialog=value.message();await value.accept();});
  await Promise.all([
   second.waitForResponse(r=>r.url().endsWith('/rpc/manager_apply_checked_batch')&&r.status()===409),
   patchB.click()
  ]);
  await expect(second.locator('#mmMessage')).toContainText('Base aggiornata');
  assert.match(dialog,/remoto 2, bozza 3/);
  await expect(field(second,'price')).toHaveValue('3');
  const persisted=()=>request(rest,'/manager_addons?id=eq.'+addon+'&select=price',{token:roles.manager.token});
  assert.equal((await persisted()).body[0].price,2);
  await patchB.click();
  await expect(second.locator('#saveAddonCount')).toHaveText('0');
  assert.equal((await persisted()).body[0].price,3);
  const items=await request(rest,'/manager_price_change_items?select=old_price,new_price,manager_price_change_batches(changed_by)&entity_id=eq.'+addon,{token:roles.manager.token});
  assert.deepEqual(items.body.map(i=>[i.old_price,i.new_price,i.manager_price_change_batches.changed_by]).sort(),
   [[1,2,roles.manager.id],[2,3,roles.admin.id]].sort());
  console.log('PASS two real browser sessions, HTTP 409, preserved draft, explicit retry, persisted batch and actor');

  // Refresh from the committed state before exercising each remaining UI write path.
  await first.reload();
  await expect(first.locator('#kpiProducts')).toHaveText('2');
  const saveOk=async(selector,rpcName='manager_apply_checked_batch')=>{
   const waiter=first.waitForResponse(r=>r.url().endsWith('/rpc/'+rpcName)&&r.status()<300);
   await first.locator(selector).click();
   await waiter;
  };
  await first.locator('#productsTableBody [data-product-field=display_price]').first().fill('14');
  await saveOk('#saveProducts');
  await tab(first,'categories');
  await first.locator('[data-category-field=dine_in_allowed]').uncheck();
  await saveOk('#saveCategories');
  await tab(first,'afterparty');
  await first.locator('#afterpartyPercent').fill('45');
  await saveOk('#saveAfterparty');
  await tab(first,'addons');
  await first.locator('#newGroupName').fill('Browser fixture group');
  await first.locator('#createGroup').click();
  const newGroup=(await first.locator('#newAddonGroup option').filter({hasText:'Browser fixture group'}).getAttribute('value'));
  await first.locator('#newAddonGroup').selectOption(newGroup);
  await first.locator('#newAddonName').fill('Browser fixture addon');
  await first.locator('#newAddonPrice').fill('4');
  await first.locator('#createAddon').click();
  const newAddonRow=first.locator('[data-addon-row]').filter({has:first.locator('input[value="Browser fixture addon"]')});
  await expect(newAddonRow).toBeVisible();
  await saveOk('[data-toggle-group="'+newGroup+'"]');
  await first.locator('[data-assign-group="'+group+'"]').click();
  await first.locator('[data-assignment-category="'+category+'"]').check();
  await first.locator('[data-assignment-product="'+product+'"]').check();
  await saveOk('#saveAssignments','manager_set_checked_addon_assignments');
  const associationAudit=await request(rest,'/manager_association_audit?select=relation_name,action,changed_by',{token:roles.manager.token});
  assert.equal(associationAudit.body.length,2);
  assert(associationAudit.body.every(row=>row.action==='INSERT'&&row.changed_by===roles.manager.id));
  const inaccessible=await request(rest,'/manager_association_audit?select=id',{token:roles.viewer.token});
  assert.deepEqual(inaccessible.body,[]);
  assert.equal((await request(rest,'/manager_association_audit',{method:'POST',token:roles.manager.token,body:{relation_name:'manager_product_addon_groups',action:'DELETE'}})).status,403);
  const newAddonId=await newAddonRow.getAttribute('data-addon-row');
  const exclusion=await request(rest,'/manager_product_addon_exclusions',{method:'POST',
   token:roles.manager.token,body:{product_id:product,addon_id:newAddonId}});
  assert.equal(exclusion.status,201);
  first.once('dialog',d=>d.accept());
  await saveOk('[data-delete-addon="'+newAddonId+'"]');
  assert.equal((await request(rest,'/manager_addons?id=eq.'+newAddonId,{token:roles.manager.token})).body.length,0);
  const exclusionAudit=await request(rest,'/manager_association_audit?relation_name=eq.manager_product_addon_exclusions&select=action,changed_by,old_values,new_values',{token:roles.manager.token});
  assert.deepEqual(exclusionAudit.body.map(row=>row.action).sort(),['DELETE','INSERT']);
  assert(exclusionAudit.body.every(row=>row.changed_by===roles.manager.id));
  assert.equal(exclusionAudit.body.find(row=>row.action==='DELETE').old_values.addon_id,newAddonId);
  assert.equal((await request(rest,'/manager_association_audit?relation_name=eq.manager_product_addon_exclusions',{method:'DELETE',token:roles.manager.token})).status,403);
  const settings=await request(rest,'/manager_pricing_settings?select=afterparty_percent,updated_by',{token:roles.manager.token});
  assert.deepEqual(settings.body,[{afterparty_percent:45,updated_by:roles.manager.id}]);
  console.log('PASS browser write paths, assignment/exclusion and cascade attribution, append-only audit');

  // Historical authenticated writers still have access. Prove the bypass using only disposable records.
  for(const [name,body] of [
   ['manager_save_product_batch',{p_changes:[{id:product,display_name:'Legacy fixture'}]}],
   ['manager_save_addon_batch',{p_changes:[{id:addon,name:'Legacy fixture addon'}]}],
   ['manager_set_addon_group_assignments',{p_group_id:group,p_category_ids:[category],p_product_ids:[]}]
  ]) assert((await rpc(name,body)).status<300,name);
  for(const [table,id,body] of [
   ['products',product,{display_description:'Direct fixture'}],
   ['categories',category,{delivery_allowed:false}],
   ['manager_addons',addon,{active:false}],
   ['manager_addon_groups',group,{active:false}],
   ['manager_pricing_settings',true,{afterparty_percent:46}]
  ]) assert.equal((await request(rest,'/'+table+'?id=eq.'+id,{method:'PATCH',token:roles.manager.token,body,prefer:'return=representation'})).body.length,1,table);
  assert.equal((await request(rest,'/manager_product_addon_groups',{method:'POST',token:roles.manager.token,body:{group_id:group,product_id:product}})).status,201);
  assert.equal((await request(rest,'/manager_addons?id=eq.'+addon,{method:'DELETE',token:roles.manager.token,prefer:'return=representation'})).body.length,1);
  console.log('PASS reproducible legacy RPC / direct RLS-authorized mutation bypass on synthetic records');
 }finally{await browser.close();}
}
main().catch(error=>{console.error(error);process.exitCode=1;});
