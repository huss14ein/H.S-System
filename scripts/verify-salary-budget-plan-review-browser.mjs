import {PGlite} from '@electric-sql/pglite';import {chromium} from 'playwright';import {existsSync,statSync} from 'node:fs';import {join,extname} from 'node:path';import assert from 'node:assert/strict';import {readFileSync} from 'node:fs';import {randomUUID} from 'node:crypto';const db=new PGlite(),u=randomUUID(),member=randomUUID(),account=randomUUID(),from=randomUUID(),to=randomUUID(),goal=randomUUID(),t1=randomUUID(),t2=randomUUID(),q=(s,a=[])=>db.query(s,a),one=async(s,a=[])=>Object.values((await q(s,a)).rows[0])[0];const role=async id=>{await db.exec('reset role');await q("select set_config('app.uid',$1,false)",[id]);await db.exec('set role authenticated');};const reset=()=>db.exec('reset role');
try{
await db.exec(`create role anon;create role authenticated;create role service_role;create schema auth;create table auth.users(id uuid primary key);create function auth.uid() returns uuid language sql stable as $$select nullif(current_setting('app.uid',true),'')::uuid$$;create table users(id uuid primary key,approved boolean,signup_rejected boolean,role text);create table accounts(id uuid primary key,user_id uuid,type text,currency text,owner text,balance numeric,name text);create table settings(id uuid primary key,user_id uuid,month_start_day int,budget_threshold numeric);create table budgets(id uuid primary key,user_id uuid,category text,year int,month int,period text,"limit" numeric,tier text,goal_id uuid,destination_account_id uuid);create table goals(id uuid primary key,user_id uuid,name text,target_amount numeric,current_amount numeric,deadline date);create table transactions(id uuid primary key,user_id uuid,"accountId" uuid,date date,amount numeric,type text,category text,budget_category text,"budgetCategory" text,status text,note text,currency text);create table budget_shares(owner_user_id uuid,shared_with_user_id uuid);create table period_locks(user_id uuid,year_month text);create table installment_plans(id uuid primary key,user_id uuid,status text,currency text,metadata jsonb);create table installments(id uuid primary key,plan_id uuid,due_date date,amount_minor text,status text,metadata jsonb);create table budget_shared_transactions(id uuid,owner_user_id uuid,contributor_user_id uuid,source_transaction_id uuid,budget_category text,amount numeric,status text,transaction_date date,created_at timestamptz);create table recurring_transactions(id uuid,user_id uuid,type text,category text);create table subscriptions(id uuid,user_id uuid,status text);create table recovered_recurring_bill_versions(id uuid,user_id uuid);create table recovered_recurring_bill_receipts(id uuid,user_id uuid);
create table synthetic_source_evidence(user_id uuid,kind text,proof jsonb);
create function read_my_complete_bank_economic_reconciliations() returns jsonb language sql stable security definer set search_path=public,auth,pg_catalog as $$select coalesce(jsonb_agg(proof),'[]') from synthetic_source_evidence where user_id=auth.uid() and kind='bank'$$;create function read_my_recovered_card_issuer_ledgers() returns jsonb language sql stable security definer set search_path=public,auth,pg_catalog as $$select coalesce(jsonb_agg(proof),'[]') from synthetic_source_evidence where user_id=auth.uid() and kind='card'$$;create function read_my_bnpl_lifecycle() returns jsonb language sql stable security definer set search_path=public,auth,pg_catalog as $$select '[]'::jsonb$$;create function read_my_recurring_bill_month(date) returns jsonb language sql stable security definer set search_path='' as $$select '[]'::jsonb$$;`);
await q("insert into auth.users values($1),($2)",[u,member]);await q("insert into users values($1,true,false,'Admin'),($2,true,false,'Restricted')",[u,member]);
await db.exec(readFileSync('supabase/test-only/finova_scheduled_job_controls.sql','utf8'));await db.exec(readFileSync('supabase/test-only/finova_source_threshold_alerts.sql','utf8'));await db.exec(readFileSync('supabase/test-only/finova_budget_reallocation.sql','utf8'));
await db.exec(readFileSync('supabase/test-only/finova_salary_budget_plan_review.sql','utf8'));
const item=(key,kind,major)=>({key,label:key,kind,minor:major*100});
// Entirely invented regression fixture; not copied from any owner plan or financial record.
const plan={referenceCash:{minor:2345678,asOf:'2026-12-22',basis:'owner_accepted_recorded_balance',unpostedMovements:true},year:2027,monthStartDay:28,salaryMinor:1234567,salaryProvisional:true,planningSarPerUsdHundredths:371,items:[
 ...[['Groceries & Supermarket',137],['Utilities',269],['Transportation',381],['Personal',457],['Dining & Entertainment',593],['Learning Materials',67],['Household Support',79]].map(([k,v])=>item(k,'monthly_living',v)),
 ...[['Shopping',997],['Health',613],['Home Maintenance',431],['Annual Vacation',317]].map(([k,v])=>item(k,'annual_envelope',v)),
 {...item('Housing Rent','annual_envelope',2227),dues:[{date:'2027-02-15',minor:111350,basis:'planning_checkpoint',flexibilityNote:'Synthetic timing checkpoint; contractual date not asserted.'},{date:'2027-08-15',minor:111350,basis:'planning_checkpoint',flexibilityNote:'Synthetic timing checkpoint; contractual date not asserted.'}]},
 {...item('Annual License','annual_envelope',1231),dues:[{date:'2027-05-10',minor:123100,basis:'owner_readiness'}],provisional:true},
 {...item('Annual Service','annual_envelope',97),dues:[{date:'2027-09-15',minor:9700,basis:'owner_readiness'}],provisional:true},
 item('Project Reserve','protected_savings',877),item('Long-term Reserve','retirement',233),item('Emergency Reserve','emergency_reserve',347)
],investments:[{key:'fixture-a',label:'Synthetic contribution A',minorUsd:1234},{key:'fixture-b',label:'Synthetic contribution B',minorUsd:5678}]};
await q('insert into finova_salary_budget_plan_review (user_id,fiscal_year,plan) values($1,2027,$2::jsonb)',[u,JSON.stringify(plan)]);
await role(u);assert.equal((await one('select read_my_salary_budget_plan_review(2027)')).plan.items.length,17);
await role(member);await assert.rejects(q('select read_my_salary_budget_plan_review(2027)'),/Owner-only/);
await assert.rejects(q('select * from finova_salary_budget_plan_review'),/permission denied/);
await reset();await db.exec('set role anon');await assert.rejects(q('select read_my_salary_budget_plan_review(2027)'),/permission denied/);await reset();
const today=await one("select timezone('Asia/Riyadh',now())::date::text"),mo=await one("select (case when $1::date<finova_threshold_month_start($1::date,28) then finova_threshold_month_start((date_trunc('month',$1::date)-interval '1 month')::date,28) else finova_threshold_month_start($1::date,28) end)::text",[today]),y=+mo.slice(0,4),m=+mo.slice(5,7);await q("insert into accounts values($1,$2,'Checking','SAR',null,1000,'Synthetic Bank')",[account,u]);await q("insert into settings values($1,$2,28,90)",[randomUUID(),u]);await q("insert into synthetic_source_evidence values($1,'bank',$2::jsonb)",[u,JSON.stringify({account_id:account,status:'complete_source_account_economic_ledger',issuer_start:y+'-01-01',owner_cutoff:today,classification_open:false})]);
for(let i=1;i<=12;i++){await q("insert into budgets values($1,$2,'Entertainment',$3,$4,'monthly',1000,'Optional',null,null),($5,$2,'Groceries',$3,$4,'monthly',100,'Core',null,null),($6,$2,'House savings',$3,$4,'monthly',877,'Optional',$7,null)",[i===m?from:randomUUID(),u,y,i,i===m?to:randomUUID(),randomUUID(),goal]);}
await q("insert into transactions values($1,$2,$3,$4::date,-200,'expense','Entertainment','Entertainment',null,'Approved',null,'SAR'),($5,$2,$3,$4::date,-150,'expense','Groceries','Groceries',null,'Approved',null,'SAR')",[t1,u,account,today,t2]);
const usd=randomUUID();await q("insert into accounts values($1,$2,'Checking','USD',null,100,'Synthetic USD account')",[usd,u]);await q("insert into transactions values($1,$2,$3,$4::date,-10,'expense','Groceries','Groceries',null,'Approved',null,'USD')",[randomUUID(),u,usd,today]);
await db.exec('alter table transactions add column transfer_group_id uuid, add column "transferGroupId" uuid; create table third_party_reimbursement_claims(user_id uuid,transaction_id uuid,reversed_at timestamptz);');
await db.exec(readFileSync('supabase/test-only/finova_education_reimbursements.sql','utf8'));
const ei=randomUUID(),er=randomUUID(),ec=randomUUID(),erc=randomUUID(),h=n=>n.toString(16).padStart(64,'0');
await q("insert into transactions(id,user_id,\"accountId\",date,amount,type,category,budget_category,\"budgetCategory\",status,note,currency) values($1,$2,$3,'2026-10-01',-731.25,'expense','Education','Education',null,'Approved',null,'SAR'),($4,$2,$3,'2026-10-03',842.39,'income','Education Allowance',null,null,'Approved',null,'SAR')",[ei,u,account,er]);
await role(u);
await q('select record_my_education_invoice($1,$2,$3,$4,$5,$6,$7,$8)',[ec,ei,h(1),73125,73125,'2026-10-01','2026-10-10',true]);
await q('select record_my_education_service_period($1,$2,$3,$4,$5)',[ec,'2026-10-28','2026-11-27',h(31),true]);
await q('select record_my_education_receipt($1,$2,$3,$4,$5,$6::jsonb,$7,$8,$9)',[erc,er,h(2),84239,'2026-10-03',JSON.stringify([{invoice_id:ec,amount_minor:73125,proof_hash:h(3)}]),11114,h(4),true]);
await reset();
await db.exec(readFileSync('supabase/test-only/finova_earmarked_commitment_review.sql','utf8'));
const earmark={needs:[{id:'Housing Rent',requiredMinor:111350,readyBy:'2027-02-15',flexibilityNote:'Test readiness checkpoint only.'},{id:'Annual License',requiredMinor:123100,readyBy:'2027-05-10'}],
 assets:[{assetId:'cash-fixture',basis:'cash',observedMinor:100333,spendableMinor:100333,observedOn:today},{assetId:'investment-fixture',basis:'investment',observedMinor:90123,spendableMinor:0,observedOn:today}],
 allocations:[{id:'rent-a',commitmentId:'Housing Rent',assetId:'investment-fixture',principalMinor:111350,currentMinor:90123,cashAvailableMinor:0,asOf:today,sourceId:'synthetic-rent-source'},{id:'fee-a',commitmentId:'Annual License',assetId:'cash-fixture',principalMinor:100333,currentMinor:100333,cashAvailableMinor:100333,asOf:today,sourceId:'synthetic-fee-source'}]};
await q('insert into finova_earmarked_commitment_reviews(user_id,fiscal_year,as_of,review,source_digest) values($1,2027,$2,$3::jsonb,$4)',[u,today,JSON.stringify(earmark),h(9)]);
await role(u);assert.equal((await one('select read_my_earmarked_commitment_review(2027)')).new_asset,false);
await role(member);await assert.rejects(q('select read_my_earmarked_commitment_review(2027)'),/Approved owner/);
await reset();
const fingerprint=()=>one("select jsonb_build_object('accounts',(select jsonb_agg(to_jsonb(x) order by id) from accounts x),'transactions',(select jsonb_agg(to_jsonb(x) order by id) from transactions x),'goals',(select jsonb_agg(to_jsonb(x) order by id) from goals x),'protected',(select jsonb_agg(to_jsonb(x) order by id) from budgets x where category='House savings'))");
const tables=['assets','liabilities','goals','transactions','investment_portfolios','investment_transactions','budgets','watchlist','settings','zakat_payments','price_alerts','commodity_holdings','planned_trades','investment_plan','portfolio_universe','status_change_log','execution_logs','recurring_transactions','budget_requests','sukuk_positions','sukuk_payout_schedules','sukuk_payout_events','corporate_action_events','investment_cost_lots','reconciliation_adjustments','reconciliation_audit_events','reconciliation_runs','rewards_accounts','rewards_transactions','rewards_tx_links','rewards_lots','net_worth_snapshots','broker_statement_snapshots','notifications','installment_plans','financial_statements','holdings','accounts','budget_shared_transactions','budget_shares','categories','permissions','period_locks','subscriptions'];
await reset();for(const t of tables.filter(t=>!['budget_shared_transactions','budget_shares'].includes(t))){await db.exec('create table if not exists public."'+t+'"(id uuid,user_id uuid);alter table public."'+t+'" enable row level security;grant select on public."'+t+'" to authenticated;create policy local_scope on public."'+t+'" for select to authenticated using(user_id=auth.uid());');}
await db.exec('alter table users enable row level security;grant select on users to authenticated;create policy local_user on users for select to authenticated using(id=auth.uid());grant select on budget_shared_transactions,budget_shares to authenticated;alter table budget_shared_transactions enable row level security;create policy local_bst on budget_shared_transactions for select to authenticated using(owner_user_id=auth.uid() or contributor_user_id=auth.uid());alter table budget_shares enable row level security;create policy local_bs on budget_shares for select to authenticated using(owner_user_id=auth.uid() or shared_with_user_id=auth.uid());');
await db.exec(readFileSync('supabase/test-only/finova_salary_budget_plan_activation.sql','utf8'));await db.exec(readFileSync('supabase/test-only/finova_earmarked_funding_intents.sql','utf8'));
const stageMode=process.env.FINOVA_PHASE3_STAGE==='1';
const releaseMode=process.env.FINOVA_PHASE3_RELEASE==='1';
const closeMode=process.env.FINOVA_PHASE3_CLOSE==='1';
const purchaseMode=process.env.FINOVA_PHASE3_PURCHASE==='1';if(purchaseMode&&!releaseMode)await db.exec(readFileSync('supabase/test-only/finova_salary_purchase_decision_evidence.sql','utf8'));
if(closeMode){await db.exec('alter table public.investment_transactions add column if not exists date date');if(!releaseMode)await db.exec(readFileSync('supabase/test-only/finova_fiscal_period_closing.sql','utf8'));}
if(stageMode){
 if(!releaseMode)await db.exec(readFileSync('supabase/test-only/finova_salary_budget_plan_stage.sql','utf8'));
 await q('delete from finova_salary_budget_plan_review where user_id=$1 and fiscal_year=2027',[u]);
 // These are synthetic rejected historic rows, not actual spending or actual owner data.
 await q("insert into transactions(id,user_id,\"accountId\",date,amount,type,category,budget_category,status,note,currency) select gen_random_uuid(),$1,$2,'2001-01-01',-1,'expense','Fixture','Fixture','Rejected',null,'SAR' from generate_series(1,1101)",[u,account]);
}
const attributionOnly=process.env.FINOVA_ANNUAL_ATTRIBUTION_ONLY==='1';
const attributionMode=attributionOnly||process.env.FINOVA_PHASE3_ATTRIBUTION==='1',attributionTx=randomUUID(),attributionBudget=randomUUID();
if(attributionMode){
 if(releaseMode){await db.exec(readFileSync('supabase/releases/20261230-phase3/001.sql','utf8'));console.log('PASS atomic schema release with base hash guard in isolated fixture');}else await db.exec(readFileSync('supabase/test-only/finova_annual_budget_attribution.sql','utf8'));
 await q("insert into budgets values($1,$2,'Fixture Annual Travel',2022,12,'yearly',1000,'Optional',null,null)",[attributionBudget,u]);
 await q("insert into transactions(id,user_id,\"accountId\",date,amount,type,category,budget_category,status,note,currency) values($1,$2,$3,'2022-12-30',-43.21,'expense','Fixture Annual Travel','Fixture Annual Travel','Approved',null,'SAR')",[attributionTx,u,account]);
}
const expectedOwnerTx=Number(await one('select count(*) from transactions where user_id=$1',[u]));
const immutable=await fingerprint();const base=process.argv[2]??'http://127.0.0.1:5421',dist=process.argv[3]??'dist-budget-policy',mime={js:'application/javascript',css:'text/css',html:'text/html',svg:'image/svg+xml',json:'application/json',png:'image/png',woff2:'font/woff2'},jwt=p=>Buffer.from(JSON.stringify(p)).toString('base64url');
const browser=await chromium.launch({executablePath:process.env.FINOVA_CHROMIUM||'/usr/bin/chromium',headless:true,args:['--no-sandbox','--disable-dev-shm-usage']});let writes=0,scopeReads=0,previewCalls=0,applyCalls=0,planActivations=0,intentWrites=0,planStages=0;let queue=Promise.resolve();
try{
for(const [mode,id,width] of (attributionOnly?[['owner',u,390],['owner',u,1280],['member',member,390],['member',member,1280]]:[['owner',u,390],['owner',u,1280],['member',member,390],['member',member,1280],['active-owner',u,390],['active-owner',u,1280]])){
if(mode==='active-owner'&&width===390){
 await reset();const currentFY=Number(today.slice(0,4))+(today.slice(5)>='12-28'?1:0);
 if(currentFY!==2027){const current={...plan,year:currentFY,items:plan.items.map(({dues,...i})=>i)};await q('insert into finova_salary_budget_plan_review(user_id,fiscal_year,plan) values($1,$2,$3::jsonb)',[u,currentFY,JSON.stringify(current)]);await role(u);const p=await one('select read_my_salary_budget_plan_review($1)',[currentFY]);await q('select activate_my_salary_budget_plan_review($1,$2,true)',[currentFY,p.plan_digest]);await reset();}
}
const page=await browser.newPage({viewport:{width,height:900}});const user={id,aud:'authenticated',role:'authenticated',email:'local-budget@localhost.invalid',email_confirmed_at:'2026-12-24T00:00:00Z',app_metadata:{provider:'email'},user_metadata:{},created_at:'2026-12-24T00:00:00Z'},exp=Math.floor(Date.now()/1000)+3600,token=jwt({alg:'HS256',typ:'JWT'})+'.'+jwt({sub:id,aud:'authenticated',role:'authenticated',exp,aal:'aal1'})+'.c3ludGhldGlj';
await page.route('**/*',route=>{const req=route.request(),url=new URL(req.url()),path=url.pathname;if(url.origin!==base)return route.abort();const json=(b,status=200)=>route.fulfill({status,contentType:'application/json',body:JSON.stringify(b)});if(!path.startsWith('/auth/')&&!path.startsWith('/rest/')&&!path.startsWith('/functions/')){const f0=join(dist,decodeURIComponent(path)),f=existsSync(f0)&&statSync(f0).isFile()?f0:join(dist,'index.html');return route.fulfill({status:200,contentType:mime[extname(f).slice(1)]||'application/octet-stream',body:readFileSync(f)});}
const job=queue.then(async()=>{await role(id);try{
 if(path.startsWith('/auth/v1/token'))return json({access_token:token,token_type:'bearer',expires_in:3600,expires_at:exp,refresh_token:'local-refresh',user});if(path==='/auth/v1/user')return json(user);
 if(path==='/rest/v1/rpc/ensure_own_user_profile')return json((await q('select * from users')).rows[0]);if(path.startsWith('/rest/v1/rpc/')){const name=path.split('/').at(-1),v=req.postDataJSON()??{};
  if(name==='read_my_annual_budget_attributions'&&attributionMode)return json(await one('select read_my_annual_budget_attributions()'));
  if(name==='change_my_annual_budget_attribution'&&attributionMode)return json(await one('select change_my_annual_budget_attribution($1,$2,$3,$4,$5,$6,$7,$8)',[v.p_transaction,v.p_budget,v.p_date,v.p_minor,v.p_revision,v.p_action,v.p_reason,v.p_confirmed]));
  if(name==='read_my_fiscal_closes'&&closeMode)return json(await one('select read_my_fiscal_closes()'));
  if(name==='change_my_fiscal_close'&&closeMode)return json(await one('select change_my_fiscal_close($1,$2,$3,$4,$5,$6,$7,$8)',[v.y,v.k,v.n,v.action_n,v.expected_revision,v.confirmed,v.source_reference,v.reason_n]));
  if(name==='read_my_earmarked_commitment_review')return json(await one('select read_my_earmarked_commitment_review($1)',[v.p_year]));
  if(name==='read_my_earmarked_funding_intents')return json(await one('select read_my_earmarked_funding_intents($1)',[v.p_year]));
  if(name==='record_my_earmarked_funding_intent'){intentWrites++;return json(await one('select record_my_earmarked_funding_intent($1,$2,$3,$4,$5,$6,$7)',[v.p_id,v.p_year,v.p_digest,v.p_commitment,v.p_account,v.p_minor,v.p_confirmed]));}
  if(name==='cancel_my_earmarked_funding_intent')return json(await one('select cancel_my_earmarked_funding_intent($1,$2)',[v.p_id,v.p_confirmed]));
  if(name==='read_my_education_reimbursement_evidence')return json(await one('select read_my_education_reimbursement_evidence()'));
  if(name==='read_my_active_salary_policy_status')return json(await one('select read_my_active_salary_policy_status()'));
  if(name==='read_my_salary_budget_category_policy')return json(await one('select read_my_salary_budget_category_policy($1)',[v.p_date]));
  if(name==='read_my_active_salary_budget_scope')return json(await one('select read_my_active_salary_budget_scope($1)',[v.p_date]));
  if(name==='stage_my_salary_budget_plan_review'){planStages++;return json(await one('select stage_my_salary_budget_plan_review($1::jsonb,$2)',[JSON.stringify(v.p_plan),v.p_confirmed]));}
  if(name==='activate_my_salary_budget_plan_review'){planActivations++;return json(await one('select activate_my_salary_budget_plan_review($1,$2,$3)',[v.p_year,v.p_digest,v.p_confirmed]));}
  if(name==='read_my_salary_budget_plan_review'){scopeReads++;return json(await one('select read_my_salary_budget_plan_review($1)',[v.p_year]));}
  if(name==='read_my_cross_refund_hold')return json({held:false,categories:[]}); // synthetic fixture has no cross-scope refund
  if(name==='read_source_native_recovery')return json({message:'Independent cash source unavailable in this synthetic budget fixture'},403);
  if(name==='read_my_budget_reallocation_scope'||name==='read_my_budget_reallocation_audit'){scopeReads++;return json(await one('select public.'+name+'()'));}
  if(name==='preview_my_budget_reallocation'){previewCalls++;return json(await one('select public.preview_my_budget_reallocation($1,$2,$3)',[v.p_from,v.p_to,v.p_minor]));}
  if(name==='apply_my_budget_reallocation'){applyCalls++;return json(await one('select public.apply_my_budget_reallocation($1,$2,$3,$4,$5,$6)',[v.p_id,v.p_from,v.p_to,v.p_minor,v.p_digest,v.p_confirm]));}
  return json([]);
 }
 if(path==='/rest/v1/installments'){await reset();const list=(await q('select i.*,jsonb_build_object(\'currency\',p.currency,\'metadata\',p.metadata,\'user_id\',p.user_id) installment_plans from installments i join installment_plans p on p.id=i.plan_id where p.user_id=$1',[id])).rows;return json(list);}
 if(path.startsWith('/rest/v1/')){if(!['GET','HEAD'].includes(req.method())){writes++;return json({message:'Read-only financial fixture'},403);}const tbl=path.split('/').at(-1);if(![...tables,'users'].includes(tbl))return json([]);let rows=(await q('select * from public."'+tbl+'"')).rows;const filter=url.searchParams.get('id');if(filter?.startsWith('eq.'))rows=rows.filter(r=>r.id===filter.slice(3));const approved=url.searchParams.get('approved');if(approved?.startsWith('eq.'))rows=rows.filter(r=>String(r.approved)===approved.slice(3));if(req.method()==='HEAD')return route.fulfill({status:200,headers:{'content-range':rows.length?'0-'+(rows.length-1)+'/'+rows.length:'*/0'},body:''});
 if(url.searchParams.get('order')?.startsWith('id.'))rows.sort((a,b)=>String(a.id).localeCompare(String(b.id)));
 if(url.searchParams.has('offset')||url.searchParams.has('limit')){const total=rows.length,offset=Number(url.searchParams.get('offset')??0),limit=Number(url.searchParams.get('limit')??total),slice=rows.slice(offset,offset+limit);return route.fulfill({status:200,contentType:'application/json',headers:{'content-range':slice.length?offset+'-'+(offset+slice.length-1)+'/'+total:'*/'+total},body:JSON.stringify(slice)});}
 return json(req.headers().accept?.includes('application/vnd.pgrst.object')?rows[0]??null:rows);}
 return json({},403);
 }catch(e){return json({message:e.message,code:'P0001'},403);}});queue=job.catch(()=>{});return job;
});
await page.goto(base+'/#Budgets',{waitUntil:'domcontentloaded'});await page.locator('input[type=email]').fill('local-budget@localhost.invalid',{timeout:60000});await page.locator('input[type=password]').fill('local-only');await page.getByRole('button',{name:'Log In',exact:true}).click();
const panel=page.getByRole('region',{name:'Salary-cycle plan review',exact:true});
try{
 if(mode==='owner'){
  await panel.waitFor({timeout:60000});
  await panel.getByLabel('Financial year',{exact:true}).selectOption('2027');
  if(attributionMode&&(width===390||attributionOnly)){
   const ar=page.getByRole('region',{name:'Annual budget attribution'});await ar.waitFor();
   await ar.getByLabel('Approved source expense').selectOption(attributionTx,{timeout:30000});
   await ar.getByLabel('Prior-year annual envelope (FY 2022)').selectOption(attributionBudget);
   await ar.getByLabel('Documented reason').fill('Synthetic approved prior-year allocation');
   assert.equal(await ar.getByRole('button',{name:'Record annual allocation'}).isDisabled(),true);
   await ar.getByRole('checkbox').check();await ar.getByRole('button',{name:'Record annual allocation'}).click();
   await ar.getByText('Prior-year annual allocation recorded; actual transaction date and cash unchanged.').waitFor();
   await ar.getByText('Fixture Annual Travel · FY 2022 · 43.21 SAR',{exact:true}).waitFor();
   const incoming=ar.getByRole('region',{name:'Annual allocation-adjusted recorded budget'}).filter({hasText:'FY 2022'});
   await incoming.getByText('956.79 SAR',{exact:true}).waitFor();
   assert.match(await incoming.innerText(),/Recorded remaining \(unverified\)/);
   const outgoing=ar.getByRole('region',{name:'Annual allocation-adjusted recorded budget'}).filter({hasText:'FY 2023'});
   await outgoing.getByText('0.00 SAR',{exact:true}).first().waitFor();
   if(attributionOnly){
    await page.getByRole('combobox').filter({has:page.locator('option[value="Yearly"]')}).first().selectOption('Yearly');
    for(let i=0;i<10&&!(await page.getByText('FY 2022',{exact:true}).count());i++)await page.getByRole('button',{name:'Previous financial year'}).click();
    const card=page.locator('[data-budget-category="Fixture Annual Travel"]');
    await card.getByRole('region',{name:'Annual allocation-adjusted recorded budget'}).getByText('956.79 SAR',{exact:true}).waitFor({timeout:20000});
    assert.equal(await card.evaluate(el=>el.scrollWidth>el.clientWidth+3),false);
    await page.keyboard.press('Control+k');await page.getByPlaceholder('Search for pages or actions...').fill('Period Financial Report');await page.getByText('Period Financial Report (Print / PDF)',{exact:true}).click();
    const report=page.getByRole('dialog',{name:'Period Financial Report'});
    const tab=report.getByRole('button',{name:'Salary & budget',exact:true});
    if(await tab.count())await tab.click();
    const reportSummary=report.getByRole('region',{name:'Annual allocation-adjusted recorded budget'}).filter({hasText:'FY 2022'});
    await reportSummary.getByText('956.79 SAR',{exact:true}).waitFor({timeout:30000});
    assert.equal(await report.getByRole('button',{name:'Record annual allocation'}).count(),0);
    await report.getByRole('button',{name:'Close',exact:true}).click();
    console.log('PASS allocation-adjusted actual budget card and read-only report',width);
   }
   await ar.getByLabel('Documented reason').fill('Synthetic reversal confirmation');
   await ar.getByRole('checkbox').check();await ar.getByRole('button',{name:'Reverse allocation'}).click();
   await ar.getByText('Allocation reversed; original transaction unchanged.').waitFor();
   assert.equal(await ar.getByRole('region',{name:'Annual allocation-adjusted recorded budget'}).count(),0);
   console.log('PASS annual allocation exact source and target, reversal and readback');
  }
  if(attributionOnly){console.log('PASS exact recorded allocation browser scope',width);continue;}
  if(closeMode&&width===390){
   const close=page.getByRole('region',{name:'Financial period closing'});await close.waitFor();
   await close.getByLabel('Fiscal year',{exact:true}).fill('2024');
   await close.getByText('2023-12-28 to 2024-01-27',{exact:true}).waitFor();
   const submit=close.getByRole('button',{name:'Close financial period',exact:true});
   assert.equal(await submit.isDisabled(),true);
   await close.getByLabel('Reviewed source reference').fill('Synthetic review 2024-01');
   await close.getByLabel('Closing review note').fill('Synthetic documented review only');
   assert.equal(await submit.isDisabled(),true);
   await close.getByRole('checkbox').check();await submit.click();
   await close.getByText('Period closed and read back. Dated ledger edits are locked.').waitFor();
   await close.getByLabel('Reason for reopening').fill('Synthetic correction requested');
   await close.getByRole('checkbox').check();await close.getByRole('button',{name:'Reopen financial period',exact:true}).click();
   await close.getByText('Period reopened and read back. Documented corrections may now proceed.').waitFor();
   await close.getByText('Audit history (2)',{exact:true}).click();
   await close.getByText(/Reopened · FY 2024 month 1 · r2/).waitFor();
   console.log('PASS owner fiscal close, exact period, explicit review, controlled reopen and readback');
  }
  if(stageMode&&width===390){
   const intake=panel.getByRole('region',{name:'Review a private fiscal plan',exact:true});await intake.waitFor({timeout:30000});
   await intake.locator('input[type=file]').setInputFiles({name:'synthetic-fiscal-plan.json',mimeType:'application/json',buffer:Buffer.from(JSON.stringify(plan))});
   await intake.getByText(/FY 2027: 2026-12-28 – 2027-12-27/).waitFor();
   const save=intake.getByRole('button',{name:'Save reviewed fiscal plan'});assert.equal(await save.isDisabled(),true);
   await intake.getByRole('checkbox').check();await save.click();
   await panel.getByText(/Reviewed, not applied/).waitFor({timeout:30000});
   assert.equal(planStages,1);assert.equal(planActivations,0);
   console.log('PASS private plan uploaded, exact preview, explicit owner staging, separate activation');
  }

  await panel.getByText(/FY 2027: 2026-12-28 – 2027-12-27/).waitFor({timeout:30000});
  await panel.getByText('1,983.00 SAR',{exact:true}).waitFor();
  await panel.getByText('5,913.00 SAR',{exact:true}).waitFor();
  await panel.getByText('256.44 SAR',{exact:true}).waitFor();
  await panel.getByText('8,156.44 SAR',{exact:true}).waitFor();
  await panel.getByText(/Free cash: N\/A/).waitFor();await panel.getByRole('region',{name:'Provisional recorded balance reference'}).getByText(/23,456.78 SAR/).waitFor();
  await panel.getByRole('article',{name:'Transportation reviewed allocation'}).getByText('Monthly target: 381.00 SAR',{exact:true}).waitFor();
  const personal=panel.getByRole('article',{name:'Personal reviewed allocation'});
  await personal.getByRole('button',{name:'More information'}).click();
  await page.getByRole('tooltip').filter({hasText:'voluntary personal gifts to any person'}).waitFor();
  await panel.getByLabel('Financial cycle',{exact:true}).selectOption('11');
  await panel.getByText('8,156.51 SAR',{exact:true}).waitFor();
  if(width===390){
   const activation=panel.getByRole('button',{name:'Activate reviewed budget policy'});
   assert.equal(await activation.isDisabled(),true);
   await panel.getByRole('checkbox',{name:/I confirm this exact reviewed fiscal plan/}).check();
   await activation.click();
   await panel.getByText(/Active fiscal policy/).waitFor({timeout:30000});
  }
  await panel.getByRole('region',{name:'Active salary budget evidence'}).getByText(/Actual amounts held:/).waitFor({timeout:30000});
  const dl=page.waitForEvent('download');await panel.getByRole('button',{name:'Export fiscal budget JSON',exact:true}).click();const jsonReport=JSON.parse(readFileSync(await (await dl).path(),'utf8'));assert.equal(jsonReport.yearStart,'2026-12-28');assert.equal(jsonReport.yearEnd,'2027-12-27');assert.equal(jsonReport.annualTotalMinor,5027028);assert.equal(jsonReport.annualConditionalRemainderMinor,9787776);assert.equal(jsonReport.availableCashMinor,null);assert.equal(jsonReport.referenceCash.actualAvailableMinor,null);assert.equal(jsonReport.referenceCash.requiredOpeningOrOtherFundingMinor,148462);assert.ok(jsonReport.items.every(i=>i.spentMinor===null));
  await page.evaluate(()=>{window.__salaryPrintHtml=null;const o=new MutationObserver(()=>{const d=document.querySelector('iframe[title="Print preview"]')?.contentDocument;if(d?.body?.innerText.includes('Financial-year budget 2027')){window.__salaryPrintHtml='<!doctype html>'+d.documentElement.outerHTML;o.disconnect();}});o.observe(document.body,{childList:true,subtree:true});});
  await panel.getByRole('button',{name:'Print fiscal budget / PDF',exact:true}).click();await page.waitForFunction(()=>Boolean(window.__salaryPrintHtml));const html=await page.evaluate(()=>window.__salaryPrintHtml);const printed=await browser.newPage({viewport:{width:900,height:1000}});await printed.setContent(html);assert.match(await printed.locator('body').innerText(),/2026-12-28 — 2027-12-27/);assert.match(await printed.locator('body').innerText(),/50,270.28 SAR/);assert.match(await printed.locator('body').innerText(),/Verified free cash: N\/A/);assert.ok((await printed.pdf({printBackground:true,preferCSSPageSize:true})).length>1000);await printed.close();console.log('PASS exact fiscal JSON and rendered PDF, held actuals',width);


  const designation=panel.getByRole('region',{name:'Commitment designation intake',exact:true});await designation.waitFor({timeout:30000});
  if(width===390){const save=designation.getByRole('button',{name:'Save planning designation',exact:true});assert.equal(await save.isDisabled(),true);await designation.getByLabel('Commitment',{exact:true}).selectOption('Housing Rent:2027-02-15');await designation.getByLabel('Existing owned SAR account',{exact:true}).selectOption(account);await designation.getByLabel('Planned principal SAR',{exact:true}).fill('100.00');await designation.getByRole('checkbox').check();await save.click();await designation.getByText(/Designated purpose saved/).waitFor({timeout:30000});}await designation.getByText(/Housing Rent · 100.00 SAR/).waitFor({timeout:30000});await designation.getByText(/designated value and available cash N\/A/).waitFor();
  const earmarked=panel.getByRole('region',{name:'Earmarked commitment funding',exact:true});
  await earmarked.getByText('901.23 SAR',{exact:true}).waitFor();
  await earmarked.getByText('-212.27 SAR',{exact:true}).waitFor();
  await earmarked.getByText('227.67 SAR',{exact:true}).waitFor();
  await earmarked.getByText(/Liquidity review required/).first().waitFor();
  const edu=page.getByRole('region',{name:'Education reimbursement review',exact:true});
  await edu.getByText('Original paid expenses',{exact:true}).waitFor();
  await edu.getByText('842.39 SAR',{exact:true}).waitFor();
  await edu.getByText('111.14 SAR',{exact:true}).waitFor();
  await edu.getByText('Confirmed additional allowance',{exact:true}).waitFor();
  await edu.getByText('Matched reimbursement',{exact:true}).waitFor();
  await edu.getByRole('region',{name:'Education service period allocation'}).getByText('2026-10-28 – 2026-11-27: 731.25 SAR',{exact:true}).waitFor();await edu.getByText(/Original cash date stays 2026-10-01/).waitFor();
  const overflow=await panel.evaluate(e=>e.scrollWidth>e.clientWidth+3);assert.equal(overflow,false);
 }else if(mode==='active-owner'){
  await page.getByRole('heading',{name:'Active financial-year budget',exact:true}).waitFor({timeout:60000});
  assert.equal(await page.getByRole('button',{name:'Add budget',exact:true}).count(),0);
  await panel.waitFor();
  if(purchaseMode){
   const assistant=page.getByRole('region',{name:'Purchase decision assistant'});await assistant.waitFor({timeout:30000});
   await assistant.getByLabel('Expense category').selectOption({label:'Groceries & Supermarket'});
   await assistant.getByLabel('Purchase price (SAR)',{exact:true}).fill('100');
   await assistant.getByLabel('Refundable deposit (SAR)',{exact:true}).fill('50');
   await assistant.getByLabel('Alternative quote (SAR)',{exact:true}).fill('75');
   await assistant.getByLabel('Confirmed unprotected cash scenario (SAR)',{exact:true}).fill('120');
   await assistant.getByRole('article').filter({hasText:'Proposed purchase'}).getByText('Expense 100.00 SAR · Required cash 150.00 SAR',{exact:true}).waitFor();
   await assistant.getByText('Expense 75.00 SAR · Required cash 125.00 SAR',{exact:true}).waitFor();
   assert.equal(await assistant.getByText(/Fits these evidence-qualified budget limits/).count(),0);
   assert.equal(await assistant.evaluate(el=>el.scrollWidth>el.clientWidth+3),false);
   console.log('PASS dynamic exact alternative cost, refundable cash and held source',width);
  }
  await page.goto(base+'/#Plan',{waitUntil:'domcontentloaded'});
  await page.getByRole('heading',{name:'Active financial-year budget',exact:true}).waitFor({timeout:60000});
  assert.equal(await page.getByRole('button',{name:'Plan Overview',exact:true}).count(),0);
  await page.keyboard.press('Control+k');await page.getByPlaceholder('Search for pages or actions...').fill('Period Financial Report');await page.getByText('Period Financial Report (Print / PDF)',{exact:true}).click();const reportPanel=page.getByRole('region',{name:'Salary-cycle plan review'}).last();await reportPanel.getByRole('button',{name:'Export fiscal budget JSON'}).waitFor({timeout:30000});assert.equal(await reportPanel.getByRole('button',{name:'Activate reviewed budget policy'}).count(),0);
  await page.getByRole('dialog').getByRole('button',{name:'Close',exact:true}).click();await page.goto(base+'/#Transactions',{waitUntil:'domcontentloaded'});if(stageMode){await page.getByText(new RegExp('Ledger: '+expectedOwnerTx+' transaction')).waitFor({timeout:60000});console.log('PASS complete owner ledger exceeds former 1000-row cap',expectedOwnerTx,width);}await page.getByRole('button',{name:'Add Transaction',exact:true}).click({timeout:60000});const cat=page.locator('#budget-category');await cat.locator('option[value="Groceries & Supermarket"]').waitFor({state:'attached',timeout:30000});assert.equal(await cat.inputValue(),'');assert.equal(await cat.locator('option[value="Entertainment"]').count(),0);await cat.selectOption('Education');await page.getByText(/School fees, uniforms and school transport eligible/).waitFor({timeout:30000});assert.equal(await cat.inputValue(),'Education');assert.equal(await cat.locator('option[value="Unallocated Review"]').count(),1);console.log('PASS active category picker uses approved dated labels and explicit mapping',width);

 }else{
  await page.getByRole('heading',{name:'Budgets (Monthly)',exact:false}).waitFor({timeout:60000});
  assert.equal(await panel.count(),0);if(closeMode)assert.equal(await page.getByRole('region',{name:'Financial period closing'}).count(),0);if(purchaseMode)assert.equal(await page.getByRole('region',{name:'Purchase decision assistant'}).count(),0);if(attributionMode)assert.equal(await page.getByRole('region',{name:'Annual budget attribution'}).count(),0);assert.equal(await page.getByRole('region',{name:'Education reimbursement review',exact:true}).count(),0);
  const denied=await page.evaluate(async({base,token})=>fetch(base+'/rest/v1/rpc/read_my_salary_budget_plan_review',{method:'POST',headers:{Authorization:'Bearer '+token,'Content-Type':'application/json'},body:JSON.stringify({p_year:2027})}).then(r=>r.status),{base,token});
  assert.equal(denied,403);
 }
 console.log('PASS owner-scoped prospective budget plan UI',mode,width);
}catch(e){console.log('BROWSER DIAG',mode,width,(await page.locator('body').innerText()).slice(0,2600));throw e;}finally{await page.close();}
}
await reset();assert.deepEqual(await fingerprint(),immutable);assert.equal(applyCalls,0);assert.equal(previewCalls,0);assert.equal(planActivations,attributionOnly?0:1);if(stageMode)assert.equal(planStages,1);assert.equal(intentWrites,attributionOnly?0:1);assert.equal(writes,0);console.log('PASS owner-only plan review, exact amounts and fiscal-cycle boundaries, no financial ledger writes',JSON.stringify({scopeReads,planActivations,writes}));
}finally{await browser.close();}
}finally{await reset();await db.close();}
