create table public.manager_association_audit (
  id uuid primary key default gen_random_uuid(),
  relation_name text not null check (relation_name in (
    'manager_category_addon_groups','manager_product_addon_groups','manager_product_addon_exclusions'
  )),
  action text not null check (action in ('INSERT','UPDATE','DELETE')),
  old_values jsonb,
  new_values jsonb,
  changed_by uuid,
  created_at timestamptz not null default now()
);

alter table public.manager_association_audit enable row level security;
revoke all on public.manager_association_audit from public, anon, authenticated;
grant select on public.manager_association_audit to authenticated;
create policy manager_association_audit_read on public.manager_association_audit
  for select to authenticated using ((select public.is_homelywood_manager()));

create function public.capture_manager_association_audit() returns trigger
language plpgsql security definer set search_path = ''
as $function$
begin
  insert into public.manager_association_audit(relation_name,action,old_values,new_values,changed_by)
  values (
    tg_table_name, tg_op,
    case when tg_op <> 'INSERT' then to_jsonb(old) - 'created_at' end,
    case when tg_op <> 'DELETE' then to_jsonb(new) - 'created_at' end,
    (select auth.uid())
  );
  return null;
end;
$function$;
revoke all on function public.capture_manager_association_audit() from public, anon, authenticated;

create trigger manager_audit_category_links after insert or update or delete
  on public.manager_category_addon_groups for each row execute function public.capture_manager_association_audit();
create trigger manager_audit_product_links after insert or update or delete
  on public.manager_product_addon_groups for each row execute function public.capture_manager_association_audit();
create trigger manager_audit_product_exclusions after insert or update or delete
  on public.manager_product_addon_exclusions for each row execute function public.capture_manager_association_audit();
