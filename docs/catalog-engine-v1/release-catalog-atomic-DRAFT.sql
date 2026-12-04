-- RELEASE PACKAGE ONLY. NOT AN AUTOMATIC MIGRATION. DO NOT RUN WITHOUT EXPLICIT RELEASE APPROVAL.
-- Approved TEST commit f37cb9f4e60d545cdfa1bfc1e831f1b298d0709f. Target verified separately by operator.
-- Requires short coordinated quiet window; lock NOWAIT aborts rather than wait behind service writes.
BEGIN;
SET LOCAL lock_timeout='2s';
SET LOCAL statement_timeout='60s';
LOCK TABLE public.products, public.categories, public.variations, public.bacco_group_variations, public.bacco_product_variations, public.orders, public.order_items, public.sala_table_sessions, public.sala_payments, private.hw53_checkout_reservations, private.hw53_dine_requests IN SHARE ROW EXCLUSIVE MODE NOWAIT;
DO $gate$
BEGIN
 IF to_regnamespace('hw_catalog_candidate') IS NOT NULL OR to_regprocedure('public.hw_catalog_v1_public_catalog()') IS NOT NULL THEN
  RAISE EXCEPTION 'Catalog candidate already installed: stop';
 END IF;
 IF md5(pg_get_functiondef('private.hw53_allowed_options(integer,integer)'::regprocedure)) <> 'ba8395aa16f7b41d54ae6603d1311128'
 OR md5(pg_get_functiondef('private.hw53_quote_dine_in(jsonb,jsonb)'::regprocedure)) <> 'd8dd30421f0724abc1db298b16ab5941'
 OR md5(pg_get_functiondef('private.hw53_snapshot_department()'::regprocedure)) <> '3f47addf243869dec3036a176dd7bd0d'
 OR md5(pg_get_functiondef('public.get_staff_product_variations(uuid)'::regprocedure)) <> '659d44e7ca6c68daaeec6087b7644088' THEN
  RAISE EXCEPTION 'GOLD function drift: stop and review';
 END IF;
 IF EXISTS (SELECT 1 FROM private.hw53_checkout_reservations WHERE state='reserved')
 OR EXISTS (SELECT 1 FROM private.hw53_dine_requests WHERE status='pending') THEN
  RAISE EXCEPTION 'Pending operations: do not cut over';
 END IF;
END
$gate$;
CREATE TEMP TABLE hw_release_options_before ON COMMIT DROP AS
SELECT p.id AS product_id,p.bacco_code AS product_code,v.bacco_code AS variation_code,v.label,v.price
FROM public.products p CROSS JOIN LATERAL private.hw53_allowed_options(p.bacco_code,p.bacco_group_code) v;
CREATE TEMP TABLE hw_release_rows_before ON COMMIT DROP AS
SELECT 'products'::text AS name,count(*) AS rows,md5(coalesce(jsonb_agg(to_jsonb(t) ORDER BY t.id)::text,'')) AS fingerprint FROM public.products t
UNION ALL SELECT 'categories',count(*),md5(coalesce(jsonb_agg(to_jsonb(t) ORDER BY t.id)::text,'')) FROM public.categories t
UNION ALL SELECT 'variations',count(*),md5(coalesce(jsonb_agg(to_jsonb(t) ORDER BY t.id)::text,'')) FROM public.variations t
UNION ALL SELECT 'orders',count(*),md5(coalesce(jsonb_agg(to_jsonb(t) ORDER BY t.id)::text,'')) FROM public.orders t
UNION ALL SELECT 'order_items',count(*),md5(coalesce(jsonb_agg(to_jsonb(t) ORDER BY t.id)::text,'')) FROM public.order_items t
UNION ALL SELECT 'payments',count(*),md5(coalesce(jsonb_agg(to_jsonb(t) ORDER BY t.id)::text,'')) FROM public.sala_payments t
UNION ALL SELECT 'sessions',count(*),md5(coalesce(jsonb_agg(to_jsonb(t) ORDER BY t.id)::text,'')) FROM public.sala_table_sessions t;

-- Reviewed source: candidate-foundation.sql
-- CANDIDATE ONLY. Not an automatic Supabase migration.
-- Execute only on an isolated database after checking its project reference.
-- No existing table, price, order, function or policy is replaced in this phase.

create schema hw_catalog_candidate;
revoke all on schema hw_catalog_candidate from public, anon, authenticated;

create table hw_catalog_candidate.category_text (
 category_id uuid primary key references public.categories(id),
 name_it text not null check (length(btrim(name_it)) between 1 and 160),
 name_en text not null check (length(btrim(name_en)) between 1 and 160),
 subtitle_it text not null default '', subtitle_en text not null default '',
 description_it text not null default '', description_en text not null default '',
 department text check (department in ('kitchen','bar'))
);
create table hw_catalog_candidate.product_text (
 product_id uuid primary key references public.products(id),
 name_it text not null check (length(btrim(name_it)) between 1 and 160),
 name_en text not null check (length(btrim(name_en)) between 1 and 160),
 subtitle_it text not null default '', subtitle_en text not null default '',
 description_it text not null default '', description_en text not null default '',
 allergens integer[] not null default '{}' check (allergens <@ array[1,2,3,4,5,6,7,8,9,10,11,12,13,14])
);
create table hw_catalog_candidate.variant_override (
 variant_code integer primary key references public.variations(bacco_code),
 label_it text check (length(btrim(label_it)) between 1 and 160),
 label_en text check (length(btrim(label_en)) between 1 and 160),
 price numeric check (abs(price)<=99999.99 and price=round(price,2)),
 active boolean not null default true
);
create table hw_catalog_candidate.category_rule (
 category_id uuid references public.categories(id),
 variant_code integer references public.variations(bacco_code),
 rule text not null check (rule in ('include','exclude')),
 primary key(category_id,variant_code)
);
create table hw_catalog_candidate.product_rule (
 product_id uuid references public.products(id),
 variant_code integer references public.variations(bacco_code),
 rule text not null check (rule in ('include','exclude')),
 primary key(product_id,variant_code)
);
create table hw_catalog_candidate.revision (
 id boolean primary key default true check(id),
 version bigint not null default 0
);
insert into hw_catalog_candidate.revision(id) values(true);
create table hw_catalog_candidate.audit (
 id bigint generated always as identity primary key,
 actor uuid not null,
 occurred_at timestamptz not null default now(),
 version bigint not null unique,
 operation text not null,
 target jsonb not null,
 before_value jsonb,
 after_value jsonb
);
alter table hw_catalog_candidate.category_text enable row level security;
alter table hw_catalog_candidate.product_text enable row level security;
alter table hw_catalog_candidate.variant_override enable row level security;
alter table hw_catalog_candidate.category_rule enable row level security;
alter table hw_catalog_candidate.product_rule enable row level security;
alter table hw_catalog_candidate.revision enable row level security;
alter table hw_catalog_candidate.audit enable row level security;
revoke all on all tables in schema hw_catalog_candidate from public, anon, authenticated;
revoke all on all sequences in schema hw_catalog_candidate from public, anon, authenticated;

-- Resolver v1 is side by side with GOLD. No callers changed. Category exclusion
-- removes inheritance only; original direct links and explicit product rules survive.
create function hw_catalog_candidate.effective_options(p_product_id uuid)
returns table(bacco_code integer,label text,price numeric)
language sql stable set search_path = ''
as $$
 select v.bacco_code,
 coalesce(o.label_it,btrim(coalesce(nullif(v.short_description,''),nullif(v.description1,''),nullif(v.description2,'')))),
 coalesce(o.price,v.price)
 from public.products p
 join public.categories c on c.id=p.category_id
 cross join public.variations v
 left join hw_catalog_candidate.variant_override o on o.variant_code=v.bacco_code
 left join hw_catalog_candidate.category_rule cr on cr.category_id=c.id and cr.variant_code=v.bacco_code
 left join hw_catalog_candidate.product_rule pr on pr.product_id=p.id and pr.variant_code=v.bacco_code
 where p.id=p_product_id
 and p.bacco_code not in (9054,2215,2216,2217)
 and coalesce(o.active,true)
 and v.price is not null and v.bacco_code not in (3588,3638)
 and nullif(btrim(coalesce(nullif(v.short_description,''),nullif(v.description1,''),nullif(v.description2,''))),'') is not null
 and not(coalesce(p.bacco_group_code=2300,false) and v.bacco_code=3521 and p.bacco_code<>all(array[2301,2317,2307,2308,9071,2315,9072,2314,9073,2328]))
 and case
  when pr.rule='exclude' then false
  when pr.rule='include' then true
  when exists(select 1 from public.bacco_product_variations d where d.product_code=p.bacco_code and d.variation_code=v.bacco_code) then true
  when cr.rule='exclude' then false
  when cr.rule='include' then true
  else exists(select 1 from public.bacco_group_variations g where g.variation_code=v.bacco_code and
   ((p.bacco_group_code=2300 and g.group_code=2300 and v.bacco_code=any(array[3502,3503,3504,3505,3506,3507,3508,3509,3512,3513,3515,3517,3518,3519,3521,3525,3527,3528,3529,3530,3531,3532,3533,3534,3535,3538,3555,3573]))
    or (p.bacco_group_code=2500 and g.group_code in (2500,3500,3600))
    or (p.bacco_group_code not in (2300,2500) and g.group_code=p.bacco_group_code)))
 end
 order by v.bacco_code
$$;
revoke all on function hw_catalog_candidate.effective_options(uuid) from public, anon, authenticated;

-- Internal validation helper; callers hold the revision row lock.
create function hw_catalog_candidate.assert_code_free(p_code integer)
returns void language plpgsql set search_path = ''
as $$
declare occupied text;
begin
 if p_code is null or p_code<=0 then raise exception 'Codice Bacco non valido' using errcode='22023'; end if;
 select 'art. n.'||p.bacco_code||' '||p.name into occupied from public.products p where p.bacco_code=p_code limit 1;
 if occupied is null then select 'variante n.'||v.bacco_code||' '||coalesce(v.short_description,v.description1,'') into occupied from public.variations v where v.bacco_code=p_code;end if;
 if occupied is null then select 'gruppo n.'||c.bacco_code||' '||c.name into occupied from public.categories c where c.bacco_code=p_code limit 1;end if;
 if occupied is null and (p_code in (9054,2215,2216,2217) or exists(select 1 from public.bacco_product_variations d where d.product_code=p_code)) then occupied:='art. n.'||p_code||' (riferimento Bacco)';end if;
 if occupied is null and exists(select 1 from public.bacco_group_variations g where g.group_code=p_code) then occupied:='gruppo n.'||p_code||' (riferimento Bacco)';end if;
 if occupied is not null then raise exception 'Codice occupato: %',occupied using errcode='23505';end if;
end $$;
revoke all on function hw_catalog_candidate.assert_code_free(integer) from public, anon, authenticated;

-- No public APIs or grants until isolated RLS and transaction tests pass.
-- A future migration will add narrowly authorized manager transactions and a
-- unified reader, then wire every consumer in one coordinated release.



-- Reviewed source: candidate-manager-transactions.sql
-- CANDIDATE ONLY, NOT AN AUTOMATIC MIGRATION.
-- Requires candidate-foundation.sql on an isolated database.
-- Do not apply on osilbdyogneeeaeaudns (production).

-- Keep the role check in the privileged boundary, not just the UI.
create function public.hw_catalog_v1_manager_snapshot()
returns jsonb language plpgsql stable security definer set search_path=''
as $$
begin
 if auth.uid() is null or not public.is_homelywood_manager() then
  raise exception 'Accesso Manager richiesto' using errcode='42501';
 end if;
 return jsonb_build_object(
 'revision',(select version from hw_catalog_candidate.revision where id=true),
 'products',(select coalesce(jsonb_agg(to_jsonb(p) order by p.bacco_code),'[]'::jsonb) from public.products p),
 'categories',(select coalesce(jsonb_agg(to_jsonb(c) order by c.sort_order,c.bacco_code),'[]'::jsonb) from public.categories c),
 'variants',(select coalesce(jsonb_agg(to_jsonb(v) order by v.bacco_code),'[]'::jsonb) from public.variations v),
 'group_links',(select coalesce(jsonb_agg(to_jsonb(g) order by g.group_code,g.variation_code),'[]'::jsonb) from public.bacco_group_variations g),
 'direct_links',(select coalesce(jsonb_agg(to_jsonb(d) order by d.product_code,d.variation_code),'[]'::jsonb) from public.bacco_product_variations d),
 'category_text',(select coalesce(jsonb_agg(to_jsonb(t)),'[]'::jsonb) from hw_catalog_candidate.category_text t),
 'product_text',(select coalesce(jsonb_agg(to_jsonb(t)),'[]'::jsonb) from hw_catalog_candidate.product_text t),
 'variant_overrides',(select coalesce(jsonb_agg(to_jsonb(t)),'[]'::jsonb) from hw_catalog_candidate.variant_override t),
 'category_rules',(select coalesce(jsonb_agg(to_jsonb(t)),'[]'::jsonb) from hw_catalog_candidate.category_rule t),
 'product_rules',(select coalesce(jsonb_agg(to_jsonb(t)),'[]'::jsonb) from hw_catalog_candidate.product_rule t));
end $$;
revoke all on function public.hw_catalog_v1_manager_snapshot() from public, anon, authenticated;
grant execute on function public.hw_catalog_v1_manager_snapshot() to authenticated;

-- One mutation, one transaction, one revision. No publication/delete operation.
-- Product and category codes remain immutable after creation.
create function public.hw_catalog_v1_manager_apply(
 p_operation text, p_payload jsonb, p_expected_version bigint
) returns jsonb language plpgsql security definer set search_path=''
as $$
declare
 actor uuid := auth.uid();
 ver bigint;
 target_id uuid;
 category_id_value uuid;
 source_code integer;
 group_code_value integer;
 price_value numeric;
 source_name text;
 name_it_value text;
 name_en_value text;
 department_value text;
 active_value boolean;
 current_product public.products%rowtype;
 current_category public.categories%rowtype;
 entry jsonb;
 rule_value text;
 option_code integer;
 before_value jsonb;
 after_value jsonb;
 target jsonb;
 allergen_values integer[];
 allowed_keys text[];
begin
 if actor is null or not public.is_homelywood_manager() then
  raise exception 'Accesso Manager richiesto' using errcode='42501';
 end if;
 if jsonb_typeof(p_payload) is distinct from 'object' or pg_column_size(p_payload)>262144 then
  raise exception 'Richiesta non valida' using errcode='22023';
 end if;
 select version into ver from hw_catalog_candidate.revision where id=true for update;
 if p_expected_version is distinct from ver then
  raise exception 'Catalogo modificato: ricarica e confronta le modifiche' using errcode='40001';
 end if;
 allowed_keys:=case p_operation
 when 'create_category' then array['code','source_name','name_it','name_en','subtitle_it','subtitle_en','description_it','description_en','department','sort_order','local','takeaway','delivery']
 when 'category_text' then array['id','name_it','name_en','subtitle_it','subtitle_en','description_it','description_en','department']
 when 'create_product' then array['code','category_id','source_name','price','name_it','name_en','subtitle_it','subtitle_en','description_it','description_en','allergens','local','takeaway','delivery','afterparty']
 when 'product_text' then array['id','name_it','name_en','subtitle_it','subtitle_en','description_it','description_en','allergens']
 when 'create_variant' then array['code','source_name','label_it','label_en','price','active']
 when 'variant_override' then array['code','label_it','label_en','price','active']
 when 'category_rules' then array['id','rules']
 when 'product_rules' then array['id','rules']
 else null end;
 if allowed_keys is null or exists(select 1 from jsonb_object_keys(p_payload) as k(key) where not(k.key=any(allowed_keys))) then
  raise exception 'Operazione o campo non supportato' using errcode='22023';
 end if;

 -- New codes must be checked across all source namespaces. The short lock is
 -- required because existing legacy writers do not take the candidate revision lock.
 if p_operation in ('create_category','create_product','create_variant') then
  lock table public.categories,public.products,public.variations,public.bacco_group_variations,public.bacco_product_variations in share row exclusive mode;
  if jsonb_typeof(p_payload->'code') is distinct from 'number' or (p_payload->>'code') !~ '^[1-9][0-9]{0,9}$' then
   raise exception 'Codice Bacco non valido' using errcode='22023';
  end if;
  source_code:=(p_payload->>'code')::integer;
  perform hw_catalog_candidate.assert_code_free(source_code);
  source_name:=btrim(p_payload->>'source_name');
  if source_name is null or length(source_name) not between 1 and 160 then
   raise exception 'Nome Bacco obbligatorio' using errcode='22023';
  end if;
 end if;

 if p_operation in ('create_category','category_text','create_product','product_text') then
  name_it_value:=btrim(p_payload->>'name_it');
  name_en_value:=btrim(p_payload->>'name_en');
  if name_it_value is null or name_en_value is null or length(name_it_value) not between 1 and 160 or length(name_en_value) not between 1 and 160 then
   raise exception 'Completa il nome IT e EN' using errcode='22023';
  end if;
  if exists(select 1 from jsonb_each(p_payload) t where t.key in ('name_it','name_en','subtitle_it','subtitle_en','description_it','description_en') and (jsonb_typeof(t.value)<>'string' or length(t.value#>>'{}')>5000)) then
   raise exception 'Testi non validi' using errcode='22023';
  end if;
 end if;

 if p_operation in ('create_category','category_text') then
  department_value:=p_payload->>'department';
  if department_value is null or department_value not in ('kitchen','bar') then
   raise exception 'Reparto non valido' using errcode='22023';
  end if;
  if p_operation='create_category' then
   insert into public.categories(name,slug,sort_order,active,bacco_code,dine_in_allowed,takeaway_allowed,delivery_allowed)
   values(source_name,'bacco-'||source_code,coalesce((p_payload->>'sort_order')::integer,0),false,source_code,
    coalesce((p_payload->>'local')::boolean,true),coalesce((p_payload->>'takeaway')::boolean,true),coalesce((p_payload->>'delivery')::boolean,false))
   returning id into target_id;
  else
   target_id:=(p_payload->>'id')::uuid;
   select * into current_category from public.categories c where c.id=target_id;
   if not found then raise exception 'Categoria inesistente' using errcode='22023';end if;
   select to_jsonb(t) into before_value from hw_catalog_candidate.category_text t where t.category_id=target_id;
  end if;
  insert into hw_catalog_candidate.category_text(category_id,name_it,name_en,subtitle_it,subtitle_en,description_it,description_en,department)
  values(target_id,name_it_value,name_en_value,coalesce(p_payload->>'subtitle_it',''),coalesce(p_payload->>'subtitle_en',''),coalesce(p_payload->>'description_it',''),coalesce(p_payload->>'description_en',''),department_value)
  on conflict(category_id) do update set name_it=excluded.name_it,name_en=excluded.name_en,subtitle_it=excluded.subtitle_it,subtitle_en=excluded.subtitle_en,description_it=excluded.description_it,description_en=excluded.description_en,department=excluded.department;
  target:=jsonb_build_object('category_id',target_id);
  select to_jsonb(t) into after_value from hw_catalog_candidate.category_text t where t.category_id=target_id;

 elsif p_operation in ('create_product','product_text') then
  if jsonb_typeof(coalesce(p_payload->'allergens','[]'::jsonb))<>'array' then raise exception 'Allergeni non validi' using errcode='22023';end if;
  select coalesce(array_agg(distinct a.value::integer order by a.value::integer),'{}'::integer[]) into allergen_values from jsonb_array_elements_text(coalesce(p_payload->'allergens','[]'::jsonb)) a(value);
  if array_position(allergen_values,null) is not null or not(allergen_values <@ array[1,2,3,4,5,6,7,8,9,10,11,12,13,14]) then raise exception 'Allergeni non validi' using errcode='22023';end if;
  if p_operation='create_product' then
   category_id_value:=(p_payload->>'category_id')::uuid;
   select c.bacco_code into group_code_value from public.categories c where c.id=category_id_value;
   if not found or group_code_value is null then raise exception 'Categoria Bacco non valida' using errcode='22023';end if;
   if jsonb_typeof(p_payload->'price') is distinct from 'number' then raise exception 'Prezzo non valido' using errcode='22023';end if;
   price_value:=(p_payload->>'price')::numeric;
   if price_value<0 or price_value>99999.99 or price_value<>round(price_value,2) then raise exception 'Prezzo non valido' using errcode='22023';end if;
   insert into public.products(category_id,bacco_code,bacco_group_code,name,description,price,display_name,display_description,available,dine_in_override,takeaway_override,delivery_override,takeaway_allowed,delivery_allowed,afterparty_eligible)
   values(category_id_value,source_code,group_code_value,source_name,p_payload->>'description_it',price_value,name_it_value,p_payload->>'description_it',false,
    coalesce((p_payload->>'local')::boolean,true),coalesce((p_payload->>'takeaway')::boolean,true),coalesce((p_payload->>'delivery')::boolean,false),
    coalesce((p_payload->>'takeaway')::boolean,true),coalesce((p_payload->>'delivery')::boolean,false),coalesce((p_payload->>'afterparty')::boolean,false))
   returning id into target_id;
  else
   target_id:=(p_payload->>'id')::uuid;
   if not exists(select 1 from public.products p where p.id=target_id) then raise exception 'Articolo inesistente' using errcode='22023';end if;
   select to_jsonb(t) into before_value from hw_catalog_candidate.product_text t where t.product_id=target_id;
  end if;
  insert into hw_catalog_candidate.product_text(product_id,name_it,name_en,subtitle_it,subtitle_en,description_it,description_en,allergens)
  values(target_id,name_it_value,name_en_value,coalesce(p_payload->>'subtitle_it',''),coalesce(p_payload->>'subtitle_en',''),coalesce(p_payload->>'description_it',''),coalesce(p_payload->>'description_en',''),allergen_values)
  on conflict(product_id) do update set name_it=excluded.name_it,name_en=excluded.name_en,subtitle_it=excluded.subtitle_it,subtitle_en=excluded.subtitle_en,description_it=excluded.description_it,description_en=excluded.description_en,allergens=excluded.allergens;
  target:=jsonb_build_object('product_id',target_id);
  select to_jsonb(t) into after_value from hw_catalog_candidate.product_text t where t.product_id=target_id;

 elsif p_operation in ('create_variant','variant_override') then
  if jsonb_typeof(p_payload->'code') is distinct from 'number' or (p_payload->>'code') !~ '^[1-9][0-9]{0,9}$' then raise exception 'Codice Bacco non valido' using errcode='22023';end if;
  source_code:=(p_payload->>'code')::integer;
  if jsonb_typeof(p_payload->'price') is distinct from 'number' or jsonb_typeof(p_payload->'active') is distinct from 'boolean' then raise exception 'Prezzo o stato non valido' using errcode='22023';end if;
  price_value:=(p_payload->>'price')::numeric;active_value:=(p_payload->>'active')::boolean;
  if abs(price_value)>99999.99 or price_value<>round(price_value,2) then raise exception 'Prezzo non valido' using errcode='22023';end if;
  if jsonb_typeof(p_payload->'label_it') is distinct from 'string' or jsonb_typeof(p_payload->'label_en') is distinct from 'string' or length(btrim(p_payload->>'label_it')) not between 1 and 160 or length(btrim(p_payload->>'label_en')) not between 1 and 160 then raise exception 'Completa IT e EN' using errcode='22023';end if;
  if p_operation='create_variant' then
   insert into public.variations(bacco_code,short_description,description1,price) values(source_code,source_name,source_name,price_value);
  elsif not exists(select 1 from public.variations v where v.bacco_code=source_code) then raise exception 'Variante inesistente' using errcode='22023';end if;
  select to_jsonb(t) into before_value from hw_catalog_candidate.variant_override t where t.variant_code=source_code;
  insert into hw_catalog_candidate.variant_override(variant_code,label_it,label_en,price,active)
  values(source_code,btrim(p_payload->>'label_it'),btrim(p_payload->>'label_en'),price_value,active_value)
  on conflict(variant_code) do update set label_it=excluded.label_it,label_en=excluded.label_en,price=excluded.price,active=excluded.active;
  target:=jsonb_build_object('variant_code',source_code);
  select to_jsonb(t) into after_value from hw_catalog_candidate.variant_override t where t.variant_code=source_code;

 else
  target_id:=(p_payload->>'id')::uuid;
  if jsonb_typeof(p_payload->'rules') is distinct from 'array' or jsonb_array_length(p_payload->'rules')>1000 then raise exception 'Elenco regole non valido' using errcode='22023';end if;
  if (select count(*) from jsonb_array_elements(p_payload->'rules'))<>(select count(distinct x.value->>'code') from jsonb_array_elements(p_payload->'rules') x(value)) then raise exception 'Codice duplicato nella richiesta' using errcode='22023';end if;
  if p_operation='product_rules' then
   select * into current_product from public.products p where p.id=target_id;
   if not found then raise exception 'Articolo inesistente' using errcode='22023';end if;
   target:=jsonb_build_object('product_id',target_id);
   select coalesce(jsonb_agg(to_jsonb(t) order by t.variant_code),'[]') into before_value from hw_catalog_candidate.product_rule t where t.product_id=target_id;
  else
   if not exists(select 1 from public.categories c where c.id=target_id) then raise exception 'Categoria inesistente' using errcode='22023';end if;
   target:=jsonb_build_object('category_id',target_id);
   select coalesce(jsonb_agg(to_jsonb(t) order by t.variant_code),'[]') into before_value from hw_catalog_candidate.category_rule t where t.category_id=target_id;
  end if;
  for entry in select value from jsonb_array_elements(p_payload->'rules') loop
   if jsonb_typeof(entry) is distinct from 'object' or jsonb_typeof(entry->'code') is distinct from 'number' or (entry->>'code') !~ '^[1-9][0-9]{0,9}$' or exists(select 1 from jsonb_object_keys(entry) k(key) where k.key not in ('code','rule')) then raise exception 'Regola non valida' using errcode='22023';end if;
   option_code:=(entry->>'code')::integer;rule_value:=entry->>'rule';
   if rule_value is null or rule_value not in ('default','include','exclude') or not exists(select 1 from public.variations v where v.bacco_code=option_code) then raise exception 'Variante o regola non valida' using errcode='22023';end if;
   if rule_value='include' and (option_code in (3588,3638) or exists(select 1 from public.variations v where v.bacco_code=option_code and nullif(btrim(coalesce(nullif(v.short_description,''),nullif(v.description1,''),nullif(v.description2,''))),'') is null)) then raise exception 'Variante incompatibile' using errcode='22023';end if;
   if p_operation='product_rules' then
    if rule_value='include' and (current_product.bacco_code is null or current_product.bacco_code in (9054,2215,2216,2217) or (current_product.bacco_group_code=2300 and option_code=3521 and current_product.bacco_code<>all(array[2301,2317,2307,2308,9071,2315,9072,2314,9073,2328]))) then raise exception 'Variante incompatibile con articolo' using errcode='22023';end if;
    if rule_value='default' then delete from hw_catalog_candidate.product_rule t where t.product_id=target_id and t.variant_code=option_code;
    else insert into hw_catalog_candidate.product_rule(product_id,variant_code,rule) values(target_id,option_code,rule_value) on conflict(product_id,variant_code) do update set rule=excluded.rule;end if;
   else
    if rule_value='default' then delete from hw_catalog_candidate.category_rule t where t.category_id=target_id and t.variant_code=option_code;
    else insert into hw_catalog_candidate.category_rule(category_id,variant_code,rule) values(target_id,option_code,rule_value) on conflict(category_id,variant_code) do update set rule=excluded.rule;end if;
   end if;
  end loop;
  if p_operation='product_rules' then select coalesce(jsonb_agg(to_jsonb(t) order by t.variant_code),'[]') into after_value from hw_catalog_candidate.product_rule t where t.product_id=target_id;
  else select coalesce(jsonb_agg(to_jsonb(t) order by t.variant_code),'[]') into after_value from hw_catalog_candidate.category_rule t where t.category_id=target_id;end if;
 end if;

 update hw_catalog_candidate.revision set version=version+1 where id=true returning version into ver;
 insert into hw_catalog_candidate.audit(actor,version,operation,target,before_value,after_value) values(actor,ver,p_operation,target,before_value,after_value);
 return jsonb_build_object('revision',ver,'target',target,'result',after_value);
end $$;
revoke all on function public.hw_catalog_v1_manager_apply(text,jsonb,bigint) from public, anon, authenticated;
grant execute on function public.hw_catalog_v1_manager_apply(text,jsonb,bigint) to authenticated;



-- Reviewed source: candidate-variant-atomic-save.sql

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



-- Reviewed source: candidate-shared-reader-quote.sql

CREATE OR REPLACE FUNCTION hw_catalog_candidate.gold_options_reference(p_code integer, p_group integer)
 RETURNS TABLE(bacco_code integer, label text, price numeric)
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
 select v.bacco_code,btrim(coalesce(nullif(v.short_description,''),nullif(v.description1,''),nullif(v.description2,''))),v.price
 from public.variations v
 where p_code not in (9054,2215,2216,2217) and v.price is not null and v.bacco_code not in (3588,3638)
 and nullif(btrim(coalesce(nullif(v.short_description,''),nullif(v.description1,''),nullif(v.description2,''))), '') is not null
 and (exists(select 1 from public.bacco_product_variations d where d.product_code=p_code and d.variation_code=v.bacco_code)
 or exists(select 1 from public.bacco_group_variations g where g.variation_code=v.bacco_code and
 ((p_group=2300 and g.group_code=2300 and v.bacco_code=any(array[3502,3503,3504,3505,3506,3507,3508,3509,3512,3513,3515,3517,3518,3519,3521,3525,3527,3528,3529,3530,3531,3532,3533,3534,3535,3538,3555,3573]))
 or (p_group=2500 and g.group_code in (2500,3500,3600))
 or (p_group not in (2300,2500) and g.group_code=p_group))))
 and not(coalesce(p_group=2300,false) and v.bacco_code=3521 and p_code<>all(array[2301,2317,2307,2308,9071,2315,9072,2314,9073,2328]))
 order by v.bacco_code
$function$;
revoke all on function hw_catalog_candidate.gold_options_reference(integer,integer) from public,anon,authenticated;

-- Same GOLD signature, so no change in callers or historical order snapshots.
create or replace function private.hw53_allowed_options(p_code integer,p_group integer)
returns table(bacco_code integer,label text,price numeric)
language sql stable set search_path=''
as $$
 select v.bacco_code,v.label,v.price
 from public.products p
 cross join lateral hw_catalog_candidate.effective_options(p.id) v
 where p.bacco_code=p_code and p.bacco_group_code is not distinct from p_group
 order by v.bacco_code
$$;
revoke all on function private.hw53_allowed_options(integer,integer) from public,anon,authenticated;

CREATE OR REPLACE FUNCTION public.get_staff_product_variations(p_product_id uuid)
 RETURNS TABLE(bacco_code integer, label text, price numeric)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v_product public.products%rowtype;
begin
  if auth.uid() is null then
    raise exception 'Authentication required' using errcode='42501';
  end if;
  if not exists (
    select 1 from public.profiles p
    where p.id=auth.uid() and p.active=true
      and p.role in ('waiter','cashier','manager','kitchen')
  ) and not public.is_homelywood_manager() then
    raise exception 'Staff authorization required' using errcode='42501';
  end if;

  select p.* into v_product
  from public.products p
  join public.categories c on c.id=p.category_id and c.active=true
  where p.id=p_product_id and p.available=true and coalesce(p.dine_in_override,c.dine_in_allowed) and p.bacco_code not in (9054,2215,2216,2217);
  if not found then
    raise exception 'Product unavailable or not found' using errcode='22023';
  end if;

  return query select v.bacco_code,v.label,v.price from private.hw53_allowed_options(v_product.bacco_code,v_product.bacco_group_code) v order by v.label,v.bacco_code;
end;
$function$;
revoke all on function public.get_staff_product_variations(uuid) from public,anon,authenticated;
grant execute on function public.get_staff_product_variations(uuid) to authenticated;
CREATE OR REPLACE FUNCTION private.hw53_quote_dine_in(p_order jsonb, p_items jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare
  v_order_id uuid;
  v_order_code text;
  v_idempotency_key text;
  v_order_type text;
  v_item jsonb;
  v_option jsonb;
  v_product_code integer;
  v_product_id uuid;
  v_catalog_name text;
  v_product_group_code integer;
  v_product_name text;
  v_base_price numeric;
  v_quantity integer;
  v_variation_code integer;
  v_variation_label text;
  v_variation_price numeric;
  v_options_total numeric;
  v_unit_price numeric;
  v_line_total numeric;
  v_client_unit_price numeric;
  v_client_line_total numeric;
  v_selected_options jsonb;
  v_normalized_items jsonb := '[]'::jsonb;
  v_normalized_options jsonb;
  v_variant_labels text[];
  v_variant_label text;
  v_seen_codes integer[];
  v_total numeric := 0;
  v_mode_allowed boolean;
begin
  -- Lock catalog revision before quoting; manager mutations take this lock first.
  perform 1 from hw_catalog_candidate.revision where id=true for share;
  if pg_catalog.jsonb_typeof(p_order) is distinct from 'object' then
    raise exception 'invalid_order_payload' using errcode = '22023';
  end if;
  if pg_catalog.jsonb_typeof(p_items) is distinct from 'array'
     or pg_catalog.jsonb_array_length(p_items) < 1
     or pg_catalog.jsonb_array_length(p_items) > 50 then
    raise exception 'invalid_order_items' using errcode = '22023';
  end if;

  v_order_type := p_order->>'order_type';
  if v_order_type is distinct from 'dine_in' then
    raise exception 'service_not_enabled' using errcode='22023';
  end if;
  for v_item in
    select value from pg_catalog.jsonb_array_elements(p_items) as item(value)
  loop
    if pg_catalog.jsonb_typeof(v_item) is distinct from 'object' then
      raise exception 'invalid_order_item' using errcode = '22023';
    end if;

    v_product_code := nullif(v_item->>'bacco_product_code', '')::integer;
    if v_product_code is null then
      raise exception 'product_code_required' using errcode = '22023';
    end if;

    if v_product_code in (9054,2215,2216,2217) then raise exception 'wings_size_mapping_unverified' using errcode='22023';end if;
    select
      p.id, p.name, p.bacco_group_code,
      coalesce(nullif(p.display_name, ''), p.name),
      coalesce(p.display_price, p.price),
      case v_order_type
        when 'dine_in' then coalesce(p.dine_in_override, c.dine_in_allowed)
        when 'takeaway' then coalesce(p.takeaway_override, c.takeaway_allowed)
        when 'delivery' then coalesce(p.delivery_override, c.delivery_allowed)
        else false
      end
    into v_product_id, v_catalog_name, v_product_group_code, v_product_name, v_base_price, v_mode_allowed
    from public.products p
    join public.categories c on c.id=p.category_id
    where p.bacco_code=v_product_code
      and p.available=true
      and c.active=true
    for share of p,c;

    if not found then
      raise exception 'product_not_published_or_found' using errcode = '22023';
    end if;
    if not coalesce(v_mode_allowed,false) then
      raise exception 'product_not_available_for_selected_mode: %', v_product_name using errcode = '22023';
    end if;

    v_quantity := nullif(v_item->>'quantity','')::integer;
    if v_quantity is null or v_quantity < 1 or v_quantity > 99 then
      raise exception 'invalid_order_item_quantity' using errcode = '22023';
    end if;

    v_selected_options := coalesce(v_item->'selected_options','[]'::jsonb);
    if pg_catalog.jsonb_typeof(v_selected_options) is distinct from 'array'
       or pg_catalog.jsonb_array_length(v_selected_options) > 20 then
      raise exception 'invalid_selected_options' using errcode = '22023';
    end if;

    v_options_total := 0;
    v_normalized_options := '[]'::jsonb;
    v_variant_labels := array[]::text[];
    v_seen_codes := array[]::integer[];

    for v_option in
      select value from pg_catalog.jsonb_array_elements(v_selected_options) as opt(value)
    loop
      v_variation_code := nullif(v_option->>'bacco_code','')::integer;
      if v_variation_code is null or v_variation_code = any(v_seen_codes) then
        raise exception 'invalid_or_duplicate_variation' using errcode = '22023';
      end if;

      select opt.label,opt.price into v_variation_label,v_variation_price
      from private.hw53_allowed_options(v_product_code,v_product_group_code) opt
      join public.variations v on v.bacco_code=opt.bacco_code
      where opt.bacco_code=v_variation_code for share of v;

      if not found then
        raise exception 'variation_not_available_for_product: %', v_variation_code using errcode = '22023';
      end if;

      v_seen_codes := pg_catalog.array_append(v_seen_codes,v_variation_code);
      v_options_total := v_options_total + v_variation_price;
      v_variant_labels := pg_catalog.array_append(v_variant_labels,v_variation_label);
      v_normalized_options := v_normalized_options || pg_catalog.jsonb_build_array(
        pg_catalog.jsonb_build_object('bacco_code',v_variation_code,'label',v_variation_label,'price',v_variation_price)
      );
    end loop;

    if v_base_price+v_options_total<0 then raise exception 'negative_item_price' using errcode='22023';end if;
    v_unit_price := pg_catalog.round(v_base_price+v_options_total,2);
    v_line_total := pg_catalog.round(v_unit_price*v_quantity,2);
    v_client_unit_price := nullif(v_item->>'unit_price','')::numeric;
    v_client_line_total := nullif(v_item->>'line_total','')::numeric;

    if v_client_unit_price is null or pg_catalog.round(v_client_unit_price,2)<>v_unit_price
       or v_client_line_total is null or pg_catalog.round(v_client_line_total,2)<>v_line_total then
      raise exception 'order_item_price_changed: %', v_product_name using errcode = '22023';
    end if;

    v_variant_label := nullif(pg_catalog.array_to_string(v_variant_labels,' · '),'');
    v_total := v_total+v_line_total;
    v_normalized_items := v_normalized_items || pg_catalog.jsonb_build_array(
      pg_catalog.jsonb_build_object(
        'product_id',v_product_id,
        'catalog_name',v_catalog_name,
        'base_price',v_base_price,
        'bacco_product_code',v_product_code,
        'product_name',v_product_name,
        'variant_label',v_variant_label,
        'quantity',v_quantity,
        'unit_price',v_unit_price,
        'line_total',v_line_total,
        'selected_options',v_normalized_options
      )
    );
  end loop;

  if nullif(p_order->>'total','') is null
     or pg_catalog.round((p_order->>'total')::numeric,2)<>v_total then
    raise exception 'order_total_changed' using errcode = '22023';
  end if;


  return jsonb_build_object('total',v_total,'items',v_normalized_items);
end;
$function$;
revoke all on function private.hw53_quote_dine_in(jsonb,jsonb) from public,anon,authenticated;

-- Read-only public catalog, explicitly limited to active categories and published products.
-- No manager overrides/rules, private audit or unpublished product data returned.
create function public.hw_catalog_v1_public_catalog()
returns jsonb language sql stable security definer set search_path=''
as $$
select jsonb_build_object(
 'revision',(select version from hw_catalog_candidate.revision where id=true),
 'categories',(select coalesce(jsonb_agg(jsonb_build_object(
  'id',c.id,'bacco_code',c.bacco_code,'name',c.name,'sort_order',c.sort_order,'active',c.active,
  'dine_in_allowed',c.dine_in_allowed,'takeaway_allowed',c.takeaway_allowed,'delivery_allowed',c.delivery_allowed,
  'text',case when t.category_id is not null then jsonb_build_object('name_it',t.name_it,'name_en',t.name_en,'subtitle_it',t.subtitle_it,'subtitle_en',t.subtitle_en,'description_it',t.description_it,'description_en',t.description_en) else null end
 ) order by c.sort_order,c.bacco_code),'[]'::jsonb) from public.categories c left join hw_catalog_candidate.category_text t on t.category_id=c.id where c.active),
 'products',(select coalesce(jsonb_agg(jsonb_build_object(
  'id',p.id,'bacco_code',p.bacco_code,'name',p.name,'display_name',p.display_name,'description',p.description,
  'display_description',p.display_description,'price',p.price,'display_price',p.display_price,
  'category_id',p.category_id,'bacco_group_code',p.bacco_group_code,'sort_order',p.sort_order,'available',p.available,
  'dine_in_override',p.dine_in_override,'takeaway_override',p.takeaway_override,'delivery_override',p.delivery_override,
  'text',case when t.product_id is not null then jsonb_build_object('name_it',t.name_it,'name_en',t.name_en,'subtitle_it',t.subtitle_it,'subtitle_en',t.subtitle_en,'description_it',t.description_it,'description_en',t.description_en,'allergens',t.allergens) else null end,
  'options',(select coalesce(jsonb_agg(jsonb_build_object('code',v.bacco_code,'label',v.label,'label_en',o.label_en,'price',v.price) order by v.bacco_code),'[]'::jsonb)
   from hw_catalog_candidate.effective_options(p.id) v left join hw_catalog_candidate.variant_override o on o.variant_code=v.bacco_code)
 ) order by p.sort_order,p.bacco_code),'[]'::jsonb) from public.products p join public.categories c on c.id=p.category_id and c.active left join hw_catalog_candidate.product_text t on t.product_id=p.id where p.available)
)
$$;
revoke all on function public.hw_catalog_v1_public_catalog() from public,anon,authenticated;
grant execute on function public.hw_catalog_v1_public_catalog() to anon,authenticated;



-- Reviewed source: candidate-category-routing.sql

CREATE OR REPLACE FUNCTION private.hw53_snapshot_department()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE o public.orders; category_code integer; dest text;
BEGIN
 SELECT * INTO o FROM public.orders WHERE id=NEW.order_id;
 IF o.order_type IS DISTINCT FROM 'dine_in' THEN RETURN NEW; END IF;
 IF o.status IS DISTINCT FROM 'received' OR NOT EXISTS(
  SELECT 1 FROM public.sala_session_orders so JOIN public.sala_table_sessions s ON s.id=so.session_id
  WHERE so.order_id=NEW.order_id AND s.closed_at IS NULL
 ) THEN RAISE EXCEPTION 'Routing requires new order in open table session' USING errcode='22023'; END IF;
 IF NEW.quick_kind IS NOT NULL THEN
  category_code:=CASE NEW.quick_kind WHEN 'shot' THEN 2000 WHEN 'drink' THEN 1950 WHEN 'beer' THEN 1600 END;
  dest:=private.hw53_department_for_group(category_code);
 ELSE
  SELECT c.bacco_code,coalesce(t.department,private.hw53_department_for_group(c.bacco_code))
  INTO category_code,dest
  FROM public.products p JOIN public.categories c ON c.id=p.category_id
  LEFT JOIN hw_catalog_candidate.category_text t ON t.category_id=c.id
  WHERE p.id=NEW.product_id;
 END IF;
 IF dest IS NULL THEN RAISE EXCEPTION 'Product department missing: review catalog' USING errcode='22023'; END IF;
 INSERT INTO private.hw53_item_departments(order_item_id,order_id,category_code,department)
 VALUES(NEW.id,NEW.order_id,category_code,dest);
 INSERT INTO private.hw53_department_progress(order_id,department) VALUES(NEW.order_id,dest)
 ON CONFLICT(order_id,department) DO NOTHING;
 RETURN NEW;
END $function$;
revoke all on function private.hw53_snapshot_department() from public,anon,authenticated,service_role;



-- Reviewed source: candidate-max-three-plus-additions.sql
CREATE OR REPLACE FUNCTION private.hw53_quote_dine_in(p_order jsonb, p_items jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare
  v_order_id uuid;
  v_order_code text;
  v_idempotency_key text;
  v_order_type text;
  v_item jsonb;
  v_option jsonb;
  v_product_code integer;
  v_product_id uuid;
  v_catalog_name text;
  v_product_group_code integer;
  v_product_name text;
  v_base_price numeric;
  v_quantity integer;
  v_variation_code integer;
  v_variation_label text;
  v_variation_price numeric;
  v_options_total numeric;
  v_unit_price numeric;
  v_line_total numeric;
  v_client_unit_price numeric;
  v_client_line_total numeric;
  v_selected_options jsonb;
  v_normalized_items jsonb := '[]'::jsonb;
  v_normalized_options jsonb;
  v_variant_labels text[];
  v_variant_label text;
  v_seen_codes integer[];
  v_total numeric := 0;
  v_mode_allowed boolean;
begin
  -- Lock catalog revision before quoting; manager mutations take this lock first.
  perform 1 from hw_catalog_candidate.revision where id=true for share;
  if pg_catalog.jsonb_typeof(p_order) is distinct from 'object' then
    raise exception 'invalid_order_payload' using errcode = '22023';
  end if;
  if pg_catalog.jsonb_typeof(p_items) is distinct from 'array'
     or pg_catalog.jsonb_array_length(p_items) < 1
     or pg_catalog.jsonb_array_length(p_items) > 50 then
    raise exception 'invalid_order_items' using errcode = '22023';
  end if;

  v_order_type := p_order->>'order_type';
  if v_order_type is distinct from 'dine_in' then
    raise exception 'service_not_enabled' using errcode='22023';
  end if;
  for v_item in
    select value from pg_catalog.jsonb_array_elements(p_items) as item(value)
  loop
    if pg_catalog.jsonb_typeof(v_item) is distinct from 'object' then
      raise exception 'invalid_order_item' using errcode = '22023';
    end if;

    v_product_code := nullif(v_item->>'bacco_product_code', '')::integer;
    if v_product_code is null then
      raise exception 'product_code_required' using errcode = '22023';
    end if;

    if v_product_code in (9054,2215,2216,2217) then raise exception 'wings_size_mapping_unverified' using errcode='22023';end if;
    select
      p.id, p.name, p.bacco_group_code,
      coalesce(nullif(p.display_name, ''), p.name),
      coalesce(p.display_price, p.price),
      case v_order_type
        when 'dine_in' then coalesce(p.dine_in_override, c.dine_in_allowed)
        when 'takeaway' then coalesce(p.takeaway_override, c.takeaway_allowed)
        when 'delivery' then coalesce(p.delivery_override, c.delivery_allowed)
        else false
      end
    into v_product_id, v_catalog_name, v_product_group_code, v_product_name, v_base_price, v_mode_allowed
    from public.products p
    join public.categories c on c.id=p.category_id
    where p.bacco_code=v_product_code
      and p.available=true
      and c.active=true
    for share of p,c;

    if not found then
      raise exception 'product_not_published_or_found' using errcode = '22023';
    end if;
    if not coalesce(v_mode_allowed,false) then
      raise exception 'product_not_available_for_selected_mode: %', v_product_name using errcode = '22023';
    end if;

    v_quantity := nullif(v_item->>'quantity','')::integer;
    if v_quantity is null or v_quantity < 1 or v_quantity > 99 then
      raise exception 'invalid_order_item_quantity' using errcode = '22023';
    end if;

    v_selected_options := coalesce(v_item->'selected_options','[]'::jsonb);
    if pg_catalog.jsonb_typeof(v_selected_options) is distinct from 'array'
       or pg_catalog.jsonb_array_length(v_selected_options) > 20 then
      raise exception 'invalid_selected_options' using errcode = '22023';
    end if;

    v_options_total := 0;
    v_normalized_options := '[]'::jsonb;
    v_variant_labels := array[]::text[];
    v_seen_codes := array[]::integer[];

    for v_option in
      select value from pg_catalog.jsonb_array_elements(v_selected_options) as opt(value)
    loop
      v_variation_code := nullif(v_option->>'bacco_code','')::integer;
      if v_variation_code is null or v_variation_code = any(v_seen_codes) then
        raise exception 'invalid_or_duplicate_variation' using errcode = '22023';
      end if;

      select opt.label,opt.price into v_variation_label,v_variation_price
      from private.hw53_allowed_options(v_product_code,v_product_group_code) opt
      join public.variations v on v.bacco_code=opt.bacco_code
      where opt.bacco_code=v_variation_code for share of v;

      if not found then
        raise exception 'variation_not_available_for_product: %', v_variation_code using errcode = '22023';
      end if;

      v_seen_codes := pg_catalog.array_append(v_seen_codes,v_variation_code);
      v_options_total := v_options_total + v_variation_price;
      v_variant_labels := pg_catalog.array_append(v_variant_labels,v_variation_label);
      v_normalized_options := v_normalized_options || pg_catalog.jsonb_build_array(
        pg_catalog.jsonb_build_object('bacco_code',v_variation_code,'label',v_variation_label,'price',v_variation_price)
      );
    end loop;

    -- Per item: count only authoritative Italian labels beginning with +, irrespective of price.
    if (select count(*) from pg_catalog.unnest(v_variant_labels) as labels(label) where label ~ '^[[:space:]]*[+]') > 3 then
      raise exception 'maximum_three_plus_additions: %', v_product_name using errcode='22023';
    end if;

    if v_base_price+v_options_total<0 then raise exception 'negative_item_price' using errcode='22023';end if;
    v_unit_price := pg_catalog.round(v_base_price+v_options_total,2);
    v_line_total := pg_catalog.round(v_unit_price*v_quantity,2);
    v_client_unit_price := nullif(v_item->>'unit_price','')::numeric;
    v_client_line_total := nullif(v_item->>'line_total','')::numeric;

    if v_client_unit_price is null or pg_catalog.round(v_client_unit_price,2)<>v_unit_price
       or v_client_line_total is null or pg_catalog.round(v_client_line_total,2)<>v_line_total then
      raise exception 'order_item_price_changed: %', v_product_name using errcode = '22023';
    end if;

    v_variant_label := nullif(pg_catalog.array_to_string(v_variant_labels,' · '),'');
    v_total := v_total+v_line_total;
    v_normalized_items := v_normalized_items || pg_catalog.jsonb_build_array(
      pg_catalog.jsonb_build_object(
        'product_id',v_product_id,
        'catalog_name',v_catalog_name,
        'base_price',v_base_price,
        'bacco_product_code',v_product_code,
        'product_name',v_product_name,
        'variant_label',v_variant_label,
        'quantity',v_quantity,
        'unit_price',v_unit_price,
        'line_total',v_line_total,
        'selected_options',v_normalized_options
      )
    );
  end loop;

  if nullif(p_order->>'total','') is null
     or pg_catalog.round((p_order->>'total')::numeric,2)<>v_total then
    raise exception 'order_total_changed' using errcode = '22023';
  end if;


  return jsonb_build_object('total',v_total,'items',v_normalized_items);
end;
$function$
;

-- Preserve the existing GOLD service_role execute grant on the staff variation reader.
GRANT EXECUTE ON FUNCTION public.get_staff_product_variations(uuid) TO service_role;
CREATE TEMP TABLE hw_release_options_after ON COMMIT DROP AS
SELECT p.id AS product_id,p.bacco_code AS product_code,v.bacco_code AS variation_code,v.label,v.price
FROM public.products p CROSS JOIN LATERAL private.hw53_allowed_options(p.bacco_code,p.bacco_group_code) v;
CREATE TEMP TABLE hw_release_rows_after ON COMMIT DROP AS
SELECT 'products'::text AS name,count(*) AS rows,md5(coalesce(jsonb_agg(to_jsonb(t) ORDER BY t.id)::text,'')) AS fingerprint FROM public.products t
UNION ALL SELECT 'categories',count(*),md5(coalesce(jsonb_agg(to_jsonb(t) ORDER BY t.id)::text,'')) FROM public.categories t
UNION ALL SELECT 'variations',count(*),md5(coalesce(jsonb_agg(to_jsonb(t) ORDER BY t.id)::text,'')) FROM public.variations t
UNION ALL SELECT 'orders',count(*),md5(coalesce(jsonb_agg(to_jsonb(t) ORDER BY t.id)::text,'')) FROM public.orders t
UNION ALL SELECT 'order_items',count(*),md5(coalesce(jsonb_agg(to_jsonb(t) ORDER BY t.id)::text,'')) FROM public.order_items t
UNION ALL SELECT 'payments',count(*),md5(coalesce(jsonb_agg(to_jsonb(t) ORDER BY t.id)::text,'')) FROM public.sala_payments t
UNION ALL SELECT 'sessions',count(*),md5(coalesce(jsonb_agg(to_jsonb(t) ORDER BY t.id)::text,'')) FROM public.sala_table_sessions t;
DO $verify$
BEGIN
 IF EXISTS ((SELECT * FROM hw_release_options_before EXCEPT ALL SELECT * FROM hw_release_options_after) UNION ALL (SELECT * FROM hw_release_options_after EXCEPT ALL SELECT * FROM hw_release_options_before)) THEN
  RAISE EXCEPTION 'GOLD option parity failed';
 END IF;
 IF EXISTS ((SELECT * FROM hw_release_rows_before EXCEPT ALL SELECT * FROM hw_release_rows_after) UNION ALL (SELECT * FROM hw_release_rows_after EXCEPT ALL SELECT * FROM hw_release_rows_before)) THEN
  RAISE EXCEPTION 'Existing rows changed';
 END IF;
 IF (SELECT version FROM hw_catalog_candidate.revision WHERE id=true)<>0 OR EXISTS(SELECT 1 FROM hw_catalog_candidate.audit) THEN
  RAISE EXCEPTION 'Overlay is not empty';
 END IF;
 IF has_function_privilege('anon','public.hw_catalog_v1_manager_apply(text,jsonb,bigint)','execute')
 OR has_function_privilege('anon','public.hw_catalog_v1_manager_snapshot()','execute')
 OR has_function_privilege('anon','public.hw_catalog_v1_variant_save(text,jsonb,jsonb,bigint)','execute')
 OR NOT has_function_privilege('anon','public.hw_catalog_v1_public_catalog()','execute') THEN
  RAISE EXCEPTION 'Privilege mismatch';
 END IF;
END
$verify$;

COMMIT;
