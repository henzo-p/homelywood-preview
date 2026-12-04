-- Staging only. No order mutations.
do $test$
declare r jsonb; failures integer:=0;
begin
 r:=private.hw56_void_amount(3,17.50,52.50,0,1);
 if r->>'remaining_quantity'<>'2' or r->>'void_cents'<>'1750' or r->>'remaining_cents'<>'3500' then raise exception 'partial failed';end if;
 r:=private.hw56_void_amount(3,17.50,52.50,1,2);
 if r->>'remaining_quantity'<>'0' or r->>'remaining_cents'<>'0' then raise exception 'repeated full failed';end if;
 r:=private.hw56_void_amount(3,5.01,15.03,1,1);
 if r->>'remaining_cents'<>'501' then raise exception 'odd cents failed';end if;
 r:=private.hw56_void_amount(2,0,0,0,1);
 if r->>'void_cents'<>'0' or r->>'remaining_quantity'<>'1' then raise exception 'zero-price failed';end if;
 begin perform private.hw56_void_amount(2,5,10,1,2); exception when invalid_parameter_value then failures:=failures+1;end;
 begin perform private.hw56_void_amount(2,5,9,0,1); exception when invalid_parameter_value then failures:=failures+1;end;
 begin perform private.hw56_void_amount(2,5,10,0,0); exception when invalid_parameter_value then failures:=failures+1;end;
 begin perform private.hw56_void_amount(2,5,10,0,-1); exception when invalid_parameter_value then failures:=failures+1;end;
 begin perform private.hw56_void_amount(2,5.001,10.002,0,1); exception when invalid_parameter_value then failures:=failures+1;end;
 if failures<>5 then raise exception 'validation rejection failed %',failures;end if;
 begin perform private.hw56_validate_void(null,null,null,null,null,null,null,null); raise exception 'missing authentication accepted'; exception when insufficient_privilege then null;end;
end $test$;
select '10 assertions passed' as tests,
 (select count(*) from private.hw56_item_voids) as ledger_rows,
 (select count(*) from private.hw56_effective_items where effective_quantity is distinct from quantity or effective_line_total is distinct from line_total) as changed_lines,
 (select relrowsecurity from pg_class where oid='private.hw56_item_voids'::regclass) as ledger_rls,
 has_function_privilege('authenticated','private.hw56_validate_void(uuid,uuid,bigint,bigint,bigint,integer,text,text)','execute') as authenticated_can_execute,
 has_function_privilege('anon','private.hw56_validate_void(uuid,uuid,bigint,bigint,bigint,integer,text,text)','execute') as anon_can_execute,
 has_table_privilege('authenticated','private.hw56_item_voids','insert') as authenticated_can_insert,
 has_table_privilege('service_role','private.hw56_item_voids','insert') as service_role_can_insert;
-- Actual first run: 10 assertions passed, 0 ledger rows, 0 changed lines, RLS true,
-- all four privilege checks false. This does not certify authenticated workflow or concurrency.
