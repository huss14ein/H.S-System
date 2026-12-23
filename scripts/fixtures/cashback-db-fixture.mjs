import { PGlite } from '@electric-sql/pglite';
import { readFileSync } from 'node:fs';
export async function setupSyntheticCashbackDb() {
const db = new PGlite();
const u='11111111-1111-1111-1111-111111111111',v='22222222-2222-2222-2222-222222222222';
const w='33333333-3333-3333-3333-333333333333',ow='44444444-4444-4444-4444-444444444444',point='55555555-5555-5555-5555-555555555555';
const card='66666666-6666-6666-6666-666666666666',cash='77777777-7777-7777-7777-777777777777',other='88888888-8888-8888-8888-888888888888';
const liability='99999999-9999-9999-9999-999999999999',leg='aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa';
await db.exec(`
create role anon; create role authenticated; create role service_role;
create schema auth; create table auth.users(id uuid primary key);
create function auth.uid() returns uuid language sql as $$ select nullif(current_setting('app.uid',true),'')::uuid $$;
grant usage on schema auth to anon,authenticated,service_role;
grant execute on function auth.uid() to anon,authenticated,service_role;
insert into auth.users values ('${u}'),('${v}');
create table public.users(id uuid primary key,role text,approved boolean,signup_rejected boolean);
insert into public.users values ('${u}','Admin',true,false),('${v}','Restricted',true,false);
create table public.accounts(id uuid primary key,user_id uuid,type text,balance numeric,currency text);
insert into public.accounts values ('${card}','${u}','Credit',-200,'SAR'),('${cash}','${u}','Checking',100,'SAR'),('${other}','${v}','Credit',-300,'SAR');
create table public.liabilities(id uuid primary key,user_id uuid,account_id uuid,type text,amount numeric,status text);
insert into public.liabilities values ('${liability}','${u}','${card}','Credit Card',-200,'Active');
create table public.transactions(id uuid primary key,user_id uuid,date date,description text,amount numeric,type text,"accountId" uuid,category text,note text,status text);
create table public.period_locks(user_id uuid,year_month text);
create table public.reconciliation_adjustments(user_id uuid,entity_type text,entity_id uuid,status text,reversed_by_adjustment_id uuid,effective_date date);
`);
await db.exec(readFileSync('supabase/migrations/20260726180000_rewards_domain.sql','utf8'));
for(const t of ['users','accounts','liabilities','transactions','period_locks','reconciliation_adjustments']){
 const owner=t==='users'?'id':'user_id';
 await db.exec(`alter table public.${t} enable row level security; create policy own on public.${t} for all to authenticated using(${owner}=auth.uid()) with check(${owner}=auth.uid()); grant select,insert,update,delete on public.${t} to authenticated;`);
}
for(const t of ['rewards_accounts','rewards_transactions','rewards_lots','rewards_tx_links']){
 await db.exec(`grant select,insert,update,delete on public.${t} to authenticated,service_role; create policy service on public.${t} for all to service_role using(true) with check(true);`);
}
await db.exec(`insert into rewards_accounts(id,user_id,provider_name,reward_type,unit_label,fiat_currency,points_per_fiat_unit,current_balance,template_key,linked_account_id) values
 ('${w}','${u}','Synthetic cashback','cash','SAR','SAR',1,0,'card_cashback',null),
 ('${ow}','${v}','Other wallet','cash','SAR','SAR',1,0,'card_cashback','${other}'),
 ('${point}','${u}','Other points','points','points','SAR',100,0,'qitaf',null);`);
await db.exec(readFileSync('supabase/migrations/20261223190000_verified_cashback_notices.sql','utf8'));
await db.exec(`set role authenticated; set app.uid='${u}';`);
return {db,u,v,w,ow,point,card,cash,other,liability,leg};
}
