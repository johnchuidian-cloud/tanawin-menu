-- 036: the menu becomes admin-only, except the Available checkbox.
--
-- APPLIED 2026-12-18 by the project owner in the SQL editor (the management
-- token was 401). Checked from outside with the anon key: set_item_available()
-- answers anon with 42501, i.e. it exists and the by-name revoke held.
--
-- WHY
-- Since db/001 the write policies on menu_items — and since db/005 the ones
-- on categories — have been `to authenticated` with `using (true)`. Any
-- signed-in staff account could rename a dish, reprice it or delete it by
-- calling the API directly, whatever the dashboard chose to show. The screen
-- was the only gate, and a screen is not a gate.
--
-- John and Lexi asked (2026-12-18) for editing to be the owner's job, with
-- ONE exception: regular staff keep the Available checkbox, so a dish that
-- runs out mid-service can be hidden and brought back without finding an
-- admin.
--
-- HOW THE ONE EXCEPTION WORKS
-- RLS cannot restrict an UPDATE to a single column, and a column-level grant
-- would bind admins too, since they are also `authenticated`. So the table
-- goes admin-only and availability moves to a security-definer RPC that can
-- change nothing else. A staff member calling PostgREST directly gets 42501
-- on menu_items, and set_item_available() will only ever write one boolean.
--
-- Safe to run twice.

-- ── menu_items: admin-only writes ───────────────────────────────────
drop policy if exists "staff insert items" on public.menu_items;
drop policy if exists "staff update items" on public.menu_items;
drop policy if exists "staff delete items" on public.menu_items;
drop policy if exists "admin insert items" on public.menu_items;
drop policy if exists "admin update items" on public.menu_items;
drop policy if exists "admin delete items" on public.menu_items;

create policy "admin insert items" on public.menu_items
  for insert to authenticated
  with check (exists (select 1 from public.staff s
                      where s.auth_uid = auth.uid()
                        and s.role = 'admin' and s.is_active));
create policy "admin update items" on public.menu_items
  for update to authenticated
  using (exists (select 1 from public.staff s
                 where s.auth_uid = auth.uid()
                   and s.role = 'admin' and s.is_active));
create policy "admin delete items" on public.menu_items
  for delete to authenticated
  using (exists (select 1 from public.staff s
                 where s.auth_uid = auth.uid()
                   and s.role = 'admin' and s.is_active));

-- Read policies are deliberately untouched: guests still read available
-- items, staff still read all of them (they need the list to work a shift).

-- ── categories: admin-only writes ───────────────────────────────────
drop policy if exists "staff insert categories" on public.categories;
drop policy if exists "staff update categories" on public.categories;
drop policy if exists "staff delete categories" on public.categories;
drop policy if exists "admin insert categories" on public.categories;
drop policy if exists "admin update categories" on public.categories;
drop policy if exists "admin delete categories" on public.categories;

create policy "admin insert categories" on public.categories
  for insert to authenticated
  with check (exists (select 1 from public.staff s
                      where s.auth_uid = auth.uid()
                        and s.role = 'admin' and s.is_active));
create policy "admin update categories" on public.categories
  for update to authenticated
  using (exists (select 1 from public.staff s
                 where s.auth_uid = auth.uid()
                   and s.role = 'admin' and s.is_active));
create policy "admin delete categories" on public.categories
  for delete to authenticated
  using (exists (select 1 from public.staff s
                 where s.auth_uid = auth.uid()
                   and s.role = 'admin' and s.is_active));

-- ── dish photos: admin-only writes ──────────────────────────────────
-- menu-images stays publicly READABLE (guest dish photos, and the payment QR
-- is served from it as a public asset). Only writing becomes admin-only.
-- Replacing the payment QR already lives behind the admin-only Settings tab,
-- so nothing a regular staff member can reach needs to write here.
drop policy if exists "staff write menu images" on storage.objects;
drop policy if exists "staff update menu images" on storage.objects;
drop policy if exists "staff delete menu images" on storage.objects;
drop policy if exists "admin write menu images" on storage.objects;
drop policy if exists "admin update menu images" on storage.objects;
drop policy if exists "admin delete menu images" on storage.objects;

create policy "admin write menu images" on storage.objects
  for insert to authenticated
  with check (bucket_id = 'menu-images'
              and exists (select 1 from public.staff s
                          where s.auth_uid = auth.uid()
                            and s.role = 'admin' and s.is_active));
create policy "admin update menu images" on storage.objects
  for update to authenticated
  using (bucket_id = 'menu-images'
         and exists (select 1 from public.staff s
                     where s.auth_uid = auth.uid()
                       and s.role = 'admin' and s.is_active));
create policy "admin delete menu images" on storage.objects
  for delete to authenticated
  using (bucket_id = 'menu-images'
         and exists (select 1 from public.staff s
                     where s.auth_uid = auth.uid()
                       and s.role = 'admin' and s.is_active));

-- ── the one staff write path: availability ──────────────────────────
-- Takes an id and a boolean and writes exactly one column. There is no
-- parameter through which a name, a price or a category could travel.
create or replace function public.set_item_available(p_id uuid, p_available boolean)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
begin
  -- The gate lives in the body as well as in the grant, so an accidental
  -- grant to anon in some later migration does not hand out the function.
  if not exists (select 1 from staff
                 where auth_uid = auth.uid() and is_active) then
    raise exception 'not authorised';
  end if;
  if p_id is null or p_available is null then
    raise exception 'which item, and available or not?';
  end if;

  update menu_items set is_available = p_available where id = p_id;
  if not found then
    raise exception 'no such menu item';
  end if;

  return jsonb_build_object('id', p_id, 'is_available', p_available);
end;
$$;

-- Supabase grants EXECUTE to anon, authenticated and service_role BY NAME at
-- creation, and CREATE OR REPLACE re-applies them, so the revoke has to name
-- anon and has to be repeated by any migration that replaces this function.
-- `from public` alone would leave the named grants standing.
revoke all on function public.set_item_available(uuid, boolean) from public;
revoke all on function public.set_item_available(uuid, boolean) from anon;
grant execute on function public.set_item_available(uuid, boolean) to authenticated;

-- ── check it ────────────────────────────────────────────────────────
-- Expect false for anon, true for authenticated:
--   select has_function_privilege('anon', 'public.set_item_available(uuid, boolean)', 'execute');
--   select has_function_privilege('authenticated', 'public.set_item_available(uuid, boolean)', 'execute');
-- Expect only the admin write policies plus the two read policies:
--   select policyname from pg_policies where tablename = 'menu_items';
--   select policyname from pg_policies where tablename = 'categories';
