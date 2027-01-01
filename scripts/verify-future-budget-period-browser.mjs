import {chromium} from 'playwright';import {existsSync,statSync} from 'node:fs';import {join,extname} from 'node:path';import {PGlite} from '@electric-sql/pglite';import {readFileSync} from 'node:fs';import {randomUUID} from 'node:crypto';import assert from 'node:assert/strict';
const db=new PGlite(),u=randomUUID(),m=randomUUID(),other=randomUUID(),a=randomUUID(),b=randomUUID(),c=randomUUID(),fx=randomUUID(),ma=randomUUID(),l=randomUUID(),cat=randomUUID(),q=(s,p=[])=>db.query(s,p),one=async(s,p=[])=>Object.values((await q(s,p)).rows[0])[0];const role=async id=>{await db.exec('reset role');await q("select set_config('app.uid',$1,false)",[id]);await db.exec('set role authenticated');};const reset=()=>db.exec('reset role');
try{
await db.exec(`create role anon;create role authenticated;create role service_role;create schema auth;create table auth.users(id uuid primary key);create function auth.uid() returns uuid language sql stable as $$select nullif(current_setting('app.uid',true),'')::uuid$$;create table users(id uuid primary key,approved boolean,signup_rejected boolean,role text);create table accounts(id uuid primary key,user_id uuid,type text,currency text,owner text,balance numeric,name text,updated_at timestamptz);create table liabilities(id uuid primary key,user_id uuid,account_id uuid,type text,status text,owner text,amount numeric,updated_at timestamptz);create table transactions(id uuid primary key default gen_random_uuid(),user_id uuid,date date,description text,amount numeric,type text,category text,"accountId" uuid,"budgetCategory" text,budget_category text,subcategory text,"transactionNature" text,transaction_nature text,"expenseType" text,expense_type text,status text,note text,rejection_reason text,"transferGroupId" uuid,transfer_group_id uuid,"transferRole" text,transfer_role text,"recurringId" uuid,recurring_id uuid,"statementId" uuid,reconciliation_adjustment_id uuid,historical_transfer_restoration_id uuid,historical_false_transfer_reclassification_id uuid,updated_at timestamptz);
create table budget_shared_transactions(id uuid primary key default gen_random_uuid(),owner_user_id uuid,contributor_user_id uuid,contributor_email text,source_transaction_id uuid,budget_category text,amount numeric,transaction_date date,description text,status text);create table budget_shares(owner_user_id uuid,shared_with_user_id uuid,category text);create table account_shares(account_id uuid,owner_user_id uuid,shared_with_user_id uuid,show_balance boolean);create table budgets(id uuid,user_id uuid,category text,month int,year int,period text,"limit" numeric,tier text);create table categories(id uuid,name text);create table permissions(user_id uuid,category_id uuid);create table period_locks(user_id uuid,year_month text);create table synthetic_source(account_id uuid,user_id uuid,owner_cutoff date);create function read_my_complete_bank_economic_reconciliations() returns jsonb language sql stable as $$select coalesce(jsonb_agg(to_jsonb(x)),'[]') from public.synthetic_source x where user_id=auth.uid()$$;grant usage on schema auth to authenticated;create table reimbursement_payment_intents(transaction_id uuid);`);
await q("insert into auth.users values($1),($2),($3)",[u,m,other]);await q("insert into users values($1,true,false,'Admin'),($2,true,false,'Restricted'),($3,true,false,'Admin')",[u,m,other]);await q("insert into accounts values($1,$2,'Checking','SAR',null,1000.125,'Bank',null),($3,$2,'Savings','SAR',null,100,'Savings',null),($4,$2,'Credit','SAR',null,-500,'Card',null),($5,$2,'Checking','USD',null,100,'USD Bank',null),($6,$7,'Checking','SAR',null,200,'Member Bank',null)",[a,u,b,c,fx,ma,m]);await q("insert into liabilities values($1,$2,$3,'Credit Card','Active',null,-500,null)",[l,u,c]);await q("insert into categories values($1,'Groceries')",[cat]);await q("insert into budgets(id,user_id,category) values($1,$2,'Groceries')",[randomUUID(),u]);await q("insert into permissions values($1,$2)",[m,cat]);await q("insert into budget_shares values($1,$2,'Groceries')",[u,m]);
await db.exec(readFileSync('supabase/test-only/finova_manual_dated_ledger.sql','utf8'));
await db.exec(`create table settings(user_id uuid primary key,month_start_day int);alter table budgets add primary key(id);create table investment_transactions(id uuid primary key,user_id uuid,date date,amount numeric);create table installment_plans(user_id uuid,status text);create function public.finova_job_owner(u uuid) returns boolean language sql stable security definer set search_path='' as $$select exists(select 1 from public.users where id=u and approved and role='Admin')$$;`);
await q("insert into settings values($1,28),($2,28),($3,28)",[u,m,other]);
await db.exec(readFileSync('supabase/test-only/finova_fiscal_period_closing.sql','utf8'));
const threshold=readFileSync('supabase/test-only/finova_source_threshold_alerts.sql','utf8');
for(const name of ['finova_threshold_amount','finova_threshold_date','finova_threshold_domain_result','finova_threshold_budget_window'])await db.exec(threshold.match(new RegExp('create function public\\.'+name+'[\\s\\S]+?\\$\\$;'))[0]);
await db.exec(readFileSync('supabase/test-only/finova_annual_budget_attribution.sql','utf8'));
await db.exec(readFileSync('supabase/test-only/finova_future_budget_period.sql','utf8'));
const today=await one("select timezone('Asia/Riyadh',now())::date::text"),old='2025-12-24';const yr=+old.slice(0,4),mo=+old.slice(5,7);
await q("insert into categories values($1,'Kids School Transportation'),($2,'School & Children')",[randomUUID(),randomUUID()]);await q("insert into budgets(id,user_id,category) values($1,$2,'School & Children')",[randomUUID(),u]);
await q("update budgets set month=$1,year=$2,period='monthly',\"limit\"=1000,tier='Core' where user_id=$3",[mo,yr,u]);await q("insert into budgets values($1,$2,'Groceries',$3,$4,'monthly',1000,'Core')",[randomUUID(),m,mo,yr]);
const tables=['assets','liabilities','goals','transactions','investment_portfolios','investment_transactions','budgets','watchlist','settings','zakat_payments','price_alerts','commodity_holdings','planned_trades','investment_plan','portfolio_universe','status_change_log','execution_logs','recurring_transactions','budget_requests','sukuk_positions','sukuk_payout_schedules','sukuk_payout_events','corporate_action_events','investment_cost_lots','reconciliation_adjustments','reconciliation_audit_events','reconciliation_runs','rewards_accounts','rewards_transactions','rewards_tx_links','rewards_lots','net_worth_snapshots','broker_statement_snapshots','notifications','installment_plans','financial_statements','holdings','accounts','budget_shared_transactions','budget_shares','categories','permissions','period_locks','subscriptions'];
await reset();for(const t of tables.filter(t=>!['budget_shared_transactions','budget_shares','categories','account_shares','period_locks'].includes(t))){await db.exec('create table if not exists public."'+t+'"(id uuid,user_id uuid);alter table public."'+t+'" enable row level security;grant select on public."'+t+'" to authenticated;create policy local_scope on public."'+t+'" for select to authenticated using(user_id=auth.uid());');}
await db.exec('grant select on categories,account_shares,period_locks to authenticated;alter table account_shares enable row level security;create policy own_share on account_shares for select to authenticated using(owner_user_id=auth.uid() or shared_with_user_id=auth.uid());alter table period_locks enable row level security;create policy own_lock on period_locks for select to authenticated using(user_id=auth.uid());');await db.exec('alter table users enable row level security;grant select on users to authenticated;create policy local_user on users for select to authenticated using(id=auth.uid());grant select on budget_shared_transactions,budget_shares to authenticated;alter table budget_shared_transactions enable row level security;create policy local_bst on budget_shared_transactions for select to authenticated using(owner_user_id=auth.uid() or contributor_user_id=auth.uid());alter table budget_shares enable row level security;create policy local_bs on budget_shares for select to authenticated using(owner_user_id=auth.uid() or shared_with_user_id=auth.uid());');
const base=process.argv[2]??'http://127.0.0.1:5423',dist=process.argv[3]??'dist-manual-ledger',mime={js:'application/javascript',css:'text/css',html:'text/html',svg:'image/svg+xml',json:'application/json',png:'image/png',woff2:'font/woff2'},jwt=p=>Buffer.from(JSON.stringify(p)).toString('base64url');
const browser=await chromium.launch({...(process.env.CHROMIUM_PATH?{executablePath:process.env.CHROMIUM_PATH}:{}),headless:true,args:['--no-sandbox','--disable-dev-shm-usage']});let writes=0,scopeReads=0,previewCalls=0,applyCalls=0;let queue=Promise.resolve();
try{
for(const [mode,id,width] of [['owner',u,390],['owner',u,1280],['member',m,390]]){
const page=await browser.newPage({viewport:{width,height:900}});page.on('dialog',d=>{console.log('dialog:',d.message());return d.accept();});const user={id,aud:'authenticated',role:'authenticated',email:'local-budget@localhost.invalid',email_confirmed_at:'2026-12-24T00:00:00Z',app_metadata:{provider:'email'},user_metadata:{},created_at:'2026-12-24T00:00:00Z'},exp=Math.floor(Date.now()/1000)+3600,token=jwt({alg:'HS256',typ:'JWT'})+'.'+jwt({sub:id,aud:'authenticated',role:'authenticated',exp,aal:'aal1'})+'.c3ludGhldGlj';
await page.route('**/*',route=>{const req=route.request(),url=new URL(req.url()),path=url.pathname;if(url.origin!==base)return route.abort();const json=(b,status=200)=>route.fulfill({status,contentType:'application/json',body:JSON.stringify(b)});if(!path.startsWith('/auth/')&&!path.startsWith('/rest/')&&!path.startsWith('/functions/')){const f0=join(dist,decodeURIComponent(path)),f=existsSync(f0)&&statSync(f0).isFile()?f0:join(dist,'index.html');return route.fulfill({status:200,contentType:mime[extname(f).slice(1)]||'application/octet-stream',body:readFileSync(f)});}
const job=queue.then(async()=>{await role(id);try{
 if(path.startsWith('/auth/v1/token'))return json({access_token:token,token_type:'bearer',expires_in:3600,expires_at:exp,refresh_token:'local-refresh',user});if(path==='/auth/v1/user')return json(user);
 if(path==='/rest/v1/rpc/ensure_own_user_profile')return json((await q('select * from users')).rows[0]);if(path.startsWith('/rest/v1/rpc/')){const name=path.split('/').at(-1),v=req.postDataJSON()??{};
  if(name==='read_my_manual_ledger_events'||name==='read_my_manual_pending_reviews'){scopeReads++;return json(await one('select '+name+'()'));}
  if(name==='read_my_budget_period_attributions')return json(await one('select read_my_budget_period_attributions()'));
  if(name==='create_my_manual_ledger_event_with_budget_period'){applyCalls++;return json(await one('select create_my_manual_ledger_event_with_budget_period($1,$2::jsonb,$3::jsonb,$4)',[v.p_id,JSON.stringify(v.p_req),JSON.stringify(v.p_allocation),v.p_reason]));}
  if(name==='change_my_budget_period_attribution'){applyCalls++;return json(await one('select change_my_budget_period_attribution($1,$2,$3,$4,$5,$6::jsonb,$7,$8)',[v.p_transaction,v.p_date,v.p_minor,v.p_revision,v.p_action,JSON.stringify(v.p_allocations),v.p_reason,v.p_confirmed]));}
  if(name==='create_my_manual_ledger_event'){applyCalls++;return json(await one('select create_my_manual_ledger_event($1,$2::jsonb)',[v.p_id,JSON.stringify(v.p_req)]));}
  if(name==='apply_my_manual_ledger_transition'){applyCalls++;return json(await one('select apply_my_manual_ledger_transition($1,$2,$3::jsonb)',[v.p_id,v.p_transaction,JSON.stringify(v.p_req)]));}
  if(name==='get_shared_budgets_for_me')return json(id===m?[{category:'Groceries',limit:1000,period:'monthly',month:mo,year:yr}]:[]);
  if(name==='get_pending_transactions_for_admin')return json([]);
  return json([]);
 }
 if(path.startsWith('/rest/v1/')){if(!['GET','HEAD'].includes(req.method())){writes++;return json({message:'Read-only financial fixture'},403);}const tbl=path.split('/').at(-1);if(tbl==='permissions'&&url.searchParams.get('select')?.includes('categories'))return json(id===m?[{category_id:cat,categories:{name:'Groceries'}}]:[]);if(![...tables,'users','permissions'].includes(tbl))return json([]);let rows=(await q('select * from public."'+tbl+'"')).rows;const filter=url.searchParams.get('id');if(filter?.startsWith('eq.'))rows=rows.filter(r=>r.id===filter.slice(3));const approved=url.searchParams.get('approved');if(approved?.startsWith('eq.'))rows=rows.filter(r=>String(r.approved)===approved.slice(3));if(req.method()==='HEAD')return route.fulfill({status:200,headers:{'content-range':rows.length?'0-'+(rows.length-1)+'/'+rows.length:'*/0'},body:''});return json(req.headers().accept?.includes('application/vnd.pgrst.object')?rows[0]??null:rows);}
 return json({},403);
 }catch(e){return json({message:e.message,code:'P0001'},403);}});queue=job.catch(()=>{});return job;
});


await page.goto(base+'/#Transactions',{waitUntil:'domcontentloaded'});await page.locator('input[type=email]').fill('local-manual@localhost.invalid',{timeout:60000});await page.locator('input[type=password]').fill('local-only');await page.getByRole('button',{name:'Log In',exact:true}).click();
const audit=page.getByRole('region',{name:'Dated manual ledger audit'});await audit.waitFor({timeout:60000});if(mode==='member')await page.getByText(/Shared\/permitted budget view/).waitFor({timeout:30000});
const register=page.getByRole('region',{name:'Budget period allocation'});
if(mode==='owner'&&width===390){
 await register.waitFor({timeout:40000});
 await page.getByRole('button',{name:'Add Transaction',exact:true}).click();
 const modal=page.getByRole('dialog',{name:'Add Transaction'});
 await modal.locator('input[type=date]').first().fill(old);
 await modal.getByPlaceholder('Amount',{exact:true}).fill('824.37');
 await modal.getByPlaceholder('Description',{exact:true}).fill('Synthetic future service');
 await modal.locator('#account').selectOption(a);
 await modal.getByRole('radio',{name:'Expense',exact:true}).check();
 await modal.locator('#category-input').fill('Kids School Transportation');
 await modal.locator('#budget-category').selectOption('School & Children');
 await modal.getByLabel('Allocate payment to a future budget period').check();
 const picker=modal.getByRole('group',{name:'Future budget periods'});
 await picker.getByLabel('Budget cycle 1').selectOption('2025-12-28');
 await picker.getByLabel('Reason for advance payment').fill('Synthetic service advance');
 await picker.getByLabel('Amount SAR 1').fill('500.01');
 await picker.getByRole('button',{name:'Split into another cycle'}).click();
 await picker.getByLabel('Budget cycle 2').selectOption('2026-01-28');
 await picker.getByLabel('Amount SAR 2').fill('324.36');
 await modal.getByLabel('Original source reference',{exact:true}).fill('fixture-service-advance');
 await modal.getByRole('button',{name:'Save Transaction',exact:true}).click();
 await page.getByRole('button',{name:'Add',exact:true}).last().click({timeout:20000});
 await modal.waitFor({state:'detached',timeout:20000});
 await register.getByText(/School & Children · 824.37 SAR · active/).waitFor({timeout:30000});
 await register.getByText(/Actual payment 2025-12-24/).waitFor(); await register.getByText(/2025-12-28: 500.01 SAR/).waitFor();await register.getByText(/2026-01-28: 324.36 SAR/).waitFor();
}else if(mode==='owner'){
 await register.getByText(/School & Children · 824.37 SAR · active/).waitFor({timeout:30000});
 await register.getByLabel('Existing expense to allocate').selectOption({label:old+' · Synthetic future service · 824.37 SAR'});
 await register.getByLabel('Reason for reversal').fill('Reverse synthetic allocation');
 await register.getByLabel('I confirm the budget change only; no new financial posting.').check();
 await register.getByRole('button',{name:'Reverse allocation'}).click();
 await register.getByText(/School & Children · 824.37 SAR · reversed/).waitFor({timeout:30000});
}else{assert.equal(await register.count(),0);}
console.log('PASS actual advance-payment form',mode,width);await page.close();}
await reset();assert.equal(await one('select balance=175.755 from accounts where id=$1',[a]),true);assert.equal(await one('select count(*)::int from transactions'),1);assert.equal(await one('select date::text from transactions'),old);assert.equal(await one('select state from finova_budget_period_attributions'),'reversed');assert.equal(writes,0);console.log('PASS exact browser allocation and reversal, actual ledger date unchanged, no direct financial writes',JSON.stringify({applyCalls,writes}));
}finally{await browser.close();}
}catch(e){console.error('BROWSER TEST FAILURE:',e.message);process.exitCode=1}finally{await db.exec('rollback; reset role').catch(()=>{});await db.close();}
