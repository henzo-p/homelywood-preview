create table public.sala_accounting_alerts (
 id uuid primary key default gen_random_uuid(),
 order_id uuid not null references public.orders(id),
 kind text not null check(kind='unlinked_order'),
 status text not null default 'open' check(status in ('open','reviewed','resolved')),
 created_at timestamptz not null default now(),
 reviewed_at timestamptz,
 reviewed_by uuid references public.profiles(id),
 review_note text,
 unique(order_id,kind)
);
alter table public.sala_accounting_alerts enable row level security;
revoke all on public.sala_accounting_alerts from public,anon,authenticated;
grant select on public.sala_accounting_alerts to authenticated;
create policy sala_alert_manager_read on public.sala_accounting_alerts for select to authenticated using(public.is_homelywood_manager());
create function private.sala_check_order_alert(p_order uuid) returns void language plpgsql security definer set search_path='' as $$
begin
 if exists(select 1 from public.orders o where o.id=p_order and o.order_type='dine_in' and o.status not in ('cancelled','completed') and not exists(select 1 from public.sala_session_orders so where so.order_id=o.id)) then
 insert into public.sala_accounting_alerts(order_id,kind) values(p_order,'unlinked_order') on conflict(order_id,kind) do update set status='open',reviewed_at=null,reviewed_by=null,review_note=null where public.sala_accounting_alerts.status='resolved';
 else
 update public.sala_accounting_alerts set status='resolved' where order_id=p_order and kind='unlinked_order' and status<>'resolved';
 end if;
end $$;
revoke all on function private.sala_check_order_alert(uuid) from public,anon,authenticated;
create function private.sala_alert_order_trigger() returns trigger language plpgsql security definer set search_path='' as $$
begin
 if TG_TABLE_NAME='orders' then perform private.sala_check_order_alert(new.id);
 elsif TG_OP='DELETE' then perform private.sala_check_order_alert(old.order_id);
 else perform private.sala_check_order_alert(new.order_id); if TG_OP='UPDATE' and old.order_id<>new.order_id then perform private.sala_check_order_alert(old.order_id);end if;
 end if;
 return null;
end $$;
revoke all on function private.sala_alert_order_trigger() from public,anon,authenticated;
create constraint trigger sala_alert_order after insert or update on public.orders deferrable initially deferred for each row execute function private.sala_alert_order_trigger();
create constraint trigger sala_alert_link after insert or update or delete on public.sala_session_orders deferrable initially deferred for each row execute function private.sala_alert_order_trigger();
insert into public.sala_accounting_alerts(order_id,kind) select o.id,'unlinked_order' from public.orders o where o.order_type='dine_in' and o.status not in ('cancelled','completed') and not exists(select 1 from public.sala_session_orders so where so.order_id=o.id) on conflict do nothing;
create function private.sala_review_alert(p_alert uuid,p_note text) returns public.sala_accounting_alerts language plpgsql security definer set search_path='' as $$
declare a public.sala_accounting_alerts;
begin
 if auth.uid() is null or not public.is_homelywood_manager() then raise exception 'Permission denied' using errcode='42501';end if;
 if nullif(trim(p_note),'') is null or length(p_note)>500 then raise exception 'Review note required';end if;
 update public.sala_accounting_alerts set status='reviewed',reviewed_at=now(),reviewed_by=auth.uid(),review_note=trim(p_note) where id=p_alert and status='open' returning * into a;
 if a.id is null then raise exception 'Alert no longer open';end if;
 return a;
end $$;
revoke all on function private.sala_review_alert(uuid,text) from public,anon,authenticated;
grant execute on function private.sala_review_alert(uuid,text) to authenticated;
create function public.sala_review_alert(p_alert uuid,p_note text) returns public.sala_accounting_alerts language sql security invoker set search_path='' as $$select private.sala_review_alert(p_alert,p_note)$$;
revoke all on function public.sala_review_alert(uuid,text) from public,anon,authenticated;
grant execute on function public.sala_review_alert(uuid,text) to authenticated;