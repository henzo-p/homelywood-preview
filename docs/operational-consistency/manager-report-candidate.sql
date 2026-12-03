-- Digital operational reporting; never a fiscal total.
CREATE FUNCTION private.manager_daily_operations(p_day date)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $report$
DECLARE d date; lo timestamptz; hi timestamptz; output jsonb;
BEGIN
 if auth.uid() is null or not public.is_homelywood_manager() or not public.staff_has_operation_access('management','view_reports') then
   raise exception 'Management reports not authorized' using errcode='42501';
 end if;
 d:=coalesce(p_day,(now() at time zone 'Europe/Rome')::date);
 lo:=d::timestamp at time zone 'Europe/Rome';
 hi:=(d+1)::timestamp at time zone 'Europe/Rome';
 WITH receipts AS (
   select coalesce(sum(amount_cents),0)::bigint as paid_cents,
          coalesce(sum(amount_cents) filter(where method='cash'),0)::bigint as cash_cents,
          coalesce(sum(amount_cents) filter(where method='pos'),0)::bigint as pos_cents,
          count(*) as payment_count
   from public.sala_payments where created_at>=lo and created_at<hi
 ), closed AS (
   select s.id,s.closed_at,a.bill_snapshot,a.closed_at as audit_closed_at,
          coalesce((select sum(amount_cents) from public.sala_payments p where p.session_id=s.id),0)::bigint as ledger_cents
   from public.sala_table_sessions s left join public.sala_closure_audit a on a.session_id=s.id
   where s.closed_at>=lo and s.closed_at<hi
 ), checked AS (
   select *,coalesce(
       audit_closed_at=closed_at
       and bill_snapshot->>'session_id'=id::text
       and (bill_snapshot->>'total_cents')::bigint>=0
       and (bill_snapshot->>'total_cents')::bigint=(bill_snapshot->>'paid_cents')::bigint
       and (bill_snapshot->>'paid_cents')::bigint=ledger_cents
       and (bill_snapshot->>'remaining_cents')::bigint=0
       and (bill_snapshot->>'overpaid_cents')::bigint=0
       and (bill_snapshot->>'reconciliation_required')::boolean=false
       and (bill_snapshot->>'consumption_cents')::bigint+(bill_snapshot->>'cover_cents')::bigint=(bill_snapshot->>'total_cents')::bigint
       and not exists(select 1 from public.sala_session_orders so join public.orders o on o.id=so.order_id where so.session_id=closed.id and o.status not in ('completed','cancelled'))
       ,false) as verified
   from closed
 ), totals AS (
   select count(*) filter(where verified) as verified_closed_count,
          count(*) filter(where not verified) as unverified_closed_count,
          coalesce(sum((bill_snapshot->>'total_cents')::bigint) filter(where verified),0)::bigint as closed_total_cents,
          coalesce(sum((bill_snapshot->>'consumption_cents')::bigint) filter(where verified),0)::bigint as closed_consumption_cents,
          coalesce(sum((bill_snapshot->>'cover_cents')::bigint) filter(where verified),0)::bigint as closed_cover_cents
   from checked
 )
 select jsonb_build_object('day',d,'timezone','Europe/Rome','paid_cents',r.paid_cents,'cash_cents',r.cash_cents,'pos_cents',r.pos_cents,'payment_count',r.payment_count,
   'verified_closed_count',t.verified_closed_count,'unverified_closed_count',t.unverified_closed_count,
   'closed_total_cents',t.closed_total_cents,'closed_consumption_cents',t.closed_consumption_cents,'closed_cover_cents',t.closed_cover_cents,
   'open_sessions',(select count(*) from public.sala_table_sessions where closed_at is null),
   'open_accounting_alerts',(select count(*) from public.sala_accounting_alerts where status='open'),
   'pending_customer_requests',(select count(*) from public.customer_orders where order_status='pending'))
 into output from receipts r cross join totals t;
 return output;
END
$report$;
CREATE FUNCTION public.manager_daily_operations(p_day date)
RETURNS jsonb LANGUAGE sql STABLE SET search_path TO ''
AS $wrapper$ select private.manager_daily_operations(p_day) $wrapper$;
REVOKE ALL ON FUNCTION private.manager_daily_operations(date) FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.manager_daily_operations(date) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION private.manager_daily_operations(date) TO authenticated;
GRANT EXECUTE ON FUNCTION public.manager_daily_operations(date) TO authenticated;
