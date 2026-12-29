-- Recovery-only dated source evidence. This is not the economic ledger. No balance,
-- investment transaction, holding, lot, principal, cashflow or capital writes.
create table public.source_native_recovery_reports (
 id uuid primary key, user_id uuid not null references auth.users(id), account_id uuid not null references public.accounts(id),
 source_type text not null check (source_type in ('wallet','broker')), cutoff date not null,
 opening_minor bigint not null, expected_rows integer not null check(expected_rows between 1 and 100000),
 source_cash_minor bigint not null, source_cash_document_sha text not null check(source_cash_document_sha ~ '^[a-f0-9]{64}$'),
 posted_minor bigint, pending_minor bigint, conditional_book_minor bigint, source_mark_minor bigint,
 projected_profit_minor bigint, projected_profit_document_sha text check(projected_profit_document_sha ~ '^[a-f0-9]{64}$'), reviewed_by uuid not null references auth.users(id), review_sha text not null check(review_sha ~ '^[a-f0-9]{64}$'),
 hold_reason text not null check(length(trim(hold_reason)) between 1 and 1000),
 created_at timestamptz not null default now(), unique(user_id,account_id),unique(id,user_id),
 check(reviewed_by<>user_id),
 check((source_type='wallet' and posted_minor is null and pending_minor is null and conditional_book_minor is null and source_mark_minor is null)
 or (source_type='broker' and posted_minor is not null and pending_minor is not null and conditional_book_minor is not null and source_mark_minor>=0 and projected_profit_minor is null and projected_profit_document_sha is null)),
 check((projected_profit_minor is null)=(projected_profit_document_sha is null))
);
create table public.source_native_recovery_documents (
 report_id uuid not null,user_id uuid not null,sha text not null check(sha ~ '^[a-f0-9]{64}$'),
 primary key(report_id,sha), unique(report_id,user_id,sha),
 foreign key(report_id,user_id) references public.source_native_recovery_reports(id,user_id)
);
create table public.source_native_recovery_rows (
 report_id uuid not null,user_id uuid not null,ordinal integer not null check(ordinal>0),sha text not null check(sha ~ '^[a-f0-9]{64}$'),
 doc_sha text not null,page_no integer not null check(page_no>0),line_no integer not null check(line_no>0),
 event_date date not null, settle_date date,kind text not null check(kind in ('funding','cancellation','principal_return','profit','agency_fee','VAT','external_deposit','cash_deposit','external_withdrawal','buy','div','deposit','bonus','other')),
 source_label text, amount_minor bigint not null, quantity text check(quantity ~ '^\d{1,20}(\.\d{1,18})?$'),
 primary key(report_id,ordinal),unique(report_id,sha),unique(report_id,doc_sha,page_no,line_no),
 foreign key(report_id,user_id,doc_sha) references public.source_native_recovery_documents(report_id,user_id,sha)
);
create table public.source_native_recovery_holdings (
 report_id uuid not null,user_id uuid not null,source_symbol text not null,quantity text not null check(quantity ~ '^\d{1,20}(\.\d{1,18})?$'),
 doc_sha text not null,primary key(report_id,source_symbol),foreign key(report_id,user_id,doc_sha) references public.source_native_recovery_documents(report_id,user_id,sha)
);
-- Reports cannot be edited and no client can create a review or source record.
create function public.deny_source_native_recovery_mutation() returns trigger language plpgsql set search_path='' as $$
begin raise exception 'Immutable source recovery evidence';end$$;
do $$ declare t text; begin foreach t in array array['source_native_recovery_reports','source_native_recovery_documents','source_native_recovery_rows','source_native_recovery_holdings'] loop
 execute format('alter table public.%I enable row level security',t);
 execute format('revoke all on public.%I from public,anon,authenticated,service_role',t);
 execute format('grant select on public.%I to authenticated',t);
 execute format('create policy own_source_native on public.%I for select to authenticated using (user_id=(select auth.uid()))',t);
 execute format('create trigger source_native_immutable before update or delete on public.%I for each row execute function public.deny_source_native_recovery_mutation()',t);
end loop; end $$;
create function public.read_source_native_recovery() returns jsonb language plpgsql stable security invoker set search_path='' as $$
declare v record; outv jsonb:='[]'::jsonb; rcount bigint; mind int; maxd int; source_sum numeric; principal numeric; realized numeric; extfund numeric; row_data jsonb; group_data jsonb; holding_data jsonb;valid boolean;
begin
 if auth.uid() is null then raise exception 'Owner session required';end if;
 for v in select r.*,a.name as account_name from public.source_native_recovery_reports r join public.accounts a on a.id=r.account_id and a.user_id=r.user_id where r.user_id=auth.uid() order by r.source_type,r.id loop
  select count(*),min(ordinal),max(ordinal),coalesce(sum(amount_minor),0),coalesce(sum(case when kind in ('funding','cancellation','principal_return') then -amount_minor else 0 end),0),coalesce(sum(case when kind in ('profit','agency_fee','VAT') then amount_minor else 0 end),0),coalesce(sum(case when kind in ('external_deposit','cash_deposit','external_withdrawal') then amount_minor else 0 end),0)
   into rcount,mind,maxd,source_sum,principal,realized,extfund from public.source_native_recovery_rows where report_id=v.id and user_id=v.user_id;
  valid:=rcount=v.expected_rows and mind=1 and maxd=v.expected_rows and exists(select 1 from public.source_native_recovery_documents d where d.report_id=v.id and d.sha=v.source_cash_document_sha);
  if v.source_type='wallet' then
   valid:=valid and (v.projected_profit_document_sha is null or exists(select 1 from public.source_native_recovery_documents d where d.report_id=v.id and d.sha=v.projected_profit_document_sha)) and v.opening_minor+source_sum=v.source_cash_minor and principal>=0 and v.opening_minor+extfund+realized=principal+v.source_cash_minor and not exists(select 1 from public.source_native_recovery_rows x where report_id=v.id and (kind not in ('funding','cancellation','principal_return','profit','agency_fee','VAT','external_deposit','cash_deposit','external_withdrawal') or event_date>v.cutoff or (kind in ('funding','principal_return','cancellation','profit','agency_fee','VAT') and source_label is null) or ((kind in ('funding','agency_fee','VAT','external_withdrawal'))<>(amount_minor<0))));
  else
   valid:=valid and v.opening_minor+source_sum=v.posted_minor+v.pending_minor and v.posted_minor+v.pending_minor+v.conditional_book_minor=v.source_cash_minor and exists(select 1 from public.source_native_recovery_holdings h where h.report_id=v.id) and not exists(select 1 from public.source_native_recovery_rows x where report_id=v.id and (kind not in ('buy','div','deposit','bonus','other') or event_date>v.cutoff));
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('ordinal',ordinal,'date',event_date,'settle_date',settle_date,'kind',kind,'label',source_label,'amount_minor',amount_minor::text,'quantity',quantity,'running_minor',running::text) order by ordinal),'[]') into row_data from (select x.*,v.opening_minor+sum(amount_minor) over(order by ordinal) as running from public.source_native_recovery_rows x where report_id=v.id and user_id=v.user_id) q;
  select coalesce(jsonb_agg(jsonb_build_object('label',source_label,'funded_minor',funded::text,'cancelled_minor',cancelled::text,'returned_minor',returned::text,'principal_minor',(funded-cancelled-returned)::text,'profit_minor',profit::text,'fee_minor',fee::text,'vat_minor',vat::text) order by source_label),'[]') into group_data from (select source_label,coalesce(sum(-amount_minor) filter(where kind='funding'),0) as funded,coalesce(sum(amount_minor) filter(where kind='cancellation'),0) as cancelled,coalesce(sum(amount_minor) filter(where kind='principal_return'),0) as returned,coalesce(sum(amount_minor) filter(where kind='profit'),0) as profit,coalesce(sum(-amount_minor) filter(where kind='agency_fee'),0) as fee,coalesce(sum(-amount_minor) filter(where kind='VAT'),0) as vat from public.source_native_recovery_rows where report_id=v.id and source_label is not null group by source_label) g;
  if v.source_type='wallet' and exists(select 1 from jsonb_array_elements(group_data) j where (j->>'principal_minor')::numeric<0) then valid:=false;end if;
  select coalesce(jsonb_agg(jsonb_build_object('symbol',source_symbol,'quantity',quantity) order by source_symbol),'[]') into holding_data from public.source_native_recovery_holdings where report_id=v.id and user_id=v.user_id;
  outv:=outv||jsonb_build_array(jsonb_build_object('account_id',v.account_id,'account_name',v.account_name,'source_type',v.source_type,'cutoff',v.cutoff,'valid',valid,'hold_reason',v.hold_reason,'cash_minor',case when valid then v.source_cash_minor::text else null end,'principal_minor',case when valid and v.source_type='wallet' then principal::text else null end,'realized_minor',case when valid and v.source_type='wallet' then realized::text else null end,'funding_minor',case when valid and v.source_type='wallet' then extfund::text else null end,'carrying_minor',case when valid and v.source_type='wallet' then (principal+v.source_cash_minor)::text else null end,'posted_minor',case when valid then v.posted_minor::text else null end,'pending_minor',case when valid then v.pending_minor::text else null end,'conditional_book_minor',case when valid then v.conditional_book_minor::text else null end,'mark_minor',case when valid then v.source_mark_minor::text else null end,'projected_profit_minor',case when valid then v.projected_profit_minor::text else null end,'rows',case when valid then row_data else '[]' end,'contracts',case when valid and v.source_type='wallet' then group_data else '[]' end,'holdings',case when valid then holding_data else '[]' end));
 end loop;
 return outv;
end$$;
revoke all on function public.read_source_native_recovery() from public,anon,service_role;
grant execute on function public.read_source_native_recovery() to authenticated;
