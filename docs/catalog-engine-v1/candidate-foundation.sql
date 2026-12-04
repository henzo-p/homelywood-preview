-- CANDIDATE ONLY. Not an automatic Supabase migration.
-- Execute only on an isolated database after checking its project reference.
-- No existing table, price, order, function or policy is replaced in this phase.
begin;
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
commit;
