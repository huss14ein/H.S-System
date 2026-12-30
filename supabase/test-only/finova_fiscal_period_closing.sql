-- TEST ONLY. Apply only with separate explicit schema release approval.
begin;
create table public.finova_fiscal_closes (
 user_id uuid not null references auth.users(id), fiscal_year int not null, period_kind text not null check(period_kind in ('month','quarter','year')),
 period_no int not null, month_start_day int not null check(month_start_day between 1 and 31),
 starts_on date not null, ends_on date not null check(ends_on>=starts_on),
 state text not null check(state in ('closed','reopened')), revision int not null check(revision>0),
 updated_at timestamptz not null default clock_timestamp(), evidence jsonb not null,
 primary key(user_id,fiscal_year,period_kind,period_no)
);
create table public.finova_fiscal_close_events (
 id uuid primary key default gen_random_uuid(), user_id uuid not null references auth.users(id), fiscal_year int not null,
 period_kind text not null, period_no int not null, revision int not null, action text not null check(action in ('close','reopen')),
 event_at timestamptz not null default clock_timestamp(), evidence jsonb not null,
 unique(user_id,fiscal_year,period_kind,period_no,revision)
);
alter table public.finova_fiscal_closes enable row level security;
alter table public.finova_fiscal_close_events enable row level security;
revoke all on public.finova_fiscal_closes,public.finova_fiscal_close_events from public,anon,authenticated,service_role;
create function public.finova_close_bounds(y int,k text,n int,d int) returns table(starts_on date,ends_on date)
language plpgsql immutable set search_path='' as $$
declare base date;offset_n int;span_n int;m date;next_m date;
begin
 if y not between 1901 and 9998 or d not between 1 and 31 or not (
 (k='month' and n between 1 and 12) or (k='quarter' and n between 1 and 4) or (k='year' and n=1)) then raise exception 'Invalid fiscal period';end if;
 base:=case when d=1 then make_date(y,1,1) else make_date(y-1,12,1) end;
 offset_n:=case k when 'month' then n-1 when 'quarter' then (n-1)*3 else 0 end;
 span_n:=case k when 'month' then 1 when 'quarter' then 3 else 12 end;
 m:=(base+make_interval(months=>offset_n))::date;next_m:=(m+make_interval(months=>span_n))::date;
 starts_on:=m+least(d-1,extract(day from (m+interval '1 month' - interval '1 day'))::int-1);
 ends_on:=next_m+least(d-1,extract(day from (next_m+interval '1 month' - interval '1 day'))::int-1)-1;return next;
end$$;
create function public.read_my_fiscal_closes() returns jsonb language plpgsql stable security definer set search_path='' as $$
declare u uuid:=auth.uid();
begin
 if u is null or not public.finova_job_owner(u) then raise exception 'Approved owner only';end if;
 return jsonb_build_object('periods',coalesce((select jsonb_agg(to_jsonb(p)-'user_id' order by p.starts_on,p.period_kind) from public.finova_fiscal_closes p where p.user_id=u),'[]'::jsonb),'events',coalesce((select jsonb_agg(to_jsonb(e)-'user_id' order by e.event_at desc) from public.finova_fiscal_close_events e where e.user_id=u),'[]'::jsonb));
end$$;
create function public.change_my_fiscal_close(y int,k text,n int,action_n text,expected_revision int,confirmed boolean,source_reference text,reason_n text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid();d int;b record;p public.finova_fiscal_closes;ev jsonb;rev int;month_count int;pending_count int;next_status text;
begin
 if u is null or not public.finova_job_owner(u) or confirmed is distinct from true then raise exception 'Approved owner and explicit confirmation required';end if;
 if action_n not in ('close','reopen') or expected_revision is null or expected_revision<0 or coalesce(length(trim(reason_n)),0)<5 or length(reason_n)>500 or length(coalesce(source_reference,''))>500 then raise exception 'Action, revision and documented reason required';end if;
 -- Serialize against economic ledger writes (both including their existing table locks).
 lock table public.transactions,public.investment_transactions,public.settings in share row exclusive mode;
 perform pg_advisory_xact_lock(hashtextextended('fiscal-close:'||u::text,0));
 select month_start_day into d from public.settings where user_id=u;
 if d is null then raise exception 'Confirmed financial calendar required';end if;
 select * into b from public.finova_close_bounds(y,k,n,d);
 select * into p from public.finova_fiscal_closes where user_id=u and fiscal_year=y and period_kind=k and period_no=n for update;
 if coalesce(p.revision,0)<>expected_revision then raise exception 'Period state changed; reload before retry';end if;
 if p.revision is not null and (p.starts_on<>b.starts_on or p.ends_on<>b.ends_on or p.month_start_day<>d) then raise exception 'Historical calendar differs; preserve prior dates';end if;
 if action_n='close' then
  if p.state='closed' or b.ends_on>=timezone('Asia/Riyadh',clock_timestamp())::date or coalesce(length(trim(source_reference)),0)<5 then raise exception 'Completed open period and source review reference required';end if;
  -- Refuse to certify unresolved ledger approval states. Rejected rows are history, not actuals.
  select count(*) into pending_count from public.transactions t where t.user_id=u and t.date::date between b.starts_on and b.ends_on and lower(coalesce(t.status::text,'')) not in ('approved','rejected');
  if pending_count>0 then raise exception 'Pending ledger approvals must be resolved before close';end if;
  if k<>'month' then
   select count(*) into month_count from public.finova_fiscal_closes x where x.user_id=u and x.fiscal_year=y and x.period_kind='month' and x.state='closed' and x.month_start_day=d and x.starts_on>=b.starts_on and x.ends_on<=b.ends_on;
   if month_count<>(case when k='quarter' then 3 else 12 end) then raise exception 'All constituent months must be closed first';end if;
  end if;
  ev:=jsonb_build_object('source_reference',trim(source_reference),'reason',trim(reason_n),'basis','owner-attested reviewed period; no independent statement verification asserted','cash_rows',(select count(*) from public.transactions t where t.user_id=u and t.date::date between b.starts_on and b.ends_on and lower(t.status::text)='approved'),'investment_rows',(select count(*) from public.investment_transactions t where t.user_id=u and t.date::date between b.starts_on and b.ends_on),'starts_on',b.starts_on,'ends_on',b.ends_on);
  next_status:='closed';
 else
  if p.state is distinct from 'closed' then raise exception 'Only a closed period can be reopened';end if;
  if exists(select 1 from public.finova_fiscal_closes x where x.user_id=u and x.state='closed' and x.starts_on<=b.starts_on and x.ends_on>=b.ends_on and ((k='month' and x.period_kind in ('quarter','year')) or (k='quarter' and x.period_kind='year'))) then raise exception 'Reopen containing fiscal period first';end if;
  ev:=jsonb_build_object('reason',trim(reason_n),'prior_close',p.evidence,'starts_on',b.starts_on,'ends_on',b.ends_on);
  next_status:='reopened';
 end if;
 rev:=coalesce(p.revision,0)+1;
 insert into public.finova_fiscal_closes(user_id,fiscal_year,period_kind,period_no,month_start_day,starts_on,ends_on,state,revision,evidence)
 values(u,y,k,n,d,b.starts_on,b.ends_on,next_status,rev,ev)
 on conflict(user_id,fiscal_year,period_kind,period_no) do update set state=excluded.state,revision=excluded.revision,evidence=excluded.evidence,updated_at=clock_timestamp();
 insert into public.finova_fiscal_close_events(user_id,fiscal_year,period_kind,period_no,revision,action,evidence) values(u,y,k,n,rev,action_n,ev);
 return jsonb_build_object('status',next_status,'revision',rev,'starts_on',b.starts_on,'ends_on',b.ends_on,'financial_posting',false);
end$$;
-- Covers insert, edit (old AND new date/owner) and delete on both economic ledgers,
-- including existing RPCs, not only the UI. Legacy locks remain independent.
create function public.finova_guard_closed_ledger() returns trigger language plpgsql security definer set search_path='' as $$
declare r jsonb;u uuid;dt date;
begin
 for r in select value from jsonb_array_elements(case tg_op when 'INSERT' then jsonb_build_array(to_jsonb(new)) when 'DELETE' then jsonb_build_array(to_jsonb(old)) else jsonb_build_array(to_jsonb(old),to_jsonb(new)) end) loop
  u:=(r->>'user_id')::uuid;dt:=(r->>'date')::date;
  if u is not null and dt is not null and exists(select 1 from public.finova_fiscal_closes x where x.user_id=u and x.state='closed' and dt between x.starts_on and x.ends_on) then raise exception 'Fiscal period closed; formally reopen before correction';end if;
 end loop;
 if tg_op='DELETE' then return old;end if;return new;
end$$;
create trigger finova_fiscal_guard before insert or update or delete on public.transactions for each row execute function public.finova_guard_closed_ledger();
create trigger finova_fiscal_guard before insert or update or delete on public.investment_transactions for each row execute function public.finova_guard_closed_ledger();
-- Prevent calendar remapping of established fiscal periods (policy changes require reviewed migration).
create function public.finova_guard_fiscal_calendar() returns trigger language plpgsql security definer set search_path='' as $$
begin
 if (tg_op='DELETE' or new.month_start_day is distinct from old.month_start_day or new.user_id is distinct from old.user_id) and exists(select 1 from public.finova_fiscal_closes p where p.user_id=old.user_id) then raise exception 'Fiscal history exists; reviewed calendar change required';end if;
 if tg_op='DELETE' then return old;end if;return new;
end$$;
create trigger finova_fiscal_calendar_guard before update or delete on public.settings for each row execute function public.finova_guard_fiscal_calendar();
revoke all on function public.finova_close_bounds(int,text,int,int),public.finova_guard_closed_ledger(),public.finova_guard_fiscal_calendar(),public.read_my_fiscal_closes(),public.change_my_fiscal_close(int,text,int,text,int,boolean,text,text) from public,anon,authenticated,service_role;
grant execute on function public.read_my_fiscal_closes(),public.change_my_fiscal_close(int,text,int,text,int,boolean,text,text) to authenticated;
commit;
