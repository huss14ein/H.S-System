-- TEST ONLY. Independently retained, reviewed historical sample series. No trade or alert mutation.
begin;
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
commit;
