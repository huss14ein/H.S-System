-- TEST ONLY. Read-only source-faithful activity explorer. Existing independent
-- canonical bank proofs are revalidated on every call; no new tables or ledger writes.
create function public.read_my_verified_bank_activity() returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid();p jsonb;a public.accounts%rowtype;c public.recovered_complete_bank_economic_commits%rowtype;ids uuid[];ledger jsonb;n int;net numeric;outrows jsonb:='[]';from_ date;through_ date;
begin
 if u is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') then raise exception 'Owner-only verified bank activity required';end if;
 for p in select value from jsonb_array_elements(public.read_my_complete_bank_economic_reconciliations()) loop
  if p->>'status'<>'complete_source_account_economic_ledger' then continue;end if;
  select * into a from public.accounts where id=(p->>'account_id')::uuid and user_id=u and type in('Checking','Savings') and currency='SAR';
  if not found then continue;end if;
  from_:=(p->>'issuer_start')::date;through_:=(p->>'owner_cutoff')::date;
  if jsonb_typeof(p->'economic_rows')='array' then
   select array_agg((x->>'id')::uuid) into ids from jsonb_array_elements(p->'economic_rows')x;
   if cardinality(ids)<>(p->>'canonical_row_count')::int then continue;end if;
   if exists(select 1 from jsonb_array_elements(p->'economic_rows') x where not exists(select 1 from public.transactions t where t.id=(x->>'id')::uuid and t.user_id=u and t."accountId"=a.id and t.status='Approved' and t.amount*100=(x->>'amount_minor')::numeric and t.date::date=(x->>'date')::date and t.category=x->>'category')) then continue;end if;
  else
   select * into c from public.recovered_complete_bank_economic_commits where user_id=u and account_id=a.id order by committed_at desc limit 1;
   if not found then continue;end if;
   select array_agg(m.transaction_id) into ids from public.recovered_complete_bank_economic_members m join public.transactions t on t.id=m.transaction_id and t.user_id=u and to_jsonb(t)=m.applied_book where m.review_id=c.review_id and m.account_id=a.id;
   if cardinality(ids)<>(p->>'source_count')::int then continue;end if;
  end if;
  if ids is null or cardinality(ids)<>(select count(distinct x) from unnest(ids)x) or exists(select 1 from public.transactions t where t.id=any(ids) and (t.amount*100<>trunc(t.amount*100) or t.date::date<from_ or t.date::date>through_)) then continue;end if;
  select count(*),sum(t.amount*100),jsonb_agg(jsonb_build_object('id',t.id,'date',t.date::date::text,'amount_minor',(t.amount*100)::numeric(30,0)::text,'type',t.type,'category',t.category,'budget_category',case when t."budgetCategory" is not null and t.budget_category is not null and t."budgetCategory"<>t.budget_category then null else coalesce(t."budgetCategory",t.budget_category) end,'has_split',strpos(coalesce(t.note,''),'__FINOVA_SPLITS__')>0,'description',t.description) order by t.date,t.id) into n,net,ledger from public.transactions t where t.id=any(ids) and t.user_id=u and t."accountId"=a.id and t.status='Approved';
  if n<>cardinality(ids) or net+(p->>'opening')::numeric*100<>(p->>'closing')::numeric*100 or a.balance<>(p->>'closing')::numeric then continue;end if;
  outrows:=outrows||jsonb_build_array(jsonb_build_object('status','verified_source_bank_activity','account_id',a.id,'account_name',a.name,'currency','SAR','issuer_start',from_::text,'issuer_end',p->>'issuer_end','owner_cutoff',through_::text,'source_count',(p->>'source_count')::int,'canonical_count',n,'opening_minor',((p->>'opening')::numeric*100)::numeric(30,0)::text,'closing_minor',((p->>'closing')::numeric*100)::numeric(30,0)::text,'net_minor',net::numeric(30,0)::text,'rows',ledger,'global_scope',false,'financial_posting',false));
 end loop;
 return outrows;
end$$;
revoke all on function public.read_my_verified_bank_activity() from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.read_my_verified_bank_activity() to authenticated;
