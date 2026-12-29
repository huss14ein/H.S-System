// TEST ONLY. Built real app routes with owner/member local auth and actual
// PGlite reviewed source/account data. No mocked financial response or writes.
import {PGlite} from '@electric-sql/pglite';import {chromium} from 'playwright';import assert from 'node:assert/strict';import {readFileSync,writeFileSync,existsSync,statSync} from 'node:fs';import {join,extname} from 'node:path';
const [D,dbDir,dist,repo]=process.argv.slice(2);if(!D||!dbDir||!dist||!repo)throw Error('Private case, copied actual DB, common frozen dist and checkout required');
const proof=JSON.parse(readFileSync(join(D,'scheduler-sql-proof.json'),'utf8')),db=new PGlite(dbDir),owner=proof.owner,member=proof.member,base='http://127.0.0.1:5413',q=(s,a=[])=>db.query(s,a).then(x=>x.rows);
const reset=()=>db.exec('reset role'),role=async uid=>{await reset();await q("select set_config('app.uid',$1,false),set_config('request.jwt.claim.sub',$1,false)",[uid]);await db.exec('set role authenticated')};
const tables=['assets','liabilities','goals','transactions','investment_portfolios','investment_transactions','budgets','watchlist','settings','zakat_payments','price_alerts','commodity_holdings','planned_trades','investment_plan','portfolio_universe','status_change_log','execution_logs','recurring_transactions','budget_requests','sukuk_positions','sukuk_payout_schedules','sukuk_payout_events','corporate_action_events','investment_cost_lots','reconciliation_adjustments','reconciliation_audit_events','reconciliation_runs','rewards_accounts','rewards_transactions','rewards_tx_links','rewards_lots','net_worth_snapshots','broker_statement_snapshots','notifications','installments','installment_plans','financial_statements','holdings','accounts','budget_shared_transactions'];
await reset();
for(const t of tables.filter(t=>t!=='budget_shared_transactions')){await db.exec('create table if not exists public."'+t+'"(id uuid,user_id uuid);alter table public."'+t+'" enable row level security;grant select on public."'+t+'" to authenticated;drop policy if exists local_browser_own on public."'+t+'";create policy local_browser_own on public."'+t+'" for select to authenticated using(user_id=auth.uid());');}
await db.exec("alter table users enable row level security;grant select on users to authenticated;drop policy if exists local_ui_user on users;create policy local_ui_user on users for select to authenticated using(id=auth.uid());grant select on budget_shared_transactions to authenticated");

const baseline=()=>q('select public.recovered_bank_scope_snapshot($1) s',[owner]).then(x=>x[0].s);const prior=await baseline();
const mime={'js':'application/javascript','css':'text/css','html':'text/html','svg':'image/svg+xml','json':'application/json','png':'image/png','woff2':'font/woff2'};const jwt=p=>Buffer.from(JSON.stringify(p)).toString('base64url');
const browser=await chromium.launch({executablePath:'/tmp/chromium',headless:true,args:['--no-sandbox','--disable-dev-shm-usage']});
const results=[];
try{for(const [mode,uid] of [['owner',owner]]){await role(uid);const user={id:uid,aud:'authenticated',role:'authenticated',email:'local-uat@localhost.invalid',email_confirmed_at:'2026-12-24T00:00:00Z',app_metadata:{provider:'email',providers:['email']},user_metadata:{},created_at:'2026-12-24T00:00:00Z'},exp=Math.floor(Date.now()/1000)+3600,token=jwt({alg:'HS256',typ:'JWT'})+'.'+jwt({sub:uid,aud:'authenticated',role:'authenticated',exp})+'.localtest';
for(const width of [390,768,1024,1280,1536]){
 const page=await browser.newPage({viewport:{width,height:900}});let scopeReads=0,writes=0,blocked=0,financialReads=0,blockedOtherWrites=0;
 await page.route('**/*',async route=>{const req=route.request(),url=new URL(req.url()),path=url.pathname;if(url.origin!==base){blocked++;return route.abort()}const json=(body,status=200)=>route.fulfill({status,contentType:'application/json',body:JSON.stringify(body)});
 try{
 if(path.startsWith('/auth/v1/token'))return json({access_token:token,token_type:'bearer',expires_in:3600,expires_at:exp,refresh_token:'local-refresh',user});
 if(path==='/auth/v1/user')return json(user);
 if(path==='/rest/v1/rpc/ensure_own_user_profile')return json((await q('select * from users where id=auth.uid()'))[0]);
 if(path==='/rest/v1/rpc/get_shared_accounts_for_me')return json(await q('select * from public.get_shared_accounts_for_me()'));
 if(path==='/rest/v1/rpc/get_shared_budget_consumed_for_me'){const v=req.postDataJSON()??{};return json(await q('select * from public.get_shared_budget_consumed_for_me($1,$2,$3,$4)',[v.p_year??null,v.p_month??null,v.p_range_start??null,v.p_range_end??null]));}
 const sourceRpcs=['read_my_finova_scheduled_jobs','read_source_native_recovery','read_source_wallet_cache_audit','read_source_wallet_route_reviews','read_my_complete_source_wallet_ledger'];
 if(path==='/rest/v1/rpc/set_my_finova_job_enabled'){const v=req.postDataJSON();scopeReads++;return json((await q('select public.set_my_finova_job_enabled($1,$2,$3) r',[v.p_job,v.p_enabled,v.p_version]))[0].r);}
 if(path==='/rest/v1/rpc/claim_my_finova_job'){const v=req.postDataJSON();const current=(await q('select public.read_my_finova_scheduled_jobs() r'))[0].r.find(x=>x.job===v.p_job);if(current?.enabled)return json({message:'No worker is invoked in controls-only browser UAT'},403);const got=(await q('select public.claim_my_finova_job($1) r',[v.p_job]))[0].r;assert.ok(['paused','held'].includes(got.status));return json(got);}
 if(path.startsWith('/rest/v1/rpc/')){const name=path.split('/').at(-1);if(sourceRpcs.includes(name)){scopeReads++;return json((await q('select public.'+name+'() r'))[0].r)}return json({message:'Other test source unavailable',code:'PGRST202'},404);}
 if(path.startsWith('/rest/v1/')){if(!['GET','HEAD'].includes(req.method())){if(['/rest/v1/transactions','/rest/v1/accounts','/rest/v1/investment_transactions','/rest/v1/sukuk_positions','/rest/v1/sukuk_payout_events','/rest/v1/net_worth_snapshots'].includes(path)){writes++;console.log('BLOCKED FINANCIAL ATTEMPT',req.method(),path,page.url());}else blockedOtherWrites++;return json({message:'Read-only isolated UAT'},403);}
 const table=path.split('/').at(-1);if(![...tables,'users'].includes(table))return json({message:'Outside private scoped UAT',code:'42P01'},404);
 let rows=await q('select * from public."'+table+'"');const id=url.searchParams.get('id');if(id?.startsWith('eq.'))rows=rows.filter(x=>x.id===id.slice(3));const approved=url.searchParams.get('approved');if(approved?.startsWith('eq.'))rows=rows.filter(x=>String(x.approved)===approved.slice(3));if(['accounts','transactions','investment_transactions','sukuk_positions'].includes(table))financialReads++;
 if(req.method()==='HEAD')return route.fulfill({status:200,headers:{'content-range':rows.length?'0-'+(rows.length-1)+'/'+rows.length:'*/0'},body:''});if(req.headers()['accept']?.includes('application/vnd.pgrst.object'))return json(rows[0]??null);return json(rows);}
 if(path.startsWith('/functions/v1/'))return json({message:'External functions disabled'},403);
 const f0=join(dist,decodeURIComponent(path)),f=existsSync(f0)&&statSync(f0).isFile()?f0:join(dist,'index.html');return route.fulfill({status:200,contentType:mime[extname(f).slice(1)]||'application/octet-stream',body:readFileSync(f)});
 }catch(e){return json({message:e.message,code:'P0001'},403)}
 });
 const goto=async route=>page.goto(base+'/#'+encodeURIComponent(route),{waitUntil:'domcontentloaded'});
 await goto('Settings');await page.locator('input[type=email]').fill('local-uat@localhost.invalid',{timeout:90000});await page.locator('input[type=password]').fill('local-uat-only');await page.getByRole('button',{name:'Log In',exact:true}).click();
 const api=async name=>page.evaluate(async({base,token,name})=>{const r=await fetch(base+'/rest/v1/rpc/'+name,{method:'POST',headers:{Authorization:'Bearer '+token,'Content-Type':'application/json'},body:'{}'});return {status:r.status,body:await r.json()}},{base,token,name});

 const main=page.locator('#main-content');
 const topRoutes=[390,1280].includes(width)?['Dashboard','Summary','Wealth Analytics','Transactions','Budgets','Investments','Settings','Engines & Tools']:['Dashboard','Budgets'];
 const tabs=[];
 let routes=[],failures=[];const fatal=[];page.on('pageerror',e=>fatal.push(String(e.message).slice(0,200)));
 for(const target of [...topRoutes,...tabs]){
  const shell=tabs.includes(target)?'Investments':target;
  try{
   await page.evaluate(t=>{location.hash=encodeURIComponent(t)},target);
   await main.locator('[data-finova-route="'+shell+'"]').waitFor({state:'attached',timeout:18000});
   await page.waitForTimeout(450);
   if(tabs.includes(target)){await main.locator('[data-finova-investment-tab="'+target+'"]').waitFor({state:'attached',timeout:12000});if(mode==='owner')await main.getByRole('region',{name:'Source-held investment sections'}).getByRole('heading',{name:target+' · Source review required'}).waitFor();}
   await main.getByText('Combined financial signals are held until source coverage and currency are verified.',{exact:false}).waitFor({timeout:10000});assert.equal(await main.getByText('No urgent items from cash, risk, and household engines right now.',{exact:false}).count(),0);const fatalBoundary=await main.getByText('We recovered from a page error',{exact:true}).count();
   if(fatalBoundary)throw Error('Page error boundary '+(await main.innerText()).slice(0,220));
   const marker=main.locator('[data-finova-route="'+shell+'"]');
   const text=(await marker.innerText()).trim();
   const headings=await marker.getByRole('heading').allTextContents();
   if(text.length<10)throw Error('Empty route');
   const geometry=await page.evaluate(()=>({width:innerWidth,doc:document.documentElement.scrollWidth,main:document.querySelector('#main-content').scrollWidth,client:document.querySelector('#main-content').clientWidth}));
   const brand=await page.getByRole('button',{name:'Finova dashboard'}).evaluate(el=>({w:el.clientWidth,sw:el.scrollWidth}));assert.ok(brand.sw<=brand.w+2,'Brand label is clipped');if(geometry.doc>geometry.width+2)throw Error('Document horizontal overflow '+JSON.stringify(geometry));
   if(geometry.main>geometry.client+4)failures.push({route:target,kind:'main_content_overflow',geometry});
   if(['Summary','Wealth Analytics'].includes(target)){assert.equal(await marker.getByText('N/A',{exact:true}).count()>=4,true);await marker.getByRole('button',{name:'Review source evidence'}).waitFor();}if(target==='Budgets'){const region=marker.getByRole('region',{name:'Smart budget allocation',exact:true});await region.waitFor();await region.getByLabel('Hypothetical net regular monthly income (SAR)',{exact:true}).fill('10000');await region.getByLabel('Scenario financial cycle start',{exact:true}).fill('2026-12-27');await region.getByRole('button',{name:'Read dated source commitments and protection'}).click();await region.getByText('Known dated unpaid or expected source lines in selected cycle:',{exact:false}).waitFor({timeout:10000});await region.getByLabel('Protected savings floor (SAR, within Savings bucket)',{exact:true}).fill('0');await region.getByLabel('Independent essential costs excluding listed source commitments (SAR)',{exact:true}).fill('0');await region.getByLabel('Reviewed source lines once;',{exact:false}).check();await region.getByRole('button',{name:'Preview allocation',exact:true}).click();const preview=region.getByRole('region',{name:'Allocation preview results'});await preview.waitFor({timeout:10000});assert.ok((await preview.innerText()).includes('Hypothetical monthly distribution · not approved'));await preview.screenshot({path:join(D,'visual-Budget-allocation-result-'+width+'.png')});}await main.evaluate(el=>{el.scrollTo({top:0});window.scrollTo(0,0);document.documentElement.scrollTop=0;});await page.waitForTimeout(150);await page.screenshot({path:join(D,'visual-'+target.replaceAll(' ','-')+'-'+width+'.png')});routes.push({target,shell,headings:headings.slice(0,3),geometry});console.log('PASS route',mode,width,target,headings[0]??text.slice(0,60));
  }catch(e){failures.push({route:target,kind:'route_failure',reason:String(e.message).slice(0,350)});console.log('FAIL route',mode,width,target,String(e.message).slice(0,200));}
 }
 if(fatal.length)failures.push({kind:'browser_uncaught',errors:fatal});results.push({mode,width,routes,failures,scopeReads,financialReads,writes,blockedOtherWrites,blocked});console.log('ROUTE RESULTS',mode,width,routes.length,JSON.stringify(failures));await page.close();continue;
 
}}await reset();assert.deepEqual(await baseline(),prior);const enabled=await q('select job from finova_job_preferences where user_id=$1 and enabled',[owner]);assert.equal(enabled.length,0);writeFileSync(join(D,'visual-ux-proof.json'),JSON.stringify({results,financialSnapshotUnchanged:true,allPausedAfterTest:true},null,2));console.log('AUDIT COMPLETE',results.map(x=>({mode:x.mode,width:x.width,passed:x.routes.length,failures:x.failures.length,attemptedFinancialWrites:x.writes})));
}finally{await browser.close();await db.close()}
