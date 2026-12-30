import {chromium} from 'playwright';import {existsSync,statSync} from 'node:fs';import {join,extname} from 'node:path';
import {PGlite} from '@electric-sql/pglite';import {readFileSync} from 'node:fs';import {randomUUID} from 'node:crypto';import assert from 'node:assert/strict';
const db=new PGlite(),u=randomUUID(),m=randomUUID(),other=randomUUID(),a=randomUUID(),b=randomUUID(),c=randomUUID(),fx=randomUUID(),ma=randomUUID(),l=randomUUID(),cat=randomUUID(),q=(s,p=[])=>db.query(s,p),one=async(s,p=[])=>Object.values((await q(s,p)).rows[0])[0];const role=async id=>{await db.exec('reset role');await q("select set_config('app.uid',$1,false)",[id]);await db.exec('set role authenticated');};const reset=()=>db.exec('reset role');
try{
await db.exec(`create role anon;create role authenticated;create role service_role;create role finova_source_custodian;create role finova_source_reviewer;create schema auth;create table auth.users(id uuid primary key);create function auth.uid() returns uuid language sql stable as $$select nullif(current_setting('app.uid',true),'')::uuid$$;create table users(id uuid primary key,approved boolean,signup_rejected boolean,role text);create table accounts(id uuid primary key,user_id uuid,type text,currency text,owner text,balance numeric,name text,updated_at timestamptz);create table liabilities(id uuid primary key,user_id uuid,account_id uuid,type text,status text,owner text,amount numeric,updated_at timestamptz);create table transactions(id uuid primary key default gen_random_uuid(),user_id uuid,date date,description text,amount numeric,type text,category text,"accountId" uuid,"budgetCategory" text,budget_category text,subcategory text,"transactionNature" text,transaction_nature text,"expenseType" text,expense_type text,status text,note text,rejection_reason text,"transferGroupId" uuid,transfer_group_id uuid,"transferRole" text,transfer_role text,"recurringId" uuid,recurring_id uuid,"statementId" uuid,reconciliation_adjustment_id uuid,historical_transfer_restoration_id uuid,historical_false_transfer_reclassification_id uuid,updated_at timestamptz);
create table budget_shared_transactions(id uuid primary key default gen_random_uuid(),owner_user_id uuid,contributor_user_id uuid,contributor_email text,source_transaction_id uuid,budget_category text,amount numeric,transaction_date date,description text,status text);create table budget_shares(owner_user_id uuid,shared_with_user_id uuid,category text);create table account_shares(account_id uuid,owner_user_id uuid,shared_with_user_id uuid,show_balance boolean);create table budgets(id uuid,user_id uuid,category text);create table categories(id uuid,name text);create table permissions(user_id uuid,category_id uuid);create table period_locks(user_id uuid,year_month text);create table synthetic_source(account_id uuid,user_id uuid,owner_cutoff date);create function read_my_complete_bank_economic_reconciliations() returns jsonb language sql stable as $$select coalesce(jsonb_agg(to_jsonb(x)),'[]') from public.synthetic_source x where user_id=auth.uid()$$;grant usage on schema auth to authenticated;create table reimbursement_payment_intents(transaction_id uuid);`);
await q("insert into auth.users values($1),($2),($3)",[u,m,other]);await q("insert into users values($1,true,false,'Admin'),($2,true,false,'Restricted'),($3,true,false,'Admin')",[u,m,other]);await q("insert into accounts values($1,$2,'Checking','SAR',null,1000.125,'Bank',null),($3,$2,'Savings','SAR',null,100,'Savings',null),($4,$2,'Credit','SAR',null,-500,'Card',null),($5,$2,'Checking','USD',null,100,'USD Bank',null),($6,$7,'Checking','SAR',null,200,'Member Bank',null)",[a,u,b,c,fx,ma,m]);await q("insert into liabilities values($1,$2,$3,'Credit Card','Active',null,-500,null)",[l,u,c]);await q("insert into categories values($1,'Groceries')",[cat]);await q("insert into budgets values($1,$2,'Groceries')",[randomUUID(),u]);await q("insert into permissions values($1,$2)",[m,cat]);await q("insert into budget_shares values($1,$2,'Groceries')",[u,m]);
await db.exec(readFileSync('supabase/migrations/20261225100000_third_party_reimbursement_cases.sql','utf8'));
await db.exec(readFileSync('supabase/test-only/recovered_exceptional_movement_cases.sql','utf8'));
await db.exec(readFileSync('supabase/test-only/finova_manual_dated_ledger.sql','utf8'));
const economic=readFileSync('supabase/test-only/recovered_exceptional_economic_recognition.sql','utf8');
await db.exec(economic.slice(economic.indexOf('create function public.exception_economic_other_claim('),economic.indexOf('create function public.exception_economic_shared_or_locked(')));
await db.exec(readFileSync('supabase/releases/20261230-deposit/001.sql','utf8'));
const today=await one("select timezone('Asia/Riyadh',now())::date::text"),old=await one("select (date_trunc('month',timezone('Asia/Riyadh',now()))-interval '1 day')::date::text");
const cid=randomUUID(),cid2=randomUUID(),cid3=randomUUID();
const balance=id=>one('select balance::text from accounts where id=$1',[id]);
const create=(id,p)=>one('select record_my_security_deposit_cash($1,$2::jsonb)',[id,JSON.stringify(p)]);
const req=(k,amount,ref,extra={})=>({kind:k,amount,source_date:old,source_reference:ref,receipt_text:'Synthetic original receipt '+ref,description:'Synthetic security deposit '+ref,account_id:a,case_id:cid,confirmed:true,reverses_id:null,...extra});
const count=()=>one('select count(*)::int from transactions');
const read=async()=> (await one('select exception_list_cases()')).find(x=>x.id===cid);
await role(u);await q('select exception_case_create($1,$2,$3,$4,$5)',[cid,'security_deposit','Synthetic deposit','Recorded case only',false]);
const owner=u,base='http://127.0.0.1:5421',dist='dist';
const day=today, exp=Math.floor(Date.now()/1000)+3600,encode=x=>Buffer.from(JSON.stringify(x)).toString('base64url');
const user={id:owner,aud:'authenticated',role:'authenticated',email:'owner@local.test',email_confirmed_at:day+'T00:00:00Z',app_metadata:{provider:'email'},user_metadata:{},created_at:day+'T00:00:00Z'};
const session={access_token:encode({alg:'HS256',typ:'JWT'})+'.'+encode({sub:owner,role:'authenticated',exp,email:user.email})+'.synthetic',refresh_token:'synthetic-refresh',token_type:'bearer',expires_in:3600,expires_at:exp,user};
const profile={id:owner,role:'Admin',approved:true,signup_rejected:false};
const mime={js:'application/javascript',css:'text/css',html:'text/html',svg:'image/svg+xml',json:'application/json',png:'image/png',woff2:'font/woff2'};
let posts=0,financialWrites=0;
const browser=await chromium.launch({executablePath:process.env.FINOVA_CHROMIUM??'/usr/bin/chromium',headless:true,args:['--no-sandbox','--disable-dev-shm-usage']});
try{
for(const [index,width] of [390,1280].entries()){
 const page=await browser.newPage({viewport:{width,height:900}});
 await page.route('**/*',async route=>{
  const req=route.request(),url=new URL(req.url()),p=url.pathname;if(url.origin!==base)return route.abort();
  const json=(b,status=200)=>route.fulfill({status,contentType:'application/json',body:JSON.stringify(b)});
  if(p==='/auth/v1/token')return json(session);if(p==='/auth/v1/user')return json(user);
  if(p==='/rest/v1/rpc/ensure_own_user_profile')return json(profile);
  if(p==='/rest/v1/rpc/exception_list_cases')return json(await one('select exception_list_cases()'));
  if(p==='/rest/v1/rpc/record_my_security_deposit_cash'){posts++;const b=req.postDataJSON();try{return json(await create(b.p_id,b.p_req));}catch(e){return json({message:e.message},400);}}
  if(p.startsWith('/rest/v1/rpc/'))return json([]);
  if(p==='/rest/v1/transactions'&&req.method()==='GET'){await reset();const rows=(await q('select id,user_id,"accountId",date,description,amount::float,status,type,category from transactions where user_id=$1',[owner])).rows;await role(u);return json(rows);}
  if(p==='/rest/v1/accounts'&&req.method()==='GET'){await reset();const rows=(await q('select id,user_id,name,type,currency,balance::float from accounts where user_id=$1',[owner])).rows;await role(u);return json(rows);}
  if(p.startsWith('/rest/v1/')){if(!['GET','HEAD'].includes(req.method())){financialWrites++;return json({error:'Synthetic read-only transaction fixture'},403);}if(p==='/rest/v1/users')return json(url.searchParams.get('approved')==='eq.false'?[]:profile);return json(req.headers().accept?.includes('application/vnd.pgrst.object')?null:[]);}
  if(p.startsWith('/functions/'))return json({},403);
  const path=join(dist,decodeURIComponent(p));const file=existsSync(path)&&statSync(path).isFile()?path:join(dist,'index.html');return route.fulfill({status:200,contentType:mime[extname(file).slice(1)]??'application/octet-stream',body:readFileSync(file)});
 });
 await page.goto(base+'/#Transactions',{waitUntil:'domcontentloaded'});await page.locator('input[type=email]').fill(user.email,{timeout:60000});await page.locator('input[type=password]').fill('SyntheticPassword123!');await page.getByRole('button',{name:'Log In',exact:true}).click();
 const summary=page.getByText('Exceptional payments & source review',{exact:true});await summary.waitFor({timeout:60000});await summary.click();
 const form=page.getByRole('region',{name:'Security deposit cash'});await form.waitFor();
 await form.getByLabel('Security deposit case').selectOption(cid);
 if(index===1)await form.getByLabel('Actual cash movement').selectOption('return');
 await form.getByLabel('Personal SAR cash account').selectOption(a);
 await form.getByLabel('Exact amount SAR').fill(index===0?'200.25':'50.10');
 await form.getByLabel('Actual receipt date').fill(index===0?old:today);
 await form.getByLabel('Receipt occurrence reference').fill('synthetic-uat-'+index);
 await form.getByLabel('Transaction description').fill('Synthetic UAT cash '+index);
 await form.getByLabel('Original receipt text (private account evidence)').fill('Synthetic exact UAT original receipt '+index);
 const action=form.getByRole('button',{name:'Record security deposit cash'});assert.equal(await action.isEnabled(),false);
 await form.getByRole('checkbox').check();assert.equal(await action.isEnabled(),true);await action.click();
 await form.getByRole('status').filter({hasText:'Recorded cash occurrence'}).waitFor({timeout:30000});
 assert.equal(posts,index+1);assert.equal((await read()).remaining_minor,index===0?'20025':'15015');
 const size=await page.evaluate(()=>({scroll:document.documentElement.scrollWidth,client:document.documentElement.clientWidth}));assert(size.scroll<=size.client+3,JSON.stringify(size));
 await page.close();console.log('PASS actual application route on viewport',width);
}
assert.equal(financialWrites,0);await reset();assert.equal(await count(),2);assert.equal(await balance(a),'849.975');assert.equal(await one('select count(*)::int from budget_shared_transactions'),0);console.log('PASS synthetic deposit and partial return persisted once with no direct writes or budget impact');
}finally{await browser.close();}
}finally{await reset();await db.close();}
