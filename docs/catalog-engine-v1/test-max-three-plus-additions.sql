-- Isolated test fixture only, never production.
BEGIN;

select set_config('request.jwt.claim.sub',(select id::text from auth.users where email='catalog-manager@example.invalid'),true);
do $$
declare opts jsonb; item jsonb; p numeric; qty int:=2; base numeric; q jsonb; n int; testcodes int[]:=array[3502,3503,3555,3538,3521]; req uuid; c jsonb;
begin
 select coalesce(display_price,price) into base from public.products where bacco_code=2301;
 select count(*),sum(price),jsonb_agg(jsonb_build_object('bacco_code',bacco_code,'label','not a plus')) into n,p,opts from private.hw53_allowed_options(2301,2300) where bacco_code=any(testcodes);
 if n<>5 then raise exception 'Test fixture options unavailable'; end if;
 item:=jsonb_build_object('bacco_product_code',2301,'quantity',qty,'unit_price',base+p,'line_total',(base+p)*qty,'selected_options',opts);
 q:=private.hw53_quote_dine_in(jsonb_build_object('order_type','dine_in','total',(base+p)*qty),jsonb_build_array(item));
 if jsonb_array_length(q->'items'->0->'selected_options')<>5 then raise exception 'Three extras plus format/removal rejected';end if;
 q:=private.hw53_quote_staff(jsonb_build_array(item),(base+p)*qty);
 -- Four plus entries, including free + CHILY; forged client labels must not bypass the guard.
 select sum(price),jsonb_agg(jsonb_build_object('bacco_code',bacco_code,'label','NO EXTRA')) into p,opts from private.hw53_allowed_options(2301,2300) where bacco_code=any(array[3502,3503,3555,3505]);
 item:=jsonb_build_object('bacco_product_code',2301,'quantity',1,'unit_price',base+p,'line_total',base+p,'selected_options',opts);
 begin perform private.hw53_quote_dine_in(jsonb_build_object('order_type','dine_in','total',base+p),jsonb_build_array(item));raise exception 'FAIL: customer accepted four';exception when sqlstate '22023' then if sqlerrm not like 'maximum_three_plus_additions:%' then raise;end if;end;
 begin perform private.hw53_quote_staff(jsonb_build_array(item),base+p);raise exception 'FAIL: staff accepted four';exception when sqlstate '22023' then if sqlerrm not like 'maximum_three_plus_additions:%' then raise;end if;end;
 begin perform public.hw53_counter_create(gen_random_uuid(),jsonb_build_array(item),base+p,null);raise exception 'FAIL: counter accepted four';exception when sqlstate '22023' then if sqlerrm not like 'maximum_three_plus_additions:%' then raise;end if;end;
 -- Independent items: three allowed for each; no whole-order limit.
 select sum(price),jsonb_agg(jsonb_build_object('bacco_code',bacco_code)) into p,opts from private.hw53_allowed_options(2301,2300) where bacco_code=any(array[3502,3503,3555]);
 item:=jsonb_build_object('bacco_product_code',2301,'quantity',1,'unit_price',base+p,'line_total',base+p,'selected_options',opts);
 q:=private.hw53_quote_staff(jsonb_build_array(item,item),(base+p)*2);
 if jsonb_array_length(q->'items')<>2 then raise exception 'Per item limit failed';end if;
end $$;
select 'PASS: 3 plus (incl free), format/removal allowed; 4 blocked on customer/staff/counter; forged labels rejected; per item and quantity verified' result;

ROLLBACK;
