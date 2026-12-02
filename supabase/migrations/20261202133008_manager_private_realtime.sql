-- Restrict this topic even if another permissive Realtime policy is installed.
create policy manager_catalog_private_receive on realtime.messages
  for select to authenticated using (
    realtime.topic() = 'manager-catalog-private' and extension = 'broadcast'
    and (select public.is_homelywood_manager())
  );
create policy manager_catalog_private_guard on realtime.messages as restrictive
  for select to authenticated using (
    realtime.topic() is distinct from 'manager-catalog-private'
    or (extension = 'broadcast' and (select public.is_homelywood_manager()))
  );
create policy manager_catalog_private_deny_anon on realtime.messages as restrictive
  for select to anon using (realtime.topic() is distinct from 'manager-catalog-private');
create policy manager_catalog_private_deny_client_send on realtime.messages as restrictive
  for insert to anon, authenticated with check (realtime.topic() is distinct from 'manager-catalog-private');

create function public.invalidate_manager_private_catalog() returns trigger
language plpgsql security definer set search_path = ''
as $function$
begin
  perform realtime.send('{}'::jsonb,'catalog_changed','manager-catalog-private',true);
  return null;
end;
$function$;
revoke all on function public.invalidate_manager_private_catalog() from public, anon, authenticated;

create trigger manager_realtime_group_changes after insert or update or delete
  on public.manager_addon_groups for each statement execute function public.invalidate_manager_private_catalog();
create trigger manager_realtime_addon_changes after insert or update or delete
  on public.manager_addons for each statement execute function public.invalidate_manager_private_catalog();
create trigger manager_realtime_settings_changes after insert or update or delete
  on public.manager_pricing_settings for each statement execute function public.invalidate_manager_private_catalog();
create trigger manager_realtime_category_links after insert or update or delete
  on public.manager_category_addon_groups for each statement execute function public.invalidate_manager_private_catalog();
create trigger manager_realtime_product_links after insert or update or delete
  on public.manager_product_addon_groups for each statement execute function public.invalidate_manager_private_catalog();
create trigger manager_realtime_product_exclusions after insert or update or delete
  on public.manager_product_addon_exclusions for each statement execute function public.invalidate_manager_private_catalog();
