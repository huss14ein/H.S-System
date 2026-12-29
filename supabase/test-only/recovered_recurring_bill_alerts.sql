-- TEST ONLY owner-only in-app Alerts. Stable source IDs, server acknowledgment;
-- no push delivery, schedule creation, or financial posting.
create table public.recovered_recurring_bill_alert_ack(user_id uuid not null references auth.users(id),alert_id text not null,acked_at timestamptz not null default now(),primary key(user_id,alert_id));
alter table public.recovered_recurring_bill_alert_ack enable row level security;revoke all on public.recovered_recurring_bill_alert_ack from public,anon,authenticated,service_role;
create trigger immutable_bill_alert_ack before update or delete on public.recovered_recurring_bill_alert_ack for each row execute function public.deny_exact_execution_evidence_mutation();
create function public.read_my_recurring_bill_alerts() returns jsonb language plpgsql stable security definer set search_path='' as $$declare u uuid:=public.recurring_bill_owner();today date:=timezone('Asia/Riyadh',now())::date;month_ date:=date_trunc('month',today)::date;first_ date;d date;r jsonb;due date;kind text;id_ text;out_ jsonb:='[]';begin
 select greatest(min(effective_month),(month_-interval '12 months')::date) into first_ from public.recovered_recurring_bill_versions where user_id=u;
 if first_ is null then return out_;end if;
 for d in select generate_series(first_,month_,interval '1 month')::date loop
 for r in select value from jsonb_array_elements(public.read_my_recurring_bill_month(d)) loop
  if r->>'status' not in('due','overdue','partial') or r->>'due_date' is null or r->>'state'<>'active' then continue;end if;due:=(r->>'due_date')::date;if due>today then continue;end if;
  kind:=case when due=today then 'due' else 'overdue' end;id_:='recurring-bill:'||(r->>'bill_id')||':'||to_char(d,'YYYY-MM')||':'||kind;
  out_:=out_||jsonb_build_array(jsonb_build_object('id',id_,'bill_id',r->>'bill_id','bill_month',d,'due_date',due,'kind',kind,'partial',r->>'status'='partial','acknowledged',exists(select 1 from public.recovered_recurring_bill_alert_ack a where a.user_id=u and a.alert_id=id_),'financial_posting',false));
 end loop;end loop;return out_;end$$;
revoke all on function public.read_my_recurring_bill_alerts() from public,anon,service_role;
grant execute on function public.read_my_recurring_bill_alerts() to authenticated;
create function public.ack_my_recurring_bill_alerts(p_ids text[]) returns integer language plpgsql security definer set search_path='' as $$declare u uuid:=public.recurring_bill_owner();active jsonb:=public.read_my_recurring_bill_alerts();id_ text;n int:=0;begin if p_ids is null or cardinality(p_ids)>100 then raise exception 'Exact alert identity array required';end if;foreach id_ in array p_ids loop if not exists(select 1 from jsonb_array_elements(active) r where r->>'id'=id_) then continue;end if;insert into public.recovered_recurring_bill_alert_ack(user_id,alert_id) values(u,id_) on conflict do nothing;n:=n+1;end loop;return n;end$$;
revoke all on function public.ack_my_recurring_bill_alerts(text[]) from public,anon,service_role;
grant execute on function public.ack_my_recurring_bill_alerts(text[]) to authenticated;
