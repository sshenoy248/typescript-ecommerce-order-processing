-- 0001_init.sql
-- Schema, RLS, RPCs, and pg_cron schedule for auto-advance

-- Extensions
create extension if not exists pgcrypto;
create extension if not exists pg_stat_statements;
create extension if not exists pg_cron;

-- 1) Enum
do $$ begin
  if not exists (select 1 from pg_type where typname = 'order_status') then
    create type order_status as enum ('PENDING','PROCESSING','SHIPPED','DELIVERED','CANCELED');
  end if;
end $$;

-- 2) Tables
create table if not exists public.orders (
  id bigserial primary key,
  customer_id uuid not null,
  status order_status not null default 'PENDING',
  total_amount_cents bigint not null default 0,
  currency char(3) not null default 'USD',
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  canceled_at timestamptz,
  idempotency_key text unique
);

create table if not exists public.order_items (
  id bigserial primary key,
  order_id bigint not null references public.orders(id) on delete cascade,
  product_id bigint not null,
  sku text not null,
  unit_price_cents bigint not null check (unit_price_cents >= 0),
  quantity integer not null check (quantity > 0),
  line_total_cents bigint not null
);

create table if not exists public.order_status_history (
  id bigserial primary key,
  order_id bigint not null references public.orders(id) on delete cascade,
  from_status order_status,
  to_status order_status not null,
  reason text,
  changed_at timestamptz not null default now()
);

-- 3) updated_at trigger
create or replace function public.set_updated_at() returns trigger as $$
begin
  new.updated_at := now();
  return new;
end $$ language plpgsql;

drop trigger if exists orders_set_updated_at on public.orders;
create trigger orders_set_updated_at before update on public.orders
for each row execute function public.set_updated_at();

-- 4) RLS
alter table public.orders enable row level security;
alter table public.order_items enable row level security;
alter table public.order_status_history enable row level security;

-- Policies
drop policy if exists orders_owner_select on public.orders;
create policy "orders_owner_select" on public.orders
for select using (customer_id = auth.uid());

drop policy if exists orders_owner_insert on public.orders;
create policy "orders_owner_insert" on public.orders
for insert with check (customer_id = auth.uid());

drop policy if exists orders_owner_update on public.orders;
create policy "orders_owner_update" on public.orders
for update using (customer_id = auth.uid()) with check (customer_id = auth.uid());

drop policy if exists items_owner_select on public.order_items;
create policy "items_owner_select" on public.order_items
for select using (
  exists (select 1 from public.orders o where o.id = order_items.order_id and o.customer_id = auth.uid())
);

drop policy if exists items_owner_insert on public.order_items;
create policy "items_owner_insert" on public.order_items
for insert with check (
  exists (select 1 from public.orders o where o.id = order_items.order_id and o.customer_id = auth.uid())
);

drop policy if exists items_owner_update on public.order_items;
create policy "items_owner_update" on public.order_items
for update using (
  exists (select 1 from public.orders o where o.id = order_items.order_id and o.customer_id = auth.uid())
) with check (
  exists (select 1 from public.orders o where o.id = order_items.order_id and o.customer_id = auth.uid())
);

drop policy if exists history_owner_select on public.order_status_history;
create policy "history_owner_select" on public.order_status_history
for select using (
  exists (select 1 from public.orders o where o.id = order_status_history.order_id and o.customer_id = auth.uid())
);

-- 5) RPCs
-- a) Create order with idempotency and history
create or replace function public.create_order(
  p_currency char(3),
  p_idempotency_key text,
  p_items jsonb
) returns public.orders
language plpgsql
security definer
as $$
declare
  v_order public.orders;
begin
  if p_idempotency_key is not null then
    select * into v_order from public.orders
     where idempotency_key = p_idempotency_key and customer_id = auth.uid();
    if found then return v_order; end if;
  end if;

  insert into public.orders (customer_id, currency, status, idempotency_key)
  values (auth.uid(), p_currency, 'PENDING', p_idempotency_key)
  returning * into v_order;

  insert into public.order_items (order_id, product_id, sku, unit_price_cents, quantity, line_total_cents)
  select v_order.id,
         (x->>'product_id')::bigint,
         x->>'sku',
         (x->>'unit_price_cents')::bigint,
         (x->>'quantity')::int,
         ((x->>'unit_price_cents')::bigint * (x->>'quantity')::int)
  from jsonb_array_elements(p_items) as x;

  update public.orders o
     set total_amount_cents = coalesce((select sum(line_total_cents) from public.order_items where order_id = v_order.id),0)
   where o.id = v_order.id
   returning * into v_order;

  insert into public.order_status_history(order_id, from_status, to_status, reason)
  values (v_order.id, null, 'PENDING', 'created');

  return v_order;
end $$;

-- b) Update status with validation
create or replace function public.update_order_status(
  p_order_id bigint,
  p_to_status public.order_status
) returns public.orders
language plpgsql
security definer
as $$
declare
  v_order public.orders;
  v_from public.order_status;
begin
  select * into v_order from public.orders
   where id = p_order_id and customer_id = auth.uid()
   for update;
  if not found then
    raise exception 'ORDER_NOT_FOUND' using errcode = 'P0002';
  end if;

  v_from := v_order.status;

  if v_from = 'PENDING' and p_to_status in ('PROCESSING','CANCELED') then
    -- ok
  elsif v_from = 'PROCESSING' and p_to_status = 'SHIPPED' then
    -- ok
  elsif v_from = 'SHIPPED' and p_to_status = 'DELIVERED' then
    -- ok
  else
    raise exception 'INVALID_TRANSITION from % to %', v_from, p_to_status using errcode = '23514';
  end if;

  update public.orders
     set status = p_to_status,
         canceled_at = case when p_to_status='CANCELED' then now() else canceled_at end
   where id = p_order_id
   returning * into v_order;

  insert into public.order_status_history(order_id, from_status, to_status, reason)
  values (p_order_id, v_from, p_to_status, 'manual/update');

  return v_order;
end $$;

-- c) Cancel convenience
create or replace function public.cancel_order(p_order_id bigint)
returns public.orders
language plpgsql
security definer
as $$
declare v_order public.orders;
begin
  select * into v_order from public.orders where id = p_order_id and customer_id = auth.uid() for update;
  if not found then raise exception 'ORDER_NOT_FOUND' using errcode='P0002'; end if;
  if v_order.status <> 'PENDING' then
    raise exception 'CANNOT_CANCEL_NON_PENDING' using errcode='23514';
  end if;
  return public.update_order_status(p_order_id, 'CANCELED');
end $$;

-- d) Bulk auto-advance (privileged)
create or replace function public.advance_pending_orders()
returns table(order_id bigint)
language plpgsql
security definer
as $$
begin
  return query
  with moved as (
    update public.orders
       set status = 'PROCESSING'
     where status = 'PENDING'
     returning id
  )
  insert into public.order_status_history(order_id, from_status, to_status, reason)
  select id, 'PENDING','PROCESSING','cron auto-advance' from moved
  returning order_id;
end $$;

-- Permissions: restrict cron rpc to service role only
revoke all on function public.advance_pending_orders() from anon, authenticated;
grant execute on function public.advance_pending_orders() to service_role;

-- 6) pg_cron schedule (every 5 minutes)
select cron.schedule(
  'advance-pending-every-5m',
  '*/5 * * * *',
  $$ select public.advance_pending_orders(); $$
);
