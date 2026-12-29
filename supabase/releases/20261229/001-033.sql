begin;set local lock_timeout='5s';set local statement_timeout='120s';

-- 001 source_native_recovery_review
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


-- 002 source_wallet_reviewed_cache
-- Source-native cache correction only. Bank routes, old payout economics,
-- household capital, future proceeds and whole-account ROI remain held.
create table public.source_wallet_cache_reviews(
 report_id uuid primary key, user_id uuid not null, expected_account jsonb not null, expected_positions jsonb not null,
 expected_economic jsonb not null, reviewed_by uuid not null references auth.users(id),
 review_sha text not null check(review_sha~'^[a-f0-9]{64}$'), created_at timestamptz not null default now(),
 unique(report_id,user_id), foreign key(report_id,user_id) references public.source_native_recovery_reports(id,user_id),
 check(reviewed_by<>user_id), check(jsonb_typeof(expected_account)='object' and jsonb_typeof(expected_positions)='array' and jsonb_typeof(expected_economic)='object')
);
create table public.source_wallet_cache_members(
 report_id uuid not null,user_id uuid not null,position_id uuid not null references public.sukuk_positions(id),source_label text not null,
 source_hashes jsonb not null check(jsonb_typeof(source_hashes)='array' and jsonb_array_length(source_hashes)>0),
 mapping_review_sha text not null check(mapping_review_sha~'^[a-f0-9]{64}$'),
 primary key(report_id,position_id),unique(report_id,source_label),
 foreign key(report_id,user_id) references public.source_wallet_cache_reviews(report_id,user_id)
);
create table public.source_wallet_cache_applied(
 report_id uuid primary key,user_id uuid not null,before_account jsonb not null,after_account jsonb not null,
 before_positions jsonb not null,after_positions jsonb not null,economic_unchanged jsonb not null,source_review_sha text not null,
 mapped_count integer not null,source_group_count integer not null,mapped_principal_minor text not null,
 created_at timestamptz not null default now(),
 foreign key(report_id,user_id) references public.source_wallet_cache_reviews(report_id,user_id)
);
do $$ declare t text;begin foreach t in array array['source_wallet_cache_reviews','source_wallet_cache_members','source_wallet_cache_applied'] loop
 execute format('alter table public.%I enable row level security',t);
 execute format('revoke all on public.%I from public,anon,authenticated,service_role',t);
 execute format('grant select on public.%I to authenticated',t);
 execute format('create policy own_source_wallet_cache on public.%I for select to authenticated using(user_id=(select auth.uid()))',t);
 execute format('create trigger source_wallet_cache_immutable before update or delete on public.%I for each row execute function public.deny_source_native_recovery_mutation()',t);
end loop;end$$;
create function public.source_wallet_economic_fingerprint(p_owner uuid,p_account uuid) returns jsonb language sql stable security definer set search_path='' as $$
 select jsonb_build_object('transactions',coalesce((select jsonb_agg(to_jsonb(t) order by t.id) from public.transactions t where t.user_id=p_owner and t."accountId"=p_account),'[]'),
 'investment_transactions',coalesce((select jsonb_agg(to_jsonb(t) order by t.id) from public.investment_transactions t where t.user_id=p_owner and t.account_id=p_account),'[]'),
 'payout_schedules',coalesce((select jsonb_agg(to_jsonb(t) order by t.id) from public.sukuk_payout_schedules t where t.user_id=p_owner and t.investment_account_id=p_account),'[]'),
 'payout_events',coalesce((select jsonb_agg(to_jsonb(t) order by t.id) from public.sukuk_payout_events t where t.user_id=p_owner and t.investment_account_id=p_account),'[]'))
$$;
revoke all on function public.source_wallet_economic_fingerprint(uuid,uuid) from public,anon,authenticated,service_role;
create function public.apply_reviewed_source_wallet_cache(p_report uuid) returns jsonb language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); rr public.source_native_recovery_reports%rowtype; rv public.source_wallet_cache_reviews%rowtype;a jsonb;b jsonb;pa jsonb;pb jsonb; fp jsonb;source_result jsonb;member record;g jsonb;source_rows jsonb;prior public.source_wallet_cache_applied%rowtype;target numeric;total_minor numeric:=0;cnt integer:=0;source_groups integer;
begin
 if uid is null or not exists(select 1 from public.users where id=uid and lower(trim(role))='admin' and approved is true and not signup_rejected) then raise exception 'Approved owner Admin required';end if;
 select * into rr from public.source_native_recovery_reports where id=p_report and user_id=uid and source_type='wallet' for update;
 if not found then raise exception 'Owned reviewed wallet required';end if;
 select * into rv from public.source_wallet_cache_reviews where report_id=p_report and user_id=uid;
 if not found then raise exception 'Independent source cache review required';end if;
 perform 1 from public.accounts where user_id=uid and id=rr.account_id and type='Investment' and (currency='SAR' or currency is null) and nullif(trim(coalesce(owner,'')),'') is null for update;
 if not found then raise exception 'Owned native wallet account required';end if;
 -- Lock the complete wallet positions and four economic tables against a concurrent write
 -- during this one source-native cache activation.
 lock table public.transactions,public.investment_transactions,public.sukuk_positions,public.sukuk_payout_schedules,public.sukuk_payout_events in share row exclusive mode;
 select to_jsonb(x) into a from public.accounts x where id=rr.account_id and user_id=uid;
 select coalesce(jsonb_agg(to_jsonb(x) order by x.id),'[]') into pa from public.sukuk_positions x where investment_account_id=rr.account_id and user_id=uid;
 fp:=public.source_wallet_economic_fingerprint(uid,rr.account_id);
 select x into source_result from jsonb_array_elements(public.read_source_native_recovery()) x where x->>'account_id'=rr.account_id::text;
 if source_result is null or source_result->>'valid' is distinct from 'true' or source_result->>'source_type' is distinct from 'wallet' then raise exception 'Complete source replay required';end if;
 select * into prior from public.source_wallet_cache_applied where report_id=p_report and user_id=uid;
 if found then
  if a is distinct from prior.after_account or pa is distinct from prior.after_positions or fp is distinct from prior.economic_unchanged then raise exception 'Stale previously applied source cache';end if;
  return jsonb_build_object('already_applied',true,'account_cash_minor',source_result->>'cash_minor','mapped_count',prior.mapped_count,'mapped_principal_minor',prior.mapped_principal_minor,'whole_account_closed',false);
 end if;
 if (a->>'balance')::numeric*100<>trunc((a->>'balance')::numeric*100) then raise exception 'Wallet old balance is not exact minor-unit value';end if;
 if a is distinct from rv.expected_account or pa is distinct from rv.expected_positions or fp is distinct from rv.expected_economic then raise exception 'Reviewed complete wallet or original economic state changed';end if;
 source_groups:=jsonb_array_length(source_result->'contracts');
 for member in select * from public.source_wallet_cache_members where report_id=p_report and user_id=uid order by position_id loop
  select x into g from jsonb_array_elements(source_result->'contracts') x where x->>'label'=member.source_label;
  if g is null then raise exception 'Reviewed source contract missing';end if;
  select jsonb_agg(sha order by ordinal) into source_rows from public.source_native_recovery_rows where report_id=p_report and user_id=uid and source_label=member.source_label;
  if source_rows is distinct from member.source_hashes then raise exception 'Reviewed source contract member proof mismatch';end if;
  target:=(g->>'principal_minor')::numeric/100;
  perform 1 from public.sukuk_positions where id=member.position_id and user_id=uid and investment_account_id=rr.account_id and currency='SAR';
  if not found or target<0 then raise exception 'Mapped native principal identity mismatch';end if;
  update public.sukuk_positions set outstanding_principal=target where id=member.position_id and user_id=uid and outstanding_principal is distinct from target;
  total_minor:=total_minor+(g->>'principal_minor')::numeric;cnt:=cnt+1;
 end loop;
 if cnt=0 or cnt>source_groups then raise exception 'Reviewed mapping coverage required';end if;
 target:=(source_result->>'cash_minor')::numeric/100;
 if target<0 then raise exception 'Negative native wallet cache rejected';end if;
 update public.accounts set balance=target where id=rr.account_id and user_id=uid and balance is distinct from target;
 select to_jsonb(x) into b from public.accounts x where id=rr.account_id and user_id=uid;
 select coalesce(jsonb_agg(to_jsonb(x) order by x.id),'[]') into pb from public.sukuk_positions x where investment_account_id=rr.account_id and user_id=uid;
 if b-'balance'-'updated_at' is distinct from a-'balance'-'updated_at' or jsonb_array_length(pa)<>jsonb_array_length(pb) or exists(select 1 from jsonb_array_elements(pa) j join jsonb_array_elements(pb) k on j->>'id'=k->>'id' where j-'outstanding_principal'-'updated_at' is distinct from k-'outstanding_principal'-'updated_at') or (select count(*) from jsonb_array_elements(pa) j join jsonb_array_elements(pb) k on j->>'id'=k->>'id')<>jsonb_array_length(pa) or public.source_wallet_economic_fingerprint(uid,rr.account_id) is distinct from fp then raise exception 'Unexpected economic or legal field mutation';end if;
 insert into public.source_wallet_cache_applied(report_id,user_id,before_account,after_account,before_positions,after_positions,economic_unchanged,source_review_sha,mapped_count,source_group_count,mapped_principal_minor) values(p_report,uid,a,b,pa,pb,fp,rv.review_sha,cnt,source_groups,total_minor::text);
 return jsonb_build_object('already_applied',false,'account_cash_minor',source_result->>'cash_minor','mapped_count',cnt,'mapped_principal_minor',total_minor::text,'source_group_count',source_groups,'whole_account_closed',false);
end$$;
revoke all on function public.apply_reviewed_source_wallet_cache(uuid) from public,anon,service_role;
grant execute on function public.apply_reviewed_source_wallet_cache(uuid) to authenticated;
-- No legacy movement can silently invalidate the source-native current authority.
-- Future corrections require a separately reviewed continuation; no balancing plug.
create function public.guard_reviewed_source_wallet_cache() returns trigger language plpgsql security definer set search_path='' as $$
declare oldj jsonb;newj jsonb; old_account text;new_account text;
begin
 if TG_OP<>'INSERT' then oldj:=to_jsonb(OLD);end if;
 if TG_OP<>'DELETE' then newj:=to_jsonb(NEW);end if;
 if TG_TABLE_NAME='accounts' then old_account:=oldj->>'id';new_account:=newj->>'id';
 elsif TG_TABLE_NAME='transactions' then old_account:=oldj->>'accountId';new_account:=newj->>'accountId';
 elsif TG_TABLE_NAME='investment_transactions' then old_account:=oldj->>'account_id';new_account:=newj->>'account_id';
 else old_account:=oldj->>'investment_account_id';new_account:=newj->>'investment_account_id';end if;
 if exists(select 1 from public.source_wallet_cache_applied j join public.source_native_recovery_reports r on r.id=j.report_id and r.user_id=j.user_id where r.account_id::text in(old_account,new_account)) then
  raise exception 'Source-native wallet authority requires independently reviewed continuation';
 end if;
 if TG_OP='DELETE' then return OLD;else return NEW;end if;
end$$;
revoke all on function public.guard_reviewed_source_wallet_cache() from public,anon,authenticated,service_role;
do $$ declare t text;begin foreach t in array array['accounts','transactions','investment_transactions','sukuk_positions','sukuk_payout_schedules','sukuk_payout_events'] loop
 execute format('create trigger guard_reviewed_source_wallet_cache before insert or update or delete on public.%I for each row execute function public.guard_reviewed_source_wallet_cache()',t);
end loop;end$$;
create function public.read_source_wallet_cache_audit() returns jsonb language sql stable security invoker set search_path='' as $$
 select coalesce(jsonb_agg(jsonb_build_object('account_id',r.account_id,'mapped_count',a.mapped_count,'source_group_count',a.source_group_count,'mapped_principal_minor',a.mapped_principal_minor,'before_cash_minor',trunc((a.before_account->>'balance')::numeric*100)::text,'after_cash_minor',trunc((a.after_account->>'balance')::numeric*100)::text,'whole_account_closed',false) order by r.account_id),'[]')
 from public.source_wallet_cache_applied a join public.source_native_recovery_reports r on r.id=a.report_id and r.user_id=a.user_id where a.user_id=auth.uid()
$$;
revoke all on function public.read_source_wallet_cache_audit() from public,anon,service_role;
grant execute on function public.read_source_wallet_cache_audit() to authenticated;


-- 003 source_wallet_reciprocal_reviews
-- Evidence-only cross-source memberships. No transaction, cash, income, capital,
-- legal position or source-consumption claim is posted. Do not infer generic
-- merchant identity from amount/date; independent review is required.
create table public.source_wallet_route_reviews (
 report_id uuid not null,user_id uuid not null,wallet_ordinal integer not null,wallet_sha text not null check(wallet_sha~'^[a-f0-9]{64}$'),
 peer_account_id uuid not null references public.accounts(id),peer_document_sha text not null check(peer_document_sha~'^[a-f0-9]{64}$'),
 peer_source_sha text not null check(peer_source_sha~'^[a-f0-9]{64}$'),peer_ordinal text not null check(length(trim(peer_ordinal)) between 1 and 80),
 peer_page integer,peer_line integer,peer_date date not null,peer_signed_minor bigint not null check(peer_signed_minor<>0),
 peer_reference text not null check(length(trim(peer_reference)) between 1 and 250),peer_provider_name text not null check(length(trim(peer_provider_name)) between 1 and 100),
 proof_kind text not null check(proof_kind in ('issuer_named_receipt','owner_explicit_book_pair')),
 bank_tx_id uuid references public.transactions(id),investment_tx_id uuid references public.investment_transactions(id),book_transfer_group uuid,
 owner_confirmation_reference text,reviewed_by uuid not null references auth.users(id),review_sha text not null check(review_sha~'^[a-f0-9]{64}$'),
 created_at timestamptz not null default now(),
 primary key(report_id,wallet_ordinal),unique(user_id,peer_document_sha,peer_ordinal),unique(user_id,peer_source_sha),unique(user_id,bank_tx_id),unique(user_id,investment_tx_id),
 foreign key(report_id,user_id) references public.source_native_recovery_reports(id,user_id),
 foreign key(report_id,wallet_ordinal) references public.source_native_recovery_rows(report_id,ordinal),
 check(reviewed_by<>user_id),
 check((proof_kind='issuer_named_receipt' and peer_page>0 and peer_line>0 and peer_signed_minor>0 and bank_tx_id is null and investment_tx_id is null and book_transfer_group is null and owner_confirmation_reference is null)
 or (proof_kind='owner_explicit_book_pair' and peer_page is null and peer_line is null and peer_signed_minor<0 and bank_tx_id is not null and investment_tx_id is not null and book_transfer_group is not null and owner_confirmation_reference is not null and length(trim(owner_confirmation_reference)) between 1 and 250))
);
alter table public.source_wallet_route_reviews enable row level security;
revoke all on public.source_wallet_route_reviews from public,anon,authenticated,service_role;
grant select on public.source_wallet_route_reviews to authenticated;
create policy own_source_wallet_route on public.source_wallet_route_reviews for select to authenticated using(user_id=(select auth.uid()));
create trigger immutable_source_wallet_route before update or delete on public.source_wallet_route_reviews for each row execute function public.deny_source_native_recovery_mutation();
create function public.source_wallet_route_current(v public.source_wallet_route_reviews) returns boolean language sql stable security invoker set search_path='' as $$
 select exists(
  select 1 from public.source_native_recovery_reports r join public.source_native_recovery_rows w on w.report_id=r.id and w.user_id=r.user_id
  join public.accounts a on a.id=v.peer_account_id and a.user_id=r.user_id
  where r.id=v.report_id and r.user_id=v.user_id and r.source_type='wallet' and a.id<>r.account_id and a.type='Checking' and (a.currency='SAR' or a.currency is null)
   and w.ordinal=v.wallet_ordinal and w.sha=v.wallet_sha and w.event_date=v.peer_date and w.amount_minor=-v.peer_signed_minor
   and (
    (v.proof_kind='issuer_named_receipt' and w.kind='external_withdrawal' and v.peer_signed_minor>0 and v.peer_page is not null and v.peer_line is not null and v.peer_reference<>v.peer_provider_name)
    or (v.proof_kind='owner_explicit_book_pair' and w.kind in('external_deposit','cash_deposit') and exists(
      select 1 from public.transactions t join public.investment_transactions i on i.id=v.investment_tx_id and i.user_id=t.user_id
      where t.id=v.bank_tx_id and t.user_id=v.user_id and t."accountId"=v.peer_account_id and coalesce(t."transferGroupId",t.transfer_group_id)=v.book_transfer_group
       and t.date=v.peer_date and t.status='Approved' and t.amount*100=v.peer_signed_minor and i.account_id=r.account_id
       and i.linked_cash_account_id=v.peer_account_id and i.date~'^\d{4}-\d{2}-\d{2}$' and i.date::date=v.peer_date and i.type='deposit' and i.currency='SAR' and i.total*100=w.amount_minor
    ))
   )
 )
$$;
revoke all on function public.source_wallet_route_current(public.source_wallet_route_reviews) from public,anon,service_role;
grant execute on function public.source_wallet_route_current(public.source_wallet_route_reviews) to authenticated;
create function public.validate_source_wallet_route_review() returns trigger language plpgsql security definer set search_path='' as $$
begin
 if public.source_wallet_route_current(NEW) is not true then raise exception 'Reviewed reciprocal wallet source identity or existing book pair mismatch';end if;
 return NEW;
end$$;
revoke all on function public.validate_source_wallet_route_review() from public,anon,authenticated,service_role;
create trigger validate_source_wallet_route_review before insert on public.source_wallet_route_reviews for each row execute function public.validate_source_wallet_route_review();
create function public.read_source_wallet_route_reviews() returns jsonb language sql stable security invoker set search_path='' as $$
 select coalesce(jsonb_agg(jsonb_build_object('account_id',g.account_id,'reviewed_routes',g.reviewed,'external_routes',g.total,'held_routes',g.total-g.reviewed,
 'issuer_receipts_minor',g.receipts::text,'owner_book_funding_minor',g.funding::text,'whole_account_closed',false,'route_evidence_only',true) order by g.account_id),'[]')
 from (
 select r.account_id,(select count(*) from public.source_native_recovery_rows w where w.report_id=r.id and w.user_id=r.user_id and w.kind in('external_deposit','cash_deposit','external_withdrawal')) as total,
 (select count(*) from public.source_wallet_route_reviews v where v.report_id=r.id and v.user_id=r.user_id and public.source_wallet_route_current(v)) as reviewed,
 coalesce((select sum(v.peer_signed_minor) from public.source_wallet_route_reviews v where v.report_id=r.id and v.user_id=r.user_id and v.proof_kind='issuer_named_receipt' and public.source_wallet_route_current(v)),0) as receipts,
 coalesce((select sum(-v.peer_signed_minor) from public.source_wallet_route_reviews v where v.report_id=r.id and v.user_id=r.user_id and v.proof_kind='owner_explicit_book_pair' and public.source_wallet_route_current(v)),0) as funding
 from public.source_native_recovery_reports r where r.user_id=auth.uid() and r.source_type='wallet'
 ) g
$$;
revoke all on function public.read_source_wallet_route_reviews() from public,anon,service_role;
grant execute on function public.read_source_wallet_route_reviews() to authenticated;


-- 004 third_party_reimbursement_cases
-- TEST-ONLY candidate: explicit evidence-linked classification of already-booked cash legs.
-- Memo case progress is never a ledger receivable, income, or an additional financial event.
create table public.third_party_reimbursement_cases (
 id uuid primary key, user_id uuid not null references auth.users(id), label text not null check(length(trim(label)) between 1 and 140), memo_note text not null default '' check(length(memo_note)<=2000), created_at timestamptz not null default now(), unique(id,user_id)
);
create table public.third_party_reimbursement_claims (
 id uuid primary key, user_id uuid not null references auth.users(id), case_id uuid not null, transaction_id uuid references public.transactions(id), kind text not null check(kind in ('outlay','receipt','offset')), amount numeric not null check(amount>0 and scale(amount)<=2), posted_date date not null, source_hash text not null check(source_hash ~ '^[a-f0-9]{64}$'), obligation_hash text check(obligation_hash is null or obligation_hash ~ '^[a-f0-9]{64}$'), before_snapshot jsonb not null, created_at timestamptz not null default now(), reversed_at timestamptz,
 foreign key(case_id,user_id) references public.third_party_reimbursement_cases(id,user_id), unique(user_id,source_hash), check((kind='offset' and transaction_id is null and obligation_hash is not null) or (kind in ('outlay','receipt') and transaction_id is not null and obligation_hash is null))
);
create unique index third_party_one_active_claim on public.third_party_reimbursement_claims(transaction_id) where reversed_at is null;
alter table public.third_party_reimbursement_cases enable row level security;
alter table public.third_party_reimbursement_claims enable row level security;
create policy third_party_read_own_cases on public.third_party_reimbursement_cases for select to authenticated using(user_id=(select auth.uid()));
create policy third_party_read_own_claims on public.third_party_reimbursement_claims for select to authenticated using(user_id=(select auth.uid()));
revoke all on public.third_party_reimbursement_cases,public.third_party_reimbursement_claims from public,anon,authenticated;
-- Snapshot contains original note/category metadata; browser may read only narrow view via RPC.
grant select on public.third_party_reimbursement_cases to authenticated;
grant select(id,user_id,case_id,transaction_id,kind,amount,posted_date,source_hash,obligation_hash,created_at,reversed_at) on public.third_party_reimbursement_claims to authenticated;
create function public.third_party_confirmed_category(p_kind text) returns text language sql immutable set search_path='' as $$ select case p_kind when 'outlay' then 'Third-party outlay' when 'receipt' then 'Third-party reimbursement' end $$;
-- No direct client insertion of the reserved category: an active immutable linked claim is mandatory.
create function public.guard_third_party_reimbursement_transaction() returns trigger language plpgsql security definer set search_path='' as $$
declare j public.third_party_reimbursement_claims%rowtype; desired jsonb;
begin
 if tg_op='INSERT' then if lower(trim(coalesce(new.category,''))) in ('third-party outlay','third-party reimbursement') then raise exception 'Use verified reimbursement claim.';end if;return new;end if;
 select * into j from public.third_party_reimbursement_claims where transaction_id=old.id and reversed_at is null;
 if found then
   if tg_op='DELETE' then raise exception 'Reverse reimbursement claim first.';end if;
   desired:=j.before_snapshot || jsonb_build_object('category',public.third_party_confirmed_category(j.kind),'budgetCategory',null,'budget_category',null,'category_id',null,'subcategory',null);
   if (to_jsonb(old)-'updated_at')=(j.before_snapshot-'updated_at') and (to_jsonb(new)-'updated_at')=(desired-'updated_at') then return new;end if;
   raise exception 'Reverse reimbursement claim before editing its booked transaction.';
 end if;
 if lower(trim(coalesce(old.category,''))) in ('third-party outlay','third-party reimbursement') then
   if tg_op='DELETE' then raise exception 'Reverse reimbursement claim first.';end if;
   select * into j from public.third_party_reimbursement_claims where transaction_id=old.id and reversed_at is not null order by reversed_at desc limit 1;
   if found and (to_jsonb(new)-'updated_at')=(j.before_snapshot-'updated_at') then return new;end if;
   raise exception 'Invalid reimbursement reversal.';
 end if;
 if tg_op='DELETE' then return old;end if;
 if lower(trim(coalesce(new.category,''))) in ('third-party outlay','third-party reimbursement') then raise exception 'Use verified reimbursement claim.';end if;
 return new;
end $$;
create trigger third_party_reimbursement_transaction_guard before insert or update or delete on public.transactions for each row execute function public.guard_third_party_reimbursement_transaction();
create function public.third_party_create_case(p_id uuid,p_label text,p_memo text default '') returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid();c public.third_party_reimbursement_cases%rowtype;
begin
 if u is null or not exists(select 1 from public.users where id=u and lower(trim(role))='admin' and approved is true and not signup_rejected) then raise exception 'Approved owner required.';end if;
 if p_id is null or p_label is null or length(trim(p_label)) not between 1 and 140 or p_memo is null or length(p_memo)>2000 then raise exception 'Enter a case label.';end if;
 insert into public.third_party_reimbursement_cases(id,user_id,label,memo_note) values(p_id,u,trim(p_label),trim(p_memo)) on conflict(id) do nothing;
 select * into c from public.third_party_reimbursement_cases where id=p_id and user_id=u;
 if not found or (c.label<>trim(p_label) or c.memo_note<>trim(p_memo)) then raise exception 'Case identity conflict.';end if;
 return jsonb_build_object('ok',true,'case_id',c.id,'cash_delta','0.00');
end $$;
create function public.third_party_link_claim(p_id uuid,p_case uuid,p_transaction uuid,p_kind text,p_amount text,p_date date,p_category text,p_source_hash text,p_confirmed boolean) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid();c public.third_party_reimbursement_cases%rowtype;t public.transactions%rowtype;a public.accounts%rowtype;j public.third_party_reimbursement_claims%rowtype;n numeric; owed numeric;received numeric;row_count_local integer;
begin
 if u is null or not exists(select 1 from public.users where id=u and lower(trim(role))='admin' and approved is true and not signup_rejected) then raise exception 'Approved owner required.';end if;
 if p_confirmed is distinct from true or p_id is null or p_transaction is null or p_kind is null or p_kind not in ('outlay','receipt') or p_amount is null or p_amount !~ '^\d{1,18}\.\d{2}$' or p_source_hash is null or p_source_hash !~ '^[a-f0-9]{64}$' or p_date is null or p_date>timezone('Asia/Riyadh',now())::date then raise exception 'Exact confirmed independent source required.';end if;
 n:=p_amount::numeric;if n<=0 then raise exception 'Positive exact source amount required.';end if;
 select * into c from public.third_party_reimbursement_cases where id=p_case and user_id=u for update;if not found then raise exception 'Owner case required.';end if;
 select * into j from public.third_party_reimbursement_claims where id=p_id and user_id=u;
 if found then
   if j.case_id=p_case and j.transaction_id=p_transaction and j.kind=p_kind and j.amount=n and j.posted_date=p_date and j.source_hash=p_source_hash and j.reversed_at is null and j.before_snapshot->>'category' is not distinct from p_category then return jsonb_build_object('ok',true,'already',true,'cash_delta','0.00');end if;
   raise exception 'Claim identity conflict.';
 end if;
 select * into t from public.transactions where id=p_transaction and user_id=u for update;if not found then raise exception 'Owner booked transaction not found.';end if;
 select * into a from public.accounts where id=t."accountId" and user_id=u for update;if not found or lower(trim(coalesce(a.type,''))) not in ('bank','cash','credit','checking','credit card','debit','savings') or a.currency is distinct from 'SAR' then raise exception 'Verified owner SAR bank/card account required.';end if;
 if t.status is distinct from 'Approved' or t.date::date is distinct from p_date or t.category is distinct from p_category or t.amount is distinct from (case p_kind when 'outlay' then -n else n end) or t.type is distinct from (case p_kind when 'outlay' then 'expense' else 'income' end) then raise exception 'Book changed or differs from source.';end if;
 if t."transferGroupId" is not null or t.transfer_group_id is not null or t."transferRole" is not null or t.transfer_role is not null or t.reconciliation_adjustment_id is not null or t.historical_transfer_restoration_id is not null or t.historical_false_transfer_reclassification_id is not null or coalesce(t.note,'') ilike '%__FINOVA_SPLITS__%' or coalesce(t.note,'') ilike '%installment%' or lower(trim(coalesce(t.category,''))) in ('transfer','transfers','source movement (classification held)','reconciliation adjustment','rewards statement credit','rewards cash deposit','third-party outlay','third-party reimbursement') then raise exception 'Existing linked, split or held financial event requires separate review.';end if;
 if exists(select 1 from public.account_shares where account_id=a.id) or exists(select 1 from public.budget_shared_transactions where source_transaction_id=t.id) or exists(select 1 from public.budget_shares where (owner_user_id=u or shared_with_user_id=u) and (category is null or lower(category) in ('all',lower(coalesce(t."budgetCategory",t.budget_category,''))))) then raise exception 'Shared account or budget requires separate review.';end if;
 if exists(select 1 from public.period_locks where user_id=u and year_month in(to_char(p_date,'YYYY-MM'),to_char(timezone('Asia/Riyadh',now())::date,'YYYY-MM'))) then raise exception 'Period locked.';end if;
 select coalesce(sum(amount) filter(where kind='outlay'),0),coalesce(sum(amount) filter(where kind='receipt'),0) into owed,received from public.third_party_reimbursement_claims where case_id=c.id and reversed_at is null;
 if p_kind='receipt' and owed=0 then raise exception 'Receipt requires confirmed original outlay.';end if;
 -- Overpayment remains a separately disclosed unresolved memo excess, never earned income.
 insert into public.third_party_reimbursement_claims(id,user_id,case_id,transaction_id,kind,amount,posted_date,source_hash,before_snapshot) values(p_id,u,c.id,t.id,p_kind,n,p_date,p_source_hash,to_jsonb(t));
 update public.transactions set category=public.third_party_confirmed_category(p_kind),"budgetCategory"=null,budget_category=null,category_id=null,subcategory=null where id=t.id and user_id=u;
 get diagnostics row_count_local=row_count;if row_count_local<>1 then raise exception 'Incomplete claim; rolled back.';end if;
 return jsonb_build_object('ok',true,'already',false,'cash_delta','0.00');
end $$;
create function public.third_party_reverse_claim(p_id uuid,p_confirmed boolean) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid();j public.third_party_reimbursement_claims%rowtype;t public.transactions%rowtype;prior public.transactions%rowtype;n integer;remain_out numeric;receipts numeric;
begin
 if u is null or p_confirmed is distinct from true or not exists(select 1 from public.users where id=u and lower(trim(role))='admin' and approved is true and not signup_rejected) then raise exception 'Approved owner confirmation required.';end if;
 select * into j from public.third_party_reimbursement_claims where id=p_id and user_id=u;if not found then raise exception 'Owner claim required.';end if;
 perform 1 from public.third_party_reimbursement_cases where id=j.case_id and user_id=u for update;
 select * into j from public.third_party_reimbursement_claims where id=p_id and user_id=u for update;
 if j.reversed_at is not null then return jsonb_build_object('ok',true,'already',true,'cash_delta','0.00');end if;
 if j.kind='offset' then
   if exists(select 1 from public.period_locks where user_id=u and year_month in(to_char(j.posted_date,'YYYY-MM'),to_char(timezone('Asia/Riyadh',now())::date,'YYYY-MM'))) then raise exception 'Period locked.';end if;
   update public.third_party_reimbursement_claims set reversed_at=now() where id=j.id and user_id=u;return jsonb_build_object('ok',true,'already',false,'cash_delta','0.00');
 end if;
 select * into t from public.transactions where id=j.transaction_id and user_id=u for update;if not found or t.category is distinct from public.third_party_confirmed_category(j.kind) then raise exception 'Claim ledger mismatch.';end if;
 if exists(select 1 from public.period_locks where user_id=u and year_month in(to_char(j.posted_date,'YYYY-MM'),to_char(timezone('Asia/Riyadh',now())::date,'YYYY-MM'))) then raise exception 'Period locked.';end if;
 select coalesce(sum(amount) filter(where kind='outlay' and id<>j.id),0),coalesce(sum(amount) filter(where kind in ('receipt','offset') and id<>j.id),0) into remain_out,receipts from public.third_party_reimbursement_claims where case_id=j.case_id and reversed_at is null;
 if j.kind='outlay' and remain_out=0 and receipts>0 then raise exception 'Reverse linked receipts before final outlay.';end if;
 prior:=jsonb_populate_record(null::public.transactions,j.before_snapshot);
 if exists(select 1 from public.account_shares where account_id=t."accountId") or exists(select 1 from public.budget_shared_transactions where source_transaction_id=t.id) or exists(select 1 from public.budget_shares where (owner_user_id=u or shared_with_user_id=u) and (category is null or lower(category) in ('all',lower(coalesce(prior."budgetCategory",prior.budget_category,''))))) then raise exception 'Shared account or budget requires separate review.';end if;
 update public.third_party_reimbursement_claims set reversed_at=now() where id=j.id and user_id=u;
 update public.transactions set category=prior.category,"budgetCategory"=prior."budgetCategory",budget_category=prior.budget_category,category_id=prior.category_id,subcategory=prior.subcategory where id=t.id and user_id=u;
 get diagnostics n=row_count;if n<>1 then raise exception 'Incomplete reversal; rolled back.';end if;return jsonb_build_object('ok',true,'already',false,'cash_delta','0.00');
end $$;
-- Noncash settlement reduces memo progress only. External payment and obligation proof are distinct.
create function public.third_party_link_offset(p_id uuid,p_case uuid,p_amount text,p_date date,p_source_hash text,p_obligation_hash text,p_confirmed boolean) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid();c public.third_party_reimbursement_cases%rowtype;j public.third_party_reimbursement_claims%rowtype;n numeric;
begin
 if u is null or not exists(select 1 from public.users where id=u and lower(trim(role))='admin' and approved is true and not signup_rejected) then raise exception 'Approved owner required.';end if;
 if p_confirmed is distinct from true or p_id is null or p_amount is null or p_amount !~ '^\d{1,18}\.\d{2}$' or p_source_hash is null or p_source_hash !~ '^[a-f0-9]{64}$' or p_obligation_hash is null or p_obligation_hash !~ '^[a-f0-9]{64}$' or p_source_hash=p_obligation_hash or p_date is null or p_date>timezone('Asia/Riyadh',now())::date then raise exception 'Exact external payment and separate obligation proof required.';end if;
 n:=p_amount::numeric;if n<=0 then raise exception 'Positive exact source amount required.';end if;
 select * into c from public.third_party_reimbursement_cases where id=p_case and user_id=u for update;if not found then raise exception 'Owner case required.';end if;
 select * into j from public.third_party_reimbursement_claims where id=p_id and user_id=u;
 if found then if j.case_id=p_case and j.kind='offset' and j.amount=n and j.posted_date=p_date and j.source_hash=p_source_hash and j.obligation_hash=p_obligation_hash and j.reversed_at is null then return jsonb_build_object('ok',true,'already',true,'cash_delta','0.00');end if;raise exception 'Claim identity conflict.';end if;
 if not exists(select 1 from public.third_party_reimbursement_claims where case_id=c.id and kind='outlay' and reversed_at is null) then raise exception 'Offset requires confirmed original outlay.';end if;
 if exists(select 1 from public.period_locks where user_id=u and year_month in(to_char(p_date,'YYYY-MM'),to_char(timezone('Asia/Riyadh',now())::date,'YYYY-MM'))) then raise exception 'Period locked.';end if;
 insert into public.third_party_reimbursement_claims(id,user_id,case_id,kind,amount,posted_date,source_hash,obligation_hash,before_snapshot) values(p_id,u,c.id,'offset',n,p_date,p_source_hash,p_obligation_hash,'{}'::jsonb);
 return jsonb_build_object('ok',true,'already',false,'cash_delta','0.00','memo_only',true);
end $$;
revoke all on function public.third_party_link_offset(uuid,uuid,text,date,text,text,boolean) from public,anon,authenticated;
grant execute on function public.third_party_link_offset(uuid,uuid,text,date,text,text,boolean) to authenticated;
create function public.third_party_list_cases() returns jsonb language sql security invoker set search_path='' as $$
 select coalesce(jsonb_agg(jsonb_build_object('id',c.id,'label',c.label,'memo_note',c.memo_note,'claims',coalesce((select jsonb_agg(jsonb_build_object('id',j.id,'kind',j.kind,'amount',j.amount::text,'transaction_id',j.transaction_id,'source_hash',j.source_hash,'obligation_hash',j.obligation_hash,'posted_date',j.posted_date,'reversed_at',j.reversed_at) order by j.created_at,j.id) from public.third_party_reimbursement_claims j where j.case_id=c.id and j.user_id=c.user_id),'[]'::jsonb)) order by c.created_at desc),'[]'::jsonb) from public.third_party_reimbursement_cases c where c.user_id=auth.uid()
$$;
revoke all on function public.third_party_list_cases() from public,anon,authenticated;
grant execute on function public.third_party_list_cases() to authenticated;
revoke all on function public.third_party_confirmed_category(text),public.guard_third_party_reimbursement_transaction(),public.third_party_create_case(uuid,text,text),public.third_party_link_claim(uuid,uuid,uuid,text,text,date,text,text,boolean),public.third_party_reverse_claim(uuid,boolean) from public,anon,authenticated;
grant execute on function public.third_party_create_case(uuid,text,text),public.third_party_link_claim(uuid,uuid,uuid,text,text,date,text,text,boolean),public.third_party_reverse_claim(uuid,boolean) to authenticated;


-- 005 recovered_broker_native_source_review
-- TEST ONLY rebuilt independent source authority from original broker document and opening image.
-- A new reviewed identity, not restoration of lost UAT IDs or financial ledger activation.
do $$begin if not exists(select 1 from pg_roles where rolname='finova_source_custodian') then create role finova_source_custodian nologin;end if;if not exists(select 1 from pg_roles where rolname='finova_source_reviewer') then create role finova_source_reviewer nologin;end if;end$$;
grant usage on schema auth to finova_source_custodian,finova_source_reviewer;
grant execute on function auth.uid() to finova_source_custodian,finova_source_reviewer;
create table public.recovered_broker_source_reviews(
 id uuid primary key,user_id uuid not null references auth.users(id),account_id uuid not null references public.accounts(id),portfolio_id uuid not null references public.investment_portfolios(id),
 manifest jsonb not null,source_rows jsonb not null,manifest_hash text not null,result jsonb not null,intake_actor uuid not null references auth.users(id),
 created_at timestamptz not null default now(),unique(user_id,portfolio_id,manifest_hash),check(user_id<>intake_actor));
create table public.recovered_broker_source_confirmations(
 review_id uuid primary key references public.recovered_broker_source_reviews(id),reviewer_actor uuid not null references auth.users(id),manifest_hash text not null,reviewed_at timestamptz not null default now());
alter table public.recovered_broker_source_reviews enable row level security;
alter table public.recovered_broker_source_confirmations enable row level security;
revoke all on public.recovered_broker_source_reviews,public.recovered_broker_source_confirmations from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create trigger immutable_recovered_broker_review before update or delete on public.recovered_broker_source_reviews for each row execute function public.deny_exact_execution_evidence_mutation();
create trigger immutable_recovered_broker_confirmation before update or delete on public.recovered_broker_source_confirmations for each row execute function public.deny_exact_execution_evidence_mutation();

-- Exact integer rational arithmetic. No intermediate numeric division or rounding.
create function public.rbr_rat(n numeric,d numeric default 1) returns jsonb language plpgsql immutable strict set search_path='' as $$
declare g numeric;begin if d=0 or n<>trunc(n) or d<>trunc(d) then raise exception 'Exact integer rational required';end if;if d<0 then n:=-n;d:=-d;end if;g:=public.exact_numeric_gcd(abs(n),d);if n=0 then return '{"n":"0","d":"1"}'::jsonb;end if;return jsonb_build_object('n',div(n,g)::text,'d',div(d,g)::text);end$$;
create function public.rbr_decimal(v text) returns jsonb language plpgsql immutable strict set search_path='' as $$
declare x numeric;m numeric;begin if v!~'^-?[0-9]{1,18}(\.[0-9]{1,18})?$' then raise exception 'Exact finite input decimal required';end if;x:=v::numeric;m:=('1'||repeat('0',scale(x)))::numeric;return public.rbr_rat(x*m,m);end$$;
create function public.rbr_op(a jsonb,b jsonb,op text) returns jsonb language plpgsql immutable strict set search_path='' as $$
declare an numeric:=(a->>'n')::numeric;ad numeric:=(a->>'d')::numeric;bn numeric:=(b->>'n')::numeric;bd numeric:=(b->>'d')::numeric;
begin case op when '+' then return public.rbr_rat(an*bd+bn*ad,ad*bd);when '-' then return public.rbr_rat(an*bd-bn*ad,ad*bd);when '*' then return public.rbr_rat(an*bn,ad*bd);when '/' then return public.rbr_rat(an*bd,ad*bn);else raise exception 'Unknown rational operation';end case;end$$;
create function public.rbr_cmp(a jsonb,b jsonb) returns integer language sql immutable strict set search_path='' as $$select sign((a->>'n')::numeric*(b->>'d')::numeric-(b->>'n')::numeric*(a->>'d')::numeric)::int$$;
revoke all on function public.rbr_rat(numeric,numeric),public.rbr_decimal(text),public.rbr_op(jsonb,jsonb,text),public.rbr_cmp(jsonb,jsonb) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;

-- Source-native cash FIFO, separate from gross execution-currency accounting. Normalize
-- verified pre-split unit phases, preserving all original economic settlement cash.
create function public.rbr_replay(p_rows jsonb,p_actions jsonb,p_alias jsonb,p_disposition jsonb) returns jsonb language plpgsql immutable set search_path='' as $$
declare r jsonb;ac jsonb;rev jsonb;z jsonb:='{"n":"0","d":"1"}';q jsonb;basis jsonb;take jsonb;remaining jsonb;cost jsonb;used jsonb;arr jsonb;lot jsonb;lots jsonb:='{}';newlots jsonb;sym text;item record;current jsonb:='{}';realized jsonb:=z;openbasis jsonb:=z;before_qty jsonb;trades int:=0;reversals int:=0;qty_total jsonb;seen text[]:='{}';
begin
 for r in select value from jsonb_array_elements(p_rows) order by (value->>'sequence')::int loop
  if r->>'kind'='reversal' then if (r->>'sequence')::int is distinct from (p_disposition->>'reversal_sequence')::int then raise exception 'Unreviewed cash reversal';end if;reversals:=reversals+1;continue;end if;
  if r->>'kind' not in('buy','sell') then continue;end if;trades:=trades+1;
  sym:=coalesce(p_alias->>(r->>'symbol'),r->>'symbol');q:=public.rbr_decimal(r->>'quantity');basis:=public.rbr_decimal(abs((r->>'amount_sar')::numeric)::text);
  if sym is null or public.rbr_cmp(q,z)<=0 or public.rbr_cmp(basis,z)<=0 then raise exception 'Strict positive source quantity and settlement required';end if;
  for ac in select value from jsonb_array_elements(p_actions) where value->>'symbol'=sym loop
   if left(r->>'datetime',10)::date<(ac->>'adjusted_date')::date then q:=public.rbr_op(q,public.rbr_rat((ac->>'numerator')::numeric,(ac->>'denominator')::numeric),'*');end if;
  end loop;
  arr:=coalesce(lots->sym,'[]'::jsonb);
  if not sym=any(seen) then seen:=array_append(seen,sym);end if;
  if p_disposition is not null and sym=p_disposition->>'symbol' and (r->>'sequence')::int=(p_disposition->>'sale_sequence')::int then
   if r->>'kind'<>'sell' then raise exception 'Reviewed disposal must be sale source';end if;
   select value into rev from jsonb_array_elements(p_rows) where (value->>'sequence')::int=(p_disposition->>'reversal_sequence')::int;
   if not found or rev->>'kind'<>'reversal' or rev->>'symbol' is distinct from r->>'symbol' or rev->>'quantity' is not null or rev->>'price' is not null or (rev->>'amount_sar')::numeric>=0 or (rev->>'sequence')::int<=(r->>'sequence')::int then raise exception 'Exact separate cash-only reversal required';end if;
   before_qty:=z;for lot in select value from jsonb_array_elements(arr) loop before_qty:=public.rbr_op(before_qty,lot->'q','+');end loop;
   if public.rbr_cmp(before_qty,public.rbr_decimal(p_disposition->>'economic_quantity'))<>0 or public.rbr_cmp(q,before_qty)<=0 then raise exception 'Reviewed economic disposition must equal complete post-split open position; original excess preserved';end if;
   q:=before_qty;basis:=public.rbr_op(basis,public.rbr_decimal(rev->>'amount_sar'),'+');if public.rbr_cmp(basis,z)<=0 then raise exception 'Invalid reviewed economic cash proceeds';end if;
  end if;
  if r->>'kind'='buy' then lots:=jsonb_set(lots,array[sym],arr||jsonb_build_array(jsonb_build_object('q',q,'b',basis)),true);continue;end if;
  remaining:=q;cost:=z;newlots:='[]'::jsonb;
  for lot in select value from jsonb_array_elements(arr) loop
   if public.rbr_cmp(remaining,z)=0 then newlots:=newlots||jsonb_build_array(lot);continue;end if;
   take:=case when public.rbr_cmp(remaining,lot->'q')<0 then remaining else lot->'q' end;
   used:=public.rbr_op(lot->'b',public.rbr_op(take,lot->'q','/'),'*');
   cost:=public.rbr_op(cost,used,'+');remaining:=public.rbr_op(remaining,take,'-');
   if public.rbr_cmp(take,lot->'q')<>0 then newlots:=newlots||jsonb_build_array(jsonb_build_object('q',public.rbr_op(lot->'q',take,'-'),'b',public.rbr_op(lot->'b',used,'-')));end if;
  end loop;
  if public.rbr_cmp(remaining,z)<>0 then raise exception 'Incomplete source FIFO inventory';end if;
  lots:=jsonb_set(lots,array[sym],newlots,true);realized:=public.rbr_op(realized,public.rbr_op(basis,cost,'-'),'+');
 end loop;
 if p_disposition is not null and reversals<>1 then raise exception 'Expected exactly one reviewed reversal';elsif p_disposition is null and reversals<>0 then raise exception 'Unclassified reversal';end if;
 for item in select * from jsonb_each(lots) loop
  qty_total:=z;for lot in select value from jsonb_array_elements(item.value) loop qty_total:=public.rbr_op(qty_total,lot->'q','+');openbasis:=public.rbr_op(openbasis,lot->'b','+');end loop;
  current:=jsonb_set(current,array[item.key],qty_total,true);
 end loop;
 return jsonb_build_object('realized_settled_before_explicit_charges',realized,'open_settled_basis',openbasis,'quantities',current,'trade_count',trades,'historical_symbol_count',cardinality(seen),'reversal_count',reversals);
end$$;
revoke all on function public.rbr_replay(jsonb,jsonb,jsonb,jsonb) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
-- Existing historical mark remains exact when later independently observed current cash
-- has a verified lineage. If lineage is absent, preserve original cash equality guard.
create function public.rbr_cash_basis_matches(u uuid,a uuid,p uuid,h uuid,cash numeric)
returns boolean language plpgsql stable security definer set search_path='' as $$
declare verified boolean;
begin
 if to_regprocedure('public.recovered_broker_cash_lineage_matches(uuid,uuid,uuid,uuid)') is not null then
  execute 'select public.recovered_broker_cash_lineage_matches($1,$2,$3,$4)' into verified using u,a,p,h;
  if verified is not null then return verified;end if;
 end if;
 if to_regprocedure('public.recovered_owner_dated_dividend_anchor_matches(uuid,uuid,uuid,uuid)') is not null then
  execute 'select public.recovered_owner_dated_dividend_anchor_matches($1,$2,$3,$4)' into verified using u,a,p,h;
  if verified is not null then return verified;end if;
 end if;
 return exists(select 1 from public.accounts x where x.user_id=u and x.id=a and x.balance=cash);
end;$$;
revoke all on function public.rbr_cash_basis_matches(uuid,uuid,uuid,uuid,numeric) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
-- Only exclude a separately confirmed immutable historical extension from the
-- original source cutoff check; the original reviewed source result itself remains unchanged.
create function public.rbr_is_reviewed_historical_dividend_extension(u uuid,a uuid,p uuid,h uuid,t uuid)
returns boolean language plpgsql stable security definer set search_path='' as $$
declare v boolean;
begin
 if to_regprocedure('public.recovered_owner_historical_dividend_member(uuid,uuid,uuid,uuid,uuid)') is null then return false;end if;
 execute 'select public.recovered_owner_historical_dividend_member($1,$2,$3,$4,$5)' into v using u,a,p,h,t;
 return coalesce(v,false);
end;$$;
revoke all on function public.rbr_is_reviewed_historical_dividend_extension(uuid,uuid,uuid,uuid,uuid) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.rbr_project(p_owner uuid,p_account uuid,p_portfolio uuid,p_manifest jsonb,p_rows jsonb) returns jsonb language plpgsql stable security definer set search_path='' as $$
declare r jsonb;g jsonb;m jsonb;x jsonb;sr jsonb;f record;t record;ac record;mark record;orig jsonb;rows_count int:=0;seq int;src_date date;running numeric;amount numeric;kind text;seen_hash text[]:='{}';capital_used int[]:='{}';capital_book uuid[]:='{}';nontrade_used int[]:='{}';n int;dep numeric:=0;wd numeric:=0;divd numeric:=0;fee numeric:=0;vat numeric:=0;reversal numeric:=0;counts jsonb:='{}';action_list jsonb:='[]';aliases jsonb:='{}';dispose jsonb:=p_manifest->'disposition';rr jsonb;h record;zero jsonb:='{"n":"0","d":"1"}';unreal jsonb;netreal jsonb;gain jsonb;roi jsonb;neutral numeric;cur_n int:=0;
begin
 if not exists(select 1 from public.accounts a join public.investment_portfolios p on p.account_id=a.id where a.id=p_account and p.id=p_portfolio and a.user_id=p_owner and p.user_id=p_owner and a.type='Investment' and a.currency='SAR' and coalesce(trim(a.owner),'')='' and coalesce(trim(p.owner),'')='' and not exists(select 1 from public.account_shares s where s.account_id=a.id)) then raise exception 'Owned unmatched broker scope';end if;
 if jsonb_typeof(p_rows) is distinct from 'array' or jsonb_array_length(p_rows) not between 1 and 10000 or p_manifest->>'scope' is distinct from 'reviewed_complete_original_broker_source_recovery' or coalesce(p_manifest->>'document_pdf_sha','')!~'^[0-9a-f]{64}$' or coalesce(p_manifest->>'document_opening_sha','')!~'^[0-9a-f]{64}$' or p_manifest->>'document_pdf_sha'=p_manifest->>'document_opening_sha' or coalesce(p_manifest->>'neutral_owner_confirmation_hash','')!~'^[0-9a-f]{64}$' or coalesce(p_manifest->>'mark_hold_confirmation_hash','')!~'^[0-9a-f]{64}$' then raise exception 'Complete reviewed original source manifest required';end if;
 running:=(p_manifest->>'opening_sar')::numeric;
 for r in select value from jsonb_array_elements(p_rows) loop
  rows_count:=rows_count+1;kind:=r->>'kind';
  if (r->>'sequence')::int is distinct from rows_count or coalesce(r->>'extraction_hash','')!~'^[0-9a-f]{64}$' or r->>'extraction_hash'=any(seen_hash)
  or coalesce(r->>'source_document','') not in(p_manifest->>'document_pdf_sha',p_manifest->>'document_opening_sha') or coalesce(r->>'printed_page','')!~'^[1-9][0-9]{0,8}$' or coalesce(r->>'source_row','')!~'^[1-9][0-9]{0,8}$'
  or (r->>'source_document'=p_manifest->>'document_opening_sha' and (r->>'printed_page')::int not in (1,2))
  or (r->>'source_document'=p_manifest->>'document_pdf_sha' and (r->>'printed_page')::int<3)
  or coalesce(r->>'datetime','')!~'^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}$' or left(r->>'datetime',10)::date not between (p_manifest->>'source_start')::date and (p_manifest->>'source_end')::date
  or coalesce(kind,'') not in('initial','deposit','withdrawal','buy','sell','dividend','fee','vat','reversal') or jsonb_typeof(r->'amount_sar') is distinct from 'string' or coalesce(r->>'amount_sar','')!~'^-?[0-9]{1,13}\.[0-9]{5}$'
  or jsonb_typeof(r->'running_sar') is distinct from 'string' or coalesce(r->>'running_sar','')!~'^-?[0-9]{1,13}\.[0-9]{5}$' then raise exception 'Exact complete physical source row required';end if;
  seen_hash:=array_append(seen_hash,r->>'extraction_hash');amount:=(r->>'amount_sar')::numeric;running:=running+amount;
  if running<>(r->>'running_sar')::numeric or not ((kind='initial' and amount=0) or (kind in('deposit','sell','dividend') and amount>0) or (kind in('withdrawal','buy','fee','vat','reversal') and amount<0)) then raise exception 'Exact source running cash or sign differs';end if;
  if kind in('buy','sell') and (coalesce(r->>'currency','') not in('USD','SAR') or coalesce(r->>'symbol','')!~'^[A-Z0-9.]{1,20}$' or jsonb_typeof(r->'quantity') is distinct from 'string' or jsonb_typeof(r->'price') is distinct from 'string' or public.rbr_cmp(public.rbr_decimal(r->>'quantity'),zero)<=0 or public.rbr_cmp(public.rbr_decimal(r->>'price'),zero)<=0) then raise exception 'Original exact trade fields required';end if;
  if kind='reversal' and (r->>'quantity' is not null or r->>'price' is not null) then raise exception 'Reversal source cannot acquire invented quantity or price';end if;
  counts:=jsonb_set(counts,array[kind],to_jsonb(coalesce((counts->>kind)::int,0)+1),true);
  case kind when 'deposit' then dep:=dep+amount;when 'withdrawal' then wd:=wd-amount;when 'dividend' then divd:=divd+amount;when 'fee' then fee:=fee+amount;when 'vat' then vat:=vat+amount;when 'reversal' then reversal:=reversal+amount;else null;end case;
 end loop;
 if running<>(p_manifest->>'closing_sar')::numeric or counts is distinct from p_manifest->'source_counts' or rows_count<>(p_manifest->>'expected_rows')::int or (select count(distinct (row_source->>'source_document',row_source->>'printed_page',row_source->>'source_row')) from jsonb_array_elements(p_rows) row_source)<>rows_count then raise exception 'Source completeness/closing or physical identity differs';end if;
 -- Revalidate original live immutable canonical memberships and their actual preimages.
 for g in select value from jsonb_array_elements(p_manifest->'capital_groups') loop
  select j into orig from public.verified_native_capital_membership_batches b cross join lateral jsonb_array_elements(b.groups) j where b.id=(g->>'batch_id')::uuid and b.user_id=p_owner and b.account_id=p_account and j->>'id'=g->>'group_id' and not exists(select 1 from public.verified_native_capital_membership_revocations v where v.batch_id=b.id);
  if not found or jsonb_array_length(orig->'source_hashes')<>jsonb_array_length(g->'sequences') or not((orig->'source_hashes') @> (g->'prior_source_hashes') and (orig->'source_hashes') <@ (g->'prior_source_hashes')) then raise exception 'Existing original immutable capital group differs';end if;
  for m in select value from jsonb_array_elements(orig->'legacy_rows') loop
   select to_jsonb(i) actual into t from public.investment_transactions i where i.id=(m->>'id')::uuid and i.user_id=p_owner and i.account_id=p_account and public.is_native_economic_capital(i);
   if not found or t.actual is distinct from m->'prior_row' or (m->>'id')::uuid=any(capital_book) then raise exception 'Capital group book source changed or duplicated';end if;capital_book:=array_append(capital_book,(m->>'id')::uuid);
  end loop;
  for seq in select value::int from jsonb_array_elements_text(g->'sequences') loop
   select value into sr from jsonb_array_elements(p_rows) where (value->>'sequence')::int=seq;
   if not found or seq=any(capital_used) or sr->>'kind' is distinct from orig->>'type' or left(sr->>'datetime',10) is distinct from orig->>'date' or abs((sr->>'amount_sar')::numeric) is distinct from (orig->>'amount_sar')::numeric then raise exception 'Original source capital occurrence differs';end if;capital_used:=array_append(capital_used,seq);
  end loop;
 end loop;
 for m in select value from jsonb_array_elements(p_manifest->'supplemental_capital') loop
  seq:=(m->>'sequence')::int;select value into sr from jsonb_array_elements(p_rows) where (value->>'sequence')::int=seq;
  if not found or seq=any(capital_used) or sr->>'kind' not in('deposit','withdrawal') or (m->>'legacy_id')::uuid=any(capital_book) or m->>'review_basis' is distinct from 'recovered_source_occurrence_existing_book_no_new_cash' then raise exception 'Exact supplemental occurrence review required';end if;
  select i.id,i.date,i.type,i.total,i.updated_at into t from public.investment_transactions i where i.id=(m->>'legacy_id')::uuid and i.user_id=p_owner and i.account_id=p_account and public.is_native_economic_capital(i);
  if not found or t.date is distinct from m->>'expected_book_date' or t.updated_at is distinct from (m->>'expected_book_version')::timestamptz or t.type is distinct from sr->>'kind' or t.total is distinct from abs((sr->>'amount_sar')::numeric) then raise exception 'Supplemental existing capital row changed';end if;
  capital_book:=array_append(capital_book,t.id);capital_used:=array_append(capital_used,seq);
 end loop;
 if cardinality(capital_used)<>(select count(*) from jsonb_array_elements(p_rows) z where z->>'kind' in('deposit','withdrawal')) or cardinality(capital_book)<>cardinality(capital_used) or (select count(*) from public.investment_transactions i where i.user_id=p_owner and i.account_id=p_account and public.is_native_economic_capital(i))<>cardinality(capital_book) or (select coalesce(sum(case when i.type='deposit' then i.total else -i.total end),0) from public.investment_transactions i where i.user_id=p_owner and i.account_id=p_account and public.is_native_economic_capital(i))<>dep-wd then raise exception 'Complete source/economic capital membership required';end if;
 -- Every previously independently reviewed dividend and fee/VAT fact must match recovered
 -- native cash and exact original book preimage. No fee inferred from USD conversion.
 for m in select value from jsonb_array_elements(p_manifest->'nontrade_map') loop
  select ft.fact,ft.prior_row,ft.legacy_transaction_id,ft.kind into f from public.verified_native_nontrade_facts ft join public.verified_native_nontrade_batches b on b.id=ft.batch_id where ft.batch_id=(m->>'batch_id')::uuid and ft.source_hash=m->>'prior_source_hash' and ft.user_id=p_owner and ft.account_id=p_account and not exists(select 1 from public.verified_native_nontrade_revocations v where v.batch_id=b.id);
  if not found or not exists(select 1 from public.investment_transactions i where i.id=f.legacy_transaction_id and i.user_id=p_owner and to_jsonb(i)=f.prior_row) then raise exception 'Original nontrade source fact or book snapshot changed';end if;
  if f.kind='dividend_receipt' and jsonb_array_length(m->'sequences')<>1 or f.kind='trade_fee_vat' and jsonb_array_length(m->'sequences')<>2 or f.kind not in ('dividend_receipt','trade_fee_vat') then raise exception 'Exact source cost/dividend group required';end if;
  for seq in select value::int from jsonb_array_elements_text(m->'sequences') loop
   select value into sr from jsonb_array_elements(p_rows) where (value->>'sequence')::int=seq;
   if not found or seq=any(nontrade_used) or left(sr->>'datetime',10) is distinct from f.fact->>'source_date' or sr->>'symbol' is distinct from f.fact->>'symbol'
   or not coalesce((f.kind='dividend_receipt' and sr->>'kind'='dividend' and (sr->>'amount_sar')::numeric=(f.fact->>'source_receipt_sar')::numeric) or (f.kind='trade_fee_vat' and ((sr->>'kind'='fee' and -(sr->>'amount_sar')::numeric=(f.fact->>'source_fee_sar')::numeric) or (sr->>'kind'='vat' and -(sr->>'amount_sar')::numeric=(f.fact->>'source_vat_sar')::numeric))),false) then raise exception 'Original nontrade native occurrence differs';end if;nontrade_used:=array_append(nontrade_used,seq);
  end loop;
 end loop;
 if cardinality(nontrade_used)<>(select count(*) from jsonb_array_elements(p_rows) z where z->>'kind' in('dividend','fee','vat')) then raise exception 'Complete native distribution and cost evidence required';end if;
 -- Source split action facts independently persisted in old active source authority.
 for m in select value from jsonb_array_elements(p_manifest->'split_commits') loop
  select e.symbol,e.action,e.source_events into ac from public.exact_split_source_evidence e where e.id=(m->>'id')::uuid and e.user_id=p_owner and e.portfolio_id=p_portfolio and e.account_id=p_account and not exists(select 1 from public.exact_split_source_revocations v where v.commit_id=e.id);
  if not found or ac.action is distinct from m->'action' or ac.action->>'cash_in_lieu' is distinct from 'none_proven' or (select count(*) from jsonb_array_elements(p_rows) z where z->>'symbol'=ac.symbol and z->>'kind' in('buy','sell'))<>jsonb_array_length(ac.source_events) then raise exception 'Existing exact split source scope differs';end if;
  for x in select value from jsonb_array_elements(ac.source_events) loop
   if (select count(*) from jsonb_array_elements(p_rows) z where z->>'symbol'=ac.symbol and left(z->>'datetime',10)=x->>'trade_date' and substring(z->>'datetime',12)=x->>'trade_time' and z->>'kind'=x->>'type' and (z->>'quantity')::numeric=(x->>'quantity')::numeric and (z->>'price')::numeric=(x->>'price')::numeric and abs((z->>'amount_sar')::numeric)=(x->>'cash_sar')::numeric)<>1 then raise exception 'Original exact split execution mismatch';end if;
  end loop;
  action_list:=action_list||jsonb_build_array(jsonb_build_object('symbol',ac.symbol,'adjusted_date',ac.action->>'adjusted_trading_date','numerator',ac.action->>'numerator','denominator',ac.action->>'denominator'));
 end loop;
 for m in select value from jsonb_array_elements(p_manifest->'aliases') loop
  select c.symbol,c.source_events into ac from public.exact_execution_evidence_commits c where c.id=(m->>'commit_id')::uuid and c.user_id=p_owner and c.account_id=p_account and c.portfolio_id=p_portfolio and c.symbol=m->>'canonical_symbol' and not exists(select 1 from public.exact_execution_evidence_revocations v where v.commit_id=c.id);
  if not found or aliases ? (m->>'raw_symbol') or (select count(*) from jsonb_array_elements(p_rows) z where z->>'symbol'=m->>'raw_symbol' and z->>'kind' in('buy','sell'))<>jsonb_array_length(ac.source_events) then raise exception 'Existing reviewed listing alias source scope differs';end if;
  for x in select value from jsonb_array_elements(ac.source_events) loop
   if (select count(*) from jsonb_array_elements(p_rows) z where z->>'symbol'=m->>'raw_symbol' and left(z->>'datetime',10)=x->>'trade_date' and substring(z->>'datetime',12)=x->>'trade_time' and z->>'kind'=x->>'type' and (z->>'quantity')::numeric=(x->>'quantity')::numeric and (z->>'price')::numeric=(x->>'price')::numeric and abs((z->>'amount_sar')::numeric)=(x->>'cash_sar')::numeric)<>1 then raise exception 'Original exact alias execution mismatch';end if;
  end loop;
  aliases:=jsonb_set(aliases,array[m->>'raw_symbol'],to_jsonb(m->>'canonical_symbol'),true);
 end loop;
 if dispose is not null and jsonb_typeof(dispose)='object' then
  select e.source_events,e.symbol into ac from public.exact_corporate_cash_source_evidence e where e.id=(dispose->>'cash_evidence_id')::uuid and e.user_id=p_owner and e.account_id=p_account and e.portfolio_id=p_portfolio and e.symbol=dispose->>'symbol' and not exists(select 1 from public.exact_corporate_cash_source_revocations v where v.commit_id=e.id);
  if not found or coalesce(dispose->>'official_fact_sha','')!~'^[0-9a-f]{64}$' or dispose->>'official_fact_sha' is distinct from encode(sha256(convert_to(
   '{"symbol":'||to_json(dispose->>'symbol')::text||',"numerator":'||to_json(dispose->>'numerator')::text||',"denominator":'||to_json(dispose->>'denominator')::text||',"effective_at":'||to_json(dispose->>'effective_at')::text||',"adjusted_trading_date":'||to_json(dispose->>'adjusted_date')::text||',"exchange_url":'||to_json(dispose->>'exchange_url')::text||',"issuer_url":'||to_json(dispose->>'issuer_url')::text||'}','UTF8')),'hex')
   or coalesce(dispose->>'exchange_url','')!~'^https://' or coalesce(dispose->>'issuer_url','')!~'^https://' or not exists(select 1 from public.holdings where user_id=p_owner and portfolio_id=p_portfolio and symbol=ac.symbol and quantity=0) or (select count(*) from jsonb_array_elements(p_rows) z where z->>'symbol'=ac.symbol and z->>'kind' in('buy','sell','reversal'))<>jsonb_array_length(ac.source_events) then raise exception 'Independent split action, complete original reversal cash and owner zero required';end if;
  for x in select value from jsonb_array_elements(ac.source_events) loop
   if (select count(*) from jsonb_array_elements(p_rows) z where z->>'symbol'=ac.symbol and left(z->>'datetime',10)=x->>'source_date' and substring(z->>'datetime',12)=x->>'source_time' and (z->>'amount_sar')::numeric=(x->>'signed_sar')::numeric and z->>'kind'=case when x->>'kind'='corporate_reversal_cash' then 'reversal' else x->>'kind' end)<>1 then raise exception 'Original corporate source occurrence mismatch';end if;
  end loop;
  action_list:=action_list||jsonb_build_array(jsonb_build_object('symbol',ac.symbol,'adjusted_date',dispose->>'adjusted_date','numerator',dispose->>'numerator','denominator',dispose->>'denominator'));
 else dispose:=null;end if;
 rr:=public.rbr_replay(p_rows,action_list,aliases,dispose);
 for h in select symbol,quantity from public.holdings where user_id=p_owner and portfolio_id=p_portfolio loop
  if rr->'quantities'->h.symbol is null or public.rbr_cmp(rr->'quantities'->h.symbol,public.rbr_decimal(h.quantity::text))<>0 then raise exception 'All actual holdings must match source quantities';end if;if h.quantity<>0 then cur_n:=cur_n+1;end if;
 end loop;
 if (select count(*) from public.holdings where user_id=p_owner and portfolio_id=p_portfolio)<>(select count(*) from jsonb_object_keys(rr->'quantities')) then raise exception 'Actual history symbol scope incomplete';end if;
 select s.* into mark from public.broker_statement_snapshots s where s.id=(p_manifest->>'mark_id')::uuid and s.user_id=p_owner and s.account_id=p_account and s.portfolio_id=p_portfolio and s.currency='SAR' and not exists(select 1 from public.broker_statement_snapshots n where n.supersedes_id=s.id);
 if not found or mark.gross_deposits<>dep or mark.gross_withdrawals<>wd or mark.as_of_date<(p_manifest->>'source_end')::date or mark.mark_hash is distinct from p_manifest->>'mark_hash' or not public.rbr_cash_basis_matches(p_owner,p_account,p_portfolio,mark.id,mark.broker_cash) or exists(select 1 from public.investment_transactions i where i.user_id=p_owner and i.account_id=p_account and i.date>(p_manifest->>'source_end') and i.date<=mark.as_of_date::text and (i.type in('buy','sell','dividend') or public.is_native_economic_capital(i)) and not (i.type='dividend' and public.rbr_is_reviewed_historical_dividend_extension(p_owner,p_account,p_portfolio,mark.id,i.id))) then raise exception 'Historical independently confirmed owner mark/capital/cutoff differs';end if;
 neutral:=mark.broker_cash-running;unreal:=public.rbr_op(public.rbr_decimal(mark.equities_value::text),rr->'open_settled_basis','-');
 netreal:=public.rbr_op(rr->'realized_settled_before_explicit_charges',public.rbr_decimal((fee+vat)::text),'+');
 gain:=public.rbr_op(public.rbr_op(public.rbr_op(netreal,public.rbr_decimal(divd::text),'+'),unreal,'+'),public.rbr_decimal(neutral::text),'+');
 if public.rbr_cmp(gain,public.rbr_decimal((mark.equities_value+mark.broker_cash-dep+wd)::text))<>0 or dep<=wd then raise exception 'Exact dated native economic decomposition differs';end if;
 roi:=public.rbr_op(public.rbr_op(gain,public.rbr_rat(100),'*'),public.rbr_decimal((dep-wd)::text),'/');
 return rr||jsonb_build_object('status','reviewed_recovered_dated_source_economics','historical_only',true,'financial_posting',false,'original_identity_restored',false,'source_count',rows_count,'source_counts',counts,'capital_members',cardinality(capital_used),'nontrade_occurrences',cardinality(nontrade_used),'current_position_count',cur_n,'source_end',p_manifest->>'source_end','as_of_date',mark.as_of_date,'gross_deposits',dep::text,'gross_withdrawals',wd::text,'net_capital',(dep-wd)::text,'source_cash',running::text,'owner_cash',mark.broker_cash::text,'equities',mark.equities_value::text,'fee',fee::text,'vat',vat::text,'dividends',divd::text,'neutral_cutoff_difference',neutral::text,'realized_after_known_charges',netreal,'unrealized_source_basis',unreal,'gain',gain,'roi_percent',roi,'bank_routing_closed',false,'per_symbol_fee_allocation',false);
end$$;
revoke all on function public.rbr_project(uuid,uuid,uuid,jsonb,jsonb) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.retain_recovered_broker_source_review(p_id uuid,p_owner uuid,p_account uuid,p_portfolio uuid,p_manifest jsonb,p_rows jsonb,p_pdf bytea,p_opening bytea,p_digest text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid();r jsonb;old public.recovered_broker_source_reviews%rowtype;digest text;
begin
 digest:=encode(sha256(convert_to(jsonb_build_array(p_manifest,p_rows)::text,'UTF8')),'hex');
 if actor is null or actor=p_owner or p_id is null or p_pdf is null or p_opening is null or octet_length(p_pdf) not between 1 and 20000000 or octet_length(p_opening) not between 1 and 20000000 or encode(sha256(p_pdf),'hex') is distinct from p_manifest->>'document_pdf_sha' or encode(sha256(p_opening),'hex') is distinct from p_manifest->>'document_opening_sha' or digest is distinct from p_digest then raise exception 'Independent exact original bytes and row manifest required';end if;
 perform pg_advisory_xact_lock(hashtextextended(p_owner::text||p_portfolio::text,213280));
 r:=public.rbr_project(p_owner,p_account,p_portfolio,p_manifest,p_rows);
 select * into old from public.recovered_broker_source_reviews where id=p_id or (user_id=p_owner and portfolio_id=p_portfolio and manifest_hash=digest);
 if found then if old.id=p_id and old.user_id=p_owner and old.account_id=p_account and old.portfolio_id=p_portfolio and old.manifest=p_manifest and old.source_rows=p_rows and old.result=r and old.intake_actor=actor then return jsonb_build_object('status','already_retained','financial_posting',false);end if;raise exception 'Conflicting recovered source review';end if;
 if exists(select 1 from public.recovered_broker_source_reviews where user_id=p_owner and portfolio_id=p_portfolio) then raise exception 'Existing recovered scope requires independent supersession review';end if;
 insert into public.recovered_broker_source_reviews(id,user_id,account_id,portfolio_id,manifest,source_rows,manifest_hash,result,intake_actor) values(p_id,p_owner,p_account,p_portfolio,p_manifest,p_rows,digest,r,actor);
 return jsonb_build_object('status','retained_original_bytes_source_recovery','financial_posting',false);
end$$;
revoke all on function public.retain_recovered_broker_source_review(uuid,uuid,uuid,uuid,jsonb,jsonb,bytea,bytea,text) from public,anon,authenticated,service_role,finova_source_reviewer;
grant execute on function public.retain_recovered_broker_source_review(uuid,uuid,uuid,uuid,jsonb,jsonb,bytea,bytea,text) to finova_source_custodian;

create function public.confirm_recovered_broker_source_review(p_id uuid,p_manifest jsonb,p_rows jsonb,p_pdf bytea,p_opening bytea,p_digest text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid();o public.recovered_broker_source_reviews%rowtype;prior public.recovered_broker_source_confirmations%rowtype;r jsonb;
begin
 select * into o from public.recovered_broker_source_reviews where id=p_id for update;
 if not found or actor is null or actor in(o.user_id,o.intake_actor) or p_pdf is null or p_opening is null or encode(sha256(p_pdf),'hex') is distinct from o.manifest->>'document_pdf_sha' or encode(sha256(p_opening),'hex') is distinct from o.manifest->>'document_opening_sha' or p_manifest is distinct from o.manifest or p_rows is distinct from o.source_rows or p_digest is distinct from o.manifest_hash or encode(sha256(convert_to(jsonb_build_array(p_manifest,p_rows)::text,'UTF8')),'hex') is distinct from o.manifest_hash then raise exception 'Separate independent original-byte source confirmation required';end if;
 r:=public.rbr_project(o.user_id,o.account_id,o.portfolio_id,p_manifest,p_rows);if r is distinct from o.result then raise exception 'Recovered financial source scope changed';end if;
 select * into prior from public.recovered_broker_source_confirmations where review_id=p_id;
 if found and (prior.reviewer_actor<>actor or prior.manifest_hash<>o.manifest_hash) then raise exception 'Conflicting source confirmation';end if;
 if not found then insert into public.recovered_broker_source_confirmations values(p_id,actor,o.manifest_hash,now());end if;
 return r||jsonb_build_object('persisted',true,'review_id',p_id);
end$$;
revoke all on function public.confirm_recovered_broker_source_review(uuid,jsonb,jsonb,bytea,bytea,text) from public,anon,authenticated,service_role,finova_source_custodian;
grant execute on function public.confirm_recovered_broker_source_review(uuid,jsonb,jsonb,bytea,bytea,text) to finova_source_reviewer;

create function public.read_my_recovered_broker_source_reviews() returns jsonb language plpgsql stable security definer set search_path='' as $$
declare uid uuid:=auth.uid();o public.recovered_broker_source_reviews%rowtype;r jsonb;outrows jsonb:='[]';
begin
 if uid is null or not exists(select 1 from public.users where id=uid and lower(trim(role))='admin' and approved and not signup_rejected) then raise exception 'Approved owner admin required';end if;
 for o in select s.* from public.recovered_broker_source_reviews s join public.recovered_broker_source_confirmations c on c.review_id=s.id and c.manifest_hash=s.manifest_hash and c.reviewer_actor<>s.intake_actor and c.reviewer_actor<>s.user_id where s.user_id=uid loop
  begin
   r:=public.rbr_project(o.user_id,o.account_id,o.portfolio_id,o.manifest,o.source_rows);if r is distinct from o.result then raise exception 'Stale reviewed scope';end if;
   outrows:=outrows||jsonb_build_array((r-'quantities')||jsonb_build_object('review_id',o.id,'portfolio_id',o.portfolio_id,'account_id',o.account_id));
  exception when others then outrows:=outrows||jsonb_build_array(jsonb_build_object('review_id',o.id,'status','recovery_scope_stale','financial_posting',false));end;
 end loop;return outrows;
end$$;
revoke all on function public.read_my_recovered_broker_source_reviews() from public,anon,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.read_my_recovered_broker_source_reviews() to authenticated;


-- 006 exact_corporate_reversal_disposition
-- Recovery candidate, isolated source-only successor. Does not alter any financial ledger.
-- Requires prior immutable whole-statement authority + corporate cash source evidence.
create table public.exact_corporate_reversal_dispositions(
 id uuid primary key,owner_id uuid not null references auth.users(id),reviewer_id uuid not null references auth.users(id),
 source_id uuid not null unique references public.exact_corporate_cash_source_evidence(id),
 statement_proof_id uuid not null references public.recovered_broker_source_reviews(id),
 portfolio_id uuid not null references public.investment_portfolios(id),
 plan jsonb not null,review_hash text not null check(review_hash~'^[a-f0-9]{64}$'),result jsonb not null,created_at timestamptz not null default now(),
 check(owner_id<>reviewer_id)
);
create table public.exact_corporate_reversal_activations(
 disposition_id uuid primary key references public.exact_corporate_reversal_dispositions(id),
 owner_id uuid not null references auth.users(id),result_hash text not null check(result_hash~'^[a-f0-9]{64}$'),created_at timestamptz not null default now()
);
alter table public.exact_corporate_reversal_dispositions enable row level security;
alter table public.exact_corporate_reversal_activations enable row level security;
revoke all on public.exact_corporate_reversal_dispositions,public.exact_corporate_reversal_activations from public,anon,authenticated,service_role;
create trigger immutable_exact_corporate_reversal_disposition before update or delete on public.exact_corporate_reversal_dispositions for each row execute function public.deny_exact_execution_evidence_mutation();
create trigger immutable_exact_corporate_reversal_activation before update or delete on public.exact_corporate_reversal_activations for each row execute function public.deny_exact_execution_evidence_mutation();

-- Pure exact arithmetic over already admitted raw facts. The final economic sale
-- quantity is derived only from exact pre-action inventory and independently
-- reviewed ratio/owner-zero; reversal raw row never gets quantity or sale identity.
create function public.replay_exact_corporate_reversal_disposition(p_events jsonb,p_action jsonb)
returns jsonb language plpgsql immutable security invoker set search_path='' as $$
declare raw jsonb;e jsonb;events jsonb:='[]';lots_q numeric[]:='{}';lots_p numeric[]:='{}';q numeric;p numeric;qty numeric:=0;gross numeric:=0;pre_q numeric:=0;open_basis numeric:=0;cash numeric:=0;native_total numeric:=0;
 sale jsonb;reversal jsonb;split_d date;num numeric;den numeric;phase text;take numeric;left_q numeric;lot_index int;n int:=0;rank int;prev_date date;prev_time time;prev_seq int:=0;
 source_rank int;fact_bytes text;seen_hash text[]:='{}';seen_ids text[]:='{}';ref_signed numeric:=0;raw_summary jsonb;
begin
 if jsonb_typeof(p_action) is distinct from 'object' or exists(select 1 from jsonb_object_keys(p_action) k where k not in('symbol','numerator','denominator','effective_at','adjusted_trading_date','issuer_url','exchange_url','reviewed_fact_sha256','source_kind')) or p_action->>'source_kind' is distinct from 'independently_reviewed_primary_reverse_split' or coalesce(p_action->>'issuer_url','')!~'^https://' or coalesce(p_action->>'exchange_url','')!~'^https://' or coalesce(p_action->>'reviewed_fact_sha256','')!~'^[a-f0-9]{64}$' or coalesce(p_action->>'effective_at','')!~'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}[+-]\d{2}:\d{2}$' or left(p_action->>'effective_at',10) is distinct from p_action->>'adjusted_trading_date' then raise exception 'Independently reviewed primary corporate action required';end if;
 fact_bytes:='{"symbol":'||to_json(p_action->>'symbol')::text||',"numerator":'||to_json(p_action->>'numerator')::text||',"denominator":'||to_json(p_action->>'denominator')::text||',"effective_at":'||to_json(p_action->>'effective_at')::text||',"adjusted_trading_date":'||to_json(p_action->>'adjusted_trading_date')::text||',"exchange_url":'||to_json(p_action->>'exchange_url')::text||',"issuer_url":'||to_json(p_action->>'issuer_url')::text||'}';
 if p_action->>'reviewed_fact_sha256' is distinct from encode(sha256(convert_to(fact_bytes,'UTF8')),'hex') then raise exception 'Reviewed primary action facts hash differs';end if;
 if coalesce(p_action->>'numerator','')!~'^[1-9][0-9]{0,8}$' or coalesce(p_action->>'denominator','')!~'^[1-9][0-9]{0,8}$' then raise exception 'Exact source ratio required';end if;
 num:=(p_action->>'numerator')::numeric;den:=(p_action->>'denominator')::numeric;split_d:=(p_action->>'adjusted_trading_date')::date;
 if num>=den or split_d is null then raise exception 'Explicit reverse split required';end if;
 raw_summary:=public.preview_corporate_cash_source(p_events);
 if (raw_summary->>'reversal_count')::int<>1 then raise exception 'Exactly one explicit raw corporate cash reversal required';end if;
 select value into reversal from jsonb_array_elements(p_events) where value->>'kind'='corporate_reversal_cash';
 if (select count(*) from jsonb_array_elements(p_events) where value->>'kind' in('buy','sell') and (value->>'source_date')::date>=split_d)<>1 then raise exception 'Single post-action source trade required; ambiguous disposition';end if;
 select value into sale from jsonb_array_elements(p_events) where value->>'kind' in('buy','sell') and (value->>'source_date')::date>=split_d;
 if sale->>'kind'<>'sell' or (sale->>'source_date')::date<>split_d or (reversal->>'source_date')::date<=split_d or (reversal->>'source_date')::date>split_d+7 or (reversal->>'sequence')::int<=(sale->>'sequence')::int or (sale->>'signed_sar')::numeric+(reversal->>'signed_sar')::numeric<=0 then raise exception 'Reversal source order or sale cash inconsistent';end if;
 for e in select value from jsonb_array_elements(p_events) loop
  if (e->>'sequence')::int<=prev_seq or (e->>'source_date')::date<prev_date or ((e->>'source_date')::date=prev_date and (e->>'source_time')::time<prev_time) then raise exception 'Raw source ordering differs';end if;
  prev_seq:=(e->>'sequence')::int;prev_date:=(e->>'source_date')::date;prev_time:=(e->>'source_time')::time;
  native_total:=native_total+(e->>'signed_sar')::numeric;
  if e->>'kind'='corporate_reversal_cash' then continue;end if;
  if e->>'legacy_id'=any(seen_ids) or e->>'source_hash'=any(seen_hash) then raise exception 'Duplicate source execution';end if;
  seen_ids:=array_append(seen_ids,e->>'legacy_id');seen_hash:=array_append(seen_hash,e->>'source_hash');
  if (e->>'source_date')::date<split_d then
   q:=(e->>'quantity')::numeric*num/den;p:=(e->>'price_usd')::numeric*den/num;
   if q*den<>(e->>'quantity')::numeric*num or p*num<>(e->>'price_usd')::numeric*den then raise exception 'Non-terminating normalized ratio requires rational successor';end if;
   pre_q:=pre_q+(e->>'quantity')::numeric*case when e->>'kind'='buy' then 1 else -1 end;
   cash:=abs((e->>'signed_sar')::numeric);
  else
   q:=qty;p:=(e->>'price_usd')::numeric;cash:=(sale->>'signed_sar')::numeric+(reversal->>'signed_sar')::numeric;
   if q<=0 or q*den<>pre_q*num or trunc(q)<>q or (sale->>'quantity')::numeric<=q or cash<=0 then raise exception 'Exact split-adjusted final inventory not uniquely proven';end if;
   for lot_index in 1..coalesce(array_length(lots_q,1),0) loop open_basis:=open_basis+lots_q[lot_index]*lots_p[lot_index];end loop;
  end if;
  if q<=0 or p<=0 or cash<=0 then raise exception 'Positive normalized trade facts required';end if;
  if e->>'kind'='buy' then lots_q:=array_append(lots_q,q);lots_p:=array_append(lots_p,p);qty:=qty+q;
  else
   if q>qty then raise exception 'Sale exceeds source-proven inventory';end if;
   qty:=qty-q;left_q:=q;
   for lot_index in 1..coalesce(array_length(lots_q,1),0) loop
    exit when left_q=0;take:=least(left_q,lots_q[lot_index]);gross:=gross+take*(p-lots_p[lot_index]);lots_q[lot_index]:=lots_q[lot_index]-take;left_q:=left_q-take;
   end loop;
   if left_q<>0 then raise exception 'Incomplete exact FIFO';end if;
  end if;
  select count(*) into source_rank from jsonb_array_elements(p_events) x where x->>'kind' in('buy','sell') and x->>'source_date'=e->>'source_date' and (x->>'sequence')::int<(e->>'sequence')::int;
  events:=events||jsonb_build_array(jsonb_build_object('id',e->>'legacy_id','sourceHash',e->>'source_hash','date',e->>'source_date','time',e->>'source_time','rank',source_rank,'type',e->>'kind','quantity',trim_scale(q)::text,'displayedPriceUsd',trim_scale(p)::text,'sourceReportedCashSar',trim_scale(cash)::text));
  ref_signed:=ref_signed+q*p*3.75*case when e->>'kind'='buy' then -1 else 1 end;
  n:=n+1;
 end loop;
 if qty<>0 or pre_q<=0 or jsonb_array_length(events)<>(raw_summary->>'raw_trade_count')::int then raise exception 'Final zero inventory or source membership not exact';end if;
 return jsonb_build_object('status','verified_canonical_economic_disposition','symbol',p_action->>'symbol','action',p_action,'pre_split_quantity',trim_scale(pre_q)::text,'derived_post_split_quantity',trim_scale(pre_q*num/den)::text,'raw_sale_quantity',sale->>'quantity','raw_reversal_quantity','not_quoted','raw_sale_source_hash',sale->>'source_hash','raw_reversal_source_hash',reversal->>'source_hash','raw_reversal_cash_sar',reversal->>'signed_sar','economic_sale_cash_sar',trim_scale((sale->>'signed_sar')::numeric+(reversal->>'signed_sar')::numeric)::text,'gross_realized_usd',trim_scale(gross)::text,'open_basis_before_disposition_usd',trim_scale(open_basis)::text,'final_quantity','0','native_source_cash_sar',trim_scale(native_total)::text,'source_vs_reference_unclassified_sar',trim_scale(native_total-ref_signed)::text,'execution_rows',events,'raw_trade_count',n,'raw_reversal_count',1,'net_realized','unavailable','roi','unavailable','cash_posted',false,'ledger_mutated',false,'actual_ledger_closed',false);
end;$$;
revoke all on function public.replay_exact_corporate_reversal_disposition(jsonb,jsonb) from public,anon,authenticated,service_role;

-- Restore same shared source authority, rather than re-admit private statement bytes
-- or trust the previous fixture clock. Source review is immutable and must be active.
create function public.calculate_recovered_corporate_reversal(p_source uuid,p_statement uuid,p_action jsonb)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare c public.exact_corporate_cash_source_evidence%rowtype;s public.recovered_broker_source_reviews%rowtype;r jsonb;checked jsonb;e jsonb;raw jsonb;seen text[]:='{}';raw_kind text;
begin
 select * into c from public.exact_corporate_cash_source_evidence x where x.id=p_source and not exists(select 1 from public.exact_corporate_cash_source_revocations v where v.commit_id=x.id);
 if not found or c.symbol is distinct from p_action->>'symbol' then raise exception 'Active owned original corporate cash proof required';end if;
 select * into s from public.recovered_broker_source_reviews where id=p_statement and user_id=c.user_id and account_id=c.account_id and portfolio_id=c.portfolio_id;
 if not found or jsonb_typeof(s.source_rows) is distinct from 'array' or jsonb_typeof(s.manifest) is distinct from 'object' or not exists(select 1 from public.recovered_broker_source_confirmations a where a.review_id=s.id and a.manifest_hash=s.manifest_hash and s.manifest_hash=encode(sha256(convert_to(jsonb_build_array(s.manifest,s.source_rows)::text,'UTF8')),'hex') and a.reviewer_actor<>s.intake_actor and a.reviewer_actor<>s.user_id) then raise exception 'Active matching whole-statement custody required';end if;
 checked:=public.rbr_project(s.user_id,s.account_id,s.portfolio_id,s.manifest,s.source_rows);if checked is distinct from s.result then raise exception 'Independent source scope stale';end if;
 if s.manifest->'disposition'->>'cash_evidence_id' is distinct from c.id::text or s.manifest->'disposition'->>'symbol' is distinct from c.symbol or s.manifest->'disposition'->>'official_fact_sha' is distinct from p_action->>'reviewed_fact_sha256' or s.manifest->'disposition'->>'adjusted_date' is distinct from p_action->>'adjusted_trading_date' or s.manifest->'disposition'->>'numerator' is distinct from p_action->>'numerator' or s.manifest->'disposition'->>'denominator' is distinct from p_action->>'denominator' or s.manifest->'disposition'->>'issuer_url' is distinct from p_action->>'issuer_url' or s.manifest->'disposition'->>'exchange_url' is distinct from p_action->>'exchange_url' then raise exception 'Primary corporate action differs from independently confirmed shared manifest';end if;
 if not exists(select 1 from public.accounts where user_id=c.user_id and id=c.account_id and type='Investment' and currency='SAR' and nullif(trim(coalesce(owner,'')),'') is null)
 or not exists(select 1 from public.investment_portfolios where user_id=c.user_id and id=c.portfolio_id and account_id=c.account_id and currency='USD' and nullif(trim(coalesce(owner,'')),'') is null)
 or not exists(select 1 from public.reconciliation_adjustments where id=c.anchor_id and user_id=c.user_id and entity_id=c.account_id and entity_type='account' and mechanism='reconcile_balance' and status in('applied','noop') and reversed_by_adjustment_id is null and actual_value=c.expected_cash)
 or (select count(*) from public.holdings where user_id=c.user_id and portfolio_id=c.portfolio_id and symbol=c.symbol and quantity=0)<>1
 or (select count(*) from public.holdings where user_id=c.user_id and portfolio_id=c.portfolio_id and symbol=c.symbol)<>1
 or (select jsonb_agg(to_jsonb(t) order by t.id) from public.investment_transactions t where t.user_id=c.user_id and t.account_id=c.account_id and t.portfolio_id=c.portfolio_id and t.symbol=c.symbol and t.type in('buy','sell')) is distinct from c.original_rows
 then raise exception 'Original scope, owner zero or exact ledger snapshots changed';end if;
 if (select count(*) from jsonb_array_elements(s.source_rows) x where x->>'symbol'=c.symbol and x->>'kind' in('buy','sell','reversal','corporate_reversal_cash'))<>jsonb_array_length(c.source_events) then raise exception 'Whole source symbol coverage differs';end if;
 for e in select value from jsonb_array_elements(c.source_events) loop
  if (select count(*) from jsonb_array_elements(s.source_rows) x where (x->>'sequence')::int=(e->>'sequence')::int)<>1 then raise exception 'Ambiguous whole-source occurrence';end if;
  select value into raw from jsonb_array_elements(s.source_rows) where (value->>'sequence')::int=(e->>'sequence')::int;
  raw_kind:=case when raw->>'kind'='reversal' then 'corporate_reversal_cash' else raw->>'kind' end;
  if raw->>'symbol' is distinct from c.symbol or raw_kind is distinct from e->>'kind' or (raw->>'datetime')::timestamp is distinct from ((e->>'source_date')||'T'||(e->>'source_time'))::timestamp or (raw->>'amount_sar')::numeric is distinct from (e->>'signed_sar')::numeric or (raw->>'running_sar')::numeric is distinct from (e->>'closing_sar')::numeric or coalesce(raw->>'extraction_hash','')!~'^[a-f0-9]{64}$' or raw->>'extraction_hash'=any(seen) then raise exception 'Immutable whole source occurrence differs';end if;
  if e->>'kind' in('buy','sell') then if (raw->>'quantity')::numeric is distinct from (e->>'quantity')::numeric or (raw->>'price')::numeric is distinct from (e->>'price_usd')::numeric or raw->>'currency' is distinct from 'USD' then raise exception 'Raw trade details differ';end if;
  elsif raw->>'quantity' is not null or raw->>'price' is not null then raise exception 'Raw reversal quantity not quoted';end if;
  seen:=array_append(seen,raw->>'extraction_hash');
 end loop;
 r:=public.replay_exact_corporate_reversal_disposition(c.source_events,p_action);
 return r||jsonb_build_object('source_id',c.id,'statement_proof_id',s.id,'account_id',c.account_id,'portfolio_id',c.portfolio_id,'legacy_unmatched_count',jsonb_array_length(c.unmatched_legacy_ids),'whole_source_claim_hash',encode(sha256(convert_to(to_jsonb(seen)::text,'UTF8')),'hex'),'whole_review_manifest_hash',s.manifest_hash);
end;$$;
revoke all on function public.calculate_recovered_corporate_reversal(uuid,uuid,jsonb) from public,anon,authenticated,service_role;

create function public.attest_exact_corporate_reversal_disposition(p_id uuid,p_source uuid,p_statement uuid,p_action jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid();c public.exact_corporate_cash_source_evidence%rowtype;r jsonb;h text;j public.exact_corporate_reversal_dispositions%rowtype;
begin
 select * into c from public.exact_corporate_cash_source_evidence where id=p_source;
 if not found or actor is null or actor=c.user_id or p_id is null or not exists(select 1 from public.recovered_broker_source_reviews z where z.id=p_statement and z.user_id=c.user_id and actor<>z.intake_actor) or not exists(select 1 from public.users where id=actor and approved and not signup_rejected and lower(trim(role))='admin') then raise exception 'Independent approved reviewer required';end if;
 r:=public.calculate_recovered_corporate_reversal(p_source,p_statement,p_action);
 h:=encode(sha256(convert_to((p_action||jsonb_build_object('reviewed_result',r))::text,'UTF8')),'hex');
 select * into j from public.exact_corporate_reversal_dispositions where id=p_id;
 if found then if j.source_id<>p_source or j.statement_proof_id<>p_statement or j.reviewer_id<>actor or j.review_hash<>h or j.result is distinct from r then raise exception 'Immutable corporate disposition review conflict';end if;
 else insert into public.exact_corporate_reversal_dispositions(id,owner_id,reviewer_id,source_id,statement_proof_id,portfolio_id,plan,review_hash,result) values(p_id,c.user_id,actor,p_source,p_statement,c.portfolio_id,p_action,h,r);end if;
 return jsonb_build_object('status','reviewed_not_activated','id',p_id,'review_hash',h);
end;$$;
revoke all on function public.attest_exact_corporate_reversal_disposition(uuid,uuid,uuid,jsonb) from public,anon,authenticated,service_role;
grant execute on function public.attest_exact_corporate_reversal_disposition(uuid,uuid,uuid,jsonb) to finova_source_reviewer;

create function public.activate_exact_corporate_reversal_disposition(p_id uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare j public.exact_corporate_reversal_dispositions%rowtype;r jsonb;h text;old public.exact_corporate_reversal_activations%rowtype;before_fin jsonb;
begin
 select * into j from public.exact_corporate_reversal_dispositions where id=p_id and owner_id=auth.uid() for share;
 if not found or not exists(select 1 from public.users where id=auth.uid() and approved and not signup_rejected and lower(trim(role))='admin') then raise exception 'Owned reviewed corporate disposition required';end if;
 before_fin:=public.native_nontrade_financial_snapshot(j.owner_id);
 r:=public.calculate_recovered_corporate_reversal(j.source_id,j.statement_proof_id,j.plan);
 if r is distinct from j.result or j.review_hash is distinct from encode(sha256(convert_to((j.plan||jsonb_build_object('reviewed_result',r))::text,'UTF8')),'hex') then raise exception 'Reviewed corporate disposition stale';end if;
 h:=encode(sha256(convert_to(r::text,'UTF8')),'hex');
 select * into old from public.exact_corporate_reversal_activations where disposition_id=p_id;
 if found then if old.owner_id<>j.owner_id or old.result_hash<>h then raise exception 'Active corporate successor conflict';end if;
 else insert into public.exact_corporate_reversal_activations(disposition_id,owner_id,result_hash) values(p_id,j.owner_id,h);end if;
 if public.native_nontrade_financial_snapshot(j.owner_id) is distinct from before_fin then raise exception 'Financial data changed, rollback';end if;
 return r;
end;$$;
revoke all on function public.activate_exact_corporate_reversal_disposition(uuid) from public,anon,authenticated,service_role;
grant execute on function public.activate_exact_corporate_reversal_disposition(uuid) to authenticated;
create function public.read_exact_corporate_reversal_dispositions()
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare j record;r jsonb;out_rows jsonb:='[]';
begin
 for j in select d.*,a.result_hash from public.exact_corporate_reversal_dispositions d join public.exact_corporate_reversal_activations a on a.disposition_id=d.id and a.owner_id=d.owner_id where d.owner_id=auth.uid() order by d.id loop
  begin
   r:=public.calculate_recovered_corporate_reversal(j.source_id,j.statement_proof_id,j.plan);
   if j.result is distinct from r or j.result_hash is distinct from encode(sha256(convert_to(r::text,'UTF8')),'hex') then raise exception 'Stale source review';end if;
   out_rows:=out_rows||jsonb_build_array(r);
  exception when others then
   out_rows:=out_rows||jsonb_build_array(jsonb_build_object('status','stale_review_required','source_id',j.source_id,'portfolio_id',j.portfolio_id));
  end;
 end loop;
 return out_rows;
end;$$;
revoke all on function public.read_exact_corporate_reversal_dispositions() from public,anon,authenticated,service_role;
grant execute on function public.read_exact_corporate_reversal_dispositions() to authenticated;


-- 007 finova_scheduled_job_controls
-- Candidate only; installs no scheduler/cron or external delivery. No existing preference activates a worker.
create table public.finova_job_preferences(user_id uuid not null references auth.users(id),job text not null check(job in('weekly_digest','rewards_expiry','net_worth_snapshot','recurring_due')),enabled boolean not null default false,version bigint not null default 1,updated_at timestamptz not null default clock_timestamp(),primary key(user_id,job));
create table public.finova_job_runs(id uuid primary key default gen_random_uuid(),user_id uuid not null references auth.users(id),job text not null check(job in('weekly_digest','rewards_expiry','net_worth_snapshot','recurring_due')),period date not null,claimed_at timestamptz not null default clock_timestamp(),finished_at timestamptz,status text not null check(status in('running','succeeded','failed','held')),reason text check(reason in('completed','no_due_work','data_held','runtime_failure','delivery_failed','delivery_unknown','paused_after_claim')),unique(user_id,job,period),check((status='running' and finished_at is null and reason is null) or (status<>'running' and finished_at is not null and reason is not null)));
alter table public.finova_job_preferences enable row level security;alter table public.finova_job_runs enable row level security;
revoke all on public.finova_job_preferences,public.finova_job_runs from public,anon,authenticated,service_role;
create function public.finova_job_owner(u uuid) returns boolean language sql stable security definer set search_path='' as $$select u is not null and exists(select 1 from public.users x where x.id=u and x.approved and not x.signup_rejected and lower(trim(x.role))='admin')$$;
create function public.finova_job_catalog() returns table(job text,cadence text,trigger_kind text,execution_ready boolean,hold_reason text) language sql immutable set search_path='' as $$values ('weekly_digest','Weekly · Monday period (Asia/Riyadh)','External trigger not verified',true,null::text),('rewards_expiry','Daily (Asia/Riyadh)','External trigger not verified',false,'Automatic reward expiry requires an atomic exact lot/account mutation; current worker is held.'),('net_worth_snapshot','Monthly (Asia/Riyadh)','On app login / readiness',true,null::text),('recurring_due','Daily (Asia/Riyadh)','On app login / readiness',true,null::text)$$;
create function public.finova_job_period(j text,t timestamptz) returns date language sql immutable set search_path='' as $$select case j when 'weekly_digest' then date_trunc('week',t at time zone 'Asia/Riyadh')::date when 'net_worth_snapshot' then date_trunc('month',t at time zone 'Asia/Riyadh')::date else (t at time zone 'Asia/Riyadh')::date end$$;
create function public.read_my_finova_scheduled_jobs() returns jsonb language plpgsql stable security definer set search_path='' as $$declare u uuid:=auth.uid();outv jsonb;begin
 if not public.finova_job_owner(u) then raise exception 'Owner scheduler scope required';end if;
 select jsonb_agg(jsonb_build_object('job',c.job,'cadence',c.cadence,'trigger_kind',c.trigger_kind,'execution_ready',c.execution_ready,'hold_reason',c.hold_reason,'enabled',coalesce(p.enabled,false),'version',coalesce(p.version,0)::text,'last_run',case when r.id is null then null else jsonb_build_object('period',r.period,'status',case when r.status='running' and r.claimed_at<now()-interval '15 minutes' then 'stale' else r.status end,'claimed_at',r.claimed_at,'finished_at',r.finished_at,'reason',r.reason) end,'current_period',public.finova_job_period(c.job,now()),'last_failure',case when f.id is null then null else jsonb_build_object('claimed_at',f.claimed_at,'finished_at',f.finished_at,'reason',f.reason) end) order by c.job) into outv from public.finova_job_catalog() c left join public.finova_job_preferences p on p.user_id=u and p.job=c.job left join lateral(select z.* from public.finova_job_runs z where z.user_id=u and z.job=c.job order by z.claimed_at desc limit 1)r on true left join lateral(select z.* from public.finova_job_runs z where z.user_id=u and z.job=c.job and z.status='failed' order by z.claimed_at desc limit 1)f on true;return outv;end$$;
create function public.set_my_finova_job_enabled(p_job text,p_enabled boolean,p_version text) returns jsonb language plpgsql security definer set search_path='' as $$declare u uuid:=auth.uid();c record;v bigint;begin
 if not public.finova_job_owner(u) or p_enabled is null or coalesce(p_version,'')!~'^(0|[1-9][0-9]{0,17})$' then raise exception 'Owner scheduler change requires exact current version';end if;
 select * into c from public.finova_job_catalog() x where x.job=p_job;if not found or (p_enabled and not c.execution_ready) then raise exception 'Job execution is held';end if;
 perform pg_advisory_xact_lock(hashtextextended('finova:job:'||u::text||':'||p_job,0));select x.version into v from public.finova_job_preferences x where x.user_id=u and x.job=p_job;
 if coalesce(v,0)<>p_version::bigint then raise exception 'Scheduler setting changed; refresh';end if;
 insert into public.finova_job_preferences(user_id,job,enabled) values(u,p_job,p_enabled) on conflict(user_id,job) do update set enabled=excluded.enabled,version=finova_job_preferences.version+1,updated_at=clock_timestamp();return public.read_my_finova_scheduled_jobs();end$$;
create function public.finova_claim_job(u uuid,j text) returns jsonb language plpgsql security definer set search_path='' as $$declare c record;p boolean;d date;i uuid;begin
 if not public.finova_job_owner(u) then raise exception 'Owner scheduler scope required';end if;select * into c from public.finova_job_catalog() x where x.job=j;if not found or not c.execution_ready then return jsonb_build_object('status','held');end if;
 perform pg_advisory_xact_lock(hashtextextended('finova:job:'||u::text||':'||j,0));select x.enabled into p from public.finova_job_preferences x where x.user_id=u and x.job=j;if p is distinct from true then return jsonb_build_object('status','paused');end if;d:=public.finova_job_period(j,clock_timestamp());
 -- Never overlap another period while an earlier claim remains unresolved.
 if exists(select 1 from public.finova_job_runs x where x.user_id=u and x.job=j and x.period<>d and x.status='running') then return jsonb_build_object('status','held');end if;
 -- No automatic retry, even for failed/stale runs: external side effects may have happened.
 insert into public.finova_job_runs(user_id,job,period,status) values(u,j,d,'running') on conflict(user_id,job,period) do nothing returning id into i;if i is null then return jsonb_build_object('status','duplicate');end if;return jsonb_build_object('status','claimed','run_id',i,'period',d);end$$;
create function public.claim_my_finova_job(p_job text) returns jsonb language plpgsql security definer set search_path='' as $$begin if p_job not in('net_worth_snapshot','recurring_due') then raise exception 'Client cannot claim service job';end if;return public.finova_claim_job(auth.uid(),p_job);end$$;
create function public.claim_service_finova_job(p_user uuid,p_job text) returns jsonb language plpgsql security definer set search_path='' as $$begin if p_job not in('weekly_digest','rewards_expiry') then raise exception 'Service cannot claim client job';end if;return public.finova_claim_job(p_user,p_job);end$$;
create function public.finova_finish_job(u uuid,i uuid,j text,s text,r text) returns boolean language plpgsql security definer set search_path='' as $$begin
 if not public.finova_job_owner(u) or not ((s='succeeded' and r in('completed','no_due_work')) or (s='failed' and r in('runtime_failure','delivery_failed','delivery_unknown')) or (s='held' and r in('data_held','paused_after_claim'))) then raise exception 'Invalid scheduler completion';end if;
 update public.finova_job_runs x set status=s,reason=r,finished_at=clock_timestamp() where x.id=i and x.user_id=u and x.job=j and x.status='running';return found;end$$;
create function public.finish_my_finova_job(p_run uuid,p_job text,p_status text,p_reason text) returns boolean language plpgsql security definer set search_path='' as $$begin if p_job not in('net_worth_snapshot','recurring_due') then raise exception 'Client cannot finish service job';end if;return public.finova_finish_job(auth.uid(),p_run,p_job,p_status,p_reason);end$$;
create function public.finish_service_finova_job(p_user uuid,p_run uuid,p_job text,p_status text,p_reason text) returns boolean language plpgsql security definer set search_path='' as $$begin if p_job not in('weekly_digest','rewards_expiry') then raise exception 'Service cannot finish client job';end if;return public.finova_finish_job(p_user,p_run,p_job,p_status,p_reason);end$$;
create function public.finova_service_job_still_enabled(p_user uuid,p_run uuid,p_job text) returns boolean language sql stable security definer set search_path='' as $$select public.finova_job_owner(p_user) and exists(select 1 from public.finova_job_preferences p join public.finova_job_runs r on r.user_id=p.user_id and r.job=p.job where p.user_id=p_user and p.job=p_job and p.enabled and r.id=p_run and r.status='running' and r.claimed_at>=now()-interval '15 minutes')$$;
revoke all on function public.finova_job_owner(uuid),public.finova_job_catalog(),public.finova_job_period(text,timestamptz),public.finova_claim_job(uuid,text),public.finova_finish_job(uuid,uuid,text,text,text),public.read_my_finova_scheduled_jobs(),public.set_my_finova_job_enabled(text,boolean,text),public.claim_my_finova_job(text),public.finish_my_finova_job(uuid,text,text,text),public.claim_service_finova_job(uuid,text),public.finish_service_finova_job(uuid,uuid,text,text,text),public.finova_service_job_still_enabled(uuid,uuid,text) from public,anon,authenticated,service_role;
grant execute on function public.read_my_finova_scheduled_jobs(),public.set_my_finova_job_enabled(text,boolean,text),public.claim_my_finova_job(text),public.finish_my_finova_job(uuid,text,text,text) to authenticated;
grant execute on function public.claim_service_finova_job(uuid,text),public.finish_service_finova_job(uuid,uuid,text,text,text),public.finova_service_job_still_enabled(uuid,uuid,text) to service_role;


-- 008 finova_source_threshold_alerts
-- Isolated candidate: owner-only, in-app source threshold crossings. No financial
-- mutation, external notification, user budget/goal edit, or scheduler activation.
create table public.finova_threshold_preferences(user_id uuid not null references auth.users(id),domain text not null check(domain in('budget','goal','obligation')),enabled boolean not null default false,version bigint not null default 1,primary key(user_id,domain));
create table public.finova_threshold_status(user_id uuid not null references auth.users(id),domain text not null check(domain in('budget','goal','obligation')),version bigint not null,checked_at timestamptz not null,status text not null,reason text not null,primary key(user_id,domain));
create table public.finova_threshold_state(user_id uuid not null references auth.users(id),domain text not null,version bigint not null,scope_key text not null,band int not null,valid boolean not null,last_event uuid,seen_at timestamptz not null,primary key(user_id,domain,version,scope_key));
create table public.finova_threshold_events(id uuid primary key default gen_random_uuid(),user_id uuid not null references auth.users(id),domain text not null,version bigint not null,scope_key text not null,band int not null,source_asof date not null,evidence jsonb not null,created_at timestamptz not null default clock_timestamp());
create table public.finova_threshold_ack(user_id uuid not null references auth.users(id),event_id uuid not null references public.finova_threshold_events(id),acked_at timestamptz not null default clock_timestamp(),primary key(user_id,event_id));
do $$declare t text;begin foreach t in array array['finova_threshold_preferences','finova_threshold_status','finova_threshold_state','finova_threshold_events','finova_threshold_ack'] loop execute format('alter table public.%I enable row level security',t);execute format('revoke all on public.%I from public,anon,authenticated,service_role',t);end loop;end$$;
create function public.finova_threshold_immutable() returns trigger language plpgsql set search_path='' as $$begin raise exception 'Threshold alert evidence is immutable';end$$;
create trigger immutable_threshold_event before update or delete on public.finova_threshold_events for each row execute function public.finova_threshold_immutable();
create trigger immutable_threshold_ack before update or delete on public.finova_threshold_ack for each row execute function public.finova_threshold_immutable();
create function public.finova_threshold_owner() returns uuid language plpgsql stable security definer set search_path='' as $$declare u uuid:=auth.uid();begin if not public.finova_job_owner(u) then raise exception 'Owner-only threshold alerts';end if;return u;end$$;
create function public.finova_threshold_amount(s text) returns numeric language plpgsql immutable set search_path='' as $$begin if coalesce(s,'')!~'^-?[0-9]{1,24}([.]\d{1,12})?$' then return null;end if;return s::numeric;end$$;
create function public.finova_threshold_date(s text) returns date language plpgsql immutable set search_path='' as $$begin if coalesce(s,'')!~'^\d{4}-\d{2}-\d{2}$' then return null;end if;return s::date;exception when others then return null;end$$;
create function public.finova_threshold_month_start(d date,n int) returns date language sql immutable set search_path='' as $$select date_trunc('month',d)::date+(least(n,extract(day from (date_trunc('month',d)+interval '1 month -1 day'))::int)-1)$$;
create function public.finova_threshold_domain_result(st text,why text,c jsonb default '[]') returns jsonb language sql immutable set search_path='' as $$select jsonb_build_object('status',st,'reason',why,'candidates',c)$$;
-- Requires all personal spending accounts to have current complete same-currency
-- bank/card native source coverage. No inference from source-only or historical
-- cash balances, no projected wealth, no FX estimate, no silent shared scope.
create function public.finova_threshold_budget_window(u uuid,lo date,hi date,banks jsonb,cards jsonb) returns jsonb language plpgsql stable security definer set search_path='' as $$declare a record;m jsonb;ids uuid[]:='{}';t record;category text;cat text;s numeric;x jsonb;split jsonb;sumlines numeric;amount numeric;spent jsonb:='{}';raw jsonb;begin
 if jsonb_typeof(banks) is distinct from 'array' or jsonb_typeof(cards) is distinct from 'array' or lo>hi then return public.finova_threshold_domain_result('held','source_coverage');end if;
 if exists(select 1 from public.budget_shares x where x.owner_user_id=u) then return public.finova_threshold_domain_result('held','shared_budget_scope_unverified');end if;
 for a in select id,type,currency from public.accounts where user_id=u and lower(trim(coalesce(owner,''))) in('','null','undefined') and type in('Checking','Savings','Credit') loop
  if a.currency is distinct from 'SAR' then return public.finova_threshold_domain_result('held','native_currency_unverified');end if;
  select value into m from jsonb_array_elements(case when a.type='Credit' then cards else banks end) where value->>'account_id'=a.id::text;
  if not found or (m->>'status') is distinct from (case when a.type='Credit' then 'complete_source_card_economic_ledger' else 'complete_source_account_economic_ledger' end) or public.finova_threshold_date(m->>'issuer_start') is null or public.finova_threshold_date(m->>'issuer_start')>lo or public.finova_threshold_date(m->>'owner_cutoff') is null or public.finova_threshold_date(m->>'owner_cutoff')<>hi or (a.type='Credit' and (m->'budget_classification_complete') is distinct from 'true'::jsonb) or (a.type<>'Credit' and (m->'classification_open')='true'::jsonb) then return public.finova_threshold_domain_result('held','source_coverage_or_classification');end if;
  ids:=array_append(ids,a.id);
 end loop;if cardinality(ids)=0 then return public.finova_threshold_domain_result('held','no_verified_spending_accounts');end if;
 -- Explicitly held plan allocations are not folded into gross spend; exact
 -- BNPL due alerts have a separate verified schedule and no double posting.
 if exists(select 1 from public.installment_plans p where p.user_id=u and p.status::text='ACTIVE') then return public.finova_threshold_domain_result('held','installment_budget_allocation_unverified');end if;
 if exists(select 1 from public.transactions tx0 left join public.accounts ac on ac.id=tx0."accountId" and ac.user_id=u where tx0.user_id=u and tx0.status='Approved' and tx0.date between lo and hi and lower(tx0.type)='expense' and (ac.id is null or (lower(trim(coalesce(ac.owner,''))) in('','null','undefined') and not(ac.id=any(ids)))) and lower(trim(coalesce(tx0.category,''))) not in('transfer','transfers','reconciliation adjustment','opening balance','archived own-account transfer','third-party outlay','third-party reimbursement','rewards statement credit','rewards cash deposit')) then return public.finova_threshold_domain_result('held','uncovered_expense_account');end if;
 for t in select q.* from public.transactions q where q.user_id=u and q."accountId"=any(ids) and q.status='Approved' and q.date between lo and hi loop
  category:=lower(trim(coalesce(t.category,'')));raw:=to_jsonb(t);
  if category='source movement (classification held)' or category='reimbursement (original bill unmatched)' or (category~'refund|reimbursement' and category<>'third-party reimbursement') then return public.finova_threshold_domain_result('held','source_purpose_or_refund_unverified');end if;
  if category in('transfer','transfers','reconciliation adjustment','opening balance','archived own-account transfer','third-party outlay','third-party reimbursement','rewards statement credit','rewards cash deposit') or lower(t.type)='debt_payment' then continue;end if;
  if lower(t.type)='income' then if nullif(trim(coalesce(raw->>'budget_category',raw->>'budgetCategory','')),'') is not null then return public.finova_threshold_domain_result('held','income_budget_credit_unverified');end if;continue;end if;
  if lower(t.type)<>'expense' or t.amount>=0 or t.amount::text!~'^-?[0-9]{1,24}([.]\d{1,12})?$' or trunc(t.amount*100)<>t.amount*100 or coalesce(raw->>'currency','SAR')<>'SAR' then return public.finova_threshold_domain_result('held','native_amount_unverified');end if;
  if nullif(trim(raw->>'budget_category'),'') is not null and nullif(trim(raw->>'budgetCategory'),'') is not null and lower(trim(raw->>'budget_category'))<>lower(trim(raw->>'budgetCategory')) then return public.finova_threshold_domain_result('held','budget_category_conflict');end if;
  if position('__FINOVA_SPLITS__' in coalesce(t.note,''))>0 then
   begin split:=trim(split_part(t.note,'__FINOVA_SPLITS__',2))::jsonb->'lines';exception when others then return public.finova_threshold_domain_result('held','invalid_split');end;
   if jsonb_typeof(split) is distinct from 'array' or jsonb_array_length(split)=0 or length(t.note)-length(replace(t.note,'__FINOVA_SPLITS__',''))<>length('__FINOVA_SPLITS__') then return public.finova_threshold_domain_result('held','invalid_split');end if;sumlines:=0;
   for x in select value from jsonb_array_elements(split) loop cat:=lower(trim(coalesce(x->>'category','')));amount:=public.finova_threshold_amount(x->>'amount');if cat='' or amount is null or amount<0 or trunc(amount*100)<>amount*100 or coalesce(x->>'currency','SAR')<>'SAR' then return public.finova_threshold_domain_result('held','invalid_split');end if;sumlines:=sumlines+amount;spent:=spent||jsonb_build_object(cat,(coalesce((spent->>cat)::numeric,0)+amount*100)::text);end loop;if sumlines<>-t.amount then return public.finova_threshold_domain_result('held','unallocated_split');end if;
  else cat:=lower(trim(coalesce(nullif(trim(raw->>'budget_category'),''),nullif(trim(raw->>'budgetCategory'),''),nullif(category,''),'')));if cat='' then return public.finova_threshold_domain_result('held','unclassified_spend');end if;spent:=spent||jsonb_build_object(cat,(coalesce((spent->>cat)::numeric,0)-t.amount*100)::text);end if;
 end loop;return jsonb_build_object('status','verified','reason','native_sar_gross_approved_source','spend_minor',spent);end$$;
create function public.finova_threshold_budget_candidates(u uuid,d date) returns jsonb language plpgsql stable security definer set search_path='' as $$declare cfg jsonb;n numeric;th numeric;mo date;yr date;b jsonb;cat text;per text;v numeric;s numeric;band int;lo date;bk jsonb;cards jsonb;mw jsonb;yw jsonb;outv jsonb:='[]';hold_reason text:=null;key_ text;begin
 select to_jsonb(x) into cfg from public.settings x where x.user_id=u;if not found then return public.finova_threshold_domain_result('held','budget_preferences_missing');end if;n:=public.finova_threshold_amount(coalesce(cfg->>'month_start_day',cfg->>'monthStartDay'));th:=public.finova_threshold_amount(coalesce(cfg->>'budget_threshold',cfg->>'budgetThreshold'));if n is null or n<1 or n>31 or n<>trunc(n) or th is null or th<0 or th>100 then return public.finova_threshold_domain_result('held','budget_preferences_invalid');end if;
 mo:=public.finova_threshold_month_start(d,n::int);if d<mo then mo:=public.finova_threshold_month_start((date_trunc('month',d)-interval '1 month')::date,n::int);end if;yr:=public.finova_threshold_month_start(make_date(extract(year from mo)::int,1,1),n::int);
 begin bk:=public.read_my_complete_bank_economic_reconciliations();cards:=public.read_my_recovered_card_issuer_ledgers();exception when others then return public.finova_threshold_domain_result('held','source_read_unavailable');end;
 mw:=public.finova_threshold_budget_window(u,mo,d,bk,cards);yw:=case when yr=mo then mw else public.finova_threshold_budget_window(u,yr,d,bk,cards) end;
 for b in select to_jsonb(x) from public.budgets x where x.user_id=u and x.year=extract(year from mo)::int and (lower(coalesce(to_jsonb(x)->>'period','monthly'))='yearly' or x.month=extract(month from mo)::int) loop
  cat:=lower(trim(coalesce(b->>'category','')));per:=lower(coalesce(b->>'period','monthly'));v:=public.finova_threshold_amount(b->>'limit');if cat='' or v is null or v<=0 or trunc(v*100)<>v*100 or per not in('monthly','yearly') then hold_reason:='budget_period_or_limit_unverified';continue;end if;
  if (select count(*) from public.budgets x where x.user_id=u and x.year=extract(year from mo)::int and lower(trim(x.category))=cat and lower(coalesce(to_jsonb(x)->>'period','monthly'))=per and (per='yearly' or x.month=extract(month from mo)::int))<>1 then hold_reason:='duplicate_budget_scope';continue;end if;
  if per='yearly' then lo:=yr;if yw->>'status'<>'verified' then hold_reason:=yw->>'reason';continue;end if;s:=coalesce((yw->'spend_minor'->>cat)::numeric,0);else lo:=mo;if mw->>'status'<>'verified' then hold_reason:=mw->>'reason';continue;end if;s:=coalesce((mw->'spend_minor'->>cat)::numeric,0);end if;
  band:=case when s>=v*100 then 2 when th>0 and s*100>=v*100*th then 1 else 0 end;key_:='budget:'||(b->>'id')||':'||lo::text||':'||trim_scale(v)::text||':'||trim_scale(th)::text;outv:=outv||jsonb_build_array(jsonb_build_object('scope',key_,'band',band,'kind','budget_gross','label',b->>'category','period',per,'period_start',lo,'spent_minor',trim_scale(s)::text,'limit_minor',trim_scale(v*100)::text,'threshold_pct',trim_scale(th)::text,'currency','SAR','source','native_sar_gross_approved_source','source_asof',d));
 end loop;return public.finova_threshold_domain_result(case when hold_reason is not null and jsonb_array_length(outv)=0 then 'held' when hold_reason is not null then 'partial' else 'verified' end,coalesce(hold_reason,'exact_explicit_monthly_and_annual_limits'),outv);end$$;
create function public.finova_threshold_goal_candidates(u uuid,d date) returns jsonb language plpgsql stable security definer set search_path='' as $$declare g jsonb;target numeric;cur numeric;due date;days int;band int;outv jsonb:='[]';held boolean:=false;begin
 for g in select to_jsonb(x) from public.goals x where x.user_id=u loop target:=public.finova_threshold_amount(coalesce(g->>'target_amount',g->>'targetAmount'));cur:=public.finova_threshold_amount(coalesce(g->>'current_amount',g->>'currentAmount'));due:=public.finova_threshold_date(g->>'deadline');if target is null or target<=0 or cur is null or cur<0 or due is null or trunc(target*100)<>target*100 or trunc(cur*100)<>cur*100 then held:=true;continue;end if;
 band:=case when cur>=target then 2 when cur*100>=target*90 then 1 else 0 end;outv:=outv||jsonb_build_array(jsonb_build_object('scope','goal-progress:'||(g->>'id')||':'||trim_scale(target)::text,'band',band,'kind','goal_progress','label',g->>'name','current_minor',trim_scale(cur*100)::text,'target_minor',trim_scale(target*100)::text,'currency','SAR','source','owner_recorded_goal_plan_not_verified_cash','source_asof',d));
 days:=due-d;band:=case when cur>=target then 0 when days<0 then 3 when days<=7 then 2 when days<=30 then 1 else 0 end;outv:=outv||jsonb_build_array(jsonb_build_object('scope','goal-deadline:'||(g->>'id')||':'||due::text||':'||trim_scale(target)::text,'band',band,'kind','goal_deadline','label',g->>'name','due',due,'days',days,'source','owner_recorded_goal_plan_not_verified_cash','source_asof',d));
 end loop;return public.finova_threshold_domain_result(case when held and jsonb_array_length(outv)=0 then 'held' when held then 'partial' else 'verified' end,case when held then 'goal_record_incomplete' else 'owner_recorded_plan_not_verified_cash' end,outv);end$$;
create function public.finova_threshold_obligation_candidates(u uuid,d date) returns jsonb language plpgsql stable security definer set search_path='' as $$declare p jsonb;x jsonb;plans jsonb;due date;v numeric;days int;band int;outv jsonb:='[]';held boolean:=false;begin
 begin plans:=public.read_my_bnpl_lifecycle();exception when others then return public.finova_threshold_domain_result('held','verified_obligation_source_unavailable');end;if jsonb_typeof(plans) is distinct from 'array' then return public.finova_threshold_domain_result('held','verified_obligation_source_unavailable');end if;
 if exists(select 1 from public.installment_plans x where x.user_id=u and x.status::text='ACTIVE' and not exists(select 1 from jsonb_array_elements(plans) a where a->>'plan_id'=x.id::text and a->>'status'='verified_lifecycle')) then held:=true;end if;
 for p in select value from jsonb_array_elements(plans) loop if p->>'status' is distinct from 'verified_lifecycle' or coalesce(p->>'currency','') not in('SAR','USD') or p->'bank_expense_reposted' is distinct from 'false'::jsonb or jsonb_typeof(p->'schedule') is distinct from 'array' then held:=true;continue;end if;
 for x in select value from jsonb_array_elements(p->'schedule') loop due:=public.finova_threshold_date(x->>'due');v:=public.finova_threshold_amount(x->>'remaining_minor');if due is null or v is null or v<0 or v<>trunc(v) or coalesce(x->>'id','')='' or (v>0 and x->>'status'<>'SCHEDULED') then held:=true;continue;end if;days:=due-d;band:=case when v=0 then 0 when days<0 then 3 when days=0 then 2 when days<=7 then 1 else 0 end;outv:=outv||jsonb_build_array(jsonb_build_object('scope','obligation:'||(p->>'plan_id')||':'||(x->>'id')||':'||due::text,'band',band,'kind','obligation_due','label',coalesce(p->>'provider','Installment')||' · '||coalesce(p->>'description','Plan'),'due',due,'days',days,'remaining_minor',trim_scale(v)::text,'currency',p->>'currency','source','verified_recorded_bnpl_lifecycle','source_asof',d));end loop;end loop;return public.finova_threshold_domain_result(case when held and jsonb_array_length(outv)=0 then 'held' when held then 'partial' else 'verified' end,case when held then 'unverified_or_stale_obligation_scope' else 'verified_recorded_schedule_not_provider_live_payment' end,outv);end$$;
-- First observation/re-enable or recovery after any source gap establishes a
-- silent baseline. Only a later verified upward band creates a fresh event.
create function public.finova_threshold_evaluate(u uuid,dom text,v bigint,result jsonb) returns void language plpgsql security definer set search_path='' as $$declare c jsonb;s public.finova_threshold_state%rowtype;e uuid;k text;band int;seen text[]:='{}';begin
 insert into public.finova_threshold_status values(u,dom,v,clock_timestamp(),result->>'status',result->>'reason') on conflict(user_id,domain) do update set version=excluded.version,checked_at=excluded.checked_at,status=excluded.status,reason=excluded.reason;
 for c in select value from jsonb_array_elements(result->'candidates') loop k:=c->>'scope';band:=(c->>'band')::int;if k is null or band not between 0 and 3 or k=any(seen) then raise exception 'Invalid exact threshold state';end if;seen:=array_append(seen,k);
 select * into s from public.finova_threshold_state x where x.user_id=u and x.domain=dom and x.version=v and x.scope_key=k for update;e:=null;
 if found and s.valid then if band>s.band then insert into public.finova_threshold_events(user_id,domain,version,scope_key,band,source_asof,evidence) values(u,dom,v,k,band,(c->>'source_asof')::date,c) returning id into e;elsif band=s.band then e:=s.last_event;end if;end if;
 insert into public.finova_threshold_state values(u,dom,v,k,band,true,e,clock_timestamp()) on conflict(user_id,domain,version,scope_key) do update set band=excluded.band,valid=true,last_event=excluded.last_event,seen_at=excluded.seen_at;
 end loop;update public.finova_threshold_state x set valid=false,last_event=null where x.user_id=u and x.domain=dom and x.version=v and not(x.scope_key=any(seen));end$$;
create function public.read_my_finova_threshold_alerts() returns jsonb language plpgsql stable security definer set search_path='' as $$declare u uuid:=public.finova_threshold_owner();prefs jsonb;events jsonb;begin
 select jsonb_agg(jsonb_build_object('domain',d,'enabled',coalesce(p.enabled,false),'version',coalesce(p.version,0)::text,'status',case when not coalesce(p.enabled,false) then 'paused' when s.version is distinct from p.version then 'baseline_pending' else s.status end,'reason',case when not coalesce(p.enabled,false) then 'owner_paused' when s.version is distinct from p.version then 'baseline_pending' else s.reason end,'checked_at',s.checked_at) order by d) into prefs from (values('budget'),('goal'),('obligation')) z(d) left join public.finova_threshold_preferences p on p.user_id=u and p.domain=d left join public.finova_threshold_status s on s.user_id=u and s.domain=d;
 select coalesce(jsonb_agg(jsonb_build_object('id','source-threshold:'||e.id::text,'domain',e.domain,'band',e.band,'date',e.created_at,'evidence',e.evidence,'acknowledged',exists(select 1 from public.finova_threshold_ack a where a.user_id=u and a.event_id=e.id),'financial_posting',false,'external_delivery',false) order by e.created_at desc),'[]') into events from public.finova_threshold_events e join public.finova_threshold_preferences p on p.user_id=u and p.domain=e.domain and p.enabled and p.version=e.version join public.finova_threshold_state s on s.user_id=u and s.domain=e.domain and s.version=e.version and s.scope_key=e.scope_key and s.valid and s.last_event=e.id where e.user_id=u;
 return jsonb_build_object('preferences',prefs,'alerts',events);end$$;
create function public.set_my_finova_threshold_enabled(p_domain text,p_enabled boolean,p_version text) returns jsonb language plpgsql security definer set search_path='' as $$declare u uuid:=public.finova_threshold_owner();v bigint;begin if p_domain not in('budget','goal','obligation') or p_enabled is null or coalesce(p_version,'')!~'^(0|[1-9][0-9]{0,17})$' then raise exception 'Exact threshold preference version required';end if;perform pg_advisory_xact_lock(hashtextextended('finova:threshold:'||u::text,0));select x.version into v from public.finova_threshold_preferences x where x.user_id=u and x.domain=p_domain;if coalesce(v,0)<>p_version::bigint then raise exception 'Threshold setting changed; refresh';end if;insert into public.finova_threshold_preferences(user_id,domain,enabled) values(u,p_domain,p_enabled) on conflict(user_id,domain) do update set enabled=excluded.enabled,version=finova_threshold_preferences.version+1;return public.read_my_finova_threshold_alerts();end$$;
create function public.refresh_my_finova_threshold_alerts() returns jsonb language plpgsql security definer set search_path='' as $$declare u uuid:=public.finova_threshold_owner();d date:=(clock_timestamp() at time zone 'Asia/Riyadh')::date;p record;r jsonb;begin perform pg_advisory_xact_lock(hashtextextended('finova:threshold:'||u::text,0));for p in select * from public.finova_threshold_preferences x where x.user_id=u and x.enabled order by domain loop begin r:=case p.domain when 'budget' then public.finova_threshold_budget_candidates(u,d) when 'goal' then public.finova_threshold_goal_candidates(u,d) else public.finova_threshold_obligation_candidates(u,d) end;exception when others then r:=public.finova_threshold_domain_result('held','source_read_failed');end;perform public.finova_threshold_evaluate(u,p.domain,p.version,r);end loop;return public.read_my_finova_threshold_alerts();end$$;
create function public.ack_my_finova_threshold_alerts(p_ids text[]) returns int language plpgsql security definer set search_path='' as $$declare u uuid:=public.finova_threshold_owner();s text;n int:=0;v uuid;begin if p_ids is null or cardinality(p_ids)>100 then raise exception 'Exact alert ID array required';end if;foreach s in array p_ids loop if s!~'^source-threshold:[0-9a-f-]{36}$' then continue;end if;begin v:=split_part(s,':',2)::uuid;exception when others then continue;end;if exists(select 1 from public.finova_threshold_events e where e.user_id=u and e.id=v) then insert into public.finova_threshold_ack(user_id,event_id) values(u,v) on conflict do nothing;if found then n:=n+1;end if;end if;end loop;return n;end$$;
revoke all on function public.finova_threshold_immutable(),public.finova_threshold_owner(),public.finova_threshold_amount(text),public.finova_threshold_date(text),public.finova_threshold_month_start(date,int),public.finova_threshold_domain_result(text,text,jsonb),public.finova_threshold_budget_window(uuid,date,date,jsonb,jsonb),public.finova_threshold_budget_candidates(uuid,date),public.finova_threshold_goal_candidates(uuid,date),public.finova_threshold_obligation_candidates(uuid,date),public.finova_threshold_evaluate(uuid,text,bigint,jsonb),public.read_my_finova_threshold_alerts(),public.set_my_finova_threshold_enabled(text,boolean,text),public.refresh_my_finova_threshold_alerts(),public.ack_my_finova_threshold_alerts(text[]) from public,anon,authenticated,service_role;
grant execute on function public.read_my_finova_threshold_alerts(),public.set_my_finova_threshold_enabled(text,boolean,text),public.refresh_my_finova_threshold_alerts(),public.ack_my_finova_threshold_alerts(text[]) to authenticated;


-- 009 recovered_recurring_bill_observations
-- TEST ONLY: monthly bill expectations and confirmed source receipts are independent
-- of the financial ledger. No bill procedure inserts or updates cash, expense or automation.
create table public.recovered_recurring_bill_rules(id uuid primary key,user_id uuid not null references auth.users(id),created_at timestamptz not null default now(),unique(id,user_id));
create table public.recovered_recurring_bill_versions(id uuid primary key,bill_id uuid not null,user_id uuid not null,revision integer not null check(revision>0),effective_month date not null check(extract(day from effective_month)=1),merchant text not null check(length(trim(merchant)) between 1 and 140),currency text not null check(currency~'^[A-Z]{3}$'),expected_minor bigint check(expected_minor>0),amount_kind text not null check(amount_kind in('nominal','variable')),due_day int check(due_day between 1 and 31),state text not null check(state in('active','paused','cancelled')),source_note text not null check(length(trim(source_note)) between 1 and 300),created_at timestamptz not null default now(),foreign key(bill_id,user_id) references public.recovered_recurring_bill_rules(id,user_id),unique(bill_id,revision),check((amount_kind='variable' and expected_minor is null) or (amount_kind='nominal' and expected_minor is not null)));
create table public.recovered_recurring_bill_receipts(id uuid primary key,bill_id uuid not null,user_id uuid not null,version_id uuid not null references public.recovered_recurring_bill_versions(id),bill_month date not null check(extract(day from bill_month)=1),transaction_id uuid not null unique,source_sha text not null check(source_sha~'^[0-9a-f]{64}$'),source_occurrence int not null check(source_occurrence>0),source_reference text not null check(length(trim(source_reference)) between 1 and 200),actual_minor bigint not null check(actual_minor>0),posted_date date not null,settled boolean not null,posted_book jsonb not null,request jsonb not null,created_at timestamptz not null default now(),foreign key(bill_id,user_id) references public.recovered_recurring_bill_rules(id,user_id),unique(user_id,source_sha,source_occurrence));
do $$declare t text;begin foreach t in array array['recovered_recurring_bill_rules','recovered_recurring_bill_versions','recovered_recurring_bill_receipts'] loop execute format('alter table public.%I enable row level security',t);execute format('revoke all on public.%I from public,anon,authenticated,service_role',t);execute format('create trigger immutable_bill_evidence before update or delete on public.%I for each row execute function public.deny_exact_execution_evidence_mutation()',t);end loop;end$$;
create function public.recurring_bill_owner() returns uuid language plpgsql stable security definer set search_path='' as $$declare u uuid:=auth.uid();begin if u is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') then raise exception 'Owner admin required';end if;return u;end$$;
revoke all on function public.recurring_bill_owner() from public,anon,authenticated,service_role;
create function public.save_recurring_bill_version(p_id uuid,p_bill uuid,p_revision int,p_req jsonb) returns uuid language plpgsql security definer set search_path='' as $$
declare u uuid:=public.recurring_bill_owner();v public.recovered_recurring_bill_versions%rowtype;prior public.recovered_recurring_bill_versions%rowtype;m date;day_ int;minor bigint;name_ text:=trim(p_req->>'merchant');cur text:=p_req->>'currency';kind text:=p_req->>'amount_kind';state_ text:=p_req->>'state';note_ text:=trim(p_req->>'source_note');
begin
 if p_id is null or p_bill is null or p_revision is null or p_revision<0 or coalesce(p_req->>'confirmed','')<>'true' or coalesce(p_req->>'month','')!~'^\d{4}-(0[1-9]|1[0-2])$' or coalesce(length(name_),0) not between 1 and 140 or coalesce(cur,'')!~'^[A-Z]{3}$' or coalesce(kind,'') not in('nominal','variable') or coalesce(state_,'') not in('active','paused','cancelled') or coalesce(length(note_),0) not between 1 and 300 then raise exception 'Exact owner-confirmed schedule required';end if;
 m:=(p_req->>'month'||'-01')::date;
 if kind='nominal' then if coalesce(p_req->>'expected_minor','')!~'^[1-9][0-9]{0,11}$' then raise exception 'Exact nominal minor units required';end if;minor:=(p_req->>'expected_minor')::bigint;elsif p_req->>'expected_minor' is not null then raise exception 'Variable bill has no assumed amount';end if;
 if p_req->>'due_day' is not null then if (p_req->>'due_day')!~'^([1-9]|[12][0-9]|3[01])$' then raise exception 'Confirmed day of month or unknown required';end if;day_:=(p_req->>'due_day')::int;end if;
 perform pg_advisory_xact_lock(hashtextextended(u::text||lower(name_)||cur,2));perform pg_advisory_xact_lock(hashtextextended(p_bill::text,0));
 select * into prior from public.recovered_recurring_bill_versions where id=p_id;
 if found then if prior.user_id=u and prior.bill_id=p_bill and prior.revision=p_revision+1 and prior.effective_month=m and prior.merchant=name_ and prior.currency=cur and prior.expected_minor is not distinct from minor and prior.amount_kind=kind and prior.due_day is not distinct from day_ and prior.state=state_ and prior.source_note=note_ then return p_bill;end if;raise exception 'Schedule request identity already used';end if;
 select * into v from public.recovered_recurring_bill_versions where bill_id=p_bill and user_id=u order by revision desc limit 1;
 if not found then
  if p_revision<>0 or state_<>'active' or exists(select 1 from public.recovered_recurring_bill_rules where id=p_bill) or exists(select 1 from public.recovered_recurring_bill_versions x where x.user_id=u and lower(x.merchant)=lower(name_) and x.currency=cur) then raise exception 'Owned new active schedule required';end if;
  insert into public.recovered_recurring_bill_rules(id,user_id) values(p_bill,u);
 else
  if v.revision<>p_revision or m<v.effective_month or v.currency<>cur or lower(v.merchant)<>lower(name_) or v.state='cancelled' then raise exception 'Schedule version changed, cancelled, or identity differs';end if;
  if exists(select 1 from public.recovered_recurring_bill_receipts where bill_id=p_bill and bill_month>=m) then raise exception 'Paid or partially paid months cannot be rewritten; choose a later effective month';end if;
 end if;
 insert into public.recovered_recurring_bill_versions values(p_id,p_bill,u,p_revision+1,m,name_,cur,minor,kind,day_,state_,note_,now());return p_bill;
end$$;
revoke all on function public.save_recurring_bill_version(uuid,uuid,int,jsonb) from public,anon,authenticated,service_role;grant execute on function public.save_recurring_bill_version(uuid,uuid,int,jsonb) to authenticated;
create function public.link_recurring_bill_receipt(p_id uuid,p_bill uuid,p_month date,p_req jsonb) returns uuid language plpgsql security definer set search_path='' as $$
declare u uuid:=public.recurring_bill_owner();v public.recovered_recurring_bill_versions%rowtype;old public.recovered_recurring_bill_receipts%rowtype;t public.transactions%rowtype;tx uuid;minor bigint;d date;sha text:=p_req->>'source_sha';ref text:=trim(p_req->>'source_reference');ord int;settled_ boolean;
begin
 if p_id is null or p_bill is null or p_month is null or extract(day from p_month)<>1 or p_month>date_trunc('month',timezone('Asia/Riyadh',now()))::date or coalesce(p_req->>'confirmed','')<>'true' or coalesce(sha,'')!~'^[0-9a-f]{64}$' or coalesce(length(ref),0) not between 1 and 200 or coalesce(p_req->>'source_occurrence','')!~'^[1-9][0-9]{0,8}$' or coalesce(p_req->>'actual_minor','')!~'^[1-9][0-9]{0,11}$' or coalesce(p_req->>'posted_date','')!~'^\d{4}-\d{2}-\d{2}$' or jsonb_typeof(p_req->'settled') is distinct from 'boolean' then raise exception 'Exact posted receipt, provider evidence and owner confirmation required';end if;
 tx:=(p_req->>'transaction_id')::uuid;minor:=(p_req->>'actual_minor')::bigint;d:=(p_req->>'posted_date')::date;ord:=(p_req->>'source_occurrence')::int;settled_:=(p_req->>'settled')::boolean;
 perform pg_advisory_xact_lock(hashtextextended(p_bill::text,0));perform pg_advisory_xact_lock(hashtextextended(tx::text,1));
 select * into old from public.recovered_recurring_bill_receipts where id=p_id or transaction_id=tx or (user_id=u and source_sha=sha and source_occurrence=ord);
 if found then if old.id=p_id and old.user_id=u and old.bill_id=p_bill and old.bill_month=p_month and old.request=p_req then return p_id;end if;raise exception 'Receipt or existing posting already linked';end if;
 select * into v from public.recovered_recurring_bill_versions where bill_id=p_bill and user_id=u and effective_month<=p_month order by effective_month desc,revision desc limit 1;
 if not found or v.state<>'active' or exists(select 1 from public.recovered_recurring_bill_receipts where bill_id=p_bill and bill_month=p_month and settled) then raise exception 'Active owned unpaid bill month required';end if;
 select * into t from public.transactions where id=tx and user_id=u and status='Approved' and type='expense' and amount*100=-minor and date::date=d for share;
 if not found or d>timezone('Asia/Riyadh',now())::date or coalesce(t."transferGroupId",t.transfer_group_id) is not null or t.category in('Transfer','Reconciliation Adjustment','Opening Balance') or t.reconciliation_adjustment_id is not null or not exists(select 1 from public.accounts a where a.id=t."accountId" and a.user_id=u and a.currency=v.currency and a.type in('Checking','Credit','Cash','Savings')) then raise exception 'Exact owned approved expense posting required';end if;
 if to_regclass('public.bnpl_lifecycle_events') is not null and exists(select 1 from public.bnpl_lifecycle_events where financial_transaction_id=tx) then raise exception 'Posting already used for installment lifecycle';end if;
 if to_regclass('public.third_party_reimbursement_claims') is not null and exists(select 1 from public.third_party_reimbursement_claims where transaction_id=tx and reversed_at is null) then raise exception 'Posting already used for third party reimbursement';end if;
 insert into public.recovered_recurring_bill_receipts values(p_id,p_bill,u,v.id,p_month,tx,sha,ord,ref,minor,d,settled_,to_jsonb(t),p_req,now());return p_id;
end$$;
revoke all on function public.link_recurring_bill_receipt(uuid,uuid,date,jsonb) from public,anon,authenticated,service_role;grant execute on function public.link_recurring_bill_receipt(uuid,uuid,date,jsonb) to authenticated;
create function public.read_my_recurring_bill_month(p_month date) returns jsonb language plpgsql stable security definer set search_path='' as $$
declare u uuid:=public.recurring_bill_owner();v record;out_ jsonb:='[]';due date;paid bigint;stale boolean;settled_ boolean;rc jsonb;last_ bigint;status_ text;today date:=timezone('Asia/Riyadh',now())::date;
begin
 if p_month is null or extract(day from p_month)<>1 then raise exception 'Month start required';end if;
 for v in select distinct on (s.bill_id) s.*, (select max(k.revision) from public.recovered_recurring_bill_versions k where k.bill_id=s.bill_id) latest_revision from public.recovered_recurring_bill_versions s where s.user_id=u and s.effective_month<=p_month order by s.bill_id,s.effective_month desc,s.revision desc loop
  due:=case when v.due_day is null then null else p_month+least(v.due_day-1,extract(day from (p_month+interval '1 month -1 day'))::int-1) end;
  select coalesce(sum(r.actual_minor),0)::bigint,coalesce(bool_or(t.id is null or to_jsonb(t) is distinct from r.posted_book),false),coalesce(bool_or(r.settled),false),coalesce(jsonb_agg(jsonb_build_object('transaction_id',r.transaction_id,'actual_minor',r.actual_minor::text,'posted_date',r.posted_date,'reference',r.source_reference,'settled',r.settled) order by r.created_at),'[]') into paid,stale,settled_,rc from public.recovered_recurring_bill_receipts r left join public.transactions t on t.id=r.transaction_id and t.user_id=u where r.bill_id=v.bill_id and r.bill_month=p_month;
  select case when count(*)=count(t.id) then sum(r.actual_minor)::bigint else null end into last_ from public.recovered_recurring_bill_receipts r left join public.transactions t on t.id=r.transaction_id and t.user_id=u and to_jsonb(t)=r.posted_book where r.bill_id=v.bill_id and r.bill_month=(select max(x.bill_month) from public.recovered_recurring_bill_receipts x where x.bill_id=v.bill_id and x.bill_month<p_month and x.settled);
  status_:=case when stale then 'review_required' when settled_ then 'paid' when paid>0 then 'partial' when v.state<>'active' then v.state when due is null then 'due_date_unconfirmed' when due<today then 'overdue' when due=today then 'due' else 'expected' end;
  out_:=out_||jsonb_build_array(jsonb_build_object('bill_id',v.bill_id,'revision',v.latest_revision,'effective_month',v.effective_month,'merchant',v.merchant,'currency',v.currency,'amount_kind',v.amount_kind,'expected_minor',v.expected_minor::text,'due_day',v.due_day,'due_date',due,'state',v.state,'source_note',v.source_note,'status',status_,'paid_minor',case when stale then null else paid::text end,'last_paid_minor',last_::text,'receipts',rc,'financial_posting',false));
 end loop;return out_;
end$$;
revoke all on function public.read_my_recurring_bill_month(date) from public,anon,authenticated,service_role;grant execute on function public.read_my_recurring_bill_month(date) to authenticated;
-- Legacy recurrence expense templates are planning only, never synthetic posted spend.
create function public.guard_unverified_recurring_expense_post() returns trigger language plpgsql security definer set search_path='' as $$declare rid uuid:=coalesce(new."recurringId",new.recurring_id);begin if rid is not null and new.type='expense' and exists(select 1 from public.recurring_transactions r where r.id=rid and r.user_id=new.user_id and r.type='expense' and lower(trim(r.category))<>'transfer') then raise exception 'Recurring expense is expected only; record an actual posting once and link the bill receipt';end if;return new;end$$;
revoke all on function public.guard_unverified_recurring_expense_post() from public,anon,authenticated,service_role;
create trigger guard_unverified_recurring_expense_post before insert on public.transactions for each row execute function public.guard_unverified_recurring_expense_post();
create function public.guard_recurring_bill_other_claim() returns trigger language plpgsql security definer set search_path='' as $$declare j jsonb:=to_jsonb(new);tx uuid:=coalesce((j->>'transaction_id')::uuid,(j->>'financial_transaction_id')::uuid);begin if tx is not null and exists(select 1 from public.recovered_recurring_bill_receipts where transaction_id=tx) then raise exception 'Existing bill receipt is already evidence-linked';end if;return new;end$$;
revoke all on function public.guard_recurring_bill_other_claim() from public,anon,authenticated,service_role;
do $$begin if to_regclass('public.bnpl_lifecycle_events') is not null then create trigger guard_recurring_bill_duplicate before insert on public.bnpl_lifecycle_events for each row execute function public.guard_recurring_bill_other_claim();end if; if to_regclass('public.third_party_reimbursement_claims') is not null then create trigger guard_recurring_bill_duplicate before insert on public.third_party_reimbursement_claims for each row execute function public.guard_recurring_bill_other_claim();end if;end$$;


-- 010 finova_budget_reallocation
-- TEST ONLY. Confirmed reallocation of existing discretionary monthly limits.
-- No bank, expense/category, savings/goal, future budget, or other user's change.
create table public.finova_budget_reallocation_audit(id uuid primary key,user_id uuid not null references auth.users(id),digest text not null,from_id uuid not null,to_id uuid not null,amount_minor bigint not null check(amount_minor>0),review jsonb not null,after_rows jsonb not null,created_at timestamptz not null default now());
alter table public.finova_budget_reallocation_audit enable row level security;
revoke all on public.finova_budget_reallocation_audit from public,anon,authenticated,service_role;
create function public.finova_budget_reallocation_immutable() returns trigger language plpgsql set search_path='' as $$begin raise exception 'Budget reallocation audit is immutable';end$$;
create trigger immutable_reallocation before update or delete on public.finova_budget_reallocation_audit for each row execute function public.finova_budget_reallocation_immutable();
create function public.finova_reallocation_protected(b jsonb) returns boolean language sql immutable set search_path='' as $$
 select coalesce(b->>'goal_id',b->>'goalId','')<>'' or coalesce(b->>'destination_account_id',b->>'destinationAccountId','')<>''
 or lower(trim(coalesce(b->>'category',''))) ~ '(saving|savings|house|housing|home|rent|mortgage|emergency|retirement|pension|investment|tuition|education|ادخار|توفير|سكن|بيت|منزل|تقاعد|استثمار|إيجار|تعليم)'
 $$;
create function public.finova_budget_reallocation_scope(u uuid) returns jsonb language plpgsql stable security definer set search_path='' as $$
declare d date:=timezone('Asia/Riyadh',now())::date;cfg jsonb;n int;mo date;yr date;y int;m int;end_month date;bk jsonb;cards jsonb;mw jsonb;yw jsonb;r jsonb;held text;rows_ jsonb:='[]';cat text;cap numeric;annual numeric;mc numeric;yc numeric;donor numeric;target numeric;valid_plan boolean;protected boolean;digest text;commitments boolean:=false;v jsonb;
begin
 if u is distinct from auth.uid() or not public.finova_job_owner(u) then raise exception 'Owner-only budget reallocation';end if;
 select to_jsonb(x) into cfg from public.settings x where x.user_id=u;
 if not found or coalesce(cfg->>'month_start_day','')!~'^(?:[1-9]|[12][0-9]|3[01])$' then return jsonb_build_object('status','held','reason','budget_period_unverified','rows','[]'::jsonb);end if;
 n:=(cfg->>'month_start_day')::int;mo:=public.finova_threshold_month_start(d,n);if d<mo then mo:=public.finova_threshold_month_start((date_trunc('month',d)-interval '1 month')::date,n);end if;
 y:=extract(year from mo)::int;m:=extract(month from mo)::int;yr:=public.finova_threshold_month_start(make_date(y,1,1),n);end_month:=public.finova_threshold_month_start((date_trunc('month',mo)+interval '1 month')::date,n)-1;
 if exists(select 1 from public.budget_shares x where x.owner_user_id=u or x.shared_with_user_id=u) or exists(select 1 from public.budget_shared_transactions x where x.owner_user_id=u or x.contributor_user_id=u) then held:='shared_budget_scope_unverified';
 elsif exists(select 1 from public.accounts a where a.user_id=u and lower(trim(coalesce(a.owner,''))) in('','null','undefined') and a.type='Cash') then held:='cash_source_coverage_unverified';
 elsif exists(select 1 from public.period_locks x where x.user_id=u and x.year_month in(to_char(mo,'YYYY-MM'),to_char(d,'YYYY-MM'),to_char(end_month,'YYYY-MM'))) then held:='period_locked';
 end if;
 if held is null then
  begin bk:=public.read_my_complete_bank_economic_reconciliations();cards:=public.read_my_recovered_card_issuer_ledgers();
   mw:=public.finova_threshold_budget_window(u,mo,d,bk,cards);yw:=case when yr=mo then mw else public.finova_threshold_budget_window(u,yr,d,bk,cards) end;
   if mw->>'status' is distinct from 'verified' or yw->>'status' is distinct from 'verified' then held:=coalesce(case when mw->>'status' is distinct from 'verified' then mw->>'reason' else yw->>'reason' end,'source_coverage_unverified');end if;
  exception when others then held:='source_read_unavailable';end;
 end if;
 -- Every unassigned future recurring obligation is a hold, not spare capacity.
 if held is null then
  begin
   commitments:=exists(select 1 from public.recurring_transactions t where t.user_id=u and t.type='expense') or exists(select 1 from public.subscriptions s where s.user_id=u and lower(coalesce(to_jsonb(s)->>'status','active')) not in('cancelled','canceled','inactive','paused'));
   for v in select value from jsonb_array_elements(public.read_my_recurring_bill_month(date_trunc('month',mo)::date)) union all select value from jsonb_array_elements(public.read_my_recurring_bill_month(date_trunc('month',end_month)::date)) loop
    if v->>'state'='active' and v->>'status' is distinct from 'paid' then commitments:=true;end if;
   end loop;
  exception when others then commitments:=true;end;
 end if;
 for r in select to_jsonb(x) from public.budgets x where x.user_id=u and x.year=y and x.month=m and lower(coalesce(x.period,'monthly'))='monthly' order by lower(trim(x.category)),x.id loop
  cat:=lower(trim(r->>'category'));cap:=public.finova_threshold_amount(r->>'limit')*100;
  select count(*)=12 and count(distinct x.month)=12 and bool_and(x.month between 1 and 12 and lower(coalesce(x.period,'monthly'))='monthly' and x."limit" is not null and x."limit">=0 and x."limit"*100=trunc(x."limit"*100)),coalesce(sum(x."limit"*100),0),coalesce(bool_or(public.finova_reallocation_protected(to_jsonb(x))),false)
  into valid_plan,annual,protected from public.budgets x where x.user_id=u and x.year=y and lower(trim(x.category))=cat;
  valid_plan:=coalesce(valid_plan,false) and cap is not null and cap>=0 and cap=trunc(cap) and cat<>'';
  mc:=null;yc:=null;donor:=null;target:=null;
  if held is null then mc:=coalesce((mw->'spend_minor'->>cat)::numeric,0);yc:=coalesce((yw->'spend_minor'->>cat)::numeric,0);
   if valid_plan and not protected and lower(coalesce(r->>'tier',''))='optional' and not commitments then donor:=greatest(0,least(cap-mc,annual-yc));end if;
   if valid_plan and not protected and not commitments then target:=greatest(0,mc-cap);end if;
  end if;
  rows_:=rows_||jsonb_build_array(jsonb_build_object('id',r->>'id','category',r->>'category','tier',r->>'tier','monthly_cap_minor',case when cap is not null and cap=trunc(cap) and cap>=0 then trim_scale(cap)::text else null end,'annual_cap_minor',case when valid_plan then trim_scale(annual)::text else null end,'month_actual_minor',trim_scale(mc)::text,'annual_actual_minor',trim_scale(yc)::text,'month_delta_minor',case when mc is not null and cap is not null and cap>=0 and cap=trunc(cap) then trim_scale(cap-mc)::text else null end,'annual_delta_minor',case when yc is not null and valid_plan then trim_scale(annual-yc)::text else null end,'donor_capacity_minor',trim_scale(donor)::text,'destination_deficit_minor',trim_scale(target)::text,'annual_plan_complete',valid_plan,'protected',protected,'cause',case when held is not null then held when not valid_plan then 'approved_annual_plan_missing_or_conflicting' when protected then 'goal_or_essential_protected' when mc>cap and yc>annual then 'monthly_and_annual_actual_exceeded' when mc>cap then 'monthly_actual_exceeded' when yc>annual then 'annual_actual_exceeded' when commitments then 'unassigned_recurring_commitments_held' else 'within_recorded_caps' end));
 end loop;
 digest:=encode(sha256(convert_to(jsonb_build_array(cfg,mo,d,held,commitments,rows_,mw,yw,bk,cards,(select jsonb_agg(to_jsonb(x) order by x.id) from public.budgets x where x.user_id=u and x.year=y))::text,'UTF8')),'hex');
 return jsonb_build_object('status',case when held is not null then 'held' when commitments then 'actual_verified_commitments_held' else 'verified' end,'reason',coalesce(held,case when commitments then 'unassigned_recurring_commitments_held' else 'verified_native_source_budget_scope' end),'year',y,'month',m,'period_start',mo,'period_end',end_month,'through',d,'rows',rows_,'digest',digest,'cash_available',false);
end$$;
create function public.read_my_budget_reallocation_scope() returns jsonb language sql stable security definer set search_path='' as $$select public.finova_budget_reallocation_scope(auth.uid())$$;
create function public.preview_my_budget_reallocation(p_from uuid,p_to uuid,p_minor text) returns jsonb language plpgsql stable security definer set search_path='' as $$
declare s jsonb:=public.finova_budget_reallocation_scope(auth.uid());a jsonb;b jsonb;n numeric;am numeric;bm numeric;ay numeric;by_ numeric;review jsonb;
begin
 if p_from=p_to or p_minor is null or p_minor!~'^[1-9][0-9]{0,15}$' then raise exception 'Exact positive amount and distinct existing categories required';end if;n:=p_minor::numeric;
 if s->>'status'<>'verified' then raise exception 'Budget source or commitments are held';end if;
 select value into a from jsonb_array_elements(s->'rows') where value->>'id'=p_from::text;select value into b from jsonb_array_elements(s->'rows') where value->>'id'=p_to::text;
 if a is null or b is null or a->>'category'=b->>'category' or (a->>'donor_capacity_minor') is null or (b->>'destination_deficit_minor') is null or n>(a->>'donor_capacity_minor')::numeric or n>(b->>'destination_deficit_minor')::numeric then raise exception 'Insufficient verified donor headroom or destination deficit';end if;
 am:=(a->>'monthly_cap_minor')::numeric-n;bm:=(b->>'monthly_cap_minor')::numeric+n;ay:=(a->>'annual_cap_minor')::numeric-n;by_:=(b->>'annual_cap_minor')::numeric+n;
 review:=jsonb_build_object('scope_digest',s->>'digest','period_start',s->>'period_start','through',s->>'through','from',a,'to',b,'amount_minor',p_minor,'from_after_month_minor',trim_scale(am)::text,'to_after_month_minor',trim_scale(bm)::text,'from_after_annual_minor',trim_scale(ay)::text,'to_after_annual_minor',trim_scale(by_)::text,'from_actual_month_unchanged',a->>'month_actual_minor','to_actual_month_unchanged',b->>'month_actual_minor','from_after_month_delta_minor',trim_scale(am-(a->>'month_actual_minor')::numeric)::text,'to_after_month_delta_minor',trim_scale(bm-(b->>'month_actual_minor')::numeric)::text,'from_after_annual_delta_minor',trim_scale(ay-(a->>'annual_actual_minor')::numeric)::text,'to_after_annual_delta_minor',trim_scale(by_-(b->>'annual_actual_minor')::numeric)::text,'combined_annual_plan_unchanged',true,'combined_month_plan_unchanged',true,'financial_posting',false);
 return review||jsonb_build_object('digest',encode(sha256(convert_to(review::text,'UTF8')),'hex'));
end$$;
create function public.apply_my_budget_reallocation(p_id uuid,p_from uuid,p_to uuid,p_minor text,p_digest text,p_confirm boolean) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=public.finova_threshold_owner();prior public.finova_budget_reallocation_audit%rowtype;r jsonb;a public.budgets%rowtype;b public.budgets%rowtype;n bigint;after_ jsonb;total_before numeric;total_after numeric;source_table text;
begin
 if p_id is null or p_confirm is distinct from true or p_digest is null or p_digest!~'^[0-9a-f]{64}$' then raise exception 'Explicit confirmation of exact preview required';end if;
 perform pg_advisory_xact_lock(hashtextextended('finova:budget-reallocation:'||u::text,0));
 select * into prior from public.finova_budget_reallocation_audit where id=p_id and user_id=u;
 if found then if prior.digest is distinct from p_digest or prior.from_id is distinct from p_from or prior.to_id is distinct from p_to or prior.amount_minor::text is distinct from p_minor then raise exception 'Reallocation retry mismatch';end if;return jsonb_build_object('status','already_applied','review',prior.review,'after',prior.after_rows);end if;
 lock table public.accounts,public.transactions,public.budgets,public.settings,public.budget_shares,public.budget_shared_transactions,public.period_locks,public.installment_plans,public.recurring_transactions,public.subscriptions,public.recovered_recurring_bill_versions,public.recovered_recurring_bill_receipts in share row exclusive mode;
 -- Native source proof is also serialized against review/commit supersession.
 for source_table in select c.relname from pg_class c join pg_namespace n on n.oid=c.relnamespace where n.nspname='public' and c.relkind in('r','p') and c.relname ~ '^(recovered_(complete_bank|native_bank|native_canonical|bank_scope|archived_own_account|existing_account_owner|nonzero_card|card_issuer|card_export|card_merchant|rajhi_card_peer|own_bank_peer|joint_card|source_wallet))' order by c.relname loop execute format('lock table public.%I in share mode',source_table);end loop;
 r:=public.preview_my_budget_reallocation(p_from,p_to,p_minor);if r->>'digest' is distinct from p_digest then raise exception 'Budget or source changed; review new preview';end if;n:=p_minor::bigint;
 select * into a from public.budgets where user_id=u and id=p_from;select * into b from public.budgets where user_id=u and id=p_to;
 select sum(x."limit"*100) into total_before from public.budgets x where x.user_id=u and x.year=a.year;
 update public.budgets set "limit"=((r->>'from_after_month_minor')::numeric/100)::numeric(30,2) where id=p_from and user_id=u returning * into a;
 update public.budgets set "limit"=((r->>'to_after_month_minor')::numeric/100)::numeric(30,2) where id=p_to and user_id=u returning * into b;
 select sum(x."limit"*100) into total_after from public.budgets x where x.user_id=u and x.year=a.year;
 if total_before is distinct from total_after or a."limit"*100 is distinct from (r->>'from_after_month_minor')::numeric or b."limit"*100 is distinct from (r->>'to_after_month_minor')::numeric then raise exception 'Reallocation conservation failed';end if;
 after_:=jsonb_build_array(to_jsonb(a),to_jsonb(b));insert into public.finova_budget_reallocation_audit values(p_id,u,p_digest,p_from,p_to,n,r,after_,now());
 return jsonb_build_object('status','applied','review',r,'after',after_);
end$$;
create function public.read_my_budget_reallocation_audit() returns jsonb language plpgsql stable security definer set search_path='' as $$declare u uuid:=public.finova_threshold_owner();begin return coalesce((select jsonb_agg(jsonb_build_object('id',id,'review',review,'created_at',created_at) order by created_at desc) from public.finova_budget_reallocation_audit where user_id=u),'[]');end$$;
-- Legacy cross-period advance did not validate actual source, annual limits, plan
-- commitments or owner scope. Preserve existing requests; deny new finalization.
create or replace function public.finalize_advance_budget_request(p_request_id uuid,p_category text,p_amount numeric,p_from_year integer,p_from_month integer,p_to_year integer,p_to_month integer) returns table(source_budget_id uuid,source_new_limit numeric,destination_budget_id uuid,destination_new_limit numeric) language plpgsql security definer set search_path='' as $$begin raise exception 'Future-period advance held until independently verified budget plan and commitments; use confirmed current-cycle reallocation';end$$;
revoke all on function public.finova_budget_reallocation_immutable(),public.finova_reallocation_protected(jsonb),public.finova_budget_reallocation_scope(uuid),public.read_my_budget_reallocation_scope(),public.preview_my_budget_reallocation(uuid,uuid,text),public.apply_my_budget_reallocation(uuid,uuid,uuid,text,text,boolean),public.read_my_budget_reallocation_audit(),public.finalize_advance_budget_request(uuid,text,numeric,integer,integer,integer,integer) from public,anon,authenticated,service_role;
grant execute on function public.read_my_budget_reallocation_scope(),public.preview_my_budget_reallocation(uuid,uuid,text),public.apply_my_budget_reallocation(uuid,uuid,uuid,text,text,boolean),public.read_my_budget_reallocation_audit(),public.finalize_advance_budget_request(uuid,text,numeric,integer,integer,integer,integer) to authenticated;


-- 011 finova_current_corporate_action
-- Isolated exact source-reviewed current corporate action. Historical source
-- correction adapters remain separate. Fractional settlement is preview-only
-- until original cash/realized accounting is independently linked.
create table public.finova_current_ca_review(id uuid primary key default gen_random_uuid(),user_id uuid not null references auth.users(id),portfolio_id uuid not null references public.investment_portfolios(id),account_id uuid not null references public.accounts(id),symbol text not null,action_date date not null,action_type text not null check(action_type in ('stock_split','reverse_stock_split','stock_dividend')),numerator numeric not null,denominator numeric not null,issuer_hash text not null check(issuer_hash~'^[a-f0-9]{64}$'),broker_hash text not null check(broker_hash~'^[a-f0-9]{64}$'),reviewer_id uuid not null references auth.users(id),intake_id uuid not null references auth.users(id),source_lots jsonb not null,source_cash_policy text not null check(source_cash_policy in('all_entitlement_retained','explicit_fractional_disposition','unresolved')),preimage jsonb not null,unique(user_id,portfolio_id,symbol,action_date),unique(user_id,portfolio_id,broker_hash),check(reviewer_id<>user_id and reviewer_id<>intake_id and reviewer_id is not null and numerator>0 and denominator>0 and trunc(numerator)=numerator and trunc(denominator)=denominator and numerator<>denominator));
create table public.finova_current_ca_commit(id uuid primary key,user_id uuid not null references auth.users(id),review_id uuid not null unique references public.finova_current_ca_review(id),event_id uuid not null unique references public.corporate_action_events(id),before_state jsonb not null,after_state jsonb not null,exact_result jsonb not null,created_at timestamptz not null default clock_timestamp());
create table public.finova_current_ca_reversal(id uuid primary key,user_id uuid not null references auth.users(id),commit_id uuid not null unique references public.finova_current_ca_commit(id),restored_state jsonb not null,created_at timestamptz not null default clock_timestamp());
-- A private transaction-bound gate is inaccessible from the app/client;
-- all legacy direct writes for a scoped active exact event fail closed.
create table public.finova_current_ca_write_gate(txid bigint primary key,user_id uuid not null,portfolio_id uuid not null,symbol text not null);
do $$declare t text;begin foreach t in array array['finova_current_ca_review','finova_current_ca_commit','finova_current_ca_reversal','finova_current_ca_write_gate'] loop execute format('alter table public.%I enable row level security',t);execute format('revoke all on public.%I from public,anon,authenticated,service_role',t);end loop;end$$;
create function public.finova_ca_immutable() returns trigger language plpgsql set search_path='' as $$begin raise exception 'Corporate action source/audit immutable';end$$;
create trigger finova_ca_review_immutable before update or delete on public.finova_current_ca_review for each row execute function public.finova_ca_immutable();
create trigger finova_ca_commit_immutable before update or delete on public.finova_current_ca_commit for each row execute function public.finova_ca_immutable();
create trigger finova_ca_reversal_immutable before update or delete on public.finova_current_ca_reversal for each row execute function public.finova_ca_immutable();
create function public.finova_ca_owner() returns uuid language plpgsql stable security definer set search_path='' as $$declare u uuid:=auth.uid();begin if not public.finova_job_owner(u) then raise exception 'Approved owner required';end if;return u;end$$;
create function public.finova_ca_state(u uuid,p uuid,a uuid,s text) returns jsonb language sql stable security definer set search_path='' as $$select jsonb_build_object('account',(select to_jsonb(x) from public.accounts x where user_id=u and id=a),'portfolio',(select to_jsonb(x) from public.investment_portfolios x where user_id=u and id=p and account_id=a),'holding',(select to_jsonb(x) from public.holdings x where user_id=u and portfolio_id=p and symbol=s),'lots',(select coalesce(jsonb_agg(to_jsonb(x) order by id),'[]') from public.investment_cost_lots x where user_id=u and portfolio_id=p and symbol=s),'trades',(select coalesce(jsonb_agg(to_jsonb(x) order by id),'[]') from public.investment_transactions x where user_id=u and portfolio_id=p and symbol=s),'events',(select coalesce(jsonb_agg(to_jsonb(x) order by id),'[]') from public.corporate_action_events x where user_id=u and portfolio_id=p and (symbol=s or linked_symbol=s)))$$;
-- exact integer ratio of a decimal x*n/d; no numeric division rounding.
create function public.finova_ca_fraction(x numeric,n numeric,d numeric) returns jsonb language plpgsql immutable strict set search_path='' as $$declare f numeric:=('1'||repeat('0',scale(x)))::numeric;an numeric:=x*f*n;ad numeric:=f*d;g numeric;begin if d<=0 or n<>trunc(n) or d<>trunc(d) then raise exception 'Invalid fraction';end if;g:=public.exact_numeric_gcd(abs(an),ad);return jsonb_build_object('numerator',trim_scale(div(an,g))::text,'denominator',trim_scale(div(ad,g))::text);end$$;
create function public.finova_ca_finite(x numeric,n numeric,d numeric,places int) returns text language plpgsql immutable strict set search_path='' as $$declare q text;v numeric;begin q:=public.exact_split_finite_decimal(x,n,d);v:=q::numeric;if v<>trunc(v,places) then return null;end if;return trim_scale(v)::text;exception when others then return null;end$$;
create function public.finova_ca_result(r public.finova_current_ca_review,st jsonb) returns jsonb language plpgsql stable security definer set search_path='' as $$declare l jsonb;f jsonb;outv jsonb:='[]';q numeric;c numeric;ret numeric;n numeric:=r.numerator;d numeric:=r.denominator;oldq numeric:=0;oldbasis numeric:=0;newq numeric:=0;unscaled numeric:=0;cash numeric:=0;receipt numeric;unitfinite text;qfinite text;avgfinite text;held boolean:=false;disposition boolean:=false;seen text[]:='{}';receipts text[]:='{}';symbol_currency text;begin
 if st->'holding' is null or st->'holding'='null'::jsonb or st->'portfolio'='null'::jsonb or st->'account'='null'::jsonb or jsonb_typeof(r.source_lots)<>'array' or jsonb_array_length(r.source_lots)<>jsonb_array_length(st->'lots') then raise exception 'Complete owned current lot source required';end if;
 if not public.finova_job_owner(r.reviewer_id) or r.reviewer_id=r.user_id or r.reviewer_id=r.intake_id or r.action_date>(now() at time zone 'Asia/Riyadh')::date or r.action_type='reverse_stock_split' and n>=d or r.action_type<>'reverse_stock_split' and n<=d then raise exception 'Independent review/action ratio/date required';end if;
 if coalesce(st->'portfolio'->>'owner','')<>'' or coalesce(st->'account'->>'owner','')<>'' or st->'account'->>'type'<>'Investment' then raise exception 'Personal investment portfolio required';end if;
 symbol_currency:=st->'portfolio'->>'currency';if coalesce(symbol_currency,'') not in('USD','SAR') then raise exception 'Native currency unverified';end if;
 for l in select value from jsonb_array_elements(st->'lots') loop
  if l->>'book_currency'<>symbol_currency or (l->>'acquisition_date')::date>=r.action_date then raise exception 'Lot phase/currency unavailable';end if;
  if (select count(*) from jsonb_array_elements(r.source_lots) x where x->>'id'=l->>'id')<>1 then raise exception 'Lot source identity missing or ambiguous';end if;
  select value into f from jsonb_array_elements(r.source_lots) where value->>'id'=l->>'id';q:=(l->>'quantity_remaining')::numeric;c:=(l->>'cost_per_share')::numeric;
  if coalesce(f->>'quantity','') !~ '^\d{1,18}([.]\d{1,18})?$' or coalesce(f->>'unit_cost','') !~ '^\d{1,18}([.]\d{1,18})?$' or (f->>'quantity')::numeric<>q or (f->>'unit_cost')::numeric<>c or coalesce(f->>'lot_source_hash','')!~'^[a-f0-9]{64}$' or f->>'lot_source_hash'=any(seen) then raise exception 'Exact lot source mismatch';end if;seen:=array_append(seen,f->>'lot_source_hash');oldq:=oldq+q;oldbasis:=oldbasis+q*c;
  if q=0 then if coalesce(f->>'retained','0')::numeric<>0 or f->>'cash' is not null then raise exception 'Consumed lot cannot receive entitlement';end if;outv:=outv||jsonb_build_array(jsonb_build_object('id',l->>'id','entitlement',public.finova_ca_fraction(0,1,1),'retained','0','finite_qty','0','finite_unit',trim_scale(c)::text,'old_basis',public.finova_ca_fraction(0,1,1),'retained_basis',public.finova_ca_fraction(0,1,1),'disposed_basis',public.finova_ca_fraction(0,1,1)));continue;end if;
  if f->>'retained' is null then held:=true;outv:=outv||jsonb_build_array(jsonb_build_object('id',l->>'id','entitlement',public.finova_ca_fraction(q,n,d),'retained',null,'unit_basis',public.finova_ca_fraction(c,d,n)));continue;end if;
  if f->>'retained' !~ '^\d{1,18}([.]\d{1,18})?$' then raise exception 'Exact retained quantity required';end if;ret:=(f->>'retained')::numeric;if ret*d>q*n then raise exception 'Retained units exceed entitlement';end if;
  newq:=newq+ret;unscaled:=unscaled+ret*c;unitfinite:=public.finova_ca_finite(c,d,n,4);qfinite:=case when ret=trunc(ret,6) then trim_scale(ret)::text else null end;
  if ret*d<>q*n then disposition:=true;if r.source_cash_policy<>'explicit_fractional_disposition' or coalesce(f->>'cash','')!~'^\d{1,18}([.]\d{1,18})?$' or coalesce(f->>'receipt_hash','')!~'^[a-f0-9]{64}$' or f->>'receipt_hash'=any(receipts) or f->>'cash_currency' is distinct from symbol_currency then held:=true;receipt:=null;else receipt:=(f->>'cash')::numeric;receipts:=array_append(receipts,f->>'receipt_hash');cash:=cash+receipt;end if;
  elsif f->>'cash' is not null or f->>'receipt_hash' is not null then raise exception 'Cash without fractional disposition';else receipt:=null;end if;
  outv:=outv||jsonb_build_array(jsonb_build_object('id',l->>'id','entitlement',public.finova_ca_fraction(q,n,d),'retained',trim_scale(ret)::text,'residual',public.finova_ca_fraction(q*n-ret*d,1,d),'unit_basis',public.finova_ca_fraction(c,d,n),'finite_qty',qfinite,'finite_unit',unitfinite,'old_basis',public.finova_ca_fraction(q*c,1,1),'retained_basis',public.finova_ca_fraction(ret*c,d,n),'disposed_basis',public.finova_ca_fraction(q*c*n-ret*c*d,1,n),'receipt',case when receipt is null then null else trim_scale(receipt)::text end,'realized',case when receipt is null then null else public.finova_ca_fraction(receipt*n-q*c*n+ret*c*d,1,n) end));
 end loop;
 if oldq<=0 or (st->'holding'->>'quantity')::numeric is distinct from oldq then raise exception 'Open quantity and lots differ';end if;
 avgfinite:=case when newq>0 then public.finova_ca_finite(unscaled,d,n*newq,4) else null end;
 -- denominator n*newq may be decimal; exact average require integer scaled.
 if newq>0 then avgfinite:=public.finova_ca_finite(unscaled,d*('1'||repeat('0',scale(newq)))::numeric,n*newq*('1'||repeat('0',scale(newq)))::numeric,4);end if;
 return jsonb_build_object('review_id',r.id,'symbol',r.symbol,'action_type',r.action_type,'action_date',r.action_date,'currency',symbol_currency,'ratio',jsonb_build_object('numerator',n::text,'denominator',d::text),'old_quantity',trim_scale(oldq)::text,'old_basis',public.finova_ca_fraction(oldbasis,1,1),'lots',outv,'retained_quantity',case when held then null else trim_scale(newq)::text end,'retained_basis',case when held then null else public.finova_ca_fraction(unscaled,d,n) end,'disposed_basis',case when held then null else public.finova_ca_fraction(oldbasis*n-unscaled*d,1,n) end,'cash_receipt',case when held then null else trim_scale(cash)::text end,'realized',case when held or not disposition then null else public.finova_ca_fraction(cash*n-oldbasis*n+unscaled*d,1,n) end,'average',case when held or newq=0 then null else public.finova_ca_fraction(unscaled,d*('1'||repeat('0',scale(newq)))::numeric,n*newq*('1'||repeat('0',scale(newq)))::numeric) end,'avg_finite',avgfinite,'state',case when held then 'unresolved_fraction_or_source' when disposition then 'verified_fraction_preview_only' when r.source_cash_policy<>'all_entitlement_retained' then 'cash_policy_unverified' when (st->'holding'->>'avg_cost')::numeric*oldq is distinct from oldbasis then 'basis_method_conflict' when avgfinite is null or exists(select 1 from jsonb_array_elements(outv) x where x->>'finite_qty' is null or x->>'finite_unit' is null) then 'exact_rational_preview_only' else 'finite_no_cash_candidate' end,'financial_posting',false,'roi','unavailable');
end$$;
create function public.read_my_current_ca_reviews() returns jsonb language plpgsql stable security definer set search_path='' as $$declare u uuid:=public.finova_ca_owner();r public.finova_current_ca_review;st jsonb;outv jsonb:='[]';p jsonb;c public.finova_current_ca_commit;begin
 for r in select * from public.finova_current_ca_review where user_id=u order by action_date,id loop
  st:=public.finova_ca_state(u,r.portfolio_id,r.account_id,r.symbol);select * into c from public.finova_current_ca_commit where review_id=r.id;
  if c.id is not null then p:=c.exact_result||jsonb_build_object('state',case when exists(select 1 from public.finova_current_ca_reversal where commit_id=c.id) then 'reversed' when st=c.after_state then 'applied_exact_finite' else 'applied_stale_held' end,'commit_id',c.id);
  elsif st is distinct from r.preimage then p:=jsonb_build_object('review_id',r.id,'symbol',r.symbol,'state','stale_source','roi','unavailable','financial_posting',false);
  else begin p:=public.finova_ca_result(r,st);exception when others then p:=jsonb_build_object('review_id',r.id,'symbol',r.symbol,'state','source_held','roi','unavailable','financial_posting',false);end;end if;
  outv:=outv||jsonb_build_array(p);end loop;return outv;end$$;
create function public.apply_my_current_ca(p_review uuid,p_request uuid,p_preview jsonb) returns jsonb language plpgsql security definer set search_path='' as $$declare u uuid:=public.finova_ca_owner();r public.finova_current_ca_review;c public.finova_current_ca_commit;st jsonb;after_st jsonb;p jsonb;l jsonb;ev uuid;qty numeric;avg numeric;begin
 perform pg_advisory_xact_lock(hashtextextended(u::text,0));select * into r from public.finova_current_ca_review where id=p_review and user_id=u;
 if not found or p_request is null then raise exception 'Reviewed action required';end if;perform 1 from public.accounts where id=r.account_id and user_id=u for update;perform 1 from public.investment_portfolios where id=r.portfolio_id and user_id=u for update;
 perform 1 from public.holdings where user_id=u and portfolio_id=r.portfolio_id and symbol=r.symbol for update;perform 1 from public.investment_cost_lots where user_id=u and portfolio_id=r.portfolio_id and symbol=r.symbol order by id for update;
 perform 1 from public.investment_transactions where user_id=u and portfolio_id=r.portfolio_id and symbol=r.symbol order by id for update;st:=public.finova_ca_state(u,r.portfolio_id,r.account_id,r.symbol);
 select * into c from public.finova_current_ca_commit where review_id=r.id;if found then if c.id=p_request and st=c.after_state and c.exact_result=p_preview and not exists(select 1 from public.finova_current_ca_reversal where commit_id=c.id) then return c.exact_result||jsonb_build_object('commit_id',c.id,'state','applied_exact_finite','idempotent',true);end if;raise exception 'Prior corporate occurrence already applied or reversed';end if;
 if st is distinct from r.preimage then raise exception 'Source scope stale';end if;p:=public.finova_ca_result(r,st);
 if p is distinct from p_preview or p->>'state'<>'finite_no_cash_candidate' or exists(select 1 from public.investment_transactions where user_id=u and portfolio_id=r.portfolio_id and symbol=r.symbol and type in('buy','sell') and date::date>=r.action_date) or exists(select 1 from public.corporate_action_events where user_id=u and portfolio_id=r.portfolio_id and (symbol=r.symbol or linked_symbol=r.symbol) and execution_date>=r.action_date) or exists(select 1 from public.period_locks where user_id=u and year_month=to_char(r.action_date,'YYYY-MM')) then raise exception 'Exact finite current source preview, unlocked period and no later action/trade required';end if;
 if exists(select 1 from public.finova_current_ca_commit x join public.finova_current_ca_review y on y.id=x.review_id where x.user_id=u and y.portfolio_id=r.portfolio_id and y.symbol=r.symbol and not exists(select 1 from public.finova_current_ca_reversal z where z.commit_id=x.id)) then raise exception 'Prior exact action requires successor replay';end if;
 qty:=(p->>'retained_quantity')::numeric;avg:=(p->>'avg_finite')::numeric;
 -- Holding mark cannot be silently rescaled. Keep prior total market cache
 -- unchanged but aggregate ROI remains held; no fabricated quotation.
 if st->'holding'->>'unrealized_pnl' is not null then raise exception 'Authoritative stale mark must be separately resolved';end if;
 insert into public.finova_current_ca_write_gate values(txid_current(),u,r.portfolio_id,r.symbol);
 insert into public.corporate_action_events(user_id,portfolio_id,action_type,symbol,execution_date,ratio_numerator,ratio_denominator,idempotency_key,status,metadata) values(u,r.portfolio_id,r.action_type,r.symbol,r.action_date,r.numerator,r.denominator,'exact-current-ca:'||r.id::text,'applied',jsonb_build_object('source_review_id',r.id,'current_exact_guard',true,'issuer_hash',r.issuer_hash,'broker_hash',r.broker_hash)) returning id into ev;
 for l in select value from jsonb_array_elements(p->'lots') loop update public.investment_cost_lots set quantity_remaining=(l->>'finite_qty')::numeric,cost_per_share=(l->>'finite_unit')::numeric where id=(l->>'id')::uuid and user_id=u and portfolio_id=r.portfolio_id and symbol=r.symbol;end loop;
 update public.holdings set quantity=qty,avg_cost=avg where user_id=u and portfolio_id=r.portfolio_id and symbol=r.symbol;
 after_st:=public.finova_ca_state(u,r.portfolio_id,r.account_id,r.symbol);
 if after_st->'account' is distinct from st->'account' or after_st->'portfolio' is distinct from st->'portfolio' or after_st->'trades' is distinct from st->'trades' or after_st->'holding'->>'quantity' is null or (after_st->'holding'->>'quantity')::numeric<>qty or (after_st->'holding'->>'avg_cost')::numeric<>avg or ((after_st->'holding')-'quantity'-'avg_cost'-'updated_at') is distinct from ((st->'holding')-'quantity'-'avg_cost'-'updated_at') or exists(select 1 from jsonb_array_elements(st->'lots') x where not exists(select 1 from jsonb_array_elements(after_st->'lots') y where y->>'id'=x->>'id' and (y-'quantity_remaining'-'cost_per_share') is not distinct from (x-'quantity_remaining'-'cost_per_share'))) or exists(select 1 from jsonb_array_elements(p->'lots') x where not exists(select 1 from jsonb_array_elements(after_st->'lots') y where y->>'id'=x->>'id' and (y->>'quantity_remaining')::numeric=(x->>'finite_qty')::numeric and (y->>'cost_per_share')::numeric=(x->>'finite_unit')::numeric)) then raise exception 'Exact action persistence differs; rollback';end if;
 insert into public.finova_current_ca_commit values(p_request,u,r.id,ev,st,after_st,p,clock_timestamp());delete from public.finova_current_ca_write_gate where txid=txid_current();
 return p||jsonb_build_object('commit_id',p_request,'state','applied_exact_finite');end$$;
create function public.reverse_my_current_ca(p_commit uuid,p_request uuid) returns jsonb language plpgsql security definer set search_path='' as $$declare u uuid:=public.finova_ca_owner();c public.finova_current_ca_commit;r public.finova_current_ca_review;l jsonb;st jsonb;after_st jsonb;begin
 perform pg_advisory_xact_lock(hashtextextended(u::text,0));select * into c from public.finova_current_ca_commit where id=p_commit and user_id=u;if not found or p_request is null then raise exception 'Owned exact action required';end if;
 if exists(select 1 from public.finova_current_ca_reversal where commit_id=c.id) then raise exception 'Action already reversed';end if;select * into r from public.finova_current_ca_review where id=c.review_id;
 perform 1 from public.accounts where id=r.account_id and user_id=u for update;perform 1 from public.investment_portfolios where id=r.portfolio_id and user_id=u for update;st:=public.finova_ca_state(u,r.portfolio_id,r.account_id,r.symbol);if st is distinct from c.after_state or exists(select 1 from public.period_locks where user_id=u and year_month=to_char(r.action_date,'YYYY-MM')) then raise exception 'Current state or period changed; no inverse inference';end if;
 insert into public.finova_current_ca_write_gate values(txid_current(),u,r.portfolio_id,r.symbol);
 for l in select value from jsonb_array_elements(c.before_state->'lots') loop update public.investment_cost_lots set quantity_remaining=(l->>'quantity_remaining')::numeric,cost_per_share=(l->>'cost_per_share')::numeric where id=(l->>'id')::uuid and user_id=u and portfolio_id=r.portfolio_id;end loop;
 update public.holdings set quantity=(c.before_state->'holding'->>'quantity')::numeric,avg_cost=(c.before_state->'holding'->>'avg_cost')::numeric where user_id=u and portfolio_id=r.portfolio_id and symbol=r.symbol;
 update public.corporate_action_events set status='reversed' where id=c.event_id and user_id=u;
 after_st:=public.finova_ca_state(u,r.portfolio_id,r.account_id,r.symbol);
 if after_st->'account' is distinct from c.before_state->'account' or after_st->'portfolio' is distinct from c.before_state->'portfolio' or after_st->'trades' is distinct from c.before_state->'trades' or after_st->'lots' is distinct from c.before_state->'lots' or ((after_st->'holding')-'updated_at') is distinct from ((c.before_state->'holding')-'updated_at') then raise exception 'Restored exact state differs; rollback';end if;
 insert into public.finova_current_ca_reversal values(p_request,u,c.id,after_st,clock_timestamp());delete from public.finova_current_ca_write_gate where txid=txid_current();return jsonb_build_object('state','reversed','commit_id',c.id,'financial_posting',false,'roi','unavailable');end$$;
-- Prevent unreviewed legacy mutation/replay against an active exact action.
create function public.finova_ca_guard() returns trigger language plpgsql security definer set search_path='' as $$declare a jsonb;b jsonb;v jsonb;u uuid;p uuid;s text;begin
 a:=case when tg_op='INSERT' then null else to_jsonb(old) end;b:=case when tg_op='DELETE' then null else to_jsonb(new) end;
 foreach v in array array[a,b] loop if v is null then continue;end if;u:=(v->>'user_id')::uuid;p:=(v->>'portfolio_id')::uuid;s:=v->>'symbol';if u is not null then perform pg_advisory_xact_lock(hashtextextended(u::text,0));end if;
 if tg_table_name='corporate_action_events' and exists(select 1 from public.finova_current_ca_commit c where c.event_id=(v->>'id')::uuid) and not exists(select 1 from public.finova_current_ca_write_gate g where txid=txid_current() and g.user_id=u and g.portfolio_id=p and g.symbol=s) then raise exception 'Exact corporate event immutable';end if;
 if exists(select 1 from public.finova_current_ca_commit c join public.finova_current_ca_review r on r.id=c.review_id where c.user_id=u and r.portfolio_id=p and (r.symbol=s or r.symbol=v->>'linked_symbol') and not exists(select 1 from public.finova_current_ca_reversal x where x.commit_id=c.id)) and not exists(select 1 from public.finova_current_ca_write_gate g where txid=txid_current() and g.user_id=u and g.portfolio_id=p and (g.symbol=s or g.symbol=v->>'linked_symbol')) then raise exception 'Exact corporate scope held: audited successor replay required';end if;
 end loop;if tg_op='DELETE' then return old;else return new;end if;end$$;
create trigger finova_ca_guard_holdings before insert or update or delete on public.holdings for each row execute function public.finova_ca_guard();
create trigger finova_ca_guard_lots before insert or update or delete on public.investment_cost_lots for each row execute function public.finova_ca_guard();
create trigger finova_ca_guard_trades before insert or update or delete on public.investment_transactions for each row execute function public.finova_ca_guard();
create trigger finova_ca_guard_events before insert or update or delete on public.corporate_action_events for each row execute function public.finova_ca_guard();
revoke all on function public.finova_ca_immutable(),public.finova_ca_owner(),public.finova_ca_state(uuid,uuid,uuid,text),public.finova_ca_fraction(numeric,numeric,numeric),public.finova_ca_finite(numeric,numeric,numeric,int),public.finova_ca_result(public.finova_current_ca_review,jsonb),public.read_my_current_ca_reviews(),public.apply_my_current_ca(uuid,uuid,jsonb),public.reverse_my_current_ca(uuid,uuid),public.finova_ca_guard() from public,anon,authenticated,service_role;
grant execute on function public.read_my_current_ca_reviews(),public.apply_my_current_ca(uuid,uuid,jsonb),public.reverse_my_current_ca(uuid,uuid) to authenticated;


-- 012 finova_corporate_source_successor
-- TEST ONLY: independent exact source intake/confirmation and rational successor
-- projection. No external fetch, new cash posting, or automatic trade creation.
create table public.finova_ca_source_intake(id uuid primary key,user_id uuid not null references auth.users(id),portfolio_id uuid not null references public.investment_portfolios(id),account_id uuid not null references public.accounts(id),intake_actor uuid not null references auth.users(id),manifest jsonb not null,preimage jsonb not null,digest text not null unique,created_at timestamptz not null default clock_timestamp(),check(user_id<>intake_actor));
alter table public.finova_current_ca_review drop constraint if exists finova_current_ca_review_user_id_portfolio_id_broker_hash_key;
create unique index finova_ca_source_event_once on public.finova_ca_source_intake(user_id,portfolio_id,(manifest->>'event_ref'));
create unique index finova_ca_source_symbol_day_once on public.finova_ca_source_intake(user_id,portfolio_id,(manifest->>'symbol'),(manifest->>'action_date'));
create table public.finova_ca_source_confirmations(intake_id uuid primary key references public.finova_ca_source_intake(id),reviewer_actor uuid not null references auth.users(id),digest text not null,result jsonb not null,created_at timestamptz not null default clock_timestamp());
create table public.finova_ca_receipt_members(transaction_id uuid primary key references public.investment_transactions(id),intake_id uuid not null references public.finova_ca_source_intake(id),user_id uuid not null references auth.users(id),source_hash text not null unique,document_sha text not null,source_ordinal int not null,amount numeric not null,currency text not null,original_row jsonb not null,unique(document_sha,source_ordinal));
create table public.finova_ca_successor_intake(id uuid primary key,user_id uuid not null references auth.users(id),action_intake_id uuid not null unique references public.finova_ca_source_confirmations(intake_id),intake_actor uuid not null references auth.users(id),manifest jsonb not null,preimage jsonb not null,digest text not null unique,projection jsonb not null,created_at timestamptz not null default clock_timestamp());
create table public.finova_ca_successor_confirmations(intake_id uuid primary key references public.finova_ca_successor_intake(id),reviewer_actor uuid not null references auth.users(id),digest text not null,created_at timestamptz not null default clock_timestamp());
create table public.finova_ca_successor_members(intake_id uuid not null references public.finova_ca_successor_confirmations(intake_id),source_hash text primary key,document_sha text not null,source_ordinal int not null,book_id uuid unique references public.investment_transactions(id),source_fact jsonb not null,original_book jsonb,unique(document_sha,source_ordinal));
do $$declare t text;begin foreach t in array array['finova_ca_source_intake','finova_ca_source_confirmations','finova_ca_receipt_members','finova_ca_successor_intake','finova_ca_successor_confirmations','finova_ca_successor_members'] loop execute format('alter table public.%I enable row level security',t);execute format('revoke all on public.%I from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer',t);execute format('create trigger immutable_ca_source before update or delete on public.%I for each row execute function public.finova_ca_immutable()',t);end loop;end$$;
create function public.finova_ca_hash(v jsonb) returns text language sql immutable strict set search_path='' as $$select encode(sha256(convert_to(v::text,'UTF8')),'hex')$$;
create function public.finova_ca_verify_bytes(m jsonb,issuer bytea,broker bytea) returns boolean language sql immutable set search_path='' as $$select coalesce(octet_length(issuer) between 1 and 20000000 and octet_length(broker) between 1 and 20000000 and encode(sha256(issuer),'hex')=m->>'issuer_sha' and encode(sha256(broker),'hex')=m->>'broker_sha',false)$$;
-- Native receipt is an existing posted movement, never a newly created deposit.
-- Explicit original cash-in-lieu identity must be the same exact native posted
-- source; no generic income/deposit amount matching, no guessed conversion.
create function public.finova_ca_receipts(u uuid,p uuid,a uuid,m jsonb,st jsonb) returns jsonb language plpgsql stable security definer set search_path='' as $$declare f jsonb;x jsonb;g jsonb;rec record;outv jsonb:='[]';ids text[]:='{}';sum_ numeric;cur text;h text;tid uuid;begin
 cur:=st->'portfolio'->>'currency';
 for f in select value from jsonb_array_elements(coalesce(m->'source_lots','[]')) where value->>'cash' is not null loop
  if f->>'receipt_id' is null and m->>'cash_policy'='unresolved' then continue;end if;
  if coalesce(f->>'cash','')!~'^\d{1,18}([.]\d{1,18})?$' or coalesce(f->>'receipt_id','')!~'^[0-9a-f-]{36}$' or coalesce(f->>'receipt_hash','')!~'^[0-9a-f]{64}$' or f->>'cash_currency' is distinct from cur then raise exception 'Explicit native posted fraction receipt and per-lot source allocation required';end if;
  if not(f->>'receipt_id'=any(ids)) then ids:=array_append(ids,f->>'receipt_id');end if;
 end loop;
 foreach h in array ids loop
  tid:=h::uuid;select to_jsonb(t) into x from public.investment_transactions t where t.id=tid and t.user_id=u and t.portfolio_id=p and t.account_id=a;
  if not found or x->>'symbol' is distinct from m->>'symbol' or x->>'type' is distinct from 'deposit' or x->>'currency' is distinct from cur or coalesce(x->>'idempotency_key','')!~'^(cash-in-lieu|reverse-split-fraction)\|' or coalesce(x->>'linked_cash_account_id','')<>'' or coalesce(x->>'historical_transfer_restoration_id','')<>'' or coalesce(x->>'historical_dividend_restoration_id','')<>'' or (x->>'quantity')::numeric is distinct from 0 or (x->>'price')::numeric is distinct from 0 then raise exception 'Existing exact cash-in-lieu transaction unavailable';end if;
  if st->'account'->>'currency' is distinct from cur then raise exception 'Receipt settlement currency differs; independent FX link required';end if;
  select coalesce(sum((v->>'cash')::numeric),0) into sum_ from jsonb_array_elements(m->'source_lots') v where v->>'receipt_id'=h;
  if sum_<=0 or (x->>'total')::numeric is distinct from sum_ then raise exception 'Receipt sum differs from existing native transaction';end if;
  select value into g from jsonb_array_elements(m->'receipts') where value->>'id'=h;
  if not found or (select count(*) from jsonb_array_elements(m->'receipts') z where z->>'id'=h)<>1 or coalesce(g->>'ordinal','')!~'^[1-9][0-9]{0,8}$' or coalesce(g->>'page','')!~'^[1-9][0-9]{0,8}$' or g->>'posting_date' is distinct from x->>'date' or (g->>'posting_date')::date < (m->>'action_date')::date or g->>'idempotency_key' is distinct from x->>'idempotency_key' or g->>'currency' is distinct from cur or (g->>'amount')::numeric is distinct from sum_ or g->>'source_hash' is distinct from public.finova_ca_hash(jsonb_build_array(m->>'broker_sha',g-'source_hash')) or exists(select 1 from public.finova_ca_receipt_members q where q.transaction_id=tid or q.source_hash=g->>'source_hash' or(q.document_sha=m->>'broker_sha' and q.source_ordinal=(g->>'ordinal')::int)) or exists(select 1 from public.finova_ca_successor_members q where q.book_id=tid or q.source_hash=g->>'source_hash' or (q.document_sha=m->>'broker_sha' and q.source_ordinal=(g->>'ordinal')::int)) then raise exception 'Native existing receipt occurrence, source date or claim conflict';end if;
  outv:=outv||jsonb_build_array(jsonb_build_object('id',h,'source_hash',g->>'source_hash','document_sha',m->>'broker_sha','ordinal',(g->>'ordinal')::int,'currency',cur,'amount',trim_scale(sum_)::text,'original_row',x));
 end loop;
 if coalesce(jsonb_array_length(m->'receipts'),0)<>cardinality(ids) then raise exception 'Complete receipt membership required';end if;return outv;end$$;
create function public.finova_ca_validate_manifest(u uuid,p uuid,a uuid,m jsonb,st jsonb) returns jsonb language plpgsql stable security definer set search_path='' as $$declare kind text:=m->>'action_type';l jsonb;f jsonb;seen text[]:='{}';ord text[]:='{}';ranks text[]:='{}';sym text:=m->>'symbol';q numeric;newq numeric;oldq numeric:=0;action_date date;curr text;receipts jsonb;begin
 if coalesce(m->>'event_ref','')!~'^[A-Za-z0-9:/_.-]{3,200}$' or coalesce(sym,'')!~'^[A-Z0-9.\-]{1,24}$' or coalesce(m->>'issuer_sha','')!~'^[a-f0-9]{64}$' or coalesce(m->>'broker_sha','')!~'^[a-f0-9]{64}$' or coalesce(kind,'') not in('stock_split','reverse_stock_split','stock_dividend','symbol_change','merger','delisting','termination') or public.finova_threshold_date(m->>'action_date') is null or jsonb_typeof(m->'source_lots') is distinct from 'array' or jsonb_typeof(m->'receipts') is distinct from 'array' then raise exception 'Complete source event manifest required';end if;
 action_date:=(m->>'action_date')::date;
 if action_date>(now() at time zone 'Asia/Riyadh')::date or st->'account'='null'::jsonb or st->'portfolio'='null'::jsonb or st->'holding'='null'::jsonb or coalesce(st->'account'->>'owner','')<>'' or coalesce(st->'portfolio'->>'owner','')<>'' or st->'account'->>'type'<>'Investment' or exists(select 1 from public.account_shares where account_id=a) then raise exception 'Exclusive current owned portfolio and source date required';end if;
 curr:=st->'portfolio'->>'currency';if coalesce(curr,'') not in('USD','SAR') or m->>'currency' is distinct from curr or jsonb_array_length(m->'source_lots')<>jsonb_array_length(st->'lots') then raise exception 'Exact whole current lot and currency scope required';end if;
 for l in select value from jsonb_array_elements(st->'lots') loop
  select value into f from jsonb_array_elements(m->'source_lots') where value->>'id'=l->>'id';
  if not found or (select count(*) from jsonb_array_elements(m->'source_lots') z where z->>'id'=l->>'id')<>1 or coalesce(f->>'ordinal','')!~'^[1-9][0-9]{0,8}$' or coalesce(f->>'page','')!~'^[1-9][0-9]{0,8}$' or coalesce(f->>'rank','')!~'^[0-9]{1,9}$' or f->>'ordinal'=any(ord) or f->>'rank'=any(ranks) or f->>'lot_source_hash' is distinct from public.finova_ca_hash(jsonb_build_array(m->>'broker_sha',f-'lot_source_hash')) or f->>'lot_source_hash'=any(seen) or coalesce(f->>'quantity','')!~'^\d{1,18}([.]\d{1,18})?$' or coalesce(f->>'unit_cost','')!~'^\d{1,18}([.]\d{1,18})?$' or (f->>'quantity')::numeric is distinct from (l->>'quantity_remaining')::numeric or (f->>'unit_cost')::numeric is distinct from (l->>'cost_per_share')::numeric or f->>'acquisition_date' is distinct from l->>'acquisition_date' or (l->>'acquisition_date')::date>=action_date or l->>'book_currency' is distinct from curr then raise exception 'Exact distinct physical lot source and order required';end if;
  seen:=array_append(seen,f->>'lot_source_hash');ord:=array_append(ord,f->>'ordinal');ranks:=array_append(ranks,f->>'rank');oldq:=oldq+(f->>'quantity')::numeric;
 end loop;
 if (st->'holding'->>'quantity')::numeric is distinct from oldq or exists(select 1 from jsonb_array_elements(m->'source_lots') x,jsonb_array_elements(m->'source_lots') y where (x->>'rank')::int<(y->>'rank')::int and (x->>'acquisition_date')::date>(y->>'acquisition_date')::date) then raise exception 'Complete FIFO opening order and holding quantity required';end if;
 if kind in('stock_split','reverse_stock_split','stock_dividend') then
  if coalesce(m->>'numerator','')!~'^[1-9][0-9]{0,8}$' or coalesce(m->>'denominator','')!~'^[1-9][0-9]{0,8}$' or (m->>'numerator')::numeric=(m->>'denominator')::numeric or kind='reverse_stock_split' and (m->>'numerator')::numeric>=(m->>'denominator')::numeric or kind<>'reverse_stock_split' and (m->>'numerator')::numeric<=(m->>'denominator')::numeric or coalesce(m->>'cash_policy','') not in('all_entitlement_retained','explicit_fractional_disposition','unresolved') then raise exception 'Exact split/bonus ratio and disposition policy required';end if;
  if exists(select 1 from public.corporate_action_events where user_id=u and portfolio_id=p and (symbol=sym or linked_symbol=sym) and execution_date=action_date) then raise exception 'Historical action occurrence already recorded';end if;
  receipts:=public.finova_ca_receipts(u,p,a,m,st);
  return jsonb_build_object('scope','current_split_source_candidate','receipts',receipts,'raw_mutation',false,'cash_posted',false);
 elsif kind='symbol_change' then
  if coalesce(m->>'new_symbol','')!~'^[A-Z0-9.\-]{1,24}$' or m->>'new_symbol'=sym or coalesce(m->>'old_security_id','')!~'^[A-Z0-9]{6,24}$' or m->>'old_security_id' is distinct from m->>'new_security_id' or m->>'numerator' is distinct from '1' or m->>'denominator' is distinct from '1' or m->>'cash_policy' is distinct from 'all_entitlement_retained' or exists(select 1 from jsonb_array_elements(m->'source_lots') z where z->>'retained' is null or (z->>'retained')::numeric is distinct from (z->>'quantity')::numeric or z->>'cash' is not null) or jsonb_array_length(m->'receipts')<>0 or exists(select 1 from public.holdings where user_id=u and portfolio_id=p and symbol=m->>'new_symbol') or exists(select 1 from public.investment_transactions where user_id=u and portfolio_id=p and symbol=m->>'new_symbol') then raise exception 'Explicit same-security 1:1 no-cash symbol rename required; target collision held';end if;
  return jsonb_build_object('scope','verified_source_alias_projection_only','old_symbol',sym,'new_symbol',m->>'new_symbol','security_id',m->>'old_security_id','quantity',trim_scale(oldq)::text,'raw_mutation',false,'cash_posted',false,'roi','unavailable');
 elsif kind='merger' then
  if coalesce(m->>'new_symbol','')!~'^[A-Z0-9.\-]{1,24}$' or coalesce(m->>'new_security_id','')!~'^[A-Z0-9]{6,24}$' or coalesce(m->>'numerator','')!~'^[1-9][0-9]{0,8}$' or coalesce(m->>'denominator','')!~'^[1-9][0-9]{0,8}$' then raise exception 'Merger security and exact exchange ratio required';end if;
  if m->>'basis_policy'='entire_original_basis_to_successor_security' and m->>'cash_policy'='all_entitlement_retained' and m->>'other_consideration'='none_confirmed' and jsonb_array_length(m->'receipts')=0 and m->>'new_symbol'<>sym and not exists(select 1 from jsonb_array_elements(m->'source_lots') z where z->>'retained' is null or coalesce(z->>'retained','')!~'^\d{1,18}([.]\d{1,18})?$' or (z->>'retained')::numeric*(m->>'denominator')::numeric is distinct from (z->>'quantity')::numeric*(m->>'numerator')::numeric or z->>'cash' is not null) and not exists(select 1 from public.holdings where user_id=u and portfolio_id=p and symbol=m->>'new_symbol') and not exists(select 1 from public.investment_transactions where user_id=u and portfolio_id=p and symbol=m->>'new_symbol') then
   return jsonb_build_object('scope','verified_merger_exchange_source_projection_only','old_symbol',sym,'new_symbol',m->>'new_symbol','entitlement',public.finova_ca_fraction(oldq,(m->>'numerator')::numeric,(m->>'denominator')::numeric),'cash_consideration','0','basis_allocation','entire_original_basis_confirmed','raw_mutation',false,'cash_posted',false,'roi','unavailable');end if;
  return jsonb_build_object('scope','merger_consideration_basis_held','old_symbol',sym,'new_symbol',m->>'new_symbol','entitlement',public.finova_ca_fraction(oldq,(m->>'numerator')::numeric,(m->>'denominator')::numeric),'cash_consideration',null,'basis_allocation',null,'raw_mutation',false,'cash_posted',false,'roi','unavailable');
 else return jsonb_build_object('scope',case when oldq=0 and m->>'termination_status'='confirmed_zero_inventory' then 'verified_zero_inventory_termination_observation' else 'delisting_or_termination_held_no_disposal' end,'quantity',trim_scale(oldq)::text,'cash_consideration',null,'raw_mutation',false,'cash_posted',false,'roi','unavailable');end if;
end$$;
-- Keep immutable source custody identity, reviewed original bytes and full current
-- preimage. A separate non-owner reviewer must compare the same original docs.
create function public.retain_finova_ca_source(p_id uuid,p_owner uuid,p_portfolio uuid,p_account uuid,p_manifest jsonb,p_issuer bytea,p_broker bytea) returns text language plpgsql security definer set search_path='' as $$declare actor uuid:=auth.uid();st jsonb;d text;v jsonb;begin
 if p_id is null or actor is null or actor=p_owner or not coalesce(public.finova_ca_verify_bytes(p_manifest,p_issuer,p_broker),false) then raise exception 'Independent original action and broker bytes required';end if;
 perform pg_advisory_xact_lock(hashtextextended(p_owner::text,0));st:=public.finova_ca_state(p_owner,p_portfolio,p_account,p_manifest->>'symbol');v:=public.finova_ca_validate_manifest(p_owner,p_portfolio,p_account,p_manifest,st);d:=public.finova_ca_hash(jsonb_build_array(p_owner,p_portfolio,p_account,p_manifest,st,v));
 insert into public.finova_ca_source_intake values(p_id,p_owner,p_portfolio,p_account,actor,p_manifest,st,d,clock_timestamp());return d;end$$;
create function public.confirm_finova_ca_source(p_id uuid,p_digest text,p_manifest jsonb,p_issuer bytea,p_broker bytea) returns jsonb language plpgsql security definer set search_path='' as $$declare actor uuid:=auth.uid();x public.finova_ca_source_intake;st jsonb;v jsonb;f jsonb;r public.finova_current_ca_review;p jsonb;begin
 select * into x from public.finova_ca_source_intake where id=p_id;if not found or actor is null or actor in(x.user_id,x.intake_actor) or not public.finova_job_owner(actor) or x.manifest is distinct from p_manifest or x.digest is distinct from p_digest or not coalesce(public.finova_ca_verify_bytes(p_manifest,p_issuer,p_broker),false) then raise exception 'Independent same-byte corporate source review required';end if;
 perform pg_advisory_xact_lock(hashtextextended(x.user_id::text,0));st:=public.finova_ca_state(x.user_id,x.portfolio_id,x.account_id,x.manifest->>'symbol');if st is distinct from x.preimage then raise exception 'Corporate source preimage changed';end if;
 v:=public.finova_ca_validate_manifest(x.user_id,x.portfolio_id,x.account_id,x.manifest,st);if public.finova_ca_hash(jsonb_build_array(x.user_id,x.portfolio_id,x.account_id,x.manifest,st,v))<>x.digest then raise exception 'Source review digest differs';end if;
 if v->>'scope'='current_split_source_candidate' then
  insert into public.finova_current_ca_review(id,user_id,portfolio_id,account_id,symbol,action_date,action_type,numerator,denominator,issuer_hash,broker_hash,reviewer_id,intake_id,source_lots,source_cash_policy,preimage) values(x.id,x.user_id,x.portfolio_id,x.account_id,x.manifest->>'symbol',(x.manifest->>'action_date')::date,x.manifest->>'action_type',(x.manifest->>'numerator')::numeric,(x.manifest->>'denominator')::numeric,x.manifest->>'issuer_sha',x.manifest->>'broker_sha',actor,x.intake_actor,x.manifest->'source_lots',x.manifest->>'cash_policy',st) returning * into r;
  p:=public.finova_ca_result(r,st);for f in select value from jsonb_array_elements(v->'receipts') loop insert into public.finova_ca_receipt_members values((f->>'id')::uuid,x.id,x.user_id,f->>'source_hash',f->>'document_sha',(f->>'ordinal')::int,(f->>'amount')::numeric,f->>'currency',f->'original_row');end loop;
  v:=v||jsonb_build_object('exact_action_result',p,'receipt_recognition',case when jsonb_array_length(v->'receipts')>0 then 'existing_posted_receipt_linked_no_new_cash' else 'no_posted_receipt' end);
 end if;
 insert into public.finova_ca_source_confirmations values(x.id,actor,x.digest,v,clock_timestamp());return v;end$$;
-- exact rational successor uses independently confirmed source-native event order,
-- full reviewed beginning lots and explicit fees. Existing posted rows can be
-- linked; missing book rows remain source-only, never inserted or cash-posted.
create function public.finova_ca_successor_projection(x public.finova_ca_source_intake,confirm public.finova_ca_source_confirmations,m jsonb,st jsonb) returns jsonb language plpgsql stable security definer set search_path='' as $$declare z jsonb:=public.rbr_rat(0,1);lots jsonb:='[]';arr jsonb;f jsonb;t jsonb;lot jsonb;qty jsonb;basis jsonb;oldq jsonb;oldb jsonb;cost jsonb;take jsonb;used jsonb;leftq jsonb;gain jsonb;totalq jsonb:=z;totalb jsonb:=z;realized jsonb:=z;gross numeric;fee numeric;settle numeric;prev_seq int:=0;prev_time text:='';ids text[]:='{}';hashes text[]:='{}';ord text[]:='{}';links jsonb:='[]';posted int:=0;sourceonly int:=0;native text:=x.manifest->>'currency';sym text:=x.manifest->>'symbol';scope text:=confirm.result->>'scope';wq jsonb:=z;wb jsonb:=z;wr jsonb:=z;wu jsonb;opq numeric:=0;opb numeric:=0;oldavg numeric;wac_ok boolean;begin
 if jsonb_typeof(m->'executions') is distinct from 'array' or coalesce(m->>'document_sha','')!~'^[a-f0-9]{64}$' or m->>'currency' is distinct from native or m->>'action_ref' is distinct from x.manifest->>'event_ref' or public.finova_threshold_date(m->>'cutoff') is null or (m->>'cutoff')::date>(now() at time zone 'Asia/Riyadh')::date or coalesce(m->>'complete_scope','')<>'owner_symbol_since_action_to_cutoff' then raise exception 'Exact complete reviewed successor scope required';end if;
 if scope not in('current_split_source_candidate','verified_source_alias_projection_only','verified_merger_exchange_source_projection_only') then return jsonb_build_object('state','unsupported_action_successor_held','raw_mutation',false,'cash_posted',false,'roi','unavailable');end if;
 if scope='current_split_source_candidate' and (confirm.result->'exact_action_result'->>'state' in('unresolved_fraction_or_source','cash_policy_unverified','basis_method_conflict') or confirm.result->'exact_action_result'->>'state'='verified_fraction_preview_only' and confirm.result->>'receipt_recognition'<>'existing_posted_receipt_linked_no_new_cash') then return jsonb_build_object('state','source_entitlement_or_receipt_held','raw_mutation',false,'cash_posted',false,'roi','unavailable');end if;
 if scope in('verified_source_alias_projection_only','verified_merger_exchange_source_projection_only') then sym:=x.manifest->>'new_symbol';end if;
 for f in select value from jsonb_array_elements(x.manifest->'source_lots') order by (value->>'rank')::int loop
  oldq:=public.rbr_decimal(f->>'quantity');opq:=opq+(f->>'quantity')::numeric;opb:=opb+(f->>'quantity')::numeric*(f->>'unit_cost')::numeric;if public.rbr_cmp(oldq,z)=0 then continue;end if;qty:=public.rbr_decimal(f->>'retained');if public.rbr_cmp(qty,z)=0 then continue;end if;
  basis:=public.rbr_op(qty,public.rbr_decimal(f->>'unit_cost'),'*');if scope in('current_split_source_candidate','verified_merger_exchange_source_projection_only') then basis:=public.rbr_op(basis,public.rbr_rat((x.manifest->>'denominator')::numeric,(x.manifest->>'numerator')::numeric),'*');end if;
  lots:=lots||jsonb_build_array(jsonb_build_object('id',f->>'id','q',qty,'b',basis));wq:=public.rbr_op(wq,qty,'+');
 end loop;
 oldavg:=(x.preimage->'holding'->>'avg_cost')::numeric;wac_ok:=oldavg is not null and oldavg*opq=opb;
 if wac_ok then wb:=public.rbr_op(wq,public.rbr_decimal(oldavg::text),'*');if scope in('current_split_source_candidate','verified_merger_exchange_source_projection_only') then wb:=public.rbr_op(wb,public.rbr_rat((x.manifest->>'denominator')::numeric,(x.manifest->>'numerator')::numeric),'*');end if;end if;
 for f in select value from jsonb_array_elements(m->'executions') order by (value->>'sequence')::int loop
  if coalesce(f->>'sequence','')!~'^[1-9][0-9]{0,8}$' or (f->>'sequence')::int<=prev_seq or coalesce(f->>'ordinal','')!~'^[1-9][0-9]{0,8}$' or coalesce(f->>'page','')!~'^[1-9][0-9]{0,8}$' or f->>'unit_phase' is distinct from 'post_action' or f->>'ordinal'=any(ord) or f->>'source_hash' is distinct from public.finova_ca_hash(jsonb_build_array(m->>'document_sha',f-'source_hash')) or f->>'source_hash'=any(hashes) or f->>'symbol' is distinct from sym or f->>'currency' is distinct from native or coalesce(f->>'type','') not in('buy','sell') or public.finova_threshold_date(f->>'date') is null or (f->>'date')::date<(x.manifest->>'action_date')::date or (f->>'date')::date>(m->>'cutoff')::date or coalesce(f->>'time','')!~'^([01][0-9]|2[0-3]):[0-5][0-9]:[0-5][0-9]([.]\d{1,6})?$' or ((f->>'date')||'T'||(f->>'time'))<prev_time or coalesce(f->>'quantity','')!~'^\d{1,18}([.]\d{1,18})?$' or coalesce(f->>'price','')!~'^\d{1,18}([.]\d{1,18})?$' or coalesce(f->>'gross','')!~'^\d{1,18}([.]\d{1,18})?$' or coalesce(f->>'fee','')!~'^\d{1,18}([.]\d{1,18})?$' or coalesce(f->>'settlement','')!~'^\d{1,18}([.]\d{1,18})?$' then raise exception 'Exact ordered native successor source identity/amount required';end if;
  if exists(select 1 from public.finova_ca_receipt_members r where r.source_hash=f->>'source_hash' or (r.document_sha=m->>'document_sha' and r.source_ordinal=(f->>'ordinal')::int) or (f->>'book_id' is not null and r.transaction_id=(f->>'book_id')::uuid)) or exists(select 1 from public.finova_ca_successor_members z where z.source_hash=f->>'source_hash' or (z.document_sha=m->>'document_sha' and z.source_ordinal=(f->>'ordinal')::int)) then raise exception 'Physical source occurrence already claimed';end if;
  prev_seq:=(f->>'sequence')::int;prev_time:=(f->>'date')||'T'||(f->>'time');ord:=array_append(ord,f->>'ordinal');hashes:=array_append(hashes,f->>'source_hash');
  qty:=public.rbr_decimal(f->>'quantity');gross:=(f->>'gross')::numeric;fee:=(f->>'fee')::numeric;settle:=(f->>'settlement')::numeric;
  if public.rbr_cmp(qty,z)<=0 or gross<=0 or settle<=0 or (f->>'quantity')::numeric*(f->>'price')::numeric<>gross or settle<>gross+(case when f->>'type'='buy' then fee else -fee end) then raise exception 'Exact gross, explicit fee and source settlement mismatch';end if;
  if f->>'book_id' is not null then
   if f->>'book_id'=any(ids) or exists(select 1 from public.finova_ca_successor_members where book_id=(f->>'book_id')::uuid or source_hash=f->>'source_hash') then raise exception 'Duplicate source/posting claim';end if;
   select to_jsonb(b) into t from public.investment_transactions b where b.id=(f->>'book_id')::uuid and b.user_id=x.user_id and b.portfolio_id=x.portfolio_id and b.account_id=x.account_id;
   if not found or t->>'symbol' is distinct from sym or t->>'type' is distinct from f->>'type' or t->>'date' is distinct from f->>'date' or t->>'currency' is distinct from native or (t->>'quantity')::numeric is distinct from (f->>'quantity')::numeric or (t->>'price')::numeric is distinct from (f->>'price')::numeric or (t->>'total')::numeric is distinct from settle or (t->>'fees')::numeric is distinct from fee then raise exception 'Existing posted execution identity, currency or settlement differs';end if;
   ids:=array_append(ids,f->>'book_id');posted:=posted+1;
  else t:=null;sourceonly:=sourceonly+1;end if;
  links:=links||jsonb_build_array(jsonb_build_object('source_hash',f->>'source_hash','book_id',f->>'book_id','source_fact',f,'original_book',t));
  basis:=public.rbr_decimal(f->>'settlement');
  if f->>'type'='buy' then lots:=lots||jsonb_build_array(jsonb_build_object('id',f->>'source_hash','q',qty,'b',basis));if wac_ok then wb:=public.rbr_op(wb,basis,'+');end if;wq:=public.rbr_op(wq,qty,'+');
  else if public.rbr_cmp(qty,wq)>0 then raise exception 'Sell exceeds exact successor inventory';end if;if wac_ok then wu:=public.rbr_op(wb,public.rbr_op(qty,wq,'/'),'*');wb:=public.rbr_op(wb,wu,'-');wr:=public.rbr_op(wr,public.rbr_op(basis,wu,'-'),'+');end if;wq:=public.rbr_op(wq,qty,'-');leftq:=qty;cost:=z;arr:='[]';for lot in select value from jsonb_array_elements(lots) loop
   if public.rbr_cmp(leftq,z)=0 then arr:=arr||jsonb_build_array(lot);continue;end if;
   take:=case when public.rbr_cmp(leftq,lot->'q')<0 then leftq else lot->'q' end;used:=public.rbr_op(lot->'b',public.rbr_op(take,lot->'q','/'),'*');cost:=public.rbr_op(cost,used,'+');leftq:=public.rbr_op(leftq,take,'-');
   if public.rbr_cmp(take,lot->'q')<>0 then arr:=arr||jsonb_build_array(jsonb_build_object('id',lot->>'id','q',public.rbr_op(lot->'q',take,'-'),'b',public.rbr_op(lot->'b',used,'-')));end if;
  end loop;if public.rbr_cmp(leftq,z)<>0 then raise exception 'Sell exceeds exact successor inventory';end if;lots:=arr;gain:=public.rbr_op(basis,cost,'-');realized:=public.rbr_op(realized,gain,'+');end if;
 end loop;
 if exists(select 1 from public.investment_transactions b where user_id=x.user_id and portfolio_id=x.portfolio_id and account_id=x.account_id and symbol=sym and type in('buy','sell') and date::date>=(x.manifest->>'action_date')::date and date::date<=(m->>'cutoff')::date and not(b.id::text=any(ids))) then raise exception 'Existing successor execution not covered by reviewed source';end if;
 for lot in select value from jsonb_array_elements(lots) loop totalq:=public.rbr_op(totalq,lot->'q','+');totalb:=public.rbr_op(totalb,lot->'b','+');end loop;
 return jsonb_build_object('state',case when sourceonly>0 then 'exact_rational_source_only_pending_posted_ledger' else 'exact_rational_existing_posted_scope_review' end,'symbol',sym,'native_currency',native,'source_cutoff',m->>'cutoff','open_quantity',totalq,'open_fifo_basis',totalb,'fifo_average',case when public.rbr_cmp(totalq,z)=0 then null else public.rbr_op(totalb,totalq,'/') end,'successor_realized_net_of_explicit_fees',realized,'weighted_average_basis',case when wac_ok then wb else null end,'weighted_average_cost',case when wac_ok and public.rbr_cmp(wq,z)>0 then public.rbr_op(wb,wq,'/') else null end,'weighted_average_successor_realized',case when wac_ok then wr else null end,'wac_source_status',case when wac_ok then 'opening_lot_basis_and_recorded_wac_agree' else 'independent_opening_wac_held' end,'lots',lots,'posted_count',posted,'source_only_count',sourceonly,'members',links,'raw_mutation',false,'cash_posted',false,'roi','unavailable');
end$$;
create function public.finova_ca_successor_state(x public.finova_ca_source_intake) returns jsonb language sql stable security definer set search_path='' as $$select jsonb_build_object('original',public.finova_ca_state(x.user_id,x.portfolio_id,x.account_id,x.manifest->>'symbol'),'target',case when x.manifest->>'new_symbol' is not null then public.finova_ca_state(x.user_id,x.portfolio_id,x.account_id,x.manifest->>'new_symbol') else null end)$$;
create function public.retain_finova_ca_successor(p_id uuid,p_action uuid,p_manifest jsonb,p_document bytea) returns text language plpgsql security definer set search_path='' as $$declare actor uuid:=auth.uid();x public.finova_ca_source_intake;c public.finova_ca_source_confirmations;st jsonb;v jsonb;d text;begin
 select * into x from public.finova_ca_source_intake where id=p_action;select * into c from public.finova_ca_source_confirmations where intake_id=p_action;
 if p_id is null or x.id is null or c.intake_id is null or actor is null or actor=x.user_id or p_document is null or octet_length(p_document) not between 1 and 20000000 or encode(sha256(p_document),'hex') is distinct from p_manifest->>'document_sha' then raise exception 'Independent confirmed action and original successor document required';end if;
 perform pg_advisory_xact_lock(hashtextextended(x.user_id::text,0));st:=public.finova_ca_successor_state(x);
 if exists(select 1 from public.finova_current_ca_commit j join public.finova_current_ca_reversal k on k.commit_id=j.id where j.review_id=x.id) then raise exception 'Original action reversed; no successor claim';end if;
 v:=public.finova_ca_successor_projection(x,c,p_manifest,st);d:=public.finova_ca_hash(jsonb_build_array(p_action,p_manifest,st,v));insert into public.finova_ca_successor_intake values(p_id,x.user_id,p_action,actor,p_manifest,st,d,v,clock_timestamp());return d;end$$;
create function public.confirm_finova_ca_successor(p_id uuid,p_digest text,p_manifest jsonb,p_document bytea) returns jsonb language plpgsql security definer set search_path='' as $$declare actor uuid:=auth.uid();s public.finova_ca_successor_intake;x public.finova_ca_source_intake;c public.finova_ca_source_confirmations;v jsonb;st jsonb;l jsonb;begin
 select * into s from public.finova_ca_successor_intake where id=p_id;if not found or actor is null or actor in(s.user_id,s.intake_actor) or not public.finova_job_owner(actor) or p_digest is distinct from s.digest or p_manifest is distinct from s.manifest or p_document is null or encode(sha256(p_document),'hex') is distinct from p_manifest->>'document_sha' then raise exception 'Independent same original successor review required';end if;
 select * into x from public.finova_ca_source_intake where id=s.action_intake_id;select * into c from public.finova_ca_source_confirmations where intake_id=x.id;
 perform pg_advisory_xact_lock(hashtextextended(x.user_id::text,0));st:=public.finova_ca_successor_state(x);if st is distinct from s.preimage or exists(select 1 from public.finova_current_ca_commit j join public.finova_current_ca_reversal k on k.commit_id=j.id where j.review_id=x.id) then raise exception 'Action/successor scope stale';end if;
 v:=public.finova_ca_successor_projection(x,c,p_manifest,st);if v is distinct from s.projection or public.finova_ca_hash(jsonb_build_array(x.id,p_manifest,st,v))<>s.digest then raise exception 'Successor digest differs';end if;
 insert into public.finova_ca_successor_confirmations values(s.id,actor,s.digest,clock_timestamp());for l in select value from jsonb_array_elements(coalesce(v->'members','[]')) loop insert into public.finova_ca_successor_members values(s.id,l->>'source_hash',s.manifest->>'document_sha',(l->'source_fact'->>'ordinal')::int,(l->>'book_id')::uuid,l->'source_fact',l->'original_book');end loop;return v;end$$;
create function public.read_my_finova_ca_source_successors() returns jsonb language plpgsql stable security definer set search_path='' as $$declare u uuid:=public.finova_ca_owner();x record;v jsonb;outv jsonb:='[]';s record;st jsonb;stale boolean;begin
 for x in select a.*,c.result from public.finova_ca_source_intake a join public.finova_ca_source_confirmations c on c.intake_id=a.id where a.user_id=u order by a.created_at loop
  st:=public.finova_ca_state(u,x.portfolio_id,x.account_id,x.manifest->>'symbol');
  stale:=exists(select 1 from public.finova_ca_receipt_members rm left join public.investment_transactions t on t.id=rm.transaction_id where rm.intake_id=x.id and to_jsonb(t) is distinct from rm.original_row);
  v:=jsonb_build_object('id',x.id,'symbol',x.manifest->>'symbol','action_type',x.manifest->>'action_type','action_date',x.manifest->>'action_date','scope',case when stale then jsonb_build_object('scope','receipt_source_stale_held') else x.result-'receipts' end,'original_source_is_current',st=x.preimage,'receipt_accounting','existing_native_cash_source_not_a_new_capital_deposit_legacy_capital_held','receipt_count',(select count(*) from public.finova_ca_receipt_members where intake_id=x.id),'raw_mutation',false,'cash_posted',false,'roi','unavailable');
  select a.preimage,a.projection,a.id into s from public.finova_ca_successor_intake a join public.finova_ca_successor_confirmations c on c.intake_id=a.id where a.action_intake_id=x.id;
  if found then
   if s.preimage is distinct from public.finova_ca_successor_state((select a from public.finova_ca_source_intake a where a.id=x.id)) or stale or exists(select 1 from public.finova_current_ca_commit j join public.finova_current_ca_reversal k on k.commit_id=j.id where j.review_id=x.id) or exists(select 1 from public.finova_ca_successor_members m left join public.investment_transactions b on b.id=m.book_id where m.intake_id=s.id and m.book_id is not null and to_jsonb(b) is distinct from m.original_book) then v:=v||jsonb_build_object('successor',jsonb_build_object('state','successor_scope_stale_held','roi','unavailable'));else v:=v||jsonb_build_object('successor',s.projection-'members');end if;
  end if;outv:=outv||jsonb_build_array(v);
 end loop;return outv;end$$;
-- Exact posted receipt and execution source identity remains immutable.
create function public.finova_ca_posted_source_guard() returns trigger language plpgsql security definer set search_path='' as $$begin
 if exists(select 1 from public.finova_ca_receipt_members where transaction_id=old.id) or exists(select 1 from public.finova_ca_successor_members where book_id=old.id) then raise exception 'Reviewed corporate posted source immutable: explicit source supersession required';end if;
 if tg_op='DELETE' then return old;else return new;end if;end$$;
create trigger finova_ca_posted_source_guard before update or delete on public.investment_transactions for each row execute function public.finova_ca_posted_source_guard();
-- Do not trust direct source assertion to issue an owner financial change.
revoke all on function public.finova_ca_hash(jsonb),public.finova_ca_verify_bytes(jsonb,bytea,bytea),public.finova_ca_receipts(uuid,uuid,uuid,jsonb,jsonb),public.finova_ca_validate_manifest(uuid,uuid,uuid,jsonb,jsonb),public.retain_finova_ca_source(uuid,uuid,uuid,uuid,jsonb,bytea,bytea),public.confirm_finova_ca_source(uuid,text,jsonb,bytea,bytea),public.finova_ca_successor_state(public.finova_ca_source_intake),public.finova_ca_successor_projection(public.finova_ca_source_intake,public.finova_ca_source_confirmations,jsonb,jsonb),public.retain_finova_ca_successor(uuid,uuid,jsonb,bytea),public.confirm_finova_ca_successor(uuid,text,jsonb,bytea),public.read_my_finova_ca_source_successors(),public.finova_ca_posted_source_guard() from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.retain_finova_ca_source(uuid,uuid,uuid,uuid,jsonb,bytea,bytea),public.retain_finova_ca_successor(uuid,uuid,jsonb,bytea) to finova_source_custodian;
grant execute on function public.confirm_finova_ca_source(uuid,text,jsonb,bytea,bytea),public.confirm_finova_ca_successor(uuid,text,jsonb,bytea) to finova_source_reviewer;
grant execute on function public.read_my_finova_ca_source_successors() to authenticated;


-- 013 finova_ca_fraction_realized_authority
-- TEST ONLY. Independent cumulative realized-source and cash offset review.
-- No cash, cache, holding, event or lot mutation; candidate is not activation.
create table public.finova_ca_fraction_authority(
 id uuid primary key, action_id uuid not null references public.finova_ca_source_confirmations(intake_id),
 user_id uuid not null references auth.users(id), custodian uuid not null references auth.users(id),
 manifest jsonb not null, preimage jsonb not null, projection jsonb not null, digest text not null unique,
 check(user_id<>custodian));
create unique index finova_ca_fraction_document_once on public.finova_ca_fraction_authority(action_id,(manifest->>'document_sha'));
create table public.finova_ca_fraction_authority_confirmations(
 authority_id uuid primary key references public.finova_ca_fraction_authority(id),
 reviewer uuid not null references auth.users(id), digest text not null);
create table public.finova_ca_fraction_offset_members(
 authority_id uuid not null references public.finova_ca_fraction_authority_confirmations(authority_id),
 receipt_id uuid not null unique references public.finova_ca_receipt_members(transaction_id),
 offset_id uuid primary key references public.investment_transactions(id),
 document_sha text not null, ordinal int not null, source_hash text not null unique, original_row jsonb not null,
 unique(document_sha,ordinal));
do $$declare t text;begin foreach t in array array['finova_ca_fraction_authority','finova_ca_fraction_authority_confirmations','finova_ca_fraction_offset_members'] loop
 execute format('alter table public.%I enable row level security',t);
 execute format('revoke all on public.%I from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer',t);
 execute format('create trigger immutable_authority before update or delete on public.%I for each row execute function public.finova_ca_immutable()',t);
 end loop;end$$;
create function public.finova_ca_fraction_authority_projection(action uuid,m jsonb,st jsonb) returns jsonb
language plpgsql stable security definer set search_path='' as $$
declare x public.finova_ca_source_intake; c public.finova_ca_source_confirmations; r public.finova_ca_receipt_members;
 p jsonb; f jsonb; prior jsonb; total jsonb; gain jsonb; raw jsonb; z jsonb:='[]'; offsets jsonb:='[]';
 h text; oid uuid; finite text; basis text; match_cache boolean; seen text[]:='{}'; ords text[]:='{}'; num_receipt int:=0;
begin
 select * into x from public.finova_ca_source_intake where id=action;
 select * into c from public.finova_ca_source_confirmations where intake_id=action;
 p:=c.result->'exact_action_result';
 if x.id is null or c.intake_id is null or p->>'state'<>'verified_fraction_preview_only'
 or c.result->>'receipt_recognition'<>'existing_posted_receipt_linked_no_new_cash'
 or m->>'action_ref' is distinct from x.manifest->>'event_ref'
 or m->>'currency' is distinct from x.manifest->>'currency'
 or m->>'symbol' is distinct from x.manifest->>'symbol'
 or coalesce(m->>'document_sha','')!~'^[0-9a-f]{64}$'
 or m->>'document_sha' in (x.manifest->>'issuer_sha',x.manifest->>'broker_sha')
 or ((st->'holding')-'updated_at') is distinct from ((x.preimage->'holding')-'updated_at')
 or st->'lots' is distinct from x.preimage->'lots' or st->'events' is distinct from x.preimage->'events'
 then raise exception 'Exact independently reviewed fraction scope required';end if;
 -- Broker-native all-time cumulative summary before effective date, not a cache
 -- amount or successor-only realized subtotal. Source review must be independent.
 f:=m->'prior_realized';
 if f->>'coverage' is distinct from 'cumulative_fifo_since_inception'
 or f->>'cutoff' is distinct from ((x.manifest->>'action_date')::date-1)::text
 or f->>'currency' is distinct from x.manifest->>'currency'
 or coalesce(f->>'amount','')!~'^-?[0-9]{1,18}([.][0-9]{1,18})?$'
 or coalesce(f->>'ordinal','')!~'^[1-9][0-9]{0,8}$' or coalesce(f->>'page','')!~'^[1-9][0-9]{0,8}$'
 or f->>'source_hash' is distinct from public.finova_ca_hash(jsonb_build_array(m->>'document_sha',f-'source_hash'))
 then raise exception 'Independent cumulative native prior cutoff/basis required';end if;
 prior:=public.rbr_decimal(f->>'amount'); ords:=array_append(ords,f->>'ordinal');
 gain:=public.rbr_rat((p->'realized'->>'numerator')::numeric,(p->'realized'->>'denominator')::numeric);
 total:=public.rbr_op(prior,gain,'+');
 match_cache:=coalesce(public.rbr_cmp(prior,public.rbr_decimal(st->'holding'->>'realized_pnl'))=0,false);
 finite:=case when (total->>'n')::numeric=0 then '0' when (total->>'n')::numeric<0 then '-'||public.finova_ca_finite(1,abs((total->>'n')::numeric),(total->>'d')::numeric,18) else public.finova_ca_finite(1,(total->>'n')::numeric,(total->>'d')::numeric,18) end;
 for r in select * from public.finova_ca_receipt_members where intake_id=action order by transaction_id loop
  num_receipt:=num_receipt+1;
  select to_jsonb(t) into raw from public.investment_transactions t where t.id=r.transaction_id;
  if raw is distinct from r.original_row then raise exception 'Confirmed native receipt changed';end if;
  z:=z||jsonb_build_array(r.transaction_id);
 end loop;
 if num_receipt=0 then raise exception 'Native receipt membership required';end if;
 -- A positive original receipt and a separately posted withdrawal in same
 -- native currency. Source physical record must name original receipt/hash.
 for f in select value from jsonb_array_elements(coalesce(m->'offsets','[]')) loop
  select * into r from public.finova_ca_receipt_members where intake_id=action and transaction_id=(f->>'receipt_id')::uuid;
  oid:=(f->>'offset_id')::uuid;
  select to_jsonb(t) into raw from public.investment_transactions t where t.id=oid and t.user_id=x.user_id and t.portfolio_id=x.portfolio_id and t.account_id=x.account_id;
  if r.transaction_id is null or raw is null or oid=r.transaction_id or r.transaction_id::text=any(seen)
  or f->>'receipt_source_hash' is distinct from r.source_hash
  or coalesce(f->>'ordinal','')!~'^[1-9][0-9]{0,8}$' or f->>'ordinal'=any(ords) or coalesce(f->>'page','')!~'^[1-9][0-9]{0,8}$'
  or f->>'source_hash' is distinct from public.finova_ca_hash(jsonb_build_array(m->>'document_sha',f-'source_hash'))
  or f->>'currency' is distinct from r.currency or raw->>'currency' is distinct from r.currency
  or (f->>'amount')::numeric is distinct from r.amount or (raw->>'total')::numeric is distinct from r.amount
  or raw->>'symbol' is distinct from x.manifest->>'symbol' or raw->>'type' is distinct from 'withdrawal'
  or raw->>'idempotency_key' is distinct from f->>'idempotency_key' or coalesce(raw->>'idempotency_key','')!~'^reverse-split-fraction\\|'
  or raw->>'date' is distinct from f->>'posting_date' or (raw->>'date')::date<=(r.original_row->>'date')::date
  or (raw->>'quantity')::numeric is distinct from 0 or (raw->>'price')::numeric is distinct from 0 or (raw->>'fees')::numeric is distinct from 0
  or coalesce(raw->>'linked_cash_account_id','')<>'' or coalesce(raw->>'historical_transfer_restoration_id','')<>'' or coalesce(raw->>'historical_dividend_restoration_id','')<>''
  or exists(select 1 from public.finova_ca_fraction_offset_members q where q.offset_id=oid or q.receipt_id=r.transaction_id or q.source_hash=f->>'source_hash' or (q.document_sha=m->>'document_sha' and q.ordinal=(f->>'ordinal')::int))
  or exists(select 1 from jsonb_array_elements(offsets) q where q->>'offset_id'=oid::text)
  or exists(select 1 from public.finova_ca_receipt_members q where q.transaction_id=oid or q.source_hash=f->>'source_hash' or (q.document_sha=m->>'document_sha' and q.source_ordinal=(f->>'ordinal')::int))
  or exists(select 1 from public.finova_ca_successor_members q where q.book_id=oid or q.source_hash=f->>'source_hash' or (q.document_sha=m->>'document_sha' and q.source_ordinal=(f->>'ordinal')::int))
  then raise exception 'Exact original receipt-linked native offset required';end if;
  seen:=array_append(seen,r.transaction_id::text);ords:=array_append(ords,f->>'ordinal');
  offsets:=offsets||jsonb_build_array(f||jsonb_build_object('original_row',raw));
 end loop;
 if exists(select 1 from jsonb_array_elements(st->'trades') t where t->>'type' in('buy','sell') and (t->>'date')::date >= (x.manifest->>'action_date')::date)
 or (select coalesce(jsonb_agg(t order by t->>'id'),'[]'::jsonb) from jsonb_array_elements(st->'trades') t where not exists(select 1 from jsonb_array_elements(offsets) o where o->>'offset_id'=t->>'id')) is distinct from x.preimage->'trades' then
  raise exception 'Later trade requires independently reviewed successor replay';end if;
 return jsonb_build_object('state',case when cardinality(seen)>0 then 'offset_source_linked_corporate_cancellation_held' when not match_cache then 'prior_cache_mismatch_held' when (st->'holding'->>'avg_cost')::numeric*(st->'holding'->>'quantity')::numeric is distinct from (select sum((l->>'quantity_remaining')::numeric*(l->>'cost_per_share')::numeric) from jsonb_array_elements(st->'lots') l) or st->'holding'->>'unrealized_pnl' is not null then 'basis_or_mark_held' when finite is null or p->>'avg_finite' is null or exists(select 1 from jsonb_array_elements(p->'lots') q where q->>'finite_qty' is null or q->>'finite_unit' is null) then 'exact_rational_cache_held' else 'finite_cumulative_candidate_not_applied' end,
 'prior_cumulative_realized',prior,'incremental_fraction_realized',gain,'candidate_cumulative_realized',total,'finite_realized_candidate',finite,
 'prior_cache_matches_source',match_cache,'receipt_ids',z,'offset_members',offsets,
 'offset_complete',cardinality(seen)=num_receipt,'posted_cash_mutation',false,'cache_mutation',false,'corporate_reversal_applied',false,'roi','unavailable');
end$$;
create function public.retain_finova_ca_fraction_authority(p_id uuid,p_action uuid,p_manifest jsonb,p_doc bytea) returns text
language plpgsql security definer set search_path='' as $$declare x public.finova_ca_source_intake;st jsonb;proj jsonb;d text; actor uuid:=auth.uid();begin
 select * into x from public.finova_ca_source_intake where id=p_action;
 if x.id is null or actor is null or actor=x.user_id or p_id is null or not coalesce(octet_length(p_doc) between 1 and 20000000 and encode(sha256(p_doc),'hex')=p_manifest->>'document_sha',false) then raise exception 'Independent original cumulative/offset bytes required';end if;
 perform pg_advisory_xact_lock(hashtextextended(x.user_id::text,0));
 st:=public.finova_ca_state(x.user_id,x.portfolio_id,x.account_id,x.manifest->>'symbol');proj:=public.finova_ca_fraction_authority_projection(p_action,p_manifest,st);
 d:=public.finova_ca_hash(jsonb_build_array(p_action,p_manifest,st,proj));
 insert into public.finova_ca_fraction_authority values(p_id,p_action,x.user_id,actor,p_manifest,st,proj,d);return d;end$$;
create function public.confirm_finova_ca_fraction_authority(p_id uuid,p_digest text,p_manifest jsonb,p_doc bytea) returns jsonb
language plpgsql security definer set search_path='' as $$declare a public.finova_ca_fraction_authority;x public.finova_ca_source_intake;st jsonb;proj jsonb;f jsonb; actor uuid:=auth.uid();begin
 select * into a from public.finova_ca_fraction_authority where id=p_id;
 if a.id is null or actor is null or actor in(a.user_id,a.custodian) or not public.finova_job_owner(actor)
 or a.digest is distinct from p_digest or a.manifest is distinct from p_manifest
 or not coalesce(octet_length(p_doc) between 1 and 20000000 and encode(sha256(p_doc),'hex')=p_manifest->>'document_sha',false) then raise exception 'Independent same-byte cumulative/offset review required';end if;
 select * into x from public.finova_ca_source_intake where id=a.action_id;
 perform pg_advisory_xact_lock(hashtextextended(a.user_id::text,0));
 st:=public.finova_ca_state(a.user_id,x.portfolio_id,x.account_id,x.manifest->>'symbol');
 if exists(select 1 from public.finova_ca_fraction_authority_confirmations q where q.authority_id=a.id) then
  if st is distinct from a.preimage then raise exception 'Cumulative/offset review stale';end if;return a.projection||jsonb_build_object('idempotent',true);end if;
 proj:=public.finova_ca_fraction_authority_projection(a.action_id,p_manifest,st);
 if st is distinct from a.preimage or proj is distinct from a.projection or public.finova_ca_hash(jsonb_build_array(a.action_id,p_manifest,st,proj)) is distinct from p_digest then raise exception 'Cumulative/offset review stale';end if;
 insert into public.finova_ca_fraction_authority_confirmations values(a.id,actor,a.digest);
 for f in select value from jsonb_array_elements(proj->'offset_members') loop
 insert into public.finova_ca_fraction_offset_members values(a.id,(f->>'receipt_id')::uuid,(f->>'offset_id')::uuid,p_manifest->>'document_sha',(f->>'ordinal')::int,f->>'source_hash',f->'original_row');
 end loop;return proj;end$$;
create function public.read_my_finova_ca_fraction_authorities() returns jsonb
language plpgsql stable security definer set search_path='' as $$declare u uuid:=public.finova_ca_owner();a record;st jsonb;outv jsonb:='[]';begin
 for a in select f.*,x.portfolio_id,x.account_id,x.manifest->>'symbol' symbol from public.finova_ca_fraction_authority f join public.finova_ca_fraction_authority_confirmations c on c.authority_id=f.id join public.finova_ca_source_intake x on x.id=f.action_id where f.user_id=u order by f.id loop
 st:=public.finova_ca_state(u,a.portfolio_id,a.account_id,a.symbol);
 outv:=outv||jsonb_build_array(case when st is distinct from a.preimage then jsonb_build_object('authority_id',a.id,'state','stale_source_held','cache_mutation',false,'roi','unavailable') else (a.projection-'offset_members')||jsonb_build_object('authority_id',a.id,'action_id',a.action_id,'symbol',a.symbol,'native_currency',a.manifest->>'currency','prior_cutoff',a.manifest->'prior_realized'->>'cutoff','prior_page',a.manifest->'prior_realized'->>'page','prior_ordinal',a.manifest->'prior_realized'->>'ordinal','document_sha',a.manifest->>'document_sha','receipt_count',jsonb_array_length(a.projection->'receipt_ids'),'offset_count',jsonb_array_length(a.projection->'offset_members'),'offset_proof',(select coalesce(jsonb_agg(jsonb_build_object('amount',f->>'amount','currency',f->>'currency','posting_date',f->>'posting_date','page',f->>'page','ordinal',f->>'ordinal') order by (f->>'ordinal')::int),'[]'::jsonb) from jsonb_array_elements(a.projection->'offset_members') f)) end);
 end loop;return outv;end$$;
revoke all on function public.finova_ca_fraction_authority_projection(uuid,jsonb,jsonb),public.retain_finova_ca_fraction_authority(uuid,uuid,jsonb,bytea),public.confirm_finova_ca_fraction_authority(uuid,text,jsonb,bytea),public.read_my_finova_ca_fraction_authorities() from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.retain_finova_ca_fraction_authority(uuid,uuid,jsonb,bytea) to finova_source_custodian;
grant execute on function public.confirm_finova_ca_fraction_authority(uuid,text,jsonb,bytea) to finova_source_reviewer;
grant execute on function public.read_my_finova_ca_fraction_authorities() to authenticated;

create function public.finova_ca_offset_cross_claim_guard() returns trigger language plpgsql security definer set search_path='' as $$declare j jsonb:=to_jsonb(new);begin
 if exists(select 1 from public.finova_ca_fraction_offset_members q where q.offset_id=coalesce(j->>'transaction_id',j->>'book_id')::uuid or q.source_hash=j->>'source_hash' or (q.document_sha=j->>'document_sha' and q.ordinal=(j->>'source_ordinal')::int)) then raise exception 'Native corporate offset source already reviewed';end if;return new;end$$;
create trigger offset_receipt_cross_claim before insert on public.finova_ca_receipt_members for each row execute function public.finova_ca_offset_cross_claim_guard();
create trigger offset_successor_cross_claim before insert on public.finova_ca_successor_members for each row execute function public.finova_ca_offset_cross_claim_guard();
revoke all on function public.finova_ca_offset_cross_claim_guard() from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;


-- 014 finova_ca_source_integrity_gate
-- TEST ONLY. Close legacy direct corporate split/bonus/fraction mutations before
-- any current exact event exists. Existing historical events are preserved.
create function public.finova_ca_split_event_gate() returns trigger
language plpgsql security definer set search_path='' as $$
declare row_ jsonb;u uuid;p uuid;s text;old_ jsonb;new_ jsonb;
begin
 old_:=case when tg_op='INSERT' then null else to_jsonb(old) end;
 new_:=case when tg_op='DELETE' then null else to_jsonb(new) end;
 foreach row_ in array array[old_,new_] loop
  if row_ is null or row_->>'action_type' not in('stock_split','reverse_stock_split','stock_dividend','cash_in_lieu') then continue;end if;
  u:=(row_->>'user_id')::uuid;p:=(row_->>'portfolio_id')::uuid;s:=row_->>'symbol';
  if not exists(select 1 from public.finova_current_ca_write_gate g where g.txid=txid_current() and g.user_id=u and g.portfolio_id=p and g.symbol=s) then
   raise exception 'Split/bonus/fraction event requires independent exact source and guarded atomic apply or reversal';
  end if;
 end loop;
 if tg_op='DELETE' then return old;else return new;end if;
end$$;
revoke all on function public.finova_ca_split_event_gate() from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create trigger finova_ca_pre_review_split_event_gate before insert or update or delete on public.corporate_action_events
 for each row execute function public.finova_ca_split_event_gate();
-- A per-lot allocation is a distinct source-bound fact, not an arbitrary hash.
-- Source intake requires separately verified receipt bytes and physical ordinal,
-- and exact aggregate native posted receipt already present in ledger. Both
-- source receipt and allocation hashes are retained, no cash posting or FX.
create function public.finova_ca_fraction_allocation_hash(broker_sha text,receipt_hash text,lot_id text,lot_ordinal text,cash text,retained text)
returns text language sql immutable strict set search_path='' as $$
 select public.finova_ca_hash(jsonb_build_array(broker_sha,receipt_hash,lot_id,lot_ordinal,cash,retained))
$$;
revoke all on function public.finova_ca_fraction_allocation_hash(text,text,text,text,text,text) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.finova_ca_validate_fraction_allocations() returns trigger
language plpgsql security definer set search_path='' as $$
declare m jsonb:=new.manifest;lot jsonb;receipt jsonb;seen text[]:='{}';seen_ord text[]:='{}';h text;
begin
 if m->>'action_type' not in('stock_split','reverse_stock_split','stock_dividend') then return new;end if;
 if m->>'cash_policy'='all_entitlement_retained' and (jsonb_array_length(m->'receipts')<>0 or exists(select 1 from jsonb_array_elements(m->'source_lots') l where l->>'cash' is not null or l->>'receipt_id' is not null or l->>'receipt_hash' is not null)) then
  raise exception 'No-cash entitlement cannot carry receipt evidence';
 end if;
 if m->>'cash_policy'<>'explicit_fractional_disposition' then return new;end if;
 for receipt in select value from jsonb_array_elements(m->'receipts') loop
  if receipt->>'ordinal'=any(seen_ord) or exists(select 1 from jsonb_array_elements(m->'source_lots') l where l->>'ordinal'=receipt->>'ordinal') then raise exception 'Distinct physical receipt versus lot source occurrence required';end if;
  seen_ord:=array_append(seen_ord,receipt->>'ordinal');
 end loop;
 for lot in select value from jsonb_array_elements(m->'source_lots') loop
  if lot->>'retained' is null then raise exception 'Explicit fractional disposition requires exact retained units';end if;
  if (lot->>'retained')::numeric*(m->>'denominator')::numeric=(lot->>'quantity')::numeric*(m->>'numerator')::numeric then
   if lot->>'cash' is not null or lot->>'receipt_id' is not null or lot->>'receipt_hash' is not null then raise exception 'Receipt without fractional disposal';end if;
   continue;
  end if;
  if (lot->>'retained')::numeric<0 or (lot->>'retained')::numeric*(m->>'denominator')::numeric>(lot->>'quantity')::numeric*(m->>'numerator')::numeric or lot->>'cash' is null or lot->>'receipt_id' is null then raise exception 'Exact native fractional disposal and allocation required';end if;
  select value into receipt from jsonb_array_elements(m->'receipts') where value->>'id'=lot->>'receipt_id';
  if not found then raise exception 'Original native receipt allocation absent';end if;
  h:=public.finova_ca_fraction_allocation_hash(m->>'broker_sha',receipt->>'source_hash',lot->>'id',lot->>'ordinal',lot->>'cash',lot->>'retained');
  if h is null or lot->>'receipt_hash' is distinct from h or h=any(seen) then raise exception 'Exact unique fraction allocation hash differs';end if;
  seen:=array_append(seen,h);
 end loop;
 return new;
end$$;
revoke all on function public.finova_ca_validate_fraction_allocations() from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create trigger finova_ca_bind_fraction_allocation before insert on public.finova_ca_source_intake
 for each row execute function public.finova_ca_validate_fraction_allocations();


-- 015 recovered_exceptional_movement_cases
-- TEST ONLY. Review-only exceptional movement lifecycle: neither an additional
-- financial event nor an accounting asset/expense reclassification. Existing
-- verified transaction and source identities are consumed once for memo progress.
create table public.exceptional_movement_cases(id uuid primary key,user_id uuid not null references auth.users(id),kind text not null check(kind in('third_party','merchant_refund','insurance_refundable','security_deposit','lending','charge_dispute')),label text not null check(length(trim(label)) between 1 and 140),memo text not null check(length(memo)<=2000),settlement_unknown boolean not null,unique(id,user_id));
create table public.exceptional_movement_evidence(id uuid primary key,user_id uuid not null,case_id uuid not null,kind text not null check(kind in('outlay','return','noncash_offset','forfeit','cash_reversal','unlinked_receipt','own_share')),amount_minor bigint not null check(amount_minor>0),source_date date not null,source_hash text not null check(source_hash~'^[a-f0-9]{64}$'),document_sha text not null check(document_sha~'^[a-f0-9]{64}$'),ordinal text not null check(length(ordinal) between 1 and 80),label text not null check(length(label) between 1 and 300),transaction_id uuid references public.transactions(id),reverses_id uuid references public.exceptional_movement_evidence(id),source_basis text not null check(source_basis in('reviewed_original_source','owner_verified_existing_book')),source_snapshot jsonb,foreign key(case_id,user_id) references public.exceptional_movement_cases(id,user_id),unique(user_id,document_sha,ordinal),unique(user_id,source_hash),unique(transaction_id),check((kind='cash_reversal')=(reverses_id is not null)),check((source_basis='owner_verified_existing_book')=(transaction_id is not null)));
create table public.exceptional_movement_evidence_voids(id uuid primary key references public.exceptional_movement_evidence(id),user_id uuid not null,reason text not null check(length(trim(reason)) between 1 and 300),created_at timestamptz not null default now());
create table public.exceptional_movement_reviews(id uuid primary key,user_id uuid not null references auth.users(id),intake_actor uuid not null references auth.users(id),plan jsonb not null,digest text not null,check(user_id<>intake_actor));
create table public.exceptional_movement_confirmations(id uuid primary key references public.exceptional_movement_reviews(id),reviewer_actor uuid not null references auth.users(id),digest text not null);
create table public.exceptional_movement_commits(id uuid primary key references public.exceptional_movement_reviews(id),user_id uuid not null references auth.users(id),digest text not null);
create function public.deny_exception_movement_mutation() returns trigger language plpgsql set search_path='' as $$begin raise exception 'Immutable exceptional movement evidence';end$$;
do $$declare t text;begin foreach t in array array['exceptional_movement_cases','exceptional_movement_evidence','exceptional_movement_evidence_voids','exceptional_movement_reviews','exceptional_movement_confirmations','exceptional_movement_commits'] loop execute format('alter table public.%I enable row level security',t);execute format('revoke all on public.%I from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer',t);execute format('create trigger immutable_exceptional before update or delete on public.%I for each row execute function public.deny_exception_movement_mutation()',t);end loop;end$$;
create function public.exception_owner(u uuid) returns boolean language sql stable security definer set search_path='' as $$select u is not null and exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin')$$;
revoke all on function public.exception_owner(uuid) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.exception_case_create(p_id uuid,p_kind text,p_label text,p_memo text,p_unknown boolean) returns jsonb language plpgsql security definer set search_path='' as $$declare u uuid:=auth.uid();r public.exceptional_movement_cases%rowtype;begin if not public.exception_owner(u) or p_id is null or p_unknown is null then raise exception 'Approved owner case required';end if;insert into public.exceptional_movement_cases values(p_id,u,p_kind,trim(p_label),trim(p_memo),p_unknown) on conflict(id) do nothing;select * into r from public.exceptional_movement_cases where id=p_id and user_id=u;if not found or r.kind<>p_kind or r.label<>trim(p_label) or r.memo<>trim(p_memo) or r.settlement_unknown<>p_unknown then raise exception 'Case identity conflict';end if;return jsonb_build_object('case_id',p_id,'financial_posting',false);end$$;
revoke all on function public.exception_case_create(uuid,text,text,text,boolean) from public,anon,service_role,finova_source_custodian,finova_source_reviewer;grant execute on function public.exception_case_create(uuid,text,text,text,boolean) to authenticated;
create function public.exception_event_valid(u uuid,c uuid,k text,n bigint,dt date,rev uuid) returns void language plpgsql stable security definer set search_path='' as $$declare r public.exceptional_movement_evidence%rowtype;ct text;begin
 select kind into ct from public.exceptional_movement_cases where id=c and user_id=u;
 if not found or n<=0 or dt is null or k not in('outlay','return','noncash_offset','forfeit','cash_reversal','unlinked_receipt','own_share') then raise exception 'Exact owner movement required';end if;
 if k in('unlinked_receipt','own_share','noncash_offset') and ct<>'third_party' then raise exception 'Specific third-party evidence kind required';end if;
 if k='forfeit' and ct not in('insurance_refundable','security_deposit','charge_dispute') then raise exception 'Loss/forfeit type requires contract or dispute evidence';end if;
 if k in('return','noncash_offset','forfeit') and not exists(select 1 from public.exceptional_movement_evidence e where e.case_id=c and e.user_id=u and e.kind='outlay' and e.source_date<=dt and not exists(select 1 from public.exceptional_movement_evidence_voids v where v.id=e.id)) then raise exception 'Unique evidenced original outlay required';end if;
 if k='cash_reversal' then select * into r from public.exceptional_movement_evidence where id=rev and case_id=c and user_id=u and kind='return' and amount_minor>=n and source_date<=dt;if not found or exists(select 1 from public.exceptional_movement_evidence_voids where id=rev) or n+(select coalesce(sum(e.amount_minor),0) from public.exceptional_movement_evidence e where e.reverses_id=rev and not exists(select 1 from public.exceptional_movement_evidence_voids v where v.id=e.id))>r.amount_minor then raise exception 'Exact prior receipt and remaining reversal capacity required';end if;elsif rev is not null then raise exception 'No implicit reversal';end if;
end$$;
revoke all on function public.exception_event_valid(uuid,uuid,text,bigint,date,uuid) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.exception_link_booked(p_id uuid,p_case uuid,p_transaction uuid,p_kind text,p_amount text,p_date date,p_document_sha text,p_ordinal text,p_source_hash text,p_reverses uuid,p_confirmed boolean) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid();t public.transactions%rowtype;n bigint;r public.exceptional_movement_evidence%rowtype;
begin
 if not public.exception_owner(u) or p_confirmed is distinct from true or p_amount!~'^\d{1,15}[.]\d{2}$' or p_kind not in('outlay','return','cash_reversal','unlinked_receipt','own_share') then raise exception 'Explicit exact booked evidence required';end if;
 perform pg_advisory_xact_lock(hashtextextended(u::text,0));n:=(p_amount::numeric*100)::bigint;
 select * into t from public.transactions where id=p_transaction and user_id=u and status='Approved' and date=p_date and amount*100=case when p_kind in('return','unlinked_receipt') then n else -n end;
 if not found or not exists(select 1 from public.accounts a where a.id=t."accountId" and a.user_id=u and a.currency='SAR') or t."transferGroupId" is not null or t.transfer_group_id is not null or exists(select 1 from public.third_party_reimbursement_claims c where c.transaction_id=t.id and c.reversed_at is null) then raise exception 'Exact distinct personal booked movement required';end if;
 select * into r from public.exceptional_movement_evidence where id=p_id and user_id=u;
 if found then if r.case_id<>p_case or r.transaction_id<>t.id or r.kind<>p_kind or r.amount_minor<>n or r.source_date<>p_date or r.document_sha<>p_document_sha or r.source_hash<>p_source_hash or r.ordinal<>p_ordinal or r.reverses_id is distinct from p_reverses or r.source_snapshot is distinct from to_jsonb(t) then raise exception 'Evidence identity conflict';end if;return jsonb_build_object('event_id',p_id,'financial_posting',false);end if;
 perform public.exception_event_valid(u,p_case,p_kind,n,p_date,p_reverses);
 insert into public.exceptional_movement_evidence values(p_id,u,p_case,p_kind,n,p_date,p_source_hash,p_document_sha,p_ordinal,coalesce(nullif(t.description,''),'Existing booked source'),t.id,p_reverses,'owner_verified_existing_book',to_jsonb(t)) on conflict(id) do nothing;
 select * into r from public.exceptional_movement_evidence where id=p_id and user_id=u;if not found or r.case_id<>p_case or r.transaction_id<>t.id or r.kind<>p_kind or r.amount_minor<>n or r.source_date<>p_date or r.document_sha<>p_document_sha or r.source_hash<>p_source_hash or r.ordinal<>p_ordinal or r.reverses_id is distinct from p_reverses then raise exception 'Evidence identity conflict';end if;
 return jsonb_build_object('event_id',p_id,'financial_posting',false);
end$$;
revoke all on function public.exception_link_booked(uuid,uuid,uuid,text,text,date,text,text,text,uuid,boolean) from public,anon,service_role,finova_source_custodian,finova_source_reviewer;grant execute on function public.exception_link_booked(uuid,uuid,uuid,text,text,date,text,text,text,uuid,boolean) to authenticated;
create function public.exception_void_evidence(p_id uuid,p_reason text,p_confirmed boolean) returns jsonb language plpgsql security definer set search_path='' as $$declare u uuid:=auth.uid();r public.exceptional_movement_evidence%rowtype;begin
 if not public.exception_owner(u) or p_confirmed is distinct from true then raise exception 'Owner evidence correction confirmation required';end if;perform pg_advisory_xact_lock(hashtextextended(u::text,0));select * into r from public.exceptional_movement_evidence where id=p_id and user_id=u and source_basis='owner_verified_existing_book';if not found then raise exception 'Independently reviewed source requires new reviewed successor, not manual void';end if;
 if exists(select 1 from public.exceptional_movement_evidence e where e.reverses_id=r.id and not exists(select 1 from public.exceptional_movement_evidence_voids v where v.id=e.id)) or (r.kind='outlay' and exists(select 1 from public.exceptional_movement_evidence e where e.case_id=r.case_id and e.kind in('return','noncash_offset','forfeit') and not exists(select 1 from public.exceptional_movement_evidence_voids v where v.id=e.id))) then raise exception 'Reverse dependent evidence first';end if;
 insert into public.exceptional_movement_evidence_voids(id,user_id,reason) values(p_id,u,trim(p_reason)) on conflict(id) do nothing;return jsonb_build_object('event_id',p_id,'financial_posting',false);
end$$;
revoke all on function public.exception_void_evidence(uuid,text,boolean) from public,anon,service_role,finova_source_custodian,finova_source_reviewer;grant execute on function public.exception_void_evidence(uuid,text,boolean) to authenticated;
create function public.exception_validate_review(u uuid,p jsonb,bs bytea[]) returns void language plpgsql stable security definer set search_path='' as $$declare i int:=0;x jsonb;j jsonb;h text;seen text[]:='{}';begin
 if not public.exception_owner(u) or jsonb_typeof(p->'documents') is distinct from 'array' or jsonb_typeof(p->'cases') is distinct from 'array' or cardinality(bs)<>jsonb_array_length(p->'documents') or cardinality(bs)<1 or jsonb_array_length(p->'cases') not between 1 and 100 then raise exception 'Reviewed original movement sources required';end if;
 for x in select value from jsonb_array_elements(p->'documents') loop i:=i+1;h:=encode(sha256(bs[i]),'hex');if h is distinct from x->>'sha' or h=any(seen) then raise exception 'Original source bytes mismatch';end if;seen:=array_append(seen,h);end loop;
 for x in select value from jsonb_array_elements(p->'cases') loop
  if jsonb_typeof(x->'events') is distinct from 'array' or jsonb_array_length(x->'events') not between 1 and 50 or coalesce(x->>'owner_attestation_sha','')<>all(seen) or jsonb_typeof(x->'settlement_unknown') is distinct from 'boolean' then raise exception 'Explicit owner evidence and separate source events required';end if;
  for j in select value from jsonb_array_elements(x->'events') loop if coalesce(j->>'document_sha','')<>all(seen) or coalesce(j->>'source_hash','') is distinct from encode(sha256(convert_to((j->>'document_sha')||':'||(j->>'ordinal')||':'||(j->>'source_date')||':'||(j->>'amount_minor')||':'||(j->>'kind'),'UTF8')),'hex') then raise exception 'Native source occurrence identity differs';end if;if j->>'kind' in('noncash_offset','forfeit') and (coalesce(j->>'obligation_sha','')<>all(seen) or j->>'obligation_sha'=j->>'document_sha') then raise exception 'Separate obligation/contract evidence required';end if;if j->>'kind'='outlay' and x->>'kind' in('insurance_refundable','security_deposit') and (coalesce(j->>'obligation_sha','')<>all(seen) or j->>'obligation_sha'=j->>'document_sha') then raise exception 'Separate refundable terms required';end if;end loop;
 end loop;
end$$;
revoke all on function public.exception_validate_review(uuid,jsonb,bytea[]) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.exception_retain_review(p_id uuid,p_owner uuid,p_plan jsonb,p_bytes bytea[]) returns text language plpgsql security definer set search_path='' as $$declare a uuid:=auth.uid();d text;begin if a is null or a=p_owner then raise exception 'Independent source intake required';end if;perform public.exception_validate_review(p_owner,p_plan,p_bytes);d:=encode(sha256(convert_to(jsonb_build_array(p_owner,p_plan)::text,'UTF8')),'hex');insert into public.exceptional_movement_reviews values(p_id,p_owner,a,p_plan,d);return d;end$$;
revoke all on function public.exception_retain_review(uuid,uuid,jsonb,bytea[]) from public,anon,authenticated,service_role,finova_source_reviewer;grant execute on function public.exception_retain_review(uuid,uuid,jsonb,bytea[]) to finova_source_custodian;
create function public.exception_confirm_review(p_id uuid,p_digest text,p_bytes bytea[]) returns void language plpgsql security definer set search_path='' as $$declare a uuid:=auth.uid();r public.exceptional_movement_reviews%rowtype;begin select * into r from public.exceptional_movement_reviews where id=p_id;if not found or a is null or a in(r.user_id,r.intake_actor) or r.digest is distinct from p_digest then raise exception 'Independent reviewer required';end if;perform public.exception_validate_review(r.user_id,r.plan,p_bytes);insert into public.exceptional_movement_confirmations values(p_id,a,p_digest);end$$;
revoke all on function public.exception_confirm_review(uuid,text,bytea[]) from public,anon,authenticated,service_role,finova_source_custodian;grant execute on function public.exception_confirm_review(uuid,text,bytea[]) to finova_source_reviewer;
create function public.exception_commit_review(p_id uuid,p_digest text) returns jsonb language plpgsql security definer set search_path='' as $$declare u uuid:=auth.uid();r public.exceptional_movement_reviews%rowtype;x jsonb;j jsonb;c uuid;cnt int:=0;begin
 if not public.exception_owner(u) then raise exception 'Approved owner required';end if;perform pg_advisory_xact_lock(hashtextextended(u::text,0));select * into r from public.exceptional_movement_reviews where id=p_id and user_id=u and digest=p_digest;
 if not found or not exists(select 1 from public.exceptional_movement_confirmations a where a.id=p_id and a.digest=p_digest and a.reviewer_actor not in(u,r.intake_actor)) then raise exception 'Independently reviewed owner source required';end if;
 if exists(select 1 from public.exceptional_movement_commits where id=p_id) then return jsonb_build_object('status','already_committed','financial_posting',false);end if;
 for x in select value from jsonb_array_elements(r.plan->'cases') loop
  c:=(x->>'id')::uuid;perform public.exception_case_create(c,x->>'kind',x->>'label',x->>'memo',(x->>'settlement_unknown')::boolean);
  for j in select value from jsonb_array_elements(x->'events') loop
   perform public.exception_event_valid(u,c,j->>'kind',(j->>'amount_minor')::bigint,(j->>'source_date')::date,(j->>'reverses_id')::uuid);
   insert into public.exceptional_movement_evidence values((j->>'id')::uuid,u,c,j->>'kind',(j->>'amount_minor')::bigint,(j->>'source_date')::date,j->>'source_hash',j->>'document_sha',j->>'ordinal',j->>'label',null,(j->>'reverses_id')::uuid,'reviewed_original_source',null);cnt:=cnt+1;
  end loop;
 end loop;
 insert into public.exceptional_movement_commits values(p_id,u,p_digest);return jsonb_build_object('status','committed','events',cnt,'financial_posting',false);
end$$;
revoke all on function public.exception_commit_review(uuid,text) from public,anon,service_role,finova_source_custodian,finova_source_reviewer;grant execute on function public.exception_commit_review(uuid,text) to authenticated;
create function public.exception_list_cases() returns jsonb language plpgsql stable security definer set search_path='' as $$
declare u uuid:=auth.uid();c record;out jsonb:='[]';v jsonb;a bigint;b bigint;offsetn bigint;loss bigint;unlinked bigint;own bigint;rev bigint;stale boolean;uncertain boolean;
begin if not public.exception_owner(u) then return out;end if;
 for c in select * from public.exceptional_movement_cases where user_id=u order by label,id loop
  select coalesce(jsonb_agg(jsonb_build_object('id',e.id,'kind',e.kind,'amount_minor',e.amount_minor::text,'source_date',e.source_date,'label',e.label,'source_basis',e.source_basis,'transaction_id',e.transaction_id,'voided',v.id is not null) order by e.source_date,e.id),'[]'),
   coalesce(sum(e.amount_minor)filter(where e.kind='outlay' and v.id is null),0),coalesce(sum(e.amount_minor)filter(where e.kind='return' and v.id is null),0),
   coalesce(sum(e.amount_minor)filter(where e.kind='noncash_offset' and v.id is null),0),coalesce(sum(e.amount_minor)filter(where e.kind='forfeit' and v.id is null),0),coalesce(sum(e.amount_minor)filter(where e.kind='unlinked_receipt' and v.id is null),0),coalesce(sum(e.amount_minor)filter(where e.kind='own_share' and v.id is null),0),coalesce(sum(e.amount_minor)filter(where e.kind='cash_reversal' and v.id is null),0),
   coalesce(bool_or(v.id is null and e.transaction_id is not null and (t.id is null or to_jsonb(t) is distinct from e.source_snapshot)),false)
   into v,a,b,offsetn,loss,unlinked,own,rev,stale from public.exceptional_movement_evidence e left join public.exceptional_movement_evidence_voids v on v.id=e.id left join public.transactions t on t.id=e.transaction_id and t.user_id=u where e.case_id=c.id and e.user_id=u;
  uncertain:=c.settlement_unknown or stale or unlinked>0 or a=0;
  out:=out||jsonb_build_array(jsonb_build_object('id',c.id,'kind',c.kind,'label',c.label,'memo',c.memo,'events',v,'state',case when stale then 'stale' when uncertain then 'evidence_or_settlement_held' when b-rev+offsetn+loss>a then 'excess_review' when b-rev+offsetn+loss=a then 'settled' when b-rev+offsetn+loss>0 then 'partial' else 'open' end,'outlay_minor',case when stale then null else a::text end,'returned_minor',case when stale then null else (b-rev)::text end,'offset_minor',case when stale then null else offsetn::text end,'forfeit_minor',case when stale then null else loss::text end,'unlinked_minor',case when stale then null else unlinked::text end,'own_share_minor',case when stale then null else own::text end,'remaining_minor',case when uncertain then null else greatest(a-b+rev-offsetn-loss,0)::text end,'excess_minor',case when uncertain then null else greatest(b-rev+offsetn+loss-a,0)::text end,'financial_posting',false,'account_close_blocked',false));
 end loop;return out;end$$;
revoke all on function public.exception_list_cases() from public,anon,service_role,finova_source_custodian,finova_source_reviewer;grant execute on function public.exception_list_cases() to authenticated;
create function public.guard_exceptional_legacy_claim_conflict() returns trigger language plpgsql security definer set search_path='' as $$begin
 if exists(select 1 from public.exceptional_movement_evidence e where e.user_id=new.user_id and (e.transaction_id=new.transaction_id or e.source_hash=new.source_hash or e.source_hash=new.obligation_hash) and not exists(select 1 from public.exceptional_movement_evidence_voids v where v.id=e.id)) then raise exception 'Exceptional source already reviewed; do not duplicate the claim';end if;return new;end$$;
revoke all on function public.guard_exceptional_legacy_claim_conflict() from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create trigger no_duplicate_exceptional_claim before insert on public.third_party_reimbursement_claims for each row execute function public.guard_exceptional_legacy_claim_conflict();


-- 016 finova_managed_portfolio_lifecycle
-- TEST ONLY: reviewed source-native managed portfolio cash and allocation lifecycle.
-- No bank posting, purchase fabrication, current valuation cache write or global ROI authority.
create table public.finova_managed_ledger_reviews(
 id uuid primary key,user_id uuid not null references auth.users(id),intake_actor uuid not null references auth.users(id),
 provider_key text not null,period_start date not null,cutoff date not null,manifest jsonb not null,projection jsonb not null,
 digest text not null unique,created_at timestamptz not null default clock_timestamp(),check(user_id<>intake_actor));
create table public.finova_managed_ledger_confirms(id uuid primary key references public.finova_managed_ledger_reviews(id),reviewer uuid not null references auth.users(id),digest text not null);
create table public.finova_managed_ledger_commits(id uuid primary key references public.finova_managed_ledger_confirms(id),user_id uuid not null references auth.users(id),confirmed_at timestamptz not null default clock_timestamp());
create table public.finova_managed_ledger_voids(id uuid primary key references public.finova_managed_ledger_commits(id),user_id uuid not null references auth.users(id),reason text not null check(length(trim(reason))>0),voided_at timestamptz not null default clock_timestamp());
create table public.finova_managed_ledger_members(commit_id uuid not null references public.finova_managed_ledger_commits(id),user_id uuid not null references auth.users(id),document_sha text not null,ordinal int not null,source_ref text not null,primary key(commit_id,document_sha,ordinal));
do $$declare t text;begin foreach t in array array['finova_managed_ledger_reviews','finova_managed_ledger_confirms','finova_managed_ledger_commits','finova_managed_ledger_voids','finova_managed_ledger_members'] loop execute format('alter table public.%I enable row level security',t);execute format('revoke all on public.%I from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer',t);execute format('create trigger immutable_managed_ledger before update or delete on public.%I for each row execute function public.deny_exact_execution_evidence_mutation()',t);end loop;end$$;
create function public.finova_managed_exact(a text,nonnegative boolean default true) returns numeric language plpgsql immutable set search_path='' as $$begin
 if a is null or a!~'^-?(0|[1-9][0-9]{0,15})(\.[0-9]{1,18})?$' or (nonnegative and a::numeric<0) then raise exception 'Exact native amount required';end if;return a::numeric;end$$;
create function public.finova_managed_docs(m jsonb,docs bytea[]) returns boolean language plpgsql immutable set search_path='' as $$declare d text;i int:=0;seen text[]:='{}';begin
 if jsonb_typeof(m->'documents') is distinct from 'array' or cardinality(docs) is distinct from jsonb_array_length(m->'documents') or cardinality(docs) not between 1 and 64 then return false;end if;
 for d in select value from jsonb_array_elements_text(m->'documents') loop i:=i+1;if d!~'^[a-f0-9]{64}$' or d=any(seen) or docs[i] is null or octet_length(docs[i]) not between 1 and 20000000 or encode(sha256(docs[i]),'hex')<>d then return false;end if;seen:=array_append(seen,d);end loop;return true;end$$;
create function public.finova_managed_source_valid(m jsonb,x jsonb) returns boolean language sql immutable set search_path='' as $$
 select coalesce(m->'documents' ? (x->>'document_sha'),false) and coalesce(x->>'ordinal','')~'^[1-9][0-9]{0,5}$' and coalesce(trim(x->>'source_ref'),'')<>''
$$;
create function public.finova_managed_project(u uuid,m jsonb) returns jsonb language plpgsql stable security definer set search_path='' as $$
declare p jsonb;x jsonb;o jsonb;old jsonb;peer jsonb;k text;dst text;op text;typ text;action text;state text;amount numeric;total numeric;completed numeric;d date;prev date;start_ date;cut date;cur_ text;st jsonb:='{}';ports jsonb:='{}';events jsonb:='[]';occ jsonb:='[]';keys text[]:='{}';opids text[]:='{}';src text;ac uuid;pid uuid;book record;scope_complete boolean;fx numeric;gain numeric;denom numeric;vopen numeric;vclose numeric;cash numeric;deposits numeric;withdrawals numeric;tin numeric;tout numeric;fees numeric;wallet_ops numeric;unresolved int:=0;outrows jsonb:='[]';native_cash numeric:=0;native_net numeric:=0;native_fees numeric:=0;native_gain numeric:=0;native_den numeric:=0;native_mark numeric:=0;all_nav boolean:=true;prior public.finova_managed_ledger_reviews;priorops jsonb;carry jsonb;priorid uuid;priorportfolio jsonb;
begin
 if not public.exception_owner(u) or m->>'scope' is distinct from 'managed_provider_native_lifecycle' or coalesce(trim(m->>'provider_key'),'')='' or coalesce(trim(m->>'coverage_reference'),'')='' or coalesce(m->>'period_start','')!~'^\d{4}-\d{2}-\d{2}$' or coalesce(m->>'cutoff','')!~'^\d{4}-\d{2}-\d{2}$' or jsonb_typeof(m->'coverage_complete') is distinct from 'boolean' then raise exception 'Explicit owner, native source scope and cutoff required';end if;
 start_:=(m->>'period_start')::date;cut:=(m->>'cutoff')::date;cur_:=m->>'currency';scope_complete:=(m->>'coverage_complete')::boolean;
 if cut<start_ or coalesce(cur_,'') not in('SAR','USD') or not public.finova_managed_source_valid(m,m->'coverage_source') or jsonb_typeof(m->'portfolios') is distinct from 'array' or jsonb_array_length(m->'portfolios') not between 1 and 50 or jsonb_typeof(m->'events') is distinct from 'array' or jsonb_array_length(m->'events')>5000 then raise exception 'Explicit original scope and portfolio set required';end if;
 for p in select value from jsonb_array_elements(m->'portfolios') loop
  k:=p->>'portfolio_id';pid:=k::uuid;
  select ip.id,ip.name,ip.currency,ip.account_id into book from public.investment_portfolios ip join public.accounts a on a.id=ip.account_id where ip.id=pid and ip.user_id=u and a.user_id=u and a.type='Investment' and ip.currency=cur_ and coalesce(trim(ip.owner),'')='' and coalesce(trim(a.owner),'')='' and not exists(select 1 from public.account_shares s where s.account_id=a.id);
  if not found or k=any(keys) or coalesce(trim(p->>'provider_portfolio_key'),'')='' or exists(select 1 from jsonb_each(ports) j where j.value->>'provider_portfolio_key'=p->>'provider_portfolio_key') or p->>'opening_date' is distinct from start_::text or p->>'closing_date' is distinct from cut::text or not public.finova_managed_source_valid(m,p->'opening_source') or not public.finova_managed_source_valid(m,p->'closing_source') then raise exception 'Unique unshared managed portfolio and source endpoints required';end if;
  if ac is null then ac:=book.account_id;elsif ac<>book.account_id then raise exception 'Distinct provider accounts cannot mix';end if;
  if jsonb_typeof(p->'opening_cash') is distinct from 'string' or jsonb_typeof(p->'closing_cash') is distinct from 'string' or (p->>'opening_nav' is not null and jsonb_typeof(p->'opening_nav') is distinct from 'string') or (p->>'closing_nav' is not null and jsonb_typeof(p->'closing_nav') is distinct from 'string') or (p->>'reported_twr_percent' is not null and jsonb_typeof(p->'reported_twr_percent') is distinct from 'string') or (p->>'closing_fx_rate' is not null and jsonb_typeof(p->'closing_fx_rate') is distinct from 'string') then raise exception 'Source decimal strings required';end if;
  cash:=public.finova_managed_exact(p->>'opening_cash');perform public.finova_managed_exact(p->>'closing_cash');
  if p->>'opening_nav' is not null then vopen:=public.finova_managed_exact(p->>'opening_nav');if vopen<cash then raise exception 'Opening NAV below included cash';end if;end if;
  if p->>'closing_nav' is not null then vclose:=public.finova_managed_exact(p->>'closing_nav');if vclose<public.finova_managed_exact(p->>'closing_cash') then raise exception 'Closing NAV below included cash';end if;end if;
  if p->>'reported_twr_percent' is not null then perform public.finova_managed_exact(p->>'reported_twr_percent',false);if not public.finova_managed_source_valid(m,p->'twr_source') or p->>'twr_period_start' is distinct from start_::text or p->>'twr_cutoff' is distinct from cut::text then raise exception 'TWR requires exact independent provider period';end if;end if;
  if p->>'closing_fx_rate' is not null then fx:=public.finova_managed_exact(p->>'closing_fx_rate');if cur_<>'USD' or fx<=0 or p->>'closing_fx_date' is distinct from cut::text or not public.finova_managed_source_valid(m,p->'closing_fx_source') then raise exception 'Same-cutoff valuation FX required';end if;end if;
  keys:=array_append(keys,k);ports:=jsonb_set(ports,array[k],p||jsonb_build_object('label',book.name,'account_id',book.account_id,'cash',cash,'deposit',0,'withdrawal',0,'transfer_in',0,'transfer_out',0,'fees',0,'wallet_ops',0));
 end loop;
 if scope_complete and cardinality(keys)<>(select count(*) from public.investment_portfolios ip where ip.account_id=ac and ip.user_id=u and ip.currency=cur_) then raise exception 'Incomplete provider native portfolio set';end if;
 -- Continuation is sourced from an exact prior active, adjacent reviewed statement; no synthetic opening request.
 if m->>'prior_review_id' is not null then
  priorid:=(m->>'prior_review_id')::uuid;
  select a.* into prior from public.finova_managed_ledger_reviews a join public.finova_managed_ledger_commits c on c.id=a.id left join public.finova_managed_ledger_voids z on z.id=a.id where a.id=priorid and a.user_id=u and z.id is null and a.cutoff=start_-1 and a.projection->>'account_id'=ac::text and a.projection->>'currency'=cur_ and a.projection->>'coverage_complete'='true';
  if not found then raise exception 'Exact adjacent active prior native source required';end if;
  if public.finova_managed_project(u,prior.manifest) is distinct from prior.projection then raise exception 'Prior reviewed source became stale';end if;
  if jsonb_typeof(m->'opening_operations') is distinct from 'array' then raise exception 'Explicit opening operation continuity required';end if;
  foreach k in array keys loop
   select value into priorportfolio from jsonb_array_elements(prior.projection->'portfolios') where value->>'portfolio_id'=k;
   if not found or priorportfolio->>'provider_portfolio_key' is distinct from ports->k->>'provider_portfolio_key' or public.finova_managed_exact(priorportfolio->>'closing_cash')<>public.finova_managed_exact(ports->k->>'opening_cash') or (priorportfolio->>'closing_nav' is not null and ports->k->>'opening_nav' is not null and public.finova_managed_exact(priorportfolio->>'closing_nav')<>public.finova_managed_exact(ports->k->>'opening_nav')) then raise exception 'Prior closing and next opening source continuity differs';end if;
  end loop;
  priorops:=prior.projection->'operations';
  for op in select value from jsonb_array_elements_text(m->'opening_operations') loop
   old:=priorops->op;
   if old is null or op=any(opids) or not (ports ? (old->>'portfolio_id')) or (old->>'destination_id' is not null and not (ports ? (old->>'destination_id'))) then raise exception 'Exact unique prior operation required';end if;
   st:=jsonb_set(st,array[op],old);opids:=array_append(opids,op);
  end loop;
  if exists(select 1 from jsonb_each(priorops) j where j.value->>'state' in('pending','partial') and not (st?j.key)) then raise exception 'Prior pending operation continuity missing';end if;
 elsif coalesce(jsonb_array_length(m->'opening_operations'),0)>0 then raise exception 'Prior reviewed source continuity required';
 end if;
 -- Each independently reviewed source occurrence is unique. Transfer settlement has two explicit source legs.
 for x in select value from jsonb_array_elements(m->'events') loop
  if not public.finova_managed_source_valid(m,x) or coalesce(x->>'date','')!~'^\d{4}-\d{2}-\d{2}$' or coalesce(trim(x->>'operation_id'),'')='' then raise exception 'Source occurrence, date and operation reference required';end if;
  d:=(x->>'date')::date;if d<start_ or d>cut or prev is not null and d<prev then raise exception 'Source event outside ordered period';end if;prev:=d;
  src:=(x->>'document_sha')||':'||(x->>'ordinal');if occ @> jsonb_build_array(src) then raise exception 'Duplicate provider source occurrence';end if;occ:=occ||jsonb_build_array(src);
  op:=x->>'operation_id';typ:=x->>'kind';action:=x->>'action';k:=x->>'portfolio_id';dst:=x->>'destination_id';if k is null or not (ports?k) or coalesce(typ,'') not in('deposit','withdrawal','fee','transfer','investment_purchase','investment_sale') or coalesce(action,'') not in('request','settle','cancel','reverse','posted') or (typ='transfer' and (dst is null or not (ports?dst) or k=dst)) or (typ<>'transfer' and dst is not null) then raise exception 'Explicit portfolio allocation and supported event type required';end if;
  if jsonb_typeof(x->'amount') is distinct from 'string' then raise exception 'Exact source decimal string required';end if;amount:=public.finova_managed_exact(x->>'amount');if amount<=0 then raise exception 'Positive native event amount required';end if;
  old:=st->op;
  if action='request' then
   if old is not null then raise exception 'Operation identity already used';end if;
   st:=jsonb_set(st,array[op],jsonb_build_object('kind',typ,'portfolio_id',k,'destination_id',dst,'requested',trim_scale(amount)::text,'settled','0','reversed','0','state','pending'));state:='pending';opids:=array_append(opids,op);
  else
   if action='posted' then
    if old is not null then raise exception 'Direct posted occurrence cannot repeat an existing operation';end if;
    old:=jsonb_build_object('kind',typ,'portfolio_id',k,'destination_id',dst,'requested',trim_scale(amount)::text,'settled','0','reversed','0','state','pending','direct_posted',true);opids:=array_append(opids,op);
   end if;
   if old is null or old->>'kind' is distinct from typ or old->>'portfolio_id' is distinct from k or old->>'destination_id' is distinct from dst then raise exception 'Event must bind exact original operation and allocation';end if;
   total:=(old->>'requested')::numeric;completed:=(old->>'settled')::numeric;state:=old->>'state';
   if action in('settle','posted') then
    if state not in('pending','partial') or completed+amount>total then raise exception 'Settlement exceeds exact outstanding request';end if;
    completed:=completed+amount;state:=case when completed=total then 'settled' else 'partial' end;old:=old||jsonb_build_object('settled',trim_scale(completed)::text,'state',state);
   elsif action='cancel' then
    if state not in('pending','partial') or amount<>total-completed then raise exception 'Cancel exact remaining amount only';end if;state:='cancelled';old:=old||jsonb_build_object('state',state);
   else
    if state not in('settled','cancelled','reversal_partial') or amount>completed-(old->>'reversed')::numeric then raise exception 'Reversal must bind available settled principal';end if;
    -- Native reversals are explicit separate source occurrences of the exact original operation.
    total:=(old->>'reversed')::numeric+amount;state:=case when total=completed then 'reversed' else 'reversal_partial' end;old:=old||jsonb_build_object('reversed',trim_scale(total)::text,'state',state);
   end if;
   st:=jsonb_set(st,array[op],old);
   if action in('settle','posted','reverse') then
    if typ='transfer' then
     peer:=x->'peer_source';
     if not public.finova_managed_source_valid(m,peer) or peer->>'date' is distinct from d::text or peer->>'portfolio_id' is distinct from dst or jsonb_typeof(peer->'amount') is distinct from 'string' or public.finova_managed_exact(peer->>'amount')<>amount or peer->>'direction' is distinct from (case when action in('settle','posted') then 'in' else 'out' end) then raise exception 'Exact opposite portfolio source leg required';end if;
     src:=(peer->>'document_sha')||':'||(peer->>'ordinal');if occ @> jsonb_build_array(src) then raise exception 'Duplicate source transfer leg';end if;occ:=occ||jsonb_build_array(src);
    end if;
    if action='reverse' then amount:=-amount;end if;
    o:=ports->k;cash:=(o->>'cash')::numeric;
    if typ='deposit' then o:=o||jsonb_build_object('cash',cash+amount,'deposit',(o->>'deposit')::numeric+amount);
    elsif typ='withdrawal' then o:=o||jsonb_build_object('cash',cash-amount,'withdrawal',(o->>'withdrawal')::numeric+amount);
    elsif typ='fee' then o:=o||jsonb_build_object('cash',cash-amount,'fees',(o->>'fees')::numeric+amount);
    elsif typ='transfer' then
     o:=o||jsonb_build_object('cash',cash-amount,'transfer_out',(o->>'transfer_out')::numeric+amount);
     peer:=ports->dst;peer:=peer||jsonb_build_object('cash',(peer->>'cash')::numeric+amount,'transfer_in',(peer->>'transfer_in')::numeric+amount);if (peer->>'cash')::numeric<0 then raise exception 'Native destination cash negative';end if;ports:=jsonb_set(ports,array[dst],peer);
    elsif typ='investment_purchase' then o:=o||jsonb_build_object('cash',cash-amount,'wallet_ops',(o->>'wallet_ops')::numeric-amount);
    else o:=o||jsonb_build_object('cash',cash+amount,'wallet_ops',(o->>'wallet_ops')::numeric+amount);
    end if;
    if (o->>'cash')::numeric<0 then raise exception 'Native portfolio cash negative';end if;
    ports:=jsonb_set(ports,array[k],o);
   end if;
  end if;
  events:=events||jsonb_build_array(x||jsonb_build_object('state_after',state,'financial_posting',false,'external_bank_relation_authority',false));
 end loop;
 foreach op in array opids loop if st->op->>'state' in('pending','partial','reversal_partial') then unresolved:=unresolved+1;end if;end loop;
 foreach k in array keys loop
  p:=ports->k;cash:=(p->>'cash')::numeric;deposits:=(p->>'deposit')::numeric;withdrawals:=(p->>'withdrawal')::numeric;tin:=(p->>'transfer_in')::numeric;tout:=(p->>'transfer_out')::numeric;fees:=(p->>'fees')::numeric;
  if scope_complete and cash<>public.finova_managed_exact(p->>'closing_cash') then raise exception 'Native source cash does not reconcile';end if;
  gain:=null;denom:=null;vopen:=null;vclose:=null;
  if scope_complete and p->>'opening_nav' is not null and p->>'closing_nav' is not null then
   vopen:=public.finova_managed_exact(p->>'opening_nav');vclose:=public.finova_managed_exact(p->>'closing_nav');
   gain:=vclose-vopen-(deposits-withdrawals+tin-tout);denom:=vopen+deposits+tin;
  else all_nav:=false;end if;
  native_cash:=native_cash+cash;native_net:=native_net+deposits-withdrawals;native_fees:=native_fees+fees;native_gain:=native_gain+coalesce(gain,0);native_den:=native_den+coalesce(vopen,0)+deposits;native_mark:=native_mark+coalesce(vclose,0);
  fx:=null;if p->>'closing_fx_rate' is not null and p->>'closing_nav' is not null then fx:=public.finova_managed_exact(p->>'closing_fx_rate')*public.finova_managed_exact(p->>'closing_nav');end if;
  outrows:=outrows||jsonb_build_array(p||jsonb_build_object('cash',trim_scale(cash)::text,'wallet_ops',trim_scale((p->>'wallet_ops')::numeric)::text,'cash_replayed',case when scope_complete then trim_scale(cash)::text end,'deposit',trim_scale(deposits)::text,'withdrawal',trim_scale(withdrawals)::text,'transfer_in',trim_scale(tin)::text,'transfer_out',trim_scale(tout)::text,'fees',trim_scale(fees)::text,'net_external_funding',trim_scale(deposits-withdrawals)::text,'source_gain',case when gain is not null then trim_scale(gain)::text end,'simple_return_percent',case when denom>0 then jsonb_build_object('numerator',trim_scale(gain*100)::text,'denominator',trim_scale(denom)::text) end,'closing_mark_sar',case when fx is not null then trim_scale(fx)::text end,'acquisition_basis_available',false));
 end loop;
 return jsonb_build_object('status',case when scope_complete then 'reviewed_native_managed_ledger' else 'held_incomplete_managed_ledger' end,'provider_key',m->>'provider_key','account_id',ac,'currency',cur_,'period_start',start_,'cutoff',cut,'coverage_complete',scope_complete,'portfolios',outrows,'events',events,'operations',st,'opening_operations',coalesce(m->'opening_operations','[]'::jsonb),'prior_review_id',m->>'prior_review_id','occurrences',occ,'unresolved_operations',unresolved,'net_external_funding',case when scope_complete then trim_scale(native_net)::text end,'cash',case when scope_complete then trim_scale(native_cash)::text end,'fees',case when scope_complete then trim_scale(native_fees)::text end,'closing_nav',case when all_nav then trim_scale(native_mark)::text end,'source_gain',case when all_nav then trim_scale(native_gain)::text end,'simple_return_percent',case when all_nav and native_den>0 then jsonb_build_object('numerator',trim_scale(native_gain*100)::text,'denominator',trim_scale(native_den)::text) end,'acquisition_basis_available',false,'annualized_return_available',false,'calculated_twr_available',false,'global_aggregation_authority',false,'financial_posting',false);
end$$;
create function public.retain_managed_lifecycle(p_id uuid,u uuid,m jsonb,docs bytea[]) returns text language plpgsql security definer set search_path='' as $$declare a uuid:=auth.uid();v jsonb;dg text;begin
 if a is null or a=u or not public.finova_managed_docs(m,docs) then raise exception 'Original independent custody required';end if;v:=public.finova_managed_project(u,m);dg:=encode(sha256(convert_to(jsonb_build_array(u,m,v)::text,'UTF8')),'hex');insert into public.finova_managed_ledger_reviews values(p_id,u,a,m->>'provider_key',(m->>'period_start')::date,(m->>'cutoff')::date,m,v,dg,clock_timestamp());return dg;end$$;
create function public.confirm_managed_lifecycle(p_id uuid,m jsonb,docs bytea[],dg text) returns jsonb language plpgsql security definer set search_path='' as $$declare a uuid:=auth.uid();r public.finova_managed_ledger_reviews;v jsonb;begin
 select * into r from public.finova_managed_ledger_reviews where id=p_id for update;if not found or a is null or a in(r.user_id,r.intake_actor) or r.manifest is distinct from m or r.digest is distinct from dg or not public.finova_managed_docs(m,docs) then raise exception 'Independent exact source confirmation required';end if;v:=public.finova_managed_project(r.user_id,m);if v is distinct from r.projection then raise exception 'Source portfolio scope changed';end if;insert into public.finova_managed_ledger_confirms values(p_id,a,dg);return v;end$$;
create function public.commit_my_managed_lifecycle(p_id uuid,dg text,confirmed boolean) returns jsonb language plpgsql security definer set search_path='' as $$declare u uuid:=auth.uid();r public.finova_managed_ledger_reviews;v jsonb;x text;begin
 if confirmed is distinct from true or not public.exception_owner(u) then raise exception 'Explicit approved owner required';end if;perform pg_advisory_xact_lock(hashtextextended(u::text,0));select a.* into r from public.finova_managed_ledger_reviews a join public.finova_managed_ledger_confirms b on b.id=a.id and b.digest=a.digest and b.reviewer not in(a.user_id,a.intake_actor) where a.id=p_id and a.user_id=u and a.digest=dg;
 if not found then raise exception 'Independent reviewed exact source required';end if;
 if exists(select 1 from public.finova_managed_ledger_commits where id=p_id) then raise exception 'Source review already committed';end if;
 v:=public.finova_managed_project(u,r.manifest);if v is distinct from r.projection then raise exception 'Source portfolio scope changed';end if;
 if v->>'coverage_complete'='true' and exists(select 1 from public.finova_managed_ledger_reviews a join public.finova_managed_ledger_commits c on c.id=a.id left join public.finova_managed_ledger_voids z on z.id=c.id where c.user_id=u and z.id is null and a.projection->>'account_id'=v->>'account_id' and a.projection->>'currency'=v->>'currency' and a.cutoff=r.period_start-1 and exists(select 1 from jsonb_each(a.projection->'operations') j where j.value->>'state' in('pending','partial')) and v->>'prior_review_id' is distinct from a.id::text) then raise exception 'Adjacent pending source operations cannot be omitted';end if;
 if exists(select 1 from public.finova_managed_ledger_reviews a join public.finova_managed_ledger_commits c on c.id=a.id left join public.finova_managed_ledger_voids z on z.id=c.id where c.user_id=u and z.id is null and a.projection->>'account_id'=v->>'account_id' and daterange(a.period_start,a.cutoff,'[]') && daterange(r.period_start,r.cutoff,'[]')) then raise exception 'Overlapping active provider source scope';end if;
 if exists(select 1 from public.finova_managed_ledger_reviews a join public.finova_managed_ledger_commits c on c.id=a.id left join public.finova_managed_ledger_voids z on z.id=c.id where c.user_id=u and z.id is null and a.projection->>'account_id'=v->>'account_id' and exists(select 1 from jsonb_object_keys(a.projection->'operations') k where v->'operations' ? k and not (v->'opening_operations' ? k))) then raise exception 'Operation already claimed by another active period; cross-period continuation held';end if;
 for x in select value from jsonb_array_elements_text(v->'occurrences') loop
  if exists(select 1 from public.finova_managed_ledger_members s left join public.finova_managed_ledger_voids z on z.id=s.commit_id where s.user_id=u and s.document_sha=split_part(x,':',1) and s.ordinal=split_part(x,':',2)::int and z.id is null) then raise exception 'Source occurrence already committed';end if;
 end loop;
 insert into public.finova_managed_ledger_commits values(p_id,u,clock_timestamp());
 for x in select value from jsonb_array_elements_text(v->'occurrences') loop insert into public.finova_managed_ledger_members values(p_id,u,split_part(x,':',1),split_part(x,':',2)::int,x);end loop;
 return v;end$$;
create function public.void_my_managed_lifecycle(p_id uuid,reason text,confirmed boolean) returns boolean language plpgsql security definer set search_path='' as $$declare u uuid:=auth.uid();begin if confirmed is distinct from true or not public.exception_owner(u) or coalesce(trim(reason),'')='' or not exists(select 1 from public.finova_managed_ledger_commits where id=p_id and user_id=u) then raise exception 'Explicit owner correction and reason required';end if;perform pg_advisory_xact_lock(hashtextextended(u::text,0));if exists(select 1 from public.finova_managed_ledger_reviews a join public.finova_managed_ledger_commits c on c.id=a.id left join public.finova_managed_ledger_voids z on z.id=a.id where a.user_id=u and z.id is null and a.manifest->>'prior_review_id'=p_id::text) then raise exception 'Void dependent reviewed continuation first';end if;insert into public.finova_managed_ledger_voids values(p_id,u,trim(reason),clock_timestamp()) on conflict do nothing;return true;end$$;
create function public.read_my_managed_lifecycle() returns jsonb language plpgsql stable security definer set search_path='' as $$declare u uuid:=auth.uid();r record;v jsonb;outrows jsonb:='[]';begin
 if not public.exception_owner(u) then raise exception 'Approved owner only';end if;
 for r in select a.*,c.id commit_id,z.reason from public.finova_managed_ledger_reviews a join public.finova_managed_ledger_confirms b on b.id=a.id and b.digest=a.digest and b.reviewer not in(a.user_id,a.intake_actor) left join public.finova_managed_ledger_commits c on c.id=a.id left join public.finova_managed_ledger_voids z on z.id=a.id where a.user_id=u order by a.cutoff desc,a.id loop
  if r.reason is not null then outrows:=outrows||jsonb_build_array(r.projection||jsonb_build_object('id',r.id,'review_status','voided','void_reason',r.reason));continue;end if;
  begin v:=public.finova_managed_project(u,r.manifest);if v is distinct from r.projection then raise exception 'Source scope changed';end if;
   outrows:=outrows||jsonb_build_array(v||jsonb_build_object('id',r.id,'digest',r.digest,'review_status',case when r.reason is not null then 'voided' when r.commit_id is null then 'awaiting_owner' else 'committed' end,'void_reason',r.reason));
  exception when others then outrows:=outrows||jsonb_build_array(jsonb_build_object('id',r.id,'review_status','held_stale_scope','financial_posting',false));end;
 end loop;return outrows;end$$;
revoke all on function public.finova_managed_exact(text,boolean),public.finova_managed_docs(jsonb,bytea[]),public.finova_managed_source_valid(jsonb,jsonb),public.finova_managed_project(uuid,jsonb),public.retain_managed_lifecycle(uuid,uuid,jsonb,bytea[]),public.confirm_managed_lifecycle(uuid,jsonb,bytea[],text),public.commit_my_managed_lifecycle(uuid,text,boolean),public.void_my_managed_lifecycle(uuid,text,boolean),public.read_my_managed_lifecycle() from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.retain_managed_lifecycle(uuid,uuid,jsonb,bytea[]) to finova_source_custodian;
grant execute on function public.confirm_managed_lifecycle(uuid,jsonb,bytea[],text) to finova_source_reviewer;
grant execute on function public.commit_my_managed_lifecycle(uuid,text,boolean),public.void_my_managed_lifecycle(uuid,text,boolean),public.read_my_managed_lifecycle() to authenticated;


-- 017 recovered_distribution_lifecycle
-- TEST ONLY: independently reviewed distribution attribution, no extra ledger posting.
create table public.distribution_source_reviews(id uuid primary key,user_id uuid not null references auth.users(id),intake_actor uuid not null,manifest jsonb not null,digest text not null,created_at timestamptz not null default clock_timestamp());
create table public.distribution_source_confirmations(id uuid primary key references public.distribution_source_reviews(id),reviewer uuid not null,digest text not null);
create table public.distribution_source_commits(id uuid primary key references public.distribution_source_reviews(id),user_id uuid not null references auth.users(id),portfolio_id uuid not null references public.investment_portfolios(id),reference text not null,document_sha text not null,ordinal text not null,facts jsonb not null,supersedes_id uuid unique references public.distribution_source_commits(id),created_at timestamptz not null default clock_timestamp());
create table public.distribution_source_book_members(id uuid not null references public.investment_transactions(id),commit_id uuid not null references public.distribution_source_commits(id),snapshot jsonb not null,kind text not null check(kind in('cash_credit','reinvest_buy')),primary key(id,commit_id));
create table public.distribution_source_reversals(id uuid primary key references public.distribution_source_commits(id),user_id uuid not null references auth.users(id),reason text not null check(length(trim(reason)) between 1 and 300));
do $$declare t text;begin foreach t in array array['distribution_source_reviews','distribution_source_confirmations','distribution_source_commits','distribution_source_book_members','distribution_source_reversals'] loop execute format('alter table public.%I enable row level security',t);execute format('revoke all on public.%I from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer',t);execute format('create trigger immutable_distribution before update or delete on public.%I for each row execute function public.deny_exception_movement_mutation()',t);end loop;end$$;
create function public.distribution_decimal(j jsonb,k text,required boolean default true) returns numeric language plpgsql immutable set search_path='' as $$declare v text:=j->>k;begin if v is null and not required then return null;end if;if jsonb_typeof(j->k) is distinct from 'string' or v !~ '^[0-9]{1,18}(\.[0-9]{1,18})?$' then raise exception 'Exact nonnegative decimal string: %',k;end if;return v::numeric;end$$;
create function public.distribution_economics(p jsonb) returns jsonb language plpgsql immutable set search_path='' as $$declare gross numeric;tax numeric;fee numeric;net numeric;credit numeric;fx numeric;buy numeric;bf numeric;retained numeric;units numeric;price numeric;kind text:=p->>'kind';dc text:=p->>'distribution_currency';cc text:=p->>'credited_currency';fxstate text;complete boolean;begin
 if jsonb_typeof(p) is distinct from 'object' or kind is null or kind not in('cash','reinvested','stock_distribution','return_of_capital') or nullif(trim(p->>'reference'),'') is null or nullif(trim(p->>'instrument'),'') is null or coalesce(p->>'document_sha','') !~ '^[a-f0-9]{64}$' or coalesce(p->>'ordinal','') !~ '^[0-9]{1,12}$' or coalesce(p->>'observed_date','') !~ '^\d{4}-\d{2}-\d{2}$' then raise exception 'Exact distribution identity required';end if;
 if p->>'posted_date' is not null and ((p->>'posted_date')::date>(p->>'observed_date')::date or (p->>'posted_date') !~ '^\d{4}-\d{2}-\d{2}$') then raise exception 'Invalid source posting date';end if;
 if kind='stock_distribution' then units:=public.distribution_decimal(p,'stock_units');if units<=0 or p ?|array['gross','withholding','distribution_fee','net','credited','reinvestment_purchase','reinvestment_fee','retained_cash','cash_transaction_id','buy_transaction_id','source_fx'] or nullif(trim(p->>'stock_symbol'),'') is null then raise exception 'Noncash quantity only; no cash or invented basis';end if;return jsonb_build_object('kind',kind,'stock_units',p->>'stock_units','stock_symbol',p->>'stock_symbol','basis_status','held_corporate_entitlement_basis','external_capital','0','cash_amount',null,'income_amount',null,'financial_posting',false,'global_aggregation_authority',false);end if;
 if dc is null or dc not in('SAR','USD','EUR','GBP','AED','CAD','CHF','JPY','HKD','KWD','BHD','OMR','QAR','SGD','AUD') or cc is null or cc not in('SAR','USD','EUR','GBP','AED','CAD','CHF','JPY','HKD','KWD','BHD','OMR','QAR','SGD','AUD') then raise exception 'Explicit native currencies required';end if;
 gross:=public.distribution_decimal(p,'gross',false);tax:=public.distribution_decimal(p,'withholding',false);fee:=public.distribution_decimal(p,'distribution_fee',false);net:=public.distribution_decimal(p,'net',false);credit:=public.distribution_decimal(p,'credited');fx:=public.distribution_decimal(p,'source_fx',false);
 complete:=gross is not null and tax is not null and fee is not null and net is not null;if complete and gross-tax-fee<>net then raise exception 'Gross less explicit withholding and fees must equal net';end if;
 if credit<=0 or net is not null and net<0 or gross is not null and coalesce(tax,0)+coalesce(fee,0)>gross then raise exception 'Invalid native distribution economics';end if;
 if dc=cc then if fx is not null or net is not null and net<>credit then raise exception 'Same-currency source discrepancy';end if;fxstate:='same_currency';elsif fx is null then fxstate:='held_missing_explicit_fx';else if fx<=0 or net is null then raise exception 'Explicit FX needs exact native net';end if;fxstate:=case when credit=net*fx then 'exact_source_fx' else 'source_fx_display_residual_held' end;end if;
 if kind='reinvested' then if p->>'reinvestment_posted_date' is not null and (p->>'reinvestment_posted_date')::date>(p->>'observed_date')::date then raise exception 'Reinvestment source date outside observation';end if;buy:=public.distribution_decimal(p,'reinvestment_purchase');bf:=public.distribution_decimal(p,'reinvestment_fee');retained:=public.distribution_decimal(p,'retained_cash');units:=public.distribution_decimal(p,'reinvestment_units');price:=public.distribution_decimal(p,'reinvestment_price');if buy<=0 or units<=0 or price<=0 or buy+bf+retained<>credit or nullif(trim(p->>'reinvestment_order'),'') is null then raise exception 'Exact linked reinvestment allocation required';end if;else if p ?|array['reinvestment_purchase','reinvestment_fee','retained_cash','reinvestment_units','reinvestment_price','reinvestment_order','reinvestment_posted_date','buy_transaction_id'] then raise exception 'Reinvestment not established';end if;buy:=0;bf:=0;retained:=credit;end if;
 return jsonb_build_object('kind',kind,'distribution_currency',dc,'credited_currency',cc,'gross',p->>'gross','withholding',p->>'withholding','distribution_fee',p->>'distribution_fee','net',p->>'net','credited',p->>'credited','native_net_complete',complete,'source_fx',p->>'source_fx','fx_status',fxstate,'fx_display_residual',case when fx is not null then trim_scale(credit-net*fx)::text else null end,'reinvestment_purchase',trim_scale(buy)::text,'reinvestment_fee',trim_scale(bf)::text,'retained_cash',trim_scale(retained)::text,'reinvestment_posted_date',p->>'reinvestment_posted_date','reinvestment_units',p->>'reinvestment_units','reinvestment_price',p->>'reinvestment_price','reinvestment_price_residual',case when kind='reinvested' then trim_scale(buy-units*price)::text else null end,'external_capital',case when kind='return_of_capital' then null else '0' end,'income_status',case when kind='return_of_capital' then 'held_principal_basis_not_income' else 'native_distribution_no_duplicate' end,'financial_posting',false,'global_aggregation_authority',false);
end$$;
create function public.distribution_owner_portfolio(u uuid,p uuid) returns boolean language sql stable security definer set search_path='' as $$select public.exception_owner(u) and exists(select 1 from public.investment_portfolios f join public.accounts a on a.id=f.account_id where f.id=p and f.user_id=u and a.user_id=u and nullif(trim(coalesce(f.owner,'')),'') is null and nullif(trim(coalesce(a.owner,'')),'') is null and not exists(select 1 from public.account_shares s where s.account_id=a.id))$$;
create function public.distribution_book(u uuid,p jsonb) returns jsonb language plpgsql stable security definer set search_path='' as $$declare k text;t public.investment_transactions%rowtype;pid uuid:=(p->>'portfolio_id')::uuid;out jsonb:='[]';amt numeric;begin
 if not public.distribution_owner_portfolio(u,pid) then raise exception 'Private owned portfolio required';end if;
 for k in select unnest(array['cash_transaction_id','buy_transaction_id']) loop
 if p->>k is null then continue;end if;
 select z.* into t from public.investment_transactions z join public.investment_portfolios f on f.id=z.portfolio_id and f.account_id=z.account_id where z.id=(p->>k)::uuid and z.user_id=u and z.portfolio_id=pid;
 if not found or p->>'posted_date' is null or t.date::text<>(case when k='buy_transaction_id' then coalesce(p->>'reinvestment_posted_date',p->>'posted_date') else p->>'posted_date' end) or t.currency is distinct from p->>'credited_currency' or upper(t.symbol)<>upper(p->>'instrument') or t.type<>(case when k='cash_transaction_id' then 'dividend' else 'buy' end) then raise exception 'Current exact existing distribution/reinvest book row required';end if;
 amt:=case when k='cash_transaction_id' then (p->>'credited')::numeric else (p->>'reinvestment_purchase')::numeric+(p->>'reinvestment_fee')::numeric end;
 if t.total<>amt or (k='buy_transaction_id' and (t.quantity<>(p->>'reinvestment_units')::numeric or t.price<>(p->>'reinvestment_price')::numeric or coalesce(t.fees,0)<>(p->>'reinvestment_fee')::numeric)) then raise exception 'Source amount or investment units differ';end if;
 if p->'book_snapshots'->(t.id::text) is distinct from to_jsonb(t)-'updated_at' then raise exception 'Stale source book';end if;
 out:=out||jsonb_build_array(jsonb_build_object('id',t.id,'kind',case when k='cash_transaction_id' then 'cash_credit' else 'reinvest_buy' end,'snapshot',to_jsonb(t)-'updated_at'));
 end loop;
 if p->>'kind' in('stock_distribution','return_of_capital') and jsonb_array_length(out)>0 then raise exception 'Noncash or capital basis workflow held';end if;
 if p->>'kind'='reinvested' and jsonb_array_length(out)=1 then raise exception 'Both cash and buy source rows required; no partial claim';end if;return out;
end$$;
create function public.distribution_retain(p_id uuid,p_owner uuid,p_manifest jsonb,p_document bytea) returns text language plpgsql security definer set search_path='' as $$declare actor uuid:=auth.uid();h text;begin
 if current_setting('role',true)<>'finova_source_custodian' or actor is null or actor=p_owner then raise exception 'Independent source custodian required';end if;
 if encode(sha256(p_document),'hex')<>p_manifest->>'document_sha' then raise exception 'Original document digest mismatch';end if;perform public.distribution_economics(p_manifest);perform public.distribution_book(p_owner,p_manifest);h:=encode(sha256(convert_to(p_manifest::text,'UTF8')),'hex');insert into public.distribution_source_reviews(id,user_id,intake_actor,manifest,digest) values(p_id,p_owner,actor,p_manifest,h);return h;end$$;
create function public.distribution_confirm(p_id uuid,p_digest text,p_document bytea) returns jsonb language plpgsql security definer set search_path='' as $$declare actor uuid:=auth.uid();r public.distribution_source_reviews%rowtype;begin select * into r from public.distribution_source_reviews where id=p_id;if current_setting('role',true)<>'finova_source_reviewer' or actor is null or actor in(r.user_id,r.intake_actor) or r.digest is distinct from p_digest or encode(sha256(p_document),'hex')<>r.manifest->>'document_sha' then raise exception 'Independent source reviewer and original bytes required';end if;perform public.distribution_economics(r.manifest);perform public.distribution_book(r.user_id,r.manifest);insert into public.distribution_source_confirmations values(p_id,actor,p_digest);return jsonb_build_object('status','independently_confirmed','financial_posting',false);end$$;
create function public.distribution_commit(p_id uuid,p_digest text,p_confirmed boolean) returns jsonb language plpgsql security definer set search_path='' as $$declare u uuid:=auth.uid();r public.distribution_source_reviews%rowtype;e jsonb;m jsonb;x jsonb;begin
 if not public.exception_owner(u) or p_confirmed is distinct from true then raise exception 'Explicit approved owner required';end if;perform pg_advisory_xact_lock(hashtextextended(u::text,0));lock table public.accounts,public.investment_portfolios,public.investment_transactions,public.account_shares,public.distribution_source_commits,public.distribution_source_book_members in share row exclusive mode;
 select * into r from public.distribution_source_reviews where id=p_id and user_id=u and digest=p_digest;if not found or not exists(select 1 from public.distribution_source_confirmations c where c.id=p_id and c.digest=p_digest and c.reviewer not in(r.user_id,r.intake_actor)) then raise exception 'Independently reviewed exact source required';end if;
 if exists(select 1 from public.distribution_source_commits where id=p_id) then return jsonb_build_object('status','already_committed','financial_posting',false);end if;
 e:=public.distribution_economics(r.manifest);m:=public.distribution_book(u,r.manifest);
 if r.manifest->>'supersedes_id' is not null and not exists(select 1 from public.distribution_source_commits c join public.distribution_source_reversals z on z.id=c.id where c.id=(r.manifest->>'supersedes_id')::uuid and c.user_id=u and c.portfolio_id=(r.manifest->>'portfolio_id')::uuid and c.reference=r.manifest->>'reference' and not exists(select 1 from public.distribution_source_commits y where y.supersedes_id=c.id)) then raise exception 'Exact reversed predecessor and same distribution required';end if;
 if exists(select 1 from public.distribution_source_commits c where ((c.user_id=u and c.portfolio_id=(r.manifest->>'portfolio_id')::uuid and c.reference=r.manifest->>'reference') or (c.document_sha=r.manifest->>'document_sha' and c.ordinal=r.manifest->>'ordinal')) and (not exists(select 1 from public.distribution_source_reversals z where z.id=c.id) or r.manifest->>'supersedes_id' is null)) then raise exception 'Duplicate source identity or distribution reference';end if;
 if exists(select 1 from jsonb_array_elements(m) x join public.distribution_source_book_members b on b.id=(x.value->>'id')::uuid where not exists(select 1 from public.distribution_source_reversals z where z.id=b.commit_id)) then raise exception 'Original book row already attributed';end if;
 insert into public.distribution_source_commits(id,user_id,portfolio_id,reference,document_sha,ordinal,facts,supersedes_id) values(p_id,u,(r.manifest->>'portfolio_id')::uuid,r.manifest->>'reference',r.manifest->>'document_sha',r.manifest->>'ordinal',e||jsonb_build_object('instrument',r.manifest->>'instrument','posted_date',r.manifest->>'posted_date','observed_date',r.manifest->>'observed_date','linked_book_rows',jsonb_array_length(m),'book_status',case when jsonb_array_length(m)>0 then 'linked_existing_no_new_posting' else 'source_only_no_book_claim' end),(r.manifest->>'supersedes_id')::uuid);
 for x in select value from jsonb_array_elements(m) loop insert into public.distribution_source_book_members values((x->>'id')::uuid,p_id,x->'snapshot',x->>'kind');end loop;
 return jsonb_build_object('status','committed','financial_posting',false,'existing_book_rows',jsonb_array_length(m));end$$;
create function public.distribution_reverse(p_id uuid,p_reason text,p_confirmed boolean) returns jsonb language plpgsql security definer set search_path='' as $$declare u uuid:=auth.uid();begin if not public.exception_owner(u) or p_confirmed is distinct from true or not exists(select 1 from public.distribution_source_commits c where c.id=p_id and c.user_id=u and public.distribution_owner_portfolio(u,c.portfolio_id)) then raise exception 'Approved original owner review required';end if;perform pg_advisory_xact_lock(hashtextextended(u::text,0));insert into public.distribution_source_reversals values(p_id,u,trim(p_reason)) on conflict(id) do nothing;return jsonb_build_object('status','reversed','financial_posting',false);end$$;
create function public.read_my_distribution_lifecycle() returns jsonb language sql stable security definer set search_path='' as $$select case when public.exception_owner(auth.uid()) then coalesce(jsonb_agg(c.facts||jsonb_build_object('id',c.id,'reference',c.reference,'portfolio_id',c.portfolio_id,'document_sha',c.document_sha,'ordinal',c.ordinal,'status',case when r.id is not null then 'reversed' when exists(select 1 from public.distribution_source_book_members m left join public.investment_transactions t on t.id=m.id where m.commit_id=c.id and (t.id is null or to_jsonb(t)-'updated_at' is distinct from m.snapshot)) then 'stale' else 'reviewed' end) order by c.created_at,c.id),'[]'::jsonb) else '[]'::jsonb end from public.distribution_source_commits c left join public.distribution_source_reversals r on r.id=c.id where c.user_id=auth.uid() and public.distribution_owner_portfolio(auth.uid(),c.portfolio_id)$$;
create function public.guard_distribution_book() returns trigger language plpgsql security definer set search_path='' as $$begin if exists(select 1 from public.distribution_source_book_members m where m.id=old.id and not exists(select 1 from public.distribution_source_reversals r where r.id=m.commit_id)) and (tg_op='DELETE' or to_jsonb(new)-'updated_at' is distinct from to_jsonb(old)-'updated_at') then raise exception 'Reverse reviewed distribution attribution before editing its original row';end if;if tg_op='DELETE' then return old;end if;return new;end$$;
create trigger guard_reviewed_distribution_book before update or delete on public.investment_transactions for each row execute function public.guard_distribution_book();
revoke all on function public.distribution_decimal(jsonb,text,boolean),public.distribution_economics(jsonb),public.distribution_owner_portfolio(uuid,uuid),public.distribution_book(uuid,jsonb),public.guard_distribution_book() from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
revoke all on function public.distribution_retain(uuid,uuid,jsonb,bytea),public.distribution_confirm(uuid,text,bytea),public.distribution_commit(uuid,text,boolean),public.distribution_reverse(uuid,text,boolean),public.read_my_distribution_lifecycle() from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.distribution_retain(uuid,uuid,jsonb,bytea) to finova_source_custodian;
grant execute on function public.distribution_confirm(uuid,text,bytea) to finova_source_reviewer;
grant execute on function public.distribution_commit(uuid,text,boolean),public.distribution_reverse(uuid,text,boolean),public.read_my_distribution_lifecycle() to authenticated;
create function public.read_my_pending_distribution_reviews() returns jsonb language sql stable security definer set search_path='' as $$select case when public.exception_owner(auth.uid()) then coalesce(jsonb_agg(public.distribution_economics(r.manifest)||jsonb_build_object('id',r.id,'digest',r.digest,'instrument',r.manifest->>'instrument','reference',r.manifest->>'reference','posted_date',r.manifest->>'posted_date','observed_date',r.manifest->>'observed_date','status','awaiting_owner_confirmation','financial_posting',false) order by r.created_at),'[]'::jsonb) else '[]'::jsonb end from public.distribution_source_reviews r join public.distribution_source_confirmations k on k.id=r.id and k.digest=r.digest and k.reviewer not in(r.intake_actor,r.user_id) where r.user_id=auth.uid() and public.distribution_owner_portfolio(auth.uid(),(r.manifest->>'portfolio_id')::uuid) and not exists(select 1 from public.distribution_source_commits c where c.id=r.id)$$;
revoke all on function public.read_my_pending_distribution_reviews() from public,anon,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.read_my_pending_distribution_reviews() to authenticated;


-- 018 recovered_exceptional_economic_recognition
-- TEST ONLY: independent evidence permits neutral classification of existing
-- booked refundable principal and fully same-date cancelled charges only.
-- No transaction is inserted, amount/date/account is changed, or asset created.
create table public.exception_economic_reviews(id uuid primary key,user_id uuid not null references auth.users(id),intake_actor uuid not null references auth.users(id),case_id uuid not null references public.exceptional_movement_cases(id),plan jsonb not null,projection jsonb not null,digest text not null,check(user_id<>intake_actor));
create table public.exception_economic_confirmations(id uuid primary key references public.exception_economic_reviews(id),reviewer_actor uuid not null references auth.users(id),digest text not null);
create table public.exception_economic_commits(id uuid primary key references public.exception_economic_reviews(id),user_id uuid not null references auth.users(id),case_id uuid not null references public.exceptional_movement_cases(id),digest text not null,created_at timestamptz not null default clock_timestamp());
create table public.exception_economic_members(review_id uuid not null references public.exception_economic_commits(id),user_id uuid not null references auth.users(id),event_id uuid not null unique references public.exceptional_movement_evidence(id),transaction_id uuid not null unique references public.transactions(id),before_book jsonb not null,expected_book jsonb not null,primary key(review_id,event_id));
create table public.exception_economic_reversals(review_id uuid primary key references public.exception_economic_commits(id),user_id uuid not null references auth.users(id),reason text not null check(length(trim(reason)) between 1 and 300));
do $$declare t text;begin foreach t in array array['exception_economic_reviews','exception_economic_confirmations','exception_economic_commits','exception_economic_members','exception_economic_reversals'] loop execute format('alter table public.%I enable row level security',t);execute format('revoke all on public.%I from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer',t);execute format('create trigger immutable_exception_economic before update or delete on public.%I for each row execute function public.deny_exception_movement_mutation()',t);end loop;end$$;
create function public.exception_economic_reserved(c text) returns boolean language sql immutable set search_path='' as $$select lower(trim(coalesce(c,''))) in ('exceptional verified principal','exceptional cancelled payment')$$;
revoke all on function public.exception_economic_reserved(text) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.exception_economic_other_claim(t uuid,h text,d text,o text) returns boolean language plpgsql stable security definer set search_path='' as $$declare tbl text;hit boolean;begin
 foreach tbl in array array['third_party_reimbursement_claims','recovered_bank_scope_rows','recovered_bank_scope_legacy','recovered_complete_bank_economic_members','recovered_complete_bank_economic_legacy','recovered_rajhi_card_peer_members','recovered_rajhi_card_peer_legacy','recovered_own_bank_peer_members','recovered_own_bank_peer_legacy','recovered_atm_duplicate_members','recovered_atm_duplicate_legacy','recovered_native_bank_repair_members','recovered_native_bank_repair_legacy','recovered_native_bank_payroll_components','recovered_native_bank_payroll_legacy','recovered_merged_expense_legacy','recovered_merged_expense_new_members','recovered_merged_expense_transitions','recovered_card_issuer_groups','recovered_card_issuer_occurrences','recovered_card_issuer_legacy','recovered_card_export_members','recovered_card_export_legacy','recovered_card_merchant_reattribution_members','recovered_bnpl_lifecycle_members'] loop
 if to_regclass('public.'||tbl) is not null then execute format('select exists(select 1 from public.%I z where to_jsonb(z)->>''transaction_id''=$1::text or to_jsonb(z)->>''source_hash''=$2 or to_jsonb(z)->>''obligation_hash''=$2 or (to_jsonb(z)->>''document_sha256''=$3 and to_jsonb(z)->>''source_ordinal''=$4))',tbl) into hit using t,h,d,o;if hit then return true;end if;end if;
 end loop;return false;
end$$;
revoke all on function public.exception_economic_other_claim(uuid,text,text,text) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.exception_economic_shared_or_locked(u uuid,t public.transactions) returns boolean language sql stable security definer set search_path='' as $$select
 exists(select 1 from public.account_shares where account_id=t."accountId") or exists(select 1 from public.budget_shared_transactions where source_transaction_id=t.id) or exists(select 1 from public.budget_shares where (owner_user_id=u or shared_with_user_id=u) and (category is null or lower(trim(category)) in('all',lower(trim(coalesce(t."budgetCategory",t.budget_category,t.category,'')))))) or exists(select 1 from public.period_locks where user_id=u and year_month in(to_char(t.date,'YYYY-MM'),to_char(timezone('Asia/Riyadh',now())::date,'YYYY-MM'))) or exists(select 1 from public.rewards_tx_links where financial_tx_id=t.id::text)$$;
revoke all on function public.exception_economic_shared_or_locked(uuid,public.transactions) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.exception_economic_book_current(e public.exceptional_movement_evidence,t jsonb) returns boolean language plpgsql stable security definer set search_path='' as $$declare m public.exception_economic_members%rowtype;begin
 select * into m from public.exception_economic_members x where x.event_id=e.id and x.user_id=e.user_id and not exists(select 1 from public.exception_economic_reversals z where z.review_id=x.review_id);
 if found then return t-'updated_at'=m.expected_book;end if;return t-'updated_at'=e.source_snapshot-'updated_at';
end$$;
revoke all on function public.exception_economic_book_current(public.exceptional_movement_evidence,jsonb) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.exception_economic_project(u uuid,p jsonb) returns jsonb language plpgsql stable security definer set search_path='' as $$
declare c public.exceptional_movement_cases%rowtype;e public.exceptional_movement_evidence%rowtype;t public.transactions%rowtype;v jsonb:='[]';m text;cat text;n bigint:=0;received bigint:=0;reversed bigint:=0;first_date date;total int:=0;docs text[];pre jsonb;
begin
 if not public.exception_owner(u) or jsonb_typeof(p) is distinct from 'object' or jsonb_typeof(p->'documents') is distinct from 'array' or coalesce(p->>'basis_sha','')!~'^[a-f0-9]{64}$' then raise exception 'Independent exact principal/final settlement evidence required';end if;
 select * into c from public.exceptional_movement_cases where id=(p->>'case_id')::uuid and user_id=u;
 if not found or c.settlement_unknown then raise exception 'Unverified settlement remains source review only';end if;
 m:=p->>'mode';if m='refundable_principal' and c.kind in('insurance_refundable','security_deposit','lending') then cat:='Exceptional verified principal';elsif m='same_day_full_cancellation' and c.kind in('merchant_refund','charge_dispute') then cat:='Exceptional cancelled payment';else raise exception 'Only verified principal or fully same-date cancellation can be recognized safely';end if;
 select array_agg(value->>'sha') into docs from jsonb_array_elements(p->'documents');if p->>'basis_sha'<>all(docs) then raise exception 'Independent contract or final issuer outcome proof required';end if;
 for e in select * from public.exceptional_movement_evidence z where z.case_id=c.id and z.user_id=u and not exists(select 1 from public.exceptional_movement_evidence_voids w where w.id=z.id) order by source_date,id loop
  total:=total+1;
  if e.kind not in('outlay','return','cash_reversal') or e.source_basis<>'owner_verified_existing_book' or e.transaction_id is null or e.document_sha<>all(docs) or e.document_sha=p->>'basis_sha' then raise exception 'Every economic movement requires separate exact existing booked source and independent terms';end if;
  select * into t from public.transactions where id=e.transaction_id and user_id=u and status='Approved';
  if not found or not public.exception_economic_book_current(e,to_jsonb(t)) or t.date<>e.source_date or t.amount*100<>(case when e.kind='return' then e.amount_minor else -e.amount_minor end) or not exists(select 1 from public.accounts a where a.id=t."accountId" and a.user_id=u and a.currency='SAR' and lower(a.type) in('bank','checking','cash','credit','credit card','debit','savings')) or coalesce(t."transferGroupId",t.transfer_group_id) is not null or coalesce(t."transferRole",t.transfer_role) is not null or coalesce(t."recurringId",t.recurring_id) is not null or t.reconciliation_adjustment_id is not null or t.historical_transfer_restoration_id is not null or t.historical_false_transfer_reclassification_id is not null or coalesce(t.note,'') ilike '%__FINOVA_SPLITS__%' or coalesce(t.note,'') ilike '%installment%' or public.exception_economic_shared_or_locked(u,t) or public.exception_economic_other_claim(t.id,e.source_hash,e.document_sha,e.ordinal) then raise exception 'Stale, source-claimed, split, shared, locked or non-personal source remains held';end if;
  if e.kind='outlay' then n:=n+e.amount_minor;elsif e.kind='return' then received:=received+e.amount_minor;else reversed:=reversed+e.amount_minor;end if;
  if first_date is null then first_date:=e.source_date;end if;if m='same_day_full_cancellation' and first_date<>e.source_date then raise exception 'Cross-date refund requires signed expense period policy and consumer migration';end if;
  if exists(select 1 from public.exception_economic_members z where z.event_id=e.id) then if not exists(select 1 from public.exception_economic_members z where z.event_id=e.id and not exists(select 1 from public.exception_economic_reversals w where w.review_id=z.review_id)) then raise exception 'Reversed recognition requires new reviewed successor';end if;continue;end if;
  if public.exception_economic_reserved(t.category) or lower(trim(coalesce(t.category,''))) in('transfer','transfers','third-party outlay','third-party reimbursement','source movement (classification held)','reconciliation adjustment','rewards statement credit','rewards cash deposit','reimbursement (original bill unmatched)') then raise exception 'Existing special accounting classification remains held';end if;
  pre:=to_jsonb(t)-'updated_at';v:=v||jsonb_build_array(jsonb_build_object('event_id',e.id,'transaction_id',t.id,'before_book',pre,'expected_book',pre||jsonb_build_object('category',cat,'budgetCategory',null,'budget_category',null,'category_id',null,'subcategory',null)));
 end loop;
 if total=0 or n<=0 or received-reversed<0 or received-reversed>n or (m='same_day_full_cancellation' and received-reversed<>n) or jsonb_array_length(v)=0 then raise exception 'Partial ordinary refund, unverified/excess return, or no distinct new source remains held';end if;
 return jsonb_build_object('case_id',c.id,'mode',m,'members',v,'outlay_minor',n::text,'returned_minor',(received-reversed)::text,'outstanding_principal_minor',(n-received+reversed)::text,'new_cash_posting',false,'recognized_asset',false);
end$$;
revoke all on function public.exception_economic_project(uuid,jsonb) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.exception_economic_check_docs(p jsonb,bs bytea[]) returns void language plpgsql immutable set search_path='' as $$declare x jsonb;i int:=0;h text;seen text[]:='{}';begin if jsonb_typeof(p->'documents') is distinct from 'array' or cardinality(bs)<>jsonb_array_length(p->'documents') or cardinality(bs)<2 then raise exception 'Original source and separate contract/final outcome bytes required';end if;for x in select value from jsonb_array_elements(p->'documents') loop i:=i+1;h:=encode(sha256(bs[i]),'hex');if h is distinct from x->>'sha' or h=any(seen) then raise exception 'Original source proof mismatch';end if;seen:=array_append(seen,h);end loop;end$$;
revoke all on function public.exception_economic_check_docs(jsonb,bytea[]) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.exception_economic_retain(p_id uuid,p_owner uuid,p_plan jsonb,p_docs bytea[]) returns text language plpgsql security definer set search_path='' as $$declare a uuid:=auth.uid();v jsonb;d text;begin if a is null or a=p_owner then raise exception 'Independent intake required';end if;perform public.exception_economic_check_docs(p_plan,p_docs);v:=public.exception_economic_project(p_owner,p_plan);d:=encode(sha256(convert_to(jsonb_build_array(p_owner,p_plan,v)::text,'UTF8')),'hex');insert into public.exception_economic_reviews values(p_id,p_owner,a,(p_plan->>'case_id')::uuid,p_plan,v,d);return d;end$$;
revoke all on function public.exception_economic_retain(uuid,uuid,jsonb,bytea[]) from public,anon,authenticated,service_role,finova_source_reviewer;grant execute on function public.exception_economic_retain(uuid,uuid,jsonb,bytea[]) to finova_source_custodian;
create function public.exception_economic_confirm(p_id uuid,p_digest text,p_docs bytea[]) returns void language plpgsql security definer set search_path='' as $$declare r public.exception_economic_reviews%rowtype;a uuid:=auth.uid();begin select * into r from public.exception_economic_reviews where id=p_id;if not found or a is null or a in(r.user_id,r.intake_actor) or r.digest is distinct from p_digest then raise exception 'Independent reviewer required';end if;perform public.exception_economic_check_docs(r.plan,p_docs);if public.exception_economic_project(r.user_id,r.plan) is distinct from r.projection then raise exception 'Reviewed exact book changed';end if;insert into public.exception_economic_confirmations values(p_id,a,p_digest);end$$;
revoke all on function public.exception_economic_confirm(uuid,text,bytea[]) from public,anon,authenticated,service_role,finova_source_custodian;grant execute on function public.exception_economic_confirm(uuid,text,bytea[]) to finova_source_reviewer;
create function public.guard_exception_economic_transaction() returns trigger language plpgsql security definer set search_path='' as $$declare m public.exception_economic_members%rowtype;begin
 if tg_op='INSERT' then if public.exception_economic_reserved(new.category) then raise exception 'Use independently verified exceptional recognition';end if;return new;end if;
 select * into m from public.exception_economic_members where transaction_id=old.id;
 if found then
  if tg_op='DELETE' then raise exception 'Immutable exceptional recognition history';end if;
  if exists(select 1 from public.exception_economic_reversals where review_id=m.review_id) then if to_jsonb(old)-'updated_at'=m.expected_book and to_jsonb(new)-'updated_at'=m.before_book then return new;end if;if not public.exception_economic_reserved(old.category) and not public.exception_economic_reserved(new.category) then return new;end if;end if;
  if not exists(select 1 from public.exception_economic_reversals where review_id=m.review_id) and to_jsonb(old)-'updated_at'=m.before_book and to_jsonb(new)-'updated_at'=m.expected_book then return new;end if;
  raise exception 'Reverse independently verified exceptional recognition first';
 end if;
 if tg_op='DELETE' then return old;end if;if public.exception_economic_reserved(new.category) or public.exception_economic_reserved(old.category) then raise exception 'Use independently reviewed exceptional recognition';end if;return new;
end$$;
revoke all on function public.guard_exception_economic_transaction() from public,anon,authenticated,service_role;create trigger guard_exception_economic_transaction before insert or update or delete on public.transactions for each row execute function public.guard_exception_economic_transaction();
create function public.exception_economic_apply(p_id uuid,p_digest text) returns jsonb language plpgsql security definer set search_path='' as $$declare u uuid:=auth.uid();r public.exception_economic_reviews%rowtype;v jsonb;x jsonb;t public.transactions%rowtype;begin
 if not public.exception_owner(u) then raise exception 'Approved owner required';end if;perform pg_advisory_xact_lock(hashtextextended(u::text,0));lock table public.accounts,public.transactions,public.account_shares,public.budget_shares,public.budget_shared_transactions,public.period_locks,public.rewards_tx_links,public.exceptional_movement_evidence,public.exceptional_movement_evidence_voids,public.exception_economic_members in share row exclusive mode;select * into r from public.exception_economic_reviews where id=p_id and user_id=u and digest=p_digest;
 if not found or not exists(select 1 from public.exception_economic_confirmations f where f.id=p_id and f.digest=p_digest and f.reviewer_actor not in(u,r.intake_actor)) then raise exception 'Independent reviewed owner authorization required';end if;
 if exists(select 1 from public.exception_economic_commits where id=p_id) then return jsonb_build_object('status','already_applied','new_cash_posting',false,'recognized_asset',false);end if;
 v:=public.exception_economic_project(u,r.plan);if v is distinct from r.projection then raise exception 'Reviewed financial preimage stale';end if;insert into public.exception_economic_commits(id,user_id,case_id,digest) values(p_id,u,r.case_id,p_digest);
 for x in select value from jsonb_array_elements(v->'members') loop
 insert into public.exception_economic_members values(p_id,u,(x->>'event_id')::uuid,(x->>'transaction_id')::uuid,x->'before_book',x->'expected_book');
 update public.transactions set category=x->'expected_book'->>'category',"budgetCategory"=null,budget_category=null,category_id=null,subcategory=null where id=(x->>'transaction_id')::uuid and user_id=u returning * into t;if not found or to_jsonb(t)-'updated_at' is distinct from x->'expected_book' then raise exception 'Atomic classification changed unrelated fields';end if;
 end loop;return v||jsonb_build_object('status','applied');
end$$;
revoke all on function public.exception_economic_apply(uuid,text) from public,anon,service_role,finova_source_custodian,finova_source_reviewer;grant execute on function public.exception_economic_apply(uuid,text) to authenticated;
create function public.exception_economic_reverse(p_id uuid,p_reason text,p_confirmed boolean) returns jsonb language plpgsql security definer set search_path='' as $$declare u uuid:=auth.uid();c public.exception_economic_commits%rowtype;m public.exception_economic_members%rowtype;t public.transactions%rowtype;prior public.transactions%rowtype;begin
 if not public.exception_owner(u) or p_confirmed is distinct from true then raise exception 'Owner exact correction required';end if;perform pg_advisory_xact_lock(hashtextextended(u::text,0));lock table public.accounts,public.transactions,public.account_shares,public.budget_shares,public.budget_shared_transactions,public.period_locks,public.rewards_tx_links,public.exception_economic_members in share row exclusive mode;select * into c from public.exception_economic_commits where id=p_id and user_id=u;if not found then raise exception 'Owner recognition required';end if;
 if exists(select 1 from public.exception_economic_reversals where review_id=p_id) then return jsonb_build_object('status','already_reversed','new_cash_posting',false);end if;
 if exists(select 1 from public.exception_economic_commits x where x.case_id=c.case_id and (x.created_at,x.id)>(c.created_at,c.id) and not exists(select 1 from public.exception_economic_reversals v where v.review_id=x.id)) then raise exception 'Reverse other dependent recognition batches before this case';end if;
 for m in select * from public.exception_economic_members where review_id=p_id loop select * into t from public.transactions where id=m.transaction_id and user_id=u;prior:=jsonb_populate_record(null::public.transactions,m.before_book);if not found or to_jsonb(t)-'updated_at' is distinct from m.expected_book or public.exception_economic_shared_or_locked(u,t) or public.exception_economic_shared_or_locked(u,prior) then raise exception 'Current classification or original shared/locked budget changed';end if;end loop;
 insert into public.exception_economic_reversals values(p_id,u,trim(p_reason));
 for m in select * from public.exception_economic_members where review_id=p_id loop prior:=jsonb_populate_record(null::public.transactions,m.before_book);update public.transactions set category=prior.category,"budgetCategory"=prior."budgetCategory",budget_category=prior.budget_category,category_id=prior.category_id,subcategory=prior.subcategory where id=m.transaction_id and user_id=u returning * into t;if not found or to_jsonb(t)-'updated_at' is distinct from m.before_book then raise exception 'Atomic original book restoration failed';end if;end loop;
 return jsonb_build_object('status','reversed','new_cash_posting',false);
end$$;
revoke all on function public.exception_economic_reverse(uuid,text,boolean) from public,anon,service_role,finova_source_custodian,finova_source_reviewer;grant execute on function public.exception_economic_reverse(uuid,text,boolean) to authenticated;
-- The source-review display remains authoritative after recognized metadata only.
create or replace function public.exception_list_cases() returns jsonb language plpgsql stable security definer set search_path='' as $$
declare u uuid:=auth.uid();c record;out jsonb:='[]';v jsonb;a bigint;b bigint;offsetn bigint;loss bigint;unlinked bigint;own bigint;rev bigint;stale boolean;uncertain boolean;
begin if not public.exception_owner(u) then return out;end if;
 for c in select * from public.exceptional_movement_cases where user_id=u order by label,id loop
  select coalesce(jsonb_agg(jsonb_build_object('id',e.id,'kind',e.kind,'amount_minor',e.amount_minor::text,'source_date',e.source_date,'label',e.label,'source_basis',e.source_basis,'transaction_id',e.transaction_id,'voided',v.id is not null) order by e.source_date,e.id),'[]'),
   coalesce(sum(e.amount_minor)filter(where e.kind='outlay' and v.id is null),0),coalesce(sum(e.amount_minor)filter(where e.kind='return' and v.id is null),0),
   coalesce(sum(e.amount_minor)filter(where e.kind='noncash_offset' and v.id is null),0),coalesce(sum(e.amount_minor)filter(where e.kind='forfeit' and v.id is null),0),coalesce(sum(e.amount_minor)filter(where e.kind='unlinked_receipt' and v.id is null),0),coalesce(sum(e.amount_minor)filter(where e.kind='own_share' and v.id is null),0),coalesce(sum(e.amount_minor)filter(where e.kind='cash_reversal' and v.id is null),0),
   coalesce(bool_or(v.id is null and e.transaction_id is not null and (t.id is null or not public.exception_economic_book_current(e,to_jsonb(t)))),false)
   into v,a,b,offsetn,loss,unlinked,own,rev,stale from public.exceptional_movement_evidence e left join public.exceptional_movement_evidence_voids v on v.id=e.id left join public.transactions t on t.id=e.transaction_id and t.user_id=u where e.case_id=c.id and e.user_id=u;
  uncertain:=c.settlement_unknown or stale or unlinked>0 or a=0;
  out:=out||jsonb_build_array(jsonb_build_object('id',c.id,'kind',c.kind,'label',c.label,'memo',c.memo,'events',v,'state',case when stale then 'stale' when uncertain then 'evidence_or_settlement_held' when b-rev+offsetn+loss>a then 'excess_review' when b-rev+offsetn+loss=a then 'settled' when b-rev+offsetn+loss>0 then 'partial' else 'open' end,'outlay_minor',case when stale then null else a::text end,'returned_minor',case when stale then null else (b-rev)::text end,'offset_minor',case when stale then null else offsetn::text end,'forfeit_minor',case when stale then null else loss::text end,'unlinked_minor',case when stale then null else unlinked::text end,'own_share_minor',case when stale then null else own::text end,'remaining_minor',case when uncertain then null else greatest(a-b+rev-offsetn-loss,0)::text end,'excess_minor',case when uncertain then null else greatest(b-rev+offsetn+loss-a,0)::text end,'financial_posting',false,'account_close_blocked',false));
 end loop;return out;end$$;
create function public.exception_economic_status() returns jsonb language plpgsql stable security definer set search_path='' as $$declare u uuid:=auth.uid();x record;c jsonb;out jsonb:='[]';stale boolean;principal boolean;remaining text;unrecognized boolean;begin
 if not public.exception_owner(u) then return out;end if;
 for x in select r.id,r.case_id,r.plan,r.projection,exists(select 1 from public.exception_economic_commits z where z.id=r.id) applied,exists(select 1 from public.exception_economic_reversals z where z.review_id=r.id) reversed from public.exception_economic_reviews r join public.exception_economic_confirmations f on f.id=r.id and f.digest=r.digest and f.reviewer_actor not in(u,r.intake_actor) where r.user_id=u loop
  select value into c from jsonb_array_elements(public.exception_list_cases()) where value->>'id'=x.case_id::text;
  principal:=x.plan->>'mode'='refundable_principal';remaining:=c->>'remaining_minor';unrecognized:=exists(select 1 from public.exceptional_movement_evidence e where e.user_id=u and e.case_id=x.case_id and not exists(select 1 from public.exceptional_movement_evidence_voids z where z.id=e.id) and not exists(select 1 from public.exception_economic_members m where m.event_id=e.id and not exists(select 1 from public.exception_economic_reversals r where r.review_id=m.review_id)));stale:=c->>'state'='stale' or (x.applied and not x.reversed and exists(select 1 from public.exception_economic_members m left join public.transactions t on t.id=m.transaction_id where m.review_id=x.id and (t.id is null or to_jsonb(t)-'updated_at' is distinct from m.expected_book)));
  out:=out||jsonb_build_array(jsonb_build_object('review_id',x.id,'case_id',x.case_id,'mode',x.plan->>'mode','status',case when x.reversed then 'reversed' when stale then 'stale' when x.applied then 'applied' else 'reviewed' end,'digest',(select digest from public.exception_economic_reviews where id=x.id),'outstanding_principal_minor',case when principal then remaining else null end,'unvalued_principal_held',principal and x.applied and not x.reversed and (remaining is null or remaining::bigint>0 or c->>'state'='excess_review'),'unresolved_recognition_held',x.applied and not x.reversed and (stale or unrecognized),'recognized_asset',false,'new_cash_posting',false));
 end loop;return out;end$$;
revoke all on function public.exception_economic_status() from public,anon,service_role,finova_source_custodian,finova_source_reviewer;grant execute on function public.exception_economic_status() to authenticated;

-- Preserve active accounting classifications if a later source review or owner
-- tries to void/reclaim the same previously reviewed source.
create function public.guard_exception_economic_void() returns trigger language plpgsql security definer set search_path='' as $$begin if exists(select 1 from public.exception_economic_members m where m.event_id=new.id and not exists(select 1 from public.exception_economic_reversals z where z.review_id=m.review_id)) then raise exception 'Reverse verified economic recognition before voiding its source review';end if;return new;end$$;
revoke all on function public.guard_exception_economic_void() from public,anon,authenticated,service_role;create trigger guard_exception_economic_void before insert on public.exceptional_movement_evidence_voids for each row execute function public.guard_exception_economic_void();
create function public.guard_exception_economic_source_claim() returns trigger language plpgsql security definer set search_path='' as $$declare j jsonb:=to_jsonb(new);begin if exists(select 1 from public.exception_economic_members m join public.exceptional_movement_evidence e on e.id=m.event_id where not exists(select 1 from public.exception_economic_reversals z where z.review_id=m.review_id) and (m.transaction_id::text=j->>'transaction_id' or e.source_hash=j->>'source_hash' or e.source_hash=j->>'obligation_hash' or (e.document_sha=j->>'document_sha256' and e.ordinal=j->>'source_ordinal'))) then raise exception 'Independently recognized exceptional movement cannot be claimed again';end if;return new;end$$;
revoke all on function public.guard_exception_economic_source_claim() from public,anon,authenticated,service_role;
do $$declare t text;begin foreach t in array array['third_party_reimbursement_claims','recovered_bank_scope_rows','recovered_bank_scope_legacy','recovered_complete_bank_economic_members','recovered_complete_bank_economic_legacy','recovered_rajhi_card_peer_members','recovered_rajhi_card_peer_legacy','recovered_own_bank_peer_members','recovered_own_bank_peer_legacy','recovered_atm_duplicate_members','recovered_atm_duplicate_legacy','recovered_native_bank_repair_members','recovered_native_bank_repair_legacy','recovered_native_bank_payroll_components','recovered_native_bank_payroll_legacy','recovered_merged_expense_legacy','recovered_merged_expense_new_members','recovered_merged_expense_transitions','recovered_card_issuer_groups','recovered_card_issuer_occurrences','recovered_card_issuer_legacy','recovered_card_export_members','recovered_card_export_legacy','recovered_card_merchant_reattribution_members','recovered_bnpl_lifecycle_members'] loop if to_regclass('public.'||t) is not null then execute format('create trigger guard_exception_economic_source_claim before insert on public.%I for each row execute function public.guard_exception_economic_source_claim()',t);end if;end loop;end$$;


-- 019 finova_native_fund_lifecycle
-- TEST ONLY. Independently reviewed native fund order/cash/unit custody replay.
-- Source-period authority only: no provider order, raw posting, or consolidated ROI.
create table public.finova_fund_source_reviews(id uuid primary key,user_id uuid not null references auth.users(id),portfolio_id uuid not null references public.investment_portfolios(id),custodian uuid not null,manifest jsonb not null,digest text not null,created_at timestamptz not null default clock_timestamp());
create table public.finova_fund_source_confirmations(id uuid primary key references public.finova_fund_source_reviews(id),reviewer uuid not null,digest text not null);
create table public.finova_fund_source_commits(id uuid primary key references public.finova_fund_source_reviews(id),user_id uuid not null references auth.users(id),portfolio_id uuid not null references public.investment_portfolios(id),instrument text not null,period_start date not null,cutoff date not null,predecessor uuid unique references public.finova_fund_source_commits(id),result jsonb not null,created_at timestamptz not null default clock_timestamp());
do $$declare t text;begin foreach t in array array['finova_fund_source_reviews','finova_fund_source_confirmations','finova_fund_source_commits'] loop execute format('alter table public.%I enable row level security',t);execute format('revoke all on public.%I from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer',t);execute format('create trigger immutable_fund_source before update or delete on public.%I for each row execute function public.deny_exception_movement_mutation()',t);end loop;end$$;
create function public.finova_fund_decimal(j jsonb,k text) returns numeric language plpgsql immutable set search_path='' as $$declare s text:=j->>k;begin if jsonb_typeof(j->k) is distinct from 'string' or s!~'^[0-9]{1,18}([.][0-9]{1,18})?$' then raise exception 'Exact native decimal required: %',k;end if;return s::numeric;end$$;
create function public.finova_fund_date(j jsonb,k text) returns date language plpgsql immutable set search_path='' as $$declare s text:=j->>k;begin if coalesce(s,'')!~'^\d{4}-\d{2}-\d{2}$' then raise exception 'Exact source date required: %',k;end if;return s::date;end$$;
create function public.finova_fund_occurrence(j jsonb,docs text[]) returns text language plpgsql immutable set search_path='' as $$declare sha text:=j->>'document_sha';ord text:=j->>'ordinal';begin if sha is null or not sha=any(docs) or coalesce(ord,'')!~'^[A-Za-z0-9._:-]{1,120}$' then raise exception 'Original source occurrence required';end if;return sha||':'||ord;end$$;
create function public.finova_fund_project(m jsonb) returns jsonb language plpgsql stable set search_path='' as $$
declare cur text:=m->>'currency';instrument text:=m->>'instrument';lo date;hi date;op jsonb:=m->'opening';cl jsonb:=m->'closing';docs text[];seen text[]:='{}';src text;e jsonb;l jsonb;lots jsonb:='[]';orders jsonb:='{}';execs jsonb:='{}';credits jsonb:='{}';funds jsonb:='{}';ord jsonb;x jsonb;ref text;k text;id_ text;d date;prior date;seq int:=0;
 cash numeric;qty numeric:=0;opening_value numeric;closing_value numeric;contrib numeric:=0;withdrawn numeric:=0;divgross numeric:=0;divnet numeric:=0;taxes numeric:=0;fees numeric:=0;subcash numeric:=0;redcash numeric:=0;reinvestcash numeric:=0;opening_basis jsonb:=public.rbr_rat(0);basis jsonb:=public.rbr_rat(0);realized jsonb:=public.rbr_rat(0);lotbasis jsonb;consumed jsonb;remainbasis jsonb;unitbasis jsonb;rest numeric;take numeric;gross numeric;fee numeric;tax numeric;net numeric;units numeric;price numeric;v numeric;need numeric;returned numeric;pending int;gain numeric;denom numeric;mark numeric;openmark numeric;rows jsonb:='[]';newlots jsonb;months jsonb;beforelots jsonb;beforeqty numeric;realized_delta jsonb;earned_delta jsonb;earned_total jsonb:=public.rbr_rat(0);settled_month_map jsonb:='{}';earned_month_map jsonb:='{}';settled_cycle_map jsonb:='{}';earned_cycle_map jsonb:='{}';cycles jsonb;cycleout jsonb:='[]';cyclekey text;earned_complete boolean:=true;earned_date date;monthkey text;monthrow jsonb;monthout jsonb:='[]';lastsettled text;price_kind text;price_dp int;halfstep numeric;price_ratio jsonb;display_residual numeric;execution_ref text;remaining_units numeric;remaining_gross numeric;remaining_fee numeric;remaining_net numeric;targetlot jsonb;
begin
 if cur not in('SAR','USD','EUR','GBP','AED','KWD','BHD','OMR','QAR','JPY','CHF','CAD','AUD','HKD','SGD') or cur is null or coalesce(instrument,'')!~'^[A-Za-z0-9._:-]{1,80}$' or jsonb_typeof(op) is distinct from 'object' or jsonb_typeof(cl) is distinct from 'object' or jsonb_typeof(m->'events') is distinct from 'array' or jsonb_array_length(m->'events')>500 or jsonb_typeof(op->'lots') is distinct from 'array' or jsonb_typeof(m->'documents') is distinct from 'array' then raise exception 'Exact native fund source scope required';end if;
 lo:=public.finova_fund_date(m,'period_start');hi:=public.finova_fund_date(m,'cutoff');if lo>hi or extract(year from lo)<>extract(year from hi) or lo<>make_date(extract(year from lo)::int,1,1) or hi>timezone('Asia/Riyadh',now())::date then raise exception 'Dated calendar-year source scope required';end if;
 select array_agg(value->>'sha') into docs from jsonb_array_elements(m->'documents');
 src:=public.finova_fund_occurrence(op,docs);seen:=array_append(seen,src);if public.finova_fund_date(op,'date')<>lo or op->>'opening_scope' is distinct from 'start_of_day' or op->'no_open_orders' is distinct from 'true'::jsonb then raise exception 'Explicit opening date and opening pending-order coverage required';end if;
 if op->>'mark_authority' is distinct from 'provider_total' or cl->>'mark_authority' is distinct from 'provider_total' then raise exception 'Independent source valuation total required';end if;cash:=public.finova_fund_decimal(op,'cash');openmark:=public.finova_fund_decimal(op,'mark');opening_value:=cash+openmark;
 for l in select value from jsonb_array_elements(op->'lots') loop
  src:=public.finova_fund_occurrence(l,docs);if src=any(seen) then raise exception 'Duplicate opening occurrence';end if;seen:=array_append(seen,src);
  units:=public.finova_fund_decimal(l,'units');v:=public.finova_fund_decimal(l,'basis');if units<=0 or public.finova_fund_date(l,'date')>=lo or (jsonb_array_length(lots)>0 and public.finova_fund_date(l,'date')<((lots->(jsonb_array_length(lots)-1))->>'date')::date) then raise exception 'Opening FIFO lot order or quantity';end if;
  qty:=qty+units;lotbasis:=public.rbr_decimal(v::text);opening_basis:=public.rbr_op(opening_basis,lotbasis,'+');lots:=lots||jsonb_build_array(jsonb_build_object('id',src,'date',l->>'date','units',units::text,'basis',lotbasis,'execution_seq',0,'settlement_seq',0,'opening_order',jsonb_array_length(lots)+1));
 end loop;
 if qty<>public.finova_fund_decimal(op,'units') or (qty=0 and openmark<>0) then raise exception 'Opening custody does not reconcile';end if;
 prior:=lo;
 for e in select value from jsonb_array_elements(m->'events') loop
  seq:=seq+1;src:=public.finova_fund_occurrence(e,docs);d:=public.finova_fund_date(e,'date');k:=e->>'kind';id_:=e->>'reference';ref:=e->>'order_ref';
  if src=any(seen) or e->>'seq' is distinct from seq::text or e->>'currency' is distinct from cur or d<prior or d>hi or coalesce(id_,'')!~'^[A-Za-z0-9._:-]{1,120}$' or exists(select 1 from jsonb_array_elements(rows) r where r->>'reference'=id_) then raise exception 'Duplicate, unordered or mismatched source occurrence';end if;seen:=array_append(seen,src);prior:=d;realized_delta:=public.rbr_rat(0);earned_delta:=null;earned_date:=null;
  if k='contribution' then
   v:=public.finova_fund_decimal(e,'amount');if v<=0 or e->'external_source_confirmed' is distinct from 'true'::jsonb then raise exception 'Explicit external funding source required';end if;cash:=cash+v;contrib:=contrib+v;funds:=funds||jsonb_build_object(id_,jsonb_build_object('amount',v::text,'returned','0','funding_order_ref',e->>'funding_order_ref'));
  elsif k='withdrawal' then
   v:=public.finova_fund_decimal(e,'amount');if v<=0 or e->'external_source_confirmed' is distinct from 'true'::jsonb then raise exception 'Explicit external destination source required';end if;cash:=cash-v;withdrawn:=withdrawn+v;
  elsif k='order_requested' then
   if orders?id_ or e->>'direction' not in('subscription','redemption','reinvestment') or e->>'direction' is null then raise exception 'Exact unique fund order direction required';end if;
   v:=public.finova_fund_decimal(e,'requested');if v<=0 then raise exception 'Positive requested cash or units required';end if;
   if e->>'direction'='reinvestment' and (not credits?coalesce(e->>'distribution_ref','') or credits->(e->>'distribution_ref')->'reversed'='true'::jsonb) then raise exception 'Independent distribution source required for reinvestment';end if;
   orders:=orders||jsonb_build_object(id_,jsonb_build_object('direction',e->>'direction','requested',v::text,'executed','0','settled','0','pending',0,'status','pending','distribution_ref',e->>'distribution_ref'));
  elsif k='order_execution' then
   ord:=orders->ref;if ord is null or ord->>'status' not in('pending','partial','executed_pending') or execs?id_ then raise exception 'Open exact order required';end if;
   units:=public.finova_fund_decimal(e,'units');price:=public.finova_fund_decimal(e,'price');gross:=public.finova_fund_decimal(e,'gross');fee:=public.finova_fund_decimal(e,'fee');net:=public.finova_fund_decimal(e,'net');
   if units<=0 or price<=0 or gross<=0 or net<>(case when ord->>'direction'='redemption' then gross-fee else gross+fee end) or net<=0 then raise exception 'Exact execution units, gross and explicit fee/net required';end if;
   price_kind:=coalesce(e->>'price_authority','executed_exact');display_residual:=gross-units*price;price_ratio:=public.rbr_op(public.rbr_decimal(gross::text),public.rbr_decimal(units::text),'/');
   if price_kind='executed_exact' then if display_residual<>0 then raise exception 'Exact execution price differs; unsupported source held';end if;
   elsif price_kind='display_rounded' then
      if e->>'rounding_policy' is distinct from 'source_half_up' or coalesce(e->>'display_precision','')!~'^([0-9]|1[0-8])$' or e->'explicit_settled_gross_units' is distinct from 'true'::jsonb then raise exception 'Explicit source rounded price policy and independent exact gross/units required';end if;
      price_dp:=(e->>'display_precision')::int;halfstep:=0.5::numeric/('1'||repeat('0',price_dp))::numeric;if trunc(price,price_dp)<>price or gross<(price-halfstep)*units or gross>=(price+halfstep)*units then raise exception 'Rounded display price does not reconcile with exact source gross and units';end if;
   else raise exception 'Unknown execution price authority';end if;
   v:=case when ord->>'direction'='redemption' then units else net end;
   if (ord->>'executed')::numeric+v>(ord->>'requested')::numeric then raise exception 'Execution exceeds order';end if;
   ord:=ord||jsonb_build_object('executed',((ord->>'executed')::numeric+v)::text,'pending',(ord->>'pending')::int+1,'status','executed_pending');
   orders:=orders||jsonb_build_object(ref,ord);execs:=execs||jsonb_build_object(id_,jsonb_build_object('order',ref,'units',units::text,'gross',gross::text,'fee',fee::text,'net',net::text,'price',price::text,'price_authority',price_kind,'gross_per_unit',price_ratio,'display_price_residual',trim_scale(display_residual)::text,'date',d,'seq',seq,'settled',false,'voided',false,'reversed',false));
  elsif k='order_settlement' then
   execution_ref:=e->>'execution_ref';ord:=orders->ref;x:=execs->execution_ref;
   if ord is null or x is null or x->>'order'<>ref or x->'settled'='true'::jsonb or x->'voided'='true'::jsonb or (x->>'date')::date>d or ord->>'status'<>'executed_pending' or public.finova_fund_decimal(e,'net')<>(x->>'net')::numeric or public.finova_fund_decimal(e,'units')<>(x->>'units')::numeric then raise exception 'Exact independent execution and settlement source required';end if;
   if exists(select 1 from jsonb_each(execs) j where j.value->'settled'='false'::jsonb and j.value->'voided'='false'::jsonb and (j.value->>'seq')::int<(x->>'seq')::int and (ord->>'direction'='redemption' or orders->(j.value->>'order')->>'direction'='redemption')) then raise exception 'Interleaved unresolved redemption custody needs independent allocation';end if;
   beforelots:=lots;beforeqty:=qty;realized_delta:=public.rbr_rat(0);
   units:=(x->>'units')::numeric;fee:=(x->>'fee')::numeric;net:=(x->>'net')::numeric;fees:=fees+fee;
   if ord->>'direction'='redemption' then
    if units>qty or exists(select 1 from jsonb_array_elements(lots) z where (z->>'execution_seq')::int<(x->>'seq')::int and (z->>'settlement_seq')::int>(x->>'seq')::int) then raise exception 'Redemption exceeds settled pre-execution custody or has unresolved earlier acquisition allocation';end if;rest:=units;consumed:=public.rbr_rat(0);newlots:='[]';
    for l in select value from jsonb_array_elements(lots) loop
      take:=least(rest,(l->>'units')::numeric);if take>0 and (l->>'execution_seq')::int>(x->>'seq')::int then raise exception 'Redemption allocation cannot consume later acquisition';end if;rest:=rest-take;
      if take>0 then unitbasis:=public.rbr_op(l->'basis',public.rbr_decimal(l->>'units'),'/');lotbasis:=public.rbr_op(unitbasis,public.rbr_decimal(take::text),'*');consumed:=public.rbr_op(consumed,lotbasis,'+');remainbasis:=public.rbr_op(l->'basis',lotbasis,'-');
      else remainbasis:=l->'basis';end if;
      if (l->>'units')::numeric-take>0 then newlots:=newlots||jsonb_build_array(l||jsonb_build_object('units',((l->>'units')::numeric-take)::text,'basis',remainbasis));end if;
    end loop;if rest<>0 then raise exception 'FIFO lot material missing';end if;lots:=newlots;qty:=qty-units;cash:=cash+net;redcash:=redcash+net;realized_delta:=public.rbr_op(public.rbr_decimal(net::text),consumed,'-');realized:=public.rbr_op(realized,realized_delta,'+');v:=units;
   else
    cash:=cash-net;qty:=qty+units;v:=net;lots:=lots||jsonb_build_array(jsonb_build_object('id',src,'date',x->>'date','units',units::text,'basis',public.rbr_decimal(net::text),'execution_seq',(x->>'seq')::int,'settlement_seq',seq,'opening_order',0));select jsonb_agg(value order by (value->>'date')::date,(value->>'execution_seq')::int,(value->>'opening_order')::int) into lots from jsonb_array_elements(lots);
    if ord->>'direction'='reinvestment' then
      x:=credits->(ord->>'distribution_ref');if x is null or x->'reversed'='true'::jsonb or (x->>'used')::numeric+net>(x->>'net')::numeric then raise exception 'Reinvestment exceeds verified distribution credit';end if;
      credits:=credits||jsonb_build_object(ord->>'distribution_ref',x||jsonb_build_object('used',((x->>'used')::numeric+net)::text));reinvestcash:=reinvestcash+net;
    else subcash:=subcash+net;end if;
   end if;
   x:=execs->execution_ref;execs:=execs||jsonb_build_object(execution_ref,x||jsonb_build_object('settled',true,'settlement_date',d,'settlement_seq',seq,'before_lots',beforelots,'after_lots',lots,'before_quantity',beforeqty::text,'after_quantity',qty::text,'realized_delta',realized_delta,'previous_settlement',lastsettled));lastsettled:=execution_ref;
   ord:=ord||jsonb_build_object('settled',((ord->>'settled')::numeric+v)::text,'pending',(ord->>'pending')::int-1);
   ord:=ord||jsonb_build_object('status',case when (ord->>'pending')::int>0 then 'executed_pending' when (ord->>'settled')::numeric=(ord->>'requested')::numeric then 'settled' else 'partial' end);
   orders:=orders||jsonb_build_object(ref,ord);
  elsif k='execution_void_before_settlement' then
   execution_ref:=e->>'execution_ref';ord:=orders->ref;x:=execs->execution_ref;
   if ord is null or x is null or x->>'order'<>ref or x->'settled'='true'::jsonb or x->'voided'='true'::jsonb or (x->>'date')::date>d or coalesce(trim(e->>'reason'),'')='' or public.finova_fund_decimal(e,'units')<>(x->>'units')::numeric or public.finova_fund_decimal(e,'net')<>(x->>'net')::numeric then raise exception 'Exact provider execution void source required';end if;
   v:=case when ord->>'direction'='redemption' then (x->>'units')::numeric else (x->>'net')::numeric end;
   execs:=execs||jsonb_build_object(execution_ref,x||jsonb_build_object('voided',true,'void_source',src,'void_date',d));ord:=ord||jsonb_build_object('executed',((ord->>'executed')::numeric-v)::text,'pending',(ord->>'pending')::int-1);ord:=ord||jsonb_build_object('status',case when (ord->>'pending')::int>0 then 'executed_pending' when (ord->>'settled')::numeric>0 then 'partial' else 'pending' end);orders:=orders||jsonb_build_object(ref,ord);
  elsif k='order_settlement_partial_reversal' then
   execution_ref:=e->>'execution_ref';ord:=orders->ref;x:=execs->execution_ref;
   if ord is null or ord->>'direction' not in('subscription','reinvestment') or x is null or x->>'order'<>ref or x->'settled' is distinct from 'true'::jsonb or x->'reversed'='true'::jsonb or e->>'order_final_state' not in('closed','still_open') or e->>'order_final_state' is null or (e->>'order_final_state'='closed' and (ord->>'pending')::int<>0) or execution_ref is distinct from lastsettled or x->'after_lots' is distinct from lots or qty<>(x->>'after_quantity')::numeric or (x->>'settlement_date')::date>d or coalesce(trim(e->>'reason'),'')='' then raise exception 'Exact latest unconsumed acquisition partial reversal source required';end if;
   remaining_units:=coalesce((x->>'remaining_settled_units')::numeric,(x->>'units')::numeric);remaining_gross:=coalesce((x->>'remaining_settled_gross')::numeric,(x->>'gross')::numeric);remaining_fee:=coalesce((x->>'remaining_settled_fee')::numeric,(x->>'fee')::numeric);remaining_net:=coalesce((x->>'remaining_settled_net')::numeric,(x->>'net')::numeric);
   units:=public.finova_fund_decimal(e,'units');gross:=public.finova_fund_decimal(e,'gross');fee:=public.finova_fund_decimal(e,'fee');net:=public.finova_fund_decimal(e,'net');
   if e->'explicit_original_cash_and_units_reversal' is distinct from 'true'::jsonb or units<=0 or units>=remaining_units or net<=0 or gross+fee<>net or gross*remaining_units<>remaining_gross*units or fee*remaining_units<>remaining_fee*units or net*remaining_units<>remaining_net*units then raise exception 'Independent exact proportional acquisition unit/gross/fee/net reversal required';end if;
   select value into targetlot from jsonb_array_elements(lots) where (value->>'settlement_seq')::int=(x->>'settlement_seq')::int and (value->>'execution_seq')::int=(x->>'seq')::int;
   if not found or (targetlot->>'units')::numeric<>remaining_units or public.rbr_cmp(targetlot->'basis',public.rbr_decimal(remaining_net::text))<>0 then raise exception 'Original acquisition lot has intervening consumption or basis change';end if;
   remaining_units:=remaining_units-units;remaining_gross:=remaining_gross-gross;remaining_fee:=remaining_fee-fee;remaining_net:=remaining_net-net;newlots:='[]';
   for l in select value from jsonb_array_elements(lots) loop
    if l->>'id'=targetlot->>'id' then l:=l||jsonb_build_object('units',trim_scale(remaining_units)::text,'basis',public.rbr_decimal(remaining_net::text));end if;newlots:=newlots||jsonb_build_array(l);
   end loop;lots:=newlots;qty:=qty-units;cash:=cash+net;fees:=fees-fee;
   if ord->>'direction'='reinvestment' then
    l:=credits->(ord->>'distribution_ref');if l is null or (l->>'used')::numeric<net then raise exception 'Source reinvestment allocation stale';end if;credits:=credits||jsonb_build_object(ord->>'distribution_ref',l||jsonb_build_object('used',((l->>'used')::numeric-net)::text));reinvestcash:=reinvestcash-net;
   else subcash:=subcash-net;end if;
   execs:=execs||jsonb_build_object(execution_ref,x||jsonb_build_object('remaining_settled_units',trim_scale(remaining_units)::text,'remaining_settled_gross',trim_scale(remaining_gross)::text,'remaining_settled_fee',trim_scale(remaining_fee)::text,'remaining_settled_net',trim_scale(remaining_net)::text,'partial_reversal_count',coalesce((x->>'partial_reversal_count')::int,0)+1,'latest_partial_reversal_source',src,'after_lots',lots,'after_quantity',qty::text));
   ord:=ord||jsonb_build_object('executed',((ord->>'executed')::numeric-net)::text,'settled',((ord->>'settled')::numeric-net)::text);ord:=ord||jsonb_build_object('status',case when (ord->>'pending')::int>0 then 'executed_pending' when e->>'order_final_state'='still_open' then 'partial' else 'partial_reversed' end,'reversal_order_final_state',e->>'order_final_state');orders:=orders||jsonb_build_object(ref,ord);
  elsif k='order_settlement_reversal' then
   execution_ref:=e->>'execution_ref';ord:=orders->ref;x:=execs->execution_ref;
   if ord is null or x is null or x->>'order'<>ref or x->'settled' is distinct from 'true'::jsonb or x->'reversed'='true'::jsonb or e->>'order_final_state' not in('closed','still_open') or e->>'order_final_state' is null or (e->>'order_final_state'='closed' and (ord->>'pending')::int<>0) or execution_ref is distinct from lastsettled or x->'after_lots' is distinct from lots or qty<>(x->>'after_quantity')::numeric or (x->>'settlement_date')::date>d or coalesce(trim(e->>'reason'),'')='' or public.finova_fund_decimal(e,'units')<>coalesce((x->>'remaining_settled_units')::numeric,(x->>'units')::numeric) or public.finova_fund_decimal(e,'gross')<>coalesce((x->>'remaining_settled_gross')::numeric,(x->>'gross')::numeric) or public.finova_fund_decimal(e,'fee')<>coalesce((x->>'remaining_settled_fee')::numeric,(x->>'fee')::numeric) or public.finova_fund_decimal(e,'net')<>coalesce((x->>'remaining_settled_net')::numeric,(x->>'net')::numeric) then raise exception 'Exact latest settled full reversal source and current lot state required';end if;
   net:=coalesce((x->>'remaining_settled_net')::numeric,(x->>'net')::numeric);units:=coalesce((x->>'remaining_settled_units')::numeric,(x->>'units')::numeric);fees:=fees-coalesce((x->>'remaining_settled_fee')::numeric,(x->>'fee')::numeric);lots:=x->'before_lots';qty:=(x->>'before_quantity')::numeric;realized_delta:=public.rbr_op(public.rbr_rat(0),x->'realized_delta','-');realized:=public.rbr_op(realized,x->'realized_delta','-');
   if ord->>'direction'='redemption' then cash:=cash-net;redcash:=redcash-net;v:=units;
   else cash:=cash+net;v:=net;if ord->>'direction'='reinvestment' then l:=credits->(ord->>'distribution_ref');if l is null or (l->>'used')::numeric<net then raise exception 'Source reinvestment allocation stale';end if;credits:=credits||jsonb_build_object(ord->>'distribution_ref',l||jsonb_build_object('used',((l->>'used')::numeric-net)::text));reinvestcash:=reinvestcash-net;else subcash:=subcash-net;end if;end if;
   execs:=execs||jsonb_build_object(execution_ref,x||jsonb_build_object('reversed',true,'reversal_source',src,'reversal_date',d,'remaining_settled_units','0','remaining_settled_gross','0','remaining_settled_fee','0','remaining_settled_net','0'));lastsettled:=x->>'previous_settlement';
   ord:=ord||jsonb_build_object('executed',((ord->>'executed')::numeric-v)::text,'settled',((ord->>'settled')::numeric-v)::text);ord:=ord||jsonb_build_object('status',case when (ord->>'pending')::int>0 then 'executed_pending' when e->>'order_final_state'='still_open' then case when (ord->>'settled')::numeric>0 then 'partial' else 'pending' end when (ord->>'settled')::numeric>0 then 'partial_reversed' else 'reversed' end,'reversal_order_final_state',e->>'order_final_state');orders:=orders||jsonb_build_object(ref,ord);
  elsif k in('order_canceled','order_rejected') then
   ord:=orders->ref;if ord is null or ord->>'status' not in('pending','partial') or (ord->>'pending')::int<>0 or (k='order_rejected' and (ord->>'executed')::numeric<>0) then raise exception 'No unresolved executed settlement or settled order can be canceled/rejected';end if;
   orders:=orders||jsonb_build_object(ref,ord||jsonb_build_object('status',case when k='order_rejected' then 'rejected' else 'canceled' end));
  elsif k='funding_return' then
   ord:=orders->ref;x:=funds->(e->>'contribution_ref');v:=public.finova_fund_decimal(e,'amount');
   if ord is null or ord->>'direction'<>'subscription' or ord->>'status' not in('canceled','rejected','reversed','partial_reversed') or x is null or x->>'funding_order_ref' is distinct from ref or v<=0 or e->'external_source_confirmed' is distinct from 'true'::jsonb or (x->>'returned')::numeric+v>(x->>'amount')::numeric or coalesce((ord->>'returned')::numeric,0)+v>(ord->>'requested')::numeric-(ord->>'settled')::numeric then raise exception 'Exact canceled order and external funding return required';end if;
   funds:=funds||jsonb_build_object(e->>'contribution_ref',x||jsonb_build_object('returned',((x->>'returned')::numeric+v)::text));orders:=orders||jsonb_build_object(ref,ord||jsonb_build_object('returned',(coalesce((ord->>'returned')::numeric,0)+v)::text));cash:=cash-v;withdrawn:=withdrawn+v;
  elsif k='distribution' then
   gross:=public.finova_fund_decimal(e,'gross');tax:=public.finova_fund_decimal(e,'tax');fee:=public.finova_fund_decimal(e,'fee');net:=public.finova_fund_decimal(e,'net');
   if gross<=0 or net<0 or gross-tax-fee<>net then raise exception 'Exact gross/tax/fee/net distribution required';end if;credits:=credits||jsonb_build_object(id_,jsonb_build_object('net',net::text,'gross',gross::text,'tax',tax::text,'fee',fee::text,'used','0','reversed',false));cash:=cash+net;divgross:=divgross+gross;divnet:=divnet+net;taxes:=taxes+tax;fees:=fees+fee;
  elsif k='distribution_reversal' then
   x:=credits->(e->>'distribution_ref');
   if x is null or x->'reversed'='true'::jsonb or (x->>'used')::numeric<>0 or exists(select 1 from jsonb_each(orders) j where j.value->>'distribution_ref'=e->>'distribution_ref' and j.value->>'status' in('pending','partial','executed_pending')) or coalesce(trim(e->>'reason'),'')='' or public.finova_fund_decimal(e,'gross')<>(x->>'gross')::numeric or public.finova_fund_decimal(e,'tax')<>(x->>'tax')::numeric or public.finova_fund_decimal(e,'fee')<>(x->>'fee')::numeric or public.finova_fund_decimal(e,'net')<>(x->>'net')::numeric then raise exception 'Exact unused distribution and independent full reversal source required';end if;
   cash:=cash-(x->>'net')::numeric;divgross:=divgross-(x->>'gross')::numeric;divnet:=divnet-(x->>'net')::numeric;taxes:=taxes-(x->>'tax')::numeric;fees:=fees-(x->>'fee')::numeric;
   credits:=credits||jsonb_build_object(e->>'distribution_ref',x||jsonb_build_object('reversed',true,'reversal_source',src,'reversal_date',d));
  else raise exception 'Unsupported or ambiguous source event';end if;
  if cash<0 then raise exception 'Source cash would be negative';end if;
  if k in('order_settlement','order_settlement_reversal') and ord->>'direction'='redemption' then
   monthkey:=to_char(d,'YYYY-MM');settled_month_map:=settled_month_map||jsonb_build_object(monthkey,public.rbr_op(coalesce(settled_month_map->monthkey,public.rbr_rat(0)),realized_delta,'+'));cyclekey:=to_char(d+case when extract(day from d)>=28 then interval '1 month' else interval '0 month' end,'YYYY-MM');settled_cycle_map:=settled_cycle_map||jsonb_build_object(cyclekey,public.rbr_op(coalesce(settled_cycle_map->cyclekey,public.rbr_rat(0)),realized_delta,'+'));
   if e->>'earned_recognition_authority'='provider_realized_recognition' and e->>'earned_recognition_date' is not null then
    earned_date:=public.finova_fund_date(e,'earned_recognition_date');
    if earned_date<lo or earned_date>d or (k='order_settlement' and earned_date<(execs->execution_ref->>'date')::date) then raise exception 'Exact earned recognition source date outside reviewed economic scope';end if;
    earned_delta:=realized_delta;earned_total:=public.rbr_op(earned_total,earned_delta,'+');monthkey:=to_char(earned_date,'YYYY-MM');earned_month_map:=earned_month_map||jsonb_build_object(monthkey,public.rbr_op(coalesce(earned_month_map->monthkey,public.rbr_rat(0)),earned_delta,'+'));cyclekey:=to_char(earned_date+case when extract(day from earned_date)>=28 then interval '1 month' else interval '0 month' end,'YYYY-MM');earned_cycle_map:=earned_cycle_map||jsonb_build_object(cyclekey,public.rbr_op(coalesce(earned_cycle_map->cyclekey,public.rbr_rat(0)),earned_delta,'+'));
   else earned_complete:=false;end if;
  end if;
  rows:=rows||jsonb_build_array(e||jsonb_build_object('settled_cash_after',trim_scale(cash)::text,'settled_units_after',trim_scale(qty)::text,'settled_realized_delta',realized_delta,'earned_realized_delta',earned_delta,'confirmed_earned_recognition_date',earned_date));
 end loop;
 src:=public.finova_fund_occurrence(cl,docs);if src=any(seen) or public.finova_fund_date(cl,'date')<>hi or cash<>public.finova_fund_decimal(cl,'cash') or qty<>public.finova_fund_decimal(cl,'units') then raise exception 'Independent closing cash or unit quantity differs';end if;
 mark:=public.finova_fund_decimal(cl,'mark');if qty=0 and mark<>0 then raise exception 'Zero settled quantity cannot have positive source mark';end if;
 for l in select value from jsonb_array_elements(lots) loop basis:=public.rbr_op(basis,l->'basis','+');end loop;
 select count(*) into pending from jsonb_each(orders) where value->>'status' in('pending','partial','executed_pending');
 if m->'coverage_complete' is distinct from 'true'::jsonb then earned_complete:=false;end if;
 if exists(select 1 from jsonb_each(execs) x0 where x0.value->'settled'='false'::jsonb and x0.value->'voided'='false'::jsonb and orders->(x0.value->>'order')->>'direction'='redemption') then earned_complete:=false;end if;
 select coalesce(jsonb_agg(jsonb_build_object('month',q0.month_key,'contributions',trim_scale(q0.c)::text,'withdrawals_and_returns',trim_scale(q0.w)::text,'subscription_cash',trim_scale(q0.b)::text,'subscription_refunds',trim_scale(q0.br)::text,'reinvestment_refunds',trim_scale(q0.rr)::text,'redemption_cash',trim_scale(q0.s)::text,'distribution_net',trim_scale(q0.d)::text,'reinvest_cash',trim_scale(q0.r)::text) order by q0.month_key),'[]') into months from (
 select left(e0->>'date',7) as month_key,coalesce(sum((e0->>'amount')::numeric) filter(where e0->>'kind'='contribution'),0) c,coalesce(sum((e0->>'amount')::numeric) filter(where e0->>'kind' in('withdrawal','funding_return')),0) w,coalesce(sum((case when e0->>'kind' in('order_settlement_reversal','order_settlement_partial_reversal') then -1 else 1 end)*(e0->>'net')::numeric) filter(where e0->>'kind' in('order_settlement','order_settlement_reversal','order_settlement_partial_reversal') and orders->(e0->>'order_ref')->>'direction'='subscription'),0) b,coalesce(sum((e0->>'net')::numeric) filter(where e0->>'kind' in('order_settlement_reversal','order_settlement_partial_reversal') and orders->(e0->>'order_ref')->>'direction'='subscription'),0) br,coalesce(sum((e0->>'net')::numeric) filter(where e0->>'kind' in('order_settlement_reversal','order_settlement_partial_reversal') and orders->(e0->>'order_ref')->>'direction'='reinvestment'),0) rr,coalesce(sum((case when e0->>'kind' in('order_settlement_reversal','order_settlement_partial_reversal') then -1 else 1 end)*(e0->>'net')::numeric) filter(where e0->>'kind' in('order_settlement','order_settlement_reversal','order_settlement_partial_reversal') and orders->(e0->>'order_ref')->>'direction'='redemption'),0) s,coalesce(sum((case when e0->>'kind'='distribution_reversal' then -1 else 1 end)*(e0->>'net')::numeric) filter(where e0->>'kind' in('distribution','distribution_reversal')),0) d,coalesce(sum((case when e0->>'kind' in('order_settlement_reversal','order_settlement_partial_reversal') then -1 else 1 end)*(e0->>'net')::numeric) filter(where e0->>'kind' in('order_settlement','order_settlement_reversal','order_settlement_partial_reversal') and orders->(e0->>'order_ref')->>'direction'='reinvestment'),0) r from jsonb_array_elements(rows) e0 group by left(e0->>'date',7)) q0;
 select coalesce(jsonb_agg(jsonb_build_object('cycle_end_month',q0.month_key,'contributions',trim_scale(q0.c)::text,'withdrawals_and_returns',trim_scale(q0.w)::text,'subscription_cash',trim_scale(q0.b)::text,'subscription_refunds',trim_scale(q0.br)::text,'reinvestment_refunds',trim_scale(q0.rr)::text,'redemption_cash',trim_scale(q0.s)::text,'distribution_net',trim_scale(q0.d)::text,'reinvest_cash',trim_scale(q0.r)::text) order by q0.month_key),'[]') into cycles from (
 select to_char((e0->>'date')::date+case when extract(day from (e0->>'date')::date)>=28 then interval '1 month' else interval '0 month' end,'YYYY-MM') as month_key,coalesce(sum((e0->>'amount')::numeric) filter(where e0->>'kind'='contribution'),0) c,coalesce(sum((e0->>'amount')::numeric) filter(where e0->>'kind' in('withdrawal','funding_return')),0) w,coalesce(sum((case when e0->>'kind' in('order_settlement_reversal','order_settlement_partial_reversal') then -1 else 1 end)*(e0->>'net')::numeric) filter(where e0->>'kind' in('order_settlement','order_settlement_reversal','order_settlement_partial_reversal') and orders->(e0->>'order_ref')->>'direction'='subscription'),0) b,coalesce(sum((e0->>'net')::numeric) filter(where e0->>'kind' in('order_settlement_reversal','order_settlement_partial_reversal') and orders->(e0->>'order_ref')->>'direction'='subscription'),0) br,coalesce(sum((e0->>'net')::numeric) filter(where e0->>'kind' in('order_settlement_reversal','order_settlement_partial_reversal') and orders->(e0->>'order_ref')->>'direction'='reinvestment'),0) rr,coalesce(sum((case when e0->>'kind' in('order_settlement_reversal','order_settlement_partial_reversal') then -1 else 1 end)*(e0->>'net')::numeric) filter(where e0->>'kind' in('order_settlement','order_settlement_reversal','order_settlement_partial_reversal') and orders->(e0->>'order_ref')->>'direction'='redemption'),0) s,coalesce(sum((case when e0->>'kind'='distribution_reversal' then -1 else 1 end)*(e0->>'net')::numeric) filter(where e0->>'kind' in('distribution','distribution_reversal')),0) d,coalesce(sum((case when e0->>'kind' in('order_settlement_reversal','order_settlement_partial_reversal') then -1 else 1 end)*(e0->>'net')::numeric) filter(where e0->>'kind' in('order_settlement','order_settlement_reversal','order_settlement_partial_reversal') and orders->(e0->>'order_ref')->>'direction'='reinvestment'),0) r from jsonb_array_elements(rows) e0 group by to_char((e0->>'date')::date+case when extract(day from (e0->>'date')::date)>=28 then interval '1 month' else interval '0 month' end,'YYYY-MM')) q0;
 for monthrow in select value from jsonb_array_elements(months) loop
  monthkey:=monthrow->>'month';monthout:=monthout||jsonb_build_array(monthrow||jsonb_build_object('settled_realized_net',coalesce(settled_month_map->monthkey,public.rbr_rat(0)),'earned_realized_net',case when earned_complete then coalesce(earned_month_map->monthkey,public.rbr_rat(0)) else null end,'earned_recognition_status',case when earned_complete then 'verified_provider_recognition' else 'held_incomplete_earned_recognition' end));
 end loop;months:=monthout;
 for monthrow in select value from jsonb_array_elements(cycles) loop
  cyclekey:=monthrow->>'cycle_end_month';cycleout:=cycleout||jsonb_build_array(monthrow||jsonb_build_object('settled_realized_net',coalesce(settled_cycle_map->cyclekey,public.rbr_rat(0)),'earned_realized_net',case when earned_complete then coalesce(earned_cycle_map->cyclekey,public.rbr_rat(0)) else null end,'earned_recognition_status',case when earned_complete then 'verified_provider_recognition' else 'held_incomplete_earned_recognition' end));
 end loop;cycles:=cycleout;
 closing_value:=cash+mark;gain:=closing_value-opening_value-contrib+withdrawn;denom:=opening_value+contrib-withdrawn;
 return jsonb_build_object('status','reviewed_native_fund_source_period','instrument',instrument,'currency',cur,'period_start',lo,'cutoff',hi,'opening_cash',op->>'cash','opening_mark',op->>'mark','opening_units',op->>'units','closing_cash',trim_scale(cash)::text,'closing_units',trim_scale(qty)::text,'closing_mark',trim_scale(mark)::text,'opening_fifo_basis',opening_basis,'closing_fifo_basis',basis,'realized_net',realized,'earned_realized_net',case when earned_complete then earned_total else null end,'earned_recognition_status',case when earned_complete then 'verified_provider_recognition' else 'held_incomplete_earned_recognition' end,'unrealized',public.rbr_op(public.rbr_decimal(mark::text),basis,'-'),'external_contributions',trim_scale(contrib)::text,'external_withdrawals',trim_scale(withdrawn)::text,'subscription_cash',trim_scale(subcash)::text,'redemption_cash',trim_scale(redcash)::text,'gross_distributions',trim_scale(divgross)::text,'net_distributions',trim_scale(divnet)::text,'withholding',trim_scale(taxes)::text,'fees',trim_scale(fees)::text,'reinvestment_cash',trim_scale(reinvestcash)::text,'reinvestment_external_capital','0','order_states',orders,'execution_states',(select coalesce(jsonb_object_agg(key,value-array['before_lots','after_lots','before_quantity','after_quantity','realized_delta','previous_settlement']),'{}') from jsonb_each(execs)),'orders_pending',pending,'events',rows,'months',months,'financial_cycles',cycles,'open_lots',lots,'coverage_complete',m->'coverage_complete'='true'::jsonb,'roi_status',case when m->'coverage_complete'='true'::jsonb and pending=0 and denom>0 then 'reviewed_source_period_net_capital_ratio' else 'held_incomplete_coverage_or_pending_settlement' end,'roi_gain',case when m->'coverage_complete'='true'::jsonb and pending=0 and denom>0 then trim_scale(gain)::text else null end,'roi_ratio',case when m->'coverage_complete'='true'::jsonb and pending=0 and denom>0 then public.rbr_op(public.rbr_decimal(gain::text),public.rbr_decimal(denom::text),'/') else null end,'financial_posting',false,'global_aggregation_authority',false,'provider_order_sent',false);
end$$;
create function public.retain_finova_fund_source(p_id uuid,p_owner uuid,p_portfolio uuid,p_manifest jsonb,p_documents bytea[]) returns text language plpgsql security definer set search_path='' as $$declare actor uuid:=auth.uid();h text;begin
 if current_setting('role',true)<>'finova_source_custodian' or actor is null or actor=p_owner or not public.distribution_owner_portfolio(p_owner,p_portfolio) or not exists(select 1 from public.investment_portfolios where id=p_portfolio and currency=p_manifest->>'currency') then raise exception 'Independent source custodian and private owner portfolio required';end if;
 perform public.exception_economic_check_docs(p_manifest,p_documents);perform public.finova_fund_project(p_manifest);h:=encode(sha256(convert_to(p_manifest::text,'UTF8')),'hex');insert into public.finova_fund_source_reviews(id,user_id,portfolio_id,custodian,manifest,digest) values(p_id,p_owner,p_portfolio,actor,p_manifest,h);return h;
end$$;
create function public.confirm_finova_fund_source(p_id uuid,p_digest text,p_documents bytea[]) returns jsonb language plpgsql security definer set search_path='' as $$declare actor uuid:=auth.uid();r public.finova_fund_source_reviews%rowtype;begin
 select * into r from public.finova_fund_source_reviews where id=p_id;
 if not found or current_setting('role',true)<>'finova_source_reviewer' or actor is null or actor in(r.user_id,r.custodian) or r.digest is distinct from p_digest or not public.distribution_owner_portfolio(r.user_id,r.portfolio_id) then raise exception 'Independent original-source reviewer required';end if;
 perform public.exception_economic_check_docs(r.manifest,p_documents);perform public.finova_fund_project(r.manifest);insert into public.finova_fund_source_confirmations values(p_id,actor,p_digest);return jsonb_build_object('status','confirmed','financial_posting',false);
end$$;
create function public.commit_my_finova_fund_source(p_id uuid,p_digest text,p_predecessor uuid,p_confirmed boolean) returns jsonb language plpgsql security definer set search_path='' as $$declare u uuid:=auth.uid();r public.finova_fund_source_reviews%rowtype;c public.finova_fund_source_commits%rowtype;old jsonb;v jsonb;e jsonb;i int:=0;oldobs timestamptz;newobs timestamptz;eventobs timestamptz;begin
 if not public.exception_owner(u) or p_confirmed is distinct from true then raise exception 'Approved explicit owner required';end if;
 perform pg_advisory_xact_lock(hashtextextended(u::text,0));lock table public.finova_fund_source_commits in share row exclusive mode;
 select * into r from public.finova_fund_source_reviews where id=p_id and user_id=u and digest=p_digest;
 if not found or not exists(select 1 from public.finova_fund_source_confirmations k where k.id=r.id and k.digest=r.digest and k.reviewer not in(r.user_id,r.custodian)) or not public.distribution_owner_portfolio(u,r.portfolio_id) or not exists(select 1 from public.investment_portfolios where id=r.portfolio_id and currency=r.manifest->>'currency') then raise exception 'Exact reviewed private source required';end if;
 if exists(select 1 from public.finova_fund_source_commits where id=p_id) then return jsonb_build_object('status','already_committed','financial_posting',false);end if;
 v:=public.finova_fund_project(r.manifest);
 select * into c from public.finova_fund_source_commits x where x.user_id=u and x.portfolio_id=r.portfolio_id and x.instrument=v->>'instrument' and x.period_start=(v->>'period_start')::date and not exists(select 1 from public.finova_fund_source_commits y where y.predecessor=x.id);
 if c.id is distinct from p_predecessor then raise exception 'Exact current source predecessor required';end if;
 if c.id is not null then
   select manifest into old from public.finova_fund_source_reviews where id=c.id;
   if c.cutoff>(v->>'cutoff')::date or old->'opening' is distinct from r.manifest->'opening' or old->>'currency' is distinct from r.manifest->>'currency' or jsonb_array_length(old->'events')>jsonb_array_length(r.manifest->'events') then raise exception 'Source period extension only; historical corrections require successor review';end if;
   for e in select value from jsonb_array_elements(old->'events') loop if e is distinct from r.manifest->'events'->i then raise exception 'Immutable prior source occurrence differs';end if;i:=i+1;end loop;
   if c.cutoff=(v->>'cutoff')::date then
     if coalesce(old->'closing'->>'observed_at','')!~'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(Z|[+-]\d{2}:\d{2})$' or coalesce(r.manifest->'closing'->>'observed_at','')!~'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(Z|[+-]\d{2}:\d{2})$' or jsonb_array_length(r.manifest->'events')<=i then raise exception 'Same-day source extension requires explicit later observation and new source occurrences';end if;
     oldobs:=(old->'closing'->>'observed_at')::timestamptz;newobs:=(r.manifest->'closing'->>'observed_at')::timestamptz;if newobs<=oldobs or newobs>clock_timestamp() or timezone('Asia/Riyadh',oldobs)::date<>c.cutoff or timezone('Asia/Riyadh',newobs)::date<>c.cutoff then raise exception 'Same-day dated source observation order invalid';end if;
     for e in select event from jsonb_array_elements(r.manifest->'events') with ordinality j(event,idx) where idx>i order by idx loop
       if (e->>'date')::date<>c.cutoff or coalesce(e->>'source_at','')!~'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(Z|[+-]\d{2}:\d{2})$' then raise exception 'Same-day source occurrence timestamp required';end if;
       eventobs:=(e->>'source_at')::timestamptz;if eventobs<=oldobs or eventobs>newobs or timezone('Asia/Riyadh',eventobs)::date<>c.cutoff then raise exception 'Same-day occurrence not after prior source cutoff';end if;oldobs:=eventobs;
     end loop;
   elsif exists(select 1 from jsonb_array_elements(r.manifest->'events') with ordinality j(event,idx) where idx>i and (event->>'date')::date<=c.cutoff) then raise exception 'Additional event before reviewed cutoff requires separate historical correction';end if;
 end if;
 if exists(select 1 from public.finova_fund_source_commits c0 join public.finova_fund_source_reviews r0 on r0.id=c0.id cross join lateral jsonb_array_elements(r0.manifest->'events') x cross join lateral jsonb_array_elements(r.manifest->'events') y where c0.user_id=u and c0.id is distinct from p_predecessor and not exists(select 1 from public.finova_fund_source_commits z where z.predecessor=c0.id) and x->>'document_sha'=y->>'document_sha' and x->>'ordinal'=y->>'ordinal') then raise exception 'Source occurrence already active in another fund scope';end if;
 insert into public.finova_fund_source_commits(id,user_id,portfolio_id,instrument,period_start,cutoff,predecessor,result) values(p_id,u,r.portfolio_id,v->>'instrument',(v->>'period_start')::date,(v->>'cutoff')::date,p_predecessor,v);return v||jsonb_build_object('status','committed_source_only');
end$$;
create function public.preview_my_finova_fund_source_reviews() returns jsonb language plpgsql stable security definer set search_path='' as $$declare u uuid:=auth.uid();r record;out jsonb:='[]';prior uuid;begin
 if not public.exception_owner(u) then raise exception 'Owner-only fund source review';end if;
 for r in select a.* from public.finova_fund_source_reviews a join public.finova_fund_source_confirmations b on b.id=a.id and b.digest=a.digest and b.reviewer not in(a.user_id,a.custodian) where a.user_id=u and public.distribution_owner_portfolio(u,a.portfolio_id) and not exists(select 1 from public.finova_fund_source_commits c where c.id=a.id) loop
  select c.id into prior from public.finova_fund_source_commits c where c.user_id=u and c.portfolio_id=r.portfolio_id and c.instrument=r.manifest->>'instrument' and c.period_start=(r.manifest->>'period_start')::date and not exists(select 1 from public.finova_fund_source_commits y where y.predecessor=c.id);
  out:=out||jsonb_build_array(public.finova_fund_project(r.manifest)||jsonb_build_object('id',r.id,'portfolio_id',r.portfolio_id,'digest',r.digest,'predecessor',prior,'status','review_ready_source_only'));
 end loop;return out;
end$$;
create function public.read_my_finova_fund_sources() returns jsonb language plpgsql stable security definer set search_path='' as $$declare u uuid:=auth.uid();v jsonb;begin
 if not public.exception_owner(u) then raise exception 'Owner-only fund source';end if;
 select coalesce(jsonb_agg(c.result||jsonb_build_object('id',c.id,'portfolio_id',c.portfolio_id) order by c.cutoff desc),'[]') into v from public.finova_fund_source_commits c where c.user_id=u and public.distribution_owner_portfolio(u,c.portfolio_id) and not exists(select 1 from public.finova_fund_source_commits y where y.predecessor=c.id);return v;
end$$;
revoke all on function public.finova_fund_decimal(jsonb,text),public.finova_fund_date(jsonb,text),public.finova_fund_occurrence(jsonb,text[]),public.finova_fund_project(jsonb),public.retain_finova_fund_source(uuid,uuid,uuid,jsonb,bytea[]),public.confirm_finova_fund_source(uuid,text,bytea[]),public.commit_my_finova_fund_source(uuid,text,uuid,boolean),public.read_my_finova_fund_sources(),public.preview_my_finova_fund_source_reviews() from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.retain_finova_fund_source(uuid,uuid,uuid,jsonb,bytea[]) to finova_source_custodian;
grant execute on function public.confirm_finova_fund_source(uuid,text,bytea[]) to finova_source_reviewer;
grant execute on function public.commit_my_finova_fund_source(uuid,text,uuid,boolean),public.read_my_finova_fund_sources(),public.preview_my_finova_fund_source_reviews() to authenticated;


-- 020 recovered_source_wallet_authority
-- TEST ONLY. Complete provider-native wallet economics, not fictitious legal
-- instruments, not global household capital/market ROI. Source movements
-- directly drive the scoped account; old economic book remains immutable audit.
-- Fix the recovered cache's original camel-case transactions ownership lookup.
create or replace function public.source_wallet_economic_fingerprint(p_owner uuid,p_account uuid) returns jsonb language sql stable security definer set search_path='' as $$
 select jsonb_build_object('transactions',coalesce((select jsonb_agg(to_jsonb(t) order by t.id) from public.transactions t where t.user_id=p_owner and t."accountId"=p_account),'[]'),
 'investment_transactions',coalesce((select jsonb_agg(to_jsonb(t) order by t.id) from public.investment_transactions t where t.user_id=p_owner and t.account_id=p_account),'[]'),
 'payout_schedules',coalesce((select jsonb_agg(to_jsonb(t) order by t.id) from public.sukuk_payout_schedules t where t.user_id=p_owner and t.investment_account_id=p_account),'[]'),
 'payout_events',coalesce((select jsonb_agg(to_jsonb(t) order by t.id) from public.sukuk_payout_events t where t.user_id=p_owner and t.investment_account_id=p_account),'[]'))
$$;
revoke all on function public.source_wallet_economic_fingerprint(uuid,uuid) from public,anon,authenticated,service_role;
create or replace function public.guard_reviewed_source_wallet_cache() returns trigger language plpgsql security definer set search_path='' as $$
declare oldj jsonb;newj jsonb;old_account text;new_account text;
begin
 if TG_OP<>'INSERT' then oldj:=to_jsonb(OLD);end if;
 if TG_OP<>'DELETE' then newj:=to_jsonb(NEW);end if;
 if TG_TABLE_NAME='accounts' then old_account:=oldj->>'id';new_account:=newj->>'id';
 elsif TG_TABLE_NAME='transactions' then old_account:=oldj->>'accountId';new_account:=newj->>'accountId';
 elsif TG_TABLE_NAME='investment_transactions' then old_account:=oldj->>'account_id';new_account:=newj->>'account_id';
 else old_account:=oldj->>'investment_account_id';new_account:=newj->>'investment_account_id';end if;
 if exists(select 1 from public.source_wallet_cache_applied j join public.source_native_recovery_reports r on r.id=j.report_id and r.user_id=j.user_id where r.account_id::text in(old_account,new_account)) then raise exception 'Source-native wallet authority requires independently reviewed continuation';end if;
 if TG_OP='DELETE' then return OLD;else return NEW;end if;
end$$;
revoke all on function public.guard_reviewed_source_wallet_cache() from public,anon,authenticated,service_role;
create or replace function public.source_wallet_route_current(v public.source_wallet_route_reviews) returns boolean language sql stable security invoker set search_path='' as $$
 select exists(
  select 1 from public.source_native_recovery_reports r join public.source_native_recovery_rows w on w.report_id=r.id and w.user_id=r.user_id
  join public.accounts a on a.id=v.peer_account_id and a.user_id=r.user_id
  where r.id=v.report_id and r.user_id=v.user_id and r.source_type='wallet' and a.id<>r.account_id and a.type='Checking' and (a.currency='SAR' or a.currency is null)
   and w.ordinal=v.wallet_ordinal and w.sha=v.wallet_sha and w.event_date=v.peer_date and w.amount_minor=-v.peer_signed_minor
   and (
    (v.proof_kind='issuer_named_receipt' and w.kind='external_withdrawal' and v.peer_signed_minor>0 and v.peer_page is not null and v.peer_line is not null and v.peer_reference<>v.peer_provider_name)
    or (v.proof_kind='owner_explicit_book_pair' and w.kind in('external_deposit','cash_deposit') and exists(
      select 1 from public.transactions t join public.investment_transactions i on i.id=v.investment_tx_id and i.user_id=t.user_id
      where t.id=v.bank_tx_id and t.user_id=v.user_id and t."accountId"=v.peer_account_id and coalesce(t."transferGroupId",t.transfer_group_id)=v.book_transfer_group
       and t.date=v.peer_date and t.status='Approved' and t.amount*100=v.peer_signed_minor and i.account_id=r.account_id
       and i.linked_cash_account_id=v.peer_account_id and i.date~'^\d{4}-\d{2}-\d{2}$' and i.date::date=v.peer_date and i.type='deposit' and i.currency='SAR' and i.total*100=w.amount_minor
    ))
   )
 )
$$;
revoke all on function public.source_wallet_route_current(public.source_wallet_route_reviews) from public,anon,service_role;
grant execute on function public.source_wallet_route_current(public.source_wallet_route_reviews) to authenticated;

create table public.source_wallet_account_authority_reviews(
 id uuid primary key,report_id uuid not null,user_id uuid not null,intake_actor uuid not null references auth.users(id),
 plan jsonb not null,snapshot jsonb not null,digest text not null check(digest~'^[a-f0-9]{64}$'),created_at timestamptz default now(),
 foreign key(report_id,user_id) references public.source_native_recovery_reports(id,user_id),check(intake_actor<>user_id));
create table public.source_wallet_account_authority_confirmations(
 review_id uuid primary key references public.source_wallet_account_authority_reviews(id),reviewer_actor uuid not null references auth.users(id),digest text not null,created_at timestamptz default now());
create table public.source_wallet_account_authority_commits(
 report_id uuid primary key,user_id uuid not null,review_id uuid not null unique references public.source_wallet_account_authority_reviews(id),
 account_id uuid not null unique references public.accounts(id),snapshot jsonb not null,economic_summary jsonb not null,
 created_at timestamptz default now(),foreign key(report_id,user_id) references public.source_native_recovery_reports(id,user_id));
do $$declare t text;begin foreach t in array array['source_wallet_account_authority_reviews','source_wallet_account_authority_confirmations','source_wallet_account_authority_commits'] loop
 execute format('alter table public.%I enable row level security',t);
 execute format('revoke all on public.%I from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer',t);
 execute format('create trigger immutable_wallet_economic_authority before update or delete on public.%I for each row execute function public.deny_source_native_recovery_mutation()',t);
end loop;end$$;
create function public.source_wallet_authority_minor(p jsonb,k text) returns bigint language plpgsql immutable set search_path='' as $$
begin if jsonb_typeof(p->k) is distinct from 'string' or coalesce(p->>k,'')!~'^-?(0|[1-9][0-9]{0,16})$' then raise exception 'Exact native minor string required: %',k;end if;return (p->>k)::bigint;end$$;
revoke all on function public.source_wallet_authority_minor(jsonb,text) from public,anon,authenticated,service_role;
create function public.source_wallet_authority_snapshot(u uuid,rid uuid,p jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
#variable_conflict use_column
declare r public.source_native_recovery_reports%rowtype;c public.source_wallet_cache_applied%rowtype;a public.accounts%rowtype;
 n int;gcount int;active int;paid int;cancelled int;funded numeric;cancel numeric;returned numeric;gross numeric;fees numeric;vat numeric;realized numeric;exfund numeric;closing numeric;principal numeric;active_receipts numeric;
 raw_hash text;groups jsonb;source_rows jsonb;legacy jsonb;cache_fingerprint jsonb;summary jsonb;ext_count int;legacy_count int;mapping_count int;
begin
 if u is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') or jsonb_typeof(p) is distinct from 'object' or p-array['source_document_sha','active_screenshot_sha','all_screenshot_sha','expected_rows','expected_groups','expected_active','expected_paid','expected_cancelled','expected_cash_minor','expected_principal_minor','expected_projected_minor','expected_net_funded_contract_minor','expected_all_receipts_minor','expected_active_receipts_minor','expected_all_net_profit_minor','expected_all_investment_minor','expected_remaining_investment_minor']<>'{}'::jsonb then raise exception 'Exact reviewed provider economic scope required';end if;
 select * into r from public.source_native_recovery_reports where id=rid and user_id=u and source_type='wallet';
 if not found or r.opening_minor<>0 or r.source_cash_document_sha is distinct from p->>'source_document_sha' or r.projected_profit_document_sha is distinct from p->>'active_screenshot_sha' or r.source_cash_minor<>public.source_wallet_authority_minor(p,'expected_cash_minor') or r.projected_profit_minor is distinct from public.source_wallet_authority_minor(p,'expected_projected_minor') or r.expected_rows<>public.source_wallet_authority_minor(p,'expected_rows') or not exists(select 1 from public.source_native_recovery_documents d where report_id=r.id and user_id=u and sha=p->>'all_screenshot_sha') or p->>'all_screenshot_sha' in(p->>'source_document_sha',p->>'active_screenshot_sha') then raise exception 'Exact complete original wallet and independent provider totals required';end if;
 select * into a from public.accounts where id=r.account_id and user_id=u and type='Investment' and (currency='SAR' or currency is null) and nullif(trim(coalesce(owner,'')),'') is null;
 if not found or exists(select 1 from public.account_shares where account_id=a.id) or a.balance*100<>r.source_cash_minor or exists(select 1 from public.investment_portfolios x where x.user_id=u and x.account_id=a.id) then raise exception 'Exact owned unshared native wallet current cash required; independent security portfolios not superseded';end if;
 select * into c from public.source_wallet_cache_applied where report_id=r.id and user_id=u;
 if not found or to_jsonb(a) is distinct from c.after_account or c.source_review_sha is distinct from (select review_sha from public.source_wallet_cache_reviews where report_id=r.id and user_id=u) or c.after_positions is distinct from (select coalesce(jsonb_agg(to_jsonb(x) order by id),'[]') from public.sukuk_positions x where investment_account_id=a.id and user_id=u) then raise exception 'Reviewed wallet cache and immutable mapped legal-position preimage required';end if;
 cache_fingerprint:=public.source_wallet_economic_fingerprint(u,a.id);
 if cache_fingerprint is distinct from c.economic_unchanged then raise exception 'Original economic graph changed; source authority held';end if;
 if exists(select 1 from public.source_native_recovery_rows x where report_id=r.id and (user_id<>u or doc_sha<>r.source_cash_document_sha or event_date>r.cutoff or settle_date is not null or quantity is not null or amount_minor=0 or (kind in('funding','cancellation','principal_return','profit','agency_fee','VAT') and nullif(trim(source_label),'') is null) or (kind in('external_deposit','cash_deposit','external_withdrawal') and source_label is not null) or kind not in('funding','cancellation','principal_return','profit','agency_fee','VAT','external_deposit','cash_deposit','external_withdrawal') or ((kind in('funding','agency_fee','VAT','external_withdrawal')) is distinct from (amount_minor<0)))) then raise exception 'Exact signed native wallet source kind and provenance required';end if;
 select count(*),coalesce(sum(amount_minor),0),count(*) filter(where kind in('external_deposit','cash_deposit','external_withdrawal')),coalesce(sum(amount_minor) filter(where kind in('external_deposit','cash_deposit','external_withdrawal')),0),coalesce(jsonb_agg(to_jsonb(x) order by ordinal),'[]') into n,closing,ext_count,exfund,source_rows from public.source_native_recovery_rows x where report_id=r.id and user_id=u;
 if n<>r.expected_rows or (select min(ordinal) from public.source_native_recovery_rows where report_id=r.id)<>1 or (select max(ordinal) from public.source_native_recovery_rows where report_id=r.id)<>n or closing<>r.source_cash_minor or exists(select 1 from(select event_date,lag(event_date) over(order by ordinal) prev,sum(amount_minor) over(order by ordinal rows unbounded preceding) run from public.source_native_recovery_rows where report_id=r.id) q where run<0 or event_date<prev) or exists(select 1 from (select sum(case when kind in('funding','cancellation','principal_return') then -amount_minor else 0 end) over(partition by source_label order by ordinal rows unbounded preceding) running_principal from public.source_native_recovery_rows where report_id=r.id and source_label is not null) q where running_principal<0) then raise exception 'Complete chronological wallet and each contract principal must replay without negative basis';end if;
 select count(*),count(*) filter(where balance>0),count(*) filter(where balance=0 and cancelled=0),count(*) filter(where balance=0 and cancelled>0),sum(funded),sum(cancelled),sum(returned),sum(profit),sum(fee),sum(vat),sum(balance),coalesce(sum(returned+profit-fee-vat) filter(where balance>0),0),jsonb_agg(jsonb_build_object('label',label,'row_count',row_count,'funded_minor',funded::text,'cancelled_minor',cancelled::text,'returned_minor',returned::text,'principal_minor',balance::text,'gross_profit_minor',profit::text,'fee_minor',fee::text,'vat_minor',vat::text,'net_profit_minor',(profit-fee-vat)::text,'state',case when balance>0 then 'outstanding_source_principal' when cancelled>0 then 'source_cancelled' else 'principal_fully_returned' end) order by label)
 into gcount,active,paid,cancelled,funded,cancel,returned,gross,fees,vat,principal,active_receipts,groups from (select source_label label,count(*) row_count,coalesce(sum(-amount_minor) filter(where kind='funding'),0) funded,coalesce(sum(amount_minor) filter(where kind='cancellation'),0) cancelled,coalesce(sum(amount_minor) filter(where kind='principal_return'),0) returned,coalesce(sum(amount_minor) filter(where kind='profit'),0) profit,coalesce(sum(-amount_minor) filter(where kind='agency_fee'),0) fee,coalesce(sum(-amount_minor) filter(where kind='VAT'),0) vat,coalesce(sum(-amount_minor) filter(where kind in('funding','cancellation','principal_return')),0) balance from public.source_native_recovery_rows where report_id=r.id and user_id=u and source_label is not null group by source_label) s;
 realized:=gross-fees-vat;
 if gcount<>public.source_wallet_authority_minor(p,'expected_groups') or active<>public.source_wallet_authority_minor(p,'expected_active') or paid<>public.source_wallet_authority_minor(p,'expected_paid') or cancelled<>public.source_wallet_authority_minor(p,'expected_cancelled') or active+paid+cancelled<>gcount or principal<>public.source_wallet_authority_minor(p,'expected_principal_minor') or funded-cancel<>public.source_wallet_authority_minor(p,'expected_net_funded_contract_minor') or returned+realized<>public.source_wallet_authority_minor(p,'expected_all_receipts_minor') or active_receipts<>public.source_wallet_authority_minor(p,'expected_active_receipts_minor') or realized+r.projected_profit_minor<>public.source_wallet_authority_minor(p,'expected_all_net_profit_minor') or funded-cancel+realized+r.projected_profit_minor<>public.source_wallet_authority_minor(p,'expected_all_investment_minor') or principal+r.projected_profit_minor<>public.source_wallet_authority_minor(p,'expected_remaining_investment_minor') or exfund+realized<>principal+closing or exists(select 1 from jsonb_array_elements(groups) x where (x->>'funded_minor')::numeric<=0 or (x->>'principal_minor')::numeric<0) then raise exception 'Independent provider lifecycle/current/received/future controls do not reconcile';end if;
 legacy:=jsonb_build_object('positions',c.after_positions,'existing_economic',cache_fingerprint,'adjustments',coalesce((select jsonb_agg(to_jsonb(x) order by x.id) from public.reconciliation_adjustments x where x.user_id=u and (x.account_id=a.id or x.entity_id=a.id or x.entity_id in(select id from public.sukuk_positions where user_id=u and investment_account_id=a.id))),'[]'),'account_shares','[]'::jsonb,'portfolios','[]'::jsonb);
 legacy_count:=jsonb_array_length(c.after_positions)+jsonb_array_length(cache_fingerprint->'investment_transactions')+jsonb_array_length(cache_fingerprint->'transactions')+jsonb_array_length(cache_fingerprint->'payout_schedules')+jsonb_array_length(cache_fingerprint->'payout_events')+jsonb_array_length(legacy->'adjustments');
 mapping_count:=c.mapped_count;if mapping_count<1 or mapping_count>gcount then raise exception 'Legal mapping audit coverage differs';end if;
 raw_hash:=encode(sha256(convert_to(source_rows::text,'UTF8')),'hex');
 summary:=jsonb_build_object('account_id',a.id,'account_name',a.name,'status','complete_source_wallet_economic_ledger','cutoff',r.cutoff,'native_rows',n,'source_contracts',gcount,'outstanding_contracts',active,'fully_returned_contracts',paid,'cancelled_contracts',cancelled,'cash_minor',closing::text,'stored_cash_minor',trunc(a.balance*100)::text,'cash_drift_minor','0','principal_minor',principal::text,'funded_minor',funded::text,'cancelled_minor',cancel::text,'net_funded_contract_minor',(funded-cancel)::text,'returned_principal_minor',returned::text,'gross_profit_minor',gross::text,'fee_minor',fees::text,'vat_minor',vat::text,'realized_minor',realized::text,'active_receipts_minor',active_receipts::text,'all_receipts_minor',(returned+realized)::text,'projected_profit_minor',r.projected_profit_minor::text,'carrying_minor',(principal+closing)::text,'funding_minor',exfund::text,'reported_remaining_future_total_minor',(principal+r.projected_profit_minor)::text,'legacy_audited_count',legacy_count,'mapped_legal_contracts',mapping_count,'source_contracts_without_legal_mapping',gcount-mapping_count,'external_source_rows',ext_count,'legacy_excluded_from_scoped_economics',true,'external_origins_not_household_capital',true,'legal_terms_held',true,'lifetime_market_roi_held',true,'no_additional_financial_posting',true,'contracts',groups);
 return jsonb_build_object('summary',summary,'report',to_jsonb(r),'source_rows_sha',raw_hash,'account',to_jsonb(a),'legacy',legacy,'cache_review',to_jsonb(c));
end$$;
revoke all on function public.source_wallet_authority_snapshot(uuid,uuid,jsonb) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.source_wallet_authority_documents(p jsonb,issuer bytea,active bytea,allv bytea) returns boolean language sql immutable set search_path='' as $$
 select issuer is not null and active is not null and allv is not null and encode(sha256(issuer),'hex')=p->>'source_document_sha' and encode(sha256(active),'hex')=p->>'active_screenshot_sha' and encode(sha256(allv),'hex')=p->>'all_screenshot_sha'
$$;
revoke all on function public.source_wallet_authority_documents(jsonb,bytea,bytea,bytea) from public,anon,authenticated,service_role;
create function public.retain_source_wallet_account_authority(i uuid,u uuid,rid uuid,p jsonb,issuer bytea,active bytea,allv bytea) returns text language plpgsql security definer set search_path='' as $$declare actor uuid:=auth.uid();s jsonb;d text;begin
 if actor is null or actor=u or i is null or not coalesce(public.source_wallet_authority_documents(p,issuer,active,allv),false) then raise exception 'Independent original wallet and both provider total screenshots required';end if;
 s:=public.source_wallet_authority_snapshot(u,rid,p);d:=encode(sha256(convert_to(jsonb_build_array(u,rid,p,s)::text,'UTF8')),'hex');insert into public.source_wallet_account_authority_reviews(id,report_id,user_id,intake_actor,plan,snapshot,digest) values(i,rid,u,actor,p,s,d);return d;
end$$;
revoke all on function public.retain_source_wallet_account_authority(uuid,uuid,uuid,jsonb,bytea,bytea,bytea) from public,anon,authenticated,service_role,finova_source_reviewer;
grant execute on function public.retain_source_wallet_account_authority(uuid,uuid,uuid,jsonb,bytea,bytea,bytea) to finova_source_custodian;
create function public.confirm_source_wallet_account_authority(i uuid,d text,issuer bytea,active bytea,allv bytea) returns void language plpgsql security definer set search_path='' as $$declare actor uuid:=auth.uid();r public.source_wallet_account_authority_reviews%rowtype;begin
 select * into r from public.source_wallet_account_authority_reviews where id=i and digest=d;if not found or actor is null or actor in(r.user_id,r.intake_actor) or not coalesce(public.source_wallet_authority_documents(r.plan,issuer,active,allv),false) or public.source_wallet_authority_snapshot(r.user_id,r.report_id,r.plan) is distinct from r.snapshot then raise exception 'Independent exact original source review required';end if;insert into public.source_wallet_account_authority_confirmations(review_id,reviewer_actor,digest) values(i,actor,d);
end$$;
revoke all on function public.confirm_source_wallet_account_authority(uuid,text,bytea,bytea,bytea) from public,anon,authenticated,service_role,finova_source_custodian;
grant execute on function public.confirm_source_wallet_account_authority(uuid,text,bytea,bytea,bytea) to finova_source_reviewer;
create function public.apply_source_wallet_account_authority(i uuid,d text) returns jsonb language plpgsql security definer set search_path='' as $$declare u uuid:=auth.uid();r public.source_wallet_account_authority_reviews%rowtype;s jsonb;prior public.source_wallet_account_authority_commits%rowtype;begin
 if u is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') then raise exception 'Approved owner only';end if;
 perform pg_advisory_xact_lock(hashtextextended(u::text,0));lock table public.accounts,public.transactions,public.investment_transactions,public.sukuk_positions,public.sukuk_payout_schedules,public.sukuk_payout_events,public.reconciliation_adjustments,public.investment_portfolios,public.holdings,public.account_shares,public.source_wallet_account_authority_commits in share row exclusive mode;
 select * into r from public.source_wallet_account_authority_reviews where id=i and user_id=u and digest=d;
 if not found or not exists(select 1 from public.source_wallet_account_authority_confirmations where review_id=i and digest=d and reviewer_actor not in(u,r.intake_actor)) then raise exception 'Separate independently confirmed source authority required';end if;
 s:=public.source_wallet_authority_snapshot(u,r.report_id,r.plan);if s is distinct from r.snapshot then raise exception 'Reviewed wallet economic source or audit preimage changed';end if;
 select * into prior from public.source_wallet_account_authority_commits where report_id=r.report_id and user_id=u;
 if found then if prior.review_id<>i or prior.snapshot is distinct from s then raise exception 'Existing authority requires independent reviewed continuation';end if;return prior.economic_summary||jsonb_build_object('idempotent',true);end if;
 insert into public.source_wallet_account_authority_commits(report_id,user_id,review_id,account_id,snapshot,economic_summary) values(r.report_id,u,i,(s->'account'->>'id')::uuid,s,s->'summary');return s->'summary';
end$$;
revoke all on function public.apply_source_wallet_account_authority(uuid,text) from public,anon,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.apply_source_wallet_account_authority(uuid,text) to authenticated;
create function public.read_my_complete_source_wallet_ledger() returns jsonb language plpgsql stable security definer set search_path='' as $$declare u uuid:=auth.uid();c public.source_wallet_account_authority_commits%rowtype;r public.source_wallet_account_authority_reviews%rowtype;s jsonb;outv jsonb:='[]';begin
 if u is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') then return '[]'::jsonb;end if;
 for c in select * from public.source_wallet_account_authority_commits where user_id=u order by account_id loop
  select * into r from public.source_wallet_account_authority_reviews where id=c.review_id and user_id=u;
  begin s:=public.source_wallet_authority_snapshot(u,c.report_id,r.plan);exception when others then s:=null;end;
  if s is distinct from c.snapshot then outv:=outv||jsonb_build_array(jsonb_build_object('account_id',c.account_id,'status','source_wallet_economic_authority_held_stale'));else outv:=outv||jsonb_build_array(c.economic_summary);end if;
 end loop;return outv;
end$$;
revoke all on function public.read_my_complete_source_wallet_ledger() from public,anon,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.read_my_complete_source_wallet_ledger() to authenticated;
-- A new or edited legal/economic correction or share cannot silently invalidate
-- scoped source authority. Future changes need independent reviewed continuation.
create function public.guard_complete_source_wallet_authority() returns trigger language plpgsql security definer set search_path='' as $$declare a jsonb;b jsonb;x jsonb;acct uuid;begin
 if TG_OP<>'INSERT' then a:=to_jsonb(OLD);end if;if TG_OP<>'DELETE' then b:=to_jsonb(NEW);end if;
 for x in select value from jsonb_array_elements(jsonb_build_array(a,b)) where value is not null and value<>'null'::jsonb loop
  acct:=null;
  if TG_TABLE_NAME='investment_portfolios' or TG_TABLE_NAME='account_shares' then acct:=(x->>'account_id')::uuid;
  elsif TG_TABLE_NAME='holdings' then select account_id into acct from public.investment_portfolios where id=(x->>'portfolio_id')::uuid;
  elsif TG_TABLE_NAME='reconciliation_adjustments' then
   if exists(select 1 from public.source_wallet_account_authority_commits c where c.account_id::text in(x->>'account_id',x->>'entity_id')) or exists(select 1 from public.sukuk_positions p join public.source_wallet_account_authority_commits c on c.account_id=p.investment_account_id where p.id=(x->>'entity_id')::uuid) then raise exception 'Complete wallet authority requires independently reviewed successor';end if;
  end if;
  if exists(select 1 from public.source_wallet_account_authority_commits c where c.account_id=acct) then raise exception 'Complete wallet authority requires independently reviewed successor';end if;
 end loop;if TG_OP='DELETE' then return OLD;else return NEW;end if;
end$$;
revoke all on function public.guard_complete_source_wallet_authority() from public,anon,authenticated,service_role;
do $$declare t text;begin foreach t in array array['reconciliation_adjustments','investment_portfolios','holdings','account_shares'] loop execute format('create trigger guard_complete_source_wallet_authority before insert or update or delete on public.%I for each row execute function public.guard_complete_source_wallet_authority()',t);end loop;end$$;


-- 021 finova_consolidated_investment_roi
-- TEST ONLY. Independently reviewed dated investment scope. No raw economic/holding/balance or live quote write.
create table public.finova_roi_reviews(id uuid primary key,user_id uuid not null references auth.users(id),intake_actor uuid not null references auth.users(id),manifest jsonb not null,projection jsonb not null,digest text not null unique,created_at timestamptz not null default clock_timestamp(),check(user_id<>intake_actor));
create table public.finova_roi_confirms(id uuid primary key references public.finova_roi_reviews(id),reviewer uuid not null references auth.users(id),digest text not null);
create table public.finova_roi_commits(id uuid primary key references public.finova_roi_confirms(id),user_id uuid not null references auth.users(id),confirmed_at timestamptz not null default clock_timestamp());
create table public.finova_roi_voids(id uuid primary key references public.finova_roi_commits(id),user_id uuid not null references auth.users(id),reason text not null check(length(trim(reason))>0),voided_at timestamptz not null default clock_timestamp());
do $$declare t text;begin foreach t in array array['finova_roi_reviews','finova_roi_confirms','finova_roi_commits','finova_roi_voids'] loop execute format('alter table public.%I enable row level security',t);execute format('revoke all on public.%I from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer',t);execute format('create trigger immutable_finova_roi before update or delete on public.%I for each row execute function public.deny_exact_execution_evidence_mutation()',t);end loop;end$$;
create function public.finova_roi_amount(j jsonb,k text,signed boolean default false) returns numeric language plpgsql immutable set search_path='' as $$declare v text:=j->>k;begin if jsonb_typeof(j->k) is distinct from 'string' or coalesce(v,'')!~'^-?(0|[1-9][0-9]{0,17})(\.[0-9]{1,18})?$' or (not signed and v::numeric<0) then raise exception 'Exact decimal string required: %',k;end if;return v::numeric;end$$;
create function public.finova_roi_date(j jsonb,k text) returns date language plpgsql immutable set search_path='' as $$declare s text:=j->>k;begin if coalesce(s,'')!~'^\d{4}-\d{2}-\d{2}$' then raise exception 'Exact source date required';end if;return s::date;end$$;
create function public.finova_roi_stamp(j jsonb,k text) returns timestamptz language plpgsql stable set search_path='' as $$declare s text:=j->>k;begin if coalesce(s,'')!~'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(Z|[+-]\d{2}:\d{2})$' then raise exception 'Exact source timestamp required';end if;return s::timestamptz;end$$;
create function public.finova_roi_source(m jsonb,x jsonb) returns boolean language sql immutable set search_path='' as $$select coalesce(m->'documents' ? (x->>'document_sha'),false) and coalesce(x->>'ordinal','')~'^[A-Za-z0-9._:-]{1,120}$' and coalesce(trim(x->>'source_ref'),'')<>''$$;
create function public.finova_roi_key(x jsonb) returns text language sql immutable set search_path='' as $$select (x->>'document_sha')||':'||(x->>'ordinal')$$;
create function public.finova_roi_docs(m jsonb,docs bytea[]) returns boolean language plpgsql immutable set search_path='' as $$declare h text;seen text[]:='{}';i int:=0;begin if jsonb_typeof(m->'documents') is distinct from 'array' or cardinality(docs) is distinct from jsonb_array_length(m->'documents') or cardinality(docs) not between 1 and 128 then return false;end if;for h in select value from jsonb_array_elements_text(m->'documents') loop i:=i+1;if h!~'^[a-f0-9]{64}$' or h=any(seen) or docs[i] is null or octet_length(docs[i]) not between 1 and 20000000 or encode(sha256(docs[i]),'hex')<>h then return false;end if;seen:=array_append(seen,h);end loop;return true;end$$;
create function public.finova_roi_rate(m jsonb,x jsonb,cur_ text,d date,mark_ boolean default false) returns numeric language plpgsql immutable set search_path='' as $$declare r numeric;begin
 if cur_='SAR' then if x->>'fx_rate' is not null or x->>'fx_date' is not null then raise exception 'Native SAR requires no FX';end if;return 1;end if;
 if coalesce(cur_,'') not in('USD','EUR','GBP','AED','KWD','BHD','OMR','QAR','JPY','CHF','CAD','AUD','HKD','SGD') or not public.finova_roi_source(m,x->'fx_source') or x->>'fx_date' is distinct from d::text or coalesce(x->>'fx_basis','') not in('dated_reference','actual_settlement') or (mark_ and x->>'fx_basis'<>'dated_reference') then raise exception 'Exact same-date source FX and stated basis required';end if;r:=public.finova_roi_amount(x,'fx_rate');if r<=0 then raise exception 'Positive exact FX required';end if;return r;end$$;
create function public.finova_roi_fx_register(b jsonb,x jsonb,cur_ text,d date,r numeric) returns jsonb language plpgsql immutable set search_path='' as $$declare k text:=cur_||':'||d::text;begin if cur_='SAR' or x->>'fx_basis'='actual_settlement' then return b;end if;if (b?k) and (b->>k)::numeric<>r then raise exception 'Conflicting same-date reference FX';end if;return jsonb_set(b,array[k],to_jsonb(trim_scale(r)::text));end$$;
create function public.finova_roi_fraction(n numeric,d numeric) returns jsonb language plpgsql immutable set search_path='' as $$declare f numeric;a numeric;b numeric;x numeric;y numeric;t numeric;begin if d=0 then return null;end if;if d<0 then n:=-n;d:=-d;end if;f:=('1'||repeat('0',greatest(scale(n),scale(d))))::numeric;a:=n*f;b:=d*f;x:=abs(a);y:=b;while y<>0 loop t:=mod(x,y);x:=y;y:=t;end loop;if x=0 then x:=1;end if;return jsonb_build_object('numerator',div(a,x)::text,'denominator',div(b,x)::text);end$$;
create function public.finova_roi_universe(u uuid) returns jsonb language plpgsql stable security definer set search_path='' as $$
declare r record;out_ jsonb:='[]';extra jsonb;table_ text;kind_ text;missing text[]:='{}';begin
 if not public.exception_owner(u) then raise exception 'Approved owner required';end if;
 for r in select a.id,a.name,coalesce(a.currency,'SAR') currency,(coalesce(trim(a.owner),'')='' and not exists(select 1 from public.account_shares s where s.account_id=a.id)) private_scope,(select coalesce(jsonb_agg(ip.id::text order by ip.id),'[]') from public.investment_portfolios ip where ip.user_id=u and ip.account_id=a.id) portfolios from public.accounts a where a.user_id=u and a.type='Investment' order by a.id loop out_:=out_||jsonb_build_array(jsonb_build_object('subject_key','account:'||r.id::text,'kind','account','currency',r.currency,'private_scope',r.private_scope,'portfolios',r.portfolios,'label',r.name));end loop;
 foreach table_ in array array['retirement_provider_plans','pension_accounts','assets','commodity_holdings'] loop
  if to_regclass('public.'||table_) is null then missing:=array_append(missing,table_);continue;end if;kind_:=case table_ when 'retirement_provider_plans' then 'retirement' when 'pension_accounts' then 'pension' when 'assets' then 'asset' else 'commodity' end;
  execute format('select coalesce(jsonb_agg(jsonb_build_object(''subject_key'',$2||'':''||x.id::text,''kind'',$2,''currency'',coalesce(to_jsonb(x)->>''currency'',''SAR''),''private_scope'',coalesce(trim(to_jsonb(x)->>''owner''),'''')='''',''label'',coalesce(to_jsonb(x)->>''label'',to_jsonb(x)->>''name'',x.id::text),''type'',to_jsonb(x)->>''type'') order by x.id),''[]''::jsonb) from public.%I x where x.user_id=$1',table_) into extra using u,kind_;out_:=out_||extra;
 end loop;
 return jsonb_build_object('subjects',out_,'missing_scope_tables',to_jsonb(missing),'orphan_portfolio',exists(select 1 from public.investment_portfolios ip left join public.accounts a on a.id=ip.account_id and a.user_id=ip.user_id and a.type='Investment' where ip.user_id=u and a.id is null));
end$$;
-- Compatible existing source commits are reconciled; they are never duplicated as another provider economic effect.
create function public.finova_roi_bound_source(u uuid,p jsonb,k text,lo date,hi date,actual_flows jsonb) returns text language plpgsql security definer set search_path='' as $$
declare l jsonb:=p->'authority_link';kind_ text:=coalesce(l->>'kind','');a uuid;rid uuid;pr record;s jsonb;f jsonb;expected jsonb:='[]';raw jsonb;open_ numeric;close_ numeric;oc numeric;cc numeric;v numeric;has_existing boolean;typ text;act text;
begin
 if k not like 'account:%' then if kind_ is distinct from 'original_period_packet' then raise exception 'Standalone provider requires independently reviewed original period report';end if;return kind_;end if;
 a:=split_part(k,':',2)::uuid;
 if kind_='original_period_packet' then
  if to_regclass('public.finova_managed_ledger_commits') is not null then execute 'select exists(select 1 from public.finova_managed_ledger_reviews r join public.finova_managed_ledger_commits c on c.id=r.id left join public.finova_managed_ledger_voids z on z.id=r.id where c.user_id=$1 and z.id is null and r.projection->>''account_id''=$2::text and r.period_start=$3 and r.cutoff=$4 and r.projection->>''coverage_complete''=''true'')' into has_existing using u,a,lo,hi;if has_existing then raise exception 'Compatible existing managed source must be reconciled, not duplicated';end if;end if;
  if to_regclass('public.finova_fund_source_commits') is not null then execute 'select exists(select 1 from public.finova_fund_source_commits c join public.investment_portfolios ip on ip.id=c.portfolio_id and ip.user_id=c.user_id where c.user_id=$1 and ip.account_id=$2 and c.period_start=$3 and c.cutoff=$4 and not exists(select 1 from public.finova_fund_source_commits z where z.predecessor=c.id))' into has_existing using u,a,lo,hi;if has_existing then raise exception 'Compatible existing fund source must be reconciled, not duplicated';end if;end if;
  if to_regclass('public.source_native_recovery_reports') is not null then execute 'select exists(select 1 from public.source_native_recovery_reports r where r.user_id=$1 and r.account_id=$2 and r.cutoff=$3 and r.source_type=''wallet'')' into has_existing using u,a,hi;if has_existing then raise exception 'Compatible original wallet source must be reconciled, not duplicated';end if;end if;
  return kind_;
 end if;
 rid:=(l->>'review_id')::uuid;
 if kind_='managed' and to_regclass('public.finova_managed_ledger_commits') is not null then
  execute 'select r.projection,r.manifest,r.digest from public.finova_managed_ledger_reviews r join public.finova_managed_ledger_commits c on c.id=r.id join public.finova_managed_ledger_confirms f on f.id=r.id and f.digest=r.digest and f.reviewer not in(r.user_id,r.intake_actor) left join public.finova_managed_ledger_voids z on z.id=r.id where r.id=$1 and c.user_id=$2 and z.id is null and r.projection->>''account_id''=$3::text and r.period_start=$4 and r.cutoff=$5' into pr using rid,u,a,lo,hi;
  if pr.projection is null or pr.digest is distinct from l->>'digest' then raise exception 'Exact active managed source review required';end if;execute 'select public.finova_managed_project($1,$2)' into s using u,pr.manifest;if s is distinct from pr.projection or s->>'coverage_complete' is distinct from 'true' or s->>'closing_nav' is null or s->>'currency' is distinct from p->>'currency' then raise exception 'Managed source stale/incomplete';end if;
  select sum((value->>'opening_nav')::numeric),sum((value->>'opening_cash')::numeric) into open_,oc from jsonb_array_elements(s->'portfolios');close_:=(s->>'closing_nav')::numeric;cc:=(s->>'cash')::numeric;
  for f in select value from jsonb_array_elements(s->'events') loop typ:=f->>'kind';act:=f->>'action';if typ in('deposit','withdrawal') and act in('settle','posted','reverse') then v:=(f->>'amount')::numeric*(case when typ='deposit' then 1 else -1 end)*(case when act='reverse' then -1 else 1 end);expected:=expected||jsonb_build_array(jsonb_build_object('key',public.finova_roi_key(f),'date',f->>'date','signed',trim_scale(v)::text));end if;end loop;
 elsif kind_='fund' and to_regclass('public.finova_fund_source_commits') is not null then
  execute 'select c.result,r.manifest,r.digest,c.portfolio_id from public.finova_fund_source_commits c join public.finova_fund_source_reviews r on r.id=c.id join public.finova_fund_source_confirmations f on f.id=c.id and f.digest=r.digest and f.reviewer not in(r.user_id,r.custodian) join public.investment_portfolios ip on ip.id=c.portfolio_id and ip.user_id=c.user_id where c.id=$1 and c.user_id=$2 and ip.account_id=$3 and c.period_start=$4 and c.cutoff=$5 and not exists(select 1 from public.finova_fund_source_commits z where z.predecessor=c.id)' into pr using rid,u,a,lo,hi;
  if pr.result is null or pr.digest is distinct from l->>'digest' or (select count(*) from public.investment_portfolios ip where ip.account_id=a and ip.user_id=u)<>1 then raise exception 'Exact complete single-provider fund scope required; shared wallet cannot be inferred';end if;
  execute 'select public.finova_fund_project($1)' into s using pr.manifest;if s is distinct from pr.result or s->>'coverage_complete' is distinct from 'true' or (s->>'orders_pending')::int<>0 or s->>'currency' is distinct from p->>'currency' then raise exception 'Fund source stale or incomplete';end if;
  oc:=(s->>'opening_cash')::numeric;cc:=(s->>'closing_cash')::numeric;open_:=oc+(s->>'opening_mark')::numeric;close_:=cc+(s->>'closing_mark')::numeric;
  for f in select value from jsonb_array_elements(s->'events') loop typ:=f->>'kind';if typ in('contribution','withdrawal','funding_return') then v:=(f->>'amount')::numeric*(case when typ='contribution' then 1 else -1 end);expected:=expected||jsonb_build_array(jsonb_build_object('key',public.finova_roi_key(f),'date',f->>'date','signed',trim_scale(v)::text));end if;end loop;
 elsif kind_='native_wallet' and to_regclass('public.source_native_recovery_reports') is not null then
  execute 'select r.id,r.expected_rows,r.opening_minor,r.source_cash_minor,r.source_cash_document_sha,r.cutoff,r.review_sha from public.source_native_recovery_reports r where r.id=$1 and r.user_id=$2 and r.account_id=$3 and r.cutoff=$4 and r.source_type=''wallet'' and r.reviewed_by<>r.user_id' into pr using rid,u,a,hi;
  if pr.id is null or pr.review_sha is distinct from l->>'digest' or pr.opening_minor<>0 or p->>'currency' is distinct from 'SAR' or p->>'valuation_method' is distinct from 'carrying_principal' then raise exception 'Exact first-funding native wallet carrying report required';end if;
  execute 'select jsonb_build_object(''count'',count(*),''first'',min(event_date),''min_ordinal'',min(ordinal),''max_ordinal'',max(ordinal),''cash'',coalesce(sum(amount_minor),0)::text,''principal'',coalesce(sum(-amount_minor) filter(where kind in(''funding'',''cancellation'',''principal_return'')),0)::text,''flows'',coalesce(jsonb_agg(jsonb_build_object(''key'',doc_sha||'':''||ordinal::text,''date'',event_date::text,''signed'',trim_scale(amount_minor::numeric/100)::text)) filter(where kind in(''external_deposit'',''cash_deposit'',''external_withdrawal'')),''[]''::jsonb)) from public.source_native_recovery_rows where report_id=$1 and user_id=$2' into s using rid,u;
  if (s->>'count')::int<>pr.expected_rows or (s->>'min_ordinal')::int<>1 or (s->>'max_ordinal')::int<>pr.expected_rows or (s->>'cash')::numeric<>pr.source_cash_minor or (s->>'first')::date<lo or (s->>'principal')::numeric<0 then raise exception 'Original native wallet roll-forward or first-funding scope differs';end if;
  if to_regclass('public.source_wallet_account_authority_commits') is not null then execute 'select c.snapshot,r.plan from public.source_wallet_account_authority_commits c join public.source_wallet_account_authority_reviews r on r.id=c.review_id where c.report_id=$1 and c.user_id=$2' into pr using rid,u;if pr.snapshot is not null then execute 'select public.source_wallet_authority_snapshot($1,$2,$3)' into raw using u,rid,pr.plan;if raw is distinct from pr.snapshot then raise exception 'Existing native wallet economic authority held stale';end if;end if;end if;
  open_:=0;oc:=0;cc:=(s->>'cash')::numeric/100;close_:=cc+(s->>'principal')::numeric/100;expected:=s->'flows';
 else raise exception 'Unsupported or absent exact provider source authority';end if;
 if open_<>public.finova_roi_amount(p->'opening','total') or close_<>public.finova_roi_amount(p->'closing','total') or oc<>public.finova_roi_amount(p->'opening','cash') or cc<>public.finova_roi_amount(p->'closing','cash') or (select coalesce(jsonb_agg(value order by value->>'key'),'[]') from jsonb_array_elements(expected)) is distinct from (select coalesce(jsonb_agg(value order by value->>'key'),'[]') from jsonb_array_elements(actual_flows)) then raise exception 'Provider period values, cash or exact boundary source rows disagree with existing authority';end if;
 return kind_;
end$$;
create function public.finova_roi_project(u uuid,m jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
declare universe jsonb;subjects jsonb;p jsonb;x jsonb;o jsonb;c jsonb;f jsonb;peer jsonb;g jsonb;b jsonb;bm jsonb;subject jsonb;ports jsonb:='{}';groups jsonb:='{}';boundaries jsonb:='{}';marks jsonb;actual_flows jsonb;outs jsonb:='[]';audit jsonb:='[]';occ jsonb:='[]';peer_seen jsonb:='[]';fx_book jsonb:='{}';used text[]:='{}';provider_keys text[]:='{}';class_ text;cur_ text;k text;key_ text;group_ text;src text;dir text;kind_ text;method_ text;link_ text;period_ text;lo date;hi date;d date;bd date;openstamp timestamptz;closestamp timestamptz;stamp timestamptz;timekey text;scope_ok boolean;complete_ boolean:=true;twr_ok boolean:=true;missing int:=0;internal_pairs int:=0;external_groups int:=0;
 ov numeric;cv numeric;oc numeric;cc numeric;openbase numeric;closebase numeric;rate numeric;amount numeric;signed_ numeric;base_ numeric;ownflow numeric;ownweight numeric;extnet numeric:=0;extin numeric:=0;extout numeric:=0;weighted numeric:=0;totalopen numeric:=0;totalclose numeric:=0;gain numeric;den numeric;days numeric;totalcashopen numeric:=0;totalcashclose numeric:=0;vbefore numeric;vafter numeric;bbefore numeric;bafter numeric;prevval numeric;netboundary numeric;tn numeric:=1;td numeric:=1;fr jsonb;source_reported jsonb;group_amt numeric;group_cnt int;pos_cnt int;neg_cnt int;peer_base numeric;flowlist jsonb;all_classes jsonb:='[]';
begin
 if not public.exception_owner(u) or m->>'scope' is distinct from 'reviewed_consolidated_investment_period' or jsonb_typeof(m->'scope_complete') is distinct from 'boolean' or not public.finova_roi_source(m,m->'scope_source') or jsonb_typeof(m->'providers') is distinct from 'array' or jsonb_array_length(m->'providers') not between 1 and 100 or jsonb_typeof(m->'dispositions') is distinct from 'array' then raise exception 'Approved owner and original reviewed investment universe required';end if;
 period_:=m->>'period_kind';lo:=public.finova_roi_date(m,'period_start');hi:=public.finova_roi_date(m,'cutoff');openstamp:=public.finova_roi_stamp(m,'opening_timestamp');closestamp:=public.finova_roi_stamp(m,'closing_timestamp');days:=(hi-lo)::numeric;
 if hi<lo or closestamp<=openstamp or left(m->>'opening_timestamp',10)<>lo::text or left(m->>'closing_timestamp',10)<>hi::text or hi>timezone('Asia/Riyadh',now())::date or coalesce(period_,'') not in('calendar_year','lifetime') or (period_='calendar_year' and (lo<>make_date(extract(year from lo)::int,1,1) or extract(year from lo)<>extract(year from hi))) then raise exception 'Explicit calendar-year or lifetime dated period required';end if;
 universe:=public.finova_roi_universe(u);subjects:=universe->'subjects';scope_ok:=(m->>'scope_complete')::boolean and jsonb_array_length(universe->'missing_scope_tables')=0 and universe->>'orphan_portfolio'='false';
 for p in select value from jsonb_array_elements(m->'providers') loop
  k:=p->>'subject_key';key_:=p->>'provider_key';cur_:=p->>'currency';method_:=p->>'valuation_method';select value into subject from jsonb_array_elements(subjects) where value->>'subject_key'=k;
  if not found or k=any(used) or coalesce(trim(key_),'')='' or key_=any(provider_keys) or subject->>'private_scope' is distinct from 'true' or cur_ is distinct from subject->>'currency' or coalesce(method_,'') not in('market','provider_nav','carrying_principal','provider_policy_value','appraised_investment_value') or jsonb_typeof(p->'asset_classes') is distinct from 'array' or jsonb_array_length(p->'asset_classes')=0 or not public.finova_roi_source(m,p->'coverage_source') or jsonb_typeof(p->'coverage_complete') is distinct from 'boolean' or jsonb_typeof(p->'flows') is distinct from 'array' or jsonb_array_length(p->'flows')>5000 or jsonb_typeof(p->'noncapital_events') is distinct from 'array' then raise exception 'Unique private provider subject, currency, class and reviewed coverage required';end if;
  if subject->>'kind'='account' and p->'portfolio_ids' is distinct from subject->'portfolios' then raise exception 'Exact complete provider portfolio identity set required';end if;
  for class_ in select value from jsonb_array_elements_text(p->'asset_classes') loop if class_ not in('equities','funds','managed','sukuk','retirement','real_estate','commodities','other_investments') then raise exception 'Unsupported investment class';end if;if not all_classes@>jsonb_build_array(class_) then all_classes:=all_classes||jsonb_build_array(class_);end if;end loop;used:=array_append(used,k);provider_keys:=array_append(provider_keys,key_);
  o:=p->'opening';c:=p->'closing';
  if (p->>'coverage_complete')::boolean is not true or p->>'no_unresolved_pending_settlement' is distinct from 'true' or p->>'no_unresolved_economic_difference' is distinct from 'true' or o is null or c is null or o='null'::jsonb or c='null'::jsonb then complete_:=false;ports:=jsonb_set(ports,array[key_],jsonb_build_object('subject_key',k,'label',subject->>'label','currency',cur_,'asset_classes',p->'asset_classes','status','held_incomplete_provider'));continue;end if;
  if not public.finova_roi_source(m,o) or not public.finova_roi_source(m,c) or public.finova_roi_stamp(o,'timestamp')<>openstamp or public.finova_roi_stamp(c,'timestamp')<>closestamp or public.finova_roi_date(o,'date')<>lo or public.finova_roi_date(c,'date')<>hi then raise exception 'Exact same-cutoff provider endpoint instants required';end if;
  ov:=public.finova_roi_amount(o,'total');oc:=public.finova_roi_amount(o,'cash');cv:=public.finova_roi_amount(c,'total');cc:=public.finova_roi_amount(c,'cash');if public.finova_roi_amount(o,'asset_ex_cash')+oc<>ov or public.finova_roi_amount(c,'asset_ex_cash')+cc<>cv or (period_='lifetime' and (ov<>0 or p->>'first_funding_coverage' is distinct from 'true')) then raise exception 'Provider cash included exactly once; lifetime requires original zero opening and first funding';end if;
  rate:=public.finova_roi_rate(m,o,cur_,lo,true);fx_book:=public.finova_roi_fx_register(fx_book,o,cur_,lo,rate);openbase:=ov*rate;totalcashopen:=totalcashopen+oc*rate;rate:=public.finova_roi_rate(m,c,cur_,hi,true);fx_book:=public.finova_roi_fx_register(fx_book,c,cur_,hi,rate);closebase:=cv*rate;totalcashclose:=totalcashclose+cc*rate;
  foreach b in array array[o,c] loop src:=public.finova_roi_key(b);if occ@>jsonb_build_array(src) then raise exception 'Duplicate source valuation occurrence';end if;occ:=occ||jsonb_build_array(src);end loop;
  ownflow:=0;ownweight:=0;actual_flows:='[]';flowlist:='[]';
  for f in select value from jsonb_array_elements(p->'flows') loop
   d:=public.finova_roi_date(f,'date');stamp:=public.finova_roi_stamp(f,'timestamp');dir:=f->>'direction';kind_:=f->>'kind';group_:=f->>'group_ref';amount:=public.finova_roi_amount(f,'amount');
   if not public.finova_roi_source(m,f) or d<lo or d>hi or left(f->>'timestamp',10)<>d::text or stamp<=openstamp or stamp>closestamp or amount<=0 or coalesce(dir,'') not in('in','out') or coalesce(kind_,'') not in('external_contribution','external_withdrawal','external_investment_fee','internal_transfer') or (kind_ in('external_contribution','external_investment_fee') and dir<>'in') or (kind_='external_withdrawal' and dir<>'out') or coalesce(trim(group_),'')='' then raise exception 'Explicit actual signed boundary movement with source timing required';end if;
   src:=public.finova_roi_key(f);if occ@>jsonb_build_array(src) then raise exception 'Duplicate provider economic source occurrence';end if;occ:=occ||jsonb_build_array(src);
   signed_:=amount*(case when dir='in' then 1 else -1 end);rate:=public.finova_roi_rate(m,f,cur_,d);fx_book:=public.finova_roi_fx_register(fx_book,f,cur_,d,rate);base_:=signed_*rate;ownflow:=ownflow+base_;ownweight:=ownweight+base_*(hi-d);
   actual_flows:=actual_flows||jsonb_build_array(jsonb_build_object('key',src,'date',d::text,'signed',trim_scale(signed_)::text));
   if kind_='internal_transfer' then
    peer:=f->'internal_pair_source';if not public.finova_roi_source(m,peer) or peer->>'group_ref' is distinct from group_ or coalesce(trim(peer->>'relationship_reference'),'')='' or (f->'bank_peer' is not null and f->'bank_peer'<>'null'::jsonb) then raise exception 'Independently reviewed exact internal transfer relationship required, never external contribution';end if;peer_base:=0;
   else
    peer:=f->'bank_peer';if not public.finova_roi_source(m,peer) or peer->>'group_ref' is distinct from group_ or coalesce(peer->>'counterparty_kind','') not in('owned_bank','documented_external') or coalesce(trim(peer->>'relationship_reference'),'')='' then raise exception 'Independent external source/destination relationship required';end if;
    if peer->>'counterparty_kind'='owned_bank' and not exists(select 1 from public.accounts a where a.id=(peer->>'account_id')::uuid and a.user_id=u and a.type in('Checking','Savings') and coalesce(a.currency,'SAR')=peer->>'currency' and coalesce(trim(a.owner),'')='' and not exists(select 1 from public.account_shares z where z.account_id=a.id)) then raise exception 'Exact private external bank account required';end if;
    bd:=public.finova_roi_date(peer,'date');rate:=public.finova_roi_rate(m,peer,peer->>'currency',bd);fx_book:=public.finova_roi_fx_register(fx_book,peer,peer->>'currency',bd,rate);peer_base:=public.finova_roi_amount(peer,'signed_amount',true)*rate;if peer_base=0 or sign(peer_base)=sign(base_) then raise exception 'External counterpart direction must oppose provider flow';end if;
   end if;
   g:=coalesce(groups->group_,jsonb_build_object('type',case when kind_='internal_transfer' then 'internal' else 'external' end,'flows','[]'::jsonb,'peer',peer,'peer_base',trim_scale(peer_base)::text));
   if g->>'type' is distinct from (case when kind_='internal_transfer' then 'internal' else 'external' end) or g->'peer' is distinct from peer or g->>'peer_base' is distinct from trim_scale(peer_base)::text then raise exception 'Transfer group source identities conflict';end if;
   groups:=jsonb_set(groups,array[group_],g||jsonb_build_object('flows',(g->'flows')||jsonb_build_array(jsonb_build_object('provider_key',key_,'date',d::text,'timestamp',f->>'timestamp','signed_SAR',trim_scale(base_)::text))));
   if kind_<>'internal_transfer' then extnet:=extnet+base_;weighted:=weighted+base_*(hi-d);if base_>0 then extin:=extin+base_;else extout:=extout-base_;end if;timekey:=stamp::text;boundaries:=jsonb_set(boundaries,array[timekey],to_jsonb(coalesce((boundaries->>timekey)::numeric,0)+base_));end if;
   flowlist:=flowlist||jsonb_build_array(f||jsonb_build_object('signed_native',trim_scale(signed_)::text,'signed_SAR',trim_scale(base_)::text,'financial_posting',false));
  end loop;
  for f in select value from jsonb_array_elements(p->'noncapital_events') loop if not public.finova_roi_source(m,f) or coalesce(f->>'kind','') not in('internal_trade','reinvested_distribution','income_retained','fee_in_NAV','tax_in_NAV','principal_return_in_wallet','corporate_action','noncash_adjustment') then raise exception 'Explicit noncapital source classification required';end if;src:=public.finova_roi_key(f);if occ@>jsonb_build_array(src) then raise exception 'Source already counted as flow';end if;occ:=occ||jsonb_build_array(src);end loop;
  link_:=public.finova_roi_bound_source(u,p,k,lo,hi,actual_flows);source_reported:=p->'provider_reported_returns';
  if source_reported is not null and source_reported<>'null'::jsonb then if not public.finova_roi_source(m,source_reported) or source_reported->>'period_start' is distinct from lo::text or source_reported->>'cutoff' is distinct from hi::text then raise exception 'Provider reported return requires original identical period';end if;if source_reported->>'TWR_percent' is not null then perform public.finova_roi_amount(source_reported,'TWR_percent',true);end if;if source_reported->>'MWR_percent' is not null then perform public.finova_roi_amount(source_reported,'MWR_percent',true);if coalesce(source_reported->>'MWR_method','') not in('IRR','XIRR','Modified Dietz') then raise exception 'Reported MWR method required';end if;end if;end if;
  gain:=closebase-openbase-ownflow;den:=openbase+ownflow;marks:=p->'boundary_marks';
  ports:=jsonb_set(ports,array[key_],jsonb_build_object('subject_key',k,'label',subject->>'label','currency',cur_,'valuation_method',method_,'asset_classes',p->'asset_classes','status','reviewed_provider_period','source_authority',link_,'opening_native',trim_scale(ov)::text,'closing_native',trim_scale(cv)::text,'opening_cash_native',trim_scale(oc)::text,'closing_cash_native',trim_scale(cc)::text,'opening_SAR',trim_scale(openbase)::text,'closing_SAR',trim_scale(closebase)::text,'net_provider_boundary_flow_SAR',trim_scale(ownflow)::text,'gain_SAR',trim_scale(gain)::text,'simple_return_percent',case when den>0 then public.finova_roi_fraction(gain*100,den) end,'modified_dietz_percent',case when days>0 and openbase*days+ownweight>0 then public.finova_roi_fraction(gain*days*100,openbase*days+ownweight) end,'source_reported_returns',source_reported,'flows',flowlist,'noncapital_events',p->'noncapital_events','boundary_marks',marks));totalopen:=totalopen+openbase;totalclose:=totalclose+closebase;
 end loop;
 for x in select value from jsonb_array_elements(m->'dispositions') loop
  k:=x->>'subject_key';select value into subject from jsonb_array_elements(subjects) where value->>'subject_key'=k;
  if not found or k=any(used) or not public.finova_roi_source(m,x) or coalesce(trim(x->>'reason'),'')='' then raise exception 'Exact unique investment-universe disposition required';end if;
  if x->>'kind'='documented_duplicate_alias' then if not (ports?(x->>'primary_provider_key')) or x->>'alias_basis' is distinct from 'same_legal_economic_asset' or x->>'alias_source_identity' is distinct from x->>'primary_provider_key' or subject->>'private_scope' is distinct from 'true' then raise exception 'Duplicate representation requires exact primary source and proof';end if;
  elsif x->>'kind'='documented_noninvestment' then if subject->>'kind'<>'asset' then raise exception 'Investment account or retirement cannot be discarded as noninvestment';end if;
  elsif x->>'kind'='documented_not_owned' then if subject->>'private_scope' is distinct from 'false' then raise exception 'Personal investment cannot be excluded';end if;else raise exception 'Unsupported scope disposition';end if;used:=array_append(used,k);audit:=audit||jsonb_build_array(x);
 end loop;
 select count(*) into missing from jsonb_array_elements(subjects) where not (value->>'subject_key'=any(used));scope_ok:=scope_ok and missing=0;complete_:=complete_ and scope_ok;
 for g in select value from jsonb_each(groups) loop
  select count(*),sum((value->>'signed_SAR')::numeric),count(*) filter(where (value->>'signed_SAR')::numeric>0),count(*) filter(where (value->>'signed_SAR')::numeric<0) into group_cnt,group_amt,pos_cnt,neg_cnt from jsonb_array_elements(g->'flows');
  peer:=g->'peer';src:=public.finova_roi_key(peer);if peer_seen@>jsonb_build_array(src) or occ@>jsonb_build_array(src) then raise exception 'Counterpart original source must be used only once';end if;peer_seen:=peer_seen||jsonb_build_array(src);
  if g->>'type'='internal' then
   if group_cnt<>2 or group_amt<>0 or pos_cnt<>1 or neg_cnt<>1 or (g->'flows'->0->>'provider_key') is not distinct from (g->'flows'->1->>'provider_key') or (g->'flows'->0->>'date') is distinct from (g->'flows'->1->>'date') or (g->'flows'->0->>'timestamp')::timestamptz is distinct from (g->'flows'->1->>'timestamp')::timestamptz then raise exception 'Internal transfer needs two exact reciprocal providers at same boundary';end if;internal_pairs:=internal_pairs+1;
  else if group_amt+(g->>'peer_base')::numeric<>0 or pos_cnt>0 and neg_cnt>0 then raise exception 'External source must match once including documented allocated split';end if;external_groups:=external_groups+1;end if;
 end loop;
 if complete_ and totalopen>0 then
  prevval:=totalopen;
  for timekey in select key from jsonb_each(boundaries) order by key::timestamptz loop
   stamp:=timekey::timestamptz;netboundary:=(boundaries->>timekey)::numeric;bbefore:=0;bafter:=0;
   for p in select value from jsonb_each(ports) loop
    marks:=p->'boundary_marks';if jsonb_typeof(marks) is distinct from 'array' then twr_ok:=false;exit;end if;
    select value into bm from jsonb_array_elements(marks) where public.finova_roi_stamp(value,'timestamp')=stamp;
    if not found or (select count(*) from jsonb_array_elements(marks) x where public.finova_roi_stamp(x.value,'timestamp')=stamp)<>1 or not public.finova_roi_source(m,bm) or bm->>'basis' is distinct from 'immediate_before_after_actual_flow' then twr_ok:=false;exit;end if;
    d:=public.finova_roi_date(bm,'date');if d<>timezone('Asia/Riyadh',stamp)::date then twr_ok:=false;exit;end if;cur_:=p->>'currency';rate:=public.finova_roi_rate(m,bm,cur_,d,true);fx_book:=public.finova_roi_fx_register(fx_book,bm,cur_,d,rate);vbefore:=public.finova_roi_amount(bm,'before_total')*rate;vafter:=public.finova_roi_amount(bm,'after_total')*rate;
    src:=public.finova_roi_key(bm);if occ@>jsonb_build_array(src) or peer_seen@>jsonb_build_array(src) then raise exception 'Duplicate TWR boundary source occurrence';end if;occ:=occ||jsonb_build_array(src);
    select coalesce(sum((value->>'signed_SAR')::numeric),0) into ownflow from jsonb_array_elements(p->'flows') where (value->>'timestamp')::timestamptz=stamp;if vafter-vbefore<>ownflow then twr_ok:=false;exit;end if;bbefore:=bbefore+vbefore;bafter:=bafter+vafter;
   end loop;
   if not twr_ok or bafter-bbefore<>netboundary or prevval<=0 or bafter<=0 then twr_ok:=false;exit;end if;fr:=public.finova_roi_fraction(tn*bbefore,td*prevval);tn:=(fr->>'numerator')::numeric;td:=(fr->>'denominator')::numeric;prevval:=bafter;
  end loop;
  if twr_ok and prevval>0 then fr:=public.finova_roi_fraction(tn*totalclose,td*prevval);tn:=(fr->>'numerator')::numeric;td:=(fr->>'denominator')::numeric;else twr_ok:=false;end if;
 else twr_ok:=false;end if;
 gain:=totalclose-totalopen-extnet;den:=totalopen+extnet;for p in select value from jsonb_each(ports) order by value->>'label' loop outs:=outs||jsonb_build_array(p-'boundary_marks');end loop;
 return jsonb_build_object('status',case when complete_ then 'reviewed_complete_dated_investment_ROI' else 'held_incomplete_investment_ROI' end,'period_kind',period_,'period_start',lo,'cutoff',hi,'opening_timestamp',m->>'opening_timestamp','closing_timestamp',m->>'closing_timestamp','scope_complete',complete_,'source_universe',universe,'missing_subjects',missing,'dispositions',audit,'provider_count',jsonb_array_length(outs),'asset_classes',all_classes,'providers',outs,'external_groups',external_groups,'internal_pairs',internal_pairs,'opening_SAR',case when complete_ then trim_scale(totalopen)::text end,'closing_SAR',case when complete_ then trim_scale(totalclose)::text end,'opening_cash_included_SAR',case when complete_ then trim_scale(totalcashopen)::text end,'closing_cash_included_SAR',case when complete_ then trim_scale(totalcashclose)::text end,'external_in_SAR',case when complete_ then trim_scale(extin)::text end,'external_out_SAR',case when complete_ then trim_scale(extout)::text end,'net_external_SAR',case when complete_ then trim_scale(extnet)::text end,'gain_SAR',case when complete_ then trim_scale(gain)::text end,'simple_return_percent',case when complete_ and den>0 then public.finova_roi_fraction(gain*100,den) end,'modified_dietz_percent',case when complete_ and days>0 and totalopen*days+weighted>0 then public.finova_roi_fraction(gain*days*100,totalopen*days+weighted) end,'TWR_percent',case when complete_ and twr_ok then public.finova_roi_fraction((tn-td)*100,td) end,'TWR_status',case when complete_ and twr_ok then 'exact_chain_linked_same_instant_source_marks' else 'held_missing_exact_boundary_marks' end,'IRR_MWR_percent',null,'IRR_status','not_calculated_no_exact_consolidated_IRR_authority','cash_included_once',true,'internal_transfer_external_capital','0','current_live_return_authority',false,'financial_posting',false);
end$$;
create function public.retain_finova_consolidated_roi(p_id uuid,u uuid,m jsonb,docs bytea[]) returns text language plpgsql security definer set search_path='' as $$declare a uuid:=auth.uid();v jsonb;dg text;begin if a is null or a=u or not public.finova_roi_docs(m,docs) then raise exception 'Independent original period source bytes required';end if;v:=public.finova_roi_project(u,m);dg:=encode(sha256(convert_to(jsonb_build_array(u,m,v)::text,'UTF8')),'hex');insert into public.finova_roi_reviews values(p_id,u,a,m,v,dg,clock_timestamp());return dg;end$$;
create function public.confirm_finova_consolidated_roi(p_id uuid,m jsonb,docs bytea[],dg text) returns jsonb language plpgsql security definer set search_path='' as $$declare a uuid:=auth.uid();r public.finova_roi_reviews;v jsonb;begin select * into r from public.finova_roi_reviews where id=p_id for update;if not found or a is null or a in(r.user_id,r.intake_actor) or r.manifest is distinct from m or r.digest is distinct from dg or not public.finova_roi_docs(m,docs) then raise exception 'Independent exact source confirmation required';end if;v:=public.finova_roi_project(r.user_id,m);if v is distinct from r.projection then raise exception 'Provider investment universe/source changed';end if;insert into public.finova_roi_confirms values(p_id,a,dg);return v;end$$;
create function public.commit_my_consolidated_roi(p_id uuid,dg text,confirmed boolean) returns jsonb language plpgsql security definer set search_path='' as $$declare u uuid:=auth.uid();r public.finova_roi_reviews;v jsonb;begin if confirmed is distinct from true or not public.exception_owner(u) then raise exception 'Explicit approved owner required';end if;perform pg_advisory_xact_lock(hashtextextended(u::text,0));select a.* into r from public.finova_roi_reviews a join public.finova_roi_confirms b on b.id=a.id and b.digest=a.digest and b.reviewer not in(a.user_id,a.intake_actor) where a.id=p_id and a.user_id=u and a.digest=dg;if not found then raise exception 'Independent reviewed period required';end if;if exists(select 1 from public.finova_roi_commits where id=p_id) then raise exception 'Reviewed period already committed';end if;v:=public.finova_roi_project(u,r.manifest);if v is distinct from r.projection then raise exception 'Provider investment universe/source changed';end if;
 if exists(select 1 from public.finova_roi_reviews a join public.finova_roi_commits c on c.id=a.id left join public.finova_roi_voids z on z.id=a.id where c.user_id=u and z.id is null and a.projection->>'period_kind'=v->>'period_kind' and a.projection->>'period_start'=v->>'period_start' and a.projection->>'cutoff'=v->>'cutoff') then raise exception 'Active same period review exists; correct prior source first';end if;insert into public.finova_roi_commits values(p_id,u,clock_timestamp());return v;end$$;
create function public.void_my_consolidated_roi(p_id uuid,reason text,confirmed boolean) returns boolean language plpgsql security definer set search_path='' as $$declare u uuid:=auth.uid();begin if confirmed is distinct from true or not public.exception_owner(u) or coalesce(trim(reason),'')='' or not exists(select 1 from public.finova_roi_commits where id=p_id and user_id=u) then raise exception 'Explicit owner correction required';end if;perform pg_advisory_xact_lock(hashtextextended(u::text,0));insert into public.finova_roi_voids values(p_id,u,trim(reason),clock_timestamp()) on conflict do nothing;return true;end$$;
create function public.read_my_consolidated_roi() returns jsonb language plpgsql security definer set search_path='' as $$declare u uuid:=auth.uid();r record;v jsonb;out_ jsonb:='[]';begin if not public.exception_owner(u) then raise exception 'Approved owner only';end if;for r in select a.*,c.id commit_id,z.reason from public.finova_roi_reviews a join public.finova_roi_confirms b on b.id=a.id and b.digest=a.digest and b.reviewer not in(a.user_id,a.intake_actor) left join public.finova_roi_commits c on c.id=a.id left join public.finova_roi_voids z on z.id=a.id where a.user_id=u order by a.projection->>'cutoff' desc,a.id loop if r.reason is not null then out_:=out_||jsonb_build_array(r.projection||jsonb_build_object('id',r.id,'review_status','voided','void_reason',r.reason));continue;end if;begin v:=public.finova_roi_project(u,r.manifest);if v is distinct from r.projection then raise exception 'Source scope changed';end if;out_:=out_||jsonb_build_array(v||jsonb_build_object('id',r.id,'digest',r.digest,'review_status',case when r.commit_id is null then 'awaiting_owner' else 'committed' end));exception when others then out_:=out_||jsonb_build_array(jsonb_build_object('id',r.id,'review_status','held_stale_scope','financial_posting',false));end;end loop;return out_;end$$;
revoke all on function public.finova_roi_amount(jsonb,text,boolean),public.finova_roi_date(jsonb,text),public.finova_roi_stamp(jsonb,text),public.finova_roi_source(jsonb,jsonb),public.finova_roi_key(jsonb),public.finova_roi_docs(jsonb,bytea[]),public.finova_roi_rate(jsonb,jsonb,text,date,boolean),public.finova_roi_fx_register(jsonb,jsonb,text,date,numeric),public.finova_roi_fraction(numeric,numeric),public.finova_roi_universe(uuid),public.finova_roi_bound_source(uuid,jsonb,text,date,date,jsonb),public.finova_roi_project(uuid,jsonb),public.retain_finova_consolidated_roi(uuid,uuid,jsonb,bytea[]),public.confirm_finova_consolidated_roi(uuid,jsonb,bytea[],text),public.commit_my_consolidated_roi(uuid,text,boolean),public.void_my_consolidated_roi(uuid,text,boolean),public.read_my_consolidated_roi() from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.retain_finova_consolidated_roi(uuid,uuid,jsonb,bytea[]) to finova_source_custodian;
grant execute on function public.confirm_finova_consolidated_roi(uuid,jsonb,bytea[],text) to finova_source_reviewer;
grant execute on function public.commit_my_consolidated_roi(uuid,text,boolean),public.void_my_consolidated_roi(uuid,text,boolean),public.read_my_consolidated_roi() to authenticated;


-- 022 recovered_bank_account_scope
-- TEST-ONLY RECOVERY CANDIDATE. Recreated from reviewed requirements, not the lost build.
-- No production application. Independently retained issuer bytes and owner attestation when required.
do $$begin if not exists(select 1 from pg_roles where rolname='finova_source_custodian') then create role finova_source_custodian nologin;end if;if not exists(select 1 from pg_roles where rolname='finova_source_reviewer') then create role finova_source_reviewer nologin;end if;end$$;
create table public.recovered_bank_scope_reviews(id uuid primary key,user_id uuid not null references auth.users(id),intake_actor uuid not null references auth.users(id),plan jsonb not null,snapshot jsonb not null,digest text not null,created_at timestamptz not null default now(),check(user_id<>intake_actor));
create table public.recovered_bank_scope_confirmations(review_id uuid primary key references public.recovered_bank_scope_reviews(id),reviewer_actor uuid not null references auth.users(id),digest text not null,reviewed_at timestamptz not null default now());
create table public.recovered_bank_scope_commits(review_id uuid primary key references public.recovered_bank_scope_reviews(id),user_id uuid not null references auth.users(id),account_id uuid not null references public.accounts(id),mode text not null,source_identity_hash text not null unique,opening numeric not null,closing numeric not null,issuer_cutoff date not null,owner_cutoff date,source_count integer not null,committed_at timestamptz not null default now());
create table public.recovered_bank_scope_rows(review_id uuid not null references public.recovered_bank_scope_commits(review_id),source_ordinal integer not null,source_hash text not null unique,transaction_id uuid not null unique references public.transactions(id),source_row jsonb not null,book_snapshot jsonb not null,primary key(review_id,source_ordinal));
create table public.recovered_bank_scope_legacy(review_id uuid not null references public.recovered_bank_scope_commits(review_id),transaction_id uuid primary key references public.transactions(id),before_book jsonb not null,rejected_book jsonb not null);
create table public.recovered_bank_scope_holds(review_id uuid primary key references public.recovered_bank_scope_reviews(id),user_id uuid not null references auth.users(id),account_id uuid not null references public.accounts(id),reason text not null,source_count integer not null,blocks_account_application boolean not null,created_at timestamptz not null default now());
create function public.reject_recovered_bank_scope_mutation() returns trigger language plpgsql security definer set search_path='' as $$begin raise exception 'Immutable recovered source review';end$$;
revoke all on function public.reject_recovered_bank_scope_mutation() from public,anon,authenticated,service_role;
do $$declare t text;begin foreach t in array array['recovered_bank_scope_reviews','recovered_bank_scope_confirmations','recovered_bank_scope_commits','recovered_bank_scope_rows','recovered_bank_scope_legacy','recovered_bank_scope_holds'] loop execute format('alter table public.%I enable row level security',t);execute format('revoke all on public.%I from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer',t);execute format('create trigger immutable_recovered_bank_scope before update or delete on public.%I for each row execute function public.reject_recovered_bank_scope_mutation()',t);end loop;end$$;
create function public.recovered_bank_scope_snapshot(u uuid) returns jsonb language sql volatile security definer set search_path='' as $$
 select jsonb_build_object(
 'accounts',(select coalesce(jsonb_agg(to_jsonb(t) order by id),'[]') from public.accounts t where user_id=u),
 'bank',(select coalesce(jsonb_agg(to_jsonb(t) order by id),'[]') from public.transactions t where user_id=u),
 'investment',(select coalesce(jsonb_agg(to_jsonb(t) order by id),'[]') from public.investment_transactions t where user_id=u),
 'portfolios',(select coalesce(jsonb_agg(to_jsonb(t) order by id),'[]') from public.investment_portfolios t where user_id=u),
 'holdings',(select coalesce(jsonb_agg(to_jsonb(t) order by id),'[]') from public.holdings t where user_id=u),
 'lots',(select coalesce(jsonb_agg(to_jsonb(t) order by id),'[]') from public.investment_cost_lots t where user_id=u),
 'anchors',(select coalesce(jsonb_agg(to_jsonb(t) order by id),'[]') from public.reconciliation_adjustments t where user_id=u),
 'period_locks',(select coalesce(jsonb_agg(to_jsonb(t) order by to_jsonb(t)::text),'[]') from public.period_locks t where user_id=u),
 'account_shares',(select coalesce(jsonb_agg(to_jsonb(t) order by to_jsonb(t)::text),'[]') from public.account_shares t where owner_user_id=u),
 'budget_shares',(select coalesce(jsonb_agg(to_jsonb(t) order by to_jsonb(t)::text),'[]') from public.budget_shares t where owner_user_id=u),
 'budget_links',(select coalesce(jsonb_agg(to_jsonb(t) order by to_jsonb(t)::text),'[]') from public.budget_shared_transactions t where owner_user_id=u or contributor_user_id=u),
 'reward_links',(select coalesce(jsonb_agg(to_jsonb(t) order by to_jsonb(t)::text),'[]') from public.rewards_tx_links t where user_id=u))
$$;
revoke all on function public.recovered_bank_scope_snapshot(uuid) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.recovered_bank_scope_validate(u uuid,p jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
declare a uuid:=(p->>'account_id')::uuid;m text:=p->>'mode';s jsonb;v numeric;running numeric;ending numeric;d date;prior_d date;uid uuid;rowv public.transactions%rowtype;acct public.accounts%rowtype;bankv public.transactions%rowtype;legacy uuid[];ids uuid[]:='{}';hashes text[]:='{}';i integer:=0;owner_rows int:=0;legacy_total numeric:=0;n int;src text;
begin
 if u is null or a is null or jsonb_typeof(p) is distinct from 'object' or p-array['mode','account_id','account_name','source_identity_hash','issuer_sha256','owner_attestation_sha256','opening','closing','issuer_cutoff','owner_cutoff','rows','legacy_ids','reciprocal_bank_id']<>'{}'::jsonb or m not in('new_issuer_checking','existing_issuer_owner_suffix','single_owner_deposit_quarantine','confirmed_missing_bonus','confirmed_external_outlay','source_identity_observation') or coalesce(p->>'source_identity_hash','')!~'^[a-f0-9]{64}$' or coalesce(p->>'issuer_sha256','')!~'^[a-f0-9]{64}$' or coalesce(p->>'opening','')!~'^-?(0|[1-9][0-9]*)[.][0-9]{2}$' or coalesce(p->>'closing','')!~'^-?(0|[1-9][0-9]*)[.][0-9]{2}$' or coalesce(p->>'issuer_cutoff','')!~'^\d{4}-\d{2}-\d{2}$' or jsonb_typeof(p->'rows') is distinct from 'array' or jsonb_array_length(p->'rows') not between 1 and 200 or jsonb_typeof(p->'legacy_ids') is distinct from 'array' or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') then raise exception 'Exact owner source scope required';end if;
 if m in('existing_issuer_owner_suffix','single_owner_deposit_quarantine','confirmed_missing_bonus','confirmed_external_outlay') and (coalesce(p->>'owner_attestation_sha256','')!~'^[a-f0-9]{64}$' or coalesce(p->>'owner_cutoff','')!~'^\d{4}-\d{2}-\d{2}$') then raise exception 'Independent owner interval or explicit fact required';end if;
 if m in('new_issuer_checking','source_identity_observation') and (p->>'owner_attestation_sha256' is not null or p->>'owner_cutoff' is not null) then raise exception 'No invented owner attestation';end if;
 if exists(select 1 from public.recovered_bank_scope_commits where source_identity_hash=p->>'source_identity_hash') then raise exception 'Source scope already committed';end if;
 select coalesce(array_agg(value::uuid),'{}'::uuid[]) into legacy from jsonb_array_elements_text(p->'legacy_ids');
 if cardinality(legacy)<>(select count(distinct x) from unnest(legacy)x) then raise exception 'Repeated original row';end if;
 select * into acct from public.accounts where id=a and user_id=u;
 if m='new_issuer_checking' then
  if found or exists(select 1 from public.accounts where user_id=u and lower(trim(name))=lower(trim(p->>'account_name'))) or cardinality(legacy)<>0 or length(trim(coalesce(p->>'account_name','')))<2 then raise exception 'Existing account identity or legacy rows prevent new checking';end if;
 else
  if not found or acct.type<>'Checking' or acct.currency<>'SAR' or coalesce(trim(acct.owner),'')<>'' or acct.balance<>(p->>'closing')::numeric or acct.name is distinct from p->>'account_name' then raise exception 'Existing owned account current anchor differs';end if;
  if m in('existing_issuer_owner_suffix','single_owner_deposit_quarantine') and exists(select 1 from public.account_shares where account_id=a) then raise exception 'Shared source economic reconstruction held';end if;
  if m in('confirmed_missing_bonus','confirmed_external_outlay','source_identity_observation') and exists(select 1 from public.account_shares where account_id=a and (owner_user_id<>u or show_balance is distinct from false)) then raise exception 'Unexpected source audience';end if;
 end if;
 if m='existing_issuer_owner_suffix' and (cardinality(legacy)<>1 or (select count(*) from public.transactions where "accountId"=a)<>1) then raise exception 'Exact sole existing source account history required';end if;
 if m='single_owner_deposit_quarantine' and (cardinality(legacy)<>2 or (select count(*) from public.transactions where "accountId"=a)<>3 or jsonb_array_length(p->'rows')<>1 or (p->>'opening')::numeric<>0) then raise exception 'Exact sole owner deposit and two unsupported original records required';end if;
 if m in('confirmed_missing_bonus','confirmed_external_outlay','source_identity_observation') and cardinality(legacy)<>0 then raise exception 'No unrelated original disposition permitted';end if;
 foreach uid in array legacy loop
  select * into rowv from public.transactions where id=uid and user_id=u;
  if not found or rowv."accountId"<>a or rowv.status<>'Approved' or rowv."transferGroupId" is not null or rowv.transfer_group_id is not null or rowv."statementId" is not null or rowv."recurringId" is not null or rowv.recurring_id is not null or rowv.reconciliation_adjustment_id is not null or rowv.historical_transfer_restoration_id is not null or rowv.historical_false_transfer_reclassification_id is not null or exists(select 1 from public.budget_shared_transactions where source_transaction_id=uid) or exists(select 1 from public.rewards_tx_links where financial_tx_id=uid::text) or exists(select 1 from public.period_locks where user_id=u and year_month=to_char(rowv.date,'YYYY-MM')) then raise exception 'Linked legacy history requires separate review';end if;
  legacy_total:=legacy_total+rowv.amount;
 end loop;
 if m='single_owner_deposit_quarantine' and legacy_total<>0 then raise exception 'Wrong account pair net must be zero';end if;
 running:=(p->>'opening')::numeric;ending:=(p->>'closing')::numeric;
 for s in select value from jsonb_array_elements(p->'rows') loop
  i:=i+1;uid:=(s->>'transaction_id')::uuid;v:=(s->>'amount')::numeric;d:=(s->>'date')::date;src:=s->>'basis';
  if jsonb_typeof(s) is distinct from 'object' or s-array['ordinal','transaction_id','source_hash','date','amount','running_balance','basis','kind','description','existing','physical_page','physical_row','time']<>'{}'::jsonb or uid is null or uid=any(ids) or uid=any(legacy) or coalesce(s->>'source_hash','')!~'^[a-f0-9]{64}$' or s->>'source_hash'=any(hashes) or exists(select 1 from public.recovered_bank_scope_rows where source_hash=s->>'source_hash' or transaction_id=uid) or coalesce(s->>'date','')!~'^\d{4}-\d{2}-\d{2}$' or coalesce(s->>'amount','')!~'^-?(0|[1-9][0-9]*)[.][0-9]{2}$' or v=0 or coalesce(s->>'running_balance','')!~'^-?(0|[1-9][0-9]*)[.][0-9]{2}$' or coalesce(s->>'ordinal','')!~'^[1-9][0-9]*$' or jsonb_typeof(s->'existing') is distinct from 'boolean' or length(trim(coalesce(s->>'description','')))<1 or length(trim(coalesce(s->>'kind','')))<1 or src not in('issuer','owner_attested','owner_attested_with_reciprocal') then raise exception 'Exact unique native source occurrence required';end if;
  ids:=array_append(ids,uid);hashes:=array_append(hashes,s->>'source_hash');
  if src='issuer' then
   if coalesce(s->>'physical_page','')!~'^[1-9][0-9]*$' or coalesce(s->>'physical_row','')!~'^[1-9][0-9]*$' or d>(p->>'issuer_cutoff')::date then raise exception 'Native issuer date/physical provenance required';end if;
  else
   owner_rows:=owner_rows+1;
   if m='existing_issuer_owner_suffix' and (d<=(p->>'issuer_cutoff')::date or d>(p->>'owner_cutoff')::date) then raise exception 'Owner-attested suffix must be distinct from issuer interval';end if;
  end if;
  if m in('new_issuer_checking','existing_issuer_owner_suffix','single_owner_deposit_quarantine') then
   if (s->>'ordinal')::int<>i or (prior_d is not null and d<prior_d) then raise exception 'Source order differs';end if;running:=running+v;prior_d:=d;if running<>(s->>'running_balance')::numeric then raise exception 'Exact source running balance differs';end if;
  end if;
  if (s->>'existing')::boolean then
   select * into rowv from public.transactions where id=uid and user_id=u;
   if not found or rowv."accountId"<>a or rowv.amount<>v or rowv.date<>d or rowv.status<>'Approved' or rowv.type<>(case when v>0 then 'income' else 'expense' end) or rowv.description is distinct from s->>'description' then raise exception 'Existing source book identity differs';end if;
   if m not in('single_owner_deposit_quarantine','source_identity_observation') then raise exception 'Unexpected existing source row';end if;
   if m='single_owner_deposit_quarantine' then
    select * into bankv from public.transactions where id=(p->>'reciprocal_bank_id')::uuid and user_id=u;
    if not found or src<>'owner_attested_with_reciprocal' or v<=0 or rowv."transferGroupId" is null or bankv."transferGroupId" is distinct from rowv."transferGroupId" or rowv."transferRole"<>'principal_in' or bankv."transferRole"<>'principal_out' or bankv.amount<>-v or bankv.date<>d or bankv.status<>'Approved' or bankv."accountId"=a or (select count(*) from public.transactions where "transferGroupId"=rowv."transferGroupId")<>2 then raise exception 'Exact reciprocal issuer debit and owner deposit required';end if;
   end if;
  else
   if m in('single_owner_deposit_quarantine','source_identity_observation') or exists(select 1 from public.transactions where id=uid) then raise exception 'Unexpected new source transaction';end if;
  end if;
  if m<>'source_identity_observation' and exists(select 1 from public.period_locks where user_id=u and year_month=to_char(d,'YYYY-MM')) then raise exception 'Locked historical source period';end if;
  if m='confirmed_missing_bonus' and (src<>'issuer' or v<=0 or s->>'kind'<>'owner_confirmed_bonus' or jsonb_array_length(p->'rows')<>1 or exists(select 1 from public.transactions where user_id=u and abs(amount)=v) or exists(select 1 from public.budget_shares where owner_user_id=u and (category is null or lower(trim(category)) in('all','bonus'))) or not exists(select 1 from public.reconciliation_adjustments where user_id=u and entity_id=a and entity_type='account' and status='applied' and mechanism='reconcile_balance' and effective_date>d and actual_value=ending and reversed_by_adjustment_id is null)) then raise exception 'Exact unique confirmed bonus and unshared category required';end if;
  if m='confirmed_external_outlay' and (src<>'issuer' or v>=0 or s->>'kind'<>'owner_confirmed_third_party_outlay_receipt_unlinked' or exists(select 1 from public.transactions where user_id=u and amount=v and abs(date-d)<=3) or not exists(select 1 from public.reconciliation_adjustments where user_id=u and entity_id=a and entity_type='account' and status='applied' and mechanism='reconcile_balance' and effective_date>d and actual_value=ending and reversed_by_adjustment_id is null)) then raise exception 'Exact unique confirmed third-party source debit required; reimbursement remains unlinked';end if;

 end loop;
 if m in('new_issuer_checking','existing_issuer_owner_suffix','single_owner_deposit_quarantine') and running<>ending then raise exception 'Source closing balance differs';end if;
 if m in('new_issuer_checking','source_identity_observation','confirmed_missing_bonus','confirmed_external_outlay') and owner_rows<>0 then raise exception 'Unexpected owner source row';end if;
 if m in('existing_issuer_owner_suffix','single_owner_deposit_quarantine') and owner_rows<>1 then raise exception 'Exact owner-attested source interval required';end if;
 if m='existing_issuer_owner_suffix' and not exists(select 1 from public.transactions where id=legacy[1] and amount in(select (x->>'amount')::numeric from jsonb_array_elements(p->'rows')x where x->>'kind'='external_reimbursement' and x->>'basis'='issuer')) then raise exception 'Legacy receipt amount must match source reimbursement';end if;
 return public.recovered_bank_scope_snapshot(u);
end$$;
revoke all on function public.recovered_bank_scope_validate(uuid,jsonb) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.retain_recovered_bank_scope(p_id uuid,p_owner uuid,p_plan jsonb,p_issuer bytea,p_attestation bytea) returns text language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid();snap jsonb;h text;
begin
 if actor is null or actor=p_owner or p_id is null or p_issuer is null or encode(sha256(p_issuer),'hex') is distinct from p_plan->>'issuer_sha256' or (case when p_plan->>'owner_attestation_sha256' is null then p_attestation is not null else p_attestation is null or encode(sha256(p_attestation),'hex') is distinct from p_plan->>'owner_attestation_sha256' end) then raise exception 'Independent original source and exact owner attestation bytes required';end if;
 snap:=public.recovered_bank_scope_validate(p_owner,p_plan);h:=encode(sha256(convert_to(jsonb_build_array(p_owner,p_plan,snap)::text,'UTF8')),'hex');
 insert into public.recovered_bank_scope_reviews(id,user_id,intake_actor,plan,snapshot,digest) values(p_id,p_owner,actor,p_plan,snap,h);return h;
end$$;
revoke all on function public.retain_recovered_bank_scope(uuid,uuid,jsonb,bytea,bytea) from public,anon,authenticated,service_role,finova_source_reviewer;
grant execute on function public.retain_recovered_bank_scope(uuid,uuid,jsonb,bytea,bytea) to finova_source_custodian;
create function public.confirm_recovered_bank_scope(p_id uuid,p_digest text,p_issuer bytea,p_attestation bytea) returns void language plpgsql security definer set search_path='' as $$
declare r public.recovered_bank_scope_reviews%rowtype;actor uuid:=auth.uid();
begin
 select * into r from public.recovered_bank_scope_reviews where id=p_id;
 if not found or actor is null or actor in(r.user_id,r.intake_actor) or r.digest is distinct from p_digest or p_issuer is null or encode(sha256(p_issuer),'hex') is distinct from r.plan->>'issuer_sha256' or (case when r.plan->>'owner_attestation_sha256' is null then p_attestation is not null else p_attestation is null or encode(sha256(p_attestation),'hex') <> r.plan->>'owner_attestation_sha256' end) or public.recovered_bank_scope_validate(r.user_id,r.plan) is distinct from r.snapshot then raise exception 'Independent exact reviewed current source scope required';end if;
 insert into public.recovered_bank_scope_confirmations values(p_id,actor,p_digest,now());
end$$;
revoke all on function public.confirm_recovered_bank_scope(uuid,text,bytea,bytea) from public,anon,authenticated,service_role,finova_source_custodian;
grant execute on function public.confirm_recovered_bank_scope(uuid,text,bytea,bytea) to finova_source_reviewer;
create function public.apply_recovered_bank_scope(p_id uuid,p_digest text) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid();r public.recovered_bank_scope_reviews%rowtype;a uuid;m text;before_s jsonb;after_s jsonb;s jsonb;idv uuid;oldrow jsonb;rowv public.transactions%rowtype;changed_ids uuid[]:='{}';n int;amountv numeric;expected int;
begin
 if u is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') then raise exception 'Approved owner Admin required';end if;
 perform pg_advisory_xact_lock(hashtextextended(u::text,0));
 lock table public.accounts,public.transactions,public.investment_transactions,public.investment_portfolios,public.holdings,public.investment_cost_lots,public.reconciliation_adjustments,public.period_locks,public.account_shares,public.budget_shares,public.budget_shared_transactions,public.rewards_tx_links,public.recovered_bank_scope_commits,public.recovered_bank_scope_rows,public.recovered_bank_scope_legacy,public.recovered_bank_scope_holds in share row exclusive mode;
 select * into r from public.recovered_bank_scope_reviews where id=p_id and user_id=u and digest=p_digest;
 if not found or not exists(select 1 from public.recovered_bank_scope_confirmations c where review_id=p_id and c.digest=p_digest and c.reviewer_actor not in(u,r.intake_actor)) then raise exception 'Independent reviewed source required';end if;
 a:=(r.plan->>'account_id')::uuid;m:=r.plan->>'mode';expected:=jsonb_array_length(r.plan->'rows');
 if exists(select 1 from public.recovered_bank_scope_commits where review_id=p_id) then
  if (select count(*) from public.recovered_bank_scope_rows where review_id=p_id)<>expected then raise exception 'Incomplete source scope retry';end if;
  return jsonb_build_object('status','already_applied','source_count',expected,'current_cash_delta','0.00','financial_scope',m);
 end if;
 if exists(select 1 from public.recovered_bank_scope_holds h where review_id=p_id and blocks_account_application) then return jsonb_build_object('status','held_shared_budget_attribution','source_count',expected,'current_cash_delta','0.00','source_closing',r.plan->>'closing','financial_scope',m,'economic_counterpart_claim',false,'whole_account_release',false);end if;
 before_s:=public.recovered_bank_scope_validate(u,r.plan);if before_s is distinct from r.snapshot then raise exception 'Reviewed source graph stale';end if;
 -- The actual historical shared-budget RPC counts owner-approved expense categories even
 -- when no contribution-link row exists. Never alter a shared historical amount merely
 -- because an account attribution was disproved; the household source remains held.
 if m='single_owner_deposit_quarantine' and exists(
  select 1 from public.transactions t join public.budget_shares b on b.owner_user_id=u
  where t.id in(select value::uuid from jsonb_array_elements_text(r.plan->'legacy_ids'))
    and t.type='expense' and t.status='Approved'
    and (b.category is null or lower(trim(b.category))='all' or lower(trim(b.category)) in(lower(trim(coalesce(t.budget_category,t.category,''))),lower(trim(coalesce(t."budgetCategory",t.category,''))))))
 then
  insert into public.recovered_bank_scope_holds(review_id,user_id,account_id,reason,source_count,blocks_account_application) values(p_id,u,a,'shared_historical_household_attribution_unresolved',expected,true);
  if public.recovered_bank_scope_snapshot(u) is distinct from before_s then raise exception 'Held shared source altered financial scope';end if;
  return jsonb_build_object('status','held_shared_budget_attribution','source_count',expected,'current_cash_delta','0.00','new_source_account_value','0.00','source_closing',r.plan->>'closing','financial_scope',m,'economic_counterpart_claim',false,'whole_account_release',false);
 end if;

 if m='new_issuer_checking' then insert into public.accounts(id,user_id,name,type,currency,balance) values(a,u,r.plan->>'account_name','Checking','SAR',(r.plan->>'closing')::numeric);end if;
 insert into public.recovered_bank_scope_commits(review_id,user_id,account_id,mode,source_identity_hash,opening,closing,issuer_cutoff,owner_cutoff,source_count) values(p_id,u,a,m,r.plan->>'source_identity_hash',(r.plan->>'opening')::numeric,(r.plan->>'closing')::numeric,(r.plan->>'issuer_cutoff')::date,(r.plan->>'owner_cutoff')::date,expected);
 for idv in select value::uuid from jsonb_array_elements_text(r.plan->'legacy_ids') loop
  select to_jsonb(t) into oldrow from public.transactions t where id=idv and user_id=u;
  update public.transactions set status='Rejected',rejection_reason='Source attribution held: original account classification superseded; original history retained' where id=idv and user_id=u returning * into rowv;
  if to_jsonb(rowv)-array['status','rejection_reason','updated_at'] is distinct from oldrow-array['status','rejection_reason','updated_at'] then raise exception 'Original unsupported source row changed';end if;
  insert into public.recovered_bank_scope_legacy values(p_id,idv,oldrow,to_jsonb(rowv));changed_ids:=array_append(changed_ids,idv);
 end loop;
 for s in select value from jsonb_array_elements(r.plan->'rows') loop
  idv:=(s->>'transaction_id')::uuid;amountv:=(s->>'amount')::numeric;
  if (s->>'existing')::boolean then select * into rowv from public.transactions where id=idv and user_id=u;
  else
   insert into public.transactions(id,user_id,"accountId",date,amount,type,category,status,description,note) values(idv,u,a,(s->>'date')::date,amountv,case when amountv>0 then 'income' else 'expense' end,case when m='confirmed_missing_bonus' then 'Bonus' else 'Source movement (classification held)' end,'Approved',s->>'description',case when m='confirmed_missing_bonus' then 'Exact issuer receipt, owner-confirmed bonus; already reflected in current source cash' else 'Exact source cash occurrence; economic relationship or category held, not earned income or personal expense' end) returning * into rowv;
   changed_ids:=array_append(changed_ids,idv);
  end if;
  if rowv.amount<>amountv or rowv.date<>(s->>'date')::date or rowv.status<>'Approved' then raise exception 'Source transaction readback differs';end if;
  insert into public.recovered_bank_scope_rows values(p_id,(s->>'ordinal')::int,s->>'source_hash',idv,s,to_jsonb(rowv));
 end loop;
 if m='confirmed_external_outlay' then insert into public.recovered_bank_scope_holds(review_id,user_id,account_id,reason,source_count,blocks_account_application) values(p_id,u,a,'owner_future_third_party_reimbursement_review_nonledger',expected,false);end if;
 after_s:=public.recovered_bank_scope_snapshot(u);
 if before_s-array['accounts','bank'] is distinct from after_s-array['accounts','bank'] or (select jsonb_agg(x order by x->>'id') from jsonb_array_elements(before_s->'accounts')x where m<>'new_issuer_checking' or (x->>'id')::uuid<>a) is distinct from (select jsonb_agg(x order by x->>'id') from jsonb_array_elements(after_s->'accounts')x where m<>'new_issuer_checking' or (x->>'id')::uuid<>a) or (select jsonb_agg(x order by x->>'id') from jsonb_array_elements(before_s->'bank')x where not (x->>'id')::uuid=any(changed_ids)) is distinct from (select jsonb_agg(x order by x->>'id') from jsonb_array_elements(after_s->'bank')x where not (x->>'id')::uuid=any(changed_ids)) then raise exception 'Unrelated records, investment or sharing changed; rollback';end if;
 if (select balance from public.accounts where id=a and user_id=u)<>(r.plan->>'closing')::numeric then raise exception 'Current source anchor differs';end if;
 return jsonb_build_object('status','applied','financial_scope',m,'source_count',expected,'current_cash_delta','0.00','current_cash_delta_scope','preexisting_accounts_only','new_source_account_value',case when m='new_issuer_checking' then r.plan->>'closing' else '0.00' end,'source_closing',r.plan->>'closing','economic_counterpart_claim',false,'whole_account_release',false);
end$$;
revoke all on function public.apply_recovered_bank_scope(uuid,text) from public,anon,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.apply_recovered_bank_scope(uuid,text) to authenticated;
create function public.read_recovered_bank_scope(p_account uuid) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid();
begin
 if u is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') or not exists(select 1 from public.accounts where id=p_account and user_id=u) then raise exception 'Owner-only recovered source scope required';end if;
 return jsonb_build_object('scopes',(select coalesce(jsonb_agg(to_jsonb(c) order by committed_at),'[]') from public.recovered_bank_scope_commits c where user_id=u and account_id=p_account),
 'source_count',(select count(*) from public.recovered_bank_scope_rows s join public.recovered_bank_scope_commits c on c.review_id=s.review_id where c.user_id=u and c.account_id=p_account),
 'current_identity_count',(select count(*) from public.recovered_bank_scope_rows s join public.recovered_bank_scope_commits c on c.review_id=s.review_id join public.transactions t on t.id=s.transaction_id and t.user_id=u and t."accountId"=p_account and t.amount=(s.source_row->>'amount')::numeric and t.date=(s.source_row->>'date')::date and t.status='Approved' and t.description=s.source_row->>'description' where c.user_id=u and c.account_id=p_account),
 'holds',(select coalesce(jsonb_agg(jsonb_build_object('reason',h.reason,'source_count',h.source_count,'blocks_account_application',h.blocks_account_application) order by h.created_at),'[]') from public.recovered_bank_scope_holds h where h.user_id=u and h.account_id=p_account),
 'held_source_count',(select coalesce(sum(h.source_count),0) from public.recovered_bank_scope_holds h where h.user_id=u and h.account_id=p_account and h.blocks_account_application),
 'economic_counterpart_claim',false,'whole_account_release',false);
end$$;
revoke all on function public.read_recovered_bank_scope(uuid) from public,anon,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.read_recovered_bank_scope(uuid) to authenticated;

-- Owner-reviewed source ledger cannot be edited/deleted through an ordinary row editor.
-- Pure identity observations remain editable with stale readback, not economic claims.
create function public.guard_recovered_bank_scope_transaction() returns trigger language plpgsql security definer set search_path='' as $$
begin
 if exists(select 1 from public.recovered_bank_scope_legacy where transaction_id=old.id) or exists(select 1 from public.recovered_bank_scope_rows s join public.recovered_bank_scope_commits c on c.review_id=s.review_id where s.transaction_id=old.id and c.mode<>'source_identity_observation') then raise exception 'Reviewed source ledger requires audited correction';end if;
 if tg_op='DELETE' then return old;end if;return new;
end$$;
revoke all on function public.guard_recovered_bank_scope_transaction() from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create trigger guard_recovered_bank_scope_transaction before update or delete on public.transactions for each row execute function public.guard_recovered_bank_scope_transaction();


-- 023 recovered_complete_bank_economic_reconciliation
-- TEST ONLY: independently reviewed, source-complete historical bank reconstruction.
-- Reconciles the primary checking account to a dated independent current mark;
-- transfers get actual reciprocal source ledger members, not invented capital or expenses.
-- Legacy rows and prior adjustments remain immutable audit evidence. Peer current balances
-- are deliberately NOT changed by historical reconstruction of one bank account.
create table public.recovered_complete_bank_economic_reviews(
 id uuid primary key,user_id uuid not null references auth.users(id),account_id uuid not null references public.accounts(id),intake_actor uuid not null references auth.users(id),plan jsonb not null,preimage jsonb not null,digest text not null,created_at timestamptz not null default now(),review_mode text not null default 'independent' check(review_mode in('independent','owner_verified')),check((review_mode='independent' and user_id<>intake_actor) or (review_mode='owner_verified' and user_id=intake_actor)));
create table public.recovered_complete_bank_economic_confirmations(
 review_id uuid primary key references public.recovered_complete_bank_economic_reviews(id),reviewer_actor uuid not null references auth.users(id),digest text not null,created_at timestamptz not null default now());
create table public.recovered_complete_bank_economic_commits(
 review_id uuid primary key references public.recovered_complete_bank_economic_reviews(id),user_id uuid not null references auth.users(id),account_id uuid not null references public.accounts(id),opening numeric not null,closing numeric not null,previous_balance numeric not null,issuer_start date not null,issuer_end date not null,owner_cutoff date not null,source_count int not null,peer_count int not null,source_identity_hash text not null unique,account_before jsonb not null,account_after jsonb not null,committed_at timestamptz not null default now());
create table public.recovered_complete_bank_economic_members(
 review_id uuid not null references public.recovered_complete_bank_economic_commits(review_id),account_id uuid not null references public.accounts(id),document_sha256 text not null,source_ordinal int not null,source_hash text not null unique,transaction_id uuid not null unique references public.transactions(id),source_row jsonb not null,original_book jsonb,applied_book jsonb not null,primary key(document_sha256,source_ordinal));
create table public.recovered_complete_bank_economic_legacy(
 review_id uuid not null references public.recovered_complete_bank_economic_commits(review_id),transaction_id uuid primary key references public.transactions(id),disposition text not null,before_book jsonb not null,rejected_book jsonb not null);
-- Reject arbitrary changes to reviews, approvals and source membership.
do $$declare t text;begin foreach t in array array['recovered_complete_bank_economic_reviews','recovered_complete_bank_economic_confirmations','recovered_complete_bank_economic_commits','recovered_complete_bank_economic_members','recovered_complete_bank_economic_legacy'] loop execute format('alter table public.%I enable row level security',t);execute format('revoke all on public.%I from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer',t);execute format('create trigger immutable_complete_bank_economic before update or delete on public.%I for each row execute function public.reject_recovered_bank_scope_mutation()',t);end loop;end$$;
create function public.complete_bank_reviewed_docs(p jsonb,b bytea[]) returns boolean language plpgsql immutable set search_path='' as $$declare i integer:=0;d jsonb;h text[]:='{}';begin
 if jsonb_typeof(p->'documents') is distinct from 'array' or cardinality(b) is distinct from jsonb_array_length(p->'documents') or cardinality(b) not between 3 and 50 then return false;end if;
 for d in select value from jsonb_array_elements(p->'documents') loop i:=i+1;if coalesce(d->>'sha256','')!~'^[a-f0-9]{64}$' or d->>'sha256'=any(h) or b[i] is null or encode(sha256(b[i]),'hex') is distinct from d->>'sha256' or d->>'kind' not in('primary_bank','peer_bank','peer_card','issuer_alert','owner_current_mark','owner_attestation') then return false;end if;h:=array_append(h,d->>'sha256');end loop;return true;end$$;
revoke all on function public.complete_bank_reviewed_docs(jsonb,bytea[]) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.validate_complete_bank_economic(u uuid,p jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
declare a uuid:=(p->>'account_id')::uuid;acct public.accounts%rowtype;member jsonb;src jsonb;doc jsonb;l jsonb;grp jsonb;prior_group uuid;g uuid;v numeric;running numeric;credit numeric:=0;debit numeric:=0;n int:=0;peer_n int:=0;tid uuid;book public.transactions%rowtype;old_ids uuid[]:='{}';member_ids uuid[]:='{}';all_ids uuid[]:='{}';hashes text[]:='{}';keys text[]:='{}';primary_keys text[]:='{}';groups uuid[]:='{}';old_groups uuid[]:='{}';source_key text;existing boolean;doc_count int;old_vec jsonb;new_vec jsonb;target_date date;other uuid;third_conflict boolean;before_scope jsonb;old_grade text;source_account uuid;expected_primary_ids uuid[];row_count int;out_source jsonb;in_source jsonb;fee_source jsonb;card_chain jsonb;peer_card_net numeric;peer_card_row_count int;
begin
 if u is null or a is null or jsonb_typeof(p) is distinct from 'object' or p-array['scope','account_id','account_before','issuer_start','issuer_end','owner_cutoff','primary_document_sha256','owner_mark_sha256','owner_attestation_sha256','source_identity_hash','opening','closing','previous_balance','credit_total','debit_total','source_count','peer_count','documents','source_universe','members','legacy','group_dispositions','historical_anchor_ids','coverage_basis','classification_memo','peer_card_chain']<>'{}'::jsonb or p->>'scope' is distinct from 'complete_source_economic_bank_reconciliation' or coalesce(p->>'coverage_basis','')<>'complete_issuer_plus_reviewed_owner_suffix_and_current_mark' or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') then raise exception 'Approved complete owner source review required';end if;
 if (p->>'issuer_start')::date>(p->>'issuer_end')::date or (p->>'issuer_end')::date>(p->>'owner_cutoff')::date or coalesce(p->>'source_identity_hash','')!~'^[a-f0-9]{64}$' or coalesce(p->>'primary_document_sha256','')!~'^[a-f0-9]{64}$' or coalesce(p->>'owner_mark_sha256','')!~'^[a-f0-9]{64}$' or coalesce(p->>'owner_attestation_sha256','')!~'^[a-f0-9]{64}$' or jsonb_typeof(p->'members') is distinct from 'array' or jsonb_typeof(p->'source_universe') is distinct from 'array' or jsonb_typeof(p->'legacy') is distinct from 'array' or jsonb_typeof(p->'group_dispositions') is distinct from 'array' or jsonb_typeof(p->'historical_anchor_ids') is distinct from 'array' or (p->>'source_count')::int not between 1 and 5000 or (p->>'peer_count')::int not between 0 and 10000 then raise exception 'Exact complete source interval and manifest required';end if;
 foreach old_grade in array array['opening','closing','previous_balance','credit_total','debit_total'] loop if coalesce(p->>old_grade,'')!~'^-?(0|[1-9][0-9]*)[.][0-9]{2}$' then raise exception 'Exact native monetary precision required';end if;end loop;
 select * into acct from public.accounts where id=a and user_id=u;
 if not found or acct.type<>'Checking' or acct.currency<>'SAR' or coalesce(trim(acct.owner),'')<>'' or acct.balance<>(p->>'previous_balance')::numeric or to_jsonb(acct) is distinct from p->'account_before' or exists(select 1 from public.account_shares where account_id=a and (owner_user_id<>u or show_balance is distinct from false)) or exists(select 1 from public.budget_shares where owner_user_id=u and (category is null or lower(trim(category))='all')) then raise exception 'Owned current account preimage, hidden account share, and scoped budget audience required';end if;
 if exists(select 1 from public.recovered_complete_bank_economic_commits where source_identity_hash=p->>'source_identity_hash') then raise exception 'Source account scope already applied';end if;
 if not exists(select 1 from jsonb_array_elements(p->'documents') d where d->>'sha256'=p->>'primary_document_sha256' and d->>'kind'='primary_bank' and d->>'account_id'=a::text and (d->>'expected_rows')::int=(p->>'source_count')::int) or not exists(select 1 from jsonb_array_elements(p->'documents') d where d->>'sha256'=p->>'owner_mark_sha256' and d->>'kind'='owner_current_mark' and d->>'account_id'=a::text and (d->>'closing')::numeric=(p->>'closing')::numeric and d->>'as_of'=p->>'owner_cutoff') or not exists(select 1 from jsonb_array_elements(p->'documents') d where d->>'sha256'=p->>'owner_attestation_sha256' and d->>'kind'='owner_attestation') then raise exception 'Independently retained issuer, owner interval and current mark required';end if;
 -- Every universe occurrence belongs to a retained original document and has a unique native ordinal.
 for src in select value from jsonb_array_elements(p->'source_universe') loop
  source_key:=(src->>'document_sha256')||':'||(src->>'source_ordinal');source_account:=(src->>'account_id')::uuid;
  select value into doc from jsonb_array_elements(p->'documents') where value->>'sha256'=src->>'document_sha256';
  if not found or source_account is null or doc->>'account_id' is distinct from source_account::text or doc->>'kind' not in('primary_bank','peer_bank','peer_card','issuer_alert') or source_key=any(keys) or coalesce(src->>'source_hash','')!~'^[a-f0-9]{64}$' or src->>'source_hash'=any(hashes) or coalesce(src->>'source_ordinal','')!~'^[1-9][0-9]*$' or coalesce(src->>'physical_page','')!~'^[1-9][0-9]*$' or coalesce(src->>'physical_row','')!~'^[1-9][0-9]*$' or coalesce(src->>'signed_amount','')!~'^-?(0|[1-9][0-9]*)[.][0-9]{2}$' or (src->>'signed_amount')::numeric=0 or coalesce(src->>'native_date','')!~'^\d{4}-\d{2}-\d{2}$' or coalesce(src->>'economic_date','')!~'^\d{4}-\d{2}-\d{2}$' or not exists(select 1 from public.accounts where id=source_account and user_id=u and type in('Checking','Credit') and currency='SAR' and coalesce(trim(owner),'')='') then raise exception 'Exact unique native source universe occurrence required';end if;
  keys:=array_append(keys,source_key);hashes:=array_append(hashes,src->>'source_hash');
  if source_account=a then
   if src->>'document_sha256'<>p->>'primary_document_sha256' or (src->>'native_date')::date not between (p->>'issuer_start')::date and (p->>'issuer_end')::date or (src->>'economic_date')::date not between (p->>'issuer_start')::date and (p->>'owner_cutoff')::date or coalesce(src->>'running_balance','')!~'^-?(0|[1-9][0-9]*)[.][0-9]{2}$' then raise exception 'Primary bank native physical occurrence outside reviewed coverage';end if;
   primary_keys:=array_append(primary_keys,source_key);
  end if;
 end loop;
 for doc in select value from jsonb_array_elements(p->'documents') where value->>'kind' in('primary_bank','peer_bank','peer_card','issuer_alert') loop
  select count(*) into doc_count from jsonb_array_elements(p->'source_universe') s where s->>'document_sha256'=doc->>'sha256';
  if doc_count is distinct from (doc->>'expected_rows')::int or doc_count<1 or (select min((z->>'source_ordinal')::int) from jsonb_array_elements(p->'source_universe') z where z->>'document_sha256'=doc->>'sha256')<>1 or (select max((z->>'source_ordinal')::int) from jsonb_array_elements(p->'source_universe') z where z->>'document_sha256'=doc->>'sha256')<>doc_count then raise exception 'Incomplete original peer or primary issuer occurrence coverage';end if;
  if doc->>'kind'='peer_bank' then
   if coalesce(doc->>'opening','')!~'^-?(0|[1-9][0-9]*)[.][0-9]{2}$' or coalesce(doc->>'closing','')!~'^-?(0|[1-9][0-9]*)[.][0-9]{2}$' then raise exception 'Complete peer bank opening and closing required';end if;
   running:=(doc->>'opening')::numeric;
   for src in select value from jsonb_array_elements(p->'source_universe') where value->>'document_sha256'=doc->>'sha256' order by (value->>'source_ordinal')::int loop running:=running+(src->>'signed_amount')::numeric;if running is distinct from (src->>'running_balance')::numeric then raise exception 'Complete peer bank source running chain differs';end if;end loop;
   if running<>(doc->>'closing')::numeric then raise exception 'Complete peer bank source closing differs';end if;
  end if;
 end loop;
 -- The complete posted card corpus (not current pending/available exposure) establishes
 -- both genuine repayment occurrences and absence of the unsupported historical groups.
 card_chain:=p->'peer_card_chain';
 if jsonb_typeof(card_chain) is distinct from 'object' or coalesce(card_chain->>'opening','')!~'^-?(0|[1-9][0-9]*)[.][0-9]{2}$' or coalesce(card_chain->>'closing','')!~'^-?(0|[1-9][0-9]*)[.][0-9]{2}$' then raise exception 'Complete independently reviewed card posting chain required';end if;
 select count(*),coalesce(sum((z->>'signed_amount')::numeric),0) into peer_card_row_count,peer_card_net from jsonb_array_elements(p->'source_universe') z join lateral jsonb_array_elements(p->'documents') d on d->>'sha256'=z->>'document_sha256' and d->>'kind'='peer_card' where z->>'account_id'=card_chain->>'account_id';
 if peer_card_row_count<>(card_chain->>'row_count')::int or peer_card_row_count<1 or (card_chain->>'opening')::numeric+peer_card_net<>(card_chain->>'closing')::numeric then raise exception 'Complete card issuer posting coverage or cash chain differs';end if;
 running:=(p->>'opening')::numeric;
 for src in select value from jsonb_array_elements(p->'source_universe') where value->>'account_id'=a::text order by (value->>'source_ordinal')::int loop
  n:=n+1;v:=(src->>'signed_amount')::numeric;running:=running+v;if v>0 then credit:=credit+v;else debit:=debit+v;end if;
  if (src->>'source_ordinal')::int<>n or running<>(src->>'running_balance')::numeric then raise exception 'Physical primary source running chain differs';end if;
 end loop;
 if n<>(p->>'source_count')::int or running<>(p->>'closing')::numeric or credit<>(p->>'credit_total')::numeric or debit<>(p->>'debit_total')::numeric then raise exception 'Complete primary source opening, totals or closing differ';end if;
 -- Every existing old or new financial identity is explicit and ownership-locked.
 for l in select value from jsonb_array_elements(p->'legacy') loop
  tid:=(l->>'transaction_id')::uuid;select * into book from public.transactions where id=tid and user_id=u;
  if not found or tid=any(old_ids) or book.status<>'Approved' or to_jsonb(book) is distinct from l->'before_book' or l->>'disposition' not in('unsupported_unissued_schedule','unsupported_whole_transfer_group','duplicate_whole_transfer_group','historical_adjustment_observation') or exists(select 1 from public.recovered_complete_bank_economic_members where transaction_id=tid) or exists(select 1 from public.recovered_complete_bank_economic_legacy where transaction_id=tid) or exists(select 1 from public.recovered_bank_scope_rows where transaction_id=tid) or exists(select 1 from public.recovered_bank_scope_legacy where transaction_id=tid) or exists(select 1 from public.budget_shared_transactions where source_transaction_id=tid) or exists(select 1 from public.rewards_tx_links where financial_tx_id=tid::text) or exists(select 1 from public.period_locks where user_id=u and year_month=to_char(book.date,'YYYY-MM')) or book.historical_transfer_restoration_id is not null or book.historical_false_transfer_reclassification_id is not null then raise exception 'Legacy original preimage, source custody or linked audit conflict';end if;
  if l->>'disposition'='historical_adjustment_observation' then
   if book."accountId"<>a or book.category<>'Reconciliation Adjustment' or book.reconciliation_adjustment_id is null or not exists(select 1 from public.reconciliation_adjustments x where x.id=book.reconciliation_adjustment_id and x.user_id=u and x.entity_id=a and x.generated_transaction_id=tid and x.status='applied' and x.id::text in(select jsonb_array_elements_text(p->'historical_anchor_ids')) and exists(select 1 from jsonb_array_elements(p->'source_universe') z where z->>'account_id'=a::text and (z->>'running_balance')::numeric=x.actual_value)) then raise exception 'Historical adjustment is an immutable source-supported observation, not a cash movement';end if;
  elsif l->>'disposition'='unsupported_unissued_schedule' then
   if book."accountId"<>a or coalesce(book."recurringId",book.recurring_id) is null or coalesce(book."transferGroupId",book.transfer_group_id) is not null or exists(select 1 from jsonb_array_elements(p->'source_universe') z where z->>'account_id'=a::text and (z->>'signed_amount')::numeric=book.amount and abs((z->>'economic_date')::date-book.date)<=3) then raise exception 'Unissued scheduled row absence or exact source conflict';end if;
  else if coalesce(book."transferGroupId",book.transfer_group_id) is null then raise exception 'Whole transfer group disposition required';end if;end if;
  if to_regclass('public.third_party_reimbursement_claims') is not null then execute 'select exists(select 1 from public.third_party_reimbursement_claims where transaction_id=$1)' into third_conflict using tid;if third_conflict then raise exception 'Conflicting independently reviewed legacy reimbursement source';end if;end if;
  old_ids:=array_append(old_ids,tid);
 end loop;
 -- Exact full-group disposition, no arbitrary winner among duplicate originals.
 for grp in select value from jsonb_array_elements(p->'group_dispositions') loop
  if grp->>'kind' not in('unsupported_whole_transfer_group','duplicate_whole_transfer_group') or jsonb_typeof(grp->'old_group_ids') is distinct from 'array' or (grp->>'kind'='unsupported_whole_transfer_group' and jsonb_array_length(grp->'old_group_ids')<>1) or (grp->>'kind'='duplicate_whole_transfer_group' and jsonb_array_length(grp->'old_group_ids')<2) then raise exception 'Exact reviewed original group disposition required';end if;
  new_vec:=null;
  if grp->>'kind'='duplicate_whole_transfer_group' then
   if grp->>'replacement_group_id' is null or exists(select 1 from public.transactions where coalesce("transferGroupId",transfer_group_id)=(grp->>'replacement_group_id')::uuid) then raise exception 'Fresh canonical replacement group required';end if;
   select jsonb_agg(jsonb_build_array(m->>'account_id',(m->>'signed_amount')::numeric,m->>'transfer_role') order by m->>'account_id',m->>'transfer_role') into new_vec from jsonb_array_elements(p->'members') m where m->>'transfer_group_id'=grp->>'replacement_group_id';
   if new_vec is null then raise exception 'Missing replacement source group';end if;
  end if;
  for prior_group in select value::uuid from jsonb_array_elements_text(grp->'old_group_ids') loop
   if prior_group=any(old_groups) or not exists(select 1 from public.transactions where user_id=u and coalesce("transferGroupId",transfer_group_id)=prior_group and "accountId"=a) or exists(select 1 from public.transactions where coalesce("transferGroupId",transfer_group_id)=prior_group and (user_id<>u or id<>all(old_ids))) or exists(select 1 from public.transactions t join lateral jsonb_array_elements(p->'legacy') ll on ll->>'transaction_id'=t.id::text where coalesce(t."transferGroupId",t.transfer_group_id)=prior_group and ll->>'disposition'<>grp->>'kind') then raise exception 'Every original peer leg must be included in one reviewed disposition';end if;
   if grp->>'kind'='duplicate_whole_transfer_group' then
    select jsonb_agg(jsonb_build_array("accountId"::text,amount,coalesce("transferRole",transfer_role)) order by "accountId"::text,coalesce("transferRole",transfer_role)) into old_vec from public.transactions where coalesce("transferGroupId",transfer_group_id)=prior_group;
    if old_vec is distinct from new_vec then raise exception 'Duplicate original economic group is not identical to single verified replacement';end if;
   else
    if exists(select 1 from public.transactions t join lateral jsonb_array_elements(p->'source_universe') s on s->>'account_id'=t."accountId"::text and (s->>'signed_amount')::numeric=t.amount and abs((s->>'economic_date')::date-t.date)<=3 where coalesce(t."transferGroupId",t.transfer_group_id)=prior_group and coalesce(t."transferRole",t.transfer_role)<>'fee') then raise exception 'Unsupported transfer has a competing native source occurrence';end if;
   end if;
   old_groups:=array_append(old_groups,prior_group);
  end loop;
 end loop;
 if exists(select 1 from public.transactions t where t.id=any(old_ids) and coalesce(t."transferGroupId",t.transfer_group_id) is not null and coalesce(t."transferGroupId",t.transfer_group_id)<>all(old_groups)) then raise exception 'Unreviewed legacy group';end if;
 -- Validate source-member commitment against exact independently reviewed native occurrence.
 n:=0;hashes:='{}';
 for member in select value from jsonb_array_elements(p->'members') loop
  tid:=(member->>'transaction_id')::uuid;source_account:=(member->>'account_id')::uuid;source_key:=(member->>'document_sha256')||':'||(member->>'source_ordinal');v:=(member->>'signed_amount')::numeric;target_date:=(member->>'accounting_date')::date;existing:=(member->>'existing')::boolean;
  select value into src from jsonb_array_elements(p->'source_universe') where value->>'document_sha256'=member->>'document_sha256' and value->>'source_ordinal'=member->>'source_ordinal';
  if not found or tid is null or source_account is null or tid=any(member_ids) or tid=any(old_ids) or source_key=any(hashes) or src->>'source_hash' is distinct from member->>'source_hash' or src->>'account_id' is distinct from member->>'account_id' or src->>'signed_amount' is distinct from member->>'signed_amount' or target_date not in((src->>'native_date')::date,(src->>'economic_date')::date) or jsonb_typeof(member->'existing') is distinct from 'boolean' or member->>'category' is null or member->>'description' is null or member->>'classification_basis' not in('exact_existing_category','owner_confirmed_spouse_allowance','issuer_merchant_matched_taxonomy','issuer_explicit_traffic','issuer_explicit_charity','issuer_explicit_bookstore','issuer_provider_payment_unallocated','independently_matched_transfer','independently_matched_fee') or exists(select 1 from public.recovered_complete_bank_economic_members x where x.source_hash=member->>'source_hash' or (x.document_sha256=member->>'document_sha256' and x.source_ordinal=(member->>'source_ordinal')::int) or x.transaction_id=tid) or exists(select 1 from public.recovered_bank_scope_legacy where transaction_id=tid) or exists(select 1 from public.recovered_bank_scope_rows where transaction_id=tid or source_hash=member->>'source_hash') then raise exception 'One exact native source occurrence and one unique canonical transaction required';end if;
  if source_account=a then n:=n+1;else peer_n:=peer_n+1;if member->>'classification_basis' not in('independently_matched_transfer','independently_matched_fee') then raise exception 'Only independently matched reciprocal peers may be applied';end if;end if;
  if exists(select 1 from public.account_shares where account_id=source_account and (owner_user_id<>u or show_balance is distinct from false)) or exists(select 1 from public.period_locks where user_id=u and year_month=to_char(target_date,'YYYY-MM')) or exists(select 1 from public.budget_shared_transactions where source_transaction_id=tid) or exists(select 1 from public.rewards_tx_links where financial_tx_id=tid::text) then raise exception 'Source member audience or linked historical period is not reviewed';end if;
  if to_regclass('public.third_party_reimbursement_claims') is not null then execute 'select exists(select 1 from public.third_party_reimbursement_claims where transaction_id=$1 or source_hash=$2 or obligation_hash=$2)' into third_conflict using tid,member->>'source_hash';if third_conflict then raise exception 'Conflicting separately reviewed source claim';end if;end if;
  select * into book from public.transactions where id=tid;
  if existing then
   if not found or book.user_id<>u or book."accountId"<>source_account or book.status<>'Approved' or book.amount<>v or to_jsonb(book) is distinct from member->'original_book' or book.type<>(case when v>0 then 'income' else 'expense' end) or book.category is distinct from member->>'category' or book.description is distinct from member->>'description' or coalesce(book."budgetCategory",book.budget_category) is distinct from member->>'budget_category' or ((coalesce(book."transferGroupId",book.transfer_group_id)::text is distinct from member->>'transfer_group_id' or coalesce(book."transferRole",book.transfer_role) is distinct from member->>'transfer_role') and not (coalesce(member->>'existing_group_link_required','false')='true' and coalesce(book."transferGroupId",book.transfer_group_id) is null and coalesce(book."transferRole",book.transfer_role) is null and book.category='Fee' and member->>'transfer_role'='fee' and member->>'classification_basis'='independently_matched_fee' and src->>'source_kind'='bank_fee' and book.date=target_date and member->>'transfer_group_id' is not null)) or exists(select 1 from public.period_locks where user_id=u and year_month=to_char(book.date,'YYYY-MM')) or book.historical_transfer_restoration_id is not null or book.historical_false_transfer_reclassification_id is not null then raise exception 'Existing exact source transaction preimage or classification differs';end if;
  else
   if found or member->'original_book'<>'null'::jsonb then raise exception 'New source member cannot overwrite any existing row';end if;
   if exists(select 1 from public.transactions t where t.user_id=u and t."accountId"=source_account and t.status='Approved' and t.amount=v and abs(t.date-target_date)<=2 and t.id<>all(old_ids) and not exists(select 1 from jsonb_array_elements(p->'members') m where m->>'transaction_id'=t.id::text and (m->>'existing')::boolean)) then raise exception 'Competing close-date existing source transaction is unresolved';end if;
  end if;
  g:=(member->>'transfer_group_id')::uuid;
  if g is null then
   if member->>'transfer_role' is not null or member->>'classification_basis' in('independently_matched_transfer','independently_matched_fee') or member->>'category' in('Transfer','Transfers') then raise exception 'Transfer source missing exact group';end if;
  else
   if member->>'transfer_role' not in('principal_out','principal_in','fee') or (member->>'transfer_role'='principal_in' and v<=0) or (member->>'transfer_role' in('principal_out','fee') and v>=0) or (member->>'transfer_role'='fee' and (member->>'category'<>'Fee' or member->>'classification_basis'<>'independently_matched_fee')) or (member->>'transfer_role'<>'fee' and (member->>'category'<>'Transfer' or member->>'classification_basis'<>'independently_matched_transfer')) then raise exception 'Exact reciprocal source role and sign required';end if;
   if not g=any(groups) then groups:=array_append(groups,g);end if;
  end if;
  member_ids:=array_append(member_ids,tid);hashes:=array_append(hashes,source_key);
 end loop;
 if n<>(p->>'source_count')::int or peer_n<>(p->>'peer_count')::int or exists(select 1 from unnest(primary_keys)x where x<>all(hashes)) then raise exception 'All primary native source rows and reviewed peers must map exactly once';end if;
 -- Every historical source group has one primary and one independently sourced counterpart.
 foreach g in array groups loop
  if (select count(*) from jsonb_array_elements(p->'members') m where m->>'transfer_group_id'=g::text and m->>'transfer_role'='principal_out')<>1 or (select count(*) from jsonb_array_elements(p->'members') m where m->>'transfer_group_id'=g::text and m->>'transfer_role'='principal_in')<>1 or (select sum((m->>'signed_amount')::numeric) from jsonb_array_elements(p->'members')m where m->>'transfer_group_id'=g::text and m->>'transfer_role'<>'fee')<>0 or (select count(*) from jsonb_array_elements(p->'members') m where m->>'transfer_group_id'=g::text and m->>'account_id'=a::text and m->>'transfer_role'<>'fee')<>1 or (select count(*) from jsonb_array_elements(p->'members') m where m->>'transfer_group_id'=g::text and m->>'transfer_role'='fee')>1 or exists(select 1 from jsonb_array_elements(p->'members') f where f->>'transfer_group_id'=g::text and f->>'transfer_role'='fee' and not exists(select 1 from jsonb_array_elements(p->'members') o where o->>'transfer_group_id'=g::text and o->>'transfer_role'='principal_out' and o->>'account_id'=f->>'account_id')) or exists(select 1 from public.transactions where coalesce("transferGroupId",transfer_group_id)=g and id<>all(member_ids)) then raise exception 'Verified reciprocal whole group does not balance or existing group has unstaged legs';end if;
  select z into out_source from jsonb_array_elements(p->'members') m join lateral jsonb_array_elements(p->'source_universe') z on z->>'document_sha256'=m->>'document_sha256' and z->>'source_ordinal'=m->>'source_ordinal' where m->>'transfer_group_id'=g::text and m->>'transfer_role'='principal_out';
  select z into in_source from jsonb_array_elements(p->'members') m join lateral jsonb_array_elements(p->'source_universe') z on z->>'document_sha256'=m->>'document_sha256' and z->>'source_ordinal'=m->>'source_ordinal' where m->>'transfer_group_id'=g::text and m->>'transfer_role'='principal_in';
  if out_source is null or in_source is null or abs((out_source->>'native_date')::date-(in_source->>'native_date')::date)>1 or not ((out_source->>'source_kind'='outbound_bank_transfer' and in_source->>'source_kind'='external_inbound') or (out_source->>'source_kind'='card_repayment' and in_source->>'source_kind' in('payment','payment_alert_not_statement_posting'))) then raise exception 'Reciprocal independent issuer source kind or actual date differs';end if;
  select z into fee_source from jsonb_array_elements(p->'members') m join lateral jsonb_array_elements(p->'source_universe') z on z->>'document_sha256'=m->>'document_sha256' and z->>'source_ordinal'=m->>'source_ordinal' where m->>'transfer_group_id'=g::text and m->>'transfer_role'='fee';
  if fee_source is not null and (fee_source->>'source_kind'<>'bank_fee' or fee_source->>'document_sha256'<>out_source->>'document_sha256' or (fee_source->>'source_ordinal')::int<>(out_source->>'source_ordinal')::int+1 or fee_source->>'native_date'<>out_source->>'native_date') then raise exception 'Explicit source-adjacent payer transfer fee required';end if;
 end loop;
 all_ids:=member_ids||old_ids;
 if exists(select 1 from public.transactions t where t.user_id=u and t."accountId"=a and t.status='Approved' and t.id<>all(all_ids)) then raise exception 'Original primary account history not fully disposed';end if;
 return public.recovered_bank_scope_snapshot(u);
end$$;
revoke all on function public.validate_complete_bank_economic(uuid,jsonb) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.retain_complete_bank_economic_review(p_id uuid,p_owner uuid,p_plan jsonb,p_documents bytea[]) returns text language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid();s jsonb;h text;
begin
 if actor is null or actor=p_owner or p_id is null or not public.complete_bank_reviewed_docs(p_plan,p_documents) then raise exception 'Independent original source document bytes required';end if;
 s:=public.validate_complete_bank_economic(p_owner,p_plan);h:=encode(sha256(convert_to(jsonb_build_array(p_owner,p_plan,s)::text,'UTF8')),'hex');
 insert into public.recovered_complete_bank_economic_reviews values(p_id,p_owner,(p_plan->>'account_id')::uuid,actor,p_plan,s,h,now());return h;
end$$;
revoke all on function public.retain_complete_bank_economic_review(uuid,uuid,jsonb,bytea[]) from public,anon,authenticated,service_role,finova_source_reviewer;
grant execute on function public.retain_complete_bank_economic_review(uuid,uuid,jsonb,bytea[]) to finova_source_custodian;
create function public.confirm_complete_bank_economic_review(p_id uuid,p_digest text,p_documents bytea[]) returns void language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid();r public.recovered_complete_bank_economic_reviews%rowtype;
begin
 select * into r from public.recovered_complete_bank_economic_reviews where id=p_id;
 if not found or r.review_mode<>'independent' or actor is null or actor in(r.user_id,r.intake_actor) or r.digest is distinct from p_digest or not public.complete_bank_reviewed_docs(r.plan,p_documents) or public.validate_complete_bank_economic(r.user_id,r.plan) is distinct from r.preimage then raise exception 'Independent complete issuer source review or preimage changed';end if;
 insert into public.recovered_complete_bank_economic_confirmations values(p_id,actor,p_digest,now());
end$$;
revoke all on function public.confirm_complete_bank_economic_review(uuid,text,bytea[]) from public,anon,authenticated,service_role,finova_source_custodian;
grant execute on function public.confirm_complete_bank_economic_review(uuid,text,bytea[]) to finova_source_reviewer;

-- Explicit owner-authorized review route. Distinct reviewer mode remains unchanged.
-- Owner review NEVER substitutes for source completeness or stale-preimage checks.
create function public.complete_bank_review_is_authorized(p_id uuid,p_digest text) returns boolean language sql stable security definer set search_path='' as $$
 select exists(select 1 from public.recovered_complete_bank_economic_reviews r join public.recovered_complete_bank_economic_confirmations c on c.review_id=r.id and c.digest=r.digest
 where r.id=p_id and r.digest=p_digest and ((r.review_mode='independent' and c.reviewer_actor not in(r.user_id,r.intake_actor)) or (r.review_mode='owner_verified' and r.intake_actor=r.user_id and c.reviewer_actor=r.user_id)))
$$;
revoke all on function public.complete_bank_review_is_authorized(uuid,text) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.stage_my_owner_bank_source_review(p_id uuid,p_plan jsonb,p_documents bytea[]) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid();s jsonb;h text;
begin
 if u is null or p_id is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') or not public.complete_bank_reviewed_docs(p_plan,p_documents) then raise exception 'Approved owner and exact original source documents required';end if;
 s:=public.validate_complete_bank_economic(u,p_plan);
 h:=encode(sha256(convert_to(jsonb_build_array('owner_verified',u,p_plan,s)::text,'UTF8')),'hex');
 insert into public.recovered_complete_bank_economic_reviews(id,user_id,account_id,intake_actor,plan,preimage,digest,review_mode) values(p_id,u,(p_plan->>'account_id')::uuid,u,p_plan,s,h,'owner_verified');
 return jsonb_build_object('review_id',p_id,'digest',h,'review_mode','owner_verified','status','awaiting_owner_confirmation','account_id',p_plan->>'account_id','opening',p_plan->>'opening','closing',p_plan->>'closing','owner_cutoff',p_plan->>'owner_cutoff','source_count',p_plan->'source_count','peer_count',p_plan->'peer_count','legacy_count',jsonb_array_length(p_plan->'legacy'),'documents',p_plan->'documents');
end$$;
revoke all on function public.stage_my_owner_bank_source_review(uuid,jsonb,bytea[]) from public,anon,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.stage_my_owner_bank_source_review(uuid,jsonb,bytea[]) to authenticated;
create function public.confirm_my_owner_bank_source_review(p_id uuid,p_digest text,p_documents bytea[],p_accept_exact_source boolean) returns void language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid();r public.recovered_complete_bank_economic_reviews%rowtype;s jsonb;
begin
 if u is null or p_accept_exact_source is distinct from true or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') then raise exception 'Explicit authenticated owner source approval required';end if;
 select * into r from public.recovered_complete_bank_economic_reviews where id=p_id and user_id=u and intake_actor=u and review_mode='owner_verified' and digest=p_digest;
 if not found or not public.complete_bank_reviewed_docs(r.plan,p_documents) then raise exception 'Owner exact source review missing or digest/documents changed';end if;
 s:=public.validate_complete_bank_economic(u,r.plan);
 if s is distinct from r.preimage or r.digest is distinct from encode(sha256(convert_to(jsonb_build_array('owner_verified',u,r.plan,s)::text,'UTF8')),'hex') then raise exception 'Owner source preimage changed';end if;
 insert into public.recovered_complete_bank_economic_confirmations values(p_id,u,p_digest,now());
end$$;
revoke all on function public.confirm_my_owner_bank_source_review(uuid,text,bytea[],boolean) from public,anon,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.confirm_my_owner_bank_source_review(uuid,text,bytea[],boolean) to authenticated;

create function public.read_my_complete_bank_economic_reconciliation(p_account uuid) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid();c public.recovered_complete_bank_economic_commits%rowtype;members int;peers int;legacy int;actual numeric;source_net numeric;
begin
 if u is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') or not exists(select 1 from public.accounts where id=p_account and user_id=u) then raise exception 'Owner-only complete source account reconciliation required';end if;
 select * into c from public.recovered_complete_bank_economic_commits where user_id=u and account_id=p_account order by committed_at desc limit 1;
 if not found then return jsonb_build_object('status','unavailable');end if;
 select count(*) filter(where m.account_id=p_account),count(*) filter(where m.account_id<>p_account),sum(t.amount) filter(where m.account_id=p_account) into members,peers,source_net from public.recovered_complete_bank_economic_members m join public.transactions t on t.id=m.transaction_id and t.user_id=u and to_jsonb(t)=m.applied_book where m.review_id=c.review_id;
 select count(*) into legacy from public.recovered_complete_bank_economic_legacy l join public.transactions t on t.id=l.transaction_id and t.user_id=u and to_jsonb(t)=l.rejected_book where l.review_id=c.review_id;
 select balance into actual from public.accounts where id=p_account and user_id=u;
 if members<>c.source_count or peers<>c.peer_count or legacy<>(select count(*) from public.recovered_complete_bank_economic_legacy where review_id=c.review_id) or c.opening+coalesce(source_net,0)<>c.closing then return jsonb_build_object('status','source_identity_stale','source_count',c.source_count,'current_identity_count',members,'peer_identity_count',peers);end if;
 return jsonb_build_object('status',case when actual=c.closing and not exists(select 1 from public.transactions t where t.user_id=u and t."accountId"=p_account and t.status='Approved' and not exists(select 1 from public.recovered_complete_bank_economic_members m where m.review_id=c.review_id and m.transaction_id=t.id)) then 'complete_source_account_economic_ledger' else 'historical_source_ledger_current_mark_changed' end,'source_count',c.source_count,'current_identity_count',members,'peer_identity_count',peers,'legacy_audit_count',legacy,'issuer_start',c.issuer_start::text,'issuer_end',c.issuer_end::text,'owner_cutoff',c.owner_cutoff::text,'opening',c.opening::text,'closing',c.closing::text,'previous_balance',c.previous_balance::text,'correction',(c.closing-c.previous_balance)::text,'current_balance',actual::text,'peer_current_balances_changed',false,'no_cash_plug',true,'review_mode',(select review_mode from public.recovered_complete_bank_economic_reviews where id=c.review_id),'classification_memo',(select plan->'classification_memo' from public.recovered_complete_bank_economic_reviews where id=c.review_id));
end$$;
revoke all on function public.read_my_complete_bank_economic_reconciliation(uuid) from public,anon,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.read_my_complete_bank_economic_reconciliation(uuid) to authenticated;
create function public.apply_complete_bank_economic_review(p_id uuid,p_digest text) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid();r public.recovered_complete_bank_economic_reviews%rowtype;p jsonb;s jsonb;post_s jsonb;a uuid;tid uuid;v numeric;d date;member jsonb;l jsonb;src jsonb;before_book jsonb;applied_book jsonb;after_account jsonb;changed_ids uuid[]:='{}';result jsonb;g uuid;transfer_role_value text;shared_before jsonb;shared_after jsonb;
begin
 if u is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') then raise exception 'Approved owner account source application required';end if;
 perform pg_advisory_xact_lock(hashtextextended(u::text,0));
 lock table public.accounts,public.transactions,public.investment_transactions,public.investment_portfolios,public.holdings,public.investment_cost_lots,public.reconciliation_adjustments,public.period_locks,public.account_shares,public.budget_shares,public.budget_shared_transactions,public.rewards_tx_links,public.recovered_bank_scope_rows,public.recovered_bank_scope_legacy,public.recovered_complete_bank_economic_members,public.recovered_complete_bank_economic_legacy,public.recovered_complete_bank_economic_commits in share row exclusive mode;
 if to_regclass('public.third_party_reimbursement_claims') is not null then execute 'lock table public.third_party_reimbursement_claims in share row exclusive mode';end if;
 select * into r from public.recovered_complete_bank_economic_reviews where id=p_id and user_id=u and digest=p_digest;
 if not found or not public.complete_bank_review_is_authorized(p_id,p_digest) then raise exception 'Approved complete source review required';end if;
 a:=r.account_id;p:=r.plan;
 if exists(select 1 from public.recovered_complete_bank_economic_commits where review_id=p_id) then
  result:=public.read_my_complete_bank_economic_reconciliation(a);if result->>'status'<>'complete_source_account_economic_ledger' then raise exception 'Previously applied source account no longer matches current readback';end if;return result||jsonb_build_object('status','already_applied');
 end if;
 s:=public.validate_complete_bank_economic(u,p);if s is distinct from r.preimage then raise exception 'Reviewed source graph changed';end if;
 select coalesce(jsonb_agg(z order by z->>'month',z->>'category'),'[]') into shared_before from (select jsonb_build_object('month',to_char(t.date,'YYYY-MM'),'category',lower(coalesce(t.budget_category,t.category)),'amount',sum(abs(t.amount))::text) z from public.transactions t where user_id=u and t.type='expense' and t.status='Approved' and exists(select 1 from public.budget_shares bs where bs.owner_user_id=u and lower(bs.category)=lower(coalesce(t.budget_category,t.category))) group by to_char(t.date,'YYYY-MM'),lower(coalesce(t.budget_category,t.category))) x;
 update public.accounts set balance=(p->>'closing')::numeric,updated_at=now() where id=a and user_id=u and balance=(p->>'previous_balance')::numeric;
 if not found then raise exception 'Current source account compare-and-swap failed';end if;
 select to_jsonb(t) into after_account from public.accounts t where id=a and user_id=u;
 insert into public.recovered_complete_bank_economic_commits values(p_id,u,a,(p->>'opening')::numeric,(p->>'closing')::numeric,(p->>'previous_balance')::numeric,(p->>'issuer_start')::date,(p->>'issuer_end')::date,(p->>'owner_cutoff')::date,(p->>'source_count')::int,(p->>'peer_count')::int,p->>'source_identity_hash',p->'account_before',after_account,now());
 for l in select value from jsonb_array_elements(p->'legacy') loop
  tid:=(l->>'transaction_id')::uuid;before_book:=l->'before_book';changed_ids:=array_append(changed_ids,tid);
  update public.transactions set status='Rejected',rejection_reason='Superseded by complete source ledger ('||r.review_mode||'): '||(l->>'disposition'),updated_at=now() where id=tid and user_id=u and status='Approved';
  if not found then raise exception 'Legacy source disposition compare-and-swap failed';end if;
  select to_jsonb(t) into applied_book from public.transactions t where t.id=tid and t.user_id=u;
  insert into public.recovered_complete_bank_economic_legacy values(p_id,tid,l->>'disposition',before_book,applied_book);
 end loop;
 for member in select value from jsonb_array_elements(p->'members') loop
  tid:=(member->>'transaction_id')::uuid;v:=(member->>'signed_amount')::numeric;d:=(member->>'accounting_date')::date;g:=(member->>'transfer_group_id')::uuid;transfer_role_value:=member->>'transfer_role';changed_ids:=array_append(changed_ids,tid);
  select value into src from jsonb_array_elements(p->'source_universe') where value->>'document_sha256'=member->>'document_sha256' and value->>'source_ordinal'=member->>'source_ordinal';
  if (member->>'existing')::boolean then
   before_book:=member->'original_book';
   if coalesce(member->>'existing_group_link_required','false')='true' then update public.transactions set date=d,"transferGroupId"=g,transfer_group_id=g,"transferRole"=transfer_role_value,transfer_role=transfer_role_value,updated_at=now() where id=tid and user_id=u and coalesce("transferGroupId",transfer_group_id) is null and coalesce("transferRole",transfer_role) is null and category='Fee';if not found then raise exception 'Existing standalone exact fee changed';end if;else update public.transactions set date=d,updated_at=now() where id=tid and user_id=u and date is distinct from d;end if;
  else
   before_book:=null;
   insert into public.transactions(id,user_id,"accountId",date,description,amount,type,category,"budgetCategory",budget_category,status,"transferGroupId",transfer_group_id,"transferRole",transfer_role,note,created_at,updated_at) values(tid,u,(member->>'account_id')::uuid,d,member->>'description',v,case when v>0 then 'income' else 'expense' end,member->>'category',member->>'budget_category',member->>'budget_category','Approved',g,g,transfer_role_value,transfer_role_value,'Verified native source ledger ('||r.review_mode||')',now(),now());
  end if;
  select to_jsonb(t) into applied_book from public.transactions t where t.id=tid and t.user_id=u;
  if applied_book is null or applied_book->>'status'<>'Approved' or (applied_book->>'amount')::numeric<>v or applied_book->>'date'<>d::text or applied_book->>'accountId'<>member->>'account_id' or applied_book->>'category'<>member->>'category' or coalesce(applied_book->>'transferGroupId',applied_book->>'transfer_group_id') is distinct from member->>'transfer_group_id' or coalesce(applied_book->>'transferRole',applied_book->>'transfer_role') is distinct from transfer_role_value then raise exception 'Exact source member ledger readback differs';end if;
  insert into public.recovered_complete_bank_economic_members values(p_id,(member->>'account_id')::uuid,member->>'document_sha256',(member->>'source_ordinal')::int,member->>'source_hash',tid,src||jsonb_build_object('classification_basis',member->>'classification_basis'),before_book,applied_book);
 end loop;
 post_s:=public.recovered_bank_scope_snapshot(u);
 if s-array['accounts','bank'] is distinct from post_s-array['accounts','bank'] or (select jsonb_agg(x order by x->>'id') from jsonb_array_elements(s->'accounts')x where x->>'id'<>a::text) is distinct from (select jsonb_agg(x order by x->>'id') from jsonb_array_elements(post_s->'accounts')x where x->>'id'<>a::text) or (p->'account_before')-array['balance','updated_at'] is distinct from after_account-array['balance','updated_at'] or (select jsonb_agg(x order by x->>'id') from jsonb_array_elements(s->'bank')x where (x->>'id')::uuid<>all(changed_ids)) is distinct from (select jsonb_agg(x order by x->>'id') from jsonb_array_elements(post_s->'bank')x where (x->>'id')::uuid<>all(changed_ids)) then raise exception 'Unrelated financial source, peer current balance, investment or share changed; rollback';end if;
 result:=public.read_my_complete_bank_economic_reconciliation(a);
 if result->>'status'<>'complete_source_account_economic_ledger' then raise exception 'Complete source account readback differs; rollback';end if;
 select coalesce(jsonb_agg(z order by z->>'month',z->>'category'),'[]') into shared_after from (select jsonb_build_object('month',to_char(t.date,'YYYY-MM'),'category',lower(coalesce(t.budget_category,t.category)),'amount',sum(abs(t.amount))::text) z from public.transactions t where user_id=u and t.type='expense' and t.status='Approved' and exists(select 1 from public.budget_shares bs where bs.owner_user_id=u and lower(bs.category)=lower(coalesce(t.budget_category,t.category))) group by to_char(t.date,'YYYY-MM'),lower(coalesce(t.budget_category,t.category))) x;
 return result||jsonb_build_object('shared_owner_budget_before',shared_before,'shared_owner_budget_after',shared_after,'share_audience_unchanged',true);
end$$;
revoke all on function public.apply_complete_bank_economic_review(uuid,text) from public,anon,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.apply_complete_bank_economic_review(uuid,text) to authenticated;
-- Keep canonical source identities and superseded originals immutable once applied;
-- future corrections need their own verified successor, not the ordinary row editor.
create function public.guard_complete_bank_economic_ledger() returns trigger language plpgsql security definer set search_path='' as $$begin
 if exists(select 1 from public.recovered_complete_bank_economic_members where transaction_id=old.id) or exists(select 1 from public.recovered_complete_bank_economic_legacy where transaction_id=old.id) then raise exception 'Complete reviewed source ledger requires independent audited correction';end if;
 if tg_op='DELETE' then return old;end if;return new;
end$$;
revoke all on function public.guard_complete_bank_economic_ledger() from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create trigger guard_complete_bank_economic_ledger before update or delete on public.transactions for each row execute function public.guard_complete_bank_economic_ledger();
create function public.guard_complete_bank_source_cross_claim() returns trigger language plpgsql security definer set search_path='' as $$
declare j jsonb:=to_jsonb(new);tid uuid:=(j->>'transaction_id')::uuid;h text:=j->>'source_hash';oh text:=j->>'obligation_hash';
begin
 if exists(select 1 from public.recovered_complete_bank_economic_members m where m.transaction_id=tid or m.source_hash=h or m.source_hash=oh) or exists(select 1 from public.recovered_complete_bank_economic_legacy l where l.transaction_id=tid) then raise exception 'Complete reviewed source ledger requires jointly audited successor, no duplicate claim';end if;return new;
end$$;
revoke all on function public.guard_complete_bank_source_cross_claim() from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create trigger complete_bank_no_duplicate_scope before insert on public.recovered_bank_scope_rows for each row execute function public.guard_complete_bank_source_cross_claim();
create trigger complete_bank_no_duplicate_legacy before insert on public.recovered_bank_scope_legacy for each row execute function public.guard_complete_bank_source_cross_claim();
do $$begin if to_regclass('public.third_party_reimbursement_claims') is not null then execute 'create trigger complete_bank_no_duplicate_reimbursement before insert on public.third_party_reimbursement_claims for each row execute function public.guard_complete_bank_source_cross_claim()';end if;end$$;
-- Narrow owner-only list supplies the independently reviewed opening basis to actual
-- reconciliation consumers; no documents, source rows or review identity exposed.
create function public.read_my_complete_bank_economic_reconciliations() returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid();a uuid;outrows jsonb:='[]';begin
 if u is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') then raise exception 'Owner-only complete source account reconciliation required';end if;
 for a in select distinct account_id from public.recovered_complete_bank_economic_commits where user_id=u loop
  outrows:=outrows||jsonb_build_array(public.read_my_complete_bank_economic_reconciliation(a)||jsonb_build_object('account_id',a));
 end loop;return outrows;
end$$;
revoke all on function public.read_my_complete_bank_economic_reconciliations() from public,anon,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.read_my_complete_bank_economic_reconciliations() to authenticated;


-- 024 finova_manual_dated_ledger
-- Candidate only, installed after source reconciliation and permission guards.
create table public.finova_manual_ledger_receipts(id uuid primary key,user_id uuid not null references auth.users(id),source_key text not null,request jsonb not null,operation text not null check(operation in('income','expense','transfer','repayment','transfer_reverse')),reverses_id uuid unique references public.finova_manual_ledger_receipts(id),mirror_snapshot jsonb not null default '[]',result jsonb not null,created_at timestamptz default clock_timestamp(),unique(user_id,source_key));
create table public.finova_manual_ledger_members(transaction_id uuid primary key references public.transactions(id),receipt_id uuid not null references public.finova_manual_ledger_receipts(id),user_id uuid not null references auth.users(id),original_row jsonb not null);
create table public.finova_manual_ledger_transitions(id uuid primary key,user_id uuid not null references auth.users(id),receipt_id uuid not null references public.finova_manual_ledger_receipts(id),actor uuid not null references auth.users(id),action text not null check(action in('cancel','approve','reject','edit')),request jsonb not null,before_rows jsonb not null,after_rows jsonb not null,before_mirrors jsonb not null,after_mirrors jsonb not null,result jsonb not null,created_at timestamptz default clock_timestamp());
create table public.finova_manual_ledger_guard(transaction_id uuid primary key,xid bigint not null);
alter table public.finova_manual_ledger_receipts enable row level security;alter table public.finova_manual_ledger_members enable row level security;alter table public.finova_manual_ledger_transitions enable row level security;alter table public.finova_manual_ledger_guard enable row level security;
revoke all on public.finova_manual_ledger_receipts,public.finova_manual_ledger_members,public.finova_manual_ledger_transitions,public.finova_manual_ledger_guard from public,anon,authenticated,service_role;
create function public.finova_manual_immutable() returns trigger language plpgsql set search_path='' as $$begin raise exception 'Manual ledger evidence is immutable';end$$;
create trigger finova_manual_receipt_immutable before update or delete on public.finova_manual_ledger_receipts for each row execute function public.finova_manual_immutable();
create trigger finova_manual_member_immutable before update or delete on public.finova_manual_ledger_members for each row execute function public.finova_manual_immutable();
create trigger finova_manual_transition_immutable before update or delete on public.finova_manual_ledger_transitions for each row execute function public.finova_manual_immutable();
create function public.finova_manual_guard_row() returns trigger language plpgsql security definer set search_path='' as $$begin
 if exists(select 1 from public.finova_manual_ledger_members where transaction_id=old.id) and (tg_op='DELETE' or not exists(select 1 from public.finova_manual_ledger_guard where transaction_id=old.id and xid=txid_current())) then raise exception 'Manual source transaction requires its audited atomic action; direct edit/delete denied';end if;
 if tg_op='DELETE' then return old;end if;return new;
end$$;
create trigger finova_manual_guard_row before update or delete on public.transactions for each row execute function public.finova_manual_guard_row();
create function public.finova_manual_guard_mirror() returns trigger language plpgsql security definer set search_path='' as $$declare oldid uuid;newid uuid;z uuid;begin
 if tg_op<>'INSERT' then oldid:=old.source_transaction_id;end if;if tg_op<>'DELETE' then newid:=new.source_transaction_id;end if;
 foreach z in array array[oldid,newid] loop
 if z is not null and exists(select 1 from public.finova_manual_ledger_members where transaction_id=z) and not exists(select 1 from public.finova_manual_ledger_guard where transaction_id=z and xid=txid_current()) then raise exception 'Managed manual source mirror requires exact audited movement';end if;
 end loop;
 if tg_op='DELETE' then return old;end if;return new;end$$;
create trigger finova_manual_guard_mirror before insert or update or delete on public.budget_shared_transactions for each row execute function public.finova_manual_guard_mirror();
revoke all on function public.finova_manual_guard_mirror() from public,anon,authenticated,service_role;
create function public.finova_manual_actor(p_user uuid) returns text language sql stable security definer set search_path='' as $$select lower(trim(role)) from public.users where id=p_user and approved and not signup_rejected and lower(trim(role)) in('admin','restricted')$$;
create function public.finova_manual_exact(p_value text,p_allow_zero boolean default false) returns numeric language plpgsql immutable set search_path='' as $$declare n numeric;begin if coalesce(p_value,'')!~'^[0-9]{1,14}([.][0-9]{1,2})?$' then raise exception 'Exact positive currency amount, no rounding required';end if;n:=p_value::numeric;if n<0 or (n=0 and not p_allow_zero) then raise exception 'Exact positive currency amount required';end if;return n;end$$;
create function public.finova_manual_source_window(p_account uuid,p_date date,p_user uuid) returns void language plpgsql stable security definer set search_path='' as $$declare x jsonb;cut date;direct_cut date;tbl text;held boolean;reviews_table text;begin
 if p_date is null or p_date>timezone('Asia/Riyadh',clock_timestamp())::date or exists(select 1 from public.period_locks where user_id=p_user and year_month=to_char(p_date,'YYYY-MM')) then raise exception 'Original date is future, missing or locked';end if;
 -- Immutable cutoff registry remains authoritative even after a new movement changes current mark.
 if to_regclass('public.recovered_bank_scope_commits') is not null then execute 'select max(greatest(issuer_cutoff,owner_cutoff)) from public.recovered_bank_scope_commits where user_id=$1 and account_id=$2' into direct_cut using p_user,p_account;cut:=greatest(cut,direct_cut);end if;
 if to_regclass('public.recovered_complete_bank_economic_commits') is not null then execute 'select max(greatest(issuer_end,owner_cutoff)) from public.recovered_complete_bank_economic_commits where user_id=$1 and account_id=$2' into direct_cut using p_user,p_account;cut:=greatest(cut,direct_cut);end if;
 foreach tbl in array array['recovered_card_issuer','recovered_card_export','recovered_nonzero_card'] loop
 if to_regclass('public.'||tbl||'_commits') is not null and to_regclass('public.'||tbl||'_reviews') is not null then
  execute format('select max(greatest(nullif(r.plan->>''owner_cutoff'','''')::date,nullif(r.plan->>''issuer_cutoff'','''')::date)) from public.%I c join public.%I r on r.id=c.review_id where c.user_id=$1 and c.account_id=$2',tbl||'_commits',tbl||'_reviews') into direct_cut using p_user,p_account;cut:=greatest(cut,direct_cut);
 end if;end loop;
 if p_user=auth.uid() and public.finova_manual_actor(p_user)='admin' then
  if to_regprocedure('public.read_my_complete_bank_economic_reconciliations()') is not null then for x in select value from jsonb_array_elements(public.read_my_complete_bank_economic_reconciliations()) loop if x->>'account_id'=p_account::text then cut:=greatest(cut,nullif(x->>'owner_cutoff','')::date,nullif(x->>'issuer_cutoff','')::date);end if;end loop;end if;
  if to_regprocedure('public.read_my_recovered_card_issuer_ledgers()') is not null then for x in select value from jsonb_array_elements(public.read_my_recovered_card_issuer_ledgers()) loop if x->>'account_id'=p_account::text then cut:=greatest(cut,nullif(x->>'owner_cutoff','')::date,nullif(x->>'issuer_cutoff','')::date);end if;end loop;end if;
 else
  -- A share reviewer can only approve the already authorized member submission,
  -- never bypass that member's independently reviewed account source window.
  foreach tbl in array array['recovered_complete_bank_economic_commits','recovered_bank_scope_commits','recovered_card_issuer_commits','recovered_card_export_commits','recovered_nonzero_card_commits'] loop
   if to_regclass('public.'||tbl) is not null then execute format('select exists(select 1 from public.%I z where z.user_id=$1 and z.account_id=$2)',tbl) into held using p_user,p_account;if held then raise exception 'Member account has independent reviewed source; account-owner source review required';end if;end if;
  end loop;
 end if;
 if cut is not null and p_date<=cut then raise exception 'Historical date overlaps independently reviewed account source; use source reconciliation, not a duplicate manual posting';end if;
 -- A record cannot rewrite a recovered source-authority row by its id. Actual source history remains guarded.
end$$;
create function public.finova_manual_account(p_user uuid,p_account uuid,p_date date) returns public.accounts language plpgsql security definer set search_path='' as $$declare a public.accounts%rowtype;begin select * into a from public.accounts where id=p_account and user_id=p_user for update;if not found or a.type not in('Checking','Savings','Cash','Credit') or a.currency not in('SAR','USD') or nullif(trim(coalesce(a.owner,'')),'') is not null then raise exception 'Own personal cash/bank/card account required';end if;perform public.finova_manual_source_window(p_account,p_date,p_user);return a;end$$;
create function public.finova_manual_delta(p_user uuid,p_account uuid,p_delta numeric,p_date date) returns void language plpgsql security definer set search_path='' as $$declare a public.accounts%rowtype;l public.liabilities%rowtype;cnt int;newbal numeric;begin
 a:=public.finova_manual_account(p_user,p_account,p_date);newbal:=a.balance+p_delta;
 if a.balance is null or a.balance::text in('NaN','Infinity','-Infinity') or (a.type<>'Credit' and newbal<0) then raise exception 'Account balance insufficient or unverified';end if;
 if a.type='Credit' then
  select count(*) into cnt from public.liabilities where user_id=p_user and account_id=p_account and type='Credit Card' and coalesce(status,'Active')='Active';
  if cnt>1 then raise exception 'Multiple active credit liability mirrors held';end if;
  if cnt=1 then select * into l from public.liabilities where user_id=p_user and account_id=p_account and type='Credit Card' and coalesce(status,'Active')='Active' for update;if l.amount is distinct from a.balance or nullif(trim(coalesce(l.owner,'')),'') is not null then raise exception 'Credit liability mirror differs; reconcile first';end if;update public.liabilities set amount=newbal,updated_at=clock_timestamp() where id=l.id;end if;
 end if;
 update public.accounts set balance=newbal,updated_at=clock_timestamp() where id=p_account and user_id=p_user;
end$$;
create function public.finova_manual_lines(p_req jsonb,p_amount numeric,p_user uuid,p_role text) returns jsonb language plpgsql stable security definer set search_path='' as $$declare arr jsonb;linev jsonb;cat text;v numeric;sumv numeric:=0;outv jsonb:='[]';notev text:=coalesce(p_req->>'note','');begin
 if position('__FINOVA_SPLITS__' in notev)>0 then arr:=(trim(split_part(notev,'__FINOVA_SPLITS__',2))::jsonb)->'lines';if jsonb_typeof(arr)<>'array' or jsonb_array_length(arr)<2 or position('__FINOVA_INSTALLMENT' in notev)>0 then raise exception 'Exact split source required; use specialized installment lifecycle';end if;
 else arr:=jsonb_build_array(jsonb_build_object('category',p_req->>'budgetCategory','amount',p_amount::text));end if;
 for linev in select value from jsonb_array_elements(arr) loop
  cat:=trim(coalesce(linev->>'category',''));v:=public.finova_manual_exact(linev->>'amount');
  if cat='' or length(cat)>140 or exists(select 1 from jsonb_array_elements(outv) z where lower(z->>'category')=lower(cat)) then raise exception 'Explicit distinct budget category required';end if;
  if not exists(select 1 from public.budgets where user_id=p_user and lower(trim(category))=lower(cat)) and not exists(select 1 from public.categories where lower(trim(name))=lower(cat)) and not exists(select 1 from public.budget_shares where shared_with_user_id=p_user and lower(trim(coalesce(category,''))) in('', 'all',lower(cat))) then raise exception 'Budget category is not registered';end if;
  if p_role='restricted' and not exists(select 1 from public.permissions p join public.categories c on c.id=p.category_id where p.user_id=p_user and lower(trim(c.name))=lower(cat)) and not exists(select 1 from public.budget_shares where shared_with_user_id=p_user and lower(trim(coalesce(category,''))) in('', 'all',lower(cat))) then raise exception 'Restricted category denied';end if;
  sumv:=sumv+v;outv:=outv||jsonb_build_array(jsonb_build_object('category',cat,'amount',v::text));
 end loop;
 if sumv<>p_amount then raise exception 'Split allocation must exactly equal actual expense';end if;return outv;
end$$;
create function public.finova_manual_mirror(p_tx uuid,p_user uuid,p_lines jsonb,p_status text) returns void language plpgsql security definer set search_path='' as $$declare t public.transactions%rowtype;linev jsonb;cat text;v numeric;begin
 select * into strict t from public.transactions where id=p_tx and user_id=p_user;
 if t.type<>'expense' or t.category in('Transfer','Fee') then return;end if;
 -- Old mirror for this managed occurrence remains auditable through transition snapshots.
 delete from public.budget_shared_transactions where source_transaction_id=p_tx and contributor_user_id=p_user;
 for linev in select value from jsonb_array_elements(p_lines) loop
  cat:=linev->>'category';v:=(linev->>'amount')::numeric;
  insert into public.budget_shared_transactions(owner_user_id,contributor_user_id,contributor_email,source_transaction_id,budget_category,amount,transaction_date,description,status)
  select distinct owner_user_id,p_user,null,p_tx,cat,v,t.date,t.description,p_status from public.budget_shares where shared_with_user_id=p_user and owner_user_id<>p_user and lower(trim(coalesce(category,''))) in('', 'all',lower(cat));
 end loop;
end$$;
create function public.finova_manual_lock(p_user uuid) returns void language plpgsql security definer set search_path='' as $$begin perform pg_advisory_xact_lock(hashtextextended('manual-ledger:'||p_user::text,0));lock table public.accounts,public.transactions,public.liabilities,public.budget_shared_transactions,public.budget_shares,public.period_locks,public.finova_manual_ledger_receipts,public.finova_manual_ledger_members,public.finova_manual_ledger_transitions in share row exclusive mode;end$$;
create function public.create_my_manual_ledger_event(p_id uuid,p_req jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid();role_name text:=public.finova_manual_actor(u);op text:=p_req->>'operation';dt date;amt numeric;fee numeric:=0;inamt numeric;aid uuid;bid uuid; a public.accounts%rowtype;b public.accounts%rowtype;txid uuid;grp uuid;feeid uuid;toid uuid;origid uuid;prior public.finova_manual_ledger_receipts%rowtype;orig public.finova_manual_ledger_receipts%rowtype;keyv text;statusv text;des text;cat text;budget text;lines jsonb:='[]';ids uuid[];result jsonb;source_ref text:=lower(trim(coalesce(p_req->>'source_reference','')));recordv record;begin
 if role_name is null or p_id is null or p_req->'confirmed' is distinct from 'true'::jsonb or op not in('income','expense','transfer','repayment','transfer_reverse') then raise exception 'Approved user and explicit original-source confirmation required';end if;
 if role_name='restricted' and op<>'expense' then raise exception 'Restricted role may submit assigned expenses only';end if;
 dt:=(p_req->>'date')::date;amt:=public.finova_manual_exact(p_req->>'amount');aid:=(p_req->>'account_id')::uuid;des:=trim(coalesce(p_req->>'description',''));cat:=trim(coalesce(p_req->>'category',''));budget:=nullif(trim(coalesce(p_req->>'budgetCategory','')),'');
 if length(source_ref)>180 or length(des) not between 1 and 200 or (op in('income','expense') and (cat='' or length(cat)>140 or lower(cat) in('transfer','transfers','opening balance','reconciliation adjustment','rewards statement credit','rewards cash deposit','merchant refund','refund','debt payment','debt_payment') or cat ilike 'source movement%' or cat ilike 'exceptional%' or cat ilike '%reimbursement%')) then raise exception 'Use dedicated source, refund, rewards, repayment or reconciliation workflow';end if;
 if coalesce(p_req->>'note','') ilike '%__FINOVA_INSTALLMENT%' or coalesce(p_req->>'note','') ilike '%installment_payment:%' or coalesce(p_req->>'note','') ilike '%__INSTALLMENT_PAYMENT__%' or coalesce(p_req->>'note','') ilike '%[InstallmentPayment:%' then raise exception 'Use dedicated installment source receipt';end if;
 perform public.finova_manual_lock(u);
 keyv:=case when source_ref<>'' then 'source:'||source_ref else 'form:'||encode(sha256(convert_to(p_req::text,'UTF8')),'hex') end;
 select * into prior from public.finova_manual_ledger_receipts where id=p_id or (user_id=u and source_key=keyv) order by (id=p_id) desc limit 1;
 if found then if prior.user_id=u and prior.request=p_req then if exists(select 1 from public.finova_manual_ledger_members m join public.transactions t on t.id=m.transaction_id where m.receipt_id=prior.id and t.status='Rejected') then raise exception 'Original source occurrence already cancelled/rejected; no new posting';end if;return prior.result||jsonb_build_object('idempotent',true,'status',(select t.status from public.finova_manual_ledger_members m join public.transactions t on t.id=m.transaction_id where m.receipt_id=prior.id order by m.transaction_id limit 1));end if;raise exception 'Source reference or request already used for a different movement';end if;
 a:=public.finova_manual_account(u,aid,dt);
 statusv:=case when role_name='restricted' then 'Pending' else 'Approved' end;
 if op in('income','expense') then
  if op='income' and a.type='Credit' then raise exception 'Credit repayments are paired transfers, not income';end if;
  if exists(select 1 from public.transactions t where t.user_id=u and t."accountId"=aid and t.date=dt and t.amount=(case when op='expense' then -amt else amt end) and lower(trim(t.description))=lower(des) and coalesce(t.status,'Approved')<>'Rejected' and (source_ref='' or not exists(select 1 from public.finova_manual_ledger_members m where m.transaction_id=t.id))) then raise exception 'Matching existing original movement; review exact duplicate or source occurrence';end if;
  if op='expense' then lines:=public.finova_manual_lines(p_req,amt,u,role_name);end if;
  insert into public.transactions(user_id,date,description,amount,type,category,"accountId","budgetCategory",budget_category,subcategory,"transactionNature",transaction_nature,"expenseType",expense_type,status,note) values(u,dt,des,case when op='expense' then -amt else amt end,op,cat,aid,budget,budget,nullif(p_req->>'subcategory',''),p_req->>'transactionNature',p_req->>'transactionNature',p_req->>'expenseType',p_req->>'expenseType',statusv,p_req->>'note') returning id into txid;ids:=array[txid];
  if statusv='Approved' then perform public.finova_manual_delta(u,aid,case when op='expense' then -amt else amt end,dt);end if;
  if op='expense' then perform public.finova_manual_mirror(txid,u,lines,statusv);end if;
 else
  bid:=(p_req->>'to_account_id')::uuid;b:=public.finova_manual_account(u,bid,dt);fee:=public.finova_manual_exact(coalesce(p_req->>'fee','0'),true);
  if aid=bid or role_name<>'admin' then raise exception 'Distinct own accounts required';end if;
  inamt:=public.finova_manual_exact(coalesce(p_req->>'inbound_amount',p_req->>'amount'));
  if a.currency=b.currency and inamt<>amt then raise exception 'Same-currency principal must match exactly';end if;
  if a.currency<>b.currency and (source_ref='' or p_req->>'inbound_amount' is null) then raise exception 'Cross-currency transfer requires exact received principal and source reference, not estimated FX';end if;
  if op='transfer_reverse' then
   origid:=(p_req->>'reverses_id')::uuid;select * into orig from public.finova_manual_ledger_receipts where id=origid and user_id=u and operation in('transfer','repayment');
   if not found or exists(select 1 from public.finova_manual_ledger_receipts where reverses_id=origid) or exists(select 1 from public.finova_manual_ledger_transitions where receipt_id=origid and action='cancel') or aid::text<>orig.request->>'to_account_id' or bid::text<>orig.request->>'account_id' or amt<>coalesce(orig.request->>'inbound_amount',orig.request->>'amount')::numeric or inamt<>(orig.request->>'amount')::numeric or dt<(orig.request->>'date')::date or fee<>0 or source_ref='' then raise exception 'Exact prior transfer principal and independently confirmed reversal required';end if;
  else
   if a.type='Credit' or (op='repayment' and (b.type<>'Credit' or a.type not in('Checking','Savings','Cash') or b.balance>=0 or inamt> -b.balance)) or (op='transfer' and b.type='Credit') then raise exception 'Repayment requires bank-to-card and no unsupported excess; ordinary transfer excludes cards';end if;
  end if;
  if exists(select 1 from public.transactions t join public.transactions x on coalesce(x."transferGroupId",x.transfer_group_id)=coalesce(t."transferGroupId",t.transfer_group_id) where t.user_id=u and x.user_id=u and t."accountId"=aid and x."accountId"=bid and t.date=dt and x.date=dt and t.amount=-amt and x.amount=inamt and t.status='Approved' and x.status='Approved' and (source_ref='' or not exists(select 1 from public.finova_manual_ledger_members m where m.transaction_id=t.id))) then raise exception 'Matching historical transfer already exists';end if;
  grp:=gen_random_uuid();insert into public.transactions(user_id,date,description,amount,type,category,"accountId","transferGroupId",transfer_group_id,"transferRole",transfer_role,status,note) values(u,dt,des,-amt,'expense','Transfer',aid,grp,grp,'principal_out','principal_out','Approved',p_req->>'note') returning id into txid;
  insert into public.transactions(user_id,date,description,amount,type,category,"accountId","transferGroupId",transfer_group_id,"transferRole",transfer_role,status,note) values(u,dt,des,inamt,'income','Transfer',bid,grp,grp,'principal_in','principal_in','Approved',p_req->>'note') returning id into toid;ids:=array[txid,toid];
  if fee>0 then insert into public.transactions(user_id,date,description,amount,type,category,"accountId","transferGroupId",transfer_group_id,"transferRole",transfer_role,status,note) values(u,dt,'Transfer fee: '||des,-fee,'expense','Fee',aid,grp,grp,'fee','fee','Approved',p_req->>'note') returning id into feeid;ids:=array_append(ids,feeid);end if;
  perform public.finova_manual_delta(u,aid,-amt-fee,dt);perform public.finova_manual_delta(u,bid,inamt,dt);
 end if;
 result:=jsonb_build_object('status',statusv,'receipt_id',p_id,'transaction_id',txid,'transaction_ids',to_jsonb(ids),'transfer_group_id',grp,'financial_posting',statusv='Approved');
 insert into public.finova_manual_ledger_receipts(id,user_id,source_key,request,operation,reverses_id,mirror_snapshot,result) values(p_id,u,keyv,p_req,op,origid,(select coalesce(jsonb_agg(to_jsonb(z) order by z.id),'[]') from public.budget_shared_transactions z where source_transaction_id=any(ids) and contributor_user_id=u),result);
 insert into public.finova_manual_ledger_members select t.id,p_id,u,to_jsonb(t) from public.transactions t where t.id=any(ids);
 return result;
end$$;
create function public.finova_manual_linked(p_id uuid) returns boolean language plpgsql stable security definer set search_path='' as $$declare tbl text;hit boolean;begin
 foreach tbl in array array['rewards_tx_links','third_party_reimbursement_claims','reimbursement_payment_intents','typed_recovery_intents','original_refund_commits','recovered_recurring_bill_receipts','bnpl_lifecycle_events','exceptional_movement_evidence','exceptional_economic_recognition'] loop
 if to_regclass('public.'||tbl) is not null then execute format('select exists(select 1 from public.%I z where $1::text in(to_jsonb(z)->>''transaction_id'',to_jsonb(z)->>''source_transaction_id'',to_jsonb(z)->>''financial_transaction_id'',to_jsonb(z)->>''financial_tx_id'',to_jsonb(z)->>''purchase_id'',to_jsonb(z)->>''receipt_id''))',tbl) into hit using p_id;if hit then return true;end if;end if;
 end loop;return false;end$$;
revoke all on function public.finova_manual_linked(uuid) from public,anon,authenticated,service_role;
create function public.finova_manual_pending_review_access(p_actor uuid,p_owner uuid,p_lines jsonb) returns boolean language sql stable security definer set search_path='' as $$select public.finova_manual_actor(p_actor)='admin' and (p_actor=p_owner or (jsonb_array_length(p_lines)>0 and not exists(select 1 from jsonb_array_elements(p_lines) z where not exists(select 1 from public.budget_shares s where s.owner_user_id=p_actor and s.shared_with_user_id=p_owner and lower(trim(coalesce(s.category,''))) in('','all',lower(z->>'category'))))))$$;
create function public.read_my_manual_ledger_events() returns jsonb language plpgsql stable security definer set search_path='' as $$
declare u uuid:=auth.uid();v jsonb;begin
 if public.finova_manual_actor(u) is null then raise exception 'Approved user required';end if;
 select coalesce(jsonb_agg(jsonb_build_object('receipt_id',r.id,'operation',r.operation,'date',r.request->>'date','description',r.request->>'description','amount',r.request->>'amount','account_id',r.request->>'account_id','to_account_id',r.request->>'to_account_id','fee',r.request->>'fee','inbound_amount',r.request->>'inbound_amount','source_reference',r.request->>'source_reference','transaction_ids',r.result->'transaction_ids','status',(select t.status from public.transactions t join public.finova_manual_ledger_members m on m.transaction_id=t.id where m.receipt_id=r.id order by t.id limit 1),'reversed',exists(select 1 from public.finova_manual_ledger_receipts z where z.reverses_id=r.id),'current_rows',(select jsonb_agg(jsonb_build_object('id',t.id,'date',t.date,'amount',t.amount::text,'description',t.description,'status',t.status,'account_id',t."accountId",'category',t.category) order by t.id) from public.transactions t join public.finova_manual_ledger_members z on z.transaction_id=t.id where z.receipt_id=r.id),'audit_count',(select count(*) from public.finova_manual_ledger_transitions z where z.receipt_id=r.id)) order by r.created_at desc),'[]') into v from public.finova_manual_ledger_receipts r where r.user_id=u;
 return v;
end$$;
create function public.read_my_manual_pending_reviews() returns jsonb language plpgsql stable security definer set search_path='' as $$declare u uuid:=auth.uid();v jsonb:='[]';r record;lines jsonb;begin
 if public.finova_manual_actor(u)<>'admin' then raise exception 'Approved reviewer required';end if;
 for r in select e.user_id,e.id receipt_id,t.id transaction_id,t.date,t.description,t.amount,t.category,coalesce(t."budgetCategory",t.budget_category) budget_category,e.request||jsonb_build_object('note',t.note,'budgetCategory',coalesce(t."budgetCategory",t.budget_category)) request from public.finova_manual_ledger_receipts e join public.finova_manual_ledger_members m on m.receipt_id=e.id join public.transactions t on t.id=m.transaction_id where t.status='Pending' and e.operation='expense' and (e.user_id=u or exists(select 1 from public.budget_shares s where s.owner_user_id=u and s.shared_with_user_id=e.user_id)) loop
  if r.user_id<>u and not exists(select 1 from public.budget_shares where owner_user_id=u and shared_with_user_id=r.user_id) then continue;end if;
  begin lines:=public.finova_manual_lines(r.request,abs(r.amount),r.user_id,'restricted');exception when others then continue;end;
  if public.finova_manual_pending_review_access(u,r.user_id,lines) then v:=v||jsonb_build_array(jsonb_build_object('receipt_id',r.receipt_id,'transaction_id',r.transaction_id,'date',r.date,'description',r.description,'amount',r.amount::text,'budget_category',r.budget_category,'status','Pending'));end if;
 end loop;return v;
end$$;
create function public.apply_my_manual_ledger_transition(p_id uuid,p_transaction uuid,p_req jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid();role_name text:=public.finova_manual_actor(actor);act text:=p_req->>'action';r public.finova_manual_ledger_receipts%rowtype;m public.finova_manual_ledger_members%rowtype;oldtrans public.finova_manual_ledger_transitions%rowtype;t public.transactions%rowtype;x public.transactions%rowtype;dt date;amt numeric;newamt numeric;lines jsonb:='[]';beforev jsonb;afterv jsonb;expected jsonb;before_mirrors jsonb;after_mirrors jsonb;expected_mirrors jsonb;res jsonb;u uuid;cat text;des text;budget text;newstatus text;aid uuid;begin
 if role_name is null or p_id is null or p_transaction is null or act not in('cancel','approve','reject','edit') or p_req->'confirmed' is distinct from 'true'::jsonb then raise exception 'Approved actor, exact audited action and confirmation required';end if;
 select * into m from public.finova_manual_ledger_members where transaction_id=p_transaction;if not found then raise exception 'Existing historic/source-linked transaction is not a manual receipt; use its source-specific audited review';end if;
 select * into r from public.finova_manual_ledger_receipts where id=m.receipt_id;u:=r.user_id;
 if (act in('cancel','edit') and actor<>u) or (act in('approve','reject') and role_name<>'admin') then raise exception 'Manual ledger transition not authorized';end if;
 perform public.finova_manual_lock(u);
 select * into oldtrans from public.finova_manual_ledger_transitions where id=p_id;if found then if oldtrans.actor=actor and oldtrans.receipt_id=r.id and oldtrans.request=p_req then return oldtrans.result||jsonb_build_object('idempotent',true);end if;raise exception 'Transition request identifier conflict';end if;
 select coalesce(jsonb_agg(to_jsonb(ztx) order by ztx.id),'[]') into beforev from public.transactions ztx join public.finova_manual_ledger_members z on z.transaction_id=ztx.id where z.receipt_id=r.id;
 select after_rows,z.after_mirrors into expected,expected_mirrors from public.finova_manual_ledger_transitions z where receipt_id=r.id order by created_at desc,id desc limit 1;
 if not found then select coalesce(jsonb_agg(original_row order by transaction_id),'[]') into expected from public.finova_manual_ledger_members where receipt_id=r.id;expected_mirrors:=r.mirror_snapshot;end if;
 select coalesce(jsonb_agg(to_jsonb(k) order by k.id),'[]') into before_mirrors from public.budget_shared_transactions k join public.finova_manual_ledger_members z on z.transaction_id=k.source_transaction_id where z.receipt_id=r.id and k.contributor_user_id=u;
 if before_mirrors is distinct from expected_mirrors then raise exception 'Shared budget source mirror changed; exact scoped review required';end if;
 if beforev is distinct from expected then raise exception 'Manual original row or source membership changed; review required';end if;
 select * into strict t from public.transactions where id=p_transaction and user_id=u;
 if t.status='Rejected' or exists(select 1 from public.finova_manual_ledger_receipts where reverses_id=r.id) or r.reverses_id is not null then raise exception 'Already cancelled/reversed or linked reversal; source history preserved';end if;
 -- All source-linked claims are independent lifecycles. Existing source triggers also protect canonical history.
 for x in select t2.* from public.transactions t2 join public.finova_manual_ledger_members z on z.transaction_id=t2.id where z.receipt_id=r.id for update loop
  if coalesce(x."statementId",x.reconciliation_adjustment_id,x.historical_transfer_restoration_id,x.historical_false_transfer_reclassification_id) is not null or coalesce(x."recurringId",x.recurring_id) is not null then raise exception 'Source-linked or scheduled history requires its own audit';end if;
  if public.finova_manual_linked(x.id) then raise exception 'Linked specialized source requires its own audit';end if;
  perform public.finova_manual_source_window(x."accountId",x.date,u);
 end loop;
 if r.operation='expense' then lines:=public.finova_manual_lines(r.request||jsonb_build_object('note',t.note,'budgetCategory',coalesce(t."budgetCategory",t.budget_category)),abs(t.amount),u,public.finova_manual_actor(u));end if;
 if act in('approve','reject') then
  if r.operation<>'expense' or t.status<>'Pending' or not public.finova_manual_pending_review_access(actor,u,lines) then raise exception 'Pending expense and exact share-review authorization required';end if;
  if act='approve' then perform public.finova_manual_delta(u,t."accountId",t.amount,t.date);newstatus:='Approved';else newstatus:='Rejected';end if;
  insert into public.finova_manual_ledger_guard values(t.id,txid_current());update public.transactions set status=newstatus,rejection_reason=case when act='reject' then nullif(trim(p_req->>'reason'),'') else null end,updated_at=clock_timestamp() where id=t.id;
  perform public.finova_manual_mirror(t.id,u,lines,newstatus);
  delete from public.finova_manual_ledger_guard where transaction_id=t.id;
 elsif act='cancel' then
  if coalesce(length(trim(p_req->>'reason')),0)<3 then raise exception 'Cancellation of erroneous manual record needs reason; actual bank reversal is separate';end if;
  -- Entire group, never a single principal leg. Apply credits first so group reversal of same accounts is atomic.
  for x in select t2.* from public.transactions t2 join public.finova_manual_ledger_members z on z.transaction_id=t2.id where z.receipt_id=r.id order by t2.amount asc,t2.id loop
   if x.status='Approved' then perform public.finova_manual_delta(u,x."accountId",-x.amount,x.date);end if;
   insert into public.finova_manual_ledger_guard values(x.id,txid_current());update public.transactions set status='Rejected',rejection_reason='Erroneous record cancelled: '||trim(p_req->>'reason'),updated_at=clock_timestamp() where id=x.id;
   update public.budget_shared_transactions set status='Rejected' where source_transaction_id=x.id and contributor_user_id=u;delete from public.finova_manual_ledger_guard where transaction_id=x.id;
  end loop;newstatus:='Rejected';
 else
  if r.operation not in('income','expense') or t.status not in('Approved','Pending') or (t.status='Approved' and role_name<>'admin') or coalesce(length(trim(p_req->>'reason')),0)<3 then raise exception 'Edit only ordinary manual record with explicit correction reason; transfer group needs cancellation/reversal';end if;
  dt:=(p_req->>'date')::date;amt:=public.finova_manual_exact(p_req->>'amount');aid:=(p_req->>'account_id')::uuid;cat:=trim(coalesce(p_req->>'category',''));des:=trim(coalesce(p_req->>'description',''));budget:=nullif(trim(coalesce(p_req->>'budgetCategory','')),'');newamt:=case when t.type='expense' then -amt else amt end;
  if coalesce(p_req->>'note','') ilike '%__FINOVA_INSTALLMENT%' or coalesce(p_req->>'note','') ilike '%__INSTALLMENT_PAYMENT__%' or coalesce(p_req->>'note','') ilike '%[InstallmentPayment:%' or p_req->>'operation'<>r.operation or cat='' or des='' or lower(cat) in('transfer','transfers','opening balance','reconciliation adjustment','rewards statement credit','rewards cash deposit','merchant refund','refund','debt payment','debt_payment') or cat ilike 'source movement%' or cat ilike 'exceptional%' or cat ilike '%reimbursement%' then raise exception 'Unsafe or changed transaction type; use independent source workflow';end if;
  perform public.finova_manual_account(u,aid,dt);
  if t.type='expense' then lines:=public.finova_manual_lines(p_req,amt,u,role_name);else lines:='[]';if (select type from public.accounts where id=aid)='Credit' then raise exception 'Card repayment is a transfer';end if;end if;
  if exists(select 1 from public.transactions z where z.user_id=u and z.id<>t.id and z."accountId"=aid and z.date=dt and z.amount=newamt and lower(trim(z.description))=lower(des) and z.status<>'Rejected') then raise exception 'Matching existing movement; correction duplicate held';end if;
  if t.status='Approved' then if t."accountId"=aid then perform public.finova_manual_delta(u,aid,newamt-t.amount,dt);else perform public.finova_manual_delta(u,t."accountId",-t.amount,t.date);perform public.finova_manual_delta(u,aid,newamt,dt);end if;end if;
  insert into public.finova_manual_ledger_guard values(t.id,txid_current());update public.transactions set date=dt,description=des,amount=newamt,category=cat,"accountId"=aid,"budgetCategory"=budget,budget_category=budget,subcategory=nullif(p_req->>'subcategory',''),"transactionNature"=p_req->>'transactionNature',transaction_nature=p_req->>'transactionNature',"expenseType"=p_req->>'expenseType',expense_type=p_req->>'expenseType',note=p_req->>'note',updated_at=clock_timestamp() where id=t.id;
  perform public.finova_manual_mirror(t.id,u,lines,t.status);delete from public.finova_manual_ledger_guard where transaction_id=t.id;newstatus:=t.status;
 end if;
 select jsonb_agg(to_jsonb(t2) order by t2.id) into afterv from public.transactions t2 join public.finova_manual_ledger_members z on z.transaction_id=t2.id where z.receipt_id=r.id;
 res:=jsonb_build_object('status',newstatus,'receipt_id',r.id,'transaction_id',p_transaction,'action',act,'financial_posting',act='approve' or (act in('cancel','edit') and t.status='Approved'));
 select coalesce(jsonb_agg(to_jsonb(k) order by k.id),'[]') into after_mirrors from public.budget_shared_transactions k join public.finova_manual_ledger_members z on z.transaction_id=k.source_transaction_id where z.receipt_id=r.id and k.contributor_user_id=u;
 insert into public.finova_manual_ledger_transitions(id,user_id,receipt_id,actor,action,request,before_rows,after_rows,before_mirrors,after_mirrors,result) values(p_id,u,r.id,actor,act,p_req,beforev,afterv,before_mirrors,after_mirrors,res);return res;
end$$;
revoke all on function public.finova_manual_immutable(),public.finova_manual_guard_row(),public.finova_manual_actor(uuid),public.finova_manual_exact(text,boolean),public.finova_manual_source_window(uuid,date,uuid),public.finova_manual_account(uuid,uuid,date),public.finova_manual_delta(uuid,uuid,numeric,date),public.finova_manual_lines(jsonb,numeric,uuid,text),public.finova_manual_mirror(uuid,uuid,jsonb,text),public.finova_manual_lock(uuid),public.finova_manual_pending_review_access(uuid,uuid,jsonb),public.read_my_manual_ledger_events(),public.read_my_manual_pending_reviews(),public.create_my_manual_ledger_event(uuid,jsonb),public.apply_my_manual_ledger_transition(uuid,uuid,jsonb) from public,anon,authenticated,service_role;
grant execute on function public.read_my_manual_ledger_events(),public.read_my_manual_pending_reviews(),public.create_my_manual_ledger_event(uuid,jsonb),public.apply_my_manual_ledger_transition(uuid,uuid,jsonb) to authenticated;


-- 025 finova_dated_source_reconciliation
-- TEST ONLY. Verified source observations, exact owner confirmation and separate calendar-year opening anchor.
-- No arbitrary same-day plug, no opening transaction for an existing ledger, no historical rewrite.
create table public.finova_recon_source_reviews(id uuid primary key,user_id uuid not null references auth.users(id),account_id uuid not null references public.accounts(id),intake_actor uuid not null references auth.users(id),plan jsonb not null,projection jsonb not null,digest text not null,created_at timestamptz not null default clock_timestamp(),check(user_id<>intake_actor));
create table public.finova_recon_source_confirmations(id uuid primary key references public.finova_recon_source_reviews(id),reviewer_actor uuid not null references auth.users(id),digest text not null,reviewed_at timestamptz not null default clock_timestamp());
create table public.finova_recon_source_receipts(id uuid primary key references public.finova_recon_source_reviews(id),user_id uuid not null references auth.users(id),account_id uuid not null references public.accounts(id),mode text not null,source_sha text not null,source_ref_sha text not null,source_as_of date not null,source_value numeric not null,book_before numeric not null,delta numeric not null,classification text not null,disposition text not null check(disposition in('approved_observation','opening_held','verified_opening_anchor','no_change','posted_correction','posted_reversal')),opening_date date,transaction_id uuid unique,adjustment_id uuid unique,reverses_adjustment_id uuid unique,digest text not null,approved_at timestamptz not null default clock_timestamp());
create unique index finova_recon_verified_opening_once on public.finova_recon_source_receipts(user_id,account_id,opening_date) where disposition='verified_opening_anchor';
create unique index finova_recon_exact_correction_source_once on public.finova_recon_source_receipts(user_id,account_id,source_as_of,source_sha,source_ref_sha) where disposition in('posted_correction','posted_reversal');
create function public.deny_finova_recon_source_edit() returns trigger language plpgsql set search_path='' as $$begin raise exception 'Immutable reviewed reconciliation source history';end$$;
do $$declare t text;begin foreach t in array array['finova_recon_source_reviews','finova_recon_source_confirmations','finova_recon_source_receipts'] loop execute format('alter table public.%I enable row level security',t);execute format('revoke all on public.%I from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer',t);execute format('create trigger immutable_finova_recon_source before update or delete on public.%I for each row execute function public.deny_finova_recon_source_edit()',t);end loop;end$$;
create function public.finova_recon_exact(s text) returns numeric language plpgsql immutable set search_path='' as $$declare n numeric;begin if coalesce(s,'')!~'^-?(0|[1-9][0-9]{0,13})(\.[0-9]{1,4})?$' then raise exception 'Exact signed native amount to four decimal places required; no rounding';end if;n:=s::numeric;if n=0 and left(s,1)='-' then raise exception 'Signed zero is ambiguous';end if;return n;end$$;
create function public.finova_recon_hash(v jsonb) returns text language sql immutable set search_path='' as $$select encode(sha256(convert_to(v::text,'UTF8')),'hex')$$;
create function public.finova_recon_history_hash(u uuid,a uuid,d date) returns text language sql stable security definer set search_path='' as $$select public.finova_recon_hash(coalesce((select jsonb_agg(to_jsonb(t) order by t.id) from public.transactions t where t.user_id=u and t."accountId"=a and t.date<=d),'[]'::jsonb))$$;
create function public.finova_recon_fiscal_lock(u uuid,d date) returns boolean language plpgsql stable security definer set search_path='' as $$declare start_day int:=28;k text;v text;begin if to_regclass('public.settings') is not null then execute 'select coalesce(to_jsonb(s)->>''month_start_day'',to_jsonb(s)->>''monthStartDay'') from public.settings s where s.user_id=$1 limit 1' into v using u;if v~'^[1-9][0-9]?$' and v::int between 1 and 31 then start_day:=v::int;end if;end if;k:=to_char(case when extract(day from d)>=least(start_day,extract(day from date_trunc('month',d)+interval '1 month - 1 day')) then d else d-interval '1 month' end,'YYYY-MM');return exists(select 1 from public.period_locks where user_id=u and year_month in(to_char(d,'YYYY-MM'),k));end$$;
create function public.finova_recon_project(u uuid,p jsonb) returns jsonb language plpgsql stable security definer set search_path='' as $$declare a public.accounts%rowtype;adj public.reconciliation_adjustments%rowtype;oldtx public.transactions%rowtype;md text:=p->>'mode';cl text:=p->>'classification';meth text:=p->>'source_method';d date;op date;source_v numeric;pending_v numeric;delta_v numeric;after_activity boolean;pending_book boolean;blocked text:=null;current_today date:=timezone('Asia/Riyadh',clock_timestamp())::date;fp jsonb;hist_hash text;liab jsonb;mirrors jsonb;shares jsonb;cnt integer;credit_ok boolean:=true;pending_source_known boolean;book_has_activity boolean;begin
 if public.finova_manual_actor(u) is distinct from 'admin' or jsonb_typeof(p) is distinct from 'object' or p-array['mode','account_id','source_method','source_sha','source_ref_sha','source_as_of','source_value','currency','account_basis','pending_value','opening_date','opening_value','classification','reason','reverses_adjustment_id']<>'{}'::jsonb or coalesce(md,'') not in('historical_observation','opening_boundary','current_correction','current_reversal') or coalesce(meth,'') not in('issuer_statement','issuer_snapshot','owner_attested_source_snapshot') or coalesce(p->>'source_sha','')!~'^[a-f0-9]{64}$' or coalesce(p->>'source_ref_sha','')!~'^[a-f0-9]{64}$' or coalesce(p->>'source_as_of','')!~'^\d{4}-\d{2}-\d{2}$' or coalesce(length(trim(p->>'reason')),0) not between 3 and 200 then raise exception 'Approved owner and exact dated reviewed source, method and classification required';end if;
 d:=(p->>'source_as_of')::date;source_v:=public.finova_recon_exact(p->>'source_value');if d>current_today then raise exception 'Future source balance is not verified';end if;
 select * into a from public.accounts where id=(p->>'account_id')::uuid and user_id=u;if a.id is null or coalesce(a.type,'') not in('Checking','Savings','Cash','Credit') or coalesce(a.currency,'') not in('SAR','USD') or a.currency is distinct from p->>'currency' or nullif(trim(coalesce(a.owner,'')),'') is not null or a.balance is null or a.balance::text in('NaN','Infinity','-Infinity') then raise exception 'Personal exact native account required; broker/provider cash separate';end if;
 if a.type='Credit' then if p->>'account_basis' is distinct from 'posted_credit_liability' or source_v>0 or p->>'pending_value' is null then raise exception 'Signed posted liability and separately stated pending credit amount required';end if;pending_v:=public.finova_recon_exact(p->>'pending_value');if pending_v<0 then raise exception 'Pending credit amount must be positive or zero';end if;select count(*) into cnt from public.liabilities where user_id=u and account_id=a.id and type='Credit Card' and coalesce(status,'Active')='Active';credit_ok:=cnt=1 and exists(select 1 from public.liabilities where user_id=u and account_id=a.id and type='Credit Card' and coalesce(status,'Active')='Active' and amount=a.balance and nullif(trim(coalesce(owner,'')),'') is null);
 else if p->>'account_basis' is distinct from 'settled_native_cash' or source_v<0 or p->'pending_value' is distinct from 'null'::jsonb then raise exception 'Settled native cash balance only';end if;pending_v:=0;end if;
 if a.balance*10000<>trunc(a.balance*10000) then raise exception 'Stored native book precision unsupported; no rounding';end if;delta_v:=source_v-a.balance;
 select exists(select 1 from public.transactions where user_id=u and "accountId"=a.id and status is distinct from 'Rejected' and date>d),exists(select 1 from public.transactions where user_id=u and "accountId"=a.id and (status is null or lower(status::text) not in('approved','rejected'))),exists(select 1 from public.transactions where user_id=u and "accountId"=a.id and status is distinct from 'Rejected') into after_activity,pending_book,book_has_activity;
 hist_hash:=public.finova_recon_history_hash(u,a.id,d);
 select coalesce(jsonb_agg(to_jsonb(t) order by t.id),'[]') into liab from public.liabilities t where t.user_id=u and t.account_id=a.id;select coalesce(jsonb_agg(to_jsonb(t) order by to_jsonb(t)::text),'[]') into shares from public.account_shares t where t.account_id=a.id;select coalesce(jsonb_agg(to_jsonb(b) order by to_jsonb(b)::text),'[]') into mirrors from public.budget_shared_transactions b join public.transactions t on t.id=b.source_transaction_id where t.user_id=u and t."accountId"=a.id;
 if md='opening_boundary' then
  if coalesce(cl,'') not in('matched_calendar_boundary','held_source_variance') or p->>'opening_date' is null or p->>'opening_value' is null then raise exception 'Explicit calendar boundary and variance classification required';end if;op:=(p->>'opening_date')::date;if extract(month from d)<>12 or extract(day from d)<>31 or op<>d+1 or public.finova_recon_exact(p->>'opening_value')<>source_v then raise exception 'New calendar opening must equal exact December closing, no posting';end if;
  if op>current_today then blocked:='opening_date_not_reached';elsif after_activity then blocked:='post_cutoff_ledger_activity_requires_independent_replay';elsif pending_book or not credit_ok then blocked:='pending_book_or_credit_mirror_held';elsif delta_v<>0 then blocked:='source_closing_and_current_book_differ_no_plug';end if;
  if (after_activity or delta_v<>0) and cl is distinct from 'held_source_variance' then raise exception 'Unresolved source difference cannot be classified as matched';end if;
  if blocked is null and cl<>'matched_calendar_boundary' then blocked:='source_variance_not_cleared';end if;
 elsif md='historical_observation' then
  if cl is distinct from 'observation_only' then raise exception 'Historical source observation never changes current book';end if;delta_v:=0;
 else
  if d<>current_today then raise exception 'Current correction requires same-day actual source; historical or future cash remains observation only';end if;
  if md='current_correction' and cl is distinct from 'verified_source_difference_neutral' or md='current_reversal' and cl is distinct from 'verified_source_reversal_neutral' then raise exception 'Explicit source-neutral variance classification required; known economic transactions use their own ledger route';end if;
  if meth='owner_attested_source_snapshot' then raise exception 'Owner attestation alone is observation-only; independently reviewed issuer source required for monetary correction';end if;
  if pending_book or pending_v<>0 or not credit_ok or after_activity then raise exception 'Pending amounts, later ledger activity or exact credit mirror unresolved';end if;
  if public.finova_recon_fiscal_lock(u,d) then raise exception 'Current reconciliation date is locked';end if;
  perform public.finova_manual_source_window(a.id,d,u);
  if md='current_reversal' then select * into adj from public.reconciliation_adjustments where id=(p->>'reverses_adjustment_id')::uuid and user_id=u and entity_type='account' and account_id=a.id and entity_id=a.id and mechanism in('reconcile_balance','opening_balance') and status='applied' and reversed_by_adjustment_id is null;if adj.id is null or adj.delta=0 or adj.delta is distinct from -delta_v or adj.currency is distinct from a.currency then raise exception 'Exact current source must support the inverse of the original adjustment';end if;select * into oldtx from public.transactions where id=adj.generated_transaction_id and user_id=u and "accountId"=a.id and amount=adj.delta and status='Approved' and lower(trim(category)) in('reconciliation adjustment','opening balance');if oldtx.id is null then raise exception 'Original adjustment transaction identity unavailable';end if;
  end if;
 end if;
 if md<>'opening_boundary' and (p->'opening_date' is distinct from 'null'::jsonb or p->'opening_value' is distinct from 'null'::jsonb) then raise exception 'Unexpected opening values';end if;
 if md<>'current_reversal' and p->'reverses_adjustment_id' is distinct from 'null'::jsonb then raise exception 'Unexpected reversal link';end if;
 fp:=jsonb_build_object('account_hash',public.finova_recon_hash(to_jsonb(a)),'history_hash',hist_hash,'all_account_book_hash',public.finova_recon_hash(coalesce((select jsonb_agg(to_jsonb(t) order by id) from public.transactions t where t.user_id=u and t."accountId"=a.id),'[]')),'liabilities_hash',public.finova_recon_hash(liab),'shares_hash',public.finova_recon_hash(shares),'mirrors_hash',public.finova_recon_hash(mirrors),'period_locks_hash',public.finova_recon_hash(coalesce((select jsonb_agg(to_jsonb(t) order by to_jsonb(t)::text) from public.period_locks t where t.user_id=u),'[]')),'original_adjustment_hash',case when adj.id is not null then public.finova_recon_hash(to_jsonb(adj)) else null end,'original_transaction_hash',case when oldtx.id is not null then public.finova_recon_hash(to_jsonb(oldtx)) else null end);
 return jsonb_build_object('mode',md,'account_id',a.id,'currency',a.currency,'account_type',a.type,'source_as_of',d,'source_method',meth,'source_value',source_v::text,'book_value',case when md='historical_observation' then null else a.balance::text end,'delta',case when md='historical_observation' or md='opening_boundary' and after_activity then null else delta_v::text end,'pending_value',pending_v::text,'opening_date',op,'classification',cl,'blocked_reason',blocked,'later_ledger_activity',after_activity,'historical_completeness_claimed',false,'financial_posting',false,'canonical_opening_possible',md='opening_boundary' and blocked is null,'source_observation_only',md='historical_observation' or md='opening_boundary','fingerprint',fp);
end$$;
create function public.retain_finova_recon_source(p_id uuid,p_user uuid,p_plan jsonb,p_independent_sha text) returns text language plpgsql security definer set search_path='' as $$declare actor uuid:=auth.uid();p jsonb;dg text;begin if actor is null or actor=p_user or p_plan->>'source_sha' is distinct from p_independent_sha then raise exception 'Independent original source hash attestation required';end if;p:=public.finova_recon_project(p_user,p_plan);dg:=public.finova_recon_hash(jsonb_build_array(p_user,p_plan,p));insert into public.finova_recon_source_reviews(id,user_id,account_id,intake_actor,plan,projection,digest) values(p_id,p_user,(p->>'account_id')::uuid,actor,p_plan,p,dg) on conflict(id) do nothing;if not exists(select 1 from public.finova_recon_source_reviews where id=p_id and user_id=p_user and intake_actor=actor and digest=dg) then raise exception 'Source review identity collision';end if;return dg;end$$;
create function public.confirm_finova_recon_source(p_id uuid,p_digest text,p_independent_sha text) returns void language plpgsql security definer set search_path='' as $$declare r public.finova_recon_source_reviews%rowtype;actor uuid:=auth.uid();begin select * into r from public.finova_recon_source_reviews where id=p_id;if r.id is null or actor is null or actor in(r.user_id,r.intake_actor) or r.digest is distinct from p_digest or r.plan->>'source_sha' is distinct from p_independent_sha then raise exception 'Distinct independent reviewer and source hash required';end if;if public.finova_recon_project(r.user_id,r.plan) is distinct from r.projection then raise exception 'Source or book version changed';end if;insert into public.finova_recon_source_confirmations(id,reviewer_actor,digest) values(r.id,actor,r.digest) on conflict(id) do nothing;if not exists(select 1 from public.finova_recon_source_confirmations where id=r.id and reviewer_actor=actor and digest=r.digest) then raise exception 'Source reviewer identity collision';end if;end$$;
create function public.approve_my_finova_recon_source(p_id uuid,p_digest text,p_confirm boolean) returns jsonb language plpgsql security definer set search_path='' as $$declare u uuid:=auth.uid();r public.finova_recon_source_reviews%rowtype;p jsonb;a public.accounts%rowtype;existing public.finova_recon_source_receipts%rowtype;qdate date;md text;disposition text;target numeric;before_v numeric;delta_v numeric;adjust_id uuid;tx_id uuid;old_adj uuid;mechanism text;tx_type text;note_ text;reason_ text;old_date date;begin
 if public.finova_manual_actor(u) is distinct from 'admin' or p_confirm is distinct from true then raise exception 'Explicit approved owner source confirmation required';end if;
 select * into r from public.finova_recon_source_reviews where id=p_id and user_id=u;if r.id is null or r.digest is distinct from p_digest or not exists(select 1 from public.finova_recon_source_confirmations c where c.id=r.id and c.digest=r.digest and c.reviewer_actor not in(r.user_id,r.intake_actor)) then raise exception 'Independent reviewed source required';end if;
 perform pg_advisory_xact_lock(hashtextextended('dated-source-reconciliation:'||r.account_id::text,0));select * into existing from public.finova_recon_source_receipts where id=r.id;if existing.id is not null then return jsonb_build_object('status',existing.disposition,'already_retained',true,'financial_posting',existing.transaction_id is not null,'adjustment_id',existing.adjustment_id,'transaction_id',existing.transaction_id);end if;
 -- Same owner/account current book, all pending transactions, share/mirror and audit versions are sealed by current confirmation.
 select * into a from public.accounts where id=r.account_id and user_id=u for update;if a.id is null then raise exception 'Account unavailable';end if;
 lock table public.transactions,public.liabilities,public.period_locks,public.account_shares,public.budget_shared_transactions,public.reconciliation_adjustments in share row exclusive mode;
 p:=public.finova_recon_project(u,r.plan);if p is distinct from r.projection then raise exception 'Reviewed source or book version stale; review again';end if;
 md:=p->>'mode';qdate:=(p->>'source_as_of')::date;target:=public.finova_recon_exact(p->>'source_value');before_v:=a.balance;delta_v:=case when md='historical_observation' or md='opening_boundary' and p->>'delta' is null then 0 else (p->>'delta')::numeric end;reason_:=trim(r.plan->>'reason');
 if md='historical_observation' then disposition:='approved_observation';
 elsif md='opening_boundary' then disposition:=case when p->>'blocked_reason' is null then 'verified_opening_anchor' else 'opening_held' end;
 elsif delta_v=0 then disposition:='no_change';
 else disposition:=case when md='current_reversal' then 'posted_reversal' else 'posted_correction' end;tx_id:=gen_random_uuid();adjust_id:=gen_random_uuid();if md='current_reversal' then old_adj:=(r.plan->>'reverses_adjustment_id')::uuid;end if;
 end if;
 insert into public.finova_recon_source_receipts(id,user_id,account_id,mode,source_sha,source_ref_sha,source_as_of,source_value,book_before,delta,classification,disposition,opening_date,transaction_id,adjustment_id,reverses_adjustment_id,digest) values(r.id,u,a.id,md,r.plan->>'source_sha',r.plan->>'source_ref_sha',qdate,target,before_v,delta_v,r.plan->>'classification',disposition,nullif(p->>'opening_date','')::date,tx_id,adjust_id,old_adj,r.digest);
 if tx_id is not null then
  if target-before_v<>delta_v or qdate<>timezone('Asia/Riyadh',clock_timestamp())::date then raise exception 'Exact current source delta changed';end if;mechanism:=case when old_adj is null then 'reconcile_balance' else 'reverse_adjustment' end;tx_type:=case when delta_v>0 then 'income' else 'expense' end;note_:='reconciliation:reviewed_source:'||r.id::text;
  insert into public.reconciliation_adjustments(id,user_id,mechanism,entity_type,entity_id,account_id,effective_date,currency,before_value,actual_value,delta,reason,idempotency_key,status,reverses_adjustment_id,generated_transaction_id,metadata) values(adjust_id,u,mechanism,'account',a.id,a.id,qdate,a.currency,before_v,target,delta_v,reason_,'reviewed-source-recon:'||r.id::text,'applied',old_adj,tx_id,jsonb_build_object('source_review_id',r.id,'source_sha',r.plan->>'source_sha','variance_classification',r.plan->>'classification','source_as_of',qdate,'earned_income',false,'personal_expense',false));
  insert into public.transactions(id,user_id,date,description,amount,category,type,"accountId",status,note,reconciliation_adjustment_id,updated_at) values(tx_id,u,qdate,left('Reconciliation Adjustment: '||reason_,200),delta_v,'Reconciliation Adjustment',tx_type,a.id,'Approved',note_,adjust_id,clock_timestamp());
  perform public.finova_manual_delta(u,a.id,delta_v,qdate);
  if not exists(select 1 from public.accounts where id=a.id and user_id=u and balance=target) or exists(select 1 from public.budget_shared_transactions where source_transaction_id=tx_id) or (a.type='Credit' and not exists(select 1 from public.liabilities where user_id=u and account_id=a.id and type='Credit Card' and coalesce(status,'Active')='Active' and amount=target)) then raise exception 'Exact native account/credit readback or neutral budget invariant failed';end if;
  if old_adj is not null then update public.reconciliation_adjustments set status='reversed',reversed_by_adjustment_id=adjust_id where id=old_adj and user_id=u and status='applied' and reversed_by_adjustment_id is null;if not found then raise exception 'Original adjustment changed';end if;end if;
  insert into public.reconciliation_audit_events(user_id,kind,mechanism,entity_type,entity_id,effective_date,before_value,after_value,delta,currency,reason,adjustment_id,summary,metadata) values(u,case when old_adj is null then 'adjustment' else 'reversal' end,mechanism,'account',a.id::text,qdate,before_v,target,delta_v,a.currency,reason_,adjust_id,'Reviewed exact source-neutral cash correction; no income or expense',jsonb_build_object('source_review_id',r.id,'source_sha',r.plan->>'source_sha','reversesAdjustmentId',old_adj));
 end if;
 return jsonb_build_object('status',disposition,'already_retained',false,'financial_posting',tx_id is not null,'transaction_id',tx_id,'adjustment_id',adjust_id,'opening_date',p->>'opening_date','blocked_reason',p->>'blocked_reason');
end$$;
create function public.guard_finova_recon_transaction() returns trigger language plpgsql security invoker set search_path='' as $$declare rr public.finova_recon_source_receipts%rowtype;protected boolean;begin
 if current_user in('authenticated','anon','service_role') then if (tg_op<>'INSERT' and (lower(trim(coalesce(old.category,''))) in('reconciliation adjustment','opening balance') or old.reconciliation_adjustment_id is not null)) or (tg_op<>'DELETE' and (lower(trim(coalesce(new.category,''))) in('reconciliation adjustment','opening balance') or new.reconciliation_adjustment_id is not null)) then raise exception 'Reviewed reconciliation ledger cannot be directly mutated';end if;if tg_op='DELETE' then return old;else return new;end if;end if;
 if tg_op<>'INSERT' then if exists(select 1 from public.finova_recon_source_receipts z where z.transaction_id=old.id) then raise exception 'Reviewed correction transaction is immutable; use independent verified reversal';end if;end if;
 if tg_op='DELETE' then return old;end if;
 protected:=lower(trim(coalesce(new.category,''))) in('reconciliation adjustment','opening balance') or new.reconciliation_adjustment_id is not null;
 -- Dedicated historical restoration/reclassification has its own existing source guards; do not rewrite those lifecycles.
 if new.historical_transfer_restoration_id is not null or new.historical_false_transfer_reclassification_id is not null then return new;end if;
 if tg_op='UPDATE' and not (lower(trim(coalesce(old.category,''))) in('reconciliation adjustment','opening balance') or old.reconciliation_adjustment_id is not null) and protected then raise exception 'Reviewed reconciliation source is required for a reserved category';end if;
 if tg_op='INSERT' and protected then select * into rr from public.finova_recon_source_receipts z where z.transaction_id=new.id and z.disposition in('posted_correction','posted_reversal');if rr.id is null or new.user_id is distinct from rr.user_id or new."accountId" is distinct from rr.account_id or new.date is distinct from rr.source_as_of or new.amount is distinct from rr.delta or new.status is distinct from 'Approved' or new.category is distinct from 'Reconciliation Adjustment' or new.reconciliation_adjustment_id is distinct from rr.adjustment_id then raise exception 'Exact independently reviewed reconciliation receipt required';end if;end if;
 return new;end$$;
create trigger guard_finova_recon_transaction before insert or update or delete on public.transactions for each row execute function public.guard_finova_recon_transaction();
create function public.guard_finova_recon_adjustment() returns trigger language plpgsql security definer set search_path='' as $$declare rr public.finova_recon_source_receipts%rowtype;begin
 if tg_op='DELETE' then if old.entity_type='account' and old.mechanism in('reconcile_balance','opening_balance','reverse_adjustment') then raise exception 'Account reconciliation adjustment history cannot be deleted';end if;return old;end if;
 if tg_op='INSERT' and new.entity_type='account' and new.mechanism in('reconcile_balance','opening_balance','reverse_adjustment') then select * into rr from public.finova_recon_source_receipts z where z.adjustment_id=new.id and z.disposition in('posted_correction','posted_reversal');if rr.id is null or new.user_id is distinct from rr.user_id or new.entity_id is distinct from rr.account_id or new.account_id is distinct from rr.account_id or new.effective_date is distinct from rr.source_as_of or new.before_value is distinct from rr.book_before or new.actual_value is distinct from rr.source_value or new.delta is distinct from rr.delta or new.generated_transaction_id is distinct from rr.transaction_id or new.reverses_adjustment_id is distinct from rr.reverses_adjustment_id or new.status<>'applied' then raise exception 'Exact independently reviewed reconciliation adjustment required';end if;
 elsif tg_op='UPDATE' and old.entity_type='account' and old.mechanism in('reconcile_balance','opening_balance','reverse_adjustment') and to_jsonb(new) is distinct from to_jsonb(old) then if new.status is distinct from 'reversed' or not exists(select 1 from public.finova_recon_source_receipts where reverses_adjustment_id=old.id and adjustment_id=new.reversed_by_adjustment_id and disposition='posted_reversal') or to_jsonb(new)-array['status','reversed_by_adjustment_id'] is distinct from to_jsonb(old)-array['status','reversed_by_adjustment_id'] then raise exception 'Reviewed source adjustment history immutable except exact independently reviewed reversal';end if;end if;return new;end$$;
create trigger guard_finova_recon_adjustment before insert or update or delete on public.reconciliation_adjustments for each row execute function public.guard_finova_recon_adjustment();
create function public.read_my_finova_recon_sources() returns jsonb language plpgsql stable security definer set search_path='' as $$declare u uuid:=auth.uid();r record;rec public.finova_recon_source_receipts%rowtype;cur jsonb;state text;out jsonb:='[]';history_changed boolean;begin if public.finova_manual_actor(u) is distinct from 'admin' then return out;end if;
 for r in select x.* from public.finova_recon_source_reviews x join public.finova_recon_source_confirmations c on c.id=x.id and c.digest=x.digest where x.user_id=u order by x.created_at desc loop
  select * into rec from public.finova_recon_source_receipts where id=r.id;cur:=r.projection;history_changed:=false;
  if rec.id is null then begin cur:=public.finova_recon_project(u,r.plan);state:=case when cur is distinct from r.projection then 'stale_held' else 'awaiting_owner_confirmation' end;exception when others then state:='stale_held';end;
  else state:=rec.disposition;if rec.disposition='verified_opening_anchor' then history_changed:=public.finova_recon_history_hash(u,r.account_id,rec.source_as_of) is distinct from r.projection->'fingerprint'->>'history_hash';elsif rec.transaction_id is not null then if exists(select 1 from public.reconciliation_adjustments a where a.id=rec.adjustment_id and a.status='reversed') then state:='posted_correction_reversed';end if;end if;
  end if;
  out:=out||jsonb_build_array((r.projection-'fingerprint')||jsonb_build_object('review_id',r.id,'digest',r.digest,'state',state,'history_changed_since_opening',history_changed,'financial_posting',rec.transaction_id is not null,'transaction_id',rec.transaction_id,'adjustment_id',rec.adjustment_id,'opening_anchor_verified',state='verified_opening_anchor','actual_opening_value',case when state='verified_opening_anchor' then rec.source_value::text else null end,'raw_source_stored',false));
 end loop;return out;end$$;
-- Retire unsafe direct legacy cash RPCs; source-authorized atomic path above is the only account cash correction/reversal entry. Non-cash and manual dated transaction lifecycles are independent.
revoke all on function public.apply_reconciliation_adjustment(text,uuid,numeric,text,text,date,text,text) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
revoke all on function public.reverse_reconciliation_adjustment(uuid,text) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
do $$declare f text;begin foreach f in array array['deny_finova_recon_source_edit()','finova_recon_exact(text)','finova_recon_hash(jsonb)','finova_recon_history_hash(uuid,uuid,date)','finova_recon_fiscal_lock(uuid,date)','finova_recon_project(uuid,jsonb)','retain_finova_recon_source(uuid,uuid,jsonb,text)','confirm_finova_recon_source(uuid,text,text)','approve_my_finova_recon_source(uuid,text,boolean)','guard_finova_recon_transaction()','guard_finova_recon_adjustment()','read_my_finova_recon_sources()'] loop execute format('revoke all on function public.%s from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer',f);end loop;end$$;
grant execute on function public.retain_finova_recon_source(uuid,uuid,jsonb,text) to finova_source_custodian;grant execute on function public.confirm_finova_recon_source(uuid,text,text) to finova_source_reviewer;grant execute on function public.approve_my_finova_recon_source(uuid,text,boolean),public.read_my_finova_recon_sources() to authenticated;


-- 026 finova_reviewed_market_order_journal
-- TEST ONLY. Independent source journal, NOT a broker order API or financial writer.
-- All confirmed source executions without a separately safe financial posting remain held.
create table public.finova_market_order_reviews(
 id uuid primary key,user_id uuid not null references auth.users(id),account_id uuid not null references public.accounts(id),
 portfolio_id uuid not null references public.investment_portfolios(id),custodian uuid not null references auth.users(id),
 manifest jsonb not null,projection jsonb not null,digest text not null unique,
 created_at timestamptz not null default clock_timestamp(),check(user_id<>custodian));
create table public.finova_market_order_confirmations(
 review_id uuid primary key references public.finova_market_order_reviews(id),reviewer uuid not null references auth.users(id),digest text not null);
create table public.finova_market_order_commits(
 review_id uuid primary key references public.finova_market_order_confirmations(review_id),
 user_id uuid not null references auth.users(id),account_id uuid not null references public.accounts(id),
 provider text not null,order_ref text not null,prior_review uuid unique references public.finova_market_order_commits(review_id),
 revision integer not null,unique(user_id,account_id,provider,order_ref,revision));
create table public.finova_market_order_occurrences(
 review_id uuid not null references public.finova_market_order_commits(review_id),user_id uuid not null references auth.users(id),provider text not null,
 event_ref text not null,document_sha text not null,ordinal int not null,source_hash text not null,
 event jsonb not null,primary key(user_id,provider,event_ref),unique(user_id,document_sha,ordinal),unique(user_id,source_hash));
create table public.finova_market_order_book_observations(
 review_id uuid not null references public.finova_market_order_commits(review_id),book_id uuid primary key references public.investment_transactions(id),
 event_ref text not null,original_book jsonb not null);
create function public.finova_market_order_immutable() returns trigger language plpgsql set search_path='' as $$begin raise exception 'Immutable reviewed market order source journal';end$$;
do $$declare n text;begin foreach n in array array['reviews','confirmations','commits','occurrences','book_observations'] loop
 execute format('alter table public.finova_market_order_%I enable row level security',n);
 execute format('revoke all on public.finova_market_order_%I from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer',n);
 execute format('create trigger immutable_market_order before update or delete on public.finova_market_order_%I for each row execute function public.finova_market_order_immutable()',n);
 end loop;end$$;
create function public.finova_market_order_hash(v jsonb) returns text language sql immutable strict set search_path='' as $$select encode(sha256(convert_to(v::text,'UTF8')),'hex')$$;
create function public.finova_market_order_decimal(v text,signed boolean default false) returns numeric language plpgsql immutable set search_path='' as $$begin
 if v is null or v!~'^-?[0-9]{1,18}([.][0-9]{1,18})?$' or (not signed and left(v,1)='-') then raise exception 'Exact native decimal required';end if;return v::numeric;end$$;
create function public.finova_market_order_bytes(m jsonb,docs bytea[]) returns boolean language plpgsql immutable set search_path='' as $$declare f jsonb;i int:=0;seen text[]:='{}';begin
 if jsonb_typeof(m->'documents') is distinct from 'array' or jsonb_array_length(m->'documents') not between 1 and 20 or cardinality(docs) is distinct from jsonb_array_length(m->'documents') then return false;end if;
 for f in select value from jsonb_array_elements(m->'documents') loop i:=i+1;
 if coalesce(f->>'sha','')!~'^[a-f0-9]{64}$' or f->>'sha'=any(seen) or octet_length(docs[i]) not between 1 and 20000000 or encode(sha256(docs[i]),'hex') is distinct from f->>'sha' then return false;end if;
 seen:=array_append(seen,f->>'sha');end loop;return true;end$$;

-- Reciprocal exact physical-source conflict with fund domain, when installed.
-- Same owner, document digest and canonical numeric source row only. No amount/date inference.
create function public.finova_market_source_claimed_by_fund(u uuid,d text,o text) returns boolean language plpgsql stable security definer set search_path='' as $$
declare hit boolean;
begin
 if d is null or d!~'^[a-f0-9]{64}$' or o is null or o!~'^[1-9][0-9]{0,8}$' then return false;end if;
 if to_regclass('public.finova_fund_economic_members') is not null then
  execute 'select exists(select 1 from public.finova_fund_economic_members where user_id=$1 and source_occurrence=$2)' into hit using u,d||':'||o;if hit then return true;end if;
 end if;
 if to_regclass('public.finova_fund_source_commits') is not null and to_regclass('public.finova_fund_source_reviews') is not null then
  execute 'select exists(select 1 from public.finova_fund_source_commits c join public.finova_fund_source_reviews r on r.id=c.id cross join lateral jsonb_array_elements(r.manifest->''events'') e where c.user_id=$1 and e->>''document_sha''=$2 and e->>''ordinal''=$3)' into hit using u,d,o;if hit then return true;end if;
 end if;
 return false;
end$$;
revoke all on function public.finova_market_source_claimed_by_fund(uuid,text,text) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.finova_market_order_project(u uuid,a uuid,p uuid,m jsonb) returns jsonb language plpgsql stable security definer set search_path='' as $$
declare arow jsonb;prow jsonb;old public.finova_market_order_commits;prior jsonb;prj jsonb;ev jsonb;ty text;ref text;fill jsonb;settle jsonb;t jsonb;past jsonb;ts timestamptz;prevts timestamptz;
 i int:=0;oldcount int:=0;ordered numeric:=0;filled numeric:=0;qty numeric;price numeric;gross numeric;fee numeric;tax numeric;net numeric;cash numeric;fx numeric;res numeric;rev numeric;
 sourcecash numeric:=0;fees numeric:=0;taxes numeric:=0;reversed numeric:=0;reserved numeric:=0;reservation_seen boolean:=false;sign_ numeric;term text;status text;fxstate text;bookstate text;
 refs text[]:='{}';hashes text[]:='{}';ords text[]:='{}';bookids text[]:='{}';docs_hash text[]:='{}';fills jsonb:='{}';settlements jsonb:='{}';bookobs jsonb:='[]';outputev jsonb:='[]';native text:=m->>'native_currency';cashcur text;bookid_ uuid;book_total numeric;book_fees numeric;
begin
 if jsonb_typeof(m) is distinct from 'object' or coalesce(m->>'provider','')!~'^[A-Za-z0-9_.-]{1,80}$' or length(trim(coalesce(m->>'order_ref',''))) not between 1 and 120 or coalesce(m->>'symbol','')!~'^[A-Za-z0-9._-]{1,40}$'
 or coalesce(m->>'side','') not in('buy','sell') or coalesce(native,'') not in('SAR','USD') or jsonb_typeof(m->'events') is distinct from 'array' or jsonb_array_length(m->'events') not between 1 and 500
 then raise exception 'Exact market order source identity required';end if;
 select to_jsonb(x) into arow from public.accounts x where id=a and user_id=u and type='Investment' and nullif(trim(coalesce(owner,'')),'') is null;
 select to_jsonb(x) into prow from public.investment_portfolios x where id=p and user_id=u and account_id=a and currency=native and nullif(trim(coalesce(owner,'')),'') is null;
 if arow is null or prow is null or coalesce(arow->>'currency','') not in('SAR','USD') then raise exception 'Owned native investment scope required';end if;
 cashcur:=arow->>'currency';sign_:=case when m->>'side'='buy' then -1 else 1 end;
 select * into old from public.finova_market_order_commits where user_id=u and account_id=a and provider=m->>'provider' and order_ref=m->>'order_ref' order by revision desc limit 1;
 if old.review_id::text is distinct from m->>'prior_review' then raise exception 'Exact latest order journal predecessor required';end if;
 if old.review_id is not null then
  select manifest,projection into prior,prj from public.finova_market_order_reviews where id=old.review_id;
  if (prior->>'symbol') is distinct from m->>'symbol' or (prior->>'native_currency') is distinct from native or (prior->>'side') is distinct from m->>'side'
    or not exists(select 1 from public.finova_market_order_reviews where id=old.review_id and portfolio_id=p) then raise exception 'Original order scope immutable';end if;
  oldcount:=jsonb_array_length(prior->'events');if jsonb_array_length(m->'events')<=oldcount then raise exception 'Distinct appended source occurrence required';end if;
 end if;
 select array_agg(value->>'sha') into docs_hash from jsonb_array_elements(m->'documents');
 for ev in select value from jsonb_array_elements(m->'events') loop
 i:=i+1;ty:=ev->>'type';ref:=ev->>'event_ref';
 if coalesce(ref,'')!~'^[A-Za-z0-9_.:/-]{1,140}$' or ref=any(refs) or coalesce(ev->>'document_sha','')!~'^[a-f0-9]{64}$'
  or not coalesce((ev->>'document_sha')=any(docs_hash),false)
  or coalesce(ev->>'ordinal','')!~'^[1-9][0-9]{0,8}$' or coalesce(ev->>'page','')!~'^[1-9][0-9]{0,8}$' or ((ev->>'document_sha')||':'||(ev->>'ordinal'))=any(ords)
  or ev->>'source_hash' is distinct from public.finova_market_order_hash(jsonb_build_array(ev->>'document_sha',ev-'source_hash')) or ev->>'source_hash'=any(hashes)
  or coalesce(ev->>'observed_at','')!~'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(Z|[+-]\d{2}:\d{2})$' or coalesce(ev->>'economic_date','')!~'^\d{4}-\d{2}-\d{2}$'
 then raise exception 'Exact physical unique market order source occurrence/date required';end if;
 ts:=(ev->>'observed_at')::timestamptz;perform (ev->>'economic_date')::date;if prevts is not null and ts<prevts then raise exception 'Source occurrences not chronological';end if;prevts:=ts;
 refs:=array_append(refs,ref);ords:=array_append(ords,(ev->>'document_sha')||':'||(ev->>'ordinal'));hashes:=array_append(hashes,ev->>'source_hash');
 if i<=oldcount then
  if ev is distinct from prior->'events'->(i-1) then raise exception 'Original reviewed source prefix immutable';end if;
 else
  if public.finova_market_source_claimed_by_fund(u,ev->>'document_sha',ev->>'ordinal') then raise exception 'Physical source occurrence belongs to a fund source scope';end if;
  if exists(select 1 from public.finova_market_order_occurrences q where q.user_id=u and ((q.provider=m->>'provider' and q.event_ref=ref) or (q.document_sha=ev->>'document_sha' and q.ordinal=(ev->>'ordinal')::int) or q.source_hash=ev->>'source_hash')) then raise exception 'Source occurrence already reviewed';end if;
 end if;
 if i=1 and ty<>'opened' then raise exception 'Original order source required';end if;
 if ty='opened' then
  if i<>1 then raise exception 'Repeated order opening';end if;ordered:=public.finova_market_order_decimal(ev->>'quantity');if ordered<=0 then raise exception 'Positive order quantity required';end if;
  if ev->>'limit_price' is not null and public.finova_market_order_decimal(ev->>'limit_price')<=0 then raise exception 'Positive source limit price required';end if;
 elsif ty='amended' then
  if term is not null or filled>=ordered then raise exception 'Terminal order cannot be amended';end if;qty:=public.finova_market_order_decimal(ev->>'quantity');if qty<filled or qty<=0 then raise exception 'Amended quantity exceeds fill history';end if;ordered:=qty;
 elsif ty='fill' then
  if term is not null or filled>=ordered then raise exception 'Terminal order cannot receive execution';end if;
  qty:=public.finova_market_order_decimal(ev->>'quantity');price:=public.finova_market_order_decimal(ev->>'unit_price');gross:=public.finova_market_order_decimal(ev->>'gross');
  if qty<=0 or price<=0 or qty*price<>gross or filled+qty>ordered then raise exception 'Exact fill quantity/gross mismatch';end if;
  filled:=filled+qty;fills:=fills||jsonb_build_object(ref,ev);
 elsif ty in('cancelled','rejected','expired') then
  if term is not null or filled>=ordered or (ty='rejected' and filled>0) then raise exception 'Invalid terminal remainder disposition';end if;term:=ty;
 elsif ty in('reserved','released') then
  if ev->>'cash_currency' is distinct from cashcur then raise exception 'Reservation currency differs';end if;cash:=public.finova_market_order_decimal(ev->>'amount');if cash<=0 then raise exception 'Positive source reservation amount required';end if;
  if ty='reserved' then if term is not null or filled>=ordered then raise exception 'Terminal reservation not supported';end if;reserved:=reserved+cash;else if not reservation_seen or reserved<cash then raise exception 'Unproven or excessive reservation release';end if;reserved:=reserved-cash;end if;reservation_seen:=true;
 elsif ty='settled' then
  fill:=fills->(ev->>'fill_ref');
  if fill is null or exists(select 1 from jsonb_each(settlements) q where q.value->>'fill_ref'=ev->>'fill_ref') or ev->>'cash_currency' is distinct from cashcur then raise exception 'Unique original execution settlement required';end if;
  gross:=public.finova_market_order_decimal(fill->>'gross');fee:=public.finova_market_order_decimal(ev->>'fee');tax:=public.finova_market_order_decimal(ev->>'tax');net:=public.finova_market_order_decimal(ev->>'native_net');cash:=public.finova_market_order_decimal(ev->>'cash_signed',true);
  if net<>gross+fee+tax and sign_=-1 or net<>gross-fee-tax and sign_=1 or net<=0 or sign(cash)<>sign_ then raise exception 'Exact native settlement differs';end if;
  fxstate:='native_same_currency';bookstate:='financial_posting_held';
  if cashcur=native then
   if cash<>sign_*net or ev->>'fx_rate' is not null then raise exception 'Same currency settlement differs';end if;
  elsif ev->>'fx_rate' is null then fxstate:='fx_source_held';
  else
   fx:=public.finova_market_order_decimal(ev->>'fx_rate');res:=public.finova_market_order_decimal(coalesce(ev->>'fx_residual','0'),true);
   if fx<=0 or length(trim(coalesce(ev->>'fx_ref','')))<3 or (res<>0 and length(trim(coalesce(ev->>'fx_residual_reason','')))<3) or cash<>sign_*net*fx+res then raise exception 'Explicit FX or residual does not reconcile';end if;
   fxstate:='explicit_native_fx_exact';
  end if;
  if ev->>'book_id' is not null then
   bookid_:=(ev->>'book_id')::uuid;
   if cashcur<>native or bookid_::text=any(bookids) then raise exception 'Cross-currency or duplicate book observation held';end if;
   select to_jsonb(b) into t from public.investment_transactions b where id=bookid_ and user_id=u and account_id=a and portfolio_id=p;
   book_total:=case ev->>'book_total_basis' when 'gross' then gross when 'native_net' then net else null end;book_fees:=fee+tax;
   if t is null or book_total is null or t->>'symbol' is distinct from m->>'symbol' or t->>'type' is distinct from m->>'side'
    or t->>'currency' is distinct from native or (t->>'date')::date is distinct from (fill->>'economic_date')::date
    or (t->>'quantity')::numeric is distinct from (fill->>'quantity')::numeric or (t->>'price')::numeric is distinct from (fill->>'unit_price')::numeric
    or (t->>'total')::numeric is distinct from book_total or (t->>'fees')::numeric is distinct from book_fees
    or coalesce(ev->>'book_idempotency_key','')='' or t->>'idempotency_key' is distinct from ev->>'book_idempotency_key'
    or exists(select 1 from public.finova_market_order_book_observations b where b.book_id=bookid_ and (i>oldcount or b.event_ref<>ref or b.original_book is distinct from t))
    then raise exception 'Exact existing trade source/book preimage differs';end if;
   bookids:=array_append(bookids,bookid_::text);bookobs:=bookobs||jsonb_build_array(jsonb_build_object('book_id',bookid_,'event_ref',ref,'original_book',t));bookstate:='existing_native_book_identity_only';
  end if;
  settlements:=settlements||jsonb_build_object(ref,ev||jsonb_build_object('fx_state',fxstate,'book_state',bookstate,'reversed_cash','0'));
  sourcecash:=sourcecash+cash;fees:=fees+fee;taxes:=taxes+tax;
  outputev:=outputev||jsonb_build_array(ev||jsonb_build_object('fx_state',fxstate,'book_state',bookstate));continue;
 elsif ty='cash_reversal' then
  settle:=settlements->(ev->>'settlement_ref');if settle is null or ev->>'cash_currency' is distinct from cashcur then raise exception 'Original source settlement reversal required';end if;
  cash:=public.finova_market_order_decimal(ev->>'cash_signed',true);rev:=public.finova_market_order_decimal(settle->>'reversed_cash');
  if cash=0 or sign(cash)=sign((settle->>'cash_signed')::numeric) or rev+abs(cash)>abs((settle->>'cash_signed')::numeric) then raise exception 'Source reversal exceeds original cash occurrence';end if;
  settlements:=jsonb_set(settlements,array[ev->>'settlement_ref','reversed_cash'],to_jsonb((rev+abs(cash))::text));
  sourcecash:=sourcecash+cash;reversed:=reversed+abs(cash);
 else raise exception 'Unsupported order lifecycle occurrence';end if;
 outputev:=outputev||jsonb_build_array(ev);
 end loop;
 status:=case when term='rejected' then 'rejected' when term is not null and filled>0 then 'partially_filled_'||term when term is not null then term when filled=ordered then 'filled' when filled>0 then 'partially_filled' else 'pending' end;
 return jsonb_build_object('state','reviewed_market_order_source_journal','order_status',status,'ordered_quantity',ordered::text,'executed_quantity',filled::text,'remaining_quantity',case when term is null then (ordered-filled)::text else '0' end,
 'unexecuted_disposed_quantity',case when term is not null then (ordered-filled)::text else '0' end,'reservation_reported',reservation_seen,'observed_unreleased_reservation',case when reservation_seen then reserved::text else null end,'native_currency',native,'cash_currency',cashcur,
 'fill_count',(select count(*) from jsonb_each(fills)),'settlement_count',(select count(*) from jsonb_each(settlements)),'settled_source_cash_signed',sourcecash::text,'source_native_fees',fees::text,'source_native_tax',taxes::text,'source_cash_reversed',reversed::text,'book_observations',bookobs,'events',outputev,
 'financial_posting',false,'aggregate_roi_authority',false,'execution_posting_state','held_no_new_trade_or_cash','reversal_state',case when reversed>0 then 'cash_offset_source_only_execution_reversal_held' else 'no_cash_reversal_observed' end);
end$$;

create function public.retain_finova_market_order(p_id uuid,p_user uuid,p_account uuid,p_portfolio uuid,p_manifest jsonb,p_docs bytea[]) returns text
language plpgsql security definer set search_path='' as $$declare a uuid:=auth.uid();pr jsonb;d text;begin
 if a is null or a=p_user or p_id is null or not coalesce(public.finova_market_order_bytes(p_manifest,p_docs),false) then raise exception 'Independent original order source bytes required';end if;
 perform pg_advisory_xact_lock(hashtextextended(p_user::text,0));pr:=public.finova_market_order_project(p_user,p_account,p_portfolio,p_manifest);d:=public.finova_market_order_hash(jsonb_build_array(p_user,p_account,p_portfolio,p_manifest,pr));
 insert into public.finova_market_order_reviews values(p_id,p_user,p_account,p_portfolio,a,p_manifest,pr,d,clock_timestamp());return d;end$$;
create function public.confirm_finova_market_order(p_id uuid,p_digest text,p_docs bytea[]) returns void
language plpgsql security definer set search_path='' as $$declare r public.finova_market_order_reviews;a uuid:=auth.uid();begin
 select * into r from public.finova_market_order_reviews where id=p_id;
 if r.id is null or a is null or a in(r.user_id,r.custodian) or r.digest is distinct from p_digest or not coalesce(public.finova_market_order_bytes(r.manifest,p_docs),false) then raise exception 'Independent same-byte order source review required';end if;
 perform pg_advisory_xact_lock(hashtextextended(r.user_id::text,0));if public.finova_market_order_project(r.user_id,r.account_id,r.portfolio_id,r.manifest) is distinct from r.projection then raise exception 'Reviewed order source scope changed';end if;
 insert into public.finova_market_order_confirmations values(r.id,a,r.digest);end$$;
create function public.accept_my_finova_market_order(p_id uuid,p_digest text) returns jsonb
language plpgsql security definer set search_path='' as $$declare u uuid:=public.finova_ca_owner();r public.finova_market_order_reviews;c public.finova_market_order_commits;prev public.finova_market_order_commits;pr jsonb;ev jsonb;b jsonb;before_financial jsonb;old_count int:=0;i int:=0;begin
 perform pg_advisory_xact_lock(hashtextextended(u::text,0));
 select * into r from public.finova_market_order_reviews where id=p_id and user_id=u and digest=p_digest;
 if r.id is null or not exists(select 1 from public.finova_market_order_confirmations x where x.review_id=r.id and x.reviewer not in(u,r.custodian) and x.digest=r.digest) then raise exception 'Independently reviewed owner order scope required';end if;
 select * into c from public.finova_market_order_commits where review_id=r.id;if found then return jsonb_build_object('state','already_accepted_source_only','financial_posting',false);end if;
 perform 1 from public.accounts where id=r.account_id and user_id=u for update;perform 1 from public.investment_portfolios where id=r.portfolio_id and user_id=u for update;perform 1 from public.investment_transactions where user_id=u and account_id=r.account_id and portfolio_id=r.portfolio_id and symbol=r.manifest->>'symbol' order by id for update;
 before_financial:=public.finova_ca_state(u,r.portfolio_id,r.account_id,r.manifest->>'symbol');
 pr:=public.finova_market_order_project(u,r.account_id,r.portfolio_id,r.manifest);if pr is distinct from r.projection or public.finova_market_order_hash(jsonb_build_array(u,r.account_id,r.portfolio_id,r.manifest,pr)) is distinct from p_digest then raise exception 'Reviewed order journal source changed';end if;
 select * into prev from public.finova_market_order_commits where review_id=(r.manifest->>'prior_review')::uuid;
 if prev.review_id is not null then select jsonb_array_length(manifest->'events') into old_count from public.finova_market_order_reviews where id=prev.review_id;end if;
 insert into public.finova_market_order_commits values(r.id,u,r.account_id,r.manifest->>'provider',r.manifest->>'order_ref',prev.review_id,coalesce(prev.revision,0)+1);
 for ev in select value from jsonb_array_elements(r.manifest->'events') loop i:=i+1;if i>old_count then insert into public.finova_market_order_occurrences values(r.id,u,r.manifest->>'provider',ev->>'event_ref',ev->>'document_sha',(ev->>'ordinal')::int,ev->>'source_hash',ev);end if;end loop;
 for b in select value from jsonb_array_elements(pr->'book_observations') loop
  if not exists(select 1 from public.finova_market_order_book_observations x where x.book_id=(b->>'book_id')::uuid) then insert into public.finova_market_order_book_observations values(r.id,(b->>'book_id')::uuid,b->>'event_ref',b->'original_book');end if;
 end loop;
 if public.finova_ca_state(u,r.portfolio_id,r.account_id,r.manifest->>'symbol') is distinct from before_financial then raise exception 'Source journal changed financial rows; rollback';end if;return jsonb_build_object('state','accepted_source_journal_only','financial_posting',false);end$$;
create function public.read_my_finova_market_order_journal() returns jsonb language plpgsql stable security definer set search_path='' as $$
declare u uuid:=public.finova_ca_owner();r record;outv jsonb:='[]';stale boolean;begin
 for r in select x.*,c.revision from public.finova_market_order_reviews x join public.finova_market_order_confirmations f on f.review_id=x.id left join public.finova_market_order_commits c on c.review_id=x.id where x.user_id=u and (c.review_id is null or not exists(select 1 from public.finova_market_order_commits j where j.prior_review=c.review_id)) order by x.created_at,x.id loop
  stale:=exists(select 1 from jsonb_array_elements(r.projection->'book_observations') o where (select to_jsonb(t) from public.investment_transactions t where t.id=(o->>'book_id')::uuid) is distinct from o->'original_book');
  outv:=outv||jsonb_build_array(jsonb_build_object('id',r.id,'digest',r.digest,'symbol',r.manifest->>'symbol','provider',r.manifest->>'provider','order_ref',r.manifest->>'order_ref','side',r.manifest->>'side','review_state',case when r.revision is null and (select j.review_id::text from public.finova_market_order_commits j where j.user_id=u and j.account_id=r.account_id and j.provider=r.manifest->>'provider' and j.order_ref=r.manifest->>'order_ref' order by revision desc limit 1) is distinct from r.manifest->>'prior_review' then 'source_predecessor_held' when stale then 'dated_source_book_link_stale' when r.revision is null then 'independently_reviewed_pending_acceptance' else 'accepted_source_only' end,'revision',r.revision,'projection',r.projection-'book_observations','financial_posting',false));end loop;return outv;end$$;
revoke all on function public.finova_market_order_immutable(),public.finova_market_order_hash(jsonb),public.finova_market_order_decimal(text,boolean),public.finova_market_order_bytes(jsonb,bytea[]),public.finova_market_order_project(uuid,uuid,uuid,jsonb),public.retain_finova_market_order(uuid,uuid,uuid,uuid,jsonb,bytea[]),public.confirm_finova_market_order(uuid,text,bytea[]),public.accept_my_finova_market_order(uuid,text),public.read_my_finova_market_order_journal() from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.retain_finova_market_order(uuid,uuid,uuid,uuid,jsonb,bytea[]) to finova_source_custodian;
grant execute on function public.confirm_finova_market_order(uuid,text,bytea[]) to finova_source_reviewer;
grant execute on function public.accept_my_finova_market_order(uuid,text),public.read_my_finova_market_order_journal() to authenticated;


-- 027 finova_decision_simulator_sources
-- TEST ONLY. Read-only source authority for hypothetical listed-equity decisions.
-- No financial posting, alert setting, live order, market-data fetch or recommendations.
create table public.finova_decision_source_reviews(
 id uuid primary key,user_id uuid not null references auth.users(id),account_id uuid not null,portfolio_id uuid not null,
 holding_id uuid not null,custodian uuid not null references auth.users(id),
 manifest jsonb not null,source_book jsonb not null,digest text not null unique,created_at timestamptz not null default clock_timestamp(),check(user_id<>custodian));
create table public.finova_decision_source_confirmations(id uuid primary key references public.finova_decision_source_reviews(id),reviewer uuid not null references auth.users(id),digest text not null,created_at timestamptz not null default clock_timestamp());
alter table public.finova_decision_source_reviews enable row level security;
alter table public.finova_decision_source_confirmations enable row level security;
revoke all on public.finova_decision_source_reviews,public.finova_decision_source_confirmations from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create trigger finova_decision_source_reviews_immutable before update or delete on public.finova_decision_source_reviews for each row execute function public.finova_market_order_immutable();
create trigger finova_decision_source_confirmations_immutable before update or delete on public.finova_decision_source_confirmations for each row execute function public.finova_market_order_immutable();
create function public.finova_decision_time(v text) returns timestamptz language plpgsql immutable set search_path='' as $$
begin if coalesce(v,'')!~'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(Z|[+-]\d{2}:\d{2})$' then raise exception 'Exact source timestamp required';end if;return v::timestamptz;end$$;
create function public.finova_decision_doc(m jsonb,r jsonb) returns boolean language sql immutable set search_path='' as $$
select coalesce(jsonb_typeof(r)='object' and (r->>'document_sha')~'^[a-f0-9]{64}$' and (r->>'ordinal')~'^[1-9][0-9]{0,8}$' and (r->>'page')~'^[1-9][0-9]{0,8}$' and exists(select 1 from jsonb_array_elements(m->'documents') x where x->>'sha'=r->>'document_sha'),false)
$$;
create function public.finova_decision_book(u uuid,a uuid,p uuid,hid uuid,complete_lots boolean) returns jsonb language plpgsql stable security definer set search_path='' as $$
declare h jsonb;lots jsonb:='null'::jsonb;currency text;begin
 select to_jsonb(t),f.currency into h,currency from public.holdings t join public.investment_portfolios f on f.id=t.portfolio_id join public.accounts x on x.id=f.account_id
 where t.id=hid and t.user_id=u and f.id=p and f.user_id=u and x.id=a and x.user_id=u and x.type='Investment' and coalesce(f.owner,'')='' and coalesce(x.owner,'')='' and f.currency in('SAR','USD') and coalesce(t.holding_type,'') in('ticker','stock') and not exists(select 1 from public.account_shares s where s.account_id=x.id);
 if h is null then raise exception 'Private owned listed holding required';end if;
 if complete_lots then
  select coalesce(jsonb_agg(jsonb_build_object('id',t.id,'quantity',t.quantity_remaining::text,'unitBasis',t.cost_per_share::text,'acquisitionDate',t.acquisition_date,'rank',t.verified_acquisition_rank,'market',t.market,'nativeCurrency',t.book_currency,'sourceTransactionId',t.source_transaction_id) order by t.acquisition_date,t.verified_acquisition_rank nulls first,t.id),'[]') into lots from public.investment_cost_lots t where t.user_id=u and t.portfolio_id=p and t.symbol=h->>'symbol' and t.quantity_remaining>0;
  if exists(select 1 from public.investment_cost_lots t where t.user_id=u and t.portfolio_id=p and t.symbol=h->>'symbol' and t.quantity_remaining>0 group by t.acquisition_date having count(*)>1 and (count(t.verified_acquisition_rank)<>count(*) or count(distinct t.verified_acquisition_rank)<>count(*))) then raise exception 'Exact same-day lot ordering required';end if;
 end if;
 return jsonb_build_object('holding_id',hid,'symbol',h->>'symbol','quantity',h->>'quantity','average',h->>'avg_cost','currency',currency,'lots',lots);
end$$;
create function public.finova_decision_validate(u uuid,a uuid,p uuid,hid uuid,m jsonb) returns jsonb language plpgsql stable security definer set search_path='' as $$
declare book jsonb;holding jsonb:=m->'position';qt jsonb:=m->'quote';fund jsonb:=m->'fundamentals';fx jsonb:=m->'fx';scope_ jsonb:=m->'concentration';fee jsonb:=m->'fee_reference';at timestamptz;quoted timestamptz;observed timestamptz;fundat timestamptz;qty numeric;avg numeric;px numeric;sum_ numeric:=0;l jsonb;
begin
 if jsonb_typeof(m) is distinct from 'object' or m->>'basis_policy' is distinct from 'gross_native_wac_fifo' or coalesce(m->>'security_id','')='' or length(coalesce(m->>'security_id',''))>160 or coalesce(m->>'symbol','')='' or length(coalesce(m->>'symbol',''))>40
 or not public.finova_decision_doc(m,holding) or not public.finova_decision_doc(m,qt) or holding->>'document_sha'=qt->>'document_sha' or jsonb_typeof(m->'complete_lots') is distinct from 'boolean' then raise exception 'Independent exact position and quote document authority required';end if;
 book:=public.finova_decision_book(u,a,p,hid,(m->>'complete_lots')::boolean);
 qty:=public.finova_market_order_decimal(holding->>'quantity');avg:=public.finova_market_order_decimal(holding->>'average');px:=public.finova_market_order_decimal(qt->>'price');
 at:=public.finova_decision_time(holding->>'as_of');quoted:=public.finova_decision_time(qt->>'source_at');observed:=public.finova_decision_time(qt->>'observed_at');
 if qty<=0 or avg<=0 or px<=0 or m->>'symbol' is distinct from book->>'symbol' or m->>'currency' is distinct from book->>'currency' or qt->>'currency' is distinct from book->>'currency' or qty is distinct from (book->>'quantity')::numeric or avg is distinct from (book->>'average')::numeric or at>quoted or (at<quoted and holding->'confirmed_unchanged_through_quote' is distinct from 'true'::jsonb) or quoted>observed or observed>now()
 or qt->>'kind' is distinct from 'independently_verified_market_quote' or coalesce(qt->>'provider','')='' or length(qt->>'provider')>100 or coalesce(qt->>'session','') not in('regular','pre-market','post-market','closed') or jsonb_typeof(qt->'is_open') is distinct from 'boolean' or ((qt->>'is_open')::boolean and qt->>'session'='closed') then raise exception 'Exact native current position/quote time or session differs';end if;
 if m->>'quantity_step' is not null and public.finova_market_order_decimal(m->>'quantity_step')<=0 then raise exception 'Verified quantity step must be positive';end if;
 if (m->>'complete_lots')::boolean then
  if jsonb_typeof(m->'lots') is distinct from 'array' or m->'lots' is distinct from book->'lots' then raise exception 'Complete independently reviewed lot preimage differs';end if;
  for l in select value from jsonb_array_elements(m->'lots') loop
   if l->>'nativeCurrency' is distinct from book->>'currency' or l->>'sourceTransactionId' is null or not exists(select 1 from public.investment_transactions t where t.id=(l->>'sourceTransactionId')::uuid and t.user_id=u and t.account_id=a and t.portfolio_id=p and t.symbol=book->>'symbol' and t.currency=book->>'currency' and t.type='buy') or (l->>'acquisitionDate')::date>timezone('Asia/Riyadh',at)::date or public.finova_market_order_decimal(l->>'quantity')<=0 or public.finova_market_order_decimal(l->>'unitBasis')<0 then raise exception 'Exact owned native lot source required';end if;
   sum_:=sum_+public.finova_market_order_decimal(l->>'quantity');
  end loop;if sum_<>qty then raise exception 'Lot source quantity does not tie';end if;
 elsif m->'lots' is distinct from 'null'::jsonb then raise exception 'Unverified lots remain unavailable';end if;
 if coalesce(fund->>'status','') not in('reviewed_pass','reviewed_hold','missing') then raise exception 'Fundamentals evidence status required';end if;
 if fund->>'status'<>'missing' then
  fundat:=public.finova_decision_time(fund->>'as_of');
  if not public.finova_decision_doc(m,fund) or fundat>quoted or public.finova_decision_time(fund->>'valid_until')<fundat or length(trim(coalesce(fund->>'review_summary',''))) not between 3 and 500 then raise exception 'No-look-ahead independent fundamental review required';end if;
 end if;
 if scope_ is distinct from 'null'::jsonb then
  if not public.finova_decision_doc(m,scope_) or scope_->'complete_native_equities' is distinct from 'true'::jsonb or public.finova_decision_time(scope_->>'as_of')<>quoted or public.finova_market_order_decimal(scope_->>'equities_total')<>qty*px+public.finova_market_order_decimal(scope_->>'other_equities_value') then raise exception 'Exact same-cutoff complete native equities concentration source required';end if;
 end if;
 if fx is distinct from 'null'::jsonb then
  if not public.finova_decision_doc(m,fx) or book->>'currency'<>'USD' or fx->>'pair' is distinct from 'USD/SAR' or public.finova_decision_time(fx->>'as_of')>quoted or public.finova_market_order_decimal(fx->>'rate')<=0 then raise exception 'Exact dated reference FX only';end if;
 end if;
 if fee is distinct from 'null'::jsonb then
  if not public.finova_decision_doc(m,fee) or fee->>'currency' is distinct from book->>'currency' or public.finova_decision_time(fee->>'as_of')>quoted then raise exception 'Dated native fee reference required';end if;
  perform public.finova_market_order_decimal(fee->>'fee');perform public.finova_market_order_decimal(fee->>'tax');
 end if;
 return book;
end$$;
create function public.retain_finova_decision_source(p_id uuid,p_user uuid,p_account uuid,p_portfolio uuid,p_holding uuid,p_manifest jsonb,p_docs bytea[]) returns text language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid();book jsonb;dig text;begin
 if actor is null or actor=p_user or not public.finova_market_order_bytes(p_manifest,p_docs) then raise exception 'Independent exact source custody required';end if;
 book:=public.finova_decision_validate(p_user,p_account,p_portfolio,p_holding,p_manifest);
 dig:=public.finova_market_order_hash(jsonb_build_array(p_user,p_account,p_portfolio,p_holding,p_manifest,book));
 insert into public.finova_decision_source_reviews(id,user_id,account_id,portfolio_id,holding_id,custodian,manifest,source_book,digest) values(p_id,p_user,p_account,p_portfolio,p_holding,actor,p_manifest,book,dig);
 return dig;
end$$;
create function public.confirm_finova_decision_source(p_id uuid,p_digest text,p_docs bytea[]) returns void language plpgsql security definer set search_path='' as $$
declare r public.finova_decision_source_reviews;actor uuid:=auth.uid();begin
 select * into r from public.finova_decision_source_reviews where id=p_id;
 if not found or actor is null or actor in(r.custodian,r.user_id) or r.digest is distinct from p_digest or not public.finova_market_order_bytes(r.manifest,p_docs) then raise exception 'Independent same-byte decision source review required';end if;
 if public.finova_decision_validate(r.user_id,r.account_id,r.portfolio_id,r.holding_id,r.manifest) is distinct from r.source_book then raise exception 'Source position changed before review';end if;
 insert into public.finova_decision_source_confirmations(id,reviewer,digest) values(r.id,actor,r.digest);
end$$;
create function public.read_my_finova_decision_sources() returns jsonb language plpgsql stable security definer set search_path='' as $$
declare u uuid:=public.finova_ca_owner();r record;book jsonb;state_ text;outv jsonb:='[]';freshuntil timestamptz;
begin
 for r in select s.* from public.finova_decision_source_reviews s join public.finova_decision_source_confirmations c on c.id=s.id and c.digest=s.digest and c.reviewer not in(s.user_id,s.custodian) where s.user_id=u
 and exists(select 1 from public.accounts a join public.investment_portfolios p on p.account_id=a.id where a.id=s.account_id and a.user_id=u and p.id=s.portfolio_id and p.user_id=u and coalesce(a.owner,'')='' and coalesce(p.owner,'')='' and not exists(select 1 from public.account_shares z where z.account_id=a.id))
 order by s.created_at desc limit 100 loop
  begin book:=public.finova_decision_book(u,r.account_id,r.portfolio_id,r.holding_id,(r.manifest->>'complete_lots')::boolean);exception when others then book:=null;end;
  freshuntil:=least(public.finova_decision_time(r.manifest->'quote'->>'source_at'),public.finova_decision_time(r.manifest->'quote'->>'observed_at'))+interval '120 seconds';
  state_:=case when book is distinct from r.source_book then 'historical_only_book_changed' when (r.manifest->'quote'->>'is_open')::boolean and freshuntil>=now() and now()-public.finova_decision_time(r.manifest->'position'->>'as_of')<=interval '24 hours' then 'fresh_independently_reviewed_source' else 'historical_only_quote_stale_or_closed' end;
  outv:=outv||jsonb_build_array(jsonb_build_object('id',r.id,'account_id',r.account_id,'portfolio_id',r.portfolio_id,'holding_id',r.holding_id,'state',state_,'fresh_until',freshuntil,'server_at',now(),'manifest',r.manifest,'financial_posting',false,'alert_activation',false,'aggregate_roi_authority',false));
 end loop;return outv;
end$$;
revoke all on function public.finova_decision_time(text),public.finova_decision_doc(jsonb,jsonb),public.finova_decision_book(uuid,uuid,uuid,uuid,boolean),public.finova_decision_validate(uuid,uuid,uuid,uuid,jsonb),public.retain_finova_decision_source(uuid,uuid,uuid,uuid,uuid,jsonb,bytea[]),public.confirm_finova_decision_source(uuid,text,bytea[]),public.read_my_finova_decision_sources() from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.retain_finova_decision_source(uuid,uuid,uuid,uuid,uuid,jsonb,bytea[]) to finova_source_custodian;
grant execute on function public.confirm_finova_decision_source(uuid,text,bytea[]) to finova_source_reviewer;
grant execute on function public.read_my_finova_decision_sources() to authenticated;


-- 028 finova_decision_replay_sources
-- TEST ONLY. Independently retained, reviewed historical sample series. No trade or alert mutation.
create table public.finova_decision_replay_reviews(id uuid primary key,source_id uuid not null references public.finova_decision_source_reviews(id),user_id uuid not null,custodian uuid not null,manifest jsonb not null,digest text not null unique);
create table public.finova_decision_replay_confirmations(id uuid primary key references public.finova_decision_replay_reviews(id),reviewer uuid not null,digest text not null);
alter table public.finova_decision_replay_reviews enable row level security;
alter table public.finova_decision_replay_confirmations enable row level security;
revoke all on public.finova_decision_replay_reviews,public.finova_decision_replay_confirmations from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create trigger finova_decision_replay_reviews_immutable before update or delete on public.finova_decision_replay_reviews for each row execute function public.finova_market_order_immutable();
create trigger finova_decision_replay_confirmations_immutable before update or delete on public.finova_decision_replay_confirmations for each row execute function public.finova_market_order_immutable();
create function public.finova_decision_replay_validate(p_source uuid,m jsonb) returns uuid language plpgsql stable security definer set search_path='' as $$
declare s public.finova_decision_source_reviews;r jsonb;prev timestamptz;at timestamptz;obs timestamptz;prevobs timestamptz;ord int:=0;keys text[]:='{}';key_ text;
begin
 select a.* into s from public.finova_decision_source_reviews a join public.finova_decision_source_confirmations b on b.id=a.id and b.digest=a.digest and b.reviewer not in(a.user_id,a.custodian) where a.id=p_source;
 if not found or s.manifest->'complete_lots' is distinct from 'true'::jsonb or s.manifest->>'quantity_step' is null then raise exception 'Reviewed opening position and complete lots required';end if;
 if m->>'security_id' is distinct from s.manifest->>'security_id' or m->>'currency' is distinct from s.manifest->>'currency' or m->>'coverage' is distinct from 'complete_reviewed_sample_schedule' or m->>'corporate_action_coverage' is distinct from 'reviewed_no_actions_in_interval' or not public.finova_decision_doc(m,m->'coverage_source') or not public.finova_decision_doc(m,m->'opening_cash_source') or m->>'opening_at' is distinct from s.manifest->'quote'->>'source_at' or jsonb_typeof(m->'points') is distinct from 'array' or jsonb_array_length(m->'points') not between 2 and 366 or jsonb_typeof(m->'expected_sample_times') is distinct from 'array' or jsonb_array_length(m->'expected_sample_times')<>jsonb_array_length(m->'points') then raise exception 'Complete reviewed series, native opening and no corporate actions required';end if;
 perform public.finova_market_order_decimal(m->>'opening_cash');
 prev:=public.finova_decision_time(m->>'opening_at');prevobs:=public.finova_decision_time(s.manifest->'quote'->>'observed_at');
 for r in select value from jsonb_array_elements(m->'points') loop
 ord:=ord+1;at:=public.finova_decision_time(r->>'at');obs:=public.finova_decision_time(r->>'observed_at');
 key_:=concat(r->>'document_sha',':',r->>'page',':',r->>'ordinal');
 if not public.finova_decision_doc(m,r) or key_=any(keys) or r->>'sequence' is distinct from ord::text or r->>'at' is distinct from m->'expected_sample_times'->>(ord-1) or at<=prev or at<prevobs or at>obs or obs>now() or r->>'session' not in('regular','pre-market','post-market') or r->>'currency' is distinct from m->>'currency' or public.finova_market_order_decimal(r->>'price')<=0 or not public.finova_decision_doc(m,r->'fee_source') or public.finova_decision_time(r->'fee_source'->>'as_of')>at then raise exception 'Unique ordered verified sample and explicit contemporaneous fees required';end if;
 perform public.finova_market_order_decimal(r->>'fee');perform public.finova_market_order_decimal(r->>'tax');
 if r->'other_equities' is distinct from 'null'::jsonb then if not public.finova_decision_doc(m,r->'concentration_source') or r->'concentration_source'->'complete_native_equities' is distinct from 'true'::jsonb or public.finova_decision_time(r->'concentration_source'->>'as_of')<>at then raise exception 'Contemporaneous complete concentration source required';end if;perform public.finova_market_order_decimal(r->>'other_equities');end if;
 if m->>'currency'='USD' and (not public.finova_decision_doc(m,r->'fx_source') or public.finova_decision_time(r->'fx_source'->>'as_of')>at or public.finova_market_order_decimal(r->>'fx')<=0) then raise exception 'Exact contemporaneous FX reference required';end if;
 if m->>'currency'='SAR' and r->'fx' is distinct from 'null'::jsonb then raise exception 'Native SAR series must not infer FX';end if;
 keys:=array_append(keys,key_);prev:=at;prevobs:=obs;
 end loop;
 if public.finova_decision_time(m->>'end_at')<>prev then raise exception 'Series cutoff mismatch';end if;
 return s.user_id;
end$$;
create function public.retain_finova_decision_replay(p_id uuid,p_source uuid,m jsonb,p_docs bytea[]) returns text language plpgsql security definer set search_path='' as $$
declare u uuid;actor uuid:=auth.uid();dig text;begin
 u:=public.finova_decision_replay_validate(p_source,m);if actor is null or actor=u or not public.finova_market_order_bytes(m,p_docs) then raise exception 'Independent replay source custody required';end if;
 dig:=public.finova_market_order_hash(jsonb_build_array(p_source,u,m));insert into public.finova_decision_replay_reviews values(p_id,p_source,u,actor,m,dig);return dig;end$$;
create function public.confirm_finova_decision_replay(p_id uuid,p_digest text,p_docs bytea[]) returns void language plpgsql security definer set search_path='' as $$
declare r public.finova_decision_replay_reviews;actor uuid:=auth.uid();begin
 select * into r from public.finova_decision_replay_reviews where id=p_id;
 if not found or actor is null or actor in(r.user_id,r.custodian) or r.digest is distinct from p_digest or not public.finova_market_order_bytes(r.manifest,p_docs) then raise exception 'Independent same-byte replay confirmation required';end if;
 if public.finova_decision_replay_validate(r.source_id,r.manifest) is distinct from r.user_id then raise exception 'Replay source owner differs';end if;
 insert into public.finova_decision_replay_confirmations values(r.id,actor,r.digest);end$$;
create function public.read_my_finova_decision_replays() returns jsonb language plpgsql stable security definer set search_path='' as $$
declare u uuid:=public.finova_ca_owner();outv jsonb;begin
 select coalesce(jsonb_agg(jsonb_build_object('id',r.id,'source_id',r.source_id,'manifest',r.manifest,'financial_posting',false,'alert_activation',false)),'[]') into outv from public.finova_decision_replay_reviews r join public.finova_decision_replay_confirmations c on c.id=r.id and c.digest=r.digest and c.reviewer not in(r.user_id,r.custodian) join public.finova_decision_source_reviews s on s.id=r.source_id where r.user_id=u and exists(select 1 from public.accounts a join public.investment_portfolios p on p.account_id=a.id where a.id=s.account_id and a.user_id=u and p.id=s.portfolio_id and p.user_id=u and coalesce(a.owner,'')='' and coalesce(p.owner,'')='' and not exists(select 1 from public.account_shares z where z.account_id=a.id));return outv;end$$;
revoke all on function public.finova_decision_replay_validate(uuid,jsonb),public.retain_finova_decision_replay(uuid,uuid,jsonb,bytea[]),public.confirm_finova_decision_replay(uuid,text,bytea[]),public.read_my_finova_decision_replays() from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.retain_finova_decision_replay(uuid,uuid,jsonb,bytea[]) to finova_source_custodian;
grant execute on function public.confirm_finova_decision_replay(uuid,text,bytea[]) to finova_source_reviewer;
grant execute on function public.read_my_finova_decision_replays() to authenticated;


-- 029 finova_exact_statement_intake
-- TEST ONLY: privacy-preserving owner-attested minimal occurrence custody.
-- No raw PDF/CSV/SMS bytes, filenames, full account numbers, AI extraction or financial posting before confirmation.
create table public.finova_source_intake_documents(id uuid primary key,user_id uuid not null references auth.users(id),document_sha text not null check(document_sha~'^[0-9a-f]{64}$'),format text not null,request_hash text not null,plan_hash text not null,result jsonb not null,created_at timestamptz not null default clock_timestamp(),unique(user_id,document_sha));
create table public.finova_source_intake_rows(id uuid primary key default gen_random_uuid(),document_id uuid not null references public.finova_source_intake_documents(id),user_id uuid not null references auth.users(id),ordinal int not null,row_sha text not null,account_id uuid references public.accounts(id),reference_sha text,source_status text not null,observation jsonb not null,disposition text not null,reason text not null,manual_receipt_id uuid references public.finova_manual_ledger_receipts(id),prior_observation_id uuid references public.finova_source_intake_rows(id),unique(document_id,ordinal));
create index finova_source_intake_reference_idx on public.finova_source_intake_rows(user_id,account_id,reference_sha) where reference_sha is not null;
alter table public.finova_source_intake_documents enable row level security;alter table public.finova_source_intake_rows enable row level security;
revoke all on public.finova_source_intake_documents,public.finova_source_intake_rows from public,anon,authenticated,service_role;
create function public.finova_source_intake_immutable() returns trigger language plpgsql set search_path='' as $$begin raise exception 'Original occurrence custody is immutable';end$$;
create trigger source_intake_document_immutable before update or delete on public.finova_source_intake_documents for each row execute function public.finova_source_intake_immutable();
create trigger source_intake_row_immutable before update or delete on public.finova_source_intake_rows for each row execute function public.finova_source_intake_immutable();
create function public.finova_intake_owner() returns uuid language plpgsql stable security definer set search_path='' as $$declare u uuid:=auth.uid();begin if public.finova_manual_actor(u) is distinct from 'admin' then raise exception 'Private statement source is approved-owner only';end if;return u;end$$;
create function public.finova_intake_normalize(p jsonb) returns jsonb language plpgsql immutable set search_path='' as $$
declare ord int;aid uuid;ref text;dt date;posted date;amt numeric;cur text;kind text;st text;label text;reason text;loc text;principal numeric;fee numeric;gross numeric;reported_balance numeric;begin
 if jsonb_typeof(p) is distinct from 'object' or exists(select 1 from jsonb_object_keys(p) k where k not in('ordinal','locator','row_sha','date','posting_date','time','amount','currency','description','reference_sha','kind','source_status','reason','account_id','selected','category','budget_category','account_hint_sha','source_account_kind','source_principal_amount','source_fee_amount','source_total_amount','source_reported_balance')) then raise exception 'Only minimal source observation fields permitted; no raw document/text';end if;
 if coalesce(p->>'ordinal','')!~'^[1-9][0-9]{0,4}$' or coalesce(p->>'row_sha','')!~'^[0-9a-f]{64}$' or coalesce(length(p->>'locator'),0) not between 1 and 60 then raise exception 'Exact source occurrence identity required';end if;
 ord:=(p->>'ordinal')::int;loc:=p->>'locator';ref:=nullif(p->>'reference_sha','');st:=p->>'source_status';kind:=p->>'kind';reason:=nullif(p->>'reason','');label:=nullif(trim(p->>'description'),'');
 if ref is not null and ref!~'^[0-9a-f]{64}$' or st not in('posted','pending','observed','unknown') or kind not in('income','expense','transfer_out','transfer_in','repayment','specialized','unknown') or coalesce(length(label),0)>160 or coalesce(length(reason),0)>100 or (p->>'account_hint_sha' is not null and p->>'account_hint_sha'!~'^[0-9a-f]{64}$') or (p->>'source_account_kind' is not null and p->>'source_account_kind'<>'card') then raise exception 'Invalid minimal source fields';end if;
 aid:=nullif(p->>'account_id','')::uuid;
 if p->>'date' is not null then if p->>'date'!~'^\d{4}-\d{2}-\d{2}$' then raise exception 'Exact original source date required';end if;dt:=(p->>'date')::date;end if;
 if p->>'posting_date' is not null then if p->>'posting_date'!~'^\d{4}-\d{2}-\d{2}$' then raise exception 'Exact posting date required';end if;posted:=(p->>'posting_date')::date;end if;
 if p->>'time' is not null and p->>'time'!~'^([01][0-9]|2[0-3]):[0-5][0-9](:[0-5][0-9])?$' then raise exception 'Exact original source time required';end if;
 if p->>'amount' is not null then if p->>'amount'!~'^-?[0-9]{1,14}[.][0-9]{2}$' then raise exception 'Exact signed native source decimal required';end if;amt:=(p->>'amount')::numeric;if amt=0 then raise exception 'Zero not a movement';end if;end if;
 cur:=p->>'currency';if cur is not null and cur not in('SAR','USD') then raise exception 'Unsupported native currency';end if;
 if p->>'source_principal_amount' is not null or p->>'source_fee_amount' is not null or p->>'source_total_amount' is not null then
  if coalesce(p->>'source_principal_amount','')!~'^[0-9]{1,14}[.][0-9]{2}$' or coalesce(p->>'source_fee_amount','')!~'^[0-9]{1,14}[.][0-9]{2}$' or coalesce(p->>'source_total_amount','')!~'^[0-9]{1,14}[.][0-9]{2}$' then raise exception 'Exact complete source principal, fee and total fields required';end if;
  principal:=(p->>'source_principal_amount')::numeric;fee:=(p->>'source_fee_amount')::numeric;gross:=(p->>'source_total_amount')::numeric;
  if principal<=0 or principal+fee<>gross or amt is null or (kind='expense' and abs(amt)<>gross) or (kind in('transfer_out','transfer_in','repayment') and abs(amt)<>principal) or (kind not in('expense','transfer_out','transfer_in','repayment')) then raise exception 'Source principal and fee total mismatch';end if;
 end if;
 if p->>'source_reported_balance' is not null then if p->>'source_reported_balance'!~'^-?[0-9]{1,14}[.][0-9]{2}$' then raise exception 'Exact reported balance observation required';end if;reported_balance:=(p->>'source_reported_balance')::numeric;end if;

 if reason is not null and (p->'selected')='true'::jsonb then raise exception 'Quarantined occurrence cannot be selected for posting';end if;
 return jsonb_build_object('ordinal',ord,'locator',loc,'row_sha',p->>'row_sha','date',dt,'posting_date',posted,'time',p->>'time','amount',case when amt is null then null else amt::numeric(30,2)::text end,'currency',cur,'description',label,'reference_sha',ref,'kind',kind,'source_status',st,'reason',reason,'account_id',aid,'selected',coalesce(p->'selected','false'::jsonb),'category',nullif(trim(p->>'category'),''),'budget_category',nullif(trim(p->>'budget_category'),''),'account_hint_sha',p->>'account_hint_sha','source_account_kind',p->>'source_account_kind','source_principal_amount',case when principal is null then null else principal::numeric(30,2)::text end,'source_fee_amount',case when fee is null then null else fee::numeric(30,2)::text end,'source_total_amount',case when gross is null then null else gross::numeric(30,2)::text end,'source_reported_balance',case when reported_balance is null then null else reported_balance::numeric(30,2)::text end);
end$$;
create function public.finova_intake_plan(p_req jsonb) returns jsonb language plpgsql stable security definer set search_path='' as $$
declare u uuid:=public.finova_intake_owner();sha text:=p_req->>'document_sha';fmt text:=p_req->>'format';arr jsonb:='[]';outv jsonb:='[]';r jsonb;z jsonb;peer jsonb;peer_count int;aid uuid;a public.accounts%rowtype;b public.accounts%rowtype;prior public.finova_source_intake_rows%rowtype;old public.finova_source_intake_documents%rowtype;ord int;ids int[]:='{}';amt numeric;dt date;book_date date;why text;disp text;prior_id uuid;ref text;d text;digestv text;existing_count int;bookids jsonb;financial_count int:=0;pending_count int:=0;held_count int:=0;duplicate_count int:=0;
begin
 if jsonb_typeof(p_req) is distinct from 'object' or exists(select 1 from jsonb_object_keys(p_req) k where k not in('document_sha','format','rows')) or coalesce(sha,'')!~'^[0-9a-f]{64}$' or fmt not in('csv','ofx','pdf','sms','native_text','unsupported') or jsonb_typeof(p_req->'rows') is distinct from 'array' or jsonb_array_length(p_req->'rows') not between 1 and 1200 then raise exception 'Minimal original source manifest required';end if;
 select * into old from public.finova_source_intake_documents where user_id=u and document_sha=sha;
 if found then return jsonb_build_object('status','already_retained','document_id',old.id,'result',old.result,'financial_posting',false);end if;
 for z in select value from jsonb_array_elements(p_req->'rows') loop r:=public.finova_intake_normalize(z);ord:=(r->>'ordinal')::int;if ord=any(ids) then raise exception 'Duplicate physical ordinal in source';end if;ids:=array_append(ids,ord);arr:=arr||jsonb_build_array(r);end loop;
 if cardinality(ids)<>(select max(x) from unnest(ids)x) then raise exception 'Physical occurrence sequence incomplete';end if;
 for r in select value from jsonb_array_elements(arr) order by (value->>'ordinal')::int loop
  ord:=(r->>'ordinal')::int;aid:=(r->>'account_id')::uuid;ref:=r->>'reference_sha';amt:=(r->>'amount')::numeric;dt:=(r->>'date')::date;why:='';disp:='held';prior_id:=null;peer:=null;book_date:=null;
  if aid is not null then select * into a from public.accounts where id=aid and user_id=u and nullif(trim(coalesce(owner,'')),'') is null;if not found then raise exception 'Own source account only';end if;end if;
  -- A credit-card purchase belongs to the underlying transaction date; the
  -- immutable source observation retains the distinct settlement/posting date.
  if aid is not null and dt is not null then book_date:=case when a.type='Credit' and r->>'kind'='expense' then dt else coalesce((r->>'posting_date')::date,dt) end;end if;
  if r->>'reason' is not null or dt is null or amt is null or r->>'currency' is null or r->>'description' is null or r->>'kind'='unknown' then why:=coalesce(r->>'reason','unrecognized_native_fields');
  elsif aid is null or a.currency is distinct from r->>'currency' then why:='exact_account_currency_unresolved';
  elsif r->>'source_account_kind'='card' and a.type<>'Credit' then why:='native_card_source_requires_credit_account';
  elsif r->>'account_hint_sha' is not null and coalesce(to_jsonb(a)->'platform_details'->>'cardLast4','')~'^[0-9]{4}$' and encode(sha256(convert_to(to_jsonb(a)->'platform_details'->>'cardLast4','UTF8')),'hex')<>r->>'account_hint_sha' then why:='source_account_suffix_mismatch';
  else
   if ref is not null then
    select * into prior from public.finova_source_intake_rows where user_id=u and account_id=aid and reference_sha=ref and disposition in('posted','paired_posted','observed','held') order by (manual_receipt_id is not null) desc, (source_status='posted') desc,id limit 1;
    if found then prior_id:=prior.id;
      if (prior.observation->>'amount')::numeric is distinct from amt or prior.observation->>'currency' is distinct from r->>'currency' or prior.observation->>'date' is distinct from r->>'date' or prior.observation->>'kind' is distinct from r->>'kind' then why:='same_issuer_reference_conflicts';
      elsif prior.manual_receipt_id is not null or (prior.source_status='posted' and r->>'source_status'='posted' and r->>'selected'<>'true') then disp:='duplicate';why:='same_exact_provider_reference_retained';
      elsif r->>'source_status'<>'posted' then disp:='observed';why:='repeated_nonposted_notice_retained_without_cash';end if;
    end if;
    if why='' and exists(select 1 from jsonb_array_elements(arr) q where (q->>'ordinal')::int<ord and q->>'account_id'=aid::text and q->>'reference_sha'=ref) then why:='same_reference_multiple_occurrences_in_account';end if;
   elsif exists(select 1 from public.finova_source_intake_rows x where x.user_id=u and x.account_id=aid and (x.row_sha=r->>'row_sha' or (x.observation->>'date'=r->>'date' and x.observation->>'amount'=r->>'amount' and x.observation->>'currency'=r->>'currency' and lower(x.observation->>'description')=lower(r->>'description')))) then why:='overlap_without_stable_reference_held';end if;
   if why='' and r->>'source_status'<>'posted' then disp:='observed';why:='not_confirmed_posted_no_cash';
   elsif why='' and r->>'selected'<>'true' then why:='retained_only_not_selected';
   elsif why='' and r->>'kind'='specialized' then why:='specialized_provider_source_review';
   elsif why='' then
    begin perform public.finova_manual_source_window(aid,dt,u);if r->>'posting_date' is not null and (r->>'posting_date')::date<>dt then perform public.finova_manual_source_window(aid,(r->>'posting_date')::date,u);end if;exception when others then why:='original_date_source_or_period_held';end;
    if why='' and exists(select 1 from public.transactions t where t.user_id=u and t."accountId"=aid and t.date in(dt,coalesce((r->>'posting_date')::date,dt)) and t.amount=amt and lower(trim(t.description))=lower(trim(r->>'description')) and t.status='Approved' and (ref is null or not exists(select 1 from public.finova_source_intake_rows sr join public.finova_manual_ledger_members mm on mm.receipt_id=sr.manual_receipt_id where mm.transaction_id=t.id and sr.reference_sha is distinct from ref))) then
     -- An existing exact amount/date is a review *candidate*, never a match.
     why:='existing_book_occurrence_requires_explicit_source_link';
    end if;
    if why='' and r->>'kind' in('income','expense') then
     if (amt>0) is distinct from (r->>'kind'='income') or (a.type='Credit' and amt>0) then why:='native_direction_or_card_settlement_held';
     elsif nullif(r->>'category','') is null or (r->>'kind'='expense' and nullif(r->>'budget_category','') is null) then why:='classification_confirmation_required';
     else
      if r->>'kind'='expense' then begin perform public.finova_manual_lines(jsonb_build_object('date',book_date,'budgetCategory',r->>'budget_category'),abs(amt),u,'admin');exception when others then why:='dated_budget_classification_not_verified';end;end if;
      if why='' then disp:='post_candidate';why:='exact_posted_owner_attested_source';end if;
     end if;
    elsif why='' and r->>'kind' in('transfer_out','transfer_in','repayment') then
     if coalesce((r->>'source_fee_amount')::numeric,0)>0 then why:='paired_principal_and_fee_review_required';
     elsif ref is null then why:='paired_source_reference_required';
     else
      select count(*),max(q::text)::jsonb into peer_count,peer from jsonb_array_elements(arr) q where (q->>'ordinal')::int<>ord and q->>'reference_sha'=ref and q->>'account_id' is distinct from aid::text and q->>'date'=r->>'date' and q->>'source_status'='posted' and q->>'selected'='true' and q->>'reason' is null and q->>'kind' in('transfer_out','transfer_in','repayment') and ((q->>'amount')::numeric>0) is distinct from (amt>0);
      if peer_count<>1 then why:='exact_reciprocal_source_pair_required';
      else
       select * into b from public.accounts where id=(peer->>'account_id')::uuid and user_id=u and nullif(trim(coalesce(owner,'')),'') is null;
       if not found or b.currency is distinct from peer->>'currency' or (a.currency=b.currency and abs(amt)<>abs((peer->>'amount')::numeric)) then why:='reciprocal_account_or_principal_differs';
       else
        begin perform public.finova_manual_source_window(b.id,dt,u);exception when others then why:='peer_source_window_held';end;
        if why='' and exists(select 1 from public.transactions t where t.user_id=u and t."accountId"=b.id and t.date=dt and t.amount=(peer->>'amount')::numeric and lower(trim(t.description))=lower(trim(peer->>'description')) and t.status='Approved') then why:='existing_peer_book_occurrence_held';end if;
        if why='' and exists(select 1 from public.finova_source_intake_rows k where k.user_id=u and k.account_id=b.id and k.reference_sha=ref and k.manual_receipt_id is not null) then why:='peer_reference_already_retained';end if;
        if why='' then disp:=case when amt<0 then 'pair_candidate' else 'paired_secondary' end;why:='exact_reciprocal_source_pair';end if;
       end if;
      end if;
     end if;
    end if;
   end if;
  end if;
  if disp in('post_candidate','pair_candidate') then financial_count:=financial_count+1;elsif disp='observed' then pending_count:=pending_count+1;elsif disp='duplicate' then duplicate_count:=duplicate_count+1;elsif disp='held' then held_count:=held_count+1;end if;
  outv:=outv||jsonb_build_array(jsonb_build_object('ordinal',ord,'disposition',disp,'reason',why,'observation',r,'book_date',case when disp='post_candidate' then book_date else null end,'prior_observation_id',prior_id,'peer_ordinal',case when disp in('pair_candidate','paired_secondary') then (peer->>'ordinal')::int else null end));
 end loop;
 -- Fail closed an asymmetric pair; both physical legs must be approved together.
 select jsonb_agg(case when z2->>'disposition' in('pair_candidate','paired_secondary') and not exists(select 1 from jsonb_array_elements(outv) q where q->>'ordinal'=z2->>'peer_ordinal' and q->>'peer_ordinal'=z2->>'ordinal' and q->>'disposition' in('pair_candidate','paired_secondary')) then z2||jsonb_build_object('disposition','held','reason','reciprocal_source_pair_incompatible','peer_ordinal',null) else z2 end order by (z2->>'ordinal')::int) into outv from jsonb_array_elements(outv) z2;
 select count(*) filter(where q->>'disposition' in('post_candidate','pair_candidate')),count(*) filter(where q->>'disposition'='observed'),count(*) filter(where q->>'disposition'='held'),count(*) filter(where q->>'disposition'='duplicate') into financial_count,pending_count,held_count,duplicate_count from jsonb_array_elements(outv) q;
 select coalesce(jsonb_agg(jsonb_build_object('id',a2.id,'balance',a2.balance::text,'updated_at',a2.updated_at,'type',a2.type,'currency',a2.currency) order by a2.id),'[]') into bookids from public.accounts a2 where a2.user_id=u and a2.id in(select (q->>'account_id')::uuid from jsonb_array_elements(arr) q where q->>'account_id' is not null);
 digestv:=encode(sha256(convert_to(jsonb_build_array(u,sha,fmt,outv,bookids)::text,'UTF8')),'hex');
 return jsonb_build_object('status','preview','digest',digestv,'rows',outv,'source_occurrences',jsonb_array_length(arr),'financial_candidates',financial_count,'observed',pending_count,'held',held_count,'duplicate',duplicate_count,'financial_posting',false);
end$$;
create function public.preview_my_exact_source_intake(p_req jsonb) returns jsonb language sql stable security definer set search_path='' as $$select public.finova_intake_plan(p_req)$$;
create function public.confirm_my_exact_source_intake(p_id uuid,p_req jsonb,p_digest text,p_confirm boolean) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=public.finova_intake_owner();plan jsonb;rec public.finova_source_intake_documents%rowtype;rowv jsonb;ob jsonb;peer jsonb;peerob jsonb;receipt jsonb;manual_id uuid;ownsource text:='';result jsonb;processed int:=0;posted_count int:=0;posted_ids jsonb:='{}';ord int;dst public.accounts%rowtype;request_hash text:=encode(sha256(convert_to(p_req::text,'UTF8')),'hex');begin
 if p_id is null or p_confirm is distinct from true or coalesce(p_digest,'')!~'^[0-9a-f]{64}$' then raise exception 'Explicit confirmed reviewed source preview required';end if;
 perform pg_advisory_xact_lock(hashtextextended('source-intake:'||u::text,0));
 perform public.finova_manual_lock(u);lock table public.finova_source_intake_documents,public.finova_source_intake_rows in share row exclusive mode;
 select * into rec from public.finova_source_intake_documents where id=p_id or (user_id=u and document_sha=p_req->>'document_sha') order by (id=p_id) desc limit 1;
 if found then if rec.user_id=u and rec.document_sha=p_req->>'document_sha' and (rec.id<>p_id or rec.request_hash=request_hash and rec.plan_hash=p_digest) then return rec.result||jsonb_build_object('status','already_retained','idempotent',true);end if;raise exception 'Source confirmation identifier conflict';end if;
 plan:=public.finova_intake_plan(p_req);
 if plan->>'status'<>'preview' or plan->>'digest' is distinct from p_digest then raise exception 'Source preview changed; re-review exact occurrences';end if;
 -- All selected valid financial movements and all reviewed custody rows share one DB transaction.
 for rowv in select value from jsonb_array_elements(plan->'rows') where value->>'disposition' in('post_candidate','pair_candidate') order by (value->>'ordinal')::int loop
  ob:=rowv->'observation';ord:=(rowv->>'ordinal')::int;ownsource:='intake:'||(p_req->>'document_sha')||':'||ord;manual_id:=gen_random_uuid();
  if rowv->>'disposition'='post_candidate' then
   receipt:=public.create_my_manual_ledger_event(manual_id,jsonb_build_object('operation',ob->>'kind','date',rowv->>'book_date','description',ob->>'description','account_id',ob->>'account_id','amount',abs((ob->>'amount')::numeric)::numeric(30,2)::text,'category',ob->>'category','budgetCategory',ob->>'budget_category','note','Original source date '||(ob->>'date')||case when ob->>'time' is not null then ' '||(ob->>'time') else '' end,'source_reference',ownsource,'confirmed',true));
   posted_ids:=posted_ids||jsonb_build_object(ord::text,receipt->>'receipt_id');
  else
   select value->'observation' into strict peerob from jsonb_array_elements(plan->'rows') where value->>'ordinal'=rowv->>'peer_ordinal';select * into strict dst from public.accounts where id=(peerob->>'account_id')::uuid and user_id=u;
   receipt:=public.create_my_manual_ledger_event(manual_id,jsonb_build_object('operation',case when dst.type='Credit' then 'repayment' else 'transfer' end,'date',ob->>'date','description',ob->>'description','account_id',ob->>'account_id','to_account_id',peerob->>'account_id','amount',abs((ob->>'amount')::numeric)::numeric(30,2)::text,'inbound_amount',abs((peerob->>'amount')::numeric)::numeric(30,2)::text,'fee','0','source_reference',ownsource,'confirmed',true));
   posted_ids:=posted_ids||jsonb_build_object(ord::text,receipt->>'receipt_id',rowv->>'peer_ordinal',receipt->>'receipt_id');
  end if;
  if receipt->>'status'<>'Approved' then raise exception 'Atomic source posting not approved';end if;posted_count:=posted_count+1;
 end loop;
 result:=jsonb_build_object('status','retained','document_id',p_id,'source_occurrences',plan->'source_occurrences','financial_groups',posted_count,'observed',plan->'observed','held',plan->'held','duplicate',plan->'duplicate','source_authority','owner_attested_minimal_occurrence_not_complete_issuer_statement','financial_posting',posted_count>0);
 insert into public.finova_source_intake_documents(id,user_id,document_sha,format,request_hash,plan_hash,result) values(p_id,u,p_req->>'document_sha',p_req->>'format',request_hash,p_digest,result);
 for rowv in select value from jsonb_array_elements(plan->'rows') loop ob:=rowv->'observation';ord:=(rowv->>'ordinal')::int;
  insert into public.finova_source_intake_rows(document_id,user_id,ordinal,row_sha,account_id,reference_sha,source_status,observation,disposition,reason,manual_receipt_id,prior_observation_id) values(p_id,u,ord,ob->>'row_sha',(ob->>'account_id')::uuid,ob->>'reference_sha',ob->>'source_status',ob,case when rowv->>'disposition'='post_candidate' then 'posted' when rowv->>'disposition' in('pair_candidate','paired_secondary') then 'paired_posted' else rowv->>'disposition' end,rowv->>'reason',(posted_ids->>ord::text)::uuid,(rowv->>'prior_observation_id')::uuid);processed:=processed+1;
 end loop;
 if processed<>(plan->>'source_occurrences')::int then raise exception 'Source occurrence custody incomplete';end if;return result;
end$$;
create function public.read_my_exact_source_intake() returns jsonb language plpgsql stable security definer set search_path='' as $$declare u uuid:=public.finova_intake_owner();outv jsonb;begin
 select coalesce(jsonb_agg(jsonb_build_object('id',d.id,'document_sha',d.document_sha,'format',d.format,'created_at',d.created_at,'result',d.result,'rows',(select coalesce(jsonb_agg(jsonb_build_object('ordinal',r.ordinal,'observation',r.observation,'disposition',r.disposition,'reason',r.reason,'manual_receipt_id',r.manual_receipt_id) order by r.ordinal),'[]') from public.finova_source_intake_rows r where r.document_id=d.id and r.user_id=u)) order by d.created_at desc),'[]') into outv from public.finova_source_intake_documents d where d.user_id=u;return outv;
end$$;
revoke all on function public.finova_source_intake_immutable(),public.finova_intake_owner(),public.finova_intake_normalize(jsonb),public.finova_intake_plan(jsonb),public.preview_my_exact_source_intake(jsonb),public.confirm_my_exact_source_intake(uuid,jsonb,text,boolean),public.read_my_exact_source_intake() from public,anon,authenticated,service_role;
grant execute on function public.preview_my_exact_source_intake(jsonb),public.confirm_my_exact_source_intake(uuid,jsonb,text,boolean),public.read_my_exact_source_intake() to authenticated;


-- 030 finova_exact_zakat_assessment
-- Isolated reviewed arithmetic under explicit policy assumptions, not a religious ruling or financial posting.
create table public.finova_zakat_scope_reviews(id uuid primary key,user_id uuid not null references auth.users(id),intake_actor uuid not null references auth.users(id),manifest jsonb not null,payload jsonb not null,result jsonb not null,digest text not null unique,check(user_id<>intake_actor),created_at timestamptz not null default clock_timestamp());
create table public.finova_zakat_scope_confirms(id uuid primary key references public.finova_zakat_scope_reviews(id),reviewer uuid not null references auth.users(id),digest text not null,confirmed_at timestamptz not null default clock_timestamp());
create table public.finova_zakat_scope_voids(id uuid primary key references public.finova_zakat_scope_confirms(id),user_id uuid not null references auth.users(id),reason text not null check(length(trim(reason)) between 1 and 300),voided_at timestamptz not null default clock_timestamp());
create table public.finova_zakat_payment_members(review_id uuid not null references public.finova_zakat_scope_confirms(id),user_id uuid not null references auth.users(id),payment_id uuid not null references public.zakat_payments(id),source_doc text not null,source_ordinal int not null,book_preimage jsonb not null,primary key(review_id,payment_id),unique(review_id,source_doc,source_ordinal));
create table public.finova_zakat_owner_receipt_refs(payment_id uuid primary key references public.zakat_payments(id),user_id uuid not null references auth.users(id),source_doc_sha text not null,source_ordinal int not null,receipt_ref text not null,book_preimage jsonb not null,unique(user_id,source_doc_sha,source_ordinal));
create table public.finova_zakat_owner_receipt_voids(payment_id uuid primary key references public.finova_zakat_owner_receipt_refs(payment_id),user_id uuid not null references auth.users(id),reason text not null check(length(trim(reason)) between 1 and 300),voided_at timestamptz not null default clock_timestamp());
do $$declare t text;begin foreach t in array array['finova_zakat_scope_reviews','finova_zakat_scope_confirms','finova_zakat_scope_voids','finova_zakat_payment_members','finova_zakat_owner_receipt_refs','finova_zakat_owner_receipt_voids'] loop execute format('alter table public.%I enable row level security',t);execute format('revoke all on public.%I from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer',t);execute format('create trigger immutable_zakat_scope before update or delete on public.%I for each row execute function public.deny_exact_execution_evidence_mutation()',t);end loop;end$$;
create function public.zakat_scope_owner(u uuid) returns boolean language sql stable security definer set search_path='' as $$select exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin')$$;
create function public.zakat_scope_amount(s text) returns numeric language plpgsql immutable set search_path='' as $$begin if coalesce(s,'')!~'^(0|[1-9][0-9]{0,17})(\.[0-9]{1,18})?$' then raise exception 'Explicit exact native amount required';end if;return s::numeric;end$$;
create function public.zakat_scope_date(s text) returns date language plpgsql immutable set search_path='' as $$begin if coalesce(s,'')!~'^\d{4}-\d{2}-\d{2}$' or s<'2000-01-01' or s>'2099-12-31' then raise exception 'Exact source date required';end if;return s::date;end$$;
create function public.zakat_scope_docs(m jsonb,docs bytea[]) returns boolean language plpgsql immutable set search_path='' as $$declare h text;i int:=0;seen text[]:='{}';begin if jsonb_typeof(m->'docs') is distinct from 'array' or cardinality(docs) is distinct from jsonb_array_length(m->'docs') or cardinality(docs) not between 1 and 200 then return false;end if;for h in select value from jsonb_array_elements_text(m->'docs') loop i:=i+1;if coalesce(h,'')!~'^[0-9a-f]{64}$' or h=any(seen) or docs[i] is null or octet_length(docs[i]) not between 1 and 20000000 or encode(sha256(docs[i]),'hex') is distinct from h then return false;end if;seen:=array_append(seen,h);end loop;return true;end$$;
create function public.zakat_scope_project(u uuid,m jsonb,p jsonb) returns jsonb language plpgsql stable security definer set search_path='' as $$declare st date;cut date;through_ date;rate numeric;threshold numeric;a numeric:=0;l numeric:=0;paid numeric:=0;net numeric;due numeric;remain numeric;excess numeric;amt numeric;fx numeric;v numeric;held boolean:=false;complete boolean;paycomplete boolean;x jsonb;raw jsonb;lineout jsonb:='[]';paymentout jsonb:='[]';keys text[]:='{}';ids text[]:='{}';occ text[]:='{}';pids uuid[]:='{}';key_ text;ref text;doc text;period_ref text;pid uuid;kind text;class_ text;hawl text;currency_ text;eligibility text;
begin
 if not public.zakat_scope_owner(u) or m->>'scope' is distinct from 'reviewed_zakat_arithmetic_no_financial_posting' or jsonb_typeof(p->'lines') is distinct from 'array' or jsonb_array_length(p->'lines') not between 1 and 200 or jsonb_typeof(p->'payments') is distinct from 'array' or jsonb_array_length(p->'payments')>100 or jsonb_typeof(p->'scope_complete') is distinct from 'boolean' or jsonb_typeof(p->'payments_complete') is distinct from 'boolean' then raise exception 'Explicit source scope required';end if;
 st:=public.zakat_scope_date(p->>'period_start');cut:=public.zakat_scope_date(p->>'cutoff');through_:=public.zakat_scope_date(p->>'payment_through');period_ref:=p->>'period_ref';
 if st>cut or through_<cut or through_>(now() at time zone 'Asia/Riyadh')::date or length(trim(coalesce(period_ref,''))) not between 1 and 300 or length(trim(coalesce(p->>'rule_ref',''))) not between 1 and 300 or length(trim(coalesce(p->>'scope_ref',''))) not between 1 and 300 or length(trim(coalesce(p->>'threshold_ref',''))) not between 1 and 300 or public.zakat_scope_date(p->>'threshold_date')<>cut or ((m->'docs' ? (p->>'rule_doc')) is distinct from true) or ((m->'docs' ? (p->>'threshold_doc')) is distinct from true) or ((m->'docs' ? (p->>'scope_doc')) is distinct from true) then raise exception 'Reviewed rule/threshold/scope original evidence and exact dates required';end if;
 rate:=public.zakat_scope_amount(p->>'rate_percent');if rate>100 then raise exception 'Explicit percent rate exceeds 100';end if;
 if p->>'threshold_mode'='sar' then threshold:=public.zakat_scope_amount(p->>'threshold_sar');elsif p->>'threshold_mode'='unit_price' then threshold:=public.zakat_scope_amount(p->>'threshold_units')*public.zakat_scope_amount(p->>'threshold_unit_price_sar');else raise exception 'Explicit threshold basis required';end if;if threshold<=0 then raise exception 'Positive threshold required';end if;
 for x in select value from jsonb_array_elements(p->'lines') loop
  key_:=lower(trim(coalesce(x->>'economic_key','')));kind:=x->>'kind';class_:=x->>'classification';hawl:=x->>'hawl';currency_:=x->>'currency';eligibility:=x->>'eligibility_ref';doc:=x->>'source_doc';ref:=doc||':'||coalesce(x->>'source_ordinal','');
  if length(trim(coalesce(x->>'id',''))) not between 1 and 300 or x->>'id'=any(ids) or length(key_) not between 1 and 300 or key_=any(keys) or length(trim(coalesce(x->>'label',''))) not between 1 and 300 or length(trim(coalesce(eligibility,''))) not between 1 and 300 or kind is null or kind not in('asset','liability') or class_ is null or class_ not in('eligible','deduct','excluded','held') or hawl is null or hawl not in('confirmed','not_met','not_applicable','held') or currency_ is null or currency_ not in('SAR','USD') or kind='asset' and class_='deduct' or kind='liability' and class_='eligible' or ((m->'docs' ? (x->>'eligibility_doc')) is distinct from true) then raise exception 'Unique explicit economic scope, Hawl and rule evidence required';end if;
  ids:=array_append(ids,x->>'id');keys:=array_append(keys,key_);v:=null;
  if class_='held' or hawl='held' then held:=true;
  else
   if kind='asset' and class_='eligible' and hawl not in('confirmed','not_applicable') or kind='liability' and hawl<>'not_applicable' then raise exception 'Eligibility and Hawl treatment conflict';end if;
   if class_<>'excluded' or x->>'native_amount' is not null then
    if public.zakat_scope_date(x->>'valuation_date')<>cut or length(trim(coalesce(x->>'source_ref',''))) not between 1 and 300 or coalesce(doc,'')='' or not(m->'docs' ? doc) or coalesce(x->>'source_ordinal','')!~'^[1-9][0-9]{0,8}$' or ref=any(occ) then raise exception 'Exact same-cutoff distinct valuation source required';end if;
    occ:=array_append(occ,ref);amt:=public.zakat_scope_amount(x->>'native_amount');fx:=1;
    if currency_='USD' then if public.zakat_scope_date(x->>'fx_date')<>cut or length(trim(coalesce(x->>'fx_ref',''))) not between 1 and 300 or ((m->'docs' ? (x->>'fx_doc')) is distinct from true) then raise exception 'Exact dated FX evidence required';end if;fx:=public.zakat_scope_amount(x->>'fx_rate');if fx<=0 then raise exception 'Positive FX required';end if;
    elsif coalesce(x->>'fx_rate','')<>'' or coalesce(x->>'fx_date','')<>'' or coalesce(x->>'fx_ref','')<>'' then raise exception 'Native SAR FX prohibited';end if;
    v:=amt*fx;if class_='eligible' then a:=a+v;elsif class_='deduct' then l:=l+v;end if;
   end if;
  end if;
  lineout:=lineout||jsonb_build_array(x||jsonb_build_object('sar_value',case when v is null then null else trim_scale(v)::text end));
 end loop;
 for x in select value from jsonb_array_elements(p->'payments') loop
  pid:=(x->>'payment_id')::uuid;doc:=x->>'source_doc';ref:=doc||':'||coalesce(x->>'source_ordinal','');amt:=public.zakat_scope_amount(x->>'amount_sar');
  if pid is null or pid=any(pids) or amt<=0 or x->>'period_ref' is distinct from period_ref or public.zakat_scope_date(x->>'date') not between st and through_ or length(trim(coalesce(x->>'receipt_ref',''))) not between 1 and 300 or coalesce(doc,'')='' or not(m->'docs' ? doc) or coalesce(x->>'source_ordinal','')!~'^[1-9][0-9]{0,8}$' or ref=any(occ) then raise exception 'Distinct paid receipt and period attribution required';end if;
  select to_jsonb(z) into raw from public.zakat_payments z where z.id=pid and z.user_id=u;
  if not found or raw is distinct from x->'book_preimage' or (raw->>'amount')::numeric<>amt or (raw->>'date')::date<>public.zakat_scope_date(x->>'date') then raise exception 'Exact existing paid record changed or unavailable';end if;
  if exists(select 1 from public.finova_zakat_owner_receipt_refs k where k.payment_id=pid and (k.user_id<>u or k.source_doc_sha<>doc or k.source_ordinal<>(x->>'source_ordinal')::int or k.book_preimage is distinct from raw or exists(select 1 from public.finova_zakat_owner_receipt_voids vv where vv.payment_id=pid))) then raise exception 'Owner receipt provenance changed or voided';end if;
  pids:=array_append(pids,pid);occ:=array_append(occ,ref);paid:=paid+amt;paymentout:=paymentout||jsonb_build_array(x);
 end loop;
 complete:=(p->>'scope_complete')::boolean and not held;paycomplete:=(p->>'payments_complete')::boolean;net:=greatest(a-l,0);due:=case when complete then case when net>=threshold then net*rate*0.01 else 0 end else null end;remain:=case when paycomplete and due is not null then greatest(due-paid,0) else null end;excess:=case when paycomplete and due is not null then greatest(paid-due,0) else null end;
 return jsonb_build_object('status','reviewed_declared_scope_arithmetic_only','period_start',st,'cutoff',cut,'payment_through',through_,'period_ref',period_ref,'rule_ref',p->>'rule_ref','threshold_ref',p->>'threshold_ref','scope_ref',p->>'scope_ref','scope_complete',complete,'payments_complete',paycomplete,'rate_percent',trim_scale(rate)::text,'threshold_sar',trim_scale(threshold)::text,'eligible_assets_sar',trim_scale(a)::text,'deductible_liabilities_sar',trim_scale(l)::text,'known_net_sar',trim_scale(net)::text,'calculated_due_sar',case when due is null then null else trim_scale(due)::text end,'allocated_paid_sar',trim_scale(paid)::text,'remaining_sar',case when remain is null then null else trim_scale(remain)::text end,'excess_sar',case when excess is null then null else trim_scale(excess)::text end,'lines',lineout,'payments',paymentout,'religious_ruling',false,'financial_posting',false,'global_liability_authority',false);
end$$;
create function public.retain_zakat_scope(i uuid,u uuid,m jsonb,p jsonb,docs bytea[]) returns text language plpgsql security definer set search_path='' as $$declare a uuid:=auth.uid();v jsonb;d text;begin if a is null or a=u or i is null or not public.zakat_scope_docs(m,docs) then raise exception 'Independent original source custody required';end if;v:=public.zakat_scope_project(u,m,p);d:=encode(sha256(convert_to(jsonb_build_array(u,m,p,v)::text,'UTF8')),'hex');insert into public.finova_zakat_scope_reviews values(i,u,a,m,p,v,d,clock_timestamp());return d;end$$;
create function public.confirm_zakat_scope(i uuid,m jsonb,p jsonb,docs bytea[],dg text) returns jsonb language plpgsql security definer set search_path='' as $$declare a uuid:=auth.uid();r public.finova_zakat_scope_reviews%rowtype;v jsonb;x jsonb;pid uuid;begin select * into r from public.finova_zakat_scope_reviews where id=i for update;if not found or a is null or a in(r.user_id,r.intake_actor) or r.digest is distinct from dg or r.manifest is distinct from m or r.payload is distinct from p or not public.zakat_scope_docs(m,docs) then raise exception 'Separate exact reviewed source confirmation required';end if;perform pg_advisory_xact_lock(hashtextextended(r.user_id::text,72842));v:=public.zakat_scope_project(r.user_id,m,p);if v is distinct from r.result then raise exception 'Source preimage changed';end if;
 if exists(select 1 from public.finova_zakat_scope_reviews z join public.finova_zakat_scope_confirms c on c.id=z.id where z.user_id=r.user_id and not exists(select 1 from public.finova_zakat_scope_voids s where s.id=z.id) and (z.payload->>'period_start')::date<=(p->>'cutoff')::date and (z.payload->>'cutoff')::date>=(p->>'period_start')::date) then raise exception 'Overlapping active assessment requires explicit correction first';end if;
 insert into public.finova_zakat_scope_confirms values(i,a,dg,clock_timestamp());for x in select value from jsonb_array_elements(v->'payments') loop pid:=(x->>'payment_id')::uuid;if exists(select 1 from public.finova_zakat_payment_members k where k.user_id=r.user_id and (k.payment_id=pid or k.source_doc=x->>'source_doc' and k.source_ordinal=(x->>'source_ordinal')::int) and not exists(select 1 from public.finova_zakat_scope_voids s where s.id=k.review_id)) then raise exception 'Payment receipt already allocated to an active assessment';end if;insert into public.finova_zakat_payment_members values(i,r.user_id,pid,x->>'source_doc',(x->>'source_ordinal')::int,x->'book_preimage');end loop;return v;
end$$;
create function public.void_my_zakat_scope(i uuid,reason text) returns boolean language plpgsql security definer set search_path='' as $$declare u uuid:=auth.uid();begin if not public.zakat_scope_owner(u) or coalesce(length(trim(reason)),0) not between 1 and 300 or not exists(select 1 from public.finova_zakat_scope_reviews r join public.finova_zakat_scope_confirms c on c.id=r.id where r.id=i and r.user_id=u) then raise exception 'Explicit owner scope correction required';end if;perform pg_advisory_xact_lock(hashtextextended(u::text,72842));insert into public.finova_zakat_scope_voids values(i,u,trim(reason),clock_timestamp());return true;end$$;
-- Explicit owner attestation of a receipt already paid. This is a payment history observation, not a transfer or expense.
create function public.record_my_zakat_receipt_observation(i uuid,p_amount text,p_date text,p_doc text,p_ordinal text,p_ref text,confirmed boolean) returns uuid language plpgsql security definer set search_path='' as $$declare u uuid:=auth.uid();d date;n numeric;raw jsonb;begin
 if not public.zakat_scope_owner(u) or confirmed is distinct from true or i is null or coalesce(p_amount,'')!~'^[0-9]{1,14}\.[0-9]{2}$' or coalesce(p_doc,'')!~'^[a-f0-9]{64}$' or coalesce(p_ordinal,'')!~'^[1-9][0-9]{0,8}$' or coalesce(length(trim(p_ref)),0) not between 1 and 300 then raise exception 'Explicit owner receipt reference, original source identity and exact SAR minor amount required';end if;
 d:=public.zakat_scope_date(p_date);n:=public.zakat_scope_amount(p_amount);if n<=0 or d>(now() at time zone 'Asia/Riyadh')::date then raise exception 'Positive already-paid receipt date required';end if;
 perform pg_advisory_xact_lock(hashtextextended(u::text,72842));
 if exists(select 1 from public.finova_zakat_owner_receipt_refs k where k.payment_id=i or (k.user_id=u and k.source_doc_sha=p_doc and k.source_ordinal=p_ordinal::int)) or exists(select 1 from public.zakat_payments z where z.user_id=u and z.date=d and z.amount=n) then raise exception 'Existing or ambiguous duplicate receipt; review original before recording';end if;
 insert into public.zakat_payments(id,user_id,date,amount,notes) values(i,u,d,n,'Owner-attested receipt observation; independent period review held: '||trim(p_ref)) returning to_jsonb(zakat_payments) into raw;
 insert into public.finova_zakat_owner_receipt_refs values(i,u,p_doc,p_ordinal::int,trim(p_ref),raw);return i;
end$$;
create function public.void_my_zakat_receipt_observation(i uuid,reason text) returns boolean language plpgsql security definer set search_path='' as $$declare u uuid:=auth.uid();begin
 if not public.zakat_scope_owner(u) or coalesce(length(trim(reason)),0) not between 1 and 300 or not exists(select 1 from public.finova_zakat_owner_receipt_refs k where k.payment_id=i and k.user_id=u) then raise exception 'Explicit owner receipt correction required';end if;perform pg_advisory_xact_lock(hashtextextended(u::text,72842));
 if exists(select 1 from public.finova_zakat_payment_members k where k.payment_id=i and not exists(select 1 from public.finova_zakat_scope_voids v where v.id=k.review_id)) then raise exception 'Reverse active assessment attribution first';end if;
 insert into public.finova_zakat_owner_receipt_voids(payment_id,user_id,reason) values(i,u,trim(reason));return true;
end$$;
create function public.read_my_zakat_scopes() returns jsonb language plpgsql stable security definer set search_path='' as $$declare u uuid:=auth.uid();r record;v jsonb;outrows jsonb:='[]';archive jsonb;begin if not public.zakat_scope_owner(u) then raise exception 'Approved owner only';end if;for r in select z.*,s.reason from public.finova_zakat_scope_reviews z join public.finova_zakat_scope_confirms c on c.id=z.id and c.digest=z.digest and c.reviewer not in(z.user_id,z.intake_actor) left join public.finova_zakat_scope_voids s on s.id=z.id where z.user_id=u order by z.created_at desc loop if r.reason is not null then outrows:=outrows||jsonb_build_array(jsonb_build_object('id',r.id,'status','voided','reason',r.reason,'period_ref',r.payload->>'period_ref','financial_posting',false));else begin v:=public.zakat_scope_project(u,r.manifest,r.payload);if v is distinct from r.result then raise exception 'Source changed';end if;outrows:=outrows||jsonb_build_array(v||jsonb_build_object('id',r.id));exception when others then outrows:=outrows||jsonb_build_array(jsonb_build_object('id',r.id,'status','source_hold','period_ref',r.payload->>'period_ref','global_liability_authority',false));end;end if;end loop;
 select coalesce(jsonb_agg(jsonb_build_object('id',z.id,'date',z.date,'amount_sar',z.amount::numeric::text,'owner_receipt_status',case when exists(select 1 from public.finova_zakat_owner_receipt_voids v where v.payment_id=z.id) then 'voided' when exists(select 1 from public.finova_zakat_owner_receipt_refs k where k.payment_id=z.id) then 'owner_attested' else 'legacy_original' end,'allocated_to_active_review',exists(select 1 from public.finova_zakat_payment_members k where k.payment_id=z.id and k.user_id=u and not exists(select 1 from public.finova_zakat_scope_voids s where s.id=k.review_id))) order by z.date desc,z.id),'[]') into archive from public.zakat_payments z where z.user_id=u;
 return jsonb_build_object('assessments',outrows,'recorded_payment_archive',archive,'actual_global_zakat_sar',null,'financial_posting',false);end$$;
revoke all on function public.zakat_scope_owner(uuid),public.zakat_scope_amount(text),public.zakat_scope_date(text),public.zakat_scope_docs(jsonb,bytea[]),public.zakat_scope_project(uuid,jsonb,jsonb),public.retain_zakat_scope(uuid,uuid,jsonb,jsonb,bytea[]),public.confirm_zakat_scope(uuid,jsonb,jsonb,bytea[],text),public.void_my_zakat_scope(uuid,text),public.record_my_zakat_receipt_observation(uuid,text,text,text,text,text,boolean),public.void_my_zakat_receipt_observation(uuid,text),public.read_my_zakat_scopes() from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.retain_zakat_scope(uuid,uuid,jsonb,jsonb,bytea[]) to finova_source_custodian;
grant execute on function public.confirm_zakat_scope(uuid,jsonb,jsonb,bytea[],text) to finova_source_reviewer;
grant execute on function public.void_my_zakat_scope(uuid,text),public.record_my_zakat_receipt_observation(uuid,text,text,text,text,text,boolean),public.void_my_zakat_receipt_observation(uuid,text),public.read_my_zakat_scopes() to authenticated;


-- 031 finova_flexible_goals
-- Isolated candidate. Goal planning changes do not alter cash/recorded current.
create table public.finova_goal_controls(user_id uuid primary key references auth.users(id),version bigint not null default 1,house_goal_id uuid references public.goals(id) on delete restrict,house_floor_minor numeric not null default 0 check(house_floor_minor>=0 and trunc(house_floor_minor)=house_floor_minor));
create table public.finova_goal_pause(user_id uuid not null references auth.users(id),goal_id uuid not null references public.goals(id) on delete restrict,paused boolean not null,primary key(user_id,goal_id));
-- Only independent source custody/review may certify a surplus. No exposed write
-- RPC or owner-only invented surplus; a missing/currently invalid certificate holds.
create table public.finova_goal_surplus_proofs(id uuid primary key default gen_random_uuid(),user_id uuid not null references auth.users(id),period_start date not null,cutoff date not null,available_minor numeric not null check(available_minor>=0 and trunc(available_minor)=available_minor),source_sha256 text not null unique check(source_sha256~'^[a-f0-9]{64}$'),independent_review_id uuid not null unique,account_preimage jsonb not null check(jsonb_typeof(account_preimage)='array'),movement_preimage jsonb not null check(jsonb_typeof(movement_preimage)='array'),unique(user_id,period_start));
create table public.finova_goal_events(id uuid primary key default gen_random_uuid(),user_id uuid not null references auth.users(id),request_id uuid not null,kind text not null check(kind in ('plan','allocate','withdraw','reallocate','reverse')),proof_id uuid references public.finova_goal_surplus_proofs(id),from_goal uuid references public.goals(id) on delete restrict,to_goal uuid references public.goals(id) on delete restrict,amount_minor numeric check(amount_minor>0 and trunc(amount_minor)=amount_minor),reverse_id uuid unique references public.finova_goal_events(id),preimage jsonb not null,postimage jsonb not null,created_at timestamptz not null default clock_timestamp(),unique(user_id,request_id));
do $$declare t text;begin foreach t in array array['finova_goal_controls','finova_goal_pause','finova_goal_surplus_proofs','finova_goal_events'] loop execute format('alter table public.%I enable row level security',t);execute format('revoke all on public.%I from public,anon,authenticated,service_role',t);end loop;end$$;
create function public.finova_goal_immutable() returns trigger language plpgsql set search_path='' as $$begin raise exception 'Goal evidence is immutable';end$$;
create trigger goal_events_immutable before update or delete on public.finova_goal_events for each row execute function public.finova_goal_immutable();
create trigger goal_surplus_immutable before update or delete on public.finova_goal_surplus_proofs for each row execute function public.finova_goal_immutable();
create function public.finova_goal_owner() returns uuid language plpgsql stable security definer set search_path='' as $$declare u uuid:=auth.uid();begin if not public.finova_job_owner(u) then raise exception 'Owner-only flexible goals';end if;return u;end$$;
create function public.finova_goal_accounts(u uuid) returns jsonb language sql stable security definer set search_path='' as $$select coalesce(jsonb_agg(to_jsonb(a) order by a.id),'[]') from public.accounts a where a.user_id=u$$;
create function public.finova_goal_movements(u uuid) returns jsonb language sql stable security definer set search_path='' as $$select coalesce(jsonb_agg(to_jsonb(t) order by t.id),'[]') from public.transactions t where t.user_id=u$$;
create function public.finova_goal_active_proof(u uuid) returns public.finova_goal_surplus_proofs language plpgsql stable security definer set search_path='' as $$declare p public.finova_goal_surplus_proofs;d date:=(now() at time zone 'Asia/Riyadh')::date;begin if (select count(*) from public.finova_goal_surplus_proofs x where x.user_id=u and x.cutoff=d)<>1 then return null;end if;select * into p from public.finova_goal_surplus_proofs x where x.user_id=u and x.cutoff=d and x.period_start<=d and x.period_start>d-32 and x.account_preimage=public.finova_goal_accounts(u) and x.movement_preimage=public.finova_goal_movements(u);if not found or exists(select 1 from public.finova_goal_events e where e.user_id=u and e.proof_id is distinct from p.id and e.proof_id is not null group by e.proof_id having sum(case when e.to_goal is not null then e.amount_minor else 0 end-case when e.from_goal is not null then e.amount_minor else 0 end)<>0) then return null;end if;return p;end$$;
create function public.finova_goal_balance(u uuid,p uuid,g uuid) returns numeric language sql stable security definer set search_path='' as $$select coalesce(sum(case when e.to_goal=g then e.amount_minor else 0 end-case when e.from_goal=g then e.amount_minor else 0 end),0) from public.finova_goal_events e where e.user_id=u and e.proof_id=p and e.kind<>'plan' and (e.from_goal=g or e.to_goal=g)$$;
create function public.read_my_finova_flexible_goals() returns jsonb language plpgsql stable security definer set search_path='' as $$declare u uuid:=public.finova_goal_owner();c public.finova_goal_controls;p public.finova_goal_surplus_proofs;g record;outv jsonb:='[]';r jsonb;total numeric:=0;begin select * into c from public.finova_goal_controls where user_id=u;p:=public.finova_goal_active_proof(u);
 for g in select * from public.goals where user_id=u order by id loop
 r:=to_jsonb(g);outv:=outv||jsonb_build_array(jsonb_build_object('id',g.id,'name',g.name,'target_minor',trim_scale(g.target_amount*100)::text,'recorded_current_minor',trim_scale(g.current_amount*100)::text,'deadline',g.deadline,'priority',coalesce(r->>'priority','Medium'),'paused',coalesce((select x.paused from public.finova_goal_pause x where x.user_id=u and x.goal_id=g.id),false),'house',c.house_goal_id=g.id,'reserved_minor',case when p.id is null then null else trim_scale(public.finova_goal_balance(u,p.id,g.id))::text end,'preimage',r::text));
 if p.id is not null then total:=total+public.finova_goal_balance(u,p.id,g.id);end if;end loop;
 return jsonb_build_object('version',coalesce(c.version,0)::text,'goals',outv,'actual_funding_status',case when p.id is null then 'held' else 'source_reviewed_virtual_reservation' end,'verified_surplus_minor',case when p.id is null then null else trim_scale(p.available_minor)::text end,'unallocated_minor',case when p.id is null then null else trim_scale(p.available_minor-total)::text end,'proof_id',p.id,'house_floor_minor',case when c.house_goal_id is null then null else trim_scale(c.house_floor_minor)::text end,'reservation_events',coalesce((select jsonb_agg(jsonb_build_object('id',e.id,'kind',e.kind,'from_goal',e.from_goal,'to_goal',e.to_goal,'amount_minor',trim_scale(e.amount_minor)::text,'proof_id',e.proof_id,'reversed',exists(select 1 from public.finova_goal_events r where r.reverse_id=e.id)) order by e.created_at) from public.finova_goal_events e where e.user_id=u and e.proof_id is not null),'[]'::jsonb),'financial_posting',false,'cash_transfer',false,'recorded_progress_is_verified_cash',false);
end$$;
create function public.change_my_finova_goal(p_version text,p_request uuid,p_action text,p_goal uuid,p_preimage text,p_name text,p_target_minor text,p_deadline text,p_priority text,p_paused boolean,p_house_floor_minor text) returns jsonb language plpgsql security definer set search_path='' as $$declare u uuid:=public.finova_goal_owner();c public.finova_goal_controls;g public.goals;pre jsonb;post jsonb;newid uuid;amt numeric;floor_ numeric;begin
 perform pg_advisory_xact_lock(hashtextextended(u::text,0));select * into c from public.finova_goal_controls where user_id=u for update;
 if exists(select 1 from public.finova_goal_events where user_id=u and request_id=p_request) then raise exception 'Duplicate request: reload current goal state';end if;
 if p_request is null or p_version is distinct from coalesce(c.version,0)::text then raise exception 'Stale goal version';end if;
 if p_action not in('create','edit','pause','house') then raise exception 'Invalid goal action';end if;
 if p_action<>'create' then select * into g from public.goals where id=p_goal and user_id=u for update;if not found or to_jsonb(g)::text is distinct from p_preimage then raise exception 'Stale goal record';end if;pre:=to_jsonb(g);newid:=g.id;end if;
 if p_action in('create','edit') then
 if trim(coalesce(p_name,''))='' or length(p_name)>150 or coalesce(p_target_minor,'')!~'^[1-9][0-9]{0,19}$' or public.finova_threshold_date(p_deadline) is null or p_priority not in('High','Medium','Low') then raise exception 'Invalid exact planning fields';end if;
 amt:=p_target_minor::numeric/100;
 if p_action='create' then newid:=gen_random_uuid();insert into public.goals(id,user_id,name,target_amount,current_amount,deadline,priority) values(newid,u,trim(p_name),amt,0,p_deadline::date,p_priority) returning * into g;
 else
 -- Do not reduce an existing planning target below any outstanding reviewed reservation, including a held prior proof.
 if exists(select 1 from public.finova_goal_events e where e.user_id=u and e.proof_id is not null and (e.from_goal=newid or e.to_goal=newid) group by e.proof_id having sum(case when e.to_goal=newid then e.amount_minor else 0 end-case when e.from_goal=newid then e.amount_minor else 0 end)>p_target_minor::numeric) then raise exception 'Target below outstanding reviewed reservation';end if;
 update public.goals set name=trim(p_name),target_amount=amt,deadline=p_deadline::date,priority=p_priority where id=newid and user_id=u returning * into g;end if;
 elsif p_action='pause' then if p_paused is null then raise exception 'Missing pause state';end if;
 if c.house_goal_id=newid and p_paused then raise exception 'Protected house goal cannot pause until protection explicitly changed';end if;
 insert into public.finova_goal_pause values(u,newid,p_paused) on conflict(user_id,goal_id) do update set paused=excluded.paused;
 else if coalesce(p_house_floor_minor,'')!~'^[1-9][0-9]{0,19}$' then raise exception 'Invalid house protection';end if;floor_:=p_house_floor_minor::numeric;if exists(select 1 from public.finova_goal_pause where user_id=u and goal_id=newid and paused) then raise exception 'House goal is paused';end if;end if;
 insert into public.finova_goal_controls(user_id,version,house_goal_id,house_floor_minor) values(u,coalesce(c.version,0)+1,case when p_action='house' then newid else c.house_goal_id end,case when p_action='house' then floor_ else coalesce(c.house_floor_minor,0) end) on conflict(user_id) do update set version=excluded.version,house_goal_id=excluded.house_goal_id,house_floor_minor=excluded.house_floor_minor;
 post:=to_jsonb(g);insert into public.finova_goal_events(user_id,request_id,kind,preimage,postimage) values(u,p_request,'plan',coalesce(pre,'null'::jsonb),jsonb_build_object('goal',post,'action',p_action,'pause',p_paused,'house_floor_minor',p_house_floor_minor));
 return public.read_my_finova_flexible_goals();end$$;
create function public.reserve_my_finova_goal(p_version text,p_request uuid,p_kind text,p_proof uuid,p_from uuid,p_to uuid,p_minor text,p_reverse uuid) returns jsonb language plpgsql security definer set search_path='' as $$declare u uuid:=public.finova_goal_owner();c public.finova_goal_controls;p public.finova_goal_surplus_proofs;e public.finova_goal_events;amt numeric;f uuid:=p_from;t uuid:=p_to;total numeric;house numeric;beforef numeric;beforet numeric;afterhouse numeric;aftertotal numeric;begin
 perform pg_advisory_xact_lock(hashtextextended(u::text,0));select * into c from public.finova_goal_controls where user_id=u for update;
 if exists(select 1 from public.finova_goal_events where user_id=u and request_id=p_request) then raise exception 'Duplicate request: reload current goal state';end if;
 if p_request is null or p_version is distinct from coalesce(c.version,0)::text then raise exception 'Stale goal version';end if;
 p:=public.finova_goal_active_proof(u);if p.id is null or p.id is distinct from p_proof then raise exception 'Current independently reviewed surplus unavailable';end if;
 if p_kind='reverse' then select * into e from public.finova_goal_events where id=p_reverse and user_id=u and proof_id=p.id and kind in('allocate','withdraw','reallocate');if not found or exists(select 1 from public.finova_goal_events where reverse_id=e.id) then raise exception 'Invalid or duplicate reversal';end if;amt:=e.amount_minor;f:=e.to_goal;t:=e.from_goal;
 else if p_reverse is not null or coalesce(p_minor,'')!~'^[1-9][0-9]{0,19}$' or not((p_kind='allocate' and f is null and t is not null) or(p_kind='withdraw' and f is not null and t is null) or(p_kind='reallocate' and f is not null and t is not null and f<>t)) then raise exception 'Invalid reservation action';end if;amt:=p_minor::numeric;end if;
 if f is not null and not exists(select 1 from public.goals where user_id=u and id=f) or t is not null and not exists(select 1 from public.goals where user_id=u and id=t) then raise exception 'Unknown goal';end if;
 if t is not null and exists(select 1 from public.finova_goal_pause where user_id=u and goal_id=t and paused) then raise exception 'Destination goal paused';end if;
 beforef:=public.finova_goal_balance(u,p.id,f);beforet:=public.finova_goal_balance(u,p.id,t);if f is not null and beforef<amt then raise exception 'Reservation shortfall';end if;
 select coalesce(sum(public.finova_goal_balance(u,p.id,id)),0) into total from public.goals where user_id=u;
 aftertotal:=total+(case when f is null then amt else 0 end)-(case when t is null then amt else 0 end);if t is not null and beforet+amt>(select target_amount*100 from public.goals where id=t and user_id=u) then raise exception 'Target reservation limit';end if;if aftertotal<0 or aftertotal>p.available_minor then raise exception 'Verified surplus exhausted';end if;
 if c.house_goal_id is null then raise exception 'Confirm house protection before funding';end if;
 house:=public.finova_goal_balance(u,p.id,c.house_goal_id);afterhouse:=house+case when t=c.house_goal_id then amt else 0 end-case when f=c.house_goal_id then amt else 0 end;
 if (t is distinct from c.house_goal_id and t is not null and afterhouse<least(c.house_floor_minor,p.available_minor)) or (f=c.house_goal_id and afterhouse<least(c.house_floor_minor,p.available_minor)) then raise exception 'Protected house reservation';end if;
 insert into public.finova_goal_events(user_id,request_id,kind,proof_id,from_goal,to_goal,amount_minor,reverse_id,preimage,postimage) values(u,p_request,p_kind,p.id,f,t,amt,p_reverse,jsonb_build_object('from_minor',beforef,'to_minor',beforet,'total_minor',total,'house_minor',house),jsonb_build_object('total_minor',aftertotal,'house_minor',afterhouse));
 update public.finova_goal_controls set version=version+1 where user_id=u;
 return public.read_my_finova_flexible_goals();end$$;
revoke all on function public.finova_goal_immutable(),public.finova_goal_owner(),public.finova_goal_accounts(uuid),public.finova_goal_movements(uuid),public.finova_goal_active_proof(uuid),public.finova_goal_balance(uuid,uuid,uuid),public.read_my_finova_flexible_goals(),public.change_my_finova_goal(text,uuid,text,uuid,text,text,text,text,text,boolean,text),public.reserve_my_finova_goal(text,uuid,text,uuid,uuid,uuid,text,uuid) from public,anon,authenticated,service_role;
grant execute on function public.read_my_finova_flexible_goals(),public.change_my_finova_goal(text,uuid,text,uuid,text,text,text,text,text,boolean,text),public.reserve_my_finova_goal(text,uuid,text,uuid,uuid,uuid,text,uuid) to authenticated;


-- 032 recovered_provider_native_observations
-- TEST ONLY. Native source observations from provider holdings or independently reviewed
-- original provider report. No book accounting, capital, valuation or source history mutation.
do $$begin if not exists(select 1 from pg_roles where rolname='finova_source_custodian') then create role finova_source_custodian nologin;end if;if not exists(select 1 from pg_roles where rolname='finova_source_reviewer') then create role finova_source_reviewer nologin;end if;end$$;
grant usage on schema auth to finova_source_custodian,finova_source_reviewer;
grant execute on function auth.uid() to finova_source_custodian,finova_source_reviewer;
create table public.recovered_provider_native_observations(
 id uuid primary key,user_id uuid not null references auth.users(id),source_type text not null,source_identity text not null,source_sha256 text not null,manifest jsonb not null,payload jsonb not null,
 result jsonb not null,digest text not null,intake_actor uuid not null references auth.users(id),created_at timestamptz not null default now(),
 unique(user_id,source_type,source_identity),unique(user_id,digest),check(user_id<>intake_actor));
create table public.recovered_provider_native_confirmations(
 observation_id uuid primary key references public.recovered_provider_native_observations(id),reviewer_actor uuid not null references auth.users(id),digest text not null,reviewed_at timestamptz not null default now());
alter table public.recovered_provider_native_observations enable row level security;
alter table public.recovered_provider_native_confirmations enable row level security;
revoke all on public.recovered_provider_native_observations,public.recovered_provider_native_confirmations from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create trigger immutable_recovered_provider_native_observation before update or delete on public.recovered_provider_native_observations for each row execute function public.deny_exact_execution_evidence_mutation();
create trigger immutable_recovered_provider_native_confirmation before update or delete on public.recovered_provider_native_confirmations for each row execute function public.deny_exact_execution_evidence_mutation();

create function public.rpn_amount(v jsonb,k text) returns numeric language plpgsql immutable set search_path='' as $$
declare s text:=v->>k;
begin if jsonb_typeof(v->k) is distinct from 'number' and jsonb_typeof(v->k) is distinct from 'string' or coalesce(s,'')!~'^-?[0-9]{1,18}(\.[0-9]{1,18})?$' then raise exception 'Exact native decimal missing: %',k;end if;return s::numeric;end$$;
revoke all on function public.rpn_amount(jsonb,text) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;

create function public.rpn_project(u uuid,m jsonb,p jsonb) returns jsonb language plpgsql stable security definer set search_path='' as $$
declare st text:=m->>'source_type';port jsonb;sumv jsonb;rowv jsonb;mapv jsonb;h record;a record;source_symbol text;source_key text;qty numeric;price numeric;avg_price numeric;cost numeric;market numeric;reported numeric;source_total_market numeric;source_total_cost numeric;source_cash numeric;source_total numeric;source_reported numeric;computed numeric;sum_market numeric:=0;sum_cost numeric:=0;sum_reported numeric:=0;count_pos int:=0;seen text[]:='{}';book_ids uuid[]:='{}';book_ports uuid[]:='{}';out_positions jsonb:='[]';cash_rows jsonb:='[]';date_basis text;asof text;disclaimer text;ref text;curr text;blocked numeric;hold_source text;shared_cash numeric;
begin
 if u is null or jsonb_typeof(m) is distinct from 'object' or jsonb_typeof(p) is distinct from 'object' or m->>'scope' is distinct from 'reviewed_native_provider_observation_no_economics' or st not in('local_brokerage','asset_management','international_brokerage','crowdfunding','interactive_brokers','managed_report') or p->>'source' is distinct from st or coalesce(m->>'source_sha256','')!~'^[0-9a-f]{64}$' then raise exception 'Exact native source observation scope required';end if;
 if st='managed_report' then
   asof:=p->>'observed_at';date_basis:='provider_report_observation';ref:=m->>'source_sha256';disclaimer:=p->>'disclaimerAr';
   if coalesce(asof,'')!~'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}\+\d{2}:\d{2}$' or m->>'source_identity' is distinct from m->>'source_sha256' or p->>'currency'<>'SAR' or jsonb_typeof(p->'portfolios') is distinct from 'array' or jsonb_array_length(p->'portfolios') not between 1 and 100 or jsonb_typeof(m->'book_map') is distinct from 'array' or jsonb_array_length(m->'book_map')<>jsonb_array_length(p->'portfolios') then raise exception 'Dated original native managed portfolio report required';end if;
   for rowv in select value from jsonb_array_elements(p->'portfolios') loop
     source_key:=rowv->>'source_row';if coalesce(source_key,'')!~'^[0-9]{1,6}$' or source_key=any(seen) or coalesce(rowv->>'label','')='' or rowv->>'currency'<>'SAR' then raise exception 'Distinct native report portfolio identity required';end if;seen:=array_append(seen,source_key);
     market:=public.rpn_amount(rowv,'value');if market<0 or rowv ? 'quantity' or rowv ? 'cost' or rowv ? 'cash' then raise exception 'Report observation cannot infer fund units, basis or allocated cash';end if;
     if (select count(*) from jsonb_array_elements(m->'book_map') z where z->>'source_key'=source_key)<>1 then raise exception 'Exact reviewed managed portfolio crosswalk required';end if;
     select value into mapv from jsonb_array_elements(m->'book_map') where value->>'source_key'=source_key;
     select h0.id,h0.symbol,h0.quantity,h0.avg_cost,h0.current_value,h0.price_updated_at,h0.updated_at,h0.holding_type,ip.id portfolio_id,ip.name portfolio_name,ip.currency,ac.id account_id,ac.balance into h from public.holdings h0 join public.investment_portfolios ip on ip.id=h0.portfolio_id and ip.user_id=h0.user_id join public.accounts ac on ac.id=ip.account_id and ac.user_id=ip.user_id where h0.id=(mapv->>'holding_id')::uuid and h0.user_id=u and ip.id=(mapv->>'portfolio_id')::uuid and ac.id=(m->>'book_account_id')::uuid and ac.type='Investment' and coalesce(trim(ac.owner),'')='' and coalesce(trim(ip.owner),'')='' and not exists(select 1 from public.account_shares s where s.account_id=ac.id);
     if not found or h.holding_type is distinct from 'manual_fund' or h.symbol is distinct from mapv->>'book_symbol' or h.currency is distinct from mapv->>'book_currency' or h.quantity is distinct from (mapv->>'expected_book_quantity')::numeric or h.updated_at is distinct from (mapv->>'expected_book_version')::timestamptz or h.id=any(book_ids) or h.portfolio_id=any(book_ports) then raise exception 'Managed portfolio source book identity or preimage changed';end if;
     book_ids:=array_append(book_ids,h.id);book_ports:=array_append(book_ports,h.portfolio_id);sum_market:=sum_market+market;count_pos:=count_pos+1;
     out_positions:=out_positions||jsonb_build_array(jsonb_build_object('source_key',source_key,'label',rowv->>'label','native_currency','SAR','source_value',market::text,'book_currency',h.currency,'book_quantity',h.quantity::text,'book_unit_is_manual_placeholder',true,'book_previous_mark',h.current_value::text,'book_mark_timestamp',h.price_updated_at,'capital_available',false,'roi_available',false));
   end loop;
   source_total:=public.rpn_amount(p,'total_value');if source_total<>sum_market then raise exception 'Managed report exact value total mismatch';end if;
   return jsonb_build_object('status','source_native_dated_observation','source_type',st,'source_identity',ref,'as_of',asof,'time_basis',date_basis,'source_currency','SAR','source_total',source_total::text,'positions',out_positions,'position_count',count_pos,'disclaimer_ar',disclaimer,'cash_allocation_available',false,'capital_available',false,'complete_roi_available',false,'financial_posting',false,'source_history_complete',false,'raw_response_http_signature',false);
 end if;
 asof:=p->>'asOf';ref:=p->>'reference';date_basis:='provider_fetch_time_not_market_timestamp';disclaimer:=p->>'disclaimerAr';
 if coalesce(asof,'')!~'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d{1,9})?Z$' or coalesce(ref,'')!~'^[0-9a-f-]{36}$' or ref is distinct from m->>'source_identity' or coalesce(disclaimer,'')='' or jsonb_typeof(p->'found') is distinct from 'boolean' then raise exception 'Original native connector reference and fetch time required';end if;
 if st='interactive_brokers' and p->>'found'='false' and p->>'reason'='NO_HOLDINGS_FOUND' and p->'positions'='[]'::jsonb and coalesce(p->>'noteAr','')<>'' and p->'ledger' is null then
   return jsonb_build_object('status','source_native_dated_observation','source_type',st,'source_identity',ref,'as_of',asof,'time_basis',date_basis,'source_reason',p->>'reason','source_note_ar',p->>'noteAr','disclaimer_ar',disclaimer,'account_existence_proven',false,'source_history_complete',false,'complete_roi_available',false,'financial_posting',false);
 end if;
 if st='international_brokerage' and p->>'found'='true' and p->>'reason'='NO_POSITIONS' and p->'positions'='[]'::jsonb and jsonb_typeof(p->'accounts')='array' and jsonb_array_length(p->'accounts') between 1 and 100 and coalesce(p->>'noteAr','')<>'' then
   for rowv in select value from jsonb_array_elements(p->'accounts') loop
     curr:=rowv->>'currency';if coalesce(curr,'')!~'^[A-Z]{3}$' or curr=any(seen) then raise exception 'Unique exact native currency cash observation required';end if;seen:=array_append(seen,curr);
     cash_rows:=cash_rows||jsonb_build_array(jsonb_build_object('currency',curr,'source_cash',public.rpn_amount(rowv,'balance')::text,'source_buying_power',public.rpn_amount(rowv,'buyingPower')::text));
   end loop;
   return jsonb_build_object('status','source_native_dated_observation','source_type',st,'source_identity',ref,'as_of',asof,'time_basis',date_basis,'source_reason',p->>'reason','source_note_ar',p->>'noteAr','disclaimer_ar',disclaimer,'positions','[]'::jsonb,'position_count',0,'native_cash',cash_rows,'source_history_complete',false,'complete_roi_available',false,'financial_posting',false,'fx_inferred',false);
 end if;
 if st='crowdfunding' and p->>'found'='true' and p->>'reason'='NO_POSITIONS' and coalesce(p->>'noteAr','')<>'' and jsonb_typeof(p->'portfolios')='array' and jsonb_array_length(p->'portfolios')=1 and p->'portfolios'->0->'holdings'='[]'::jsonb and p->'portfolios'->0->>'currency'='SAR' then
   sumv:=p->'summary';port:=p->'portfolios'->0->'totalsSar';
   if public.rpn_amount(sumv,'totalValue')<>0 or public.rpn_amount(sumv,'totalMarketValue')<>0 or public.rpn_amount(sumv,'totalCost')<>0 or public.rpn_amount(sumv,'cashBalance')<>0 or public.rpn_amount(port,'totalValue')<>0 or public.rpn_amount(port,'totalMarketValue')<>0 or public.rpn_amount(port,'totalCost')<>0 or public.rpn_amount(port,'cashBalance')<>0 then raise exception 'Empty portfolio source not zero in all required fields';end if;
   return jsonb_build_object('status','source_native_dated_observation','source_type',st,'source_identity',ref,'as_of',asof,'time_basis',date_basis,'source_reason',p->>'reason','source_note_ar',p->>'noteAr','disclaimer_ar',disclaimer,'positions','[]'::jsonb,'position_count',0,'source_currency','SAR','source_cash','0','source_total','0','source_history_complete',false,'complete_roi_available',false,'financial_posting',false);
 end if;
 if st not in('local_brokerage','asset_management') or p->>'found'<>'true' or p->>'reason' is not null or jsonb_typeof(p->'portfolios') is distinct from 'array' or jsonb_array_length(p->'portfolios')<>1 or jsonb_typeof(p->'portfolios'->0->'holdings') is distinct from 'array' or jsonb_array_length(p->'portfolios'->0->'holdings') not between 1 and 2000 or jsonb_typeof(m->'book_map') is distinct from 'array' or jsonb_array_length(m->'book_map')<>jsonb_array_length(p->'portfolios'->0->'holdings') then raise exception 'Unsupported or incomplete native provider scope; no book valuation derived';end if;
 port:=p->'portfolios'->0;sumv:=p->'summary';
 source_total_market:=public.rpn_amount(sumv,'totalMarketValue');source_total_cost:=public.rpn_amount(sumv,'totalCost');source_cash:=public.rpn_amount(sumv,'cashBalance');source_total:=public.rpn_amount(sumv,'totalValue');source_reported:=public.rpn_amount(sumv,'unrealizedGainLoss');
 if source_total_market<0 or source_total_cost<0 or source_cash<0 or source_total<>source_total_market+source_cash then raise exception 'Exact provider portfolio total differs';end if;
 if st='local_brokerage' then
   if port->'cash'->>'currency' is distinct from 'SAR' or public.rpn_amount(port->'totals','marketValue')<>source_total_market or public.rpn_amount(port->'totals','totalCost')<>source_total_cost or public.rpn_amount(port->'totals','totalValue')<>source_total or public.rpn_amount(port->'totals','totalCash')<>source_cash or public.rpn_amount(port->'cash','cashBalance')<>source_cash or public.rpn_amount(port->'totals','totalGainLoss')<>source_reported then raise exception 'Local portfolio exact native totals differ';end if;
   blocked:=public.rpn_amount(sumv,'blockedAmount');if blocked<0 or blocked>source_cash or blocked<>public.rpn_amount(port->'cash','blockedAmount') then raise exception 'Provider blocked cash source differs';end if;
 else
   if port->>'currency' is distinct from 'SAR' or port->'totalsSar' is distinct from port->'totalsInPortfolioCurrency' or public.rpn_amount(port->'totalsSar','totalMarketValue')<>source_total_market or public.rpn_amount(port->'totalsSar','totalCost')<>source_total_cost or public.rpn_amount(port->'totalsSar','totalValue')<>source_total or public.rpn_amount(port->'totalsSar','cashBalance')<>source_cash or public.rpn_amount(port->'totalsSar','unrealizedGainLoss')<>source_reported then raise exception 'Exact native fund totals differ';end if;
 end if;
 for rowv in select value from jsonb_array_elements(port->'holdings') loop
   if rowv->>'currency' is distinct from 'SAR' then raise exception 'Native SAR securities only; FX not inferred';end if;
   if st='local_brokerage' then source_symbol:=rowv->>'securityCode';qty:=public.rpn_amount(rowv,'quantity');price:=public.rpn_amount(rowv,'marketPrice');avg_price:=public.rpn_amount(rowv,'averageCostPrice');cost:=public.rpn_amount(rowv,'costValue');reported:=public.rpn_amount(rowv,'gainLoss');hold_source:=rowv->>'name';
   else source_symbol:=rowv->>'symbol';qty:=public.rpn_amount(rowv,'units');price:=public.rpn_amount(rowv,'unitMarketPrice');avg_price:=public.rpn_amount(rowv,'unitCostPrice');cost:=public.rpn_amount(rowv,'totalCost');reported:=public.rpn_amount(rowv,'unrealizedGainLoss');hold_source:=coalesce(rowv->>'arabicProductName',rowv->>'productName');if public.rpn_amount(rowv,'exchangeRate')<>1 then raise exception 'Native SAR fund source exchange rate differs';end if;end if;
   market:=public.rpn_amount(rowv,'marketValue');if coalesce(source_symbol,'')!~'^[A-Za-z0-9.\-]{1,30}$' or source_symbol=any(seen) or qty<0 or price<0 or avg_price<0 or cost<0 or market<0 or qty*price<>market then raise exception 'Distinct exact native position quantity/price/value required';end if;seen:=array_append(seen,source_symbol);
   if (select count(*) from jsonb_array_elements(m->'book_map') z where z->>'source_key'=source_symbol)<>1 then raise exception 'Exact reviewed source position crosswalk required';end if;
   select value into mapv from jsonb_array_elements(m->'book_map') where value->>'source_key'=source_symbol;
   select h0.id,h0.symbol,h0.quantity,h0.avg_cost,h0.updated_at,ip.id portfolio_id,ip.currency,ac.id account_id,ac.balance into h from public.holdings h0 join public.investment_portfolios ip on ip.id=h0.portfolio_id and ip.user_id=h0.user_id join public.accounts ac on ac.id=ip.account_id and ac.user_id=ip.user_id where h0.id=(mapv->>'holding_id')::uuid and h0.user_id=u and ip.id=(m->>'book_portfolio_id')::uuid and ac.id=(m->>'book_account_id')::uuid and ac.type='Investment' and coalesce(trim(ac.owner),'')='' and coalesce(trim(ip.owner),'')='' and ip.currency='SAR' and not exists(select 1 from public.account_shares s where s.account_id=ac.id);
   if not found or h.symbol is distinct from mapv->>'book_symbol' or h.quantity is distinct from (mapv->>'expected_book_quantity')::numeric or h.updated_at is distinct from (mapv->>'expected_book_version')::timestamptz or h.id=any(book_ids) then raise exception 'Source position book crosswalk identity or preimage changed';end if;
   book_ids:=array_append(book_ids,h.id);sum_market:=sum_market+market;sum_cost:=sum_cost+cost;sum_reported:=sum_reported+reported;count_pos:=count_pos+1;
   out_positions:=out_positions||jsonb_build_array(jsonb_build_object('source_key',source_symbol,'label',hold_source,'native_currency','SAR','source_quantity',qty::text,'book_quantity',h.quantity::text,'quantity_difference',(qty-h.quantity)::text,'source_price',price::text,'source_reported_displayed_average_cost',avg_price::text,'source_reported_cost_value',cost::text,'source_market_value',market::text,'source_reported_unrealized',reported::text,'computed_market_less_source_cost',(market-cost)::text,'source_reported_minus_computed',(reported-market+cost)::text));
 end loop;
 if count_pos<>(select count(*) from public.holdings h0 where h0.user_id=u and h0.portfolio_id=(m->>'book_portfolio_id')::uuid) or sum_market<>source_total_market or sum_cost<>source_total_cost then raise exception 'Native source position scope or exact total mismatch';end if;
 select balance into shared_cash from public.accounts where id=(m->>'book_account_id')::uuid and user_id=u;
 computed:=source_total_market-source_total_cost;
 return jsonb_build_object('status','source_native_dated_observation','source_type',st,'source_identity',ref,'as_of',asof,'time_basis',date_basis,'source_currency','SAR','source_total',source_total::text,'source_market_value',source_total_market::text,'source_reported_cost_value',source_total_cost::text,'source_cash',source_cash::text,'source_blocked_cash',case when blocked is null then null else blocked::text end,'source_reported_unrealized',source_reported::text,'computed_market_less_source_cost',computed::text,'source_reported_minus_computed',(source_reported-computed)::text,'source_position_reported_sum',sum_reported::text,'positions',out_positions,'position_count',count_pos,'disclaimer_ar',disclaimer,'shared_book_cash_observation',shared_cash::text,'shared_book_cash_not_attributed',true,'capital_available',false,'cash_allocation_available',false,'source_history_complete',false,'complete_roi_available',false,'financial_posting',false,'fx_inferred',false);
end$$;
revoke all on function public.rpn_project(uuid,jsonb,jsonb) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;

create function public.retain_recovered_provider_native_observation(p_id uuid,p_owner uuid,p_manifest jsonb,p_payload jsonb,p_source_bytes bytea,p_digest text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid();r jsonb;digest text;old public.recovered_provider_native_observations%rowtype;
begin
 digest:=encode(sha256(convert_to(jsonb_build_array(p_manifest,p_payload)::text,'UTF8')),'hex');
 if actor is null or actor=p_owner or p_id is null or p_source_bytes is null or octet_length(p_source_bytes) not between 1 and 20000000 or encode(sha256(p_source_bytes),'hex') is distinct from p_manifest->>'source_sha256' or digest is distinct from p_digest then raise exception 'Exact source bytes and reviewed manifest required';end if;
 if p_manifest->>'source_type'<>'managed_report' and convert_from(p_source_bytes,'UTF8')::jsonb is distinct from p_payload then raise exception 'Exact captured connector payload required';end if;
 r:=public.rpn_project(p_owner,p_manifest,p_payload);
 perform pg_advisory_xact_lock(hashtextextended(p_owner::text||(p_manifest->>'source_type'),221747));
 select * into old from public.recovered_provider_native_observations where id=p_id or (user_id=p_owner and source_type=p_manifest->>'source_type' and source_identity=p_manifest->>'source_identity');
 if found then if old.id=p_id and old.user_id=p_owner and old.intake_actor=actor and old.digest=digest and old.result=r then return jsonb_build_object('status','already_retained','financial_posting',false);end if;raise exception 'Conflicting provider source reference';end if;
 insert into public.recovered_provider_native_observations(id,user_id,source_type,source_identity,source_sha256,manifest,payload,result,digest,intake_actor) values(p_id,p_owner,p_manifest->>'source_type',p_manifest->>'source_identity',p_manifest->>'source_sha256',p_manifest,p_payload,r,digest,actor);
 return jsonb_build_object('status','retained_native_source_observation','financial_posting',false);
end$$;
revoke all on function public.retain_recovered_provider_native_observation(uuid,uuid,jsonb,jsonb,bytea,text) from public,anon,authenticated,service_role,finova_source_reviewer;
grant execute on function public.retain_recovered_provider_native_observation(uuid,uuid,jsonb,jsonb,bytea,text) to finova_source_custodian;

create function public.confirm_recovered_provider_native_observation(p_id uuid,p_manifest jsonb,p_payload jsonb,p_source_bytes bytea,p_digest text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid();old public.recovered_provider_native_observations%rowtype;r jsonb;prior public.recovered_provider_native_confirmations%rowtype;
begin
 select * into old from public.recovered_provider_native_observations where id=p_id for update;
 if not found or actor is null or actor in(old.user_id,old.intake_actor) or p_source_bytes is null or encode(sha256(p_source_bytes),'hex') is distinct from old.source_sha256 or p_manifest is distinct from old.manifest or p_payload is distinct from old.payload or p_digest is distinct from old.digest or encode(sha256(convert_to(jsonb_build_array(p_manifest,p_payload)::text,'UTF8')),'hex') is distinct from old.digest then raise exception 'Separate exact source confirmation required';end if;
 if old.source_type<>'managed_report' and convert_from(p_source_bytes,'UTF8')::jsonb is distinct from p_payload then raise exception 'Exact captured connector payload required';end if;
 r:=public.rpn_project(old.user_id,p_manifest,p_payload);if r is distinct from old.result then raise exception 'Reviewed source scope changed';end if;
 select * into prior from public.recovered_provider_native_confirmations where observation_id=p_id;
 if found and (prior.reviewer_actor<>actor or prior.digest<>old.digest) then raise exception 'Conflicting source confirmation';end if;
 if not found then insert into public.recovered_provider_native_confirmations values(p_id,actor,old.digest,now());end if;
 return r||jsonb_build_object('persisted',true,'observation_id',p_id);
end$$;
revoke all on function public.confirm_recovered_provider_native_observation(uuid,jsonb,jsonb,bytea,text) from public,anon,authenticated,service_role,finova_source_custodian;
grant execute on function public.confirm_recovered_provider_native_observation(uuid,jsonb,jsonb,bytea,text) to finova_source_reviewer;

create function public.read_my_recovered_provider_native_observations() returns jsonb language plpgsql stable security definer set search_path='' as $$
declare u uuid:=auth.uid();o public.recovered_provider_native_observations%rowtype;r jsonb;outrows jsonb:='[]';
begin
 if u is null or not exists(select 1 from public.users where id=u and lower(trim(role))='admin' and approved and not signup_rejected) then raise exception 'Approved owner admin required';end if;
 for o in select distinct on(s.source_type) s.* from public.recovered_provider_native_observations s join public.recovered_provider_native_confirmations c on c.observation_id=s.id and c.digest=s.digest and c.reviewer_actor<>s.intake_actor and c.reviewer_actor<>s.user_id where s.user_id=u order by s.source_type,s.result->>'as_of' desc,s.created_at desc loop
  begin r:=public.rpn_project(o.user_id,o.manifest,o.payload);if r is distinct from o.result then raise exception 'Stale source-book crosswalk';end if;outrows:=outrows||jsonb_build_array(r||jsonb_build_object('observation_id',o.id));
  exception when others then outrows:=outrows||jsonb_build_array(jsonb_build_object('observation_id',o.id,'source_type',o.source_type,'status','source_observation_scope_stale','financial_posting',false));end;
 end loop;return outrows;
end$$;
revoke all on function public.read_my_recovered_provider_native_observations() from public,anon,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.read_my_recovered_provider_native_observations() to authenticated;


-- 033 finova_issuer_equity_workbook_observations
-- TEST ONLY. Source-only exact equity workbook observation, not a complete broker ledger.
create table public.finova_issuer_equity_workbook_reviews(id uuid primary key,user_id uuid not null references auth.users(id),intake_actor uuid not null references auth.users(id),manifest jsonb not null,payload jsonb not null,result jsonb not null,digest text not null,document_sha text not null,created_at timestamptz not null default clock_timestamp(),unique(user_id,document_sha),check(user_id<>intake_actor));
create table public.finova_issuer_equity_workbook_confirmations(id uuid primary key references public.finova_issuer_equity_workbook_reviews(id),reviewer_actor uuid not null references auth.users(id),digest text not null);
alter table public.finova_issuer_equity_workbook_reviews enable row level security;alter table public.finova_issuer_equity_workbook_confirmations enable row level security;
revoke all on public.finova_issuer_equity_workbook_reviews,public.finova_issuer_equity_workbook_confirmations from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create trigger deny_equity_workbook_review_mutation before update or delete on public.finova_issuer_equity_workbook_reviews for each row execute function public.deny_exact_execution_evidence_mutation();
create trigger deny_equity_workbook_confirmation_mutation before update or delete on public.finova_issuer_equity_workbook_confirmations for each row execute function public.deny_exact_execution_evidence_mutation();
create function public.finova_issuer_equity_workbook_project(u uuid,m jsonb,p jsonb) returns jsonb language plpgsql stable security definer set search_path='' as $$declare a public.accounts%rowtype;ip public.investment_portfolios%rowtype;h record;x jsonb;b jsonb;ids uuid[]:='{}';outside uuid[]:='{}';symbols text[]:='{}';source_rows int[]:='{}';q numeric;avg_ numeric;cost numeric;price numeric;mark numeric;pl numeric;rate numeric;n int;sumcost numeric:=0;summark numeric:=0;sumpl numeric:=0;positions jsonb:='[]';not_covered jsonb:='[]';bookfp text;begin
 if u is null or m->>'scope' is distinct from 'issuer_equity_workbook_only_no_financial_posting' or m->>'source_type' is distinct from 'riyad_capital_equities' or coalesce(m->>'document_sha','')!~'^[a-f0-9]{64}$' or m->>'time_basis' is distinct from 'workbook_export_label_not_market_timestamp' or coalesce(m->>'observed_at','')!~'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}$' or (m->>'observed_at')::timestamp::date>timezone('Asia/Riyadh',now())::date or p->>'currency' is distinct from 'SAR' or coalesce(p->>'worksheet','')='' or jsonb_typeof(p->'rows') is distinct from 'array' or jsonb_array_length(p->'rows') not between 1 and 1000 or jsonb_typeof(m->'book_map') is distinct from 'array' or jsonb_typeof(m->'excluded_book_holdings') is distinct from 'array' then raise exception 'Exact dated native equity workbook and explicit scope required';end if;
 if jsonb_typeof(p) is distinct from 'object' or p-array['currency','worksheet','rows','total_cost','total_market','total_unrealized']<>'{}'::jsonb or jsonb_array_length(m->'book_map')<>jsonb_array_length(p->'rows') then raise exception 'Exact physical worksheet rows only; no cash or fund inference';end if;
 select * into a from public.accounts where id=(m->>'account_id')::uuid and user_id=u and type='Investment' and nullif(trim(coalesce(owner,'')),'') is null;
 select * into ip from public.investment_portfolios where id=(m->>'portfolio_id')::uuid and account_id=a.id and user_id=u and currency='SAR' and nullif(trim(coalesce(owner,'')),'') is null;
 if a.id is null or ip.id is null then raise exception 'Own SAR investment scope required';end if;
 select encode(sha256(convert_to(jsonb_build_array(to_jsonb(a),(select coalesce(jsonb_agg(to_jsonb(t) order by t.id),'[]') from public.investment_portfolios t where t.user_id=u and t.account_id=a.id),(select coalesce(jsonb_agg(to_jsonb(t) order by t.id),'[]') from public.holdings t join public.investment_portfolios z on z.id=t.portfolio_id and z.user_id=t.user_id where t.user_id=u and z.account_id=a.id))::text,'UTF8')),'hex') into bookfp;
 if m->>'expected_book_hash' is distinct from bookfp then raise exception 'Source book scope changed';end if;
 for x in select value from jsonb_array_elements(p->'rows') loop
  if x-array['sheet_row','symbol','label','quantity','pledged','average_cost','unsettled_buy','unsettled_sell','market_price','total_cost','market_value','unrealized','reported_return_pct','close_price']<>'{}'::jsonb or coalesce(x->>'sheet_row','')!~'^[1-9][0-9]{0,5}$' or coalesce(x->>'symbol','')!~'^[0-9]{4}$' or trim(coalesce(x->>'label',''))='' then raise exception 'Exact physical equity source row required';end if;
  n:=(x->>'sheet_row')::int;if n=any(source_rows) or x->>'symbol'=any(symbols) then raise exception 'Duplicate physical equity occurrence';end if;source_rows:=array_append(source_rows,n);symbols:=array_append(symbols,x->>'symbol');
  q:=public.rpn_amount(x,'quantity');avg_:=public.rpn_amount(x,'average_cost');cost:=public.rpn_amount(x,'total_cost');price:=public.rpn_amount(x,'market_price');mark:=public.rpn_amount(x,'market_value');pl:=public.rpn_amount(x,'unrealized');rate:=public.rpn_amount(x,'reported_return_pct');
  if q<0 or q<>trunc(q) or avg_<0 or price<0 or cost<>q*avg_ or mark<>q*price or pl<>mark-cost or public.rpn_amount(x,'pledged')<>0 or public.rpn_amount(x,'unsettled_buy')<>0 or public.rpn_amount(x,'unsettled_sell')<>0 or public.rpn_amount(x,'close_price')<0 then raise exception 'Exact settled source quantity/cost/mark/open P/L mismatch or unsettled scope held';end if;
  if (select count(*) from jsonb_array_elements(m->'book_map') z where z->>'symbol'=x->>'symbol')<>1 then raise exception 'Exact equity source-book identity required';end if;
  select value into b from jsonb_array_elements(m->'book_map') where value->>'symbol'=x->>'symbol';
  select * into h from public.holdings where id=(b->>'holding_id')::uuid and user_id=u and portfolio_id=ip.id;
  if not found or h.id=any(ids) or h.symbol is distinct from (x->>'symbol')||'.SR' or h.holding_type is distinct from 'ticker' then raise exception 'Exact existing listed equity identity required';end if;ids:=array_append(ids,h.id);
  sumcost:=sumcost+cost;summark:=summark+mark;sumpl:=sumpl+pl;
  positions:=positions||jsonb_build_array(jsonb_build_object('row',n,'symbol',x->>'symbol','label',x->>'label','quantity',q::text,'average_cost',avg_::text,'cost',cost::text,'market_price',price::text,'market_value',mark::text,'unrealized',pl::text,'reported_return_pct',rate::text,'book_quantity',h.quantity::text,'book_average_cost',h.avg_cost::text,'quantity_difference',(q-h.quantity)::text,'book_cost_difference',(avg_-h.avg_cost)::text));
 end loop;
 for b in select value from jsonb_array_elements(m->'excluded_book_holdings') loop
  select t.*,z.name portfolio_name into h from public.holdings t join public.investment_portfolios z on z.id=t.portfolio_id and z.user_id=t.user_id where t.id=(b->>'holding_id')::uuid and t.user_id=u and z.account_id=a.id;if not found or h.id=any(ids) or h.id=any(outside) or b->>'reason' not in('separate_fund_or_uncovered_portfolio','not_in_equity_workbook') then raise exception 'Uncovered book holdings must remain explicitly separate';end if;outside:=array_append(outside,h.id);
  not_covered:=not_covered||jsonb_build_array(jsonb_build_object('symbol',h.symbol,'portfolio',h.portfolio_name,'book_quantity',h.quantity::text,'reason',b->>'reason','source_value',null,'not_sold_or_zero',true));
 end loop;
 if cardinality(ids)+cardinality(outside)<>(select count(*) from public.holdings t join public.investment_portfolios z on z.id=t.portfolio_id and z.user_id=t.user_id where t.user_id=u and z.account_id=a.id) or sumcost<>public.rpn_amount(p,'total_cost') or summark<>public.rpn_amount(p,'total_market') or sumpl<>public.rpn_amount(p,'total_unrealized') or sumpl<>summark-sumcost then raise exception 'Account scope or exact equity worksheet totals differ';end if;
 return jsonb_build_object('status','verified_equity_workbook_observation','source_type',m->>'source_type','observed_at',m->>'observed_at','time_basis',m->>'time_basis','currency','SAR','position_count',cardinality(ids),'positions',positions,'total_cost',sumcost::text,'total_market',summark::text,'total_unrealized',sumpl::text,'uncovered_holdings',not_covered,'fund_cash_and_annual_source_held',true,'cash_source',null,'annual_roi',null,'financial_posting',false,'global_aggregation_authority',false);
end$$;
create function public.retain_finova_issuer_equity_workbook(p_id uuid,p_owner uuid,p_manifest jsonb,p_payload jsonb,p_bytes bytea,p_digest text) returns jsonb language plpgsql security definer set search_path='' as $$declare actor uuid:=auth.uid();r jsonb;dg text;old public.finova_issuer_equity_workbook_reviews%rowtype;begin
 dg:=encode(sha256(convert_to(jsonb_build_array(p_manifest,p_payload)::text,'UTF8')),'hex');if actor is null or actor=p_owner or p_bytes is null or octet_length(p_bytes) not between 4 and 20000000 or substring(p_bytes from 1 for 4)<>decode('504b0304','hex') or encode(sha256(p_bytes),'hex') is distinct from p_manifest->>'document_sha' or dg is distinct from p_digest then raise exception 'Exact original workbook bytes and independently reviewed extraction required';end if;
 r:=public.finova_issuer_equity_workbook_project(p_owner,p_manifest,p_payload);select * into old from public.finova_issuer_equity_workbook_reviews where id=p_id or (user_id=p_owner and document_sha=p_manifest->>'document_sha');if old.id is not null then if old.id=p_id and old.user_id=p_owner and old.intake_actor=actor and old.digest=dg and old.result=r then return jsonb_build_object('status','already_retained','financial_posting',false);end if;raise exception 'Conflicting workbook source identity';end if;
 insert into public.finova_issuer_equity_workbook_reviews values(p_id,p_owner,actor,p_manifest,p_payload,r,dg,p_manifest->>'document_sha',clock_timestamp());return jsonb_build_object('status','retained','financial_posting',false);
end$$;
create function public.confirm_finova_issuer_equity_workbook(p_id uuid,p_digest text,p_bytes bytea,p_independent_payload jsonb) returns jsonb language plpgsql security definer set search_path='' as $$declare a uuid:=auth.uid();r public.finova_issuer_equity_workbook_reviews%rowtype;begin select * into r from public.finova_issuer_equity_workbook_reviews where id=p_id;if r.id is null or a is null or a in(r.user_id,r.intake_actor) or r.digest is distinct from p_digest or r.payload is distinct from p_independent_payload or encode(sha256(p_bytes),'hex') is distinct from r.document_sha or public.finova_issuer_equity_workbook_project(r.user_id,r.manifest,r.payload) is distinct from r.result then raise exception 'Distinct reviewer, exact original workbook and unchanged book required';end if;insert into public.finova_issuer_equity_workbook_confirmations values(r.id,a,r.digest);return jsonb_build_object('confirmed',true,'financial_posting',false);end$$;
create function public.read_my_finova_issuer_equity_workbooks() returns jsonb language plpgsql stable security definer set search_path='' as $$declare u uuid:=auth.uid();r record;out jsonb:='[]';v jsonb;begin if u is null or not exists(select 1 from public.users where id=u and lower(role)='admin' and approved=true and coalesce(signup_rejected,false)=false) then return out;end if;for r in select distinct on (x.manifest->>'account_id',x.manifest->>'portfolio_id') x.* from public.finova_issuer_equity_workbook_reviews x join public.finova_issuer_equity_workbook_confirmations c on c.id=x.id and c.digest=x.digest where x.user_id=u order by x.manifest->>'account_id',x.manifest->>'portfolio_id',(x.manifest->>'observed_at')::timestamp desc,x.created_at desc loop begin v:=public.finova_issuer_equity_workbook_project(u,r.manifest,r.payload);if v is distinct from r.result then raise exception 'stale';end if;out:=out||jsonb_build_array(v||jsonb_build_object('review_id',r.id));exception when others then out:=out||jsonb_build_array(jsonb_build_object('review_id',r.id,'source_type',r.manifest->>'source_type','status','source_book_changed_held','financial_posting',false,'global_aggregation_authority',false));end;end loop;return out;end$$;
revoke all on function public.finova_issuer_equity_workbook_project(uuid,jsonb,jsonb),public.retain_finova_issuer_equity_workbook(uuid,uuid,jsonb,jsonb,bytea,text),public.confirm_finova_issuer_equity_workbook(uuid,text,bytea,jsonb),public.read_my_finova_issuer_equity_workbooks() from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.retain_finova_issuer_equity_workbook(uuid,uuid,jsonb,jsonb,bytea,text) to finova_source_custodian;grant execute on function public.confirm_finova_issuer_equity_workbook(uuid,text,bytea,jsonb) to finova_source_reviewer;grant execute on function public.read_my_finova_issuer_equity_workbooks() to authenticated;


commit;
