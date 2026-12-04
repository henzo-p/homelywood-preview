-- ISOLATED TEST DATABASE ONLY. Never run on production.
-- Run after candidate-foundation.sql and candidate-manager-transactions.sql.
-- Set hw.catalog_test_environment to 'isolated-catalog-test' in this session
-- ONLY after independently verifying the database project ref.
-- All fixture changes are rolled back; assertions abort on failure.
begin;
do $$
begin
 if current_setting('hw.catalog_test_environment',true) is distinct from 'isolated-catalog-test'
 or to_regclass('hw_catalog_candidate.revision') is null then
  raise exception 'STOP: isolated catalog test environment not explicitly verified';
 end if;
 if exists(select 1 from hw_catalog_candidate.audit) or exists(select 1 from hw_catalog_candidate.product_rule)
 or exists(select 1 from hw_catalog_candidate.category_rule) or exists(select 1 from hw_catalog_candidate.variant_override) then
  raise exception 'STOP: expected clean candidate fixture';
 end if;
 if (select count(*) from public.products)<>95 or (select count(*) from public.categories)<>12
 or (select count(*) from public.variations)<>182 then
  raise exception 'STOP: seed the exact GOLD catalog fixture first';
 end if;
end $$;

create temporary table baseline_options on commit drop as
 select p.id as product_id,v.bacco_code,v.label,v.price
 from public.products p cross join lateral private.hw53_allowed_options(p.bacco_code,p.bacco_group_code) v;
do $$
begin
 if (select count(*) from baseline_options)<>2786 then raise exception 'Unexpected GOLD baseline';end if;
 if exists(
  (select * from baseline_options except all
   select p.id,v.bacco_code,v.label,v.price from public.products p cross join lateral hw_catalog_candidate.effective_options(p.id) v)
  union all
  (select p.id,v.bacco_code,v.label,v.price from public.products p cross join lateral hw_catalog_candidate.effective_options(p.id) v except all select * from baseline_options)
 ) then raise exception 'Regression: empty overlays alter GOLD options';end if;
 if has_function_privilege('anon','public.hw_catalog_v1_manager_apply(text,jsonb,bigint)','execute')
 or has_function_privilege('anon','public.hw_catalog_v1_manager_snapshot()','execute')
 or has_schema_privilege('authenticated','hw_catalog_candidate','usage') then raise exception 'Unexpected API grants';end if;
end $$;

-- Synthetic users only. The existing auth trigger creates their profiles.
insert into auth.users(id,email,raw_user_meta_data,is_sso_user,is_anonymous)
 values('f137c6a9-0f65-4908-a002-37a422590001','catalog-fixture-manager@example.invalid','{}',false,false),
       ('f137c6a9-0f65-4908-a002-37a422590002','catalog-fixture-customer@example.invalid','{}',false,false);
update public.profiles set role='manager',is_manager=true,active=true
 where id='f137c6a9-0f65-4908-a002-37a422590001';

-- Authenticate as a customer: snapshot and mutation must be denied.
set local role authenticated;
select set_config('request.jwt.claim.sub','f137c6a9-0f65-4908-a002-37a422590002',true);
select set_config('request.jwt.claims','{"sub":"f137c6a9-0f65-4908-a002-37a422590002","role":"authenticated"}',true);
do $$
begin
 begin perform public.hw_catalog_v1_manager_snapshot();raise exception 'Customer read unexpectedly succeeded';
 exception when insufficient_privilege then null;end;
 begin perform public.hw_catalog_v1_manager_apply('category_rules','{}',0);raise exception 'Customer write unexpectedly succeeded';
 exception when insufficient_privilege then null;end;
end $$;
reset role;

-- Manager mutations, revision conflicts, input validation and drafts.
select set_config('request.jwt.claim.sub','f137c6a9-0f65-4908-a002-37a422590001',true);
select set_config('request.jwt.claims','{"sub":"f137c6a9-0f65-4908-a002-37a422590001","role":"authenticated"}',true);
set local role authenticated;
do $$
declare s jsonb; rev bigint; cat uuid; product uuid; result jsonb;
begin
 s:=public.hw_catalog_v1_manager_snapshot();rev:=(s->>'revision')::bigint;
 select (x->>'id')::uuid into cat from jsonb_array_elements(s->'categories') x where (x->>'bacco_code')::integer=2300;
 select (x->>'id')::uuid into product from jsonb_array_elements(s->'products') x where (x->>'bacco_code')::integer=2301;
 if cat is null or product is null then raise exception 'Missing fixture references';end if;
 begin
  perform public.hw_catalog_v1_manager_apply('create_variant','{"code":2301,"source_name":"Collision","label_it":"Test","label_en":"Test","price":1,"active":true}',rev);
  raise exception 'Collision accepted';
 exception when unique_violation then null;end;
 begin
  perform public.hw_catalog_v1_manager_apply('create_variant','{"code":987654,"source_name":"Test","label_it":"Test","label_en":"Test","price":1.234,"active":true}',rev);
  raise exception 'Invalid price accepted';
 exception when invalid_parameter_value then null;end;
 result:=public.hw_catalog_v1_manager_apply('product_rules',jsonb_build_object('id',product,'rules',jsonb_build_array(jsonb_build_object('code',3504,'rule','exclude'))),rev);
 if (result->>'revision')::bigint<>rev+1 then raise exception 'Revision not advanced';end if;
 begin
  perform public.hw_catalog_v1_manager_apply('product_rules',jsonb_build_object('id',product,'rules',jsonb_build_array(jsonb_build_object('code',3504,'rule','include'))),rev);
  raise exception 'Stale write accepted';
 exception when serialization_failure then null;end;
end $$;
reset role;
do $$
declare p uuid;
begin
 select id into p from public.products where bacco_code=2301;
 if exists(select 1 from hw_catalog_candidate.effective_options(p) where bacco_code=3504) then raise exception 'Product exclusion not effective';end if;
 if (select count(*) from hw_catalog_candidate.audit)<>1 then raise exception 'Audit/rollback mismatch';end if;
 if not exists(select 1 from public.bacco_group_variations where group_code=2300 and variation_code=3504) then raise exception 'Source group link lost';end if;
end $$;
set local role authenticated;
do $$
declare s jsonb; rev bigint; cat uuid; p uuid; result jsonb; newcat uuid;
begin
 s:=public.hw_catalog_v1_manager_snapshot();rev:=(s->>'revision')::bigint;
 select (x->>'id')::uuid into cat from jsonb_array_elements(s->'categories') x where (x->>'bacco_code')::integer=2300;
 select (x->>'id')::uuid into p from jsonb_array_elements(s->'products') x where (x->>'bacco_code')::integer=2301;
 perform public.hw_catalog_v1_manager_apply('product_rules',jsonb_build_object('id',p,'rules',jsonb_build_array(jsonb_build_object('code',3504,'rule','default'))),rev);rev:=rev+1;
 perform public.hw_catalog_v1_manager_apply('category_rules',jsonb_build_object('id',cat,'rules',jsonb_build_array(jsonb_build_object('code',3504,'rule','exclude'))),rev);rev:=rev+1;
 perform public.hw_catalog_v1_manager_apply('product_rules',jsonb_build_object('id',p,'rules',jsonb_build_array(jsonb_build_object('code',3504,'rule','include'))),rev);rev:=rev+1;
 perform public.hw_catalog_v1_manager_apply('variant_override','{"code":3504,"label_it":"Test Bacon","label_en":"Test Bacon","price":1.5,"active":false}',rev);rev:=rev+1;
 result:=public.hw_catalog_v1_manager_apply('create_category','{"code":987655,"source_name":"TEST CATEGORY","name_it":"Categoria test","name_en":"Test category","department":"kitchen","sort_order":99,"local":true,"takeaway":true,"delivery":false}',rev);rev:=rev+1;
 newcat:=(result->'target'->>'category_id')::uuid;
 perform public.hw_catalog_v1_manager_apply('create_product',jsonb_build_object('code',987656,'category_id',newcat,'source_name','TEST PRODUCT','name_it','Articolo test','name_en','Test product','price',12.50,'allergens',jsonb_build_array(1,7)),rev);rev:=rev+1;
 perform public.hw_catalog_v1_manager_apply('create_variant','{"code":987654,"source_name":"TEST VARIANT","label_it":"Extra test","label_en":"Test extra","price":0.5,"active":true}',rev);rev:=rev+1;
end $$;
reset role;
do $$
begin
 if exists(select 1 from public.products p cross join lateral hw_catalog_candidate.effective_options(p.id) v where v.bacco_code=3504) then raise exception 'Global disable failed';end if;
 if not exists(select 1 from public.categories c join hw_catalog_candidate.category_text t on t.category_id=c.id where c.bacco_code=987655 and not c.active and t.name_it='Categoria test' and t.name_en='Test category') then raise exception 'Category draft/translation failed';end if;
 if not exists(select 1 from public.products p join hw_catalog_candidate.product_text t on t.product_id=p.id where p.bacco_code=987656 and not p.available and p.bacco_group_code=987655 and t.name_en='Test product') then raise exception 'Product draft/translation failed';end if;
 if exists(select 1 from public.bacco_group_variations where variation_code=987654) or exists(select 1 from public.bacco_product_variations where variation_code=987654) then raise exception 'New variant unexpectedly associated';end if;
 if (select count(*) from hw_catalog_candidate.audit)<>8 then raise exception 'Expected eight successful audit entries';end if;
 if (select count(*) from public.products)<>96 or (select count(*) from public.categories)<>13 or (select count(*) from public.variations)<>183 then raise exception 'Unexpected counts';end if;
end $$;
select 'PASS: GOLD regression, roles, collisions, prices, revisions, audit, exclusions, drafts, translations' as result;
rollback;
