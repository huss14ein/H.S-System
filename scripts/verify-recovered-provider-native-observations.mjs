import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {createHash} from 'node:crypto';
import {PGlite} from '@electric-sql/pglite';
// Synthetic only; actual connector responses and the separate original provider report are
// privately reviewed outside this generic repository regression.
const db=new PGlite(),owner='00000000-0000-4000-8000-000000000001',cust='00000000-0000-4000-8000-000000000002',rev='00000000-0000-4000-8000-000000000003',other='00000000-0000-4000-8000-000000000004',account='00000000-0000-4000-8000-000000000005',portfolio='00000000-0000-4000-8000-000000000006',holding='00000000-0000-4000-8000-000000000007',id='00000000-0000-4000-8000-000000000008';
const q=(sql,p=[])=>db.query(sql,p),scalar=async(sql,p=[])=>Object.values((await q(sql,p)).rows[0])[0],setRole=async(role,uid)=>{await db.exec('reset role');await q("select set_config('app.uid',$1,false)",[uid]);await db.exec('set role '+role)},hash=b=>createHash('sha256').update(b).digest('hex');
try{
 await db.exec(`create schema auth;create role anon;create role authenticated;create role service_role;create table auth.users(id uuid primary key);create function auth.uid() returns uuid language sql stable as $$select nullif(current_setting('app.uid',true),'')::uuid$$;
 create table users(id uuid primary key,role text,approved boolean,signup_rejected boolean);insert into auth.users values('${owner}'),('${cust}'),('${rev}'),('${other}');insert into users values('${owner}','admin',true,false),('${other}','admin',true,false);
 create table accounts(id uuid primary key,user_id uuid,type text,currency text,owner text,balance numeric);create table account_shares(account_id uuid);
 create table investment_portfolios(id uuid primary key,user_id uuid,account_id uuid,name text,currency text,owner text);
 create table holdings(id uuid primary key,user_id uuid,portfolio_id uuid,symbol text,quantity numeric,avg_cost numeric,current_value numeric,holding_type text,price_updated_at timestamptz,updated_at timestamptz);
 insert into accounts values('${account}','${owner}','Investment','SAR',null,7.888);
 insert into investment_portfolios values('${portfolio}','${owner}','${account}','Synthetic','SAR',null);
 insert into holdings values('${holding}','${owner}','${portfolio}','EXAMPLE',2.3,2.0,4.6,'fund',null,'2026-01-01T00:00:00Z');`);
 const deps=readFileSync('supabase/migrations/20261223151000_exact_execution_evidence_writer.sql','utf8'),start=deps.indexOf('create function public.deny_exact_execution_evidence_mutation');
 await db.exec(deps.slice(start,start+deps.slice(start).indexOf('end;$$;')+7));
 await db.exec(readFileSync('supabase/test-only/recovered_provider_native_observations.sql','utf8'));
 const native={totalValue:5.27037,totalMarketValue:5.27037,totalCost:6.12,unrealizedGainLoss:-0.8496,cashBalance:0};
 const payload={source:'asset_management',found:true,asOf:'2026-01-02T01:02:03.123456789Z',reference:'00000000-0000-4000-8000-000000000009',disclaimerAr:'Synthetic source only',summary:native,portfolios:[{currency:'SAR',totalsSar:native,totalsInPortfolioCurrency:native,holdings:[{symbol:'SYN',productName:'Synthetic fund',currency:'SAR',units:2.31,unitMarketPrice:2.281545454545454545,unitCostPrice:2.65,totalCost:6.12,marketValue:5.27037,unrealizedGainLoss:-0.8496,exchangeRate:1}]}]};
 // Use exactly finite decimal quantity × price. The separately reported P/L deliberately differs.
 payload.portfolios[0].holdings[0].unitMarketPrice=2.281;payload.portfolios[0].holdings[0].marketValue=5.26911;payload.summary.totalMarketValue=5.26911;payload.summary.totalValue=5.26911;
 const bytes=Buffer.from(JSON.stringify(payload)),m={scope:'reviewed_native_provider_observation_no_economics',source_type:payload.source,source_identity:payload.reference,source_sha256:hash(bytes),book_account_id:account,book_portfolio_id:portfolio,book_map:[{source_key:'SYN',holding_id:holding,book_symbol:'EXAMPLE',expected_book_quantity:'2.3',expected_book_version:'2026-01-01T00:00:00Z'}]};
 const mf=JSON.stringify(m),pd=JSON.stringify(payload),dg=await scalar("select encode(sha256(convert_to(jsonb_build_array($1::jsonb,$2::jsonb)::text,'UTF8')),'hex')",[mf,pd]);
 const projected=await scalar('select public.rpn_project($1,$2::jsonb,$3::jsonb)',[owner,mf,pd]);assert.equal(projected.computed_market_less_source_cost,'-0.85089');assert.equal(projected.source_reported_unrealized,'-0.8496');assert.equal(projected.source_reported_minus_computed,'0.00129');assert.equal(projected.complete_roi_available,false);assert.equal(projected.positions[0].quantity_difference,'0.01');
 const tamper=structuredClone(payload);tamper.portfolios[0].holdings[0].marketValue=5.27;await assert.rejects(q('select public.rpn_project($1,$2::jsonb,$3::jsonb)',[owner,mf,JSON.stringify(tamper)]),/Distinct exact native position/);
 await setRole('finova_source_custodian',cust);const retain="select public.retain_recovered_provider_native_observation($1,$2,$3::jsonb,$4::jsonb,$5::bytea,$6)";const confirm="select public.confirm_recovered_provider_native_observation($1,$2::jsonb,$3::jsonb,$4::bytea,$5)";
 await assert.rejects(q(retain,[id,owner,mf,pd,Buffer.from('bad'),dg]),/Exact source bytes/);assert.equal((await scalar(retain,[id,owner,mf,pd,bytes,dg])).status,'retained_native_source_observation');assert.equal((await scalar(retain,[id,owner,mf,pd,bytes,dg])).status,'already_retained');
 await setRole('authenticated',owner);assert.deepEqual(await scalar('select public.read_my_recovered_provider_native_observations()'),[]);
 await setRole('finova_source_reviewer',cust);await assert.rejects(q(confirm,[id,mf,pd,bytes,dg]),/Separate exact source confirmation/);
 await setRole('finova_source_reviewer',rev);assert((await scalar(confirm,[id,mf,pd,bytes,dg])).persisted);
 await setRole('authenticated',other);assert.deepEqual(await scalar('select public.read_my_recovered_provider_native_observations()'),[]);
 await setRole('authenticated',owner);assert.equal((await scalar('select public.read_my_recovered_provider_native_observations()'))[0].complete_roi_available,false);
 await db.exec('reset role;begin;update holdings set quantity=2.31');await setRole('authenticated',owner);const stale=(await scalar('select public.read_my_recovered_provider_native_observations()'))[0];assert.equal(stale.status,'source_observation_scope_stale');assert.equal(stale.source_total,undefined);await db.exec('rollback;reset role');
 assert.equal(await scalar('select balance::text from accounts'),'7.888');assert.equal(await scalar('select quantity::text from holdings'),'2.3');
 console.log('PASS synthetic native provider exact source vs calculated P/L, immutable scoped review, owner isolation, stale and no accounting mutation');
}finally{await db.close();}
