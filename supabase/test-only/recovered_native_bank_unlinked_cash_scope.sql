-- TEST ONLY. Apply issuer-native cash occurrences once, after independent source-chain review.
-- No inferred counterpart, personal spending/income, or changes to current already-reconciled cash.
-- Compatible with earlier source scope modes; this deliberately does NOT certify whole accounting.
alter function public.recovered_bank_scope_validate(uuid,jsonb) rename to recovered_bank_scope_validate_pre_native_cash;
revoke all on function public.recovered_bank_scope_validate_pre_native_cash(uuid,jsonb) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.recovered_bank_scope_validate(u uuid,p jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
declare a public.accounts%rowtype;c public.recovered_native_bank_statement_commits%rowtype;r public.recovered_native_bank_statement_rows%rowtype;s jsonb;v numeric;d date;idv uuid;ord int;ids uuid[]:='{}';ords int[]:='{}';mode text:=p->>'mode';
begin
 if mode is distinct from 'issuer_exact_unlinked_cash_occurrence' then return public.recovered_bank_scope_validate_pre_native_cash(u,p);end if;
 if u is null or not exists(select 1 from public.users where id=u and approved and not signup_rejected and lower(trim(role))='admin') or jsonb_typeof(p) is distinct from 'object' or p-array['mode','account_id','account_name','source_identity_hash','issuer_sha256','owner_attestation_sha256','opening','closing','issuer_cutoff','owner_cutoff','rows','legacy_ids','reciprocal_bank_id']<>'{}'::jsonb or coalesce(p->>'source_identity_hash','')!~'^[a-f0-9]{64}$' or coalesce(p->>'issuer_sha256','')!~'^[a-f0-9]{64}$' or coalesce(p->>'owner_attestation_sha256','')!~'^[a-f0-9]{64}$' or jsonb_typeof(p->'rows') is distinct from 'array' or jsonb_array_length(p->'rows') not between 1 and 4000 or p->'legacy_ids' is distinct from '[]'::jsonb or p->>'reciprocal_bank_id' is not null or exists(select 1 from public.recovered_bank_scope_commits where source_identity_hash=p->>'source_identity_hash') then raise exception 'Exact unlinked native cash source scope required';end if;
 select * into a from public.accounts where id=(p->>'account_id')::uuid and user_id=u;
 if not found or a.type<>'Checking' or a.currency<>'SAR' or coalesce(trim(a.owner),'')<>'' or a.name is distinct from p->>'account_name' or exists(select 1 from public.account_shares where account_id=a.id and (owner_user_id<>u or show_balance is distinct from false)) or exists(select 1 from public.budget_shares where owner_user_id=u and (category is null or lower(trim(category)) in('all','source movement (classification held)'))) then raise exception 'Unlinked source owner/account and unshared classification required';end if;
 select * into c from public.recovered_native_bank_statement_commits where user_id=u and account_id=a.id and issuer_sha256=p->>'issuer_sha256';
 if not found or c.opening_minor<>(p->>'opening')::numeric*100 or c.closing_minor<>(p->>'closing')::numeric*100 or a.balance*100<>c.closing_minor or c.issuer_through::text is distinct from p->>'issuer_cutoff' or c.owner_through::text is distinct from p->>'owner_cutoff' then raise exception 'Committed source chain and current cash anchor differ';end if;
 for s in select value from jsonb_array_elements(p->'rows') loop
  ord:=(s->>'ordinal')::int;v:=(s->>'amount')::numeric;d:=(s->>'date')::date;idv:=(s->>'transaction_id')::uuid;
  select * into r from public.recovered_native_bank_statement_rows where review_id=c.review_id and ordinal=ord;
  if not found or ord>c.issuer_count or ord=any(ords) or idv is null or idv=any(ids) or s->>'source_hash' is distinct from r.source_hash or v*100<>r.signed_minor or (s->>'running_balance')::numeric*100<>r.running_minor or d::text is distinct from r.source->>'date' or s->>'time' is distinct from r.source->>'time' or s->>'physical_page' is distinct from r.source->>'page' or s->>'physical_row' is distinct from r.source->>'physical_line' or s->>'basis'<>'issuer' or s->'existing' is distinct from 'false'::jsonb or s->>'kind' not in('issuer_unclassified_cash_occurrence','owner_attested_investment_deposit_bank_side') or coalesce(trim(s->>'description'),'')='' or r.source->'book_candidate_ids' is distinct from '[]'::jsonb or (s->>'kind'='owner_attested_investment_deposit_bank_side' and v>=0) then raise exception 'Exact unique committed issuer row without prior candidate required';end if;
  if exists(select 1 from public.transactions t where t.id=idv or (t.user_id=u and t."accountId"=a.id and t.status='Approved' and t.amount=v and abs(t.date-d)<=3)) or exists(select 1 from public.recovered_bank_scope_rows b join public.recovered_bank_scope_reviews rv on rv.id=b.review_id where b.transaction_id=idv or b.source_hash=r.source_hash or rv.plan->>'issuer_sha256'=c.issuer_sha256 and b.source_ordinal=ord) or public.native_bank_statement_book_link(u,a.id,c.issuer_sha256,ord,d,v*100) or exists(select 1 from public.period_locks where user_id=u and year_month=to_char(d,'YYYY-MM')) then raise exception 'Duplicate, near-date ambiguity or locked native cash occurrence';end if;
  ids:=array_append(ids,idv);ords:=array_append(ords,ord);
 end loop;
 return public.recovered_bank_scope_snapshot(u);
end$$;
revoke all on function public.recovered_bank_scope_validate(uuid,jsonb) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;

-- Resolve economic status from exact current source member, never overwrite the immutable original source observation.
create function public.native_bank_statement_resolution(u uuid,a uuid,h text,o integer,d date,m numeric) returns text language plpgsql stable security definer set search_path='' as $$
declare k text;
begin
 select b.source_row->>'kind' into k from public.recovered_bank_scope_rows b join public.recovered_bank_scope_commits c on c.review_id=b.review_id join public.recovered_bank_scope_reviews v on v.id=c.review_id join public.transactions t on t.id=b.transaction_id and t.user_id=u and t."accountId"=a and t.status='Approved' and t.amount*100=m and t.date=d where c.user_id=u and c.account_id=a and c.mode='issuer_exact_unlinked_cash_occurrence' and v.plan->>'issuer_sha256'=h and b.source_ordinal=o;
 if k='owner_attested_investment_deposit_bank_side' then return 'owner_attested_investment_bank_side';end if;
 if k='issuer_unclassified_cash_occurrence' then return 'bank_side_classification_held';end if;
 if public.native_bank_statement_book_link(u,a,h,o,d,m) then return 'book_source_membership';end if;return 'unlinked';
end$$;
revoke all on function public.native_bank_statement_resolution(uuid,uuid,text,integer,date,numeric) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
-- Additive owner-scoped source cash ledger consumer. It does not treat a source membership as full economic closure.
alter function public.read_recovered_native_bank_statement(uuid,integer,integer) rename to read_recovered_native_bank_statement_pre_cash_resolution;
revoke all on function public.read_recovered_native_bank_statement_pre_cash_resolution(uuid,integer,integer) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.read_recovered_native_bank_statement(p_account uuid,p_offset integer default 0,p_limit integer default 50) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid();r jsonb;summary jsonb;page_rows jsonb;c public.recovered_native_bank_statement_commits%rowtype;
begin
 r:=public.read_recovered_native_bank_statement_pre_cash_resolution(p_account,p_offset,p_limit);if r is null then return null;end if;
 select * into c from public.recovered_native_bank_statement_commits where review_id=(r->>'review_id')::uuid and user_id=u and account_id=p_account;if not found then raise exception 'Exact owner native source required';end if;
 -- Source net over independently reviewed physical occurrences, not a made-up opening or earlier adjustment.
 with n as(select row.ordinal,row.signed_minor,public.native_bank_statement_resolution(u,p_account,c.issuer_sha256,row.ordinal,(row.source->>'date')::date,row.signed_minor) resolution from public.recovered_native_bank_statement_rows row where review_id=c.review_id)
 select jsonb_build_object('bank_side_owner_investment_count',count(*) filter(where resolution='owner_attested_investment_bank_side'),'bank_side_owner_investment_minor',coalesce(sum(signed_minor) filter(where resolution='owner_attested_investment_bank_side'),0)::text,'bank_side_classification_held_count',count(*) filter(where resolution='bank_side_classification_held'),'bank_side_classification_held_minor',coalesce(sum(signed_minor) filter(where resolution='bank_side_classification_held'),0)::text,'linked_source_net_minor',coalesce(sum(signed_minor) filter(where resolution<>'unlinked'),0)::text,'unlinked_source_net_minor',coalesce(sum(signed_minor) filter(where resolution='unlinked'),0)::text,'source_cash_net_minor',coalesce(sum(signed_minor),0)::text) into summary from n;
 if c.opening_minor+(summary->>'source_cash_net_minor')::numeric<>c.closing_minor or (summary->>'linked_source_net_minor')::numeric+(summary->>'unlinked_source_net_minor')::numeric<>(summary->>'source_cash_net_minor')::numeric then raise exception 'Source cash economic status coverage mismatch';end if;
 select coalesce(jsonb_agg(v||jsonb_build_object('economic_resolution',public.native_bank_statement_resolution(u,p_account,c.issuer_sha256,(v->>'ordinal')::int,(v->>'date')::date,(v->>'signed_minor')::numeric)) order by (v->>'ordinal')::int),'[]'::jsonb) into page_rows from jsonb_array_elements(r->'rows')v;
 return r||summary||jsonb_build_object('rows',page_rows);
end$$;
revoke all on function public.read_recovered_native_bank_statement(uuid,integer,integer) from public,anon,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.read_recovered_native_bank_statement(uuid,integer,integer) to authenticated;
