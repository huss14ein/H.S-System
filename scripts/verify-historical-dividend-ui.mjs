import {chromium} from '@playwright/test';
import {createServer} from 'vite';
import react from '@vitejs/plugin-react';
import {PGlite} from '@electric-sql/pglite';
import {readFileSync} from 'node:fs';
import assert from 'node:assert/strict';
const db=new PGlite();
const uid='11111111-1111-1111-1111-111111111111';
const account='22222222-2222-2222-2222-222222222222',portfolio='33333333-3333-3333-3333-333333333333',anchor='44444444-4444-4444-4444-444444444444';
await db.exec(`
CREATE ROLE anon; CREATE ROLE authenticated; CREATE SCHEMA auth;
CREATE TABLE auth.users(id uuid PRIMARY KEY);
CREATE FUNCTION auth.uid() RETURNS uuid LANGUAGE sql AS $$SELECT '${uid}'::uuid$$;
GRANT USAGE ON SCHEMA auth TO authenticated; GRANT EXECUTE ON FUNCTION auth.uid() TO authenticated;
CREATE TABLE public.accounts(id uuid PRIMARY KEY,user_id uuid,type text,balance numeric,currency text,owner text);
CREATE TABLE public.investment_portfolios(id uuid PRIMARY KEY,user_id uuid,account_id uuid,owner text);
CREATE TABLE public.users(id uuid PRIMARY KEY,role text,approved boolean,signup_rejected boolean);
CREATE TABLE public.reconciliation_adjustments(id uuid PRIMARY KEY,user_id uuid,entity_type text,entity_id uuid,
mechanism text,status text,reversed_by_adjustment_id uuid,effective_date date,actual_value numeric);
CREATE TABLE public.period_locks(user_id uuid,year_month text);
CREATE TABLE public.investment_transactions(id uuid PRIMARY KEY,user_id uuid,account_id uuid,portfolio_id uuid,date text,type text,
symbol text,quantity numeric,price numeric,total numeric,currency text,note text,idempotency_key text,UNIQUE(user_id,idempotency_key));
INSERT INTO auth.users VALUES ('${uid}');
INSERT INTO public.users VALUES ('${uid}','Admin',true,false);
INSERT INTO public.accounts VALUES ('${account}','${uid}','Investment',1234.56,'SAR',null);
INSERT INTO public.investment_portfolios VALUES ('${portfolio}','${uid}','${account}',null);
INSERT INTO public.reconciliation_adjustments VALUES ('${anchor}','${uid}','account','${account}','reconcile_balance','applied',null,(timezone('Asia/Riyadh',now()))::date,1234.56);
GRANT SELECT ON public.users TO authenticated;
`);
for(const table of ['accounts','investment_portfolios','reconciliation_adjustments','period_locks','investment_transactions']){
 await db.exec(`ALTER TABLE public.${table} ENABLE ROW LEVEL SECURITY; CREATE POLICY own ON public.${table} FOR ALL TO authenticated
 USING(user_id=auth.uid()) WITH CHECK(user_id=auth.uid()); GRANT SELECT,INSERT,UPDATE,DELETE ON public.${table} TO authenticated;`);
}
await db.exec(readFileSync('./supabase/migrations/20261222175351_historical_dividend_restoration.sql','utf8'));
await db.exec('SET ROLE authenticated');
process.env.VITE_SUPABASE_URL='http://127.0.0.1:54321';
process.env.VITE_SUPABASE_ANON_KEY='synthetic-key-no-production';
const server=await createServer({configFile:false,plugins:[react()],server:{host:'127.0.0.1',port:5188,strictPort:true}});
await server.listen();
let browser;
try{
 browser=await chromium.launch({executablePath:process.env.FINOVA_TEST_CHROMIUM || undefined,headless:true,args:['--no-sandbox']});
 const page=await browser.newPage();
 let applied=0,reversed=0;
 await page.route('http://127.0.0.1:54321/**',async route=>{
  const req=route.request(); const url=new URL(req.url());
  const headers={'access-control-allow-origin':'*','access-control-allow-headers':'*','access-control-allow-methods':'GET,POST,OPTIONS','content-type':'application/json'};
  if(req.method()==='OPTIONS') return route.fulfill({status:204,headers});
  try{
   let payload;
   if(url.pathname.endsWith('/rpc/restore_historical_dividends')){
    applied++;const p=req.postDataJSON();
    assert.equal(p.p_expected_balance,1234.56);assert.equal(p.p_anchor_id,anchor);
    payload=(await db.query('select public.restore_historical_dividends($1,$2,$3,$4,$5,$6::jsonb) result',
      [p.p_account_id,p.p_portfolio_id,p.p_anchor_id,p.p_expected_balance,p.p_batch_id,JSON.stringify(p.p_rows)])).rows[0].result;
   }else if(url.pathname.endsWith('/rpc/reverse_historical_dividend_batch')){
    reversed++; const p=req.postDataJSON();
    payload=(await db.query('select public.reverse_historical_dividend_batch($1,$2) result',[p.p_account_id,p.p_batch_id])).rows[0].result;
   }else if(url.pathname.endsWith('/historical_dividend_restorations')){
    payload=(await db.query('select batch_id,posted_date,symbol,currency,amount,reversed_at,anchor_date from public.historical_dividend_restorations where account_id=$1 order by posted_date desc',[account])).rows;
   }else {return route.fulfill({status:404,headers,body:'{"message":"Fixture route not configured"}'});}
   await route.fulfill({status:200,headers,body:JSON.stringify(payload)});
  }catch(e){await route.fulfill({status:400,headers,body:JSON.stringify({message:String(e.message)})})}
 });
 await page.goto('http://127.0.0.1:5188/e2e/fixtures/historical-dividend.html');
 await page.getByText('Verified historical dividend restoration',{exact:true}).click();
 await page.locator('select').first().selectOption(portfolio);
 const rows=[{source_hash:'a'.repeat(64),posted_date:'2025-02-11',symbol:'TST',currency:'SAR',amount:15.1234}];
 await page.locator('textarea').fill(JSON.stringify(rows));
 await page.getByRole('button',{name:'Review rows',exact:true}).click();
 await page.getByText('1 historical dividends · current cash change 0').waitFor();
 await page.getByRole('button',{name:'Restore this verified batch'}).click();
 await page.getByRole('button',{name:'Cancel',exact:true}).click();
 assert.equal(applied,0);
 await page.getByRole('button',{name:'Restore this verified batch'}).click();
 await page.getByRole('button',{name:'Restore verified history',exact:true}).click();
 await page.getByText('Historical dividends restored; current cash unchanged.').waitFor();
 await page.getByRole('button',{name:'Reverse batch',exact:true}).waitFor();
 assert.equal(applied,1);
 assert.equal(Number((await db.query('select count(*) n from investment_transactions')).rows[0].n),2);
 assert.equal(Number((await db.query('select balance from accounts where id=$1',[account])).rows[0].balance),1234.56);
 await page.getByRole('button',{name:'Reverse batch',exact:true}).click();
 await page.getByRole('button',{name:'Reverse entire batch',exact:true}).click();
 await page.getByText('Historical batch reversed; current cash unchanged.').waitFor();
 assert.equal(reversed,1);assert.equal(Number((await db.query('select count(*) n from investment_transactions')).rows[0].n),0);
 assert.equal(Number((await db.query('select balance from accounts where id=$1',[account])).rows[0].balance),1234.56);
 await page.getByRole('button',{name:'Switch fixture to restricted'}).click();
 assert.equal(await page.getByText('Verified historical dividend restoration',{exact:true}).count(),0);
 console.log('PASS: actual React panel → confirmed RPC → disposable PostgreSQL migration → audit refresh and reversal; cancellation, role gating, cash invariant.');
}finally{await browser?.close();await server.close();await db.close();}
