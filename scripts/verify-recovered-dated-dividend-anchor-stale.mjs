import {PGlite} from '@electric-sql/pglite';import {readFileSync} from 'node:fs';import assert from 'node:assert/strict';
const localCopy=process.argv[2];if(!localCopy)throw Error('Supply a separate closed isolated PGlite source fixture copy; never production');const db=new PGlite(localCopy);
const q=(s,p=[])=>db.query(s,p),scalar=async(s,p=[])=>Object.values((await q(s,p)).rows[0])[0];
try{
const sq=readFileSync('supabase/test-only/recovered_broker_owner_dated_dividends.sql','utf8');
let f=sq.match(/create function public\.recovered_owner_dated_dividend_anchor_matches[\s\S]*?end;\$\$;/)?.[0];assert(f);f=f.replace('create function','create or replace function');await db.exec(f);
const row=(await q('select user_id,account_id,portfolio_id,plan,result from recovered_broker_owner_dated_dividend_reviews')).rows[0];
const args=[row.user_id,row.account_id,row.portfolio_id,row.result.historical_mark_id];
const anchor='select public.recovered_owner_dated_dividend_anchor_matches($1,$2,$3,$4)';
assert.equal(await scalar(anchor,args),true);
const projection='select public.project_recovered_owner_dated_dividends($1,$2::jsonb,false)';
assert.deepEqual(await scalar(projection,[row.user_id,JSON.stringify(row.plan)]),row.result);
const before=await scalar("select jsonb_build_object('account',(select jsonb_agg(to_jsonb(a)) from accounts a),'marks',(select jsonb_agg(to_jsonb(m)) from broker_statement_snapshots m),'rows',(select jsonb_agg(to_jsonb(t) order by id) from investment_transactions t))");
await db.exec('begin');await q('insert into verified_native_nontrade_revocations(batch_id) values($1)',[row.plan.native_batch_id]);assert.equal(await scalar(anchor,args),false);await db.exec('rollback');assert.equal(await scalar(anchor,args),true);
await db.exec('begin');await q("insert into broker_statement_snapshots(id,user_id,account_id,portfolio_id,currency,as_of_date,broker_cash,equities_value,net_capital,gain_loss,mark_hash,supersedes_id) select '00000000-0000-4000-8000-000000009999',user_id,account_id,portfolio_id,currency,as_of_date,broker_cash,equities_value,net_capital,gain_loss,mark_hash,id from broker_statement_snapshots where id=$1",[row.result.historical_mark_id]);assert.equal(await scalar(anchor,args),false);await db.exec('rollback');assert.equal(await scalar(anchor,args),true);
const after=await scalar("select jsonb_build_object('account',(select jsonb_agg(to_jsonb(a)) from accounts a),'marks',(select jsonb_agg(to_jsonb(m)) from broker_statement_snapshots m),'rows',(select jsonb_agg(to_jsonb(t) order by id) from investment_transactions t))");
assert.deepEqual(after,before);console.log('PASS actual anchor active, revoked source and superseded mark stale, rollback restored exact actual financial fingerprint');
}finally{await db.close();}
