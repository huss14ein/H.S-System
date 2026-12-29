-- TEST ONLY: the canonical bank-first registry is the source of truth. A nearby
-- equal amount already bound to a DIFFERENT native occurrence is not a duplicate.
-- Prior fallback memberships may be read, but this does not authorize their creation.
alter function public.native_other_occurrence_claim(uuid,uuid,text,integer,uuid) rename to native_other_occurrence_claim_pre_canonical;
revoke all on function public.native_other_occurrence_claim_pre_canonical(uuid,uuid,text,integer,uuid) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
create function public.native_other_occurrence_claim(u uuid,a uuid,h text,target_ord integer,tx uuid) returns boolean language plpgsql stable security definer set search_path='' as $$
begin
 if public.native_other_occurrence_claim_pre_canonical(u,a,h,target_ord,tx) then return true;end if;
 return exists(select 1
 from public.recovered_complete_bank_economic_members b
 join public.recovered_complete_bank_economic_commits k on k.review_id=b.review_id and k.user_id=u
 join public.recovered_complete_bank_economic_reviews v on v.id=k.review_id and v.user_id=u
 join public.recovered_complete_bank_economic_confirmations i on i.review_id=v.id and i.digest=v.digest and public.complete_bank_review_is_authorized(v.id,v.digest)
 join public.recovered_native_bank_statement_commits c on c.user_id=u and c.account_id=a and c.issuer_sha256=h
 join public.recovered_native_bank_statement_rows n on n.review_id=c.review_id and n.ordinal=b.source_ordinal
 join public.transactions t on t.id=b.transaction_id and t.user_id=u and t."accountId"=a and t.status='Approved' and to_jsonb(t)=b.applied_book
 where b.account_id=a and b.document_sha256=h and b.transaction_id=tx and b.source_ordinal<>target_ord
  and n.signed_minor=(b.source_row->>'signed_amount')::numeric*100 and n.source->>'date'=b.source_row->>'native_date' and t.amount*100=n.signed_minor
  and public.native_bank_statement_book_link(u,a,h,n.ordinal,(n.source->>'date')::date,n.signed_minor));
end$$;
revoke all on function public.native_other_occurrence_claim(uuid,uuid,text,integer,uuid) from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer;
