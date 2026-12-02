-- Stop capturing events while preserving the collected history and its RLS.
begin;
drop trigger manager_audit_category_links on public.manager_category_addon_groups;
drop trigger manager_audit_product_links on public.manager_product_addon_groups;
drop trigger manager_audit_product_exclusions on public.manager_product_addon_exclusions;
drop function public.capture_manager_association_audit();
commit;
