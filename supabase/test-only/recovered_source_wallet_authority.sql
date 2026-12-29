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
