begin;
create function public.read_exact_equivalent_group_settlement_scope(p_portfolio uuid) returns jsonb
language plpgsql stable security invoker set search_path='' as $$
declare uid uuid:=auth.uid();aid uuid;c public.exact_equivalent_group_commits%rowtype;g jsonb;current_rows jsonb;expected_rows jsonb;groups jsonb:='[]';members jsonb;facts jsonb;groupid uuid;scope_has_corporate_action boolean;
begin
 select a.id into aid from public.investment_portfolios p join public.accounts a on a.id=p.account_id where p.id=p_portfolio and p.user_id=uid and a.user_id=uid and a.type='Investment' and a.currency='SAR' and p.currency='USD' and nullif(trim(coalesce(a.owner,'')),'') is null and nullif(trim(coalesce(p.owner,'')),'') is null;
 if not found then raise exception 'Owned personal USD portfolio and SAR broker required.';end if;
 for c in select * from public.exact_equivalent_group_commits x where x.user_id=uid and x.account_id=aid and x.portfolio_id=p_portfolio and not exists(select 1 from public.exact_equivalent_group_revocations r where r.commit_id=x.id) order by x.symbol loop
  select jsonb_agg(to_jsonb(t) order by id) into current_rows from public.investment_transactions t where t.user_id=uid and t.account_id=aid and t.portfolio_id=p_portfolio and t.symbol=c.symbol and t.type in('buy','sell');
  expected_rows:=c.original_rows;
  if to_regclass('public.exact_group_singleton_date_corrections') is not null then
   select x.after_symbol_rows into expected_rows from public.exact_group_singleton_date_corrections x where x.user_id=uid and x.group_commit_id=c.id;
   if not found then expected_rows:=c.original_rows;end if;
  end if;
  if to_regclass('public.exact_group_singleton_date_reversals') is not null then
   select r.after_symbol_rows into expected_rows from public.exact_group_singleton_date_reversals r join public.exact_group_singleton_date_corrections x on x.id=r.correction_id where r.user_id=uid and x.group_commit_id=c.id;
   if not found then
    select x.after_symbol_rows into expected_rows from public.exact_group_singleton_date_corrections x where x.user_id=uid and x.group_commit_id=c.id;
    if not found then expected_rows:=c.original_rows;end if;
   end if;
  end if;
  if current_rows is distinct from expected_rows then continue;end if;
  select exists(select 1 from public.corporate_action_events e where e.user_id=uid and e.portfolio_id=p_portfolio and e.status='applied' and (e.symbol=c.symbol or e.linked_symbol=c.symbol) and e.action_type not in('dividend_cash','dividend_drip')) into scope_has_corporate_action;
  if scope_has_corporate_action then continue;end if;
  for g in select value from jsonb_array_elements(c.groups) loop
   groupid:=(g->>'id')::uuid;
   select jsonb_agg(jsonb_build_object('sourceId',s.evidence_id,'sourceHash',s.source_hash,'accountId',aid,'portfolioId',p_portfolio,'symbol',c.symbol,'date',s.fact->>'trade_date','type',s.fact->>'type','quantity',s.fact->>'quantity','cashAmount',abs((s.fact->>'source_reported_signed_sar')::numeric)::text,'cashCurrency','SAR','grossPriceBasisUsd',s.fact->>'price_basis_gross_usd') order by s.source_hash) into facts from public.exact_equivalent_group_sources s where s.commit_id=c.id and s.user_id=uid and s.group_id=groupid;
   select jsonb_agg(l.legacy_id order by l.legacy_id) into members from public.exact_equivalent_group_legacy l where l.commit_id=c.id and l.user_id=uid and l.group_id=groupid;
   if facts is null or members is null or jsonb_array_length(facts)<>jsonb_array_length(g->'source_ids') or jsonb_array_length(members)<>jsonb_array_length(g->'legacy_ids') then continue;end if;
   groups:=groups||jsonb_build_array(jsonb_build_object('accountId',aid,'portfolioId',p_portfolio,'symbol',c.symbol,'groupId',groupid,'sourceEvents',facts,'legacyIds',members,'authority','immutable_equivalent_source_group'));
  end loop;
 end loop;
 return jsonb_build_object('accountId',aid,'portfolioId',p_portfolio,'groups',groups,'isAccountClosingBalance',false,'nativeCurrency','SAR');
end;$$;
revoke all on function public.read_exact_equivalent_group_settlement_scope(uuid) from public,anon,service_role;
grant execute on function public.read_exact_equivalent_group_settlement_scope(uuid) to authenticated;

-- Native SAR source members have independently proven unique legacy links.
create function public.read_exact_native_sar_settlement_scope(p_portfolio uuid) returns jsonb
language plpgsql stable security invoker set search_path='' as $$
declare uid uuid:=auth.uid();aid uuid;c public.exact_native_sar_source_evidence%rowtype;link jsonb;f jsonb;current_rows jsonb;facts jsonb:='[]';source_id uuid;legacy_id uuid;
begin
 select a.id into aid from public.investment_portfolios p join public.accounts a on a.id=p.account_id where p.id=p_portfolio and p.user_id=uid and a.user_id=uid and a.type='Investment' and a.currency='SAR' and p.currency='USD' and nullif(trim(coalesce(a.owner,'')),'') is null and nullif(trim(coalesce(p.owner,'')),'') is null;
 if not found then raise exception 'Owned personal USD portfolio and SAR broker required.';end if;
 for c in select * from public.exact_native_sar_source_evidence x where x.user_id=uid and x.account_id=aid and x.portfolio_id=p_portfolio and not exists(select 1 from public.exact_native_sar_revocations r where r.commit_id=x.id) order by x.symbol loop
  select jsonb_agg(to_jsonb(t) order by id) into current_rows from public.investment_transactions t where t.user_id=uid and t.account_id=aid and t.portfolio_id=p_portfolio and t.symbol=c.symbol and t.type in('buy','sell');
  if current_rows is distinct from c.original_rows or exists(select 1 from public.corporate_action_events x where x.user_id=uid and x.portfolio_id=p_portfolio and x.status='applied' and (x.symbol=c.symbol or x.linked_symbol=c.symbol) and x.action_type not in('dividend_cash','dividend_drip')) then continue;end if;
  if jsonb_array_length(c.legacy_links)<>jsonb_array_length(c.exact_summary->'facts') then continue;end if;
  for link in select value from jsonb_array_elements(c.legacy_links) loop
   source_id:=(link->>'source_id')::uuid;legacy_id:=(link->>'legacy_id')::uuid;
   select value into f from jsonb_array_elements(c.exact_summary->'facts') where value->>'id'=source_id::text;
   if not found then continue;end if;
   if not exists(select 1 from public.investment_transactions t where t.id=legacy_id and t.user_id=uid and t.account_id=aid and t.portfolio_id=p_portfolio and t.symbol=c.symbol and t.date=f->>'trade_date' and t.type=f->>'type' and t.quantity=(f->>'quantity')::numeric) then continue;end if;
   facts:=facts||jsonb_build_array(jsonb_build_object('sourceId',source_id,'legacyId',legacy_id,'sourceHash',f->>'source_hash','accountId',aid,'portfolioId',p_portfolio,'symbol',c.symbol,'date',f->>'trade_date','type',f->>'type','quantity',f->>'quantity','cashAmount',abs((f->>'source_reported_signed_sar')::numeric)::text,'cashCurrency','SAR','grossPriceBasisSar',f->>'price_basis_gross_sar','authority','immutable_native_sar_source'));
  end loop;
 end loop;
 return jsonb_build_object('accountId',aid,'portfolioId',p_portfolio,'facts',facts,'isAccountClosingBalance',false,'nativeCurrency','SAR');
end;$$;
revoke all on function public.read_exact_native_sar_settlement_scope(uuid) from public,anon,service_role;
grant execute on function public.read_exact_native_sar_settlement_scope(uuid) to authenticated;
commit;
