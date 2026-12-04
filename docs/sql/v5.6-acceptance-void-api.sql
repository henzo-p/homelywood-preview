-- V5.6 controlled staff-order trial; actual preview child szteaeceblbxplnpnrpt only.
-- No customer QR order, counter sale, paid or prepared item voids in this first trial.
create function private.hw56_commit_void_api(p_request uuid,p_session uuid,p_item uuid,p_revision bigint,p_expected_remaining bigint,p_department_revision bigint,p_qty integer,p_reason text,p_note text,p_unit_cents bigint)
returns jsonb language plpgsql security definer set search_path='' as $fn$
declare s public.sala_table_sessions; result jsonb;
begin
 if auth.uid() is null or not coalesce(public.staff_has_operation_access('waiter','view_tables'),false)
 or not coalesce(public.staff_has_operation_access('waiter','edit_order'),false) then raise exception 'Permission denied' using errcode='42501';end if;
 if p_unit_cents is null or p_unit_cents<0 or p_request is null then raise exception 'Invalid quote' using errcode='22023';end if;
 select * into s from public.sala_table_sessions where id=p_session for update;
 if not found or s.session_kind is distinct from 'table' then raise exception 'Table session required' using errcode='22023';end if;
 -- An exact replay is safe even if the table has since closed or a payment started.
 if not exists(select 1 from private.hw56_void_receipts where request_id=p_request) then
  if not exists(select 1 from public.order_items i join public.orders o on o.id=i.order_id join public.sala_session_orders so on so.order_id=o.id
   where i.id=p_item and so.session_id=p_session and o.assigned_waiter is not null and o.customer_id is null
   and not exists(select 1 from private.hw53_dine_requests r where r.order_id=o.id)) then
   raise exception 'Only staff-created table orders eligible in this trial' using errcode='22023';end if;
  if exists(select 1 from private.hw53_dine_requests r where r.session_id=p_session and r.status='pending') then raise exception 'Pending customer request: resolve first' using errcode='22023';end if;
 end if;
 result:=private.hw56_commit_void(p_request,p_session,p_item,p_revision,p_expected_remaining,p_department_revision,p_qty,p_reason,p_note);
 -- A price mismatch rolls back the entire statement, including ledger, receipt and revisions.
 if (result->>'unit_cents')::bigint is distinct from p_unit_cents then raise exception 'Price changed; refresh' using errcode='40001';end if;
 return result;
end $fn$;
revoke all on function private.hw56_commit_void_api(uuid,uuid,uuid,bigint,bigint,bigint,integer,text,text,bigint) from public,anon,authenticated,service_role;
grant execute on function private.hw56_commit_void_api(uuid,uuid,uuid,bigint,bigint,bigint,integer,text,text,bigint) to authenticated;
create function public.hw56_commit_void(p_request uuid,p_session uuid,p_item uuid,p_revision bigint,p_expected_remaining bigint,p_department_revision bigint,p_qty integer,p_reason text,p_note text,p_unit_cents bigint)
returns jsonb language sql security invoker set search_path='' as $fn$ select private.hw56_commit_void_api(p_request,p_session,p_item,p_revision,p_expected_remaining,p_department_revision,p_qty,p_reason,p_note,p_unit_cents) $fn$;
revoke all on function public.hw56_commit_void(uuid,uuid,uuid,bigint,bigint,bigint,integer,text,text,bigint) from public,anon,authenticated,service_role;
grant execute on function public.hw56_commit_void(uuid,uuid,uuid,bigint,bigint,bigint,integer,text,text,bigint) to authenticated;
