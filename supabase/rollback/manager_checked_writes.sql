-- Restore the legacy frontend before removing the additive checked endpoints.
begin;
drop function public.manager_apply_checked_batch(text,jsonb);
drop function public.manager_set_checked_addon_assignments(uuid,uuid[],uuid[],uuid[],uuid[]);
commit;
