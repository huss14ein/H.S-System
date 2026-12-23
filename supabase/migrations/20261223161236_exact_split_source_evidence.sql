begin;
-- TEST ONLY source provenance for split-adjusted economic history. No corporate
-- action posting, trade mutation, lot rebuild or cash-in-lieu inference.
-- Multiplication/division uses exact integer factoring; non-terminating decimal
-- normalized inputs fail closed instead of rounding into the existing engine.
create function public.exact_split_finite_decimal(x numeric,n numeric,d numeric) returns text
language plpgsql immutable strict security invoker set search_path='' as $$
declare a numeric;b numeric;g numeric;fac numeric;two integer:=0;five integer:=0;s integer;digits text;
begin
 if x<0 or n<=0 or d<=0 or n<>trunc(n) or d<>trunc(d) then raise exception 'Positive exact split ratio required.';end if;
 fac:=('1'||repeat('0',scale(x)))::numeric;a:=x*fac*n;b:=fac*d;g:=public.exact_numeric_gcd(a,b);a:=div(a,g);b:=div(b,g);
 while mod(b,2)=0 loop b:=div(b,2);two:=two+1;end loop;
 while mod(b,5)=0 loop b:=div(b,5);five:=five+1;end loop;
 s:=greatest(two,five);
 if b<>1 or s>18 then raise exception 'Non-terminating split normalized decimal; arbitrary rational split engine required.';end if;
 for i in 1..(s-two) loop a:=a*2;end loop;for i in 1..(s-five) loop a:=a*5;end loop;
 digits:=trunc(a)::text;
 if s=0 then return digits;end if;
 digits:=lpad(digits,greatest(length(digits),s+1),'0');
 return substr(digits,1,length(digits)-s)||'.'||right(digits,s);
end;$$;
revoke execute on function public.exact_split_finite_decimal(numeric,numeric,numeric) from public,anon,authenticated,service_role;
create function public.preview_exact_split_source_evidence(p_events jsonb,p_action jsonb) returns jsonb
language plpgsql immutable security invoker set search_path='' as $$
declare e jsonb;norm jsonb:='[]';n numeric;d numeric;eff date;adj date;q numeric;px numeric;newq text;newp text;pre_qty numeric:=0;post_qty numeric;raw_q numeric:=0;event_date date;last_pre text;raw_side text;phase text;seen_pre boolean:=false;seen_post boolean:=false;summary jsonb;
begin
 if jsonb_typeof(p_action->'numerator') is distinct from 'string' or jsonb_typeof(p_action->'denominator') is distinct from 'string' or p_action->>'numerator' !~ '^\d{1,9}$' or p_action->>'denominator' !~ '^\d{1,9}$' or p_action->>'effective_date' is null or p_action->>'adjusted_trading_date' is null or p_action->>'official_source_hash' is null or p_action->>'official_source_hash' !~ '^[a-f0-9]{64}$' or p_action->>'official_source_hash_kind' not in ('official_document_sha256','canonical_verified_fact_sha256') or p_action->>'official_source_hash_kind' is null or p_action->>'official_source_url' is null or p_action->>'official_source_url' !~ '^https://' or p_action->>'unit_phase_basis' is distinct from 'official_first_split_adjusted_trading_date' or p_action->>'cash_in_lieu' is distinct from 'none_proven' then raise exception 'Explicit official split provenance and no-CIL proof required.';end if;
 n:=(p_action->>'numerator')::numeric;d:=(p_action->>'denominator')::numeric;eff:=(p_action->>'effective_date')::date;adj:=(p_action->>'adjusted_trading_date')::date;
 if n<=0 or d<=0 or n=d or adj<eff or jsonb_typeof(p_events) is distinct from 'array' then raise exception 'Invalid split scope.';end if;
 for e in select value from jsonb_array_elements(p_events) order by value->>'trade_date',(value->>'rank')::int loop
  event_date:=(e->>'trade_date')::date;phase:=e->>'unit_phase';raw_side:=e->>'type';
  if jsonb_typeof(e->'quantity') is distinct from 'string' or jsonb_typeof(e->'price') is distinct from 'string' or e->>'quantity' !~ '^\d{1,18}(\.\d{1,18})?$' or e->>'price' !~ '^\d{1,18}(\.\d{1,18})?$' or phase not in ('pre','post') or phase is null or raw_side not in('buy','sell') then raise exception 'Exact original source amounts and explicit unit phase required.';end if;
  if event_date>eff and event_date<adj then raise exception 'Source trade in split transition window; provider confirmation required.';end if;
  if (event_date<adj and phase<>'pre') or (event_date>=adj and phase<>'post') then raise exception 'Source units conflict with official adjusted trading date.';end if;
  q:=(e->>'quantity')::numeric;px:=(e->>'price')::numeric;
  if q<=0 or px<=0 then raise exception 'Positive source amounts required.';end if;
  if phase='pre' then
   seen_pre:=true;pre_qty:=pre_qty+case when raw_side='buy' then q else -q end;
   if pre_qty<0 then raise exception 'Incomplete pre-split quantity.';end if;
   newq:=public.exact_split_finite_decimal(q,n,d);newp:=public.exact_split_finite_decimal(px,d,n);
  else seen_post:=true;newq:=e->>'quantity';newp:=e->>'price';end if;
  if newq::numeric*newp::numeric<>q*px then raise exception 'Economic gross invariant failed.';end if;
  norm:=norm||jsonb_build_array(jsonb_set(jsonb_set(e-'unit_phase','{quantity}',to_jsonb(newq)),'{price}',to_jsonb(newp)));
 end loop;
 if not seen_pre or pre_qty<=0 then raise exception 'Complete pre-split source position required.';end if;
 post_qty:=public.exact_split_finite_decimal(pre_qty,n,d)::numeric;
 if post_qty<>trunc(post_qty) and (p_action->>'retained_fraction_evidence_hash' is null or p_action->>'retained_fraction_evidence_hash' !~ '^[a-f0-9]{64}$') then raise exception 'Fractional entitlement: exact retained units evidence required; no cash-in-lieu assumed.';end if;
 -- This adapter handles unchanged retained entitlement; fractional units may
 -- remain but cash-in-lieu or share disposal requires separate proven events.
 if (p_action->>'post_split_quantity') is null or jsonb_typeof(p_action->'post_split_quantity') is distinct from 'string' or (p_action->>'post_split_quantity')::numeric<>post_qty then raise exception 'Exact post-split entitlement not confirmed; no assumed cash-in-lieu.';end if;
 summary:=public.preview_exact_execution_evidence(norm,'3.75');
 return jsonb_build_object('normalized_summary',summary,'original_events',p_events,'normalized_events',norm,'pre_split_quantity',pre_qty::text,'post_split_quantity',post_qty::text,'official_action',p_action,'financial_posting',false,'source_only',true);
end;$$;
revoke execute on function public.preview_exact_split_source_evidence(jsonb,jsonb) from public,anon,authenticated,service_role;
create table public.exact_split_source_evidence(
 id uuid primary key,user_id uuid not null references auth.users(id),account_id uuid not null references public.accounts(id),portfolio_id uuid not null references public.investment_portfolios(id),symbol text not null,
 anchor_id uuid not null references public.reconciliation_adjustments(id),expected_cash numeric not null,expected_versions jsonb not null,original_rows jsonb not null,
 action jsonb not null,applied_event_id uuid references public.corporate_action_events(id),original_actions jsonb,statement_hash text not null check(statement_hash~'^[a-f0-9]{64}$'),
 source_events jsonb not null,legacy_links jsonb not null,exact_proof jsonb not null,ledger_field_difference_count int not null check(ledger_field_difference_count>=0),created_at timestamptz default now() not null,unique(user_id,portfolio_id,symbol)
);
create table public.exact_split_source_revocations(commit_id uuid primary key references public.exact_split_source_evidence(id),user_id uuid not null references auth.users(id),reason text not null check(length(trim(reason)) between 8 and 500),created_at timestamptz not null default now());
alter table public.exact_split_source_revocations enable row level security;
revoke all on public.exact_split_source_revocations from public,anon,authenticated,service_role;
grant select on public.exact_split_source_revocations to authenticated;
create policy split_source_revocation_read on public.exact_split_source_revocations for select to authenticated using(user_id=(select auth.uid()) and exists(select 1 from public.exact_split_source_evidence x where x.id=commit_id and x.user_id=(select auth.uid())));
create trigger split_source_revocation_immutable before update or delete on public.exact_split_source_revocations for each row execute function public.deny_exact_execution_evidence_mutation();
alter table public.exact_split_source_evidence enable row level security;
revoke all on public.exact_split_source_evidence from public,anon,authenticated,service_role;
grant select on public.exact_split_source_evidence to authenticated;
create policy exact_split_source_read on public.exact_split_source_evidence for select to authenticated using(user_id=(select auth.uid()) and exists(select 1 from public.accounts a join public.investment_portfolios p on p.account_id=a.id where a.id=exact_split_source_evidence.account_id and p.id=exact_split_source_evidence.portfolio_id and a.user_id=(select auth.uid()) and p.user_id=(select auth.uid()) and nullif(trim(coalesce(a.owner,'')),'') is null and nullif(trim(coalesce(p.owner,'')),'') is null));
create trigger exact_split_source_immutable before update or delete on public.exact_split_source_evidence for each row execute function public.deny_exact_execution_evidence_mutation();
create function public.evaluate_exact_split_source_evidence(p jsonb,p_write boolean) returns jsonb
language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid();idv uuid:=(p->>'id')::uuid;aid uuid:=(p->>'account_id')::uuid;pid uuid:=(p->>'portfolio_id')::uuid;anchor uuid:=(p->>'anchor_id')::uuid;applied_id uuid:=(p->>'applied_event_id')::uuid;sym text:=p->>'symbol';cash numeric:=(p->>'expected_cash')::numeric;today date:=(timezone('Asia/Riyadh',now()))::date;
original jsonb;versions jsonb;actions jsonb;proof jsonb;summary jsonb;j public.exact_split_source_evidence%rowtype;f jsonb;g jsonb;lid uuid;eid uuid;leg record;ids uuid[]:='{}';srcs uuid[]:='{}';n int;q numeric;cap numeric;holdings jsonb;lots jsonb;diffs int:=0;
begin
 if uid is null or not exists(select 1 from public.users where id=uid and lower(trim(role))='admin' and approved and not signup_rejected) then raise exception 'Approved Admin required.';end if;
 if idv is null or aid is null or pid is null or anchor is null or sym is null or sym !~ '^[A-Z][A-Z0-9.\-]{0,19}$' or p->>'statement_hash' is null or p->>'statement_hash' !~ '^[a-f0-9]{64}$' or jsonb_typeof(p->'expected_cash') is distinct from 'string' or cash is null or cash::text in ('NaN','Infinity','-Infinity') or jsonb_typeof(p->'legacy_links') is distinct from 'array' or jsonb_typeof(p->'expected_versions') is distinct from 'object' then raise exception 'Explicit split source scope required.';end if;
 perform 1 from public.accounts where id=aid and user_id=uid and type='Investment' and currency='SAR' and balance=cash and nullif(trim(coalesce(owner,'')),'') is null for update;
 if not found then raise exception 'Owned matched SAR account required.';end if;
 perform 1 from public.investment_portfolios where id=pid and account_id=aid and user_id=uid and currency='USD' and nullif(trim(coalesce(owner,'')),'') is null for update;
 if not found then raise exception 'Owned USD book portfolio required.';end if;
 if not exists(select 1 from public.reconciliation_adjustments where id=anchor and user_id=uid and entity_type='account' and entity_id=aid and effective_date=today and mechanism='reconcile_balance' and status in ('applied','noop') and reversed_by_adjustment_id is null and actual_value=cash) then raise exception 'Current independent cash anchor required.';end if;
 if exists(select 1 from public.period_locks where user_id=uid and year_month=to_char(today,'YYYY-MM')) then raise exception 'Current period locked.';end if;
 perform 1 from public.investment_transactions where user_id=uid and account_id=aid and portfolio_id=pid and symbol=sym and type in('buy','sell') order by id for share;
 select jsonb_object_agg(t.id::text,t.updated_at),jsonb_agg(to_jsonb(t) order by t.id) into versions,original from public.investment_transactions t where t.user_id=uid and t.account_id=aid and t.portfolio_id=pid and t.symbol=sym and t.type in ('buy','sell');
 if versions is null or versions is distinct from p->'expected_versions' then raise exception 'Complete source ledger versions changed.';end if;
 select jsonb_agg(to_jsonb(c) order by id),count(*) into actions,n from public.corporate_action_events c where c.user_id=uid and c.portfolio_id=pid and c.status='applied' and (c.symbol=sym or c.linked_symbol=sym) and c.action_type not in('dividend_cash','dividend_drip');
 if applied_id is null then
  if n<>0 then raise exception 'Recorded corporate action must be explicitly identified, never reapplied.';end if;
 else
  if n<>1 or not exists(select 1 from public.corporate_action_events c where c.id=applied_id and c.user_id=uid and c.portfolio_id=pid and c.symbol=sym and c.status='applied' and c.execution_date=(p->'action'->>'adjusted_trading_date')::date and c.ratio_numerator>0 and c.ratio_denominator>0 and c.ratio_numerator*(p->'action'->>'denominator')::numeric=c.ratio_denominator*(p->'action'->>'numerator')::numeric and c.action_type=case when c.ratio_numerator<c.ratio_denominator then 'reverse_stock_split' else 'stock_split' end) then raise exception 'Recorded split provenance differs; separate review required.';end if;
 end if;
 select * into j from public.exact_split_source_evidence where id=idv and user_id=uid;
 if found then
  if exists(select 1 from public.exact_split_source_revocations where commit_id=j.id) then raise exception 'Split source evidence revoked.';end if;
  if j.account_id<>aid or j.portfolio_id<>pid or j.symbol<>sym or j.anchor_id<>anchor or j.expected_cash<>cash or j.expected_versions is distinct from versions or j.original_rows is distinct from original or j.original_actions is distinct from actions or j.applied_event_id is distinct from applied_id or j.action is distinct from p->'action' or j.source_events is distinct from p->'events' or j.legacy_links is distinct from p->'legacy_links' or j.statement_hash<>p->>'statement_hash' then raise exception 'Conflicting or stale split evidence retry.';end if;
  return jsonb_build_object('ok',true,'already_recorded',true,'ledger_mutated',false,'corporate_action_reapplied',false,'id',j.id,'symbol',j.symbol,'row_count',jsonb_array_length(j.original_rows),'ledger_field_difference_count',j.ledger_field_difference_count,'pre_split_quantity',j.exact_proof->>'pre_split_quantity','post_split_quantity',j.exact_proof->>'post_split_quantity','final_quantity',j.exact_proof->'normalized_summary'->>'quantity','gross_fifo_usd',j.exact_proof->'normalized_summary'->>'fifo_realized_exact_usd','wac_average',j.exact_proof->'normalized_summary'->'wac_average','existing_applied_event',j.applied_event_id is not null);
 end if;
 if exists(select 1 from public.verified_trade_history_repairs where user_id=uid and portfolio_id=pid and symbol=sym and reversed_at is null) or exists(select 1 from public.exact_execution_evidence_commits where user_id=uid and portfolio_id=pid and symbol=sym) or exists(select 1 from public.exact_split_source_evidence where user_id=uid and portfolio_id=pid and symbol=sym) then raise exception 'Existing source evidence; no overlap.';end if;
 proof:=public.preview_exact_split_source_evidence(p->'events',p->'action');summary:=proof->'normalized_summary';
 if jsonb_array_length(original)<>jsonb_array_length(summary->'facts') or jsonb_array_length(original)<>jsonb_array_length(p->'legacy_links') then raise exception 'Complete split source and legacy coverage required.';end if;
 if exists(select 1 from jsonb_array_elements(summary->'facts') e where (e->>'trade_date')::date>today or exists(select 1 from public.period_locks l where l.user_id=uid and l.year_month=left(e->>'trade_date',7)) or exists(select 1 from public.exact_execution_evidence_facts z where z.user_id=uid and z.account_id=aid and z.source_hash=e->>'source_hash') or exists(select 1 from public.investment_transactions z where z.user_id=uid and z.account_id=aid and z.verified_source_hash=e->>'source_hash') or exists(select 1 from public.exact_split_source_evidence z cross join lateral jsonb_array_elements(z.source_events) y where z.user_id=uid and z.account_id=aid and y->>'source_hash'=e->>'source_hash')) then raise exception 'Source date, lock or overlap invalid.';end if;
 if to_regclass('public.exact_native_sar_source_evidence') is not null then
  if exists(select 1 from public.exact_native_sar_source_evidence z cross join lateral jsonb_array_elements(z.exact_summary->'facts') nf cross join lateral jsonb_array_elements(summary->'facts') e where z.user_id=uid and z.account_id=aid and nf->>'source_hash'=e->>'source_hash') then raise exception 'Source hash already committed to native SAR evidence.';end if;
 end if;
 if to_regclass('public.exact_equivalent_group_sources') is not null then
  if exists(select 1 from public.exact_equivalent_group_commits z where z.user_id=uid and z.portfolio_id=pid and z.symbol=sym and not exists(select 1 from public.exact_equivalent_group_revocations r where r.commit_id=z.id)) then raise exception 'Existing equivalent source scope.';end if;
  if exists(select 1 from public.exact_equivalent_group_sources z cross join lateral jsonb_array_elements(summary->'facts') e where z.user_id=uid and z.account_id=aid and z.source_hash=e->>'source_hash') then raise exception 'Source hash already committed to equivalent group.';end if;
 end if;
 for g in select value from jsonb_array_elements(p->'legacy_links') loop
  eid:=(g->>'source_id')::uuid;lid:=(g->>'legacy_id')::uuid;
  if eid is null or lid is null or eid=any(srcs) or lid=any(ids) then raise exception 'Invalid split identity link.';end if;
  select value into f from jsonb_array_elements(p->'events') where value->>'id'=eid::text;
  if not found then raise exception 'Unknown original source evidence id.';end if;
  select * into leg from public.investment_transactions where id=lid and user_id=uid and account_id=aid and portfolio_id=pid and symbol=sym and type in('buy','sell');
  if not found or leg.currency is distinct from 'USD' or leg.verified_trade_history_repair_id is not null or leg.type is distinct from f->>'type' or leg.quantity is distinct from (f->>'quantity')::numeric then raise exception 'Split original identity/quantity mismatch.';end if;
  -- A singleton date/side/quantity identity is independent of legacy
  -- price rounding. Date-shift identity requires exact source price and
  -- uniqueness across the complete source and legacy sets; never guess.
  if (select count(*) from jsonb_array_elements(p->'events') x where x->>'trade_date'=f->>'trade_date' and x->>'type'=f->>'type' and (x->>'quantity')::numeric=(f->>'quantity')::numeric)<>1 then raise exception 'Ambiguous split source date/side/quantity.';end if;
  if leg.date is not distinct from f->>'trade_date' then
   if (select count(*) from public.investment_transactions x where x.user_id=uid and x.account_id=aid and x.portfolio_id=pid and x.symbol=sym and x.date=leg.date and x.type=leg.type and x.quantity=leg.quantity)<>1 then raise exception 'Ambiguous split legacy date/side/quantity.';end if;
  else
   if leg.price is distinct from (f->>'price')::numeric or (select count(*) from public.investment_transactions x where x.user_id=uid and x.account_id=aid and x.portfolio_id=pid and x.symbol=sym and x.type=leg.type and x.quantity=leg.quantity and x.price=leg.price)<>1 or (select count(*) from jsonb_array_elements(p->'events') x where x->>'type'=f->>'type' and (x->>'quantity')::numeric=(f->>'quantity')::numeric and (x->>'price')::numeric=(f->>'price')::numeric)<>1 then raise exception 'Split source date-shift identity not uniquely proven.';end if;
  end if;
  if leg.date is distinct from f->>'trade_date' or leg.price is distinct from (f->>'price')::numeric or leg.total is distinct from (f->>'quantity')::numeric*(f->>'price')::numeric then diffs:=diffs+1;end if;
  ids:=array_append(ids,lid);srcs:=array_append(srcs,eid);
 end loop;
 select count(*),max(quantity) into n,q from public.holdings where user_id=uid and portfolio_id=pid and symbol=sym;
 if n<>1 or q is distinct from (summary->>'quantity')::numeric then raise exception 'Final split quantity mismatch.';end if;
 if not p_write then return jsonb_build_object('ok',true,'already_recorded',false,'ledger_mutated',false,'corporate_action_reapplied',false,'id',idv,'symbol',sym,'row_count',jsonb_array_length(original),'ledger_field_difference_count',diffs,'pre_split_quantity',proof->>'pre_split_quantity','post_split_quantity',proof->>'post_split_quantity','final_quantity',summary->>'quantity','gross_fifo_usd',summary->>'fifo_realized_exact_usd','wac_average',summary->'wac_average','existing_applied_event',applied_id is not null);end if;
 cap:=public.verified_bundle_capital(aid,'SAR');select jsonb_agg(to_jsonb(h) order by id) into holdings from public.holdings h where user_id=uid and portfolio_id=pid;select jsonb_agg(to_jsonb(l) order by id) into lots from public.investment_cost_lots l where user_id=uid and portfolio_id=pid;
 insert into public.exact_split_source_evidence values(idv,uid,aid,pid,sym,anchor,cash,versions,original,p->'action',applied_id,actions,p->>'statement_hash',p->'events',p->'legacy_links',proof,diffs,now());
 if (select jsonb_agg(to_jsonb(t) order by t.id) from public.investment_transactions t where t.user_id=uid and t.account_id=aid and t.portfolio_id=pid and t.symbol=sym and t.type in('buy','sell')) is distinct from original or (select jsonb_agg(to_jsonb(h) order by id) from public.holdings h where user_id=uid and portfolio_id=pid) is distinct from holdings or (select jsonb_agg(to_jsonb(l) order by id) from public.investment_cost_lots l where user_id=uid and portfolio_id=pid) is distinct from lots or public.verified_bundle_capital(aid,'SAR') is distinct from cap or (select balance from public.accounts where id=aid and user_id=uid) is distinct from cash then raise exception 'Financial invariant failed.';end if;
 return jsonb_build_object('ok',true,'already_recorded',false,'ledger_mutated',false,'corporate_action_reapplied',false,'id',idv,'symbol',sym,'row_count',jsonb_array_length(original),'ledger_field_difference_count',diffs,'pre_split_quantity',proof->>'pre_split_quantity','post_split_quantity',proof->>'post_split_quantity','final_quantity',summary->>'quantity','gross_fifo_usd',summary->>'fifo_realized_exact_usd','wac_average',summary->'wac_average','existing_applied_event',applied_id is not null);
end;$$;
revoke all on function public.evaluate_exact_split_source_evidence(jsonb,boolean) from public,anon,authenticated,service_role;
create function public.evaluate_split_source_fingerprint(p jsonb,p_write boolean) returns jsonb language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid();aid uuid:=(p->>'account_id')::uuid;before_fin jsonb;after_fin jsonb;result jsonb;
begin
 if uid is null or not exists(select 1 from public.users where id=uid and lower(trim(role))='admin' and approved and not signup_rejected) then raise exception 'Approved Admin required.';end if;
 perform 1 from public.accounts where id=aid and user_id=uid for update;if not found then raise exception 'Owned broker required.';end if;
 select jsonb_build_object('accounts',(select jsonb_agg(to_jsonb(a) order by a.id) from public.accounts a where a.user_id=uid),'bank',(select jsonb_agg(to_jsonb(t) order by t.id) from public.transactions t where t.user_id=uid),'investment',(select jsonb_agg(to_jsonb(t) order by t.id) from public.investment_transactions t where t.user_id=uid),'holdings',(select jsonb_agg(to_jsonb(h) order by h.id) from public.holdings h where h.user_id=uid),'lots',(select jsonb_agg(to_jsonb(l) order by l.id) from public.investment_cost_lots l where l.user_id=uid),'actions',(select jsonb_agg(to_jsonb(c) order by c.id) from public.corporate_action_events c where c.user_id=uid),'capital',public.verified_bundle_capital(aid,'SAR')) into before_fin;
 result:=public.evaluate_exact_split_source_evidence(p,p_write);
 select jsonb_build_object('accounts',(select jsonb_agg(to_jsonb(a) order by a.id) from public.accounts a where a.user_id=uid),'bank',(select jsonb_agg(to_jsonb(t) order by t.id) from public.transactions t where t.user_id=uid),'investment',(select jsonb_agg(to_jsonb(t) order by t.id) from public.investment_transactions t where t.user_id=uid),'holdings',(select jsonb_agg(to_jsonb(h) order by h.id) from public.holdings h where h.user_id=uid),'lots',(select jsonb_agg(to_jsonb(l) order by l.id) from public.investment_cost_lots l where l.user_id=uid),'actions',(select jsonb_agg(to_jsonb(c) order by c.id) from public.corporate_action_events c where c.user_id=uid),'capital',public.verified_bundle_capital(aid,'SAR')) into after_fin;
 if before_fin is distinct from after_fin then raise exception 'Complete financial/action fingerprint changed; rollback.';end if;
 return result||jsonb_build_object('financial_fingerprint_unchanged',true,'source_evidence_only',true);
end;$$;
revoke all on function public.evaluate_split_source_fingerprint(jsonb,boolean) from public,anon,authenticated,service_role;
create function public.preview_exact_split_source_commit(p jsonb) returns jsonb language sql security definer set search_path='' as $$select public.evaluate_split_source_fingerprint(p,false)$$;
create function public.commit_exact_split_source_evidence(p jsonb) returns jsonb language sql security definer set search_path='' as $$select public.evaluate_split_source_fingerprint(p,true)$$;
revoke all on function public.preview_exact_split_source_commit(jsonb),public.commit_exact_split_source_evidence(jsonb) from public,anon,authenticated,service_role;
grant execute on function public.preview_exact_split_source_commit(jsonb),public.commit_exact_split_source_evidence(jsonb) to authenticated;
create function public.revoke_exact_split_source_evidence(p_commit uuid,p_reason text) returns boolean language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid();j public.exact_split_source_evidence%rowtype;
begin
 if uid is null or not exists(select 1 from public.users where id=uid and lower(trim(role))='admin' and approved and not signup_rejected) then raise exception 'Approved Admin required.';end if;
 select * into j from public.exact_split_source_evidence where id=p_commit and user_id=uid;
 if not found or p_reason is null or length(trim(p_reason)) not between 8 and 500 then raise exception 'Owned split evidence and explicit reason required.';end if;
 perform 1 from public.accounts a join public.investment_portfolios p on p.account_id=a.id where a.id=j.account_id and p.id=j.portfolio_id and a.user_id=uid and p.user_id=uid and nullif(trim(coalesce(a.owner,'')),'') is null and nullif(trim(coalesce(p.owner,'')),'') is null for update of a;
 if not found then raise exception 'Owned personal scope required.';end if;
 if exists(select 1 from public.exact_split_source_revocations r where r.commit_id=j.id and r.reason<>p_reason) then raise exception 'Conflicting immutable revocation.';end if;
 insert into public.exact_split_source_revocations(commit_id,user_id,reason) values(j.id,uid,p_reason) on conflict(commit_id) do nothing;
 return true;
end;$$;
revoke all on function public.revoke_exact_split_source_evidence(uuid,text) from public,anon,authenticated,service_role;
grant execute on function public.revoke_exact_split_source_evidence(uuid,text) to authenticated;
create function public.list_exact_split_source_evidence() returns jsonb language sql stable security invoker set search_path='' as $$
 select coalesce(jsonb_agg(jsonb_build_object('id',c.id,'symbol',c.symbol,'created_at',c.created_at,'revoked',r.commit_id is not null,
 'effective_date',c.action->>'effective_date','adjusted_trading_date',c.action->>'adjusted_trading_date','ratio_numerator',c.action->>'numerator','ratio_denominator',c.action->>'denominator',
 'source_through',(select max(e->>'trade_date') from jsonb_array_elements(c.source_events) e),
 'legacy_field_difference_count',c.ledger_field_difference_count,
 'fresh',r.commit_id is null and (select jsonb_agg(to_jsonb(t) order by t.id) from public.investment_transactions t where t.user_id=c.user_id and t.account_id=c.account_id and t.portfolio_id=c.portfolio_id and t.symbol=c.symbol and t.type in('buy','sell')) is not distinct from c.original_rows
 and (select jsonb_agg(to_jsonb(a) order by a.id) from public.corporate_action_events a where a.user_id=c.user_id and a.portfolio_id=c.portfolio_id and a.status='applied' and (a.symbol=c.symbol or a.linked_symbol=c.symbol) and a.action_type not in('dividend_cash','dividend_drip')) is not distinct from c.original_actions
 and (select count(*)=1 and max(h.quantity)=(c.exact_proof->'normalized_summary'->>'quantity')::numeric from public.holdings h where h.user_id=c.user_id and h.portfolio_id=c.portfolio_id and h.symbol=c.symbol),
 'source_gross_fifo_usd',c.exact_proof->'normalized_summary'->>'fifo_realized_exact_usd','source_wac',c.exact_proof->'normalized_summary'->'wac_average',
 'source_cash_sar',c.exact_proof->'normalized_summary'->>'source_reported_net_cash_sar',
 'unclassified_sar',c.exact_proof->'normalized_summary'->>'unclassified_difference_sar',
 'source_only',true,'net_realized','unavailable') order by c.created_at desc),'[]'::jsonb) from public.exact_split_source_evidence c left join public.exact_split_source_revocations r on r.commit_id=c.id where c.user_id=auth.uid();
$$;
revoke all on function public.list_exact_split_source_evidence() from public,anon,authenticated,service_role;
grant execute on function public.list_exact_split_source_evidence() to authenticated;
create function public.guard_split_source_scope_overlap() returns trigger language plpgsql security definer set search_path='' as $$
begin
 if exists(select 1 from public.exact_split_source_evidence x where x.user_id=new.user_id and x.portfolio_id=new.portfolio_id and x.symbol=new.symbol and not exists(select 1 from public.exact_split_source_revocations r where r.commit_id=x.id)) then raise exception 'Active split source scope exists; explicit review required.';end if;
 return new;
end;$$;
revoke all on function public.guard_split_source_scope_overlap() from public,anon,authenticated,service_role;
create trigger exact_ordinary_split_scope_overlap before insert on public.exact_execution_evidence_commits for each row execute function public.guard_split_source_scope_overlap();
create trigger exact_group_split_scope_overlap before insert on public.exact_equivalent_group_commits for each row execute function public.guard_split_source_scope_overlap();
create function public.guard_split_source_hash_overlap() returns trigger language plpgsql security definer set search_path='' as $$
begin
 if exists(select 1 from public.exact_split_source_evidence x cross join lateral jsonb_array_elements(x.source_events) e where x.user_id=new.user_id and x.account_id=new.account_id and e->>'source_hash'=new.source_hash and not exists(select 1 from public.exact_split_source_revocations r where r.commit_id=x.id)) then raise exception 'Active split source hash already committed.';end if;
 return new;
end;$$;
revoke all on function public.guard_split_source_hash_overlap() from public,anon,authenticated,service_role;
create trigger exact_ordinary_split_hash_overlap before insert on public.exact_execution_evidence_facts for each row execute function public.guard_split_source_hash_overlap();
create trigger exact_group_split_hash_overlap before insert on public.exact_equivalent_group_sources for each row execute function public.guard_split_source_hash_overlap();
create function public.guard_native_split_source_hash_overlap() returns trigger language plpgsql security definer set search_path='' as $$
begin
 if exists(select 1 from public.exact_split_source_evidence x cross join lateral jsonb_array_elements(x.source_events) e cross join lateral jsonb_array_elements(new.source_events) ne where x.user_id=new.user_id and x.account_id=new.account_id and e->>'source_hash'=ne->>'source_hash' and not exists(select 1 from public.exact_split_source_revocations r where r.commit_id=x.id)) then raise exception 'Active split source hash already committed.';end if;
 return new;
end;$$;
revoke all on function public.guard_native_split_source_hash_overlap() from public,anon,authenticated,service_role;
create trigger exact_native_split_hash_overlap before insert on public.exact_native_sar_source_evidence for each row execute function public.guard_native_split_source_hash_overlap();

alter function public.read_exact_execution_evidence_scope(uuid) rename to read_pre_split_source_execution_evidence_scope;
create function public.read_exact_execution_evidence_scope(p_portfolio uuid) returns jsonb
language plpgsql stable security invoker set search_path='' as $$
declare uid uuid:=auth.uid();base jsonb;out_rows jsonb:='[]';r jsonb;j public.exact_split_source_evidence%rowtype;current_rows jsonb;actions jsonb;n int;q numeric;summary jsonb;
begin
 base:=public.read_pre_split_source_execution_evidence_scope(p_portfolio);
 for r in select value from jsonb_array_elements(base->'symbols') loop
  select * into j from public.exact_split_source_evidence where user_id=uid and portfolio_id=p_portfolio and symbol=r->>'symbol' and not exists(select 1 from public.exact_split_source_revocations x where x.commit_id=exact_split_source_evidence.id);
  if not found then out_rows:=out_rows||jsonb_build_array(r);continue;end if;
  select jsonb_agg(to_jsonb(t) order by id) into current_rows from public.investment_transactions t where t.user_id=uid and t.account_id=j.account_id and t.portfolio_id=j.portfolio_id and t.symbol=j.symbol and t.type in('buy','sell');
  select jsonb_agg(to_jsonb(c) order by id) into actions from public.corporate_action_events c where c.user_id=uid and c.portfolio_id=p_portfolio and c.status='applied' and (c.symbol=j.symbol or c.linked_symbol=j.symbol) and c.action_type not in('dividend_cash','dividend_drip');
  select count(*),max(quantity) into n,q from public.holdings where user_id=uid and portfolio_id=p_portfolio and symbol=j.symbol;summary:=j.exact_proof->'normalized_summary';
  if current_rows is distinct from j.original_rows or actions is distinct from j.original_actions or n<>1 or q is distinct from (summary->>'quantity')::numeric then
   out_rows:=out_rows||jsonb_build_array(jsonb_build_object('symbol',j.symbol,'state','incomplete','reason','Split source evidence stale; re-verify source.','actualLedgerClosed',false));continue;
  end if;
  out_rows:=out_rows||jsonb_build_array(jsonb_build_object('symbol',j.symbol,'state','incomplete','reason','Split-normalized source evidence only. No corporate action reapplied or ledger correction.','actualLedgerClosed',false,
   'splitSource',jsonb_build_object('currency','USD','grossFifoUsd',summary->>'fifo_realized_exact_usd','quantity',summary->>'quantity','wacAverage',summary->'wac_average','sourceCashSar',summary->>'source_reported_net_cash_sar','unclassifiedSar',summary->>'unclassified_difference_sar','officialAction',j.action,'existingAppliedEvent',j.applied_event_id is not null,'legacyFieldDifferenceCount',j.ledger_field_difference_count,'netRealized','unavailable')));
 end loop;
 return jsonb_set(base,'{symbols}',out_rows);
end;$$;
revoke execute on function public.read_exact_execution_evidence_scope(uuid) from public,anon,service_role;
grant execute on function public.read_exact_execution_evidence_scope(uuid) to authenticated;
commit;
