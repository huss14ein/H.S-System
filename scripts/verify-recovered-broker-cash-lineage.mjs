import assert from 'node:assert/strict';
import {readFileSync,mkdtempSync,rmSync} from 'node:fs';import {tmpdir} from 'node:os';import {join} from 'node:path';import {spawnSync} from 'node:child_process';import {createHash} from 'node:crypto';import {PGlite} from '@electric-sql/pglite';
const uid=n=>'00000000-0000-4000-8000-'+String(n).padStart(12,'0'),owner=uid(1),cust=uid(2),reviewer=uid(3),other=uid(4),member=uid(5),account=uid(9),port=uid(10),mark=uid(31),sourceReview=uid(40),cashId=uid(41),depId=uid(42);
const temp=mkdtempSync(join(tmpdir(),'dated-cash-lineage-')),dbDir=join(temp,'db'),sha=b=>createHash('sha256').update(b).digest('hex');
for(const script of [process.env.FINOVA_NOTICE_PREDECESSOR_TEST||'scripts/verify-recovered-broker-dividend-notice.mjs',process.env.FINOVA_RESOLUTION_PREDECESSOR_TEST||'scripts/verify-recovered-broker-dividend-notice-resolution.mjs']){const p=spawnSync(process.execPath,[script],{env:{...process.env,FINOVA_NOTICE_DB:dbDir},encoding:'utf8'});assert.equal(p.status,0,p.stderr);}
const db=new PGlite(dbDir),q=(s,p=[])=>db.query(s,p),scalar=async(s,p=[])=>Object.values((await q(s,p)).rows[0])[0],role=async(r,u)=>{await db.exec('reset role');await q("select set_config('app.uid',$1,false)",[u]);await db.exec('set role '+r);};
try{
 await db.exec(`alter table accounts add column updated_at timestamptz default '2026-01-02T12:00:00+03:00';create table account_shares(account_id uuid);
 alter table investment_transactions add column updated_at timestamptz default '2026-01-02T12:00:00+03:00';
 alter table broker_statement_snapshots add column gross_deposits numeric default 100;alter table broker_statement_snapshots add column gross_withdrawals numeric default 0;update broker_statement_snapshots set net_capital=100,gain_loss=77.12345;
 alter table verified_native_nontrade_facts add column prior_row jsonb;update verified_native_nontrade_facts f set prior_row=(select to_jsonb(i) from investment_transactions i where i.id=f.legacy_transaction_id);
 create table verified_native_capital_membership_batches(id uuid,user_id uuid,account_id uuid,groups jsonb);create table verified_native_capital_membership_revocations(batch_id uuid);
 create function public.is_native_economic_capital(i public.investment_transactions) returns boolean language sql immutable as $$select i.type in('deposit','withdrawal')$$;
 insert into investment_transactions(id,user_id,account_id,portfolio_id,type,symbol,date,total,currency) values('${depId}','${owner}','${account}','${port}','deposit','CASH','2026-01-01',100,'SAR');`);
 const gcd=readFileSync(process.env.FINOVA_GCD_SQL||'supabase/migrations/20261223151000_exact_execution_evidence_writer.sql','utf8');
 await db.exec(gcd.slice(gcd.indexOf('create function public.exact_numeric_gcd'),gcd.indexOf('create function public.preview_exact_execution_evidence')));
 await db.exec(readFileSync(process.env.FINOVA_BROKER_LINEAGE_SOURCE_SQL||'supabase/test-only/recovered_broker_native_source_review.sql','utf8'));
 await db.exec(readFileSync(process.env.FINOVA_CASH_LINEAGE_SQL||'supabase/test-only/recovered_broker_cash_lineage.sql','utf8'));
 const pdf=Buffer.from('synthetic statement PDF'),op=Buffer.from('synthetic opening image'),shaPdf=sha(pdf),shaOp=sha(op);
 const mk=(sequence,kind,symbol,amount,running,quantity=null,price=null,date='2026-01-01T12:00:00')=>({sequence,kind,symbol,amount_sar:amount,running_sar:running,quantity,price,datetime:date,extraction_hash:sha('row '+sequence),source_document:shaPdf,printed_page:'3',source_row:String(sequence),currency:'SAR'});
 const rows=[mk(1,'deposit','CASH','100.00000','100.00000'),mk(2,'buy','SYN','-12.00000','88.00000','6','2'),mk(3,'buy','OTHER','-20.75155','67.24845','10','2.075155'),mk(4,'dividend','SYN','9.87500','77.12345',null,null,'2026-01-02T09:00:00')];
 const manifest={scope:'reviewed_complete_original_broker_source_recovery',document_pdf_sha:shaPdf,document_opening_sha:shaOp,neutral_owner_confirmation_hash:'c'.repeat(64),mark_hold_confirmation_hash:'d'.repeat(64),opening_sar:'0.00000',source_start:'2026-01-01',source_end:'2026-01-02',closing_sar:'77.12345',source_counts:{deposit:1,buy:2,dividend:1},expected_rows:4,capital_groups:[],supplemental_capital:[{sequence:1,legacy_id:depId,review_basis:'recovered_source_occurrence_existing_book_no_new_cash',expected_book_date:'2026-01-01',expected_book_version:'2026-01-02T12:00:00+03:00'}],nontrade_map:[{batch_id:uid(14),prior_source_hash:'b'.repeat(64),sequences:[4]}],split_commits:[],aliases:[],mark_id:mark,mark_hash:'a'.repeat(64)};
 const mf=JSON.stringify(manifest),rs=JSON.stringify(rows),dg=await scalar("select encode(sha256(convert_to(jsonb_build_array($1::jsonb,$2::jsonb)::text,'UTF8')),'hex')",[mf,rs]);
 const project='select public.rbr_project($1,$2,$3,$4::jsonb,$5::jsonb)';const args=[owner,account,port,mf,rs];const original=await scalar(project,args);assert.deepEqual(original.gain,{n:'1542469',d:'20000'});
 await role('finova_source_custodian',cust);await scalar('select public.retain_recovered_broker_source_review($1,$2,$3,$4,$5::jsonb,$6::jsonb,$7::bytea,$8::bytea,$9)',[sourceReview,owner,account,port,mf,rs,pdf,op,dg]);
 await role('finova_source_reviewer',reviewer);assert((await scalar('select public.confirm_recovered_broker_source_review($1,$2::jsonb,$3::jsonb,$4::bytea,$5::bytea,$6)',[sourceReview,mf,rs,pdf,op,dg])).persisted);
 await db.exec('reset role');await q("update accounts set balance=79.00,updated_at='2026-01-03T15:30:00+03:00' where id=$1",[account]); // separate synthetic reconciled balance only
 await assert.rejects(q(project,args),/Historical independently confirmed/);
 const receipt=await scalar('select source_identity from recovered_broker_observed_native_dividend_receipts');const originalCashSource=Buffer.from('synthetic independent owner available cash observation 79.00');
 const plan={scope:'independent_dated_cash_observation_not_equity_roi_not_transaction',account_id:account,portfolio_id:port,historical_mark_id:mark,previous_id:null,source_sha256:sha(originalCashSource),source_message_id:'synthetic-cash-source-1',observed_at:'2026-01-03T15:30:00+03:00',observed_cash_sar:'79.00',expected_account_version:'2026-01-03T15:30:00+03:00',receipt_source_ids:[receipt]};
 const projected=await scalar('select public.project_recovered_broker_cash_lineage($1,$2::jsonb)',[owner,JSON.stringify(plan)]);
 assert.equal(projected.observed_receipt_total_sar,'1.13');assert.equal(projected.unclassified_observed_difference_sar,'0.74655');assert.equal(projected.current_roi_available,false);
 const bad=structuredClone(plan);bad.receipt_source_ids=[];await assert.rejects(q('select public.project_recovered_broker_cash_lineage($1,$2::jsonb)',[owner,JSON.stringify(bad)]),/receipt coverage/);
 await role('finova_source_custodian',cust);const retain='select public.retain_recovered_broker_cash_lineage($1,$2,$3::jsonb,$4::bytea)';const hash=await scalar(retain,[cashId,owner,JSON.stringify(plan),originalCashSource]);
 await role('finova_source_reviewer',cust);const confirm='select public.confirm_recovered_broker_cash_lineage($1,$2,$3::bytea)';await assert.rejects(q(confirm,[cashId,hash,originalCashSource]),/Independent current/);
 await role('finova_source_reviewer',reviewer);assert.deepEqual(await scalar(confirm,[cashId,hash,originalCashSource]),projected);
 await db.exec('reset role');assert.deepEqual(await scalar(project,args),original);assert.equal(await scalar('select balance::text from accounts'),'79.00');
 await role('authenticated',owner);const current=await scalar('select public.read_my_recovered_broker_cash_lineage()');assert.equal(current[0].observed_cash_sar,'79.00');assert.equal(current[0].current_roi_available,false);assert.equal((await scalar('select public.read_my_recovered_broker_source_reviews()'))[0].gain.n,original.gain.n);
 await role('authenticated',member);await assert.rejects(q('select public.read_my_recovered_broker_cash_lineage()'),/owner-only/);
 await db.exec('reset role');await q("update accounts set balance=77.12345,updated_at='2026-01-04T10:00:00+03:00' where id=$1",[account]);
 await assert.rejects(q(project,args),/Historical independently confirmed/); // no fallback even when cash coincidentally old
 await role('authenticated',owner);assert.equal((await scalar('select public.read_my_recovered_broker_cash_lineage()'))[0].status,'cash_observation_stale');
 await db.exec('reset role');await q("update accounts set balance=80.00,updated_at='2026-01-04T11:00:00+03:00' where id=$1",[account]);
 const src2=Buffer.from('synthetic another independent observed 80.00'),p2={...plan,source_sha256:sha(src2),source_message_id:'synthetic-cash-source-2',previous_id:cashId,observed_at:'2026-01-04T11:00:00+03:00',observed_cash_sar:'80.00',expected_account_version:'2026-01-04T11:00:00+03:00',receipt_source_ids:[]};
 const p2obs=await scalar('select public.project_recovered_broker_cash_lineage($1,$2::jsonb)',[owner,JSON.stringify(p2)]);assert.equal(p2obs.unclassified_observed_difference_sar,'1.00');
 await role('finova_source_custodian',cust);const d2=await scalar(retain,[uid(44),owner,JSON.stringify(p2),src2]);await role('finova_source_reviewer',reviewer);await scalar(confirm,[uid(44),d2,src2]);await db.exec('reset role');assert.deepEqual(await scalar(project,args),original);
 // Historic trade/holding drift still fails even with a valid current cash anchor.
 await q("update holdings set quantity=7 where symbol='SYN'");await assert.rejects(q(project,args),/All actual holdings/);
 console.log('PASS synthetic exact source historic ROI unchanged across two independent cash observations, source receipt once, neutral difference not transaction, stale current and historic drift fail closed, no current ROI');
}finally{await db.close();rmSync(temp,{recursive:true,force:true});}

