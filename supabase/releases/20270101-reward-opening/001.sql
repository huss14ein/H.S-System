-- Schema-only: independently evidenced initial balance of an already partially
-- recorded cash-reward wallet. This is not historical earnings or bank money.
begin;
do $$begin
 if to_regprocedure('finova_security.assert_approved_rpc_caller()') is null
 or to_regprocedure('finova_security.apply_my_source_reward_event(uuid,uuid,jsonb)') is null
 or to_regprocedure('finova_security.read_my_source_rewards()') is null then
   raise exception 'Approved reward source RPC boundary required';
 end if;
end$$;
create table public.finova_reward_opening_reviews(
 id uuid primary key, user_id uuid not null references auth.users(id), account_id uuid not null unique references public.rewards_accounts(id),
 snapshot_date date not null, statement_month date not null,
 statement_sha text not null, snapshot_sha text not null,
 request jsonb not null, result jsonb not null,
 adjustment_tx_id uuid unique references public.rewards_transactions(id),
 created_at timestamptz not null default now(),
 unique(user_id,statement_sha),unique(user_id,snapshot_sha)
);
alter table public.finova_reward_opening_reviews enable row level security;
revoke all on public.finova_reward_opening_reviews from public,anon,authenticated,service_role;
create trigger finova_reward_opening_immutable before update or delete on public.finova_reward_opening_reviews
 for each row execute function public.finova_rewards_source_immutable();

create function finova_security.reward_opening_exact(p_value text) returns numeric
 language plpgsql immutable set search_path='' as $$begin
 if coalesce(p_value,'')!~'^[0-9]{1,12}([.][0-9]{1,2})?$' then raise exception 'Exact nonnegative monetary amount required';end if;
 return p_value::numeric;
end$$;
create function finova_security.preview_reward_opening(p_account uuid,p_req jsonb) returns jsonb
 language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid();a public.rewards_accounts%rowtype;sd date;sm date;
 opening numeric;earned numeric;redeemed numeric;expired numeric;closing numeric;seen numeric;gap numeric;state jsonb;
begin
 if not public.finova_job_owner(u) or p_account is null then raise exception 'Approved owner required';end if;
 if p_req->'confirmed' is distinct from 'true'::jsonb
 or coalesce(p_req->>'statement_sha','')!~'^[0-9a-f]{64}$'
 or coalesce(p_req->>'snapshot_sha','')!~'^[0-9a-f]{64}$'
 or p_req->>'statement_sha'=p_req->>'snapshot_sha'
 or coalesce(p_req->>'reference','')='' or length(p_req->>'reference')>160
 or coalesce(p_req->>'statement_month','')!~'^[0-9]{4}-[0-9]{2}-01$'
 or coalesce(p_req->>'snapshot_date','')!~'^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then raise exception 'Exact statement and independent dated provider snapshot required';end if;
 sd:=(p_req->>'snapshot_date')::date;sm:=(p_req->>'statement_month')::date;
 if sd<sm+interval '1 month'-interval '1 day' or sd>timezone('Asia/Riyadh',clock_timestamp())::date then raise exception 'Invalid snapshot cutoff or statement month';end if;
 opening:=finova_security.reward_opening_exact(p_req->>'opening');
 earned:=finova_security.reward_opening_exact(p_req->>'earned');
 redeemed:=finova_security.reward_opening_exact(p_req->>'redeemed');
 expired:=finova_security.reward_opening_exact(p_req->>'expired');
 closing:=finova_security.reward_opening_exact(p_req->>'closing');
 seen:=finova_security.reward_opening_exact(p_req->>'snapshot_balance');
 if opening+earned-redeemed-expired<>closing or closing<>seen then raise exception 'Provider statement rollforward and snapshot must agree exactly';end if;
 if exists(select 1 from public.period_locks where user_id=u and year_month=to_char(sd,'YYYY-MM')) then raise exception 'Snapshot period is locked';end if;
 if exists(select 1 from public.finova_reward_opening_reviews where account_id=p_account or (user_id=u and (statement_sha in(p_req->>'statement_sha',p_req->>'snapshot_sha') or snapshot_sha in(p_req->>'statement_sha',p_req->>'snapshot_sha')))) then raise exception 'Prior opening or reused source held';end if;
 select * into a from public.rewards_accounts where id=p_account and user_id=u and not archived;
 if not found or a.reward_type<>'cash' or a.fiat_currency not in('SAR','USD') or a.template_key is distinct from 'source_native_unvalued'
 or nullif(trim(coalesce(a.owner,'')),'') is not null or a.current_balance<0 then raise exception 'Own source-native cash reward wallet required';end if;
 -- Only an initial unredeemed, fully traced recorded balance is supported.
 -- Existing source lots are kept; unobserved historical accrual dates/expiry are not invented.
 if a.current_balance<>coalesce((select sum(l.quantity_remaining) from public.rewards_lots l where l.account_id=p_account and l.user_id=u),0)
 or a.current_balance<>coalesce((select sum(t.amount) from public.rewards_transactions t where t.account_id=p_account and t.user_id=u and t.status='posted'),0)
 or exists(select 1 from public.rewards_transactions t where t.account_id=p_account and
  (t.user_id<>u or t.status<>'posted' or t.transaction_type<>'earn' or t.effective_date>sd or t.amount<=0 or t.amount*100<>trunc(t.amount*100)
  or not exists(select 1 from public.finova_reward_source_events e where e.reward_tx_id=t.id and e.user_id=u and e.account_id=p_account and e.operation='earn' and e.financial_tx_id is null)
  or (select count(*) from public.rewards_lots l where l.earn_tx_id=t.id and l.account_id=p_account and l.user_id=u)<>1
  or not exists(select 1 from public.rewards_lots l where l.earn_tx_id=t.id and l.user_id=u and l.account_id=p_account and l.quantity_remaining=t.amount and (l.expires_on is null or l.expires_on>=sd))))
 or exists(select 1 from public.rewards_lots l where l.account_id=p_account and (l.user_id<>u or not exists(select 1 from public.rewards_transactions t where t.id=l.earn_tx_id and t.account_id=p_account and t.user_id=u)))
 then raise exception 'Existing reward lifecycle requires a separate review';end if;
 gap:=closing-a.current_balance;
 if gap<0 then raise exception 'Recorded rewards exceed provider snapshot; separate review required';end if;
 select coalesce(jsonb_agg(jsonb_build_object('id',t.id,'date',t.effective_date,'amount',trim_scale(t.amount)::text,'lot',l.id,'expires',l.expires_on) order by t.id),'[]') into state from public.rewards_transactions t join public.rewards_lots l on l.earn_tx_id=t.id where t.account_id=p_account and t.user_id=u;
 return jsonb_build_object('status','preview','snapshot_date',sd,'statement_month',sm,'currency',a.fiat_currency,
 'opening',opening::text,'earned',earned::text,'redeemed',redeemed::text,'expired',expired::text,'closing',closing::text,
 'recorded',trim_scale(a.current_balance)::text,'adjustment',trim_scale(gap)::text,'historical_earnings_certified',false,
 'financial_posting',false,'same_day_cutoff','date_only_hold','expiry_schedule','unconfirmed',
 'digest',md5(jsonb_build_object('account',p_account,'request',p_req,'recorded',a.current_balance,'existing',state)::text));
end$$;

create function finova_security.apply_reward_opening(p_id uuid,p_account uuid,p_req jsonb,p_digest text) returns jsonb
 language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid();e public.finova_reward_opening_reviews%rowtype;pv jsonb;gap numeric;rt uuid;answer jsonb;
begin
 if not public.finova_job_owner(u) or p_id is null then raise exception 'Approved owner required';end if;
 perform pg_advisory_xact_lock(hashtextextended('reward:'||u::text,0));
 lock table public.rewards_accounts,public.rewards_transactions,public.rewards_lots,public.rewards_tx_links,public.finova_reward_source_events,public.finova_reward_opening_reviews in share row exclusive mode;
 select * into e from public.finova_reward_opening_reviews where id=p_id;
 if found then if e.user_id=u and e.account_id=p_account and e.request=p_req and e.result->>'digest'=p_digest then return e.result||jsonb_build_object('idempotent',true);end if;raise exception 'Opening review identity conflict';end if;
 pv:=finova_security.preview_reward_opening(p_account,p_req);
 if pv->>'digest' is distinct from p_digest then raise exception 'Opening review changed; preview again';end if;
 gap:=(pv->>'adjustment')::numeric;
 if gap>0 then
  insert into public.rewards_transactions(user_id,account_id,transaction_type,amount,fiat_equivalent,effective_date,expires_on,note,reason,idempotency_key,status)
  values(u,p_account,'adjust',gap,0,(pv->>'snapshot_date')::date,null,p_req->>'reference','Initial issuer balance reconciliation; not earnings; expiry unknown','reward-opening:'||p_id::text,'posted') returning id into rt;
  insert into public.rewards_lots(user_id,account_id,earn_tx_id,quantity_remaining,expires_on) values(u,p_account,rt,gap,null);
  update public.rewards_accounts set current_balance=(pv->>'closing')::numeric,updated_at=clock_timestamp() where id=p_account and user_id=u;
 end if;
 if (select current_balance from public.rewards_accounts where id=p_account)<>(select coalesce(sum(quantity_remaining),0) from public.rewards_lots where account_id=p_account and user_id=u) then raise exception 'Reward opening lot closure mismatch';end if;
 answer:=pv||jsonb_build_object('status','applied','review_id',p_id,'adjustment_tx_id',rt);
 insert into public.finova_reward_opening_reviews(id,user_id,account_id,snapshot_date,statement_month,statement_sha,snapshot_sha,request,result,adjustment_tx_id)
 values(p_id,u,p_account,(pv->>'snapshot_date')::date,(pv->>'statement_month')::date,p_req->>'statement_sha',p_req->>'snapshot_sha',p_req,answer,rt);
 return answer;
end$$;
-- No old or same-day receipt is replayed on top of a date-only source mark.
-- Existing idempotent replays return before inserting. New contradictory records
-- are held until independently dated provider evidence justifies a successor.
create function finova_security.guard_reward_opening_cutoff() returns trigger
 language plpgsql security definer set search_path='' as $$begin
 if exists(select 1 from public.finova_reward_opening_reviews r where r.account_id=new.account_id and new.effective_date<=r.snapshot_date) then
  raise exception 'This date is covered by the provider snapshot; do not replay historical or same-day reward notices';
 end if;return new;
end$$;
create trigger finova_reward_opening_cutoff before insert on public.rewards_transactions for each row execute function finova_security.guard_reward_opening_cutoff();
create function finova_security.read_reward_openings() returns jsonb
 language plpgsql stable security definer set search_path='' as $$declare u uuid:=auth.uid();answer jsonb;begin
 if not public.finova_job_owner(u) then raise exception 'Approved owner required';end if;
 select coalesce(jsonb_agg(result||jsonb_build_object('account_id',account_id,'reference',request->>'reference') order by created_at),'[]') into answer from public.finova_reward_opening_reviews where user_id=u;return answer;
end$$;
create function public.preview_my_reward_opening(p_account uuid,p_req jsonb) returns jsonb
 language plpgsql security definer set search_path='' as $$begin perform finova_security.assert_approved_rpc_caller();return finova_security.preview_reward_opening(p_account,p_req);end$$;
create function public.apply_my_reward_opening(p_id uuid,p_account uuid,p_req jsonb,p_digest text) returns jsonb
 language plpgsql security definer set search_path='' as $$begin perform finova_security.assert_approved_rpc_caller();return finova_security.apply_reward_opening(p_id,p_account,p_req,p_digest);end$$;
create function public.read_my_reward_openings() returns jsonb
 language plpgsql stable security definer set search_path='' as $$begin perform finova_security.assert_approved_rpc_caller();return finova_security.read_reward_openings();end$$;
revoke all on function finova_security.reward_opening_exact(text),finova_security.preview_reward_opening(uuid,jsonb),finova_security.apply_reward_opening(uuid,uuid,jsonb,text),finova_security.guard_reward_opening_cutoff(),finova_security.read_reward_openings() from public,anon,authenticated,service_role;
revoke all on function public.preview_my_reward_opening(uuid,jsonb),public.apply_my_reward_opening(uuid,uuid,jsonb,text),public.read_my_reward_openings() from public,anon,authenticated,service_role;
grant execute on function public.preview_my_reward_opening(uuid,jsonb),public.apply_my_reward_opening(uuid,uuid,jsonb,text),public.read_my_reward_openings() to authenticated;
insert into finova_security.guarded_rpc_inventory(original_signature,original_schema,original_name,result_type,input_arguments,was_service_executable) values
 ('public.preview_my_reward_opening(p_account uuid, p_req jsonb)','public','preview_my_reward_opening','jsonb','p_account uuid, p_req jsonb',false),
 ('public.apply_my_reward_opening(p_id uuid, p_account uuid, p_req jsonb, p_digest text)','public','apply_my_reward_opening','jsonb','p_id uuid, p_account uuid, p_req jsonb, p_digest text',false),
 ('public.read_my_reward_openings()','public','read_my_reward_openings','jsonb','',false);
notify pgrst,'reload schema';
commit;
