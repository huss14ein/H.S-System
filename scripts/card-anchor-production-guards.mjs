import {readFileSync} from 'node:fs';
// Only isolated synthetic prerequisites. The actual INSERT/UPDATE/DELETE guard
// definitions and shared-budget trigger are exercised, not mocked as no-ops.
export async function installCardAnchorProductionGuards(db) {
 const schema=`
 create table if not exists historical_false_transfer_reclassifications(id uuid,reversed_at timestamptz,investment_snapshot jsonb,bank_snapshot jsonb,user_id uuid,investment_row_id uuid,amount numeric,investment_account_id uuid,portfolio_id uuid,currency text,original_date date,bank_row_id uuid,bank_account_id uuid,bank_basis_date date);
 create table if not exists historical_transfer_restorations(id uuid,reversed_at timestamptz,existing_debit_snapshot jsonb,debit_principal_id uuid,debit_basis_id uuid,credit_principal_id uuid,credit_basis_id uuid,user_id uuid,debit_account_id uuid,credit_account_id uuid,debit_is_investment boolean,credit_is_investment boolean,amount numeric,debit_date date,credit_date date,anchor_date date,investment_portfolio_id uuid,currency text);
 create table if not exists recovered_bank_scope_commits(review_id uuid,user_id uuid,account_id uuid,mode text);
 create table if not exists recovered_bank_scope_reviews(id uuid,plan jsonb,snapshot jsonb);
 create table if not exists exception_economic_members(transaction_id uuid,review_id uuid,expected_book jsonb,before_book jsonb);
 create table if not exists exception_economic_reversals(review_id uuid);
 create table if not exists recovered_native_bank_payroll_components(transaction_id uuid);
 create table if not exists recovered_native_bank_payroll_legacy(transaction_id uuid);
 create table if not exists recovered_native_bank_payroll_commits(source_review_id uuid,user_id uuid,account_id uuid);
 create table if not exists recovered_native_bank_statement_commits(review_id uuid,from_date date,owner_through date);
 alter table recovered_native_bank_statement_commits add column if not exists review_id uuid, add column if not exists from_date date, add column if not exists owner_through date;
 alter table recovered_native_bank_payroll_commits add column if not exists source_review_id uuid;
 alter table recovered_bank_scope_commits add column if not exists review_id uuid, add column if not exists mode text;
 create table if not exists original_refund_commits(id uuid,purchase_id uuid,receipt_id uuid,receipt_after jsonb,receipt_before jsonb);
 create table if not exists original_refund_reversals(id uuid);
 create table if not exists retirement_provider_recognitions(transaction_id uuid,event_id uuid,after_book jsonb,before_book jsonb);
 create table if not exists retirement_provider_recognition_reversals(event_id uuid);
 create table if not exists source_wallet_cache_applied(report_id uuid,user_id uuid);
 create table if not exists source_native_recovery_reports(id uuid,user_id uuid,account_id uuid);
 create table if not exists recurring_transactions(id uuid,user_id uuid,type text,category text);
 create table if not exists finova_legacy_payroll_members(transaction_id uuid,review_id uuid,before_row jsonb);
 create table if not exists finova_legacy_payroll_reviews(id uuid,user_id uuid,account_id uuid);
 create table if not exists third_party_reimbursement_claims(id uuid,transaction_id uuid,reversed_at timestamptz,before_snapshot jsonb,kind text);
 create table if not exists investment_transactions(id uuid,user_id uuid,historical_transfer_restoration_id uuid);
 alter table investment_transactions add column if not exists historical_transfer_restoration_id uuid;
 alter table budget_shared_transactions add column if not exists contributor_email text, add column if not exists budget_category text, add column if not exists amount numeric, add column if not exists transaction_date date, add column if not exists description text, add column if not exists status text;
 create unique index if not exists synthetic_shared_scope on budget_shared_transactions(owner_user_id,contributor_user_id,source_transaction_id);
 create or replace function public.exception_economic_reserved(c text) returns boolean language sql immutable set search_path='' as $$select lower(trim(coalesce(c,''))) in ('exceptional verified principal','exceptional cancelled payment')$$;
 create or replace function public.original_refund_category(s text) returns boolean language sql immutable set search_path='' as $$select lower(trim(coalesce(s,'')))='verified merchant expense refund'$$;
 create or replace function public.retirement_provider_neutral(c text) returns boolean language sql immutable set search_path='' as $$select lower(trim(coalesce(c,''))) in('verified retirement contribution','verified retirement principal refund','verified retirement withdrawal')$$;
 `;
 await db.exec(schema);
 const guardSQL=readFileSync('scripts/fixtures/card-anchor-insert-guards.sql','utf8');
 for(const name of [...guardSQL.matchAll(/create (?:constraint )?trigger ([a-z0-9_]+)/gi)].map(x=>x[1])) await db.exec('drop trigger if exists '+name+' on public.transactions');
 await db.exec(guardSQL);
 const release=readFileSync('supabase/releases/20261229/001-033.sql','utf8');
 const start=release.indexOf('create function public.guard_finova_recon_transaction()'),end=release.indexOf('create function public.guard_finova_recon_adjustment()',start);
 await db.exec('drop trigger if exists guard_finova_recon_transaction on public.transactions');
 await db.exec(release.slice(start,end).replace('create function public.guard_finova_recon_transaction()','create or replace function public.guard_finova_recon_transaction()'));
}
