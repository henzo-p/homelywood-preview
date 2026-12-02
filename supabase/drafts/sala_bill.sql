create function private.sala_bill(p_session uuid) returns jsonb language plpgsql stable security definer set search_path='' as $$
declare s public.sala_table_sessions; result jsonb;
begin
if auth.uid() is null or not (public.staff_has_operation_access('waiter','view_tables') or public.staff_has_operation_access('cash','view_orders')) then raise exception 'Permission denied' using errcode='42501';end if;
select * into s from public.sala_table_sessions where id=p_session;
if s.id is null then raise exception 'Session unavailable';end if;
with linked as (
 select o.id,o.total,o.payment_status,o.cover_charge from public.sala_session_orders so join public.orders o on o.id=so.order_id where so.session_id=s.id and o.status<>'cancelled'
), lines as (
 select i.id,round(i.line_total*100)::bigint cents,a.person_number,coalesce(a.shared_people,'{}'::integer[]) shared
 from linked l join public.order_items i on i.order_id=l.id left join public.sala_item_assignments a on a.order_item_id=i.id and a.session_id=s.id
), allocation as (
 select coalesce(person_number,0) person,cents from lines where cardinality(shared)=0
 union all
 select x.person, (l.cents/cardinality(l.shared)) + case when x.ord<=mod(l.cents,cardinality(l.shared)) then 1 else 0 end from lines l cross join lateral unnest(l.shared) with ordinality as x(person,ord) where cardinality(l.shared)>0
), cover as (
 select coalesce((select people from public.sala_cover_selection where session_id=s.id),'{}'::integer[]) people
), person_totals as (
 select n person,coalesce((select sum(a.cents) from allocation a where a.person=n),0)::bigint consumption_cents,case when n=any(c.people) then 150 else 0 end cover_cents
 from generate_series(0,s.covers) n cross join cover c
), totals as (
 select coalesce(sum(consumption_cents),0)::bigint consumption_cents,coalesce(sum(cover_cents),0)::bigint cover_cents,jsonb_agg(jsonb_build_object('person',person,'consumption_cents',consumption_cents,'cover_cents',cover_cents,'total_cents',consumption_cents+cover_cents) order by person) people from person_totals
), issues as (
 select
 (select count(*) from public.orders o where o.order_type='dine_in' and o.table_number=s.table_number and o.status not in ('cancelled','completed') and not exists(select 1 from public.sala_session_orders so where so.order_id=o.id)) unlinked_orders,
 (select count(*) from lines where person_number is null) missing_assignments,
 (select count(*) from linked where payment_status is distinct from 'unpaid') legacy_payment_orders,
 (select count(*) from linked where cover_charge<>0) legacy_cover_orders,
 (select coalesce(sum(round(total*100)::bigint),0) from linked) order_cents
)
select jsonb_build_object('session_id',s.id,'table_number',s.table_number,'session_revision',s.revision,'closed_at',s.closed_at,'person_count',s.covers,'cover_revision',coalesce((select revision from public.sala_cover_selection where session_id=s.id),0),'people',t.people,'consumption_cents',t.consumption_cents,'cover_cents',t.cover_cents,'total_cents',t.consumption_cents+t.cover_cents,'unlinked_orders',i.unlinked_orders,'missing_assignments',i.missing_assignments,'legacy_payment_orders',i.legacy_payment_orders,'legacy_cover_orders',i.legacy_cover_orders,'order_total_mismatch',i.order_cents<>t.consumption_cents,'reconciliation_required',i.unlinked_orders>0 or i.missing_assignments>0 or i.legacy_payment_orders>0 or i.legacy_cover_orders>0 or i.order_cents<>t.consumption_cents,'payment_enabled',false) into result from totals t cross join issues i;
return result;
end $$;
revoke all on function private.sala_bill(uuid) from public,anon,authenticated;
grant execute on function private.sala_bill(uuid) to authenticated;
create function public.sala_bill(p_session uuid) returns jsonb language sql stable security invoker set search_path='' as $$select private.sala_bill(p_session)$$;
revoke all on function public.sala_bill(uuid) from public,anon,authenticated;
grant execute on function public.sala_bill(uuid) to authenticated;