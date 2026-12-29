// TEST ONLY: synthetic fixtures. Actual owner source cases are verified separately.
import {PGlite} from '@electric-sql/pglite';import assert from 'node:assert/strict';import {readFileSync,existsSync,statSync} from 'node:fs';import {join,extname} from 'node:path';import {chromium} from 'playwright';import {createHash} from 'node:crypto';
const db=new PGlite(),id=n=>'00000000-0000-4000-8000-'+String(n).padStart(12,'0'),u=id(1),member=id(2),cust=id(3),rev=id(4),a=id(5),q=(s,v=[])=>db.query(s,v).then(r=>r.rows),sha=v=>createHash('sha256').update(v).digest('hex'),dt='2026-01-03';
const role=async(x,r='authenticated')=>{await db.exec('reset role');await q("select set_config('app.uid',$1,false)",[x]);await db.exec('set role '+r);};
try{
 await db.exec(`create role anon;create role authenticated;create role service_role;create role finova_source_custodian;create role finova_source_reviewer;create schema auth;create table auth.users(id uuid primary key);create function auth.uid() returns uuid language sql stable as $$select nullif(current_setting('app.uid',true),'')::uuid$$;grant usage on schema auth to authenticated,finova_source_custodian,finova_source_reviewer;grant execute on function auth.uid() to authenticated,finova_source_custodian,finova_source_reviewer;create table public.users(id uuid primary key,role text,approved boolean,signup_rejected boolean);create table public.accounts(id uuid primary key,user_id uuid,name text,type text,currency text,balance numeric);create table public.transactions(id uuid primary key,user_id uuid,"accountId" uuid,amount numeric,status text,date date,category text,type text,subcategory text,"budgetCategory" text,budget_category text,category_id uuid,"transferGroupId" uuid,transfer_group_id uuid,"transferRole" text,transfer_role text,reconciliation_adjustment_id uuid,historical_transfer_restoration_id uuid,historical_false_transfer_reclassification_id uuid,"recurringId" uuid,recurring_id uuid,note text,description text,updated_at timestamptz default now());create table public.account_shares(account_id uuid);create table public.budget_shared_transactions(source_transaction_id uuid);create table public.budget_shares(owner_user_id uuid,shared_with_user_id uuid,category text);create table public.rewards_tx_links(user_id uuid,financial_tx_id text);create table public.period_locks(user_id uuid,year_month text);`);
 for(const [x,r] of [[u,'Admin'],[member,'Restricted'],[cust,'Admin'],[rev,'Admin']]){await q('insert into auth.users values($1)',[x]);await q('insert into users values($1,$2,true,false)',[x,r]);}
 await q("insert into accounts values($1,$2,'Synthetic SAR account','Checking','SAR',500)",[a,u]);
 for(const [n,amt] of [[10,'-100.01'],[11,'40.01'],[12,'60.00'],[13,'-20.00'],[14,'-45.00'],[15,'20.00'],[16,'0.01'],[17,'-40.00']])await q('insert into transactions(id,user_id,"accountId",amount,status,date,category,type,description) values($1,$2,$3,$4,\'Approved\',$5,\'Synthetic original category\',$6,\'Synthetic original movement\')',[id(n),u,a,amt,dt,amt.startsWith('-')?'expense':'income']);
 await db.exec(readFileSync('supabase/migrations/20261225100000_third_party_reimbursement_cases.sql','utf8'));await db.exec(readFileSync('supabase/test-only/recovered_exceptional_movement_cases.sql','utf8'));

 await db.exec(readFileSync('supabase/test-only/recovered_exceptional_economic_recognition.sql','utf8'));

 await db.exec(readFileSync('supabase/test-only/recovered_original_purchase_refunds.sql','utf8'));
 await db.exec(readFileSync('supabase/test-only/recovered_reimbursement_tracker.sql','utf8'));await db.exec(readFileSync('supabase/test-only/recovered_typed_recovery_tracker.sql','utf8'));

 await db.exec('create table public.liabilities(id uuid primary key,user_id uuid,owner text,name text,type text,amount numeric,status text)');
 await q("insert into liabilities values($1,$2,null,'Synthetic existing loan','Personal Loan',-275.50,'Active'),($3,$2,null,'Synthetic unrelated positive receivable','Receivable',99.99,'Active'),($4,$2,'Other owner','Loan outside scope','Loan',-999,'Active')",[id(50),u,id(51),id(52)]);
 const day=(await q("select timezone('Asia/Riyadh',now())::date::text d"))[0].d,yesterday=(await q("select (timezone('Asia/Riyadh',now())::date-1)::text d"))[0].d,tomorrow=(await q("select (timezone('Asia/Riyadh',now())::date+1)::text d"))[0].d;
 const docs=[Buffer.from('synthetic issuer cash source'),Buffer.from('synthetic independently reviewed lending agreement')],source=docs[0],agreement=docs[1];
 const baseline=(await q("select jsonb_agg(to_jsonb(t)-'updated_at' order by id)::text v from transactions t"))[0].v;
 const link=async(c,e,t,k,m)=>{await role(u);await q('select exception_link_booked($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11)',[id(e),id(c),id(t),k,m,dt,sha(source),String(t),sha('typed row'+t),null,true]);};
 const make=async(n,k,label)=>{await role(u);await q('select exception_case_create($1,$2,$3,$4,$5)',[id(n),k,label,'Synthetic source review',false]);};
 const read=async()=>{await role(u);return (await q('select read_my_reimbursement_tracker() v'))[0].v;};
 const get=async n=>(await read()).find(c=>c.case_id===id(n));
 const alerts=async()=>{await role(u);return (await q('select read_my_typed_recovery_alerts() v'))[0].v;};
 const configure=async(n,c,scope,review,due,confirmed=true)=>{await role(u);return q('select configure_recovery_alert($1,$2,$3,$4,$5,true,$6)',[id(n),scope,id(c),review,due,confirmed]);};
 const act=async(n,a,k,d)=>{await role(u);return q('select act_recovery_alert($1,$2,$3,$4)',[id(n),a.id,k,d]);};
 await make(100,'third_party','Synthetic third-party bill');await link(100,110,13,'outlay','20.00');
 assert.equal((await get(100)).classification,'reimbursable_outlay');assert.equal((await get(100)).remaining_minor,'2000');
 await make(101,'lending','Synthetic independently documented loan');await link(101,111,10,'outlay','100.01');await link(101,112,11,'return','40.01');
 assert.equal((await get(101)).classification,'personal_loan_receivable');assert.equal((await get(101)).remaining_minor,null);
 await role(cust,'finova_source_custodian');let d=(await q('select exception_economic_retain($1,$2,$3::jsonb,$4::bytea[]) v',[id(200),u,JSON.stringify({case_id:id(101),mode:'refundable_principal',basis_sha:sha(agreement),documents:docs.map(b=>({sha:sha(b)}))}),docs]))[0].v;await role(rev,'finova_source_reviewer');await q('select exception_economic_confirm($1,$2,$3::bytea[])',[id(200),d,docs]);await role(u);await q('select exception_economic_apply($1,$2)',[id(200),d]);assert.equal((await get(101)).remaining_minor,'6000');
 assert.equal((await get(50)).classification,'owed_liability');assert.equal((await get(50)).recorded_balance_minor,'27550');assert.equal((await get(50)).remaining_minor,null);assert.equal(await get(51),undefined);assert.equal(await get(52),undefined);
 assert.deepEqual(await alerts(),[]);await assert.rejects(()=>configure(300,100,'verified_source_review',null,yesterday,false),/explicitly confirmed/);
 await configure(300,100,'verified_source_review',null,yesterday);await configure(301,101,'verified_source_review',day,null);await configure(302,50,'existing_liability',null,day);
 let rows=await alerts();assert.equal(rows.length,3);assert.equal(rows.find(a=>a.case_id===id(100)).kind,'overdue');assert.equal(rows.find(a=>a.case_id===id(101)).kind,'followup');assert.equal(rows.find(a=>a.case_id===id(50)).kind,'due');
 let loan=rows.find(a=>a.case_id===id(101));await act(310,loan,'snooze',tomorrow);assert.equal((await alerts()).find(x=>x.id===loan.id).active,false);let debt=rows.find(a=>a.case_id===id(50));await act(311,debt,'ack',null);assert.equal((await alerts()).find(x=>x.id===debt.id).acknowledged,true);await act(311,debt,'ack',null);
 await link(100,115,15,'return','20.00');assert.equal((await get(100)).state,'settled');assert.equal((await alerts()).some(x=>x.case_id===id(100)),false);
 await role(u);await q('select exception_void_evidence($1,$2,true)',[id(115),'Synthetic refund receipt reversed for review']);assert.equal((await get(100)).remaining_minor,'2000');assert.equal((await alerts()).some(x=>x.case_id===id(100)),true);
 await link(101,113,12,'return','60.00');assert.equal((await get(101)).state,'loan_terms_or_settlement_held');await role(cust,'finova_source_custodian');let d2=(await q('select exception_economic_retain($1,$2,$3::jsonb,$4::bytea[]) v',[id(201),u,JSON.stringify({case_id:id(101),mode:'refundable_principal',basis_sha:sha(agreement),documents:docs.map(b=>({sha:sha(b)}))}),docs]))[0].v;await role(rev,'finova_source_reviewer');await q('select exception_economic_confirm($1,$2,$3::bytea[])',[id(201),d2,docs]);await role(u);await q('select exception_economic_apply($1,$2)',[id(201),d2]);assert.equal((await get(101)).state,'settled');assert.equal((await alerts()).some(x=>x.case_id===id(101)),false);
 await role(u);await q('select exception_economic_reverse($1,$2,true)',[id(201),'Synthetic review reversal']);assert.equal((await get(101)).state,'loan_terms_or_settlement_held');await q('select exception_economic_reverse($1,$2,true)',[id(200),'Synthetic review reversal']);
 await role(u);assert.equal((await q('select record_typed_recovery_intent($1,$2,$3,$4,$5) v',[id(17),'Synthetic loan marker','25.00',null,'personal_loan_receivable']))[0].v.status,'marked_unverified');
 await assert.rejects(()=>q('select record_reimbursement_intent($1,$2,$3,$4)',[id(17),'Synthetic loan marker','25.00',null]),/Existing marker differs/);await make(102,'third_party','Synthetic wrong category');await assert.rejects(()=>link(102,117,17,'outlay','40.00'),/Typed recovery marker/);
 await role(u);const marked=(await read()).find(x=>x.scope==='marked_payment');assert.equal(marked.classification,'personal_loan_receivable');assert.equal(marked.remaining_minor,null);
 await role(member);assert.deepEqual((await q('select read_my_reimbursement_tracker() v'))[0].v,[]);assert.deepEqual((await q('select read_my_typed_recovery_alerts() v'))[0].v,[]);await assert.rejects(()=>q('select act_recovery_alert($1,$2,$3,$4)',[id(999),loan.id,'ack',null]),/Approved owner/);
 await db.exec('reset role');assert.equal((await q("select jsonb_agg(to_jsonb(t)-'updated_at' order by id)::text v from transactions t"))[0].v,baseline);

 if(process.env.FINOVA_TYPED_RECOVERY_BROWSER_DIST){
  const dist=process.env.FINOVA_TYPED_RECOVERY_BROWSER_DIST,base='http://127.0.0.1:5413',mime={js:'application/javascript',mjs:'application/javascript',css:'text/css',html:'text/html',json:'application/json',svg:'image/svg+xml',woff2:'font/woff2'};
  const browser=await chromium.launch({executablePath:'/tmp/chromium',headless:true,args:['--no-sandbox','--disable-dev-shm-usage']});
  let rpcCalls=0;
  const readRpc=new Set(['read_my_reimbursement_tracker','read_my_typed_recovery_alerts','read_my_recovery_alert_configs']);
  const writeSpecs={record_reimbursement_followup:['p_id','p_scope','p_case','p_review_on','p_note'],configure_recovery_alert:['p_id','p_scope','p_case','p_review_on','p_due_on','p_enabled','p_due_confirmed'],act_recovery_alert:['p_id','p_alert','p_action','p_snoozed_until']};
  const b64=x=>Buffer.from(JSON.stringify(x)).toString('base64url');
  const tokenFor=uid=>b64({alg:'HS256',typ:'JWT'})+'.'+b64({sub:uid,aud:'authenticated',role:'authenticated',exp:Math.floor(Date.now()/1000)+3600})+'.localtest';
  try{
   for(const [width,uid] of [[390,u],[1280,u],[390,member],[1280,member]]){
    const page=await browser.newPage({viewport:{width,height:900}}),email='synthetic@localhost.invalid',token=tokenFor(uid),user={id:uid,aud:'authenticated',role:'authenticated',email,email_confirmed_at:'2026-01-01T00:00:00Z',app_metadata:{provider:'email',providers:['email']},user_metadata:{},created_at:'2026-01-01T00:00:00Z'};let queue=Promise.resolve(),blockedExternal=0;
    await page.route('**/*',route=>{
     const req=route.request(),url=new URL(req.url()),path=url.pathname,json=(body,status=200)=>route.fulfill({status,contentType:'application/json',body:JSON.stringify(body)});
     if(url.origin!==base){blockedExternal++;return route.abort();}
     if(!path.startsWith('/auth/')&&!path.startsWith('/rest/')&&!path.startsWith('/functions/')){const f0=join(dist,decodeURIComponent(path)),f=existsSync(f0)&&statSync(f0).isFile()?f0:join(dist,'index.html');return route.fulfill({status:200,contentType:mime[extname(f).slice(1)]||'application/octet-stream',body:readFileSync(f)});}
     const job=queue.then(async()=>{try{
      if(path.startsWith('/auth/v1/token'))return json({access_token:token,token_type:'bearer',expires_in:3600,expires_at:Math.floor(Date.now()/1000)+3600,refresh_token:'local-only',user});if(path==='/auth/v1/user')return json(user);
      if(path==='/rest/v1/rpc/ensure_own_user_profile'||path==='/rest/v1/users'){await db.exec('reset role');return json((await q('select * from public.users where id=$1',[uid]))[0]);}
      if(path==='/rest/v1/rpc/read_finova_approved_access')return json(true);
      if(path==='/rest/v1/rpc/read_my_cross_refund_hold')return json({held:false,categories:[]});
      if(path.startsWith('/rest/v1/rpc/')){
       const name=path.split('/').at(-1);
       if(readRpc.has(name)||writeSpecs[name]){
        await role(uid);rpcCalls++;const v=req.postDataJSON()??{},args=(writeSpecs[name]??[]).map(k=>v[k]??null);
        return json((await q('select public.'+name+'('+args.map((_,i)=>'$'+(i+1)).join(',')+') v',args))[0].v);
       }
       return json([]);
      }
      if(path.startsWith('/rest/v1/')&&['GET','HEAD'].includes(req.method()))return json([]);
      return json({message:'Non-recovery write forbidden in isolated UAT'},403);
     }catch(e){return json({message:e.message,code:'42501'},403);}});queue=job.catch(()=>{});return job;
    });
    await page.goto(base+'/#Dashboard',{waitUntil:'domcontentloaded'});
    await page.locator('input[type=email]').fill(email);await page.locator('input[type=password]').fill('local-test-only');await page.getByRole('button',{name:'Log In',exact:true}).click();await page.getByRole('main',{name:'Main content'}).waitFor({timeout:60000});
    const tracker=page.getByRole('region',{name:'Reimbursement tracker'}),alertBox=page.getByRole('region',{name:'Recovery follow-up notifications'});
    if(uid===u){
     await tracker.getByRole('heading',{name:'Reimbursable payments · مدفوعات عن الغير'}).waitFor({timeout:60000});await tracker.getByRole('heading',{name:'Personal loans given · تسليف للغير'}).waitFor();await tracker.getByRole('heading',{name:'My liabilities · ديوني'}).waitFor();
     await tracker.getByText('20.00 SAR',{exact:true}).first().waitFor();await tracker.getByText('Existing recorded debt entries: 1',{exact:true}).waitFor();await tracker.getByText('275.50 SAR',{exact:false}).first().waitFor();
     const thirdAlert=alertBox.locator('article').filter({hasText:'Synthetic third-party bill'}).first();
     if(width===390){
      await thirdAlert.getByText('Confirmed due date passed',{exact:false}).waitFor();await thirdAlert.getByRole('button',{name:'Open case'}).click();await page.getByRole('heading',{name:'Transactions',exact:true}).waitFor({timeout:60000});
      const detail=page.getByRole('region',{name:'Reimbursement tracker'}),third=detail.locator('article').filter({hasText:'Synthetic third-party bill'}).first();await third.getByRole('button',{name:'Set manual follow-up'}).click();
      await detail.getByLabel('Next review date (optional)').fill(tomorrow);await detail.getByLabel('Follow-up note').fill('Synthetic UAT follow-up; no external message');await detail.getByRole('button',{name:'Save review reminder'}).click();await detail.getByText('Follow-up recorded in Finova only.',{exact:false}).waitFor();
      await page.goto(base+'/#Dashboard',{waitUntil:'domcontentloaded'});await alertBox.locator('article').filter({hasText:'Synthetic third-party bill'}).first().getByRole('button',{name:'Snooze',exact:true}).click();await alertBox.getByLabel('Snooze until').fill(tomorrow);await alertBox.getByRole('button',{name:'Save snooze'}).click();await alertBox.getByText('Alert snoozed until selected date.',{exact:true}).waitFor();
     }else{
      await alertBox.getByLabel('Show snoozed').check();await alertBox.locator('article').filter({hasText:'Synthetic third-party bill'}).getByText('Snoozed until '+tomorrow,{exact:false}).waitFor();await tracker.getByText('Synthetic UAT follow-up; no external message',{exact:false}).waitFor();
     }
     assert(await page.evaluate(()=>document.documentElement.scrollWidth<=innerWidth));
    }else{assert.equal(await tracker.count(),0);assert.equal(await alertBox.count(),0);}
    await queue;console.log('PASS actual typed recovery dashboard/drilldown',width,uid===u?'owner':'member',blockedExternal);await page.close();
   }
  }finally{await browser.close();}
  await db.exec('reset role');assert.equal((await q("select jsonb_agg(to_jsonb(t)-'updated_at' order by id)::text v from transactions t"))[0].v,baseline);
  console.log('PASS typed recovery actual built app, persistent follow-up and snooze, no ledger mutation',rpcCalls);
 }
 console.log('PASS exact typed reimbursement/loan/debt separation, independent partial/full principal, reversals, private mark collision, explicitly configured follow-up/due/overdue, snooze/ack dedup, settlement suppression, member privacy and original cash book');
}catch(e){console.error(e.message,e.where??'');process.exitCode=1;}finally{await db.exec('reset role');await db.close();}
