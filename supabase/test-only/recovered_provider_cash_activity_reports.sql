-- TEST ONLY. Source-exclusive report from already independently reviewed monthly cash evidence.
-- No raw financial sums, posting, capital claim or aggregate ROI.
create function public.read_my_provider_cash_activity_reports() returns jsonb language plpgsql stable security invoker set search_path='' as $$
declare reviewed jsonb;v jsonb;m int;r jsonb;amt numeric;running numeric;opening numeric;local_div numeric;local_buy numeric;local_transfer numeric;fund_reinvest numeric;local_count int;fund_count int;local_net numeric;annual_div numeric;annual_buy numeric;annual_transfer numeric;annual_reinvest numeric;annual_net numeric;monthly jsonb;outrows jsonb:='[]';observed date;year_i int;row_count int;
begin
 reviewed:=public.read_my_provider_cash_activity_reviews();
 for v in select value from jsonb_array_elements(reviewed) loop
  if v->>'status' is distinct from 'reviewed_monthly_cash_scope_owner_attested' then outrows:=outrows||jsonb_build_array(jsonb_build_object('review_id',v->>'review_id','status','source_report_stale','financial_posting',false));continue;end if;
  if v->>'financial_posting' is distinct from 'false' or v->>'global_aggregation_authority' is distinct from 'false' or v->>'annual_roi_available' is distinct from 'false' or v->>'opening_cash_independently_verified' is distinct from 'false' or v->>'owner_attested_cash_scope_complete' is distinct from 'true' or v->>'separate_fund_credit_line_proven' is distinct from 'false' or jsonb_typeof(v->'rows') is distinct from 'array' then raise exception 'Verified source-only report boundary required';end if;
  observed:=(v->>'observed_date')::date;year_i:=(v->>'year')::int;running:=(v->>'local_opening_cash_derived_minor')::numeric;annual_div:=0;annual_buy:=0;annual_transfer:=0;annual_reinvest:=0;annual_net:=0;row_count:=0;monthly:='[]';
  if observed is null or year_i is null or extract(year from observed)<>year_i then raise exception 'Report cutoff required';end if;
  for m in 1..extract(month from observed)::int loop
   opening:=running;local_div:=0;local_buy:=0;local_transfer:=0;fund_reinvest:=0;local_count:=0;fund_count:=0;
   for r in select value from jsonb_array_elements(v->'rows') where extract(month from (value->>'cash_date')::date)=m loop
    if r->>'financial_posting' is distinct from 'false' or coalesce(r->>'signed_minor','')!~'^-?[0-9]+$' or (r->>'cash_date')::date>observed or extract(year from (r->>'cash_date')::date)<>year_i then raise exception 'Source-only exact native cash row required';end if;
    amt:=(r->>'signed_minor')::numeric;row_count:=row_count+1;
    if r->>'scope'='local_brokerage' then
      local_count:=local_count+1;
      if r->>'kind'='dividend' and amt>0 then local_div:=local_div+amt;
      elsif r->>'kind'='purchase' and amt<0 then local_buy:=local_buy-amt;
      elsif r->>'kind'='internal_source_deposit' and amt>0 then local_transfer:=local_transfer+amt;
      else raise exception 'Local source class and sign mismatch';end if;
    elsif r->>'scope'='asset_management' and r->>'kind'='reinvested_purchase' and amt<0 then fund_count:=fund_count+1;fund_reinvest:=fund_reinvest-amt;
    else raise exception 'Unsupported source report cash scope';end if;
   end loop;
   local_net:=local_div-local_buy+local_transfer;running:=running+local_net;annual_div:=annual_div+local_div;annual_buy:=annual_buy+local_buy;annual_transfer:=annual_transfer+local_transfer;annual_reinvest:=annual_reinvest+fund_reinvest;annual_net:=annual_net+local_net;
   monthly:=monthly||jsonb_build_array(jsonb_build_object('month',m,'local_source_row_count',local_count,'fund_reinvestment_source_row_count',fund_count,'local_dividend_minor',local_div::text,'local_purchase_debit_minor',local_buy::text,'local_internal_source_credit_minor',local_transfer::text,'local_net_minor',local_net::text,'local_opening_derived_minor',opening::text,'local_closing_derived_minor',running::text,'fund_reinvestment_purchase_minor',fund_reinvest::text,'fund_distribution_credit_posting_date_known',false,'fund_external_capital_from_reinvestment_minor','0','opening_closing_independently_printed',false));
  end loop;
  if row_count<>jsonb_array_length(v->'rows') or annual_div<>(v->>'local_dividend_minor')::numeric or annual_buy<>(v->>'local_purchase_minor')::numeric or annual_transfer<>(v->>'local_internal_source_deposit_minor')::numeric or annual_reinvest<>(v->>'fund_reinvested_minor')::numeric or annual_net<>(v->>'local_source_net_minor')::numeric or running<>(v->>'local_cash_minor')::numeric then raise exception 'Source-exclusive monthly and annual totals disagree';end if;
  outrows:=outrows||jsonb_build_array(jsonb_build_object('status','source_exclusive_cash_activity_report','review_id',v->>'review_id','year',year_i,'observed_date',observed::text,'currency','SAR','source_occurrence_count',row_count,'local_dividend_minor',annual_div::text,'local_purchase_debit_minor',annual_buy::text,'local_internal_source_credit_minor',annual_transfer::text,'local_net_minor',annual_net::text,'local_opening_derived_minor',v->>'local_opening_cash_derived_minor','local_current_source_cash_minor',running::text,'fund_reinvestment_purchase_minor',annual_reinvest::text,'fund_distribution_economics_owner_attested_minor',annual_reinvest::text,'combined_source_distribution_economics_minor',(annual_div+annual_reinvest)::text,'combined_distribution_credit_dating_proven',false,'fund_external_capital_from_reinvestment_minor','0','source_exclusive',true,'legacy_book_rows_counted_in_projection',false,'conditional_opening',true,'independent_opening_statement',false,'fund_separate_credit_posting_proven',false,'annual_roi_available',false,'global_aggregation_authority',false,'financial_posting',false,'months',monthly));
 end loop;return outrows;
end$$;
revoke all on function public.read_my_provider_cash_activity_reports() from public,anon,service_role,finova_source_custodian,finova_source_reviewer;
grant execute on function public.read_my_provider_cash_activity_reports() to authenticated;
