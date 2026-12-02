const {chromium,expect}=require('playwright/test');
const assert=require('node:assert/strict');
const path=require('node:path');
const fs=require('node:fs/promises');
const {execFileSync}=require('node:child_process');
const root=path.resolve(__dirname,'../..');
const checkpoint='0312ed9868421e423712f3e0ede7be92c17b8d15';
const host='https://manager-fixture.test';
const sdk=`
export function createClient(){
 const out=data=>({data,error:null});
 const tables={products:[],categories:[],manager_pricing_settings:{id:true},manager_addon_groups:[{id:'g',name:'Fixture',active:true}],manager_addons:[{id:'a',group_id:'g',name:'Fixture addon',price:1,active:true}],manager_category_addon_groups:[],manager_product_addon_groups:[]};
 const control=window.fixture={calls:[],events:{},tables};
 return {
  auth:{getSession:async()=>out({session:{user:{id:'u'}}})},
  from(table){return {select(){return this},eq(){return this},in(){return this},single(){return this},order(){return this},then(resolve){resolve(out(structuredClone(tables[table])));}};},
  async rpc(name,args){
   if(name.startsWith('is_homelywood_'))return out(true);
   control.calls.push([name,args]);
   if(control.hold)await new Promise(r=>control.finish=r);
   if(control.error)return {data:null,error:{message:'Offline fixture'}};
   for(const {id,patch} of args.p_changes)Object.assign(tables.manager_addons.find(item=>item.id===id),patch);
   return out(null);
  },
  channel(name,options){return {on(type,filter,callback){control.events[filter.event]=callback;return this;},
    subscribe(callback){if(name==='manager-catalog-private')control.private=options.config.private;callback?.('SUBSCRIBED');return this;}};}
 };
}
`;
(async()=>{
 const browser=await chromium.launch({executablePath:process.env.MANAGER_CHROMIUM||'/usr/bin/chromium',args:['--no-sandbox']});
 try{
  async function open(width,baseline=false){
   const page=await browser.newPage({viewport:{width,height:1000}});
   await page.clock.setFixedTime(new Date('2026-12-02T13:00:00Z'));
   await page.route('**/*',async r=>{
    const url=new URL(r.request().url());
    if(url.hostname==='cdn.jsdelivr.net'&&url.pathname.includes('supabase-js')){
     return r.fulfill({contentType:'text/javascript',headers:{'access-control-allow-origin':'*'},body:sdk});
    }
    if(url.origin!==host)return r.abort();
    if(baseline&&url.pathname==='/assets/manager-menu.js'){
     return r.fulfill({contentType:'text/javascript',body:execFileSync('git',['show',checkpoint+':assets/manager-menu.js'],{cwd:root})});
    }
    const file=path.join(root,url.pathname);
    try{await fs.access(file);}catch{return r.fulfill({status:404});}
    return r.fulfill({path:file});
   });
   await page.goto(host+'/manager-menu-preview.html');
   await expect(page.locator('#roleLabel')).toHaveText('ADMIN');
   await page.locator('[data-tab=addons]').click();
   await expect(page.locator('[data-addon-field=name]')).toBeVisible();
   return page;
  }
  for(const width of [1440,390]){
   const baseline=await open(width,true),candidate=await open(width);
   assert((await baseline.screenshot({fullPage:true})).equals(await candidate.screenshot({fullPage:true})));
   await baseline.close();await candidate.close();
  }
  const page=await open(1440);
  const name=page.locator('[data-addon-field=name]');
  const price=page.locator('[data-addon-field=price]');
  const save=page.locator('#saveAddons');
  await name.fill('Local draft');
  await page.evaluate(()=>{fixture.hold=true;fixture.error=true;});
  await save.evaluate(el=>{el.dispatchEvent(new Event('click'));el.dispatchEvent(new Event('click'));});
  await expect.poll(()=>page.evaluate(()=>fixture.calls.length)).toBe(1);
  assert.deepEqual(await page.evaluate(()=>fixture.calls[0]),['manager_apply_checked_batch',{
   p_kind:'addon',p_changes:[{id:'a',expected:{name:'Fixture addon'},patch:{name:'Local draft'}}]
  }]);
  await page.evaluate(()=>{
   if(!fixture.private)throw new Error('Public channel');
   fixture.tables.manager_addons[0].price=2;fixture.events.catalog_changed();
   fixture.hold=false;fixture.finish();
  });
  await expect(page.locator('#mmMessage')).toContainText('Offline fixture');
  await expect(name).toHaveValue('Local draft');
  await expect(price).toHaveValue('1');
  await page.evaluate(()=>{fixture.error=false;});
  await save.click();
  await expect(price).toHaveValue('2');
  await expect(page.locator('#mmRefreshStatus')).toBeHidden();
  console.log('PASS mock duplicate submission, partial payload, transport error, preserved draft and private invalidation; pixel parity desktop/mobile');
 }finally{await browser.close();}
})().catch(error=>{console.error(error);process.exitCode=1;});
