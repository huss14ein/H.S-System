begin;
create table public.imported_installment_obligations (
 id uuid primary key default gen_random_uuid(), user_id uuid not null references auth.users(id),
 plan_id uuid not null unique references public.installment_plans(id) deferrable initially deferred,
 installment_id uuid not null unique references public.installments(id) deferrable initially deferred,
 liability_id uuid not null unique references public.liabilities(id) deferrable initially deferred,
 provider public.installment_provider not null check(provider in ('TAMARA','TABBY')),
 merchant text not null check(length(merchant) between 1 and 200),
 provider_sequence integer not null check(provider_sequence>0 and provider_sequence<=48),
 observed_minor bigint not null check(observed_minor>0),
 snapshot_date date not null, due_date date not null, due_in_days integer,
 source_sha256 text not null check(source_sha256 ~ '^[0-9a-f]{64}$'),
 source_ordinal integer not null check(source_ordinal>0),
 created_at timestamptz not null default now(),
 unique(user_id,source_sha256,source_ordinal),
 unique(user_id,provider,merchant,provider_sequence,snapshot_date),
 check(due_in_days is null or (due_in_days>=0 and due_date=snapshot_date+due_in_days))
);
create table public.imported_installment_write_permits (
 obligation_id uuid primary key, transaction_id bigint not null
);
alter table public.imported_installment_obligations enable row level security;
alter table public.imported_installment_write_permits enable row level security;
revoke all on public.imported_installment_obligations,public.imported_installment_write_permits from public,anon,authenticated;
create function public.guard_imported_installment_obligation() returns trigger language plpgsql security definer set search_path=public,pg_temp as $$
declare target uuid; protected_id uuid; oldrow jsonb; newrow jsonb;
begin
 if TG_OP<>'INSERT' then oldrow:=to_jsonb(old); end if;
 if TG_OP<>'DELETE' then newrow:=to_jsonb(new); end if;
 target:=coalesce((oldrow->>'id')::uuid,(newrow->>'id')::uuid);
 select id into protected_id from imported_installment_obligations
 where case TG_TABLE_NAME when 'installment_plans' then plan_id when 'installments' then installment_id else liability_id end=target
 or (TG_TABLE_NAME='installments' and (plan_id=(newrow->>'plan_id')::uuid or plan_id=(oldrow->>'plan_id')::uuid));
 if protected_id is not null and not exists(select 1 from imported_installment_write_permits where obligation_id=protected_id and transaction_id=txid_current()) then
  raise exception 'Existing source obligation requires the evidence-linked workflow';
 end if;
 if protected_id is null and TG_TABLE_NAME='installment_plans' and newrow->'metadata'->>'mode'='existing_obligation_only' then
  raise exception 'Use existing obligation import';
 end if;
 if TG_OP='DELETE' then return old; end if;
 return new;
end $$;
create trigger guard_imported_plan before insert or update or delete on public.installment_plans for each row execute function public.guard_imported_installment_obligation();
create trigger guard_imported_schedule before insert or update or delete on public.installments for each row execute function public.guard_imported_installment_obligation();
create trigger guard_imported_liability before insert or update or delete on public.liabilities for each row execute function public.guard_imported_installment_obligation();
create function public.import_existing_installment(p_provider text,p_merchant text,p_sequence integer,p_minor text,p_snapshot date,p_due date,p_relative_days integer,p_sha text,p_ordinal integer)
returns uuid language plpgsql security definer set search_path=public,pg_temp as $$
declare uid uuid:=auth.uid(); prior imported_installment_obligations%rowtype;
 oid uuid:=gen_random_uuid(); pid uuid:=gen_random_uuid(); iid uuid:=gen_random_uuid(); lid uuid:=gen_random_uuid(); minor bigint; mer text:=trim(p_merchant);
begin
 if uid is null or not exists(select 1 from users where id=uid and approved and role='Admin') then raise exception 'Owner approval required'; end if;
 if p_provider is null or p_provider not in ('TAMARA','TABBY') or mer is null or length(mer) not between 1 and 200 or p_minor is null or p_minor !~ '^[1-9][0-9]{0,11}$' or p_snapshot is null or p_snapshot>current_date or p_due is null or p_sequence is null or p_sequence not between 1 and 48 or p_sha is null or p_sha !~ '^[0-9a-f]{64}$' or p_ordinal is null or p_ordinal<1 or (p_relative_days is not null and (p_relative_days<0 or p_due<>p_snapshot+p_relative_days)) then raise exception 'Exact source fields required'; end if;
 minor:=p_minor::bigint;
 perform pg_advisory_xact_lock(hashtext(uid::text));
 select * into prior from imported_installment_obligations where user_id=uid and source_sha256=p_sha and source_ordinal=p_ordinal;
 if found then
  if prior.provider::text=p_provider and prior.merchant=mer and prior.provider_sequence=p_sequence and prior.observed_minor=minor and prior.snapshot_date=p_snapshot and prior.due_date=p_due and prior.due_in_days is not distinct from p_relative_days then return prior.id; end if;
  raise exception 'Source occurrence conflicts';
 end if;
 if exists(select 1 from installment_plans p where p.user_id=uid and p.provider::text=p_provider and p.status in ('PENDING_ACTIVATION','ACTIVE','DEFAULTED') and coalesce(p.metadata->>'mode','')<>'existing_obligation_only') then
  raise exception 'Prior provider plan exists; verify source identity before import';
 end if;
 -- Refuse automatic cross-snapshot duplicate when an original order ID is absent.
 if exists(select 1 from imported_installment_obligations where user_id=uid and provider::text=p_provider and lower(merchant)=lower(mer) and provider_sequence=p_sequence) then raise exception 'Possible prior obligation; verify identity before adding'; end if;
 insert into imported_installment_obligations(id,user_id,plan_id,installment_id,liability_id,provider,merchant,provider_sequence,observed_minor,snapshot_date,due_date,due_in_days,source_sha256,source_ordinal)
 values(oid,uid,pid,iid,lid,p_provider::installment_provider,mer,p_sequence,minor,p_snapshot,p_due,p_relative_days,p_sha,p_ordinal);
 insert into imported_installment_write_permits values(oid,txid_current());
 insert into installment_plans(id,user_id,provider,currency,total_amount_minor,installment_count,status,metadata)
 values(pid,uid,p_provider::installment_provider,'SAR',minor,1,'ACTIVE',jsonb_build_object('mode','existing_obligation_only','description',mer,'budgetCategory','Installments','original_purchase_known',false,'provider_sequence',p_sequence));
 insert into installments(id,plan_id,sequence,due_date,amount_minor,status,metadata)
 values(iid,pid,1,p_due,minor,'SCHEDULED',jsonb_build_object('provider_sequence',p_sequence,'source_snapshot',p_snapshot));
 insert into liabilities(id,user_id,name,type,amount,status) values(lid,uid,'Existing '||p_provider||' obligation: '||mer,'Personal Loan',-minor::numeric/100,'Active');
 delete from imported_installment_write_permits where obligation_id=oid;
 return oid;
end $$;
create function public.read_imported_installment_obligations() returns table(id uuid,provider text,merchant text,provider_sequence integer,observed_minor text,remaining_minor text,snapshot_date date,due_date date,due_in_days integer,source_sha256 text,source_ordinal integer)
 language sql stable security definer set search_path=public,pg_temp as $$
 select o.id,o.provider::text,o.merchant,o.provider_sequence,o.observed_minor::text,(-l.amount*100)::bigint::text,o.snapshot_date,o.due_date,o.due_in_days,o.source_sha256,o.source_ordinal
 from imported_installment_obligations o join liabilities l on l.id=o.liability_id
 where o.user_id=auth.uid() and exists(select 1 from users where users.id=auth.uid() and approved and role='Admin') order by o.due_date,o.source_ordinal
 $$;
revoke all on function public.import_existing_installment(text,text,integer,text,date,date,integer,text,integer),public.read_imported_installment_obligations() from public,anon;
grant execute on function public.import_existing_installment(text,text,integer,text,date,date,integer,text,integer),public.read_imported_installment_obligations() to authenticated;
commit;
