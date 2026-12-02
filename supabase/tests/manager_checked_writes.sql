-- Run after the fixture, historical Manager SQL and checked-write migration.
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-000000000001';

insert into public.manager_addon_groups(id,name) values ('30000000-0000-0000-0000-000000000001','Fixture');
insert into public.manager_addons(id,group_id,name,price) values
 ('40000000-0000-0000-0000-000000000001','30000000-0000-0000-0000-000000000001','Fixture addon',1),
 ('40000000-0000-0000-0000-000000000002','30000000-0000-0000-0000-000000000001','Fixture addon 2',1);

do $test$
declare
  batch uuid;
  audit_before bigint;
begin
  batch := public.manager_apply_checked_batch('product','[
    {"id":"20000000-0000-0000-0000-000000000001","patch":{"display_price":12},"expected":{"display_price":null}}
  ]');
  assert (select display_price = 12 from public.products where bacco_code = 101);
  assert (select count(*)=1 from public.manager_price_change_items where batch_id=batch and old_price=10 and new_price=12);
  assert (select count(*)=1 from public.manager_catalog_audit where entity_type='product' and changed_by=auth.uid());

  select count(*) into audit_before from public.manager_catalog_audit;
  begin
    perform public.manager_apply_checked_batch('category','[
      {"id":"10000000-0000-0000-0000-000000000001","patch":{"delivery_allowed":false},"expected":{"delivery_allowed":true}},
      {"id":"10000000-0000-0000-0000-000000000002","patch":{"delivery_allowed":false},"expected":{"delivery_allowed":false}}
    ]');
    raise exception 'Expected a conflict';
  exception when sqlstate 'PT409' then null;
  end;
  assert (select bool_and(delivery_allowed) from public.categories);
  assert (select count(*)=audit_before from public.manager_catalog_audit);

  begin
    perform public.manager_apply_checked_batch('addon','[
      {"id":"40000000-0000-0000-0000-000000000001","patch":{"price":2},"expected":{"price":1}},
      {"id":"40000000-0000-0000-0000-000000000002","patch":{"price":-1},"expected":{"price":1}}
    ]');
    raise exception 'Expected invalid price';
  exception when invalid_parameter_value then null;
  end;
  assert (select bool_and(price=1) from public.manager_addons);
  assert (select count(*)=audit_before from public.manager_catalog_audit);
  assert (select count(*)=1 from public.manager_price_change_batches);

  batch := public.manager_apply_checked_batch('addon','[
    {"id":"40000000-0000-0000-0000-000000000001","patch":{"price":2},"expected":{"price":1}}
  ]');
  assert (select count(*)=1 from public.manager_price_change_items where batch_id=batch and entity_type='addon');
  assert (select name='Fixture addon' from public.manager_addons where id='40000000-0000-0000-0000-000000000001');

  perform public.manager_apply_checked_batch('product','[
    {"id":"20000000-0000-0000-0000-000000000001","patch":{"display_price":null},"expected":{"display_price":12,"price":10}}
  ]');
  assert (select display_price is null from public.products where bacco_code=101);

  begin
    perform public.manager_apply_checked_batch('product','[
      {"id":"20000000-0000-0000-0000-000000000001","patch":{"price":99},"expected":{"price":10}}
    ]');
    raise exception 'Expected invalid field';
  exception when invalid_parameter_value then null;
  end;
  begin
    perform public.manager_apply_checked_batch('product','[
      {"id":"20000000-0000-0000-0000-000000000001","patch":{"available":false},"expected":{"available":true}},
      {"id":"20000000-0000-0000-0000-000000000001","patch":{"available":false},"expected":{"available":true}}
    ]');
    raise exception 'Expected duplicate ID rejection';
  exception when invalid_parameter_value then null;
  end;

  perform public.manager_set_checked_addon_assignments('30000000-0000-0000-0000-000000000001','{}','{}',
    array['10000000-0000-0000-0000-000000000001'::uuid],'{}');
  begin
    perform public.manager_set_checked_addon_assignments('30000000-0000-0000-0000-000000000001','{}','{}','{}','{}');
    raise exception 'Expected assignment conflict';
  exception when sqlstate 'PT409' then null;
  end;
  begin
    perform public.manager_set_checked_addon_assignments('30000000-0000-0000-0000-000000000001',
      array['10000000-0000-0000-0000-000000000001'::uuid],'{}','{}',
      array['99999999-0000-0000-0000-000000000001'::uuid]);
    raise exception 'Expected invalid assignment FK';
  exception when foreign_key_violation then null;
  end;
  assert (select count(*)=1 from public.manager_category_addon_groups);

  perform public.manager_apply_checked_batch('addon_group','[
    {"id":"30000000-0000-0000-0000-000000000001","patch":{"active":false},"expected":{"active":true}}
  ]');
  assert (select not active from public.manager_addon_groups);
  perform public.manager_apply_checked_batch('addon_delete',jsonb_build_array(jsonb_build_object(
    'id','40000000-0000-0000-0000-000000000002','patch','{}'::jsonb,
    'expected',(select to_jsonb(a) - array['id','created_at'] from public.manager_addons a
                where id='40000000-0000-0000-0000-000000000002'))));
  assert (select count(*)=1 from public.manager_addons);
end
$test$;

set request.jwt.claim.sub = '00000000-0000-0000-0000-000000000002';
select public.manager_apply_checked_batch('afterparty','[
  {"id":true,"patch":{"afterparty_percent":40},"expected":{"afterparty_percent":30}}
]');
do $$ begin
  assert (select afterparty_percent=40 and updated_by=auth.uid() from public.manager_pricing_settings);
end $$;

do $test$
declare user_id text;
begin
  foreach user_id in array array['00000000-0000-0000-0000-000000000003','00000000-0000-0000-0000-000000000004'] loop
    perform set_config('request.jwt.claim.sub',user_id,true);
    begin
      perform public.manager_apply_checked_batch('afterparty','[]');
      raise exception 'Expected scope denial';
    exception when insufficient_privilege then null;
    end;
  end loop;
end
$test$;

set role anon;
do $test$
begin
  assert not has_function_privilege(current_user,'public.manager_apply_checked_batch(text,jsonb)','execute');
  assert not has_function_privilege(current_user,'public.manager_set_checked_addon_assignments(uuid,uuid[],uuid[],uuid[],uuid[])','execute');
end
$test$;
