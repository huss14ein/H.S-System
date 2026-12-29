import {PGlite} from '@electric-sql/pglite';import {chromium} from 'playwright';import fs from 'node:fs';import http from 'node:http';import path from 'node:path';import assert from 'node:assert/strict';
const [sourceFile,dbPath]=process.argv.slice(2);const source=JSON.parse(fs.readFileSync(sourceFile,'utf8'));
const db=new PGlite(dbPath);const owner='00000000-0000-4000-8000-000000000001';
await db.exec(`create role anon;create role authenticated;create schema auth; create table auth.users(id uuid primary key);create function auth.uid() returns uuid language sql as $$select nullif(current_setting('request.jwt.claim.sub',true),'')::uuid$$;
create table public.users(id uuid primary key,approved boolean,role text);
create table public.liabilities(id uuid primary key,user_id uuid not null references auth.users(id),name text,type text,amount numeric(18,4),status text);
create table public.accounts(id uuid primary key,user_id uuid,balance numeric);
create table public.transactions(id uuid primary key,user_id uuid,amount numeric);
insert into auth.users values('${owner}');insert into public.users values('${owner}',true,'Admin');select set_config('request.jwt.claim.sub','${owner}',false);`);
await db.exec(fs.readFileSync('supabase/migrations/20260424120000_add_installment_payments_core.sql','utf8'));await db.exec(fs.readFileSync('supabase/test-only/recovered_imported_installment_obligations.sql','utf8'));
let rpc=0;const server=http.createServer(async(req,res)=>{try {
 if(req.url.startsWith('/rest/v1/rpc/')){
 rpc++;let body='';for await(const c of req)body+=c;const p=JSON.parse(body||'{}');let out;
 if(req.url==='/rest/v1/rpc/read_imported_installment_obligations')out=(await db.query('select * from public.read_imported_installment_obligations()')).rows;
 else if(req.url==='/rest/v1/rpc/import_existing_installment')out=(await db.query('select public.import_existing_installment($1,$2,$3,$4,$5,$6,$7,$8,$9) id',[p.p_provider,p.p_merchant,p.p_sequence,p.p_minor,p.p_snapshot,p.p_due,p.p_relative_days,p.p_sha,p.p_ordinal])).rows[0].id;
 else throw new Error('Unrecognized RPC');
 res.setHeader('Content-Type','application/json');res.end(JSON.stringify(out));return;
 }
 const u=req.url==='/'?'obligation-uat.html':req.url.replace(/^\//,'');const file=path.join('dist-obligation-uat',u);if(!fs.existsSync(file)){res.statusCode=404;res.end();return;}res.setHeader('Content-Type',u.endsWith('.js')?'text/javascript':'text/html');res.end(fs.readFileSync(file));
 }catch(e){res.statusCode=400;res.setHeader('Content-Type','application/json');res.end(JSON.stringify({message:e.message}));}});
await new Promise(resolve=>server.listen(5437,'127.0.0.1',resolve));
const browser=await chromium.launch({executablePath:'/tmp/chromium',headless:true,args:['--no-sandbox','--disable-dev-shm-usage']});
try{
 const p=await browser.newPage({viewport:{width:390,height:844}});let external=0;
 await p.route('**/*',route=>{if(!route.request().url().startsWith('http://127.0.0.1:5437/')){external++;return route.abort();}return route.continue();});
 await p.goto('http://127.0.0.1:5437/');await p.getByText('Outstanding: 0.00 SAR').waitFor();
 for(const r of source.rows){
 await p.getByLabel('Merchant',{exact:true}).fill(r[0]);await p.getByLabel('Provider installment number').fill(String(r[1]));let n=BigInt(r[2]);await p.getByLabel('Outstanding SAR').fill(`${n/100n}.${String(n%100n).padStart(2,'0')}`);await p.getByLabel('Source snapshot date').fill(source.snapshot);await p.getByLabel('Due date',{exact:true}).fill(r[3]);await p.getByLabel('Days from snapshot').fill(String(r[4]));await p.getByLabel('Source SHA-256').fill(source.sha);await p.getByLabel('Source occurrence number').fill(String(r[5]));await p.getByRole('checkbox').check();await p.getByRole('button',{name:'Import existing obligation'}).click();await p.getByText(`TAMARA · ${r[0]}`,{exact:true}).waitFor();
 }
 const total=source.rows.reduce((a,r)=>a+BigInt(r[2]),0n);const display=`Outstanding: ${total/100n}.${String(total%100n).padStart(2,'0')} SAR`;
 await p.getByText(display,{exact:true}).waitFor();await p.reload();await p.getByText(display,{exact:true}).waitFor();
 await p.setViewportSize({width:1280,height:900});await p.reload();await p.getByText(display,{exact:true}).waitFor();
 assert.equal(external,0);const q=await db.query("select (select count(*) from transactions)::int tx,(select count(*) from accounts)::int accounts,(select count(*) from ledger_entries)::int postings,(select sum(amount) from liabilities)::text liabilities");
 assert.deepEqual(q.rows[0],{tx:0,accounts:0,postings:0,liabilities:(-Number(total)/100).toFixed(4)});
 console.log(JSON.stringify({actualBrowser:'mobile390/desktop1280',rpc,external,sourceObligations:2,totalMinor:total.toString(),persisted: q.rows[0]}));
}finally{await browser.close();server.close();await db.close();}
