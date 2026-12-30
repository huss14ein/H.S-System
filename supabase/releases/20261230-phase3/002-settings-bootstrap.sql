-- Phase 3 release correction: older settings schema requires deprecated
-- duplicate fields with no defaults. Align legacy bootstrap defaults with
-- the existing canonical application defaults, without inserting or updating
-- any settings or financial rows. The user's normal settings form creates
-- the actual record when they explicitly save a preference.
begin;
alter table public.settings
 alter column riskprofile set default 'Moderate',
 alter column budgetthreshold set default 90,
 alter column driftthreshold set default 5,
 alter column enableemails set default true,
 alter column goldprice set default 275;
commit;
