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
