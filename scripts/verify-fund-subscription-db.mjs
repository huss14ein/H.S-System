// Synthetic in-memory verification of the repository's actual investment ledger DDL.
// Never connect this script to production or execute the destructive rebuild wrapper.
import {PGlite} from '@electric-sql/pglite';
import {readFileSync} from 'node:fs';
import assert from 'node:assert/strict';
const db = new PGlite();
const user='11111111-1111-1111-1111-111111111111', account='22222222-2222-2222-2222-222222222222', portfolio='33333333-3333-3333-3333-333333333333';
try{
 await db.exec('CREATE SCHEMA auth; CREATE TABLE auth.users(id uuid primary key); CREATE TABLE public.accounts(id uuid primary key);');
 const source=readFileSync('supabase/rebuild_investments_tables_from_scratch.sql','utf8');
 const createOnly=source.slice(source.indexOf('create table public.investment_portfolios'),source.lastIndexOf('commit;'));
 assert(!/\bdrop\s+table\b/i.test(createOnly));
 await db.exec(createOnly);
 await db.exec(readFileSync('supabase/migrations/20260706130000_corporate_actions_and_cost_lots.sql','utf8').replace(/create policy[\s\S]*?with check \(auth.uid\(\) = user_id\);/g,'')); // Fixture has no auth.uid; test precision & unique index, not policy.
 await db.query('INSERT INTO auth.users VALUES($1)',[user]); await db.query('INSERT INTO accounts VALUES($1)',[account]);
 await db.query('INSERT INTO investment_portfolios(id,user_id,account_id,name,currency) VALUES($1,$2,$3,$4,$5)',[portfolio,user,account,'synthetic portfolio','SAR']);
 const key='fund-subscription|'+account+'|'+portfolio+'|TEST-ORDER-1';
 const ledger='INSERT INTO investment_transactions(user_id,account_id,portfolio_id,date,type,symbol,quantity,price,total,currency,idempotency_key) VALUES($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11)';
 const dividend=[user,account,portfolio,'2025-05-07','dividend','SYNTHFUND','0','0','9.74','SAR',null];
 const buy=[user,account,portfolio,'2025-05-11','buy','SYNTHFUND','1.234567','7.8912','9.74','SAR',key];
 await db.query(ledger,dividend); await db.query(ledger,buy);
 await assert.rejects(()=>db.query(ledger,buy),e=>e.code==='23505');
 const a=(await db.query("SELECT date,type,quantity::text,price::text,total::text,idempotency_key FROM investment_transactions ORDER BY date")).rows;
 assert.equal(a.length,2);assert.equal(a[1].quantity,'1.234567');assert.equal(a[1].price,'7.8912');assert.equal(a[1].total,'9.74');assert.equal(a[1].idempotency_key,key);
 const result=(await db.query("SELECT sum(CASE WHEN type='dividend' THEN total WHEN type='buy' THEN -total ELSE 0 END)::text as cash,coalesce(sum(CASE WHEN type='deposit' THEN total ELSE 0 END),0)::text as external_in FROM investment_transactions")).rows[0];
 assert.equal(Number(result.cash),0);assert.equal(Number(result.external_in),0);
 const lot=(await db.query('INSERT INTO investment_cost_lots(user_id,portfolio_id,symbol,acquisition_date,quantity_remaining,cost_per_share,book_currency) VALUES($1,$2,$3,$4,$5,$6,$7) RETURNING quantity_remaining::text,cost_per_share::text',[user,portfolio,'SYNTHFUND','2025-05-11','1.234567','7.8912','SAR'])).rows[0];
 assert.equal(lot.quantity_remaining,'1.234567');assert.equal(lot.cost_per_share,'7.8912');
 // Independent synthetic non-zero fee case: 1.1 × 7.8912 = 8.68032, or 8.68 settled principal, plus 0.12 fee.
 await db.query(ledger,[user,account,portfolio,'2025-05-12','dividend','SYNTHFUND','0','0','8.68','SAR',null]);
 await db.query(ledger,[user,account,portfolio,'2025-05-13','buy','SYNTHFUND','1.1','7.8912','8.80','SAR',key+'-FEES']);
 const paid=(await db.query("SELECT sum(CASE WHEN type='dividend' THEN total WHEN type='buy' THEN -total ELSE 0 END)::text as cash,coalesce(sum(CASE WHEN type='deposit' THEN total ELSE 0 END),0)::text as external_in,count(*) filter (where currency<>'SAR')::int as wrong_currency FROM investment_transactions")).rows[0];
 assert.equal(Number(paid.cash),-0.12); assert.equal(Number(paid.external_in),0); assert.equal(paid.wrong_currency,0);

 console.log('PASS in-memory repository DDL: exact six-decimal quantity and four-decimal NAV, 9.74 settled; unique order guard rejects duplicate; dividend and buy net cash zero; no external deposit; cost lot retains original precision');
}finally{await db.close();}
