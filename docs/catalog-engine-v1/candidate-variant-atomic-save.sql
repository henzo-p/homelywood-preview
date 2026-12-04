begin;
create function public.hw_catalog_v1_variant_save(p_operation text,p_payload jsonb,p_groups jsonb,p_expected_version bigint)
returns jsonb language plpgsql security invoker set search_path=''
as $$
declare r jsonb; e jsonb; seen uuid[]:='{}'; cid uuid; code int; rule_value text;
begin
 if auth.uid() is null or not public.is_homelywood_manager() then raise exception 'Accesso Manager richiesto' using errcode='42501';end if;
 if p_operation not in ('create_variant','variant_override') or jsonb_typeof(p_groups) is distinct from 'array' or jsonb_array_length(p_groups)>200 then raise exception 'Richiesta non valida' using errcode='22023';end if;
 code:=(p_payload->>'code')::integer;
 r:=public.hw_catalog_v1_manager_apply(p_operation,p_payload,p_expected_version);
 for e in select value from jsonb_array_elements(p_groups) loop
  cid:=(e->>'id')::uuid;rule_value:=e->>'rule';
  if cid is null or cid=any(seen) or rule_value is null or rule_value not in ('default','include','exclude') then raise exception 'Gruppo o regola non valida' using errcode='22023';end if;
  seen:=array_append(seen,cid);
  r:=public.hw_catalog_v1_manager_apply('category_rules',jsonb_build_object('id',cid,'rules',jsonb_build_array(jsonb_build_object('code',code,'rule',rule_value))),(r->>'revision')::bigint);
 end loop;
 return r;
end $$;
revoke all on function public.hw_catalog_v1_variant_save(text,jsonb,jsonb,bigint) from public,anon,authenticated;
grant execute on function public.hw_catalog_v1_variant_save(text,jsonb,jsonb,bigint) to authenticated;
commit;