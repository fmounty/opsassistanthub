-- Ops Assistant Hub – security upgrade.
-- Run once in Supabase: SQL Editor → New query → paste all of this → Run.
-- Safe to run again. Keeps all existing data and PINs.
--
-- What it does:
--   * The web page can no longer read or write the table directly.
--   * Everything goes through the functions below, which check the person's login every time.
--   * PIN checks happen inside the database; PIN hashes are never sent to the browser.
--   * 5 wrong PINs locks that username for 5 minutes.
--   * Checklist ticks are private to each person. Managers edit guides, checklists and the team list.
--   * Removing a team member deletes their checklist history too.
--   * Shift records older than 12 months are cleared automatically.

create extension if not exists pgcrypto with schema extensions;

-- 1. Lock the main table -------------------------------------------------------
alter table public.docs enable row level security;
drop policy if exists "hub read"  on public.docs;
drop policy if exists "hub write" on public.docs;
revoke all on public.docs from anon, authenticated;
do $$ begin
  alter publication supabase_realtime drop table public.docs;
exception when others then null; end $$;

-- 2. Sessions and login attempts (private) -------------------------------------
create table if not exists public.hub_sessions (
  token_hash text primary key,
  member_id  text not null,
  expires    timestamptz not null
);
create table if not exists public.hub_login_attempts (
  username     text primary key,
  fails        int not null default 0,
  locked_until timestamptz
);
alter table public.hub_sessions enable row level security;
alter table public.hub_login_attempts enable row level security;
revoke all on public.hub_sessions, public.hub_login_attempts from anon, authenticated;

-- 3. Helpers (not callable from the web page) ----------------------------------
create or replace function public._hub_hash(t text) returns text
language sql immutable set search_path = public, extensions as $$
  select encode(extensions.digest(coalesce(t, ''), 'sha256'), 'hex')
$$;

create or replace function public._hub_parent(p text) returns text
language sql immutable as $$ select regexp_replace(p, '/[^/]+$', '') $$;

create or replace function public._hub_valid_doc(p text) returns boolean
language sql immutable as $$
  select p ~ '^[A-Za-z0-9_.~:@+-]+(/[A-Za-z0-9_.~:@+-]+)*$'
     and array_length(string_to_array(p, '/'), 1) % 2 = 0
     and length(p) <= 1000
$$;

-- Who is calling? Raises not_signed_in if the session is missing or expired.
create or replace function public._hub_me(p_token text, out member_id text, out is_mgr boolean)
language plpgsql security definer set search_path = public, extensions as $$
declare s public.hub_sessions%rowtype; r jsonb;
begin
  select * into s from public.hub_sessions
   where token_hash = public._hub_hash(p_token) and expires > now();
  if not found then raise exception 'not_signed_in'; end if;
  select data into r from public.docs where path = 'roster/' || s.member_id;
  if r is null then
    delete from public.hub_sessions where token_hash = s.token_hash;
    raise exception 'not_signed_in';
  end if;
  update public.hub_sessions set expires = now() + interval '12 hours'
   where token_hash = s.token_hash and expires < now() + interval '11 hours';
  member_id := s.member_id;
  is_mgr := coalesce(r->>'role', '') = 'manager';
end $$;

-- The access rules.
create or replace function public._hub_can(p_path text, p_member text, p_mgr boolean, p_write boolean)
returns boolean language sql immutable as $$
  select case
    when p_path = 'roster' or p_path like 'roster/%'         then (not p_write) or p_mgr
    when p_path = 'procedures' or p_path like 'procedures/%' then (not p_write) or p_mgr
    when p_path = 'config' or p_path like 'config/%'         then (not p_write) or p_mgr
    -- checklist ticks are private: each person only reaches their own
    when p_path like 'staff/%'                               then p_path = 'staff/' || p_member
                                                               or p_path like 'staff/' || p_member || '/%'
    else false end
$$;

create or replace function public._hub_public(p_path text, d jsonb) returns jsonb
language sql immutable as $$
  select case when p_path like 'roster/%' then d - 'pinHash' else d end
$$;

revoke all on function public._hub_hash(text), public._hub_parent(text), public._hub_valid_doc(text),
  public._hub_me(text), public._hub_can(text, text, boolean, boolean), public._hub_public(text, jsonb)
  from public, anon, authenticated;

-- 4. Functions the web page calls -----------------------------------------------
create or replace function public.hub_login(p_username text, p_pin text) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare u text := lower(trim(coalesce(p_username, ''))); a public.hub_login_attempts%rowtype;
        r public.docs%rowtype; tok text; mid text;
begin
  -- housekeeping
  delete from public.hub_sessions where expires < now();
  delete from public.docs
   where collection ~ '^staff/[^/]+/shifts$'
     and coalesce(data->>'date', '9999') < to_char(now() - interval '12 months', 'YYYY-MM-DD');

  select * into a from public.hub_login_attempts where username = u;
  if found and a.locked_until is not null and a.locked_until > now() then
    return jsonb_build_object('error', 'locked');
  end if;

  select * into r from public.docs
   where collection = 'roster' and lower(data->>'username') = u limit 1;

  if r.path is null or coalesce(p_pin, '') !~ '^[0-9]{5}$'
     or r.data->>'pinHash' is distinct from public._hub_hash(u || ':' || p_pin) then
    insert into public.hub_login_attempts as t (username, fails) values (u, 1)
      on conflict (username) do update
      set fails = case when t.locked_until is not null and t.locked_until <= now() then 1 else t.fails + 1 end,
          locked_until = case when (case when t.locked_until is not null and t.locked_until <= now() then 1 else t.fails + 1 end) >= 5
                              then now() + interval '5 minutes' else null end;
    -- returned (not raised) so the failed attempt is saved
    return jsonb_build_object('error', 'invalid_login');
  end if;

  delete from public.hub_login_attempts where username = u;
  mid := substr(r.path, 8);
  tok := encode(extensions.gen_random_bytes(32), 'hex');
  insert into public.hub_sessions values (public._hub_hash(tok), mid, now() + interval '12 hours');
  return jsonb_build_object('token', tok, 'member_id', mid,
    'role', r.data->>'role', 'name', r.data->>'name');
end $$;

create or replace function public.hub_whoami(p_token text) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare me record; d jsonb;
begin
  begin
    select * into me from public._hub_me(p_token);
  exception when others then return null;
  end;
  select data into d from public.docs where path = 'roster/' || me.member_id;
  return jsonb_build_object('token', p_token, 'member_id', me.member_id,
    'role', d->>'role', 'name', d->>'name');
end $$;

create or replace function public.hub_logout(p_token text) returns void
language sql security definer set search_path = public, extensions as $$
  delete from public.hub_sessions where token_hash = public._hub_hash(p_token)
$$;

create or replace function public.hub_get(p_token text, p_path text) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare me record; d jsonb;
begin
  select * into me from public._hub_me(p_token);
  if not public._hub_can(p_path, me.member_id, me.is_mgr, false) then return null; end if;
  select data into d from public.docs where path = p_path;
  return public._hub_public(p_path, d);
end $$;

create or replace function public.hub_list(p_token text, p_collection text)
returns table (path text, data jsonb)
language plpgsql security definer set search_path = public, extensions as $$
declare me record;
begin
  select * into me from public._hub_me(p_token);
  return query
    select d.path, public._hub_public(d.path, d.data) from public.docs d
     where d.collection = p_collection
       and public._hub_can(d.path, me.member_id, me.is_mgr, false);
end $$;

create or replace function public.hub_set(p_token text, p_path text, p_data jsonb) returns void
language plpgsql security definer set search_path = public, extensions as $$
declare me record; old_hash text; d jsonb := coalesce(p_data, '{}'::jsonb);
begin
  select * into me from public._hub_me(p_token);
  if not public._hub_valid_doc(p_path) or jsonb_typeof(d) <> 'object' or length(d::text) > 200000 then
    raise exception 'bad_request';
  end if;
  if not public._hub_can(p_path, me.member_id, me.is_mgr, true) then raise exception 'forbidden'; end if;
  if p_path like 'roster/%' then
    -- PIN hashes can only be changed with hub_set_pin
    select data->>'pinHash' into old_hash from public.docs where path = p_path;
    d := d - 'pinHash';
    if old_hash is not null then d := d || jsonb_build_object('pinHash', old_hash); end if;
    if lower(coalesce(d->>'username', '')) !~ '^[a-z0-9._-]{2,30}$' then raise exception 'bad_request'; end if;
    d := jsonb_set(d, '{username}', to_jsonb(lower(d->>'username')));
    if exists (select 1 from public.docs where collection = 'roster' and path <> p_path
               and lower(data->>'username') = d->>'username') then
      raise exception 'username_taken';
    end if;
    -- a manager cannot remove their own manager role
    if p_path = 'roster/' || me.member_id and coalesce(d->>'role', '') <> 'manager' then
      raise exception 'forbidden';
    end if;
  end if;
  insert into public.docs (path, collection, data, updated_at)
  values (p_path, public._hub_parent(p_path), d, now())
  on conflict (path) do update set data = excluded.data, updated_at = now();
end $$;

create or replace function public.hub_delete(p_token text, p_path text) returns void
language plpgsql security definer set search_path = public, extensions as $$
declare me record; mid text;
begin
  select * into me from public._hub_me(p_token);
  if not public._hub_can(p_path, me.member_id, me.is_mgr, true) then raise exception 'forbidden'; end if;
  if p_path like 'roster/%' then
    mid := substr(p_path, 8);
    if mid = me.member_id then raise exception 'forbidden'; end if;
    -- removing a team member also removes their records and logs them out
    delete from public.docs where path = 'staff/' || mid or path like 'staff/' || mid || '/%';
    delete from public.hub_sessions where member_id = mid;
  end if;
  delete from public.docs where path = p_path;
end $$;

create or replace function public.hub_set_pin(p_token text, p_member text, p_pin text) returns void
language plpgsql security definer set search_path = public, extensions as $$
declare me record; u text;
begin
  select * into me from public._hub_me(p_token);
  if not me.is_mgr then raise exception 'forbidden'; end if;
  if coalesce(p_pin, '') !~ '^[0-9]{5}$' then raise exception 'bad_pin'; end if;
  select lower(data->>'username') into u from public.docs where path = 'roster/' || p_member;
  if u is null then raise exception 'bad_request'; end if;
  update public.docs
     set data = data || jsonb_build_object('pinHash', public._hub_hash(u || ':' || p_pin)), updated_at = now()
   where path = 'roster/' || p_member;
  -- changing a PIN logs that person out everywhere else
  delete from public.hub_sessions where member_id = p_member and member_id <> me.member_id;
  delete from public.hub_login_attempts where username = u;
end $$;

revoke all on function public.hub_login(text, text), public.hub_whoami(text), public.hub_logout(text),
  public.hub_get(text, text), public.hub_list(text, text), public.hub_set(text, text, jsonb),
  public.hub_delete(text, text), public.hub_set_pin(text, text, text) from public;
grant execute on function public.hub_login(text, text), public.hub_whoami(text), public.hub_logout(text),
  public.hub_get(text, text), public.hub_list(text, text), public.hub_set(text, text, jsonb),
  public.hub_delete(text, text), public.hub_set_pin(text, text, text) to anon, authenticated;
