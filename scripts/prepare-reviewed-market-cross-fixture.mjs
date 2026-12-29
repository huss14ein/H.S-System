// TEST ONLY. Reproduce the actual predecessor guard and rank migration on a fresh synthetic PGlite base.
import {PGlite} from '@electric-sql/pglite';
import {spawnSync} from 'node:child_process';
import {readFileSync,existsSync} from 'node:fs';
const D=process.argv[2];if(!D||existsSync(D+'/db'))throw Error('Fresh synthetic target required');
const result=spawnSync(process.execPath,['scripts/create-reviewed-market-execution-synthetic-base.mjs',D],{stdio:'inherit'});
if(result.status!==0)throw Error('Base fixture failed');
const db=new PGlite(D+'/db');
try{
 await db.exec(readFileSync('supabase/migrations/20261222204500_verified_execution_order.sql','utf8'));
 const old=readFileSync('supabase/migrations/20261222204700_verified_trade_history_repair.sql','utf8');
 await db.exec(old.slice(old.indexOf('create table public.verified_trade_history_repairs'),old.indexOf('create function public.preview_verified_usd_trade_history')));
 const prior=readFileSync('supabase/migrations/20261223084500_preserve_verified_trade_attribution.sql','utf8'),start=prior.indexOf('create or replace function public.guard_verified_trade_history_rows()');
 await db.exec(prior.slice(start,prior.indexOf('\ncreate or replace function',start+1)));
 await db.exec('create trigger verified_trade_history_row_guard before insert or update or delete on public.investment_transactions for each row execute function public.guard_verified_trade_history_rows();');
 for(const f of ['finova_reviewed_market_order_journal.sql','finova_reviewed_market_execution_posting.sql'])await db.exec(readFileSync('supabase/test-only/'+f,'utf8'));
}finally{await db.close();}
