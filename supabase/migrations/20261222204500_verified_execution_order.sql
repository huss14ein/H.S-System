begin;
-- Optional broker-verified same-day execution order. Existing rows stay null.
alter table public.investment_transactions add column verified_execution_rank integer check(verified_execution_rank>=0);
create unique index verified_trade_rank_unique on public.investment_transactions(user_id,portfolio_id,symbol,left(date,10),verified_execution_rank)
where verified_execution_rank is not null and type in ('buy','sell');
alter table public.investment_cost_lots add column verified_acquisition_rank integer check(verified_acquisition_rank>=0);
commit;
