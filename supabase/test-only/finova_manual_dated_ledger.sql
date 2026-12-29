-- Candidate only, installed after source reconciliation and permission guards.
begin;
create table public.finova_manual_ledger_receipts(id uuid primary key,user_id uuid not null references auth.users(id),source_key text not null,request jsonb not null,operation text not null check(operation in('income','expense','transfer','repayment','transfer_reverse')),reverses_id uuid unique references public.finova_manual_ledger_receipts(id),mirror_snapshot jsonb not null default '[]',result jsonb not null,created_at timestamptz default clock_timestamp(),unique(user_id,source_key));
create table public.finova_manual_ledger_members(transaction_id uuid primary key references public.transactions(id),receipt_id uuid not null references public.finova_manual_ledger_receipts(id),user_id uuid not null references auth.users(id),original_row jsonb not null);
create table public.finova_manual_ledger_transitions(id uuid primary key,user_id uuid not null references auth.users(id),receipt_id uuid not null references public.finova_manual_ledger_receipts(id),actor uuid not null references auth.users(id),action text not null check(action in('cancel','approve','reject','edit')),request jsonb not null,before_rows jsonb not null,after_rows jsonb not null,before_mirrors jsonb not null,after_mirrors jsonb not null,result jsonb not null,created_at timestamptz default clock_timestamp());
create table public.finova_manual_ledger_guard(transaction_id uuid primary key,xid bigint not null);
alter table public.finova_manual_ledger_receipts enable row level security;alter table public.finova_manual_ledger_members enable row level security;alter table public.finova_manual_ledger_transitions enable row level security;alter table public.finova_manual_ledger_guard enable row level security;
revoke all on public.finova_manual_ledger_receipts,public.finova_manual_ledger_members,public.finova_manual_ledger_transitions,public.finova_manual_ledger_guard from public,anon,authenticated,service_role;
create function public.finova_manual_immutable() returns trigger language plpgsql set search_path='' as $$begin raise exception 'Manual ledger evidence is immutable';end$$;
create trigger finova_manual_receipt_immutable before update or delete on public.finova_manual_ledger_receipts for each row execute function public.finova_manual_immutable();
create trigger finova_manual_member_immutable before update or delete on public.finova_manual_ledger_members for each row execute function public.finova_manual_immutable();
create trigger finova_manual_transition_immutable before update or delete on public.finova_manual_ledger_transitions for each row execute function public.finova_manual_immutable();
create function public.finova_manual_guard_row() returns trigger language plpgsql security definer set search_path='' as $$begin
 if exists(select 1 from public.finova_manual_ledger_members where transaction_id=old.id) and (tg_op='DELETE' or not exists(select 1 from public.finova_manual_ledger_guard where transaction_id=old.id and xid=txid_current())) then raise exception 'Manual source transaction requires its audited atomic action; direct edit/delete denied';end if;
 if tg_op='DELETE' then return old;end if;return new;
end$$;
create trigger finova_manual_guard_row before update or delete on public.transactions for each row execute function public.finova_manual_guard_row();
create function public.finova_manual_guard_mirror() returns trigger language plpgsql security definer set search_path='' as $$declare oldid uuid;newid uuid;z uuid;begin
 if tg_op<>'INSERT' then oldid:=old.source_transaction_id;end if;if tg_op<>'DELETE' then newid:=new.source_transaction_id;end if;
 foreach z in array array[oldid,newid] loop
 if z is not null and exists(select 1 from public.finova_manual_ledger_members where transaction_id=z) and not exists(select 1 from public.finova_manual_ledger_guard where transaction_id=z and xid=txid_current()) then raise exception 'Managed manual source mirror requires exact audited movement';end if;
 end loop;
 if tg_op='DELETE' then return old;end if;return new;end$$;
create trigger finova_manual_guard_mirror before insert or update or delete on public.budget_shared_transactions for each row execute function public.finova_manual_guard_mirror();
revoke all on function public.finova_manual_guard_mirror() from public,anon,authenticated,service_role;
create function public.finova_manual_actor(p_user uuid) returns text language sql stable security definer set search_path='' as $$select lower(trim(role)) from public.users where id=p_user and approved and not signup_rejected and lower(trim(role)) in('admin','restricted')$$;
create function public.finova_manual_exact(p_value text,p_allow_zero boolean default false) returns numeric language plpgsql immutable set search_path='' as $$declare n numeric;begin if coalesce(p_value,'')!~'^[0-9]{1,14}([.][0-9]{1,2})?$' then raise exception 'Exact positive currency amount, no rounding required';end if;n:=p_value::numeric;if n<0 or (n=0 and not p_allow_zero) then raise exception 'Exact positive currency amount required';end if;return n;end$$;
create function public.finova_manual_source_window(p_account uuid,p_date date,p_user uuid) returns void language plpgsql stable security definer set search_path='' as $$declare x jsonb;cut date;direct_cut date;tbl text;held boolean;reviews_table text;begin
 if p_date is null or p_date>timezone('Asia/Riyadh',clock_timestamp())::date or exists(select 1 from public.period_locks where user_id=p_user and year_month=to_char(p_date,'YYYY-MM')) then raise exception 'Original date is future, missing or locked';end if;
 -- Immutable cutoff registry remains authoritative even after a new movement changes current mark.
 if to_regclass('public.recovered_bank_scope_commits') is not null then execute 'select max(greatest(issuer_cutoff,owner_cutoff)) from public.recovered_bank_scope_commits where user_id=$1 and account_id=$2' into direct_cut using p_user,p_account;cut:=greatest(cut,direct_cut);end if;
 if to_regclass('public.recovered_complete_bank_economic_commits') is not null then execute 'select max(greatest(issuer_end,owner_cutoff)) from public.recovered_complete_bank_economic_commits where user_id=$1 and account_id=$2' into direct_cut using p_user,p_account;cut:=greatest(cut,direct_cut);end if;
 foreach tbl in array array['recovered_card_issuer','recovered_card_export','recovered_nonzero_card'] loop
 if to_regclass('public.'||tbl||'_commits') is not null and to_regclass('public.'||tbl||'_reviews') is not null then
  execute format('select max(greatest(nullif(r.plan->>''owner_cutoff'','''')::date,nullif(r.plan->>''issuer_cutoff'','''')::date)) from public.%I c join public.%I r on r.id=c.review_id where c.user_id=$1 and c.account_id=$2',tbl||'_commits',tbl||'_reviews') into direct_cut using p_user,p_account;cut:=greatest(cut,direct_cut);
 end if;end loop;
 if p_user=auth.uid() and public.finova_manual_actor(p_user)='admin' then
  if to_regprocedure('public.read_my_complete_bank_economic_reconciliations()') is not null then for x in select value from jsonb_array_elements(public.read_my_complete_bank_economic_reconciliations()) loop if x->>'account_id'=p_account::text then cut:=greatest(cut,nullif(x->>'owner_cutoff','')::date,nullif(x->>'issuer_cutoff','')::date);end if;end loop;end if;
  if to_regprocedure('public.read_my_recovered_card_issuer_ledgers()') is not null then for x in select value from jsonb_array_elements(public.read_my_recovered_card_issuer_ledgers()) loop if x->>'account_id'=p_account::text then cut:=greatest(cut,nullif(x->>'owner_cutoff','')::date,nullif(x->>'issuer_cutoff','')::date);end if;end loop;end if;
 else
  -- A share reviewer can only approve the already authorized member submission,
  -- never bypass that member's independently reviewed account source window.
  foreach tbl in array array['recovered_complete_bank_economic_commits','recovered_bank_scope_commits','recovered_card_issuer_commits','recovered_card_export_commits','recovered_nonzero_card_commits'] loop
   if to_regclass('public.'||tbl) is not null then execute format('select exists(select 1 from public.%I z where z.user_id=$1 and z.account_id=$2)',tbl) into held using p_user,p_account;if held then raise exception 'Member account has independent reviewed source; account-owner source review required';end if;end if;
  end loop;
 end if;
 if cut is not null and p_date<=cut then raise exception 'Historical date overlaps independently reviewed account source; use source reconciliation, not a duplicate manual posting';end if;
 -- A record cannot rewrite a recovered source-authority row by its id. Actual source history remains guarded.
end$$;
create function public.finova_manual_account(p_user uuid,p_account uuid,p_date date) returns public.accounts language plpgsql security definer set search_path='' as $$declare a public.accounts%rowtype;begin select * into a from public.accounts where id=p_account and user_id=p_user for update;if not found or a.type not in('Checking','Savings','Cash','Credit') or a.currency not in('SAR','USD') or nullif(trim(coalesce(a.owner,'')),'') is not null then raise exception 'Own personal cash/bank/card account required';end if;perform public.finova_manual_source_window(p_account,p_date,p_user);return a;end$$;
create function public.finova_manual_delta(p_user uuid,p_account uuid,p_delta numeric,p_date date) returns void language plpgsql security definer set search_path='' as $$declare a public.accounts%rowtype;l public.liabilities%rowtype;cnt int;newbal numeric;begin
 a:=public.finova_manual_account(p_user,p_account,p_date);newbal:=a.balance+p_delta;
 if a.balance is null or a.balance::text in('NaN','Infinity','-Infinity') or (a.type<>'Credit' and newbal<0) then raise exception 'Account balance insufficient or unverified';end if;
 if a.type='Credit' then
  select count(*) into cnt from public.liabilities where user_id=p_user and account_id=p_account and type='Credit Card' and coalesce(status,'Active')='Active';
  if cnt>1 then raise exception 'Multiple active credit liability mirrors held';end if;
  if cnt=1 then select * into l from public.liabilities where user_id=p_user and account_id=p_account and type='Credit Card' and coalesce(status,'Active')='Active' for update;if l.amount is distinct from a.balance or nullif(trim(coalesce(l.owner,'')),'') is not null then raise exception 'Credit liability mirror differs; reconcile first';end if;update public.liabilities set amount=newbal,updated_at=clock_timestamp() where id=l.id;end if;
 end if;
 update public.accounts set balance=newbal,updated_at=clock_timestamp() where id=p_account and user_id=p_user;
end$$;
create function public.finova_manual_lines(p_req jsonb,p_amount numeric,p_user uuid,p_role text) returns jsonb language plpgsql stable security definer set search_path='' as $$declare arr jsonb;linev jsonb;cat text;v numeric;sumv numeric:=0;outv jsonb:='[]';notev text:=coalesce(p_req->>'note','');begin
 if position('__FINOVA_SPLITS__' in notev)>0 then arr:=(trim(split_part(notev,'__FINOVA_SPLITS__',2))::jsonb)->'lines';if jsonb_typeof(arr)<>'array' or jsonb_array_length(arr)<2 or position('__FINOVA_INSTALLMENT' in notev)>0 then raise exception 'Exact split source required; use specialized installment lifecycle';end if;
 else arr:=jsonb_build_array(jsonb_build_object('category',p_req->>'budgetCategory','amount',p_amount::text));end if;
 for linev in select value from jsonb_array_elements(arr) loop
  cat:=trim(coalesce(linev->>'category',''));v:=public.finova_manual_exact(linev->>'amount');
  if cat='' or length(cat)>140 or exists(select 1 from jsonb_array_elements(outv) z where lower(z->>'category')=lower(cat)) then raise exception 'Explicit distinct budget category required';end if;
  if not exists(select 1 from public.budgets where user_id=p_user and lower(trim(category))=lower(cat)) and not exists(select 1 from public.categories where lower(trim(name))=lower(cat)) and not exists(select 1 from public.budget_shares where shared_with_user_id=p_user and lower(trim(coalesce(category,''))) in('', 'all',lower(cat))) then raise exception 'Budget category is not registered';end if;
  if p_role='restricted' and not exists(select 1 from public.permissions p join public.categories c on c.id=p.category_id where p.user_id=p_user and lower(trim(c.name))=lower(cat)) and not exists(select 1 from public.budget_shares where shared_with_user_id=p_user and lower(trim(coalesce(category,''))) in('', 'all',lower(cat))) then raise exception 'Restricted category denied';end if;
  sumv:=sumv+v;outv:=outv||jsonb_build_array(jsonb_build_object('category',cat,'amount',v::text));
 end loop;
 if sumv<>p_amount then raise exception 'Split allocation must exactly equal actual expense';end if;return outv;
end$$;
create function public.finova_manual_mirror(p_tx uuid,p_user uuid,p_lines jsonb,p_status text) returns void language plpgsql security definer set search_path='' as $$declare t public.transactions%rowtype;linev jsonb;cat text;v numeric;begin
 select * into strict t from public.transactions where id=p_tx and user_id=p_user;
 if t.type<>'expense' or t.category in('Transfer','Fee') then return;end if;
 -- Old mirror for this managed occurrence remains auditable through transition snapshots.
 delete from public.budget_shared_transactions where source_transaction_id=p_tx and contributor_user_id=p_user;
 for linev in select value from jsonb_array_elements(p_lines) loop
  cat:=linev->>'category';v:=(linev->>'amount')::numeric;
  insert into public.budget_shared_transactions(owner_user_id,contributor_user_id,contributor_email,source_transaction_id,budget_category,amount,transaction_date,description,status)
  select distinct owner_user_id,p_user,null,p_tx,cat,v,t.date,t.description,p_status from public.budget_shares where shared_with_user_id=p_user and owner_user_id<>p_user and lower(trim(coalesce(category,''))) in('', 'all',lower(cat));
 end loop;
end$$;
create function public.finova_manual_lock(p_user uuid) returns void language plpgsql security definer set search_path='' as $$begin perform pg_advisory_xact_lock(hashtextextended('manual-ledger:'||p_user::text,0));lock table public.accounts,public.transactions,public.liabilities,public.budget_shared_transactions,public.budget_shares,public.period_locks,public.finova_manual_ledger_receipts,public.finova_manual_ledger_members,public.finova_manual_ledger_transitions in share row exclusive mode;end$$;
create function public.create_my_manual_ledger_event(p_id uuid,p_req jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid();role_name text:=public.finova_manual_actor(u);op text:=p_req->>'operation';dt date;amt numeric;fee numeric:=0;inamt numeric;aid uuid;bid uuid; a public.accounts%rowtype;b public.accounts%rowtype;txid uuid;grp uuid;feeid uuid;toid uuid;origid uuid;prior public.finova_manual_ledger_receipts%rowtype;orig public.finova_manual_ledger_receipts%rowtype;keyv text;statusv text;des text;cat text;budget text;lines jsonb:='[]';ids uuid[];result jsonb;source_ref text:=lower(trim(coalesce(p_req->>'source_reference','')));recordv record;begin
 if role_name is null or p_id is null or p_req->'confirmed' is distinct from 'true'::jsonb or op not in('income','expense','transfer','repayment','transfer_reverse') then raise exception 'Approved user and explicit original-source confirmation required';end if;
 if role_name='restricted' and op<>'expense' then raise exception 'Restricted role may submit assigned expenses only';end if;
 dt:=(p_req->>'date')::date;amt:=public.finova_manual_exact(p_req->>'amount');aid:=(p_req->>'account_id')::uuid;des:=trim(coalesce(p_req->>'description',''));cat:=trim(coalesce(p_req->>'category',''));budget:=nullif(trim(coalesce(p_req->>'budgetCategory','')),'');
 if length(source_ref)>180 or length(des) not between 1 and 200 or (op in('income','expense') and (cat='' or length(cat)>140 or lower(cat) in('transfer','transfers','opening balance','reconciliation adjustment','rewards statement credit','rewards cash deposit','merchant refund','refund','debt payment','debt_payment') or cat ilike 'source movement%' or cat ilike 'exceptional%' or cat ilike '%reimbursement%')) then raise exception 'Use dedicated source, refund, rewards, repayment or reconciliation workflow';end if;
 if coalesce(p_req->>'note','') ilike '%__FINOVA_INSTALLMENT%' or coalesce(p_req->>'note','') ilike '%installment_payment:%' or coalesce(p_req->>'note','') ilike '%__INSTALLMENT_PAYMENT__%' or coalesce(p_req->>'note','') ilike '%[InstallmentPayment:%' then raise exception 'Use dedicated installment source receipt';end if;
 perform public.finova_manual_lock(u);
 keyv:=case when source_ref<>'' then 'source:'||source_ref else 'form:'||encode(sha256(convert_to(p_req::text,'UTF8')),'hex') end;
 select * into prior from public.finova_manual_ledger_receipts where id=p_id or (user_id=u and source_key=keyv) order by (id=p_id) desc limit 1;
 if found then if prior.user_id=u and prior.request=p_req then if exists(select 1 from public.finova_manual_ledger_members m join public.transactions t on t.id=m.transaction_id where m.receipt_id=prior.id and t.status='Rejected') then raise exception 'Original source occurrence already cancelled/rejected; no new posting';end if;return prior.result||jsonb_build_object('idempotent',true,'status',(select t.status from public.finova_manual_ledger_members m join public.transactions t on t.id=m.transaction_id where m.receipt_id=prior.id order by m.transaction_id limit 1));end if;raise exception 'Source reference or request already used for a different movement';end if;
 a:=public.finova_manual_account(u,aid,dt);
 statusv:=case when role_name='restricted' then 'Pending' else 'Approved' end;
 if op in('income','expense') then
  if op='income' and a.type='Credit' then raise exception 'Credit repayments are paired transfers, not income';end if;
  if exists(select 1 from public.transactions t where t.user_id=u and t."accountId"=aid and t.date=dt and t.amount=(case when op='expense' then -amt else amt end) and lower(trim(t.description))=lower(des) and coalesce(t.status,'Approved')<>'Rejected' and (source_ref='' or not exists(select 1 from public.finova_manual_ledger_members m where m.transaction_id=t.id))) then raise exception 'Matching existing original movement; review exact duplicate or source occurrence';end if;
  if op='expense' then lines:=public.finova_manual_lines(p_req,amt,u,role_name);end if;
  insert into public.transactions(user_id,date,description,amount,type,category,"accountId","budgetCategory",budget_category,subcategory,"transactionNature",transaction_nature,"expenseType",expense_type,status,note) values(u,dt,des,case when op='expense' then -amt else amt end,op,cat,aid,budget,budget,nullif(p_req->>'subcategory',''),p_req->>'transactionNature',p_req->>'transactionNature',p_req->>'expenseType',p_req->>'expenseType',statusv,p_req->>'note') returning id into txid;ids:=array[txid];
  if statusv='Approved' then perform public.finova_manual_delta(u,aid,case when op='expense' then -amt else amt end,dt);end if;
  if op='expense' then perform public.finova_manual_mirror(txid,u,lines,statusv);end if;
 else
  bid:=(p_req->>'to_account_id')::uuid;b:=public.finova_manual_account(u,bid,dt);fee:=public.finova_manual_exact(coalesce(p_req->>'fee','0'),true);
  if aid=bid or role_name<>'admin' then raise exception 'Distinct own accounts required';end if;
  inamt:=public.finova_manual_exact(coalesce(p_req->>'inbound_amount',p_req->>'amount'));
  if a.currency=b.currency and inamt<>amt then raise exception 'Same-currency principal must match exactly';end if;
  if a.currency<>b.currency and (source_ref='' or p_req->>'inbound_amount' is null) then raise exception 'Cross-currency transfer requires exact received principal and source reference, not estimated FX';end if;
  if op='transfer_reverse' then
   origid:=(p_req->>'reverses_id')::uuid;select * into orig from public.finova_manual_ledger_receipts where id=origid and user_id=u and operation in('transfer','repayment');
   if not found or exists(select 1 from public.finova_manual_ledger_receipts where reverses_id=origid) or exists(select 1 from public.finova_manual_ledger_transitions where receipt_id=origid and action='cancel') or aid::text<>orig.request->>'to_account_id' or bid::text<>orig.request->>'account_id' or amt<>coalesce(orig.request->>'inbound_amount',orig.request->>'amount')::numeric or inamt<>(orig.request->>'amount')::numeric or dt<(orig.request->>'date')::date or fee<>0 or source_ref='' then raise exception 'Exact prior transfer principal and independently confirmed reversal required';end if;
  else
   if a.type='Credit' or (op='repayment' and (b.type<>'Credit' or a.type not in('Checking','Savings','Cash') or b.balance>=0 or inamt> -b.balance)) or (op='transfer' and b.type='Credit') then raise exception 'Repayment requires bank-to-card and no unsupported excess; ordinary transfer excludes cards';end if;
  end if;
  if exists(select 1 from public.transactions t join public.transactions x on coalesce(x."transferGroupId",x.transfer_group_id)=coalesce(t."transferGroupId",t.transfer_group_id) where t.user_id=u and x.user_id=u and t."accountId"=aid and x."accountId"=bid and t.date=dt and x.date=dt and t.amount=-amt and x.amount=inamt and t.status='Approved' and x.status='Approved' and (source_ref='' or not exists(select 1 from public.finova_manual_ledger_members m where m.transaction_id=t.id))) then raise exception 'Matching historical transfer already exists';end if;
  grp:=gen_random_uuid();insert into public.transactions(user_id,date,description,amount,type,category,"accountId","transferGroupId",transfer_group_id,"transferRole",transfer_role,status,note) values(u,dt,des,-amt,'expense','Transfer',aid,grp,grp,'principal_out','principal_out','Approved',p_req->>'note') returning id into txid;
  insert into public.transactions(user_id,date,description,amount,type,category,"accountId","transferGroupId",transfer_group_id,"transferRole",transfer_role,status,note) values(u,dt,des,inamt,'income','Transfer',bid,grp,grp,'principal_in','principal_in','Approved',p_req->>'note') returning id into toid;ids:=array[txid,toid];
  if fee>0 then insert into public.transactions(user_id,date,description,amount,type,category,"accountId","transferGroupId",transfer_group_id,"transferRole",transfer_role,status,note) values(u,dt,'Transfer fee: '||des,-fee,'expense','Fee',aid,grp,grp,'fee','fee','Approved',p_req->>'note') returning id into feeid;ids:=array_append(ids,feeid);end if;
  perform public.finova_manual_delta(u,aid,-amt-fee,dt);perform public.finova_manual_delta(u,bid,inamt,dt);
 end if;
 result:=jsonb_build_object('status',statusv,'receipt_id',p_id,'transaction_id',txid,'transaction_ids',to_jsonb(ids),'transfer_group_id',grp,'financial_posting',statusv='Approved');
 insert into public.finova_manual_ledger_receipts(id,user_id,source_key,request,operation,reverses_id,mirror_snapshot,result) values(p_id,u,keyv,p_req,op,origid,(select coalesce(jsonb_agg(to_jsonb(z) order by z.id),'[]') from public.budget_shared_transactions z where source_transaction_id=any(ids) and contributor_user_id=u),result);
 insert into public.finova_manual_ledger_members select t.id,p_id,u,to_jsonb(t) from public.transactions t where t.id=any(ids);
 return result;
end$$;
create function public.finova_manual_linked(p_id uuid) returns boolean language plpgsql stable security definer set search_path='' as $$declare tbl text;hit boolean;begin
 foreach tbl in array array['rewards_tx_links','third_party_reimbursement_claims','reimbursement_payment_intents','typed_recovery_intents','original_refund_commits','recovered_recurring_bill_receipts','bnpl_lifecycle_events','exceptional_movement_evidence','exceptional_economic_recognition'] loop
 if to_regclass('public.'||tbl) is not null then execute format('select exists(select 1 from public.%I z where $1::text in(to_jsonb(z)->>''transaction_id'',to_jsonb(z)->>''source_transaction_id'',to_jsonb(z)->>''financial_transaction_id'',to_jsonb(z)->>''financial_tx_id'',to_jsonb(z)->>''purchase_id'',to_jsonb(z)->>''receipt_id''))',tbl) into hit using p_id;if hit then return true;end if;end if;
 end loop;return false;end$$;
revoke all on function public.finova_manual_linked(uuid) from public,anon,authenticated,service_role;
create function public.finova_manual_pending_review_access(p_actor uuid,p_owner uuid,p_lines jsonb) returns boolean language sql stable security definer set search_path='' as $$select public.finova_manual_actor(p_actor)='admin' and (p_actor=p_owner or (jsonb_array_length(p_lines)>0 and not exists(select 1 from jsonb_array_elements(p_lines) z where not exists(select 1 from public.budget_shares s where s.owner_user_id=p_actor and s.shared_with_user_id=p_owner and lower(trim(coalesce(s.category,''))) in('','all',lower(z->>'category'))))))$$;
create function public.read_my_manual_ledger_events() returns jsonb language plpgsql stable security definer set search_path='' as $$
declare u uuid:=auth.uid();v jsonb;begin
 if public.finova_manual_actor(u) is null then raise exception 'Approved user required';end if;
 select coalesce(jsonb_agg(jsonb_build_object('receipt_id',r.id,'operation',r.operation,'date',r.request->>'date','description',r.request->>'description','amount',r.request->>'amount','account_id',r.request->>'account_id','to_account_id',r.request->>'to_account_id','fee',r.request->>'fee','inbound_amount',r.request->>'inbound_amount','source_reference',r.request->>'source_reference','transaction_ids',r.result->'transaction_ids','status',(select t.status from public.transactions t join public.finova_manual_ledger_members m on m.transaction_id=t.id where m.receipt_id=r.id order by t.id limit 1),'reversed',exists(select 1 from public.finova_manual_ledger_receipts z where z.reverses_id=r.id),'current_rows',(select jsonb_agg(jsonb_build_object('id',t.id,'date',t.date,'amount',t.amount::text,'description',t.description,'status',t.status,'account_id',t."accountId",'category',t.category) order by t.id) from public.transactions t join public.finova_manual_ledger_members z on z.transaction_id=t.id where z.receipt_id=r.id),'audit_count',(select count(*) from public.finova_manual_ledger_transitions z where z.receipt_id=r.id)) order by r.created_at desc),'[]') into v from public.finova_manual_ledger_receipts r where r.user_id=u;
 return v;
end$$;
create function public.read_my_manual_pending_reviews() returns jsonb language plpgsql stable security definer set search_path='' as $$declare u uuid:=auth.uid();v jsonb:='[]';r record;lines jsonb;begin
 if public.finova_manual_actor(u)<>'admin' then raise exception 'Approved reviewer required';end if;
 for r in select e.user_id,e.id receipt_id,t.id transaction_id,t.date,t.description,t.amount,t.category,coalesce(t."budgetCategory",t.budget_category) budget_category,e.request||jsonb_build_object('note',t.note,'budgetCategory',coalesce(t."budgetCategory",t.budget_category)) request from public.finova_manual_ledger_receipts e join public.finova_manual_ledger_members m on m.receipt_id=e.id join public.transactions t on t.id=m.transaction_id where t.status='Pending' and e.operation='expense' and (e.user_id=u or exists(select 1 from public.budget_shares s where s.owner_user_id=u and s.shared_with_user_id=e.user_id)) loop
  if r.user_id<>u and not exists(select 1 from public.budget_shares where owner_user_id=u and shared_with_user_id=r.user_id) then continue;end if;
  begin lines:=public.finova_manual_lines(r.request,abs(r.amount),r.user_id,'restricted');exception when others then continue;end;
  if public.finova_manual_pending_review_access(u,r.user_id,lines) then v:=v||jsonb_build_array(jsonb_build_object('receipt_id',r.receipt_id,'transaction_id',r.transaction_id,'date',r.date,'description',r.description,'amount',r.amount::text,'budget_category',r.budget_category,'status','Pending'));end if;
 end loop;return v;
end$$;
create function public.apply_my_manual_ledger_transition(p_id uuid,p_transaction uuid,p_req jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid();role_name text:=public.finova_manual_actor(actor);act text:=p_req->>'action';r public.finova_manual_ledger_receipts%rowtype;m public.finova_manual_ledger_members%rowtype;oldtrans public.finova_manual_ledger_transitions%rowtype;t public.transactions%rowtype;x public.transactions%rowtype;dt date;amt numeric;newamt numeric;lines jsonb:='[]';beforev jsonb;afterv jsonb;expected jsonb;before_mirrors jsonb;after_mirrors jsonb;expected_mirrors jsonb;res jsonb;u uuid;cat text;des text;budget text;newstatus text;aid uuid;begin
 if role_name is null or p_id is null or p_transaction is null or act not in('cancel','approve','reject','edit') or p_req->'confirmed' is distinct from 'true'::jsonb then raise exception 'Approved actor, exact audited action and confirmation required';end if;
 select * into m from public.finova_manual_ledger_members where transaction_id=p_transaction;if not found then raise exception 'Existing historic/source-linked transaction is not a manual receipt; use its source-specific audited review';end if;
 select * into r from public.finova_manual_ledger_receipts where id=m.receipt_id;u:=r.user_id;
 if (act in('cancel','edit') and actor<>u) or (act in('approve','reject') and role_name<>'admin') then raise exception 'Manual ledger transition not authorized';end if;
 perform public.finova_manual_lock(u);
 select * into oldtrans from public.finova_manual_ledger_transitions where id=p_id;if found then if oldtrans.actor=actor and oldtrans.receipt_id=r.id and oldtrans.request=p_req then return oldtrans.result||jsonb_build_object('idempotent',true);end if;raise exception 'Transition request identifier conflict';end if;
 select coalesce(jsonb_agg(to_jsonb(ztx) order by ztx.id),'[]') into beforev from public.transactions ztx join public.finova_manual_ledger_members z on z.transaction_id=ztx.id where z.receipt_id=r.id;
 select after_rows,z.after_mirrors into expected,expected_mirrors from public.finova_manual_ledger_transitions z where receipt_id=r.id order by created_at desc,id desc limit 1;
 if not found then select coalesce(jsonb_agg(original_row order by transaction_id),'[]') into expected from public.finova_manual_ledger_members where receipt_id=r.id;expected_mirrors:=r.mirror_snapshot;end if;
 select coalesce(jsonb_agg(to_jsonb(k) order by k.id),'[]') into before_mirrors from public.budget_shared_transactions k join public.finova_manual_ledger_members z on z.transaction_id=k.source_transaction_id where z.receipt_id=r.id and k.contributor_user_id=u;
 if before_mirrors is distinct from expected_mirrors then raise exception 'Shared budget source mirror changed; exact scoped review required';end if;
 if beforev is distinct from expected then raise exception 'Manual original row or source membership changed; review required';end if;
 select * into strict t from public.transactions where id=p_transaction and user_id=u;
 if t.status='Rejected' or exists(select 1 from public.finova_manual_ledger_receipts where reverses_id=r.id) or r.reverses_id is not null then raise exception 'Already cancelled/reversed or linked reversal; source history preserved';end if;
 -- All source-linked claims are independent lifecycles. Existing source triggers also protect canonical history.
 for x in select t2.* from public.transactions t2 join public.finova_manual_ledger_members z on z.transaction_id=t2.id where z.receipt_id=r.id for update loop
  if coalesce(x."statementId",x.reconciliation_adjustment_id,x.historical_transfer_restoration_id,x.historical_false_transfer_reclassification_id) is not null or coalesce(x."recurringId",x.recurring_id) is not null then raise exception 'Source-linked or scheduled history requires its own audit';end if;
  if public.finova_manual_linked(x.id) then raise exception 'Linked specialized source requires its own audit';end if;
  perform public.finova_manual_source_window(x."accountId",x.date,u);
 end loop;
 if r.operation='expense' then lines:=public.finova_manual_lines(r.request||jsonb_build_object('note',t.note,'budgetCategory',coalesce(t."budgetCategory",t.budget_category)),abs(t.amount),u,public.finova_manual_actor(u));end if;
 if act in('approve','reject') then
  if r.operation<>'expense' or t.status<>'Pending' or not public.finova_manual_pending_review_access(actor,u,lines) then raise exception 'Pending expense and exact share-review authorization required';end if;
  if act='approve' then perform public.finova_manual_delta(u,t."accountId",t.amount,t.date);newstatus:='Approved';else newstatus:='Rejected';end if;
  insert into public.finova_manual_ledger_guard values(t.id,txid_current());update public.transactions set status=newstatus,rejection_reason=case when act='reject' then nullif(trim(p_req->>'reason'),'') else null end,updated_at=clock_timestamp() where id=t.id;
  perform public.finova_manual_mirror(t.id,u,lines,newstatus);
  delete from public.finova_manual_ledger_guard where transaction_id=t.id;
 elsif act='cancel' then
  if coalesce(length(trim(p_req->>'reason')),0)<3 then raise exception 'Cancellation of erroneous manual record needs reason; actual bank reversal is separate';end if;
  -- Entire group, never a single principal leg. Apply credits first so group reversal of same accounts is atomic.
  for x in select t2.* from public.transactions t2 join public.finova_manual_ledger_members z on z.transaction_id=t2.id where z.receipt_id=r.id order by t2.amount asc,t2.id loop
   if x.status='Approved' then perform public.finova_manual_delta(u,x."accountId",-x.amount,x.date);end if;
   insert into public.finova_manual_ledger_guard values(x.id,txid_current());update public.transactions set status='Rejected',rejection_reason='Erroneous record cancelled: '||trim(p_req->>'reason'),updated_at=clock_timestamp() where id=x.id;
   update public.budget_shared_transactions set status='Rejected' where source_transaction_id=x.id and contributor_user_id=u;delete from public.finova_manual_ledger_guard where transaction_id=x.id;
  end loop;newstatus:='Rejected';
 else
  if r.operation not in('income','expense') or t.status not in('Approved','Pending') or (t.status='Approved' and role_name<>'admin') or coalesce(length(trim(p_req->>'reason')),0)<3 then raise exception 'Edit only ordinary manual record with explicit correction reason; transfer group needs cancellation/reversal';end if;
  dt:=(p_req->>'date')::date;amt:=public.finova_manual_exact(p_req->>'amount');aid:=(p_req->>'account_id')::uuid;cat:=trim(coalesce(p_req->>'category',''));des:=trim(coalesce(p_req->>'description',''));budget:=nullif(trim(coalesce(p_req->>'budgetCategory','')),'');newamt:=case when t.type='expense' then -amt else amt end;
  if coalesce(p_req->>'note','') ilike '%__FINOVA_INSTALLMENT%' or coalesce(p_req->>'note','') ilike '%__INSTALLMENT_PAYMENT__%' or coalesce(p_req->>'note','') ilike '%[InstallmentPayment:%' or p_req->>'operation'<>r.operation or cat='' or des='' or lower(cat) in('transfer','transfers','opening balance','reconciliation adjustment','rewards statement credit','rewards cash deposit','merchant refund','refund','debt payment','debt_payment') or cat ilike 'source movement%' or cat ilike 'exceptional%' or cat ilike '%reimbursement%' then raise exception 'Unsafe or changed transaction type; use independent source workflow';end if;
  perform public.finova_manual_account(u,aid,dt);
  if t.type='expense' then lines:=public.finova_manual_lines(p_req,amt,u,role_name);else lines:='[]';if (select type from public.accounts where id=aid)='Credit' then raise exception 'Card repayment is a transfer';end if;end if;
  if exists(select 1 from public.transactions z where z.user_id=u and z.id<>t.id and z."accountId"=aid and z.date=dt and z.amount=newamt and lower(trim(z.description))=lower(des) and z.status<>'Rejected') then raise exception 'Matching existing movement; correction duplicate held';end if;
  if t.status='Approved' then if t."accountId"=aid then perform public.finova_manual_delta(u,aid,newamt-t.amount,dt);else perform public.finova_manual_delta(u,t."accountId",-t.amount,t.date);perform public.finova_manual_delta(u,aid,newamt,dt);end if;end if;
  insert into public.finova_manual_ledger_guard values(t.id,txid_current());update public.transactions set date=dt,description=des,amount=newamt,category=cat,"accountId"=aid,"budgetCategory"=budget,budget_category=budget,subcategory=nullif(p_req->>'subcategory',''),"transactionNature"=p_req->>'transactionNature',transaction_nature=p_req->>'transactionNature',"expenseType"=p_req->>'expenseType',expense_type=p_req->>'expenseType',note=p_req->>'note',updated_at=clock_timestamp() where id=t.id;
  perform public.finova_manual_mirror(t.id,u,lines,t.status);delete from public.finova_manual_ledger_guard where transaction_id=t.id;newstatus:=t.status;
 end if;
 select jsonb_agg(to_jsonb(t2) order by t2.id) into afterv from public.transactions t2 join public.finova_manual_ledger_members z on z.transaction_id=t2.id where z.receipt_id=r.id;
 res:=jsonb_build_object('status',newstatus,'receipt_id',r.id,'transaction_id',p_transaction,'action',act,'financial_posting',act='approve' or (act in('cancel','edit') and t.status='Approved'));
 select coalesce(jsonb_agg(to_jsonb(k) order by k.id),'[]') into after_mirrors from public.budget_shared_transactions k join public.finova_manual_ledger_members z on z.transaction_id=k.source_transaction_id where z.receipt_id=r.id and k.contributor_user_id=u;
 insert into public.finova_manual_ledger_transitions(id,user_id,receipt_id,actor,action,request,before_rows,after_rows,before_mirrors,after_mirrors,result) values(p_id,u,r.id,actor,act,p_req,beforev,afterv,before_mirrors,after_mirrors,res);return res;
end$$;
revoke all on function public.finova_manual_immutable(),public.finova_manual_guard_row(),public.finova_manual_actor(uuid),public.finova_manual_exact(text,boolean),public.finova_manual_source_window(uuid,date,uuid),public.finova_manual_account(uuid,uuid,date),public.finova_manual_delta(uuid,uuid,numeric,date),public.finova_manual_lines(jsonb,numeric,uuid,text),public.finova_manual_mirror(uuid,uuid,jsonb,text),public.finova_manual_lock(uuid),public.finova_manual_pending_review_access(uuid,uuid,jsonb),public.read_my_manual_ledger_events(),public.read_my_manual_pending_reviews(),public.create_my_manual_ledger_event(uuid,jsonb),public.apply_my_manual_ledger_transition(uuid,uuid,jsonb) from public,anon,authenticated,service_role;
grant execute on function public.read_my_manual_ledger_events(),public.read_my_manual_pending_reviews(),public.create_my_manual_ledger_event(uuid,jsonb),public.apply_my_manual_ledger_transition(uuid,uuid,jsonb) to authenticated;
commit;
