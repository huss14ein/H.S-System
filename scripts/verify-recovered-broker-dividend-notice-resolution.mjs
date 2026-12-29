import assert from 'node:assert/strict';
import {readFileSync,mkdtempSync,rmSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {spawnSync} from 'node:child_process';
import {createHash} from 'node:crypto';
import {PGlite} from '@electric-sql/pglite';
const uid=n=>'00000000-0000-4000-8000-'+String(n).padStart(12,'0'),cust=uid(2),reviewer=uid(3),other=uid(4),member=uid(5),review=uid(20),id=uid(30);
const temp=process.env.FINOVA_NOTICE_DB?null:mkdtempSync(join(tmpdir(),'notice-resolution-')),dbDir=process.env.FINOVA_NOTICE_DB||join(temp,'db');
if(temp){const child=spawnSync(process.execPath,[process.env.FINOVA_NOTICE_PREDECESSOR_TEST||'scripts/verify-recovered-broker-dividend-notice.mjs'],{env:{...process.env,FINOVA_NOTICE_DB:dbDir},encoding:'utf8'});assert.equal(child.status,0,child.stderr);}
const fx=process.env.FINOVA_NOTICE_RESOLUTION_SOURCE?JSON.parse(readFileSync(process.env.FINOVA_NOTICE_RESOLUTION_SOURCE,'utf8')):{mark:{id:uid(31),as_of_date:'2026-01-02',broker_cash:'77.12345',equities_value:'100',net_capital:'200',gain_loss:'-22.87655',mark_hash:'a'.repeat(64)},owner_message_id:'synthetic-owner-resolution',owner_reply_to_message_id:'synthetic-original',owner_confirmed_at:'2026-01-03T12:00:00+03:00',owner_text:'Synthetic exact confirmation: first same existing receipt, second new.'};
const db=new PGlite(dbDir),q=(s,p=[])=>db.query(s,p),scalar=async(s,p=[])=>Object.values((await q(s,p)).rows[0])[0],role=async(r,u)=>{await db.exec('reset role');await q("select set_config('app.uid',$1,false)",[u]);await db.exec('set role '+r);};
try{
 const source=await scalar('select to_jsonb(x) from recovered_broker_dividend_notice_reviews x where id=$1',[review]),owner=source.user_id;
 await db.exec('create table broker_statement_snapshots(id uuid primary key,user_id uuid,account_id uuid,portfolio_id uuid,currency text,as_of_date date,broker_cash numeric,equities_value numeric,net_capital numeric,gain_loss numeric,mark_hash text,supersedes_id uuid)');
 const m=fx.mark;await q("insert into broker_statement_snapshots values($1,$2,$3,$4,'SAR',$5,$6,$7,$8,$9,$10,null)",[m.id,owner,source.account_id,source.portfolio_id,m.as_of_date,m.broker_cash,m.equities_value,m.net_capital,m.gain_loss,m.mark_hash]);
 await db.exec(readFileSync(process.env.FINOVA_NOTICE_RESOLUTION_SQL||'supabase/test-only/recovered_broker_dividend_notice_resolution.sql','utf8'));
 const snap=()=>scalar("select jsonb_build_object('account',(select jsonb_agg(to_jsonb(a)) from accounts a),'positions',(select jsonb_agg(to_jsonb(h) order by id) from holdings h),'book',(select jsonb_agg(to_jsonb(t) order by id) from investment_transactions t),'marks',(select jsonb_agg(to_jsonb(m)) from broker_statement_snapshots m))");
 const before=await snap();const bytes=Buffer.from(fx.owner_text,'utf8'),plan={scope:'owner_confirmed_notice_identity_not_settlement_or_current_cash',notice_review_id:review,owner_message_id:fx.owner_message_id,owner_reply_to_message_id:fx.owner_reply_to_message_id,owner_message_sha256:createHash('sha256').update(bytes).digest('hex'),owner_confirmed_at:fx.owner_confirmed_at,prior_mark_id:m.id,decisions:source.result.notices.map(n=>n.prior_display_overlap_candidates.length?{ordinal:n.ordinal,decision:'same_existing_native_receipt',prior_source_hash:n.prior_display_overlap_candidates[0].source_hash}:{ordinal:n.ordinal,decision:'new_native_receipt_owner_confirmed'})};
 const actual=Boolean(process.env.FINOVA_NOTICE_RESOLUTION_SOURCE),expected=actual?'13.57':'1.13',conditional=actual?'2042.07':'78.25345';
 const projected=await scalar('select public.project_recovered_broker_notice_resolution($1,$2::jsonb)',[owner,JSON.stringify(plan)]);assert.equal(projected.new_receipt_count,1);assert.equal(projected.same_receipt_count,1);assert.equal(projected.incremental_native_receipts_sar,expected);assert.equal(projected.conditional_cash_if_no_other_movements_sar,conditional);assert.equal(projected.current_cash_confirmed,false);
 const tamper=structuredClone(plan);tamper.decisions.find(x=>x.decision==='same_existing_native_receipt').prior_source_hash='f'.repeat(64);await assert.rejects(q('select public.project_recovered_broker_notice_resolution($1,$2::jsonb)',[owner,JSON.stringify(tamper)]),/historical dividend source identity differs/);
 await role('finova_source_custodian',cust);const retain='select public.retain_recovered_broker_notice_resolution($1,$2,$3::jsonb,$4::bytea)';
 await assert.rejects(q(retain,[id,owner,JSON.stringify(plan),Buffer.from('wrong')]),/Exact owner reply/);
 const digest=await scalar(retain,[id,owner,JSON.stringify(plan),bytes]);assert.equal(await scalar(retain,[id,owner,JSON.stringify(plan),bytes]),digest);await assert.rejects(q(retain,[uid(32),owner,JSON.stringify(plan),bytes]),/Conflicting or duplicate/);
 await role('authenticated',owner);assert.deepEqual(await scalar('select public.read_my_recovered_broker_notice_resolutions()'),[]);
 await role('finova_source_reviewer',cust);const confirm='select public.confirm_recovered_broker_notice_resolution($1,$2,$3::bytea)';await assert.rejects(q(confirm,[id,digest,bytes]),/Independent exact owner reply/);
 await role('finova_source_reviewer',reviewer);await assert.rejects(q(confirm,[id,digest,Buffer.from('wrong')]),/Independent exact owner reply/);
 assert.deepEqual(await scalar(confirm,[id,digest,bytes]),projected);assert.deepEqual(await scalar(confirm,[id,digest,bytes]),projected);
 await role('authenticated',member);await assert.rejects(q('select public.read_my_recovered_broker_notice_resolutions()'),/owner-only/);
 await role('authenticated',other);assert.deepEqual(await scalar('select public.read_my_recovered_broker_notice_resolutions()'),[]);
 await role('authenticated',owner);const result=await scalar('select public.read_my_recovered_broker_notice_resolutions()');assert.equal(result.length,1);assert.equal(result[0].source_receipt_rows,1);assert.equal(result[0].ledger_posting_held,true);
 await db.exec('reset role');assert.equal(await scalar('select count(*)::int from recovered_broker_observed_native_dividend_receipts'),1);assert.equal(await scalar('select amount_sar::text from recovered_broker_observed_native_dividend_receipts'),expected);assert.deepEqual(await snap(),before);
 console.log(JSON.stringify({pass:true,actual,owner_reply_sha256:plan.owner_message_sha256,result:result[0],accounting_unchanged:true,exclusive_current_cash_held:true,nonowner_denied:true}));
}finally{await db.close();if(temp)rmSync(temp,{recursive:true,force:true});}

