-- Ops Assistant Hub – update: remove training records, private checklists, editable checklists.
-- Run once in Supabase: SQL Editor → New query → paste all of this → Run. Safe to run again.

-- New access rules: checklist ticks are private to each person (managers no longer see them);
-- managers can edit the shared checklists (stored at config/checklists).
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
revoke all on function public._hub_can(text, text, boolean, boolean) from public, anon, authenticated;

-- Delete the training records and the old training/shift summary fields.
delete from public.docs where collection = 'staff';
update public.docs set data = data - 'signedOff' - 'lastShift' where collection = 'roster';
