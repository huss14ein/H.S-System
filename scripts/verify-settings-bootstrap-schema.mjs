import {PGlite} from '@electric-sql/pglite';
import {readFileSync} from 'node:fs';
import {randomUUID} from 'node:crypto';
import assert from 'node:assert/strict';
const db=new PGlite(),u=randomUUID(),v=randomUUID();
try{
 await db.exec(`create table public.settings(user_id uuid primary key,riskprofile text not null,budgetthreshold real not null,driftthreshold real not null,enableemails boolean not null,goldprice numeric not null,month_start_day int not null default 28,risk_profile text default 'Moderate',budget_threshold numeric default 90,drift_threshold numeric default 5,enable_emails boolean default true,gold_price numeric default 275)`);
 await db.query("insert into settings(user_id,riskprofile,budgetthreshold,driftthreshold,enableemails,goldprice,month_start_day) values($1,'Conservative',81,9,false,123,25)",[v]);
 const before=(await db.query('select to_jsonb(s) from settings s where user_id=$1',[v])).rows[0];
 await assert.rejects(db.query('insert into settings(user_id,month_start_day) values($1,28)',[u]),/null value/);
 await db.exec(readFileSync('supabase/releases/20261230-phase3/002-settings-bootstrap.sql','utf8'));
 assert.deepEqual((await db.query('select to_jsonb(s) from settings s where user_id=$1',[v])).rows[0],before);
 assert.equal((await db.query('select count(*)::int from settings')).rows[0].count,1);
 const created=await db.query('insert into settings(user_id,month_start_day) values($1,28) on conflict(user_id) do update set month_start_day=excluded.month_start_day returning *',[u]);
 assert.equal(created.rows[0].month_start_day,28);assert.equal(created.rows[0].riskprofile,'Moderate');assert.equal(created.rows[0].goldprice,'275');
 assert.deepEqual((await db.query('select to_jsonb(s) from settings s where user_id=$1',[v])).rows[0],before);
 console.log('PASS schema-only compatibility correction initializes settings through standard upsert and preserves existing settings');
}finally{await db.close()}
