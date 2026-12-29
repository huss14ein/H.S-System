-- Test-only exact owner-attested source rewards. Existing bank movements are linked, never created/deleted.
begin;
create table public.finova_reward_source_events(
 id uuid primary key,user_id uuid not null references auth.users(id),account_id uuid not null references public.rewards_accounts(id),
 operation text not null check(operation in ('earn','redeem','reverse','expire')),
 provider_reference text not null,source_sha text not null,source_ordinal int not null,request jsonb not null,
 reward_tx_id uuid not null unique references public.rewards_transactions(id),original_event_id uuid unique references public.finova_reward_source_events(id),
 financial_tx_id uuid unique,lot_allocations jsonb not null,result jsonb not null,created_at timestamptz not null default now(),
 unique(user_id,source_sha,source_ordinal),unique(user_id,provider_reference)
);
alter table public.finova_reward_source_events enable row level security;
revoke all on public.finova_reward_source_events from public,anon,authenticated,service_role;
create function public.finova_rewards_source_immutable() returns trigger language plpgsql set search_path='' as $$begin raise exception 'Reward source audit immutable';end$$;
create trigger reward_source_immutable before update or delete on public.finova_reward_source_events for each row execute function public.finova_rewards_source_immutable();
-- Direct legacy client mutations must not coexist with atomic writer.
revoke insert,update,delete on public.rewards_accounts,public.rewards_transactions,public.rewards_lots,public.rewards_tx_links from anon,authenticated;
create function public.finova_my_reward_owner() returns boolean language sql stable security definer set search_path='' as $$select public.finova_job_owner(auth.uid())$$;
revoke all on function public.finova_my_reward_owner() from public,anon,service_role;
grant execute on function public.finova_my_reward_owner() to authenticated;
create policy reward_account_owner_only on public.rewards_accounts as restrictive for select to authenticated using(public.finova_my_reward_owner());
create policy reward_tx_owner_only on public.rewards_transactions as restrictive for select to authenticated using(public.finova_my_reward_owner());
create policy reward_lot_owner_only on public.rewards_lots as restrictive for select to authenticated using(public.finova_my_reward_owner());
create policy reward_link_owner_only on public.rewards_tx_links as restrictive for select to authenticated using(public.finova_my_reward_owner());
-- Read only existing independently reviewed issuer source; never infer earned/unspent rewards.
create function public.read_my_source_reward_settlements() returns jsonb language plpgsql stable security definer set search_path='' as $$
declare u uuid:=auth.uid();scope jsonb;card jsonb;rowv jsonb;outv jsonb:='[]';n numeric;scopes int:=0;begin
 if not public.finova_job_owner(u) then raise exception 'Approved owner required';end if;
 if to_regprocedure('public.read_my_recovered_card_issuer_ledgers()') is null or to_regprocedure('public.read_my_recovered_card_issuer_ledger(uuid)') is null then return jsonb_build_object('status','issuer_source_unavailable','rows','[]'::jsonb);end if;
 for scope in select value from jsonb_array_elements(public.read_my_recovered_card_issuer_ledgers()) loop
  if scope->>'status' is distinct from 'complete_source_card_economic_ledger' then continue;end if;
  card:=public.read_my_recovered_card_issuer_ledger((scope->>'account_id')::uuid);
  if card->>'status' is distinct from 'complete_source_card_economic_ledger' then continue;end if;scopes:=scopes+1;
  for rowv in select value from jsonb_array_elements(coalesce(card->'source_rows','[]'::jsonb)) loop
   if rowv->>'source_state'='issuer_posted' and rowv->>'type'='merchant_credit' and (upper(trim(rowv->>'description'))='LOYALTY CASH BACK' or upper(trim(rowv->>'description')) like 'CASHBACK - %') and coalesce(rowv->>'issuer_posted_minor','')~'^[1-9][0-9]*$' and rowv->>'amount_minor'=rowv->>'issuer_posted_minor' then
    n:=(rowv->>'issuer_posted_minor')::numeric;
    outv:=outv||jsonb_build_array(jsonb_build_object('account_id',scope->>'account_id','source_ordinal',rowv->>'source_ordinal','description',rowv->>'description','underlying_date',rowv->>'date','posting_date',rowv->>'posting_date','amount_minor',n::text,'currency','SAR'));
   end if;
  end loop;
 end loop;
 return jsonb_build_object('status',case when scopes=0 then 'issuer_source_unavailable' else 'reviewed_issuer_history_only' end,'rows',outv,'available_reward_balance',null,'financial_posting',false);
end$$;
revoke all on function public.read_my_source_reward_settlements() from public,anon,service_role;
grant execute on function public.read_my_source_reward_settlements() to authenticated;
create function public.create_my_source_reward_account(p_id uuid,p_provider text,p_kind text,p_currency text) returns uuid language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid();a public.rewards_accounts%rowtype;begin
 if not public.finova_job_owner(u) or p_id is null or p_kind not in ('cash','points','miles') or p_currency not in ('SAR','USD') or length(trim(p_provider)) not between 1 and 100 then raise exception 'Approved owner and exact reward account details required';end if;
 perform pg_advisory_xact_lock(hashtextextended('reward:'||u::text,0));
 select * into a from public.rewards_accounts where id=p_id;
 if found then if a.user_id=u and a.provider_name=trim(p_provider) and a.reward_type=p_kind and a.fiat_currency=p_currency then return p_id;end if;raise exception 'Reward account identifier conflict';end if;
 if exists(select 1 from public.rewards_accounts where user_id=u and lower(trim(provider_name))=lower(trim(p_provider)) and reward_type=p_kind and fiat_currency=p_currency and not archived) then raise exception 'Existing provider reward account';end if;
 insert into public.rewards_accounts(id,user_id,provider_name,reward_type,unit_label,fiat_currency,points_per_fiat_unit,current_balance,template_key) values(p_id,u,trim(p_provider),p_kind,case when p_kind='cash' then p_currency else p_kind end,p_currency,1,0,'source_native_unvalued');
 return p_id;
end$$;
create function public.finova_reward_settlement_current(p_user uuid,p_account uuid) returns boolean language sql stable security definer set search_path='' as $$
 select not exists(select 1 from public.finova_reward_source_events e where e.user_id=p_user and e.account_id=p_account and e.financial_tx_id is not null and not exists(select 1 from public.transactions t join public.accounts a on a.id=t."accountId" and a.user_id=p_user where t.id=e.financial_tx_id and t.user_id=p_user and t.status='Approved' and jsonb_build_object('id',t.id,'account',a.id,'date',t.date,'amount',t.amount::text,'category',t.category,'currency',a.currency,'type',a.type)=e.result->'settlement_snapshot'))
$$;
revoke all on function public.finova_reward_settlement_current(uuid,uuid) from public,anon,authenticated,service_role;
create function public.read_my_source_rewards() returns jsonb language plpgsql stable security definer set search_path='' as $$
declare u uuid:=auth.uid();outv jsonb;begin
 if not public.finova_job_owner(u) then raise exception 'Approved owner required';end if;
 select coalesce(jsonb_agg(jsonb_build_object('id',a.id,'provider',a.provider_name,'kind',a.reward_type,'currency',a.fiat_currency,'quantity',a.current_balance::text,'status',case when a.template_key='source_native_unvalued' and public.finova_reward_settlement_current(u,a.id) and a.current_balance=coalesce((select sum(l.quantity_remaining) from public.rewards_lots l where l.user_id=u and l.account_id=a.id),0) then 'source_owner_attested' else 'legacy_held' end,'lots',coalesce((select jsonb_agg(jsonb_build_object('id',l.id,'quantity',l.quantity_remaining::text,'expires',l.expires_on) order by l.expires_on nulls last,l.created_at,l.id) from public.rewards_lots l where l.user_id=u and l.account_id=a.id),'[]'),'events',coalesce((select jsonb_agg(jsonb_build_object('id',e.id,'operation',e.operation,'provider_reference',e.provider_reference,'date',e.request->>'date','quantity',e.request->>'quantity','mode',e.request->>'mode','financial_tx_id',e.financial_tx_id,'reversed',exists(select 1 from public.finova_reward_source_events z where z.original_event_id=e.id)) order by e.created_at desc) from public.finova_reward_source_events e where e.user_id=u and e.account_id=a.id),'[]')) order by a.created_at,a.id),'[]') into outv from public.rewards_accounts a where a.user_id=u and not a.archived;
 return outv;
end$$;
create function public.apply_my_source_reward_event(p_id uuid,p_account uuid,p_req jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid();a public.rewards_accounts%rowtype;e public.finova_reward_source_events%rowtype;orig public.finova_reward_source_events%rowtype;l public.rewards_lots%rowtype;t public.transactions%rowtype;bank public.accounts%rowtype;op text:=p_req->>'operation';ref text:=lower(trim(p_req->>'provider_reference'));sha text:=lower(p_req->>'source_sha');ord int;qty numeric;dt date;ex date;mode text:=coalesce(p_req->>'mode','non_ledger');bankid uuid;origid uuid;rt uuid;remaining numeric;take numeric;alloc jsonb:='[]';j jsonb;result jsonb;newqty numeric;fiat numeric:=0;expected_category text;asof date:=timezone('Asia/Riyadh',clock_timestamp())::date;begin
 if not public.finova_job_owner(u) or p_id is null or p_account is null then raise exception 'Approved owner required';end if;
 if p_req->'confirmed' is distinct from 'true'::jsonb or op not in ('earn','redeem','reverse','expire') or coalesce(length(ref),0) not between 1 and 160 or coalesce(sha,'')!~'^[0-9a-f]{64}$' or coalesce(p_req->>'ordinal','')!~'^[1-9][0-9]{0,7}$' or coalesce(p_req->>'quantity','')!~'^[0-9]{1,14}([.][0-9]{1,8})?$' then raise exception 'Exact source reference, amount and owner confirmation required';end if;
 ord:=(p_req->>'ordinal')::int;qty:=(p_req->>'quantity')::numeric;dt:=(p_req->>'date')::date;ex:=nullif(p_req->>'expires','')::date;
 if qty<=0 or dt is null or dt>asof or (ex is not null and ex<dt) then raise exception 'Invalid source quantity/date';end if;
 perform pg_advisory_xact_lock(hashtextextended('reward:'||u::text,0));
 lock table public.rewards_accounts,public.rewards_transactions,public.rewards_lots,public.rewards_tx_links,public.finova_reward_source_events in share row exclusive mode;
 select * into e from public.finova_reward_source_events where id=p_id;
 if found then if e.user_id=u and e.account_id=p_account and e.request=p_req then return e.result||jsonb_build_object('idempotent',true);end if;raise exception 'Reward request identity conflict';end if;
 if exists(select 1 from public.finova_reward_source_events where user_id=u and ((source_sha=sha and source_ordinal=ord) or provider_reference=ref)) then raise exception 'Source occurrence or provider reference already linked';end if;
 select * into a from public.rewards_accounts where id=p_account and user_id=u and not archived for update;
 if not found or not public.finova_reward_settlement_current(u,p_account) or a.template_key is distinct from 'source_native_unvalued' or nullif(trim(coalesce(a.owner,'')),'') is not null or a.current_balance<0 or a.current_balance<>coalesce((select sum(quantity_remaining) from public.rewards_lots where account_id=p_account and user_id=u),0)
 or a.current_balance<>coalesce((select sum(case when transaction_type in('earn','transfer_in','adjust') then amount else -amount end) from public.rewards_transactions where account_id=p_account and user_id=u and status='posted'),0)
 or exists(select 1 from public.rewards_transactions where account_id=p_account and (user_id<>u or status<>'posted')) then raise exception 'Legacy or incomplete reward ledger held';end if;
 if exists(select 1 from public.period_locks where user_id=u and year_month=to_char(dt,'YYYY-MM')) then raise exception 'Source period is locked';end if;
 if op='earn' and (mode<>'non_ledger' or p_req->>'financial_tx_id' is not null) then raise exception 'Accrual is native reward only';end if;
 if op='reverse' then
  origid:=(p_req->>'original_event_id')::uuid;select * into orig from public.finova_reward_source_events where id=origid and account_id=p_account and user_id=u and operation='redeem';
  if not found or exists(select 1 from public.finova_reward_source_events where original_event_id=origid) or qty<>(orig.request->>'quantity')::numeric or dt<(orig.request->>'date')::date or mode<>coalesce(orig.request->>'mode','non_ledger') then raise exception 'Exact unreversed prior redemption required';end if;
 elsif p_req->>'original_event_id' is not null then raise exception 'Unexpected original event';end if;
 if mode not in ('non_ledger','statement_credit','cash_deposit') or (op not in('redeem','reverse') and mode<>'non_ledger') then raise exception 'Unsupported settlement mode';end if;
 if mode<>'non_ledger' then
  bankid:=(p_req->>'financial_tx_id')::uuid;
  lock table public.transactions,public.accounts in share row exclusive mode;
  select * into t from public.transactions where id=bankid and user_id=u;
  if not found then raise exception 'Existing approved source bank movement required';end if;
  select * into bank from public.accounts where id=t."accountId" and user_id=u;
  expected_category:=case when mode='statement_credit' then 'Rewards Statement Credit' else 'Rewards Cash Deposit' end;
  if not found or nullif(trim(coalesce(bank.owner,'')),'') is not null or bank.currency<>a.fiat_currency or t.status<>'Approved' or coalesce(to_jsonb(t)->>'transferGroupId',to_jsonb(t)->>'transfer_group_id') is not null or exists(select 1 from public.budget_shared_transactions where source_transaction_id=t.id) or t.date<>dt or t.category<>expected_category or (mode='statement_credit' and bank.type<>'Credit') or (mode='cash_deposit' and bank.type not in ('Checking','Savings','Cash')) or exists(select 1 from public.rewards_tx_links where financial_tx_id=bankid::text) or exists(select 1 from public.finova_reward_source_events where financial_tx_id=bankid) then raise exception 'Exact unlinked approved matching reward-only settlement required';end if;
  if a.reward_type='cash' then fiat:=qty;else
   if coalesce(p_req->>'settlement_amount','')!~'^[0-9]{1,14}([.][0-9]{1,2})?$' then raise exception 'Exact issuer monetary settlement required';end if;fiat:=(p_req->>'settlement_amount')::numeric;
  end if;
  if fiat<=0 or fiat*100<>trunc(fiat*100) or t.amount<>(case when op='reverse' then -fiat else fiat end) or (op='reverse' and (select x."accountId" from public.transactions x where x.id=orig.financial_tx_id) is distinct from t."accountId") or (op='reverse' and (select abs(x.amount) from public.transactions x where x.id=orig.financial_tx_id) is distinct from fiat) then raise exception 'Exact signed settlement amount and reversal account required';end if;
 elsif p_req->>'financial_tx_id' is not null then raise exception 'Unexpected bank movement';end if;
 if op in ('redeem','expire') then
  remaining:=qty;
  for l in select * from public.rewards_lots where user_id=u and account_id=p_account and quantity_remaining>0 and exists(select 1 from public.rewards_transactions earn where earn.id=earn_tx_id and earn.user_id=u and earn.account_id=p_account and earn.status='posted' and earn.effective_date<=dt) and ((op='redeem' and (expires_on is null or expires_on>=dt)) or (op='expire' and expires_on<dt)) order by expires_on nulls last,(select effective_date from public.rewards_transactions where id=earn_tx_id),created_at,id for update loop
   exit when remaining=0;take:=least(remaining,l.quantity_remaining);
   alloc:=alloc||jsonb_build_array(jsonb_build_object('lot_id',l.id,'quantity',take::text,'expires',l.expires_on));
   update public.rewards_lots set quantity_remaining=quantity_remaining-take where id=l.id;
   remaining:=remaining-take;
  end loop;
  if remaining<>0 then raise exception 'Insufficient eligible native source lots';end if;
  newqty:=a.current_balance-qty;
 elsif op='reverse' then
  for j in select value from jsonb_array_elements(orig.lot_allocations) loop
   select * into l from public.rewards_lots where id=(j->>'lot_id')::uuid and account_id=p_account and user_id=u for update;
   if not found or l.expires_on is distinct from (j->>'expires')::date or (l.expires_on is not null and l.expires_on<dt) then raise exception 'Historical lot expiry needs explicit source successor';end if;
   take:=(j->>'quantity')::numeric;
   if l.quantity_remaining+take>(select amount from public.rewards_transactions where id=l.earn_tx_id) then raise exception 'Restored quantity exceeds original source lot';end if;
   update public.rewards_lots set quantity_remaining=quantity_remaining+take where id=l.id;
  end loop;
  alloc:=orig.lot_allocations;newqty:=a.current_balance+qty;
 else newqty:=a.current_balance+qty;end if;
 insert into public.rewards_transactions(user_id,account_id,transaction_type,amount,fiat_equivalent,effective_date,expires_on,note,reason,idempotency_key,status) values(u,p_account,case when op='reverse' then 'adjust' else op end,qty,fiat,dt,case when op='earn' then ex else null end,ref,'Owner-attested exact provider occurrence','reward-source:'||p_id::text,'posted') returning id into rt;
 if op='earn' then insert into public.rewards_lots(user_id,account_id,earn_tx_id,quantity_remaining,expires_on) values(u,p_account,rt,qty,ex);end if;
 if bankid is not null then insert into public.rewards_tx_links(user_id,reward_tx_id,financial_tx_id,link_kind) values(u,rt,bankid::text,mode);end if;
 update public.rewards_accounts set current_balance=newqty,updated_at=clock_timestamp() where id=p_account and user_id=u;
 if newqty<>coalesce((select sum(quantity_remaining) from public.rewards_lots where user_id=u and account_id=p_account),0) then raise exception 'Native lot closure mismatch';end if;
 result:=jsonb_build_object('status','applied','quantity',newqty::text,'financial_posting',false,'source','owner_attested','settlement_amount',fiat::text);
 if bankid is not null then result:=result||jsonb_build_object('settlement_snapshot',jsonb_build_object('id',t.id,'account',bank.id,'date',t.date,'amount',t.amount::text,'category',t.category,'currency',bank.currency,'type',bank.type));end if;
 insert into public.finova_reward_source_events(id,user_id,account_id,operation,provider_reference,source_sha,source_ordinal,request,reward_tx_id,original_event_id,financial_tx_id,lot_allocations,result) values(p_id,u,p_account,op,ref,sha,ord,p_req,rt,origid,bankid,alloc,result);
 return result;
end$$;
revoke all on function public.finova_rewards_source_immutable(),public.create_my_source_reward_account(uuid,text,text,text),public.read_my_source_rewards(),public.apply_my_source_reward_event(uuid,uuid,jsonb) from public,anon,authenticated,service_role;
grant execute on function public.create_my_source_reward_account(uuid,text,text,text),public.read_my_source_rewards(),public.apply_my_source_reward_event(uuid,uuid,jsonb) to authenticated;
commit;
