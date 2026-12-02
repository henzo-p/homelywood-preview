create table public.sala_session_orders(order_id uuid primary key references public.orders(id),session_id uuid not null references public.sala_table_sessions(id));
create table public.sala_item_assignments(order_item_id uuid primary key references public.order_items(id),session_id uuid not null references public.sala_table_sessions(id),person_number integer not null check(person_number between 0 and 60),assigned_by uuid not null references public.profiles(id),assigned_at timestamptz not null default now());
alter table public.sala_session_orders enable row level security;
alter table public.sala_item_assignments enable row level security;
revoke all on public.sala_session_orders,public.sala_item_assignments from public,anon,authenticated;
grant select on public.sala_session_orders,public.sala_item_assignments to authenticated;
create policy sala_session_orders_read on public.sala_session_orders for select to authenticated using(public.staff_has_operation_access('waiter','view_tables'));
create policy sala_item_assignments_read on public.sala_item_assignments for select to authenticated using(public.staff_has_operation_access('waiter','view_tables'));
CREATE OR REPLACE FUNCTION private.sala_send_assigned_order(p_session_id uuid, p_revision bigint, p_items jsonb, p_notes text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  s public.sala_table_sessions;
  p_table_number text;
  v_person integer;
  v_item_id uuid;
  v_user uuid := (select auth.uid());
  v_order_id uuid;
  v_item jsonb;
  v_option jsonb;
  v_product public.products%rowtype;
  v_variant public.variations%rowtype;
  v_total numeric(12,2) := 0;
  v_qty integer;
  v_line numeric(12,2);
  v_extra numeric(12,2);
  v_unit numeric(12,2);
  v_options jsonb;
  v_code integer;
begin
  if v_user is null then raise exception 'Authentication required' using errcode='42501'; end if;
  if not exists (
    select 1 from public.profiles p
    where p.id=v_user and p.active=true and p.role in ('waiter','cashier','manager')
  ) and not public.is_homelywood_manager() then
    raise exception 'Sala authorization required' using errcode='42501';
  end if;
  if not public.staff_has_operation_access('waiter','view_tables') or not public.staff_has_operation_access('waiter','create_order') then raise exception 'Sala operation denied' using errcode='42501';end if;
  select * into s from public.sala_table_sessions where id=p_session_id and closed_at is null for update;
  if s.id is null or s.revision<>p_revision then raise exception 'Session changed' using errcode='40001';end if;
  p_table_number:=s.table_number;
  if nullif(trim(p_table_number),'') is null or length(trim(p_table_number)) > 20 then
    raise exception 'Invalid table number' using errcode='22023';
  end if;
  if p_items is null or jsonb_typeof(p_items) <> 'array'
     or jsonb_array_length(p_items)=0 or jsonb_array_length(p_items)>50 then
    raise exception 'Order must contain between 1 and 50 items' using errcode='22023';
  end if;

  for v_item in select value from jsonb_array_elements(p_items) loop
    v_person:=coalesce((v_item->>'person_id')::integer,0);
    if v_person<0 or v_person>s.covers then raise exception 'Invalid person';end if;
    v_qty := coalesce((v_item->>'quantity')::integer,0);
    if v_qty < 1 or v_qty > 99 then raise exception 'Invalid item quantity' using errcode='22023'; end if;
    select p.* into v_product
    from public.products p
    join public.categories c on c.id=p.category_id and c.active=true
    where p.id=(v_item->>'product_id')::uuid and p.available=true
    for share of p;
    if not found then raise exception 'Product unavailable or not found' using errcode='22023'; end if;

    if coalesce(v_item->'selected_options','[]'::jsonb) <> '[]'::jsonb
       and jsonb_typeof(v_item->'selected_options') <> 'array' then
      raise exception 'Invalid selected options' using errcode='22023';
    end if;
    if jsonb_array_length(coalesce(v_item->'selected_options','[]'::jsonb)) > 20 then
      raise exception 'Too many selected options' using errcode='22023';
    end if;
    if exists (
      select 1
      from jsonb_array_elements(coalesce(v_item->'selected_options','[]'::jsonb)) x
      group by x->>'bacco_code'
      having count(*) > 1
    ) then
      raise exception 'Duplicate selected option' using errcode='22023';
    end if;

    v_extra := 0;
    for v_option in select value from jsonb_array_elements(coalesce(v_item->'selected_options','[]'::jsonb)) loop
      v_code := (v_option->>'bacco_code')::integer;
      select v.* into v_variant
      from public.variations v
      where v.bacco_code=v_code
        and v.bacco_code not in (3506,3508)
        and (
          exists (select 1 from public.bacco_product_variations pv
                  where pv.product_code=v_product.bacco_code and pv.variation_code=v.bacco_code)
          or (
            v_product.bacco_group_code in (2200,2500,2800)
            and exists (select 1 from public.bacco_group_variations gv
                        where gv.group_code=v_product.bacco_group_code and gv.variation_code=v.bacco_code)
          )
          or (
            v.bacco_code=3521
            and v_product.bacco_code in (2301,2317,2307,2308,9071,2315,9072,2314,9073,2328)
          )
        );
      if not found then raise exception 'Selected option % is not allowed for product %',v_code,v_product.bacco_code using errcode='22023'; end if;
      v_extra := v_extra + v_variant.price;
    end loop;
    v_unit := round(v_product.price + v_extra,2);
    if v_unit < 0 then raise exception 'Selected options produce a negative item price' using errcode='22023'; end if;
    v_total := v_total + round(v_unit * v_qty,2);
  end loop;

  insert into public.orders(order_type,table_number,notes,status,payment_status,subtotal,cover_charge,total,assigned_waiter)
  values('dine_in',trim(p_table_number),nullif(trim(p_notes),''),'received','unpaid',v_total,0,v_total,v_user)
  returning id into v_order_id;
  insert into public.sala_session_orders(order_id,session_id) values(v_order_id,s.id);

  for v_item in select value from jsonb_array_elements(p_items) loop
    select * into v_product from public.products where id=(v_item->>'product_id')::uuid and available=true;
    v_qty := (v_item->>'quantity')::integer;
    v_extra := 0;
    v_options := '[]'::jsonb;
    for v_option in select value from jsonb_array_elements(coalesce(v_item->'selected_options','[]'::jsonb)) loop
      v_code := (v_option->>'bacco_code')::integer;
      select * into v_variant from public.variations where bacco_code=v_code;
      v_extra := v_extra + v_variant.price;
      v_options := v_options || jsonb_build_array(jsonb_build_object(
        'bacco_code',v_variant.bacco_code,
        'label',coalesce(nullif(v_variant.description1,''),nullif(v_variant.description2,''),'Opzione '||v_variant.bacco_code::text),
        'price',v_variant.price
      ));
    end loop;
    v_unit := round(v_product.price + v_extra,2);
    v_line := round(v_unit * v_qty,2);
    insert into public.order_items(order_id,product_id,product_name,quantity,unit_price,selected_options,notes,line_total)
    values(v_order_id,v_product.id,v_product.name,v_qty,v_product.price,v_options,
           nullif(trim(v_item->>'notes'),''),v_line) returning id into v_item_id;
    insert into public.sala_item_assignments(order_item_id,session_id,person_number,assigned_by) values(v_item_id,s.id,coalesce((v_item->>'person_id')::integer,0),v_user);
  end loop;

  insert into public.order_events(order_id,actor_id,event_type,details)
  values(v_order_id,v_user,'sent_to_kitchen',
         jsonb_build_object('table_number',trim(p_table_number),'total',v_total,'items_count',jsonb_array_length(p_items)));
  return v_order_id;
end;
$function$;

revoke all on function private.sala_send_assigned_order(uuid,bigint,jsonb,text) from public,anon,authenticated;
grant execute on function private.sala_send_assigned_order(uuid,bigint,jsonb,text) to authenticated;
create function public.sala_send_assigned_order(p_session_id uuid,p_revision bigint,p_items jsonb,p_notes text default null) returns uuid language sql security invoker set search_path='' as $$select private.sala_send_assigned_order(p_session_id,p_revision,p_items,p_notes)$$;
revoke all on function public.sala_send_assigned_order(uuid,bigint,jsonb,text) from public,anon,authenticated;
grant execute on function public.sala_send_assigned_order(uuid,bigint,jsonb,text) to authenticated;