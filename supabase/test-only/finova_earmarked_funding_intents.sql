-- TEST ONLY: Explicit planning-purpose designations on existing owned accounts.
-- A designation does not move money, make a trade, create an asset, assert liquidity, or certify provider marks.
begin;
create table public.finova_earmarked_funding_intents (
 user_id uuid not null references auth.users(id),id uuid primary key,fiscal_year int not null,
 plan_digest text not null check(plan_digest~'^[a-f0-9]{64}$'),commitment_key text not null,
 account_id uuid not null references public.accounts(id),basis text not null check(basis in('cash','investment','unknown')),
 principal_minor bigint not null check(principal_minor>0),confirmed_at timestamptz not null default now(),cancelled_at timestamptz,
 foreign key(user_id,fiscal_year) references public.finova_salary_budget_plan_review(user_id,fiscal_year)
);
alter table public.finova_earmarked_funding_intents enable row level security;
revoke all on public.finova_earmarked_funding_intents from public,anon,authenticated,service_role;
create function public.finova_earmark_plan_commitments(p_plan jsonb) returns jsonb language sql immutable set search_path='' as $$
 select coalesce(jsonb_agg(jsonb_build_object('key',(i->>'key')||':'||(d->>'date'),'label',i->>'label','readyBy',d->>'date','requiredMinor',d->'minor','provisional',coalesce(i->'provisional','false'::jsonb),'basis',d->>'basis') order by d->>'date',i->>'key'),'[]')
 from jsonb_array_elements(p_plan->'items') i cross join lateral jsonb_array_elements(coalesce(i->'dues','[]')) d where i->>'kind'='annual_envelope'
$$;
create function public.read_my_earmarked_funding_intents(p_year int) returns jsonb language plpgsql stable security definer set search_path='' as $$
declare u uuid:=auth.uid();p jsonb;digest text;bank jsonb:='[]';intents jsonb:='[]';r record;b jsonb;minor numeric;source_status text;owner_cutoff date;
begin
 if not public.finova_job_owner(u) then raise exception 'Approved owner required';end if;
 select plan into p from public.finova_salary_budget_plan_review where user_id=u and fiscal_year=p_year;
 if not found then return jsonb_build_object('status','not_available','intents','[]'::jsonb,'commitments','[]'::jsonb,'new_cash_posting',false,'new_asset',false);end if;
 digest:=public.finova_salary_plan_digest(p);
 if exists(select 1 from public.finova_salary_budget_plan_activation act where act.user_id=u and act.fiscal_year=p_year and act.plan_digest<>digest) then return jsonb_build_object('status','held','reason','plan_revision_conflict','intents','[]'::jsonb,'commitments','[]'::jsonb,'new_cash_posting',false,'new_asset',false);end if;
 begin bank:=public.read_my_complete_bank_economic_reconciliations();if jsonb_typeof(bank) is distinct from 'array' then bank:='[]';end if;exception when others then bank:='[]';end;
 for r in select x.*,a.name,a.balance,a.currency,a.type from public.finova_earmarked_funding_intents x left join public.accounts a on a.id=x.account_id and a.user_id=u where x.user_id=u and x.fiscal_year=p_year order by x.confirmed_at,x.id loop
  minor:=null;owner_cutoff:=null;source_status:='source_valuation_held';
  if r.basis='cash' and r.currency='SAR' and r.type in('Checking','Savings','Cash') then
   select value into b from jsonb_array_elements(bank) where value->>'account_id'=r.account_id::text;
   if found and b->>'status'='complete_source_account_economic_ledger' and b->>'owner_cutoff' ~ '^\d{4}-\d{2}-\d{2}$' and b->>'closing' ~ '^[0-9]{1,15}(\.[0-9]{1,8})?$' and (b->>'closing')::numeric=r.balance and trunc(r.balance*100)=r.balance*100 and r.balance>=0 then
    owner_cutoff:=(b->>'owner_cutoff')::date;minor:=r.balance*100;source_status:=case when owner_cutoff=timezone('Asia/Riyadh',now())::date then 'recorded_cash_mark_only' else 'historical_cash_mark_only' end;
   end if;
  end if;
  if r.plan_digest<>digest then source_status:='plan_revision_held';minor:=null;end if;
  intents:=intents||jsonb_build_array(jsonb_build_object('id',r.id,'commitmentKey',r.commitment_key,'accountId',r.account_id,'accountName',r.name,'basis',r.basis,'principalMinor',r.principal_minor::text,'cancelled',r.cancelled_at is not null,'markStatus',source_status,'observedAccountMinor',trim_scale(minor)::text,'observedOn',owner_cutoff,'currentDesignatedValueMinor',null,'confirmedCashMinor',null,'newAsset',false));
 end loop;
 return jsonb_build_object('status','planning_intent_only','plan_digest',digest,'commitments',public.finova_earmark_plan_commitments(p),'intents',intents,'new_cash_posting',false,'new_asset',false,'available_cash_minor',null);
end$$;
create function public.record_my_earmarked_funding_intent(p_id uuid,p_year int,p_digest text,p_commitment text,p_account uuid,p_minor bigint,p_confirmed boolean) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid();p jsonb;due jsonb;existing public.finova_earmarked_funding_intents%rowtype;a public.accounts%rowtype;sumv numeric;basis text;
begin
 if not public.finova_job_owner(u) or p_confirmed is distinct from true or p_id is null or p_minor is null or p_minor<=0 or p_digest is null or p_digest!~'^[a-f0-9]{64}$' then raise exception 'Owner confirmation and exact plan funding intent required';end if;
 perform pg_advisory_xact_lock(hashtext(u::text));
 select plan into p from public.finova_salary_budget_plan_review where user_id=u and fiscal_year=p_year for update;
 if not found or public.finova_salary_plan_digest(p)<>p_digest or exists(select 1 from public.finova_salary_budget_plan_activation act where act.user_id=u and act.fiscal_year=p_year and act.plan_digest<>p_digest) then raise exception 'Reviewed plan changed';end if;
 select value into due from jsonb_array_elements(public.finova_earmark_plan_commitments(p)) where value->>'key'=p_commitment;
 if not found or due->>'requiredMinor' is null or due->>'requiredMinor'!~'^[1-9][0-9]{0,14}$' then raise exception 'Explicit reviewed commitment required';end if;
 select * into existing from public.finova_earmarked_funding_intents where id=p_id;
 if found then if existing.user_id=u and existing.fiscal_year=p_year and existing.plan_digest=p_digest and existing.commitment_key=p_commitment and existing.account_id=p_account and existing.principal_minor=p_minor and existing.cancelled_at is null then return jsonb_build_object('ok',true,'already',true,'new_cash_posting',false,'new_asset',false);end if;raise exception 'Intent ID conflict or cancelled';end if;
 select * into a from public.accounts where id=p_account and user_id=u and currency='SAR' and nullif(trim(coalesce(owner,'')),'') is null and type in('Checking','Savings','Cash','Investment');
 if not found then raise exception 'Existing owned SAR cash or investment account required';end if;
 basis:=case when a.type='Investment' then 'investment' else 'cash' end;
 select coalesce(sum(principal_minor),0) into sumv from public.finova_earmarked_funding_intents where user_id=u and fiscal_year=p_year and commitment_key=p_commitment and cancelled_at is null;
 if sumv+p_minor>(due->>'requiredMinor')::numeric then raise exception 'Planned designations exceed commitment';end if;
 -- Cash intents cannot overassign even the recorded reference balance; a mark is not spendable cash.
 if basis='cash' then select coalesce(sum(principal_minor),0) into sumv from public.finova_earmarked_funding_intents where user_id=u and account_id=a.id and cancelled_at is null;if a.balance is null or a.balance<0 or sumv+p_minor>a.balance*100 then raise exception 'Cash intent exceeds recorded balance reference';end if;end if;
 insert into public.finova_earmarked_funding_intents(user_id,id,fiscal_year,plan_digest,commitment_key,account_id,basis,principal_minor) values(u,p_id,p_year,p_digest,p_commitment,p_account,basis,p_minor);
 return jsonb_build_object('ok',true,'already',false,'new_cash_posting',false,'new_asset',false,'confirmed_cash_minor',null);
end$$;
create function public.cancel_my_earmarked_funding_intent(p_id uuid,p_confirmed boolean) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid();r public.finova_earmarked_funding_intents%rowtype;
begin
 if not public.finova_job_owner(u) or p_confirmed is distinct from true then raise exception 'Approved owner confirmation required';end if;
 perform pg_advisory_xact_lock(hashtext(u::text));select * into r from public.finova_earmarked_funding_intents where user_id=u and id=p_id for update;if not found then raise exception 'Owned intent not found';end if;
 if r.cancelled_at is null then update public.finova_earmarked_funding_intents set cancelled_at=clock_timestamp() where id=p_id;end if;
 return jsonb_build_object('ok',true,'already',r.cancelled_at is not null,'new_cash_posting',false,'new_asset',false);
end$$;
revoke all on function public.finova_earmark_plan_commitments(jsonb),public.read_my_earmarked_funding_intents(int),public.record_my_earmarked_funding_intent(uuid,int,text,text,uuid,bigint,boolean),public.cancel_my_earmarked_funding_intent(uuid,boolean) from public,anon,authenticated,service_role;
grant execute on function public.read_my_earmarked_funding_intents(int),public.record_my_earmarked_funding_intent(uuid,int,text,text,uuid,bigint,boolean),public.cancel_my_earmarked_funding_intent(uuid,boolean) to authenticated;
commit;
