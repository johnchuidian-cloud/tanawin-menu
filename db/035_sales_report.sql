-- Sales stats for a date range: what sold, how often, and (owner only) for
-- how much. Read-only — creates one function, changes no table.
--
-- Who sees what:
--   * any ACTIVE staff member: quantities and order counts per item
--   * the owner (staff.is_prime): also the money — gross, discounts, net and
--     each item's revenue
-- Money is NULLed here in SQL for everyone else, not hidden in the page: a
-- page-side hide leaves the figures in the network tab. Same line as
-- orders_months() (db/032).
--
-- Counted the same way as the monthly archive: cancelled orders are not
-- sales. Dates are Manila days, both ends inclusive.
--
-- Item revenue is the sum of its order lines, BEFORE the Senior/PWD
-- discount, because that discount is taken off a whole order, not a dish.
-- The totals show the discount separately, so gross - discounts = net
-- matches the archive.

create or replace function public.sales_report(p_from date, p_to date)
returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  v_staff boolean := false;
  v_owner boolean := false;
  v_start timestamptz;
  v_end   timestamptz;
  v_totals jsonb;
  v_items  jsonb;
  v_lines  jsonb;
begin
  -- The gate lives in the body too, so a stray grant can't hand this out.
  select true, coalesce(s.is_prime, false)
    into v_staff, v_owner
    from public.staff s
   where s.auth_uid = auth.uid() and s.is_active;
  if not coalesce(v_staff, false) then
    raise exception 'Only signed-in staff can see sales.' using errcode = '42501';
  end if;

  -- Refuse bad ranges with a sentence, not a Postgres error code.
  if p_from is null or p_to is null then
    raise exception 'Choose both dates.' using errcode = '22023';
  end if;
  if p_to < p_from then
    raise exception 'The end date is before the start date.' using errcode = '22023';
  end if;
  if p_to - p_from > 366 then
    raise exception 'Choose a range of one year or less.' using errcode = '22023';
  end if;

  -- Manila midnight at the start of p_from, up to Manila midnight after p_to.
  v_start := p_from::timestamp at time zone 'Asia/Manila';
  v_end   := (p_to + 1)::timestamp at time zone 'Asia/Manila';

  select jsonb_build_object(
           'orders',    count(o.id) filter (where o.status <> 'cancelled'),
           'cancelled', count(o.id) filter (where o.status = 'cancelled'),
           'gross',     case when v_owner then coalesce(sum(o.total)
                          filter (where o.status <> 'cancelled'), 0) end,
           'discounts', case when v_owner then coalesce(sum(coalesce(o.discount_amount, 0))
                          filter (where o.status <> 'cancelled'), 0) end,
           'net',       case when v_owner then coalesce(sum(o.total - coalesce(o.discount_amount, 0))
                          filter (where o.status <> 'cancelled'), 0) end)
    into v_totals
    from public.orders o
   where o.created_at >= v_start and o.created_at < v_end;

  -- Per dish. A dish whose menu row was deleted is still counted, under the
  -- name it had when ordered. "orders" counts each order once even if it had
  -- two sizes of the same dish.
  select coalesce(jsonb_agg(to_jsonb(x) order by x.qty desc, x.name), '[]'::jsonb)
    into v_items
    from (
      select i.menu_item_id,
             max(i.item_name)              as name,
             sum(i.qty)::int               as qty,
             count(distinct i.order_id)::int as orders,
             case when v_owner then sum(i.line_total) end as revenue
        from public.order_items i
        join public.orders o on o.id = i.order_id
       where o.status <> 'cancelled'
         and o.created_at >= v_start and o.created_at < v_end
       group by i.menu_item_id,
                case when i.menu_item_id is null then i.item_name end
    ) x;

  -- Per size (the order line's name, e.g. "Bulalo ng Bataan (for 6)").
  select coalesce(jsonb_agg(to_jsonb(y) order by y.qty desc), '[]'::jsonb)
    into v_lines
    from (
      select i.menu_item_id,
             i.item_name,
             sum(i.qty)::int as qty,
             case when v_owner then sum(i.line_total) end as revenue
        from public.order_items i
        join public.orders o on o.id = i.order_id
       where o.status <> 'cancelled'
         and o.created_at >= v_start and o.created_at < v_end
       group by i.menu_item_id, i.item_name
    ) y;

  return jsonb_build_object(
    'owner',  v_owner,
    'totals', v_totals,
    'items',  v_items,
    'lines',  v_lines);
end;
$$;

-- Revoking from PUBLIC does NOT stop anon on Supabase: EXECUTE is granted to
-- anon by name at creation, and CREATE OR REPLACE re-applies it. Revoke by
-- name, every time this file runs.
revoke all on function public.sales_report(date, date) from public;
revoke all on function public.sales_report(date, date) from anon;
grant execute on function public.sales_report(date, date) to authenticated;
