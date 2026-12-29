// TEST ONLY. Built real app routes with owner/member local auth and actual
// PGlite reviewed source/account data. No mocked financial response or writes.
import {PGlite} from '@electric-sql/pglite';import {chromium} from 'playwright';import assert from 'node:assert/strict';import {readFileSync,writeFileSync,existsSync,statSync} from 'node:fs';import {join,extname} from 'node:path';
const [D,dbDir,dist,repo]=process.argv.slice(2);if(!D||!dbDir||!dist||!repo)throw Error('Private case, copied actual DB, common frozen dist and checkout required');
const proof=JSON.parse(readFileSync(join(D,'threshold-sql-proof.json'),'utf8')),db=new PGlite(dbDir),owner=proof.owner,member=proof.member,base='http://127.0.0.1:5413',q=(s,a=[])=>db.query(s,a).then(x=>x.rows);
const reset=()=>db.exec('reset role'),role=async uid=>{await reset();await q("select set_config('app.uid',$1,false),set_config('request.jwt.claim.sub',$1,false)",[uid]);await db.exec('set role authenticated')};
const tables=['assets','liabilities','goals','transactions','investment_portfolios','investment_transactions','budgets','watchlist','settings','zakat_payments','price_alerts','commodity_holdings','planned_trades','investment_plan','portfolio_universe','status_change_log','execution_logs','recurring_transactions','budget_requests','sukuk_positions','sukuk_payout_schedules','sukuk_payout_events','corporate_action_events','investment_cost_lots','reconciliation_adjustments','reconciliation_audit_events','reconciliation_runs','rewards_accounts','rewards_transactions','rewards_tx_links','rewards_lots','net_worth_snapshots','broker_statement_snapshots','notifications','installments','installment_plans','financial_statements','holdings','accounts','budget_shared_transactions'];
await reset();
for(const t of tables.filter(t=>t!=='budget_shared_transactions')){await db.exec('create table if not exists public."'+t+'"(id uuid,user_id uuid);alter table public."'+t+'" enable row level security;grant select on public."'+t+'" to authenticated;drop policy if exists local_browser_own on public."'+t+'";create policy local_browser_own on public."'+t+'" for select to authenticated using(user_id=auth.uid());');}
await db.exec("alter table users enable row level security;grant select on users to authenticated;drop policy if exists local_ui_user on users;create policy local_ui_user on users for select to authenticated using(id=auth.uid());grant select on budget_shared_transactions to authenticated");

const baseline=()=>q("select jsonb_build_object('accounts',(select jsonb_agg(to_jsonb(x) order by id) from accounts x),'transactions',(select jsonb_agg(to_jsonb(x) order by id) from transactions x),'goals',(select jsonb_agg(to_jsonb(x) order by id) from goals x),'budgets',(select jsonb_agg(to_jsonb(x) order by id) from budgets x),'installments',(select jsonb_agg(to_jsonb(x) order by id) from installment_plans x)) s").then(x=>x[0].s);const prior=await baseline();const beforeLots=await q('select to_jsonb(x) r from public.investment_cost_lots x order by id');const beforeHoldings=await q('select to_jsonb(x) r from public.holdings x order by id');const beforeTrades=await q('select to_jsonb(x) r from public.investment_transactions x order by id');
const mime={'js':'application/javascript','css':'text/css','html':'text/html','svg':'image/svg+xml','json':'application/json','png':'image/png','woff2':'font/woff2'};const jwt=p=>Buffer.from(JSON.stringify(p)).toString('base64url');
const browser=await chromium.launch({executablePath:'/tmp/chromium',headless:true,args:['--no-sandbox','--disable-dev-shm-usage']});
const results=[];
try{for(const [mode,uid] of [['owner',owner],['member',member]]){await role(uid);const user={id:uid,aud:'authenticated',role:'authenticated',email:'local-uat@localhost.invalid',email_confirmed_at:'2026-12-24T00:00:00Z',app_metadata:{provider:'email',providers:['email']},user_metadata:{},created_at:'2026-12-24T00:00:00Z'},exp=Math.floor(Date.now()/1000)+3600,token=jwt({alg:'HS256',typ:'JWT'})+'.'+jwt({sub:uid,aud:'authenticated',role:'authenticated',exp})+'.localtest';
for(const width of [320,390,1024,1280]){
 const page=await browser.newPage({viewport:{width,height:900}});let scopeReads=0,writes=0,blocked=0,financialReads=0,blockedOtherWrites=0;
 await page.route('**/*',async route=>{const req=route.request(),url=new URL(req.url()),path=url.pathname;if(url.origin!==base){blocked++;return route.abort()}const json=(body,status=200)=>route.fulfill({status,contentType:'application/json',body:JSON.stringify(body)});
 try{
 if(path.startsWith('/auth/v1/token'))return json({access_token:token,token_type:'bearer',expires_in:3600,expires_at:exp,refresh_token:'local-refresh',user});
 if(path==='/auth/v1/user')return json(user);
 if(path==='/rest/v1/rpc/ensure_own_user_profile')return json((await q('select * from users where id=auth.uid()'))[0]);
 if(path==='/rest/v1/rpc/get_shared_accounts_for_me')return json(await q('select * from public.get_shared_accounts_for_me()'));
 if(path==='/rest/v1/rpc/get_shared_budget_consumed_for_me'){const v=req.postDataJSON()??{};return json(await q('select * from public.get_shared_budget_consumed_for_me($1,$2,$3,$4)',[v.p_year??null,v.p_month??null,v.p_range_start??null,v.p_range_end??null]));}
 const sourceRpcs=['read_my_current_ca_reviews','read_my_finova_ca_source_successors','read_my_finova_ca_fraction_authorities','read_my_finova_scheduled_jobs','read_my_finova_threshold_alerts','refresh_my_finova_threshold_alerts','read_source_native_recovery','read_source_wallet_cache_audit','read_source_wallet_route_reviews','read_my_complete_source_wallet_ledger'];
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
 await goto('Dashboard');await page.locator('input[type=email]').fill('local-uat@localhost.invalid',{timeout:90000});await page.locator('input[type=password]').fill('local-uat-only');await page.getByRole('button',{name:'Log In',exact:true}).click();
 const api=async name=>page.evaluate(async({base,token,name})=>{const r=await fetch(base+'/rest/v1/rpc/'+name,{method:'POST',headers:{Authorization:'Bearer '+token,'Content-Type':'application/json'},body:'{}'});return {status:r.status,body:await r.json()}},{base,token,name});

await page.getByRole('main',{name:'Main content'}).waitFor({timeout:90000});
const report={mode,width,nav:{},pages:[]};
const visibleMenu=page.getByRole('button',{name:'Open navigation menu'});
if(await visibleMenu.isVisible()){
 await visibleMenu.click();const menu=page.locator('#mobile-navigation-menu');await menu.waitFor();
 const initial=await page.evaluate(()=>document.activeElement?.getAttribute('aria-label'));
 await page.keyboard.press('Shift+Tab');const insideShift=await page.evaluate(()=>!!document.activeElement?.closest('#mobile-navigation-menu'));await page.keyboard.press('Tab');const wrapsForward=await page.evaluate(()=>document.activeElement?.getAttribute('aria-label')==='Close navigation menu');const modal=await menu.getAttribute('aria-modal');const mainInert=await page.locator('main#main-content').evaluate(el=>el.inert);
 report.nav={initial,insideShift,wrapsForward,modal,mainInert,escCloses:false,escReturnsFocus:false};
 // Re-focus close before testing Escape behavior; no action mutation.
 await page.getByRole('button',{name:'Close navigation menu'}).focus();await page.keyboard.press('Escape');
 await menu.waitFor({state:'detached'});await page.waitForFunction(()=>document.activeElement?.getAttribute('aria-label')==='Open navigation menu');report.nav.escCloses=await menu.count()===0;report.nav.escReturnsFocus=await visibleMenu.evaluate(el=>el===document.activeElement);report.nav.mainInertRestored=!(await page.locator('main#main-content').evaluate(el=>el.inert));
}else{
 const group=page.getByRole('navigation',{name:'Main navigation'}).getByRole('button',{name:'Management'});await group.click();report.nav.dropdownOpen=await group.getAttribute('aria-expanded');await page.keyboard.press('Tab');report.nav.dropdownItemFocused=await page.evaluate(()=>document.activeElement?.hasAttribute('data-nav-link'));await page.keyboard.press('Escape');report.nav.escapeCloses=await group.getAttribute('aria-expanded')==='false';report.nav.escapeReturnsFocus=await group.evaluate(el=>el===document.activeElement);if(await group.getAttribute('aria-expanded')==='true')await group.click();
 const header=await page.evaluate(()=>{const h=document.querySelector('header');const a=[...h.querySelectorAll('button')].filter(x=>x.getClientRects().length>0).map(x=>({label:x.innerText||x.getAttribute('aria-label')||x.title,rect:x.getBoundingClientRect()}));return {scrollWidth:h.scrollWidth,clientWidth:h.clientWidth,offscreen:a.filter(x=>x.rect.right>innerWidth+1||x.rect.left<0).map(x=>x.label)};});report.nav.header=header;
}
const destinations=[['Overview','Dashboard'],['Overview','Summary'],['Management','Accounts'],['Management','Transactions'],['Management','Budgets'],['Management','Goals'],['Strategy','Investments'],['System','Settings']];
for(const [group,name] of destinations){
 try{
  if(await visibleMenu.isVisible()){await visibleMenu.click();await page.locator('#mobile-navigation-menu button[data-nav-link]').filter({hasText:new RegExp('^'+name+'$')}).click();}
  else {const nav=page.getByRole('navigation',{name:'Main navigation'});await nav.getByRole('button',{name:group,exact:true}).click();await nav.getByRole('button',{name,exact:true}).click();}
  await page.waitForURL(url=>decodeURIComponent(url.hash.slice(1))===name,{timeout:15000});
  await page.getByRole('main',{name:'Main content'}).waitFor();
  await page.waitForTimeout(350);
  const dim=await page.evaluate(()=>{
   const m=document.querySelector('main');const wr=m.firstElementChild;const visible=e=>!!e.getClientRects().length&&getComputedStyle(e).visibility!=='hidden'&&(!e.closest('details:not([open])')||!!e.closest('summary'));
   const scrollable=e=>{for(let p=e.parentElement;p&&p!==m;p=p.parentElement){const c=getComputedStyle(p);if(['auto','scroll'].includes(c.overflowX)&&p.scrollWidth>p.clientWidth+1)return true;}return false;};
   const off=[...m.querySelectorAll('button,input,select,textarea,a,[role=button]')].filter(e=>visible(e)&&!scrollable(e)&&!e.closest('[aria-hidden=true]')).map(e=>({label:(e.getAttribute('aria-label')||e.title||e.innerText||e.placeholder||e.getAttribute('name')||e.tagName).trim().slice(0,90),rect:e.getBoundingClientRect()})).filter(x=>x.rect.width&&x.rect.right>innerWidth+1).slice(0,20).map(x=>({label:x.label,right:Math.round(x.rect.right)}));
   const tables=[...m.querySelectorAll('table')].filter(visible).map(e=>({width:Math.round(e.getBoundingClientRect().width),scrollable:scrollable(e)}));
   const unnamed=[...m.querySelectorAll('button,input,select,textarea')].filter(e=>visible(e)&&!e.closest('[aria-hidden=true]')&&!e.getAttribute('aria-label')&&!e.getAttribute('aria-labelledby')&&!e.title&&!e.innerText?.trim()&&!e.labels?.length&&!e.closest('label')&&e.getAttribute('type')!=='hidden').slice(0,20).map(e=>({tag:e.tagName,label:e.placeholder||e.getAttribute('type')||'no title',className:e.className,context:(e.parentElement?.innerText||'').slice(0,120)}));
   return {mainWidth:m.clientWidth,mainScroll:m.scrollWidth,contentWidth:wr.clientWidth,contentScroll:wr.scrollWidth,bodyWidth:document.documentElement.clientWidth,bodyScroll:document.documentElement.scrollWidth,heading:[...m.querySelectorAll('h1,h2')].filter(visible).slice(0,2).map(e=>e.innerText),offscreen:off,tables,unnamed};
  });
  const extra={};
  if(name==='Accounts'){
   const transfer=page.getByRole('button',{name:'Transfer now',exact:true});extra.transferFits=await transfer.evaluate(el=>{const r=el.getBoundingClientRect();return r.left>=0&&r.right<=innerWidth+1;});
   if(mode==='owner')extra.labelEmail=await page.getByLabel('User email',{exact:true}).count()===1;
   await transfer.click();const form=page.getByRole('dialog',{name:'Transfer Between Accounts'});await form.waitFor({timeout:15000});extra.transferForm=await form.locator('[role=document]').evaluate(el=>{const r=el.getBoundingClientRect();const controls=[...el.querySelectorAll('input,select')];return {fits:r.left>=0&&r.right<=innerWidth+1&&controls.every(c=>{const b=c.getBoundingClientRect();return !b.width||b.left>=0&&b.right<=innerWidth+1}),fields:controls.length};});await page.keyboard.press('Escape');await form.waitFor({state:'detached'});
  }
  if(name==='Transactions'&&mode==='owner'){
   const btn=page.getByRole('button',{name:'Add Transaction',exact:true});if(await btn.isVisible()){await btn.click();const form=page.getByRole('dialog',{name:'Add Transaction'});await form.waitFor({timeout:15000});extra.transactionForm=await form.locator('[role=document]').evaluate(el=>{const r=el.getBoundingClientRect();const controls=[...el.querySelectorAll('input,select,textarea')];return {fits:r.left>=0&&r.right<=innerWidth+1&&controls.every(c=>{const b=c.getBoundingClientRect();return !b.width||b.left>=0&&b.right<=innerWidth+1}),fields:controls.length};});await page.keyboard.press('Escape');await form.waitFor({state:'detached'});}
  }
  report.pages.push({name,...dim,...extra,navClosed:await page.locator('#mobile-navigation-menu').count()===0});
 }catch(e){report.pages.push({name,error:String(e).slice(0,400)});break;}
}
assert.equal(writes,0);report.writes=writes;report.blockedOtherWrites=blockedOtherWrites;assert.equal(report.pages.length,destinations.length);assert.ok(report.pages.every(p=>!p.error&&p.navClosed&&p.offscreen.length===0));const accounts=report.pages.find(p=>p.name==='Accounts');assert.equal(accounts.transferFits,true);assert.equal(accounts.transferForm.fits,true);if(mode==='owner'){assert.equal(accounts.labelEmail,true);assert.equal(report.pages.find(p=>p.name==='Transactions').transactionForm.fits,true);}if(width<1024){assert.equal(report.nav.initial,'Close navigation menu');assert.equal(report.nav.insideShift,true);assert.equal(report.nav.wrapsForward,true);assert.equal(report.nav.mainInert,true);assert.equal(report.nav.mainInertRestored,true);assert.equal(report.nav.modal,'true');assert.equal(report.nav.escCloses,true);assert.equal(report.nav.escReturnsFocus,true);}else{assert.equal(report.nav.dropdownItemFocused,true);assert.equal(report.nav.escapeCloses,true);assert.equal(report.nav.escapeReturnsFocus,true);assert.deepEqual(report.nav.header.offscreen,[]);}results.push(report);console.log(JSON.stringify(report));await page.close();
}}await reset();assert.deepEqual(await baseline(),prior);assert.deepEqual(await q('select to_jsonb(x) r from public.investment_cost_lots x order by id'),beforeLots);assert.deepEqual(await q('select to_jsonb(x) r from public.holdings x order by id'),beforeHoldings);assert.deepEqual(await q('select to_jsonb(x) r from public.investment_transactions x order by id'),beforeTrades);writeFileSync(join(D,'responsive-review.json'),JSON.stringify({results,financialSnapshotsUnchanged:true,syntheticOnly:true},null,2));
}finally{await browser.close();await db.close()}
