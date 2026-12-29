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
