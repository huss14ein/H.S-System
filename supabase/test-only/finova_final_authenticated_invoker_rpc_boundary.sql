-- Release candidate: these application write RPCs require a signed-in approved user.
-- Existing invoker bodies and RLS continue to enforce row-level authorization;
-- keep the explicit service-role privilege previously installed.
revoke all on function public.apply_approved_transaction_to_category(text,numeric) from public,anon;
revoke all on function public.update_holding_market_values(jsonb) from public,anon;
revoke all on function public.upsert_market_quote_cache(jsonb) from public,anon;
grant execute on function public.apply_approved_transaction_to_category(text,numeric),public.update_holding_market_values(jsonb),public.upsert_market_quote_cache(jsonb) to authenticated,service_role;
