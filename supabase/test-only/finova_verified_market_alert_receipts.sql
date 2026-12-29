-- Test-only: owner-attested direct provider observations, not independently signed exchange data.
-- No financial posting, scheduler activation or external delivery.
begin;
create table public.finova_verified_price_alert_receipts(
 alert_id text primary key,user_id uuid not null references auth.users(id),
 symbol text not null,currency text not null check(currency='USD'),provider text not null check(provider='finnhub'),
 session text not null check(session in('regular','pre-market','post-market')),
 prior_price numeric not null,price numeric not null,target numeric not null,
 prior_source_at timestamptz not null,prior_observed_at timestamptz not null,source_at timestamptz not null,observed_at timestamptz not null,
 created_at timestamptz not null default clock_timestamp()
);
alter table public.finova_verified_price_alert_receipts enable row level security;
revoke all on public.finova_verified_price_alert_receipts from public,anon,authenticated,service_role;
create function public.finova_verified_price_receipt_immutable() returns trigger language plpgsql set search_path='' as $$begin raise exception 'Immutable quote alert receipt';end$$;
create trigger immutable_price_receipt before update or delete on public.finova_verified_price_alert_receipts for each row execute function public.finova_verified_price_receipt_immutable();
create function public.confirm_my_verified_price_alert(p jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid();a public.price_alerts%rowtype;prior numeric;curr numeric;target_ numeric;pt timestamptz;pot timestamptz;ct timestamptz;ot timestamptz;n timestamptz:=clock_timestamp();sess text;id_ text;begin
 if not public.finova_job_owner(u) then raise exception 'Owner-only quote alert receipt';end if;
 if jsonb_typeof(p) is distinct from 'object' or p->>'currency' is distinct from 'USD' or p->>'provider' is distinct from 'finnhub' or p->>'exchange' is distinct from 'US' then raise exception 'Native source evidence required';end if;
 id_:=p->>'alert_id';sess:=p->>'session';if id_ is null or sess is null or sess not in('regular','pre-market','post-market') or coalesce(p->>'symbol','')!~'^[A-Z][A-Z0-9]{0,4}([.-][A-Z])?$' then raise exception 'Source identity';end if;
 if coalesce(p->>'prior_price','')!~'^[0-9]{1,15}([.][0-9]{1,12})?$' or coalesce(p->>'price','')!~'^[0-9]{1,15}([.][0-9]{1,12})?$' or coalesce(p->>'target','')!~'^[0-9]{1,15}([.][0-9]{1,12})?$' then raise exception 'Exact native values required';end if;
 prior:=(p->>'prior_price')::numeric;curr:=(p->>'price')::numeric;target_:=(p->>'target')::numeric;
 pt:=(p->>'prior_source_at')::timestamptz;pot:=(p->>'prior_observed_at')::timestamptz;ct:=(p->>'source_at')::timestamptz;ot:=(p->>'observed_at')::timestamptz;
 if pt is null or pot is null or pt>pot or pot>=ot or pot-pt>interval '2 minutes' or ct is null or ot is null or pt>=ct or ct>ot or ot>n or n-ot>interval '2 minutes' or ot-ct>interval '2 minutes' or ct-pt>interval '15 minutes' or (pt at time zone 'America/New_York')::date<>(ct at time zone 'America/New_York')::date or (ct at time zone 'America/New_York')::date<>(ot at time zone 'America/New_York')::date then raise exception 'Stale or unordered source observations';end if;
 if prior<=0 or curr<=0 or target_<=0 or not ((prior<target_ and curr>=target_) or (prior>target_ and curr<=target_)) then raise exception 'No genuine crossing';end if;
 select * into a from public.price_alerts where id::text=id_ and user_id=u for update;
 if not found or a.currency is distinct from 'USD' or a.symbol is distinct from p->>'symbol' or a.target_price is distinct from target_ then raise exception 'Alert preimage changed';end if;
 if exists(select 1 from public.finova_verified_price_alert_receipts x where x.alert_id=id_ and x.user_id=u) then return jsonb_build_object('status','duplicate');end if;
 if a.status::text<>'active' then raise exception 'Inactive or legacy alert without receipt';end if;
 insert into public.finova_verified_price_alert_receipts(alert_id,user_id,symbol,currency,provider,session,prior_price,price,target,prior_source_at,prior_observed_at,source_at,observed_at) values(id_,u,a.symbol,'USD','finnhub',sess,prior,curr,target_,pt,pot,ct,ot);
 update public.price_alerts set status='triggered' where id=a.id and user_id=u and status='active';if not found then raise exception 'Alert CAS failed';end if;
 return jsonb_build_object('status','recorded');
end$$;
create function public.read_my_verified_price_alert_receipts() returns jsonb language plpgsql stable security definer set search_path='' as $$
declare u uuid:=auth.uid();result jsonb;begin
 if not public.finova_job_owner(u) then raise exception 'Owner-only quote alerts';end if;
 select coalesce(jsonb_agg(jsonb_build_object('alert_id',r.alert_id,'symbol',r.symbol,'currency',r.currency,'provider',r.provider,'session',r.session,'prior_price',r.prior_price::text,'price',r.price::text,'target',r.target::text,'source_at',r.source_at,'observed_at',r.observed_at,'financial_posting',false,'external_delivery',false) order by r.created_at desc),'[]') into result from public.finova_verified_price_alert_receipts r where r.user_id=u;
 return result;
end$$;
revoke all on function public.confirm_my_verified_price_alert(jsonb),public.read_my_verified_price_alert_receipts(),public.finova_verified_price_receipt_immutable() from public,anon,authenticated,service_role;
grant execute on function public.confirm_my_verified_price_alert(jsonb),public.read_my_verified_price_alert_receipts() to authenticated;
commit;
