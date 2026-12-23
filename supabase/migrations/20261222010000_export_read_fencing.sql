begin;
-- Export reads gather the member IDs that the group's own settlements, or
-- expense payer and split rows, reference; look up those members' names once
-- per call into a single value; and attach names by ID. The previous bodies
-- joined group_members twice per settlement read and in two subplans per
-- expense. On newly populated tables without statistics, local plans rescanned
-- group_members for every settlement or expense. No statement below joins a
-- membership set, so a low row estimate cannot turn it into a per-row rescan.
-- The name lookup selects members by ID (group_members (id, group_id) or its
-- primary key) instead of by group: every group_id-leading index on
-- group_members covers active members only, so a by-group read that includes
-- removed members scans every group's member rows. Measured on a local stack
-- with current statistics (021): each call reads one group_members index entry
-- per distinct referenced member, plus entries left by superseded versions of
-- those rows, and one for the authorization check, however many members other
-- groups have. The referenced IDs come from group_id-leading indexes on
-- settlements, expense_payers and expense_splits. Where the planner estimates
-- group_members at a few pages it may still choose a sequential scan of it.
-- STABLE keeps every statement on the calling statement's snapshot, as before.
-- Authorization, error text, rows, columns, ordering and money values are
-- unchanged. Name lookups are limited to the requested group: the composite
-- foreign keys to group_members (id, group_id), namely (group_member_id,
-- group_id) on expense_payers and expense_splits, and (paying_member_id,
-- group_id) and (receiving_member_id, group_id) on settlements, already
-- guarantee that every allocation and settlement member belongs to it, and
-- (expense_id, group_id) ties each allocation row to its expense's group.
create or replace function public.get_group_settlements(p_group_id uuid)
returns table (
  settlement_id uuid,
  paying_member_id uuid,
  paying_member_name text,
  receiving_member_id uuid,
  receiving_member_name text,
  amount_minor bigint,
  settled_at timestamptz,
  is_voided boolean,
  voided_at timestamptz,
  created_at timestamptz
)
language plpgsql
stable
security definer
set search_path = pg_catalog
as $$
declare
  v_user_id uuid := auth.uid();
  v_member_ids uuid[];
  v_member_names jsonb;
begin
  if v_user_id is null then
    raise exception 'Authentication is required to load settlements';
  end if;

  if not exists (
    select 1
    from public.profiles as profile
    where profile.id = v_user_id
      and profile.onboarding_completed_at is not null
  ) or not app_private.is_active_group_member(p_group_id, v_user_id) then
    raise exception 'Group is unavailable';
  end if;

  select array_agg(distinct referenced.member_id)
  into v_member_ids
  from public.settlements as settlement
  cross join lateral (
    values (settlement.paying_member_id), (settlement.receiving_member_id)
  ) as referenced(member_id)
  where settlement.group_id = p_group_id;

  select jsonb_object_agg(member.id::text, member.display_name)
  into v_member_names
  from public.group_members as member
  where member.id = any(v_member_ids)
    and member.group_id = p_group_id;

  return query
  select
    settlement.id,
    settlement.paying_member_id,
    v_member_names ->> settlement.paying_member_id::text,
    settlement.receiving_member_id,
    v_member_names ->> settlement.receiving_member_id::text,
    settlement.amount_minor,
    settlement.settled_at,
    settlement.voided_at is not null,
    settlement.voided_at,
    settlement.created_at
  from public.settlements as settlement
  where settlement.group_id = p_group_id
    and v_member_names ? settlement.paying_member_id::text
    and v_member_names ? settlement.receiving_member_id::text
  order by settlement.settled_at desc, settlement.created_at desc, settlement.id desc;
end;
$$;

create or replace function public.get_group_expense_export_snapshot(p_group_id uuid)
returns jsonb language plpgsql stable security definer set search_path=pg_catalog as $$
declare result jsonb; v_member_ids uuid[]; v_member_names jsonb; v_payers jsonb; v_splits jsonb;
begin
  if auth.uid() is null or not app_private.is_active_group_member(p_group_id,auth.uid())
     or not exists(select 1 from public.profiles where id=auth.uid() and onboarding_completed_at is not null) then
    raise exception 'Group is unavailable';
  end if;
  select array_agg(distinct x.member_id) into v_member_ids from (
    select p.group_member_id as member_id from public.expense_payers p where p.group_id=p_group_id
    union all
    select s.group_member_id from public.expense_splits s where s.group_id=p_group_id) x;
  select jsonb_object_agg(m.id::text,m.display_name) into v_member_names
  from public.group_members m where m.id=any(v_member_ids) and m.group_id=p_group_id;
  select jsonb_object_agg(x.expense_id::text,x.items) into v_payers from (
    select p.expense_id,jsonb_agg(to_jsonb(p)||jsonb_build_object('group_members',
        jsonb_build_object('display_name',v_member_names->>p.group_member_id::text)) order by p.group_member_id) as items
    from public.expense_payers p
    where p.group_id=p_group_id and v_member_names ? p.group_member_id::text
    group by p.expense_id) x;
  select jsonb_object_agg(x.expense_id::text,x.items) into v_splits from (
    select s.expense_id,jsonb_agg(to_jsonb(s)||jsonb_build_object('group_members',
        jsonb_build_object('display_name',v_member_names->>s.group_member_id::text)) order by s.group_member_id) as items
    from public.expense_splits s
    where s.group_id=p_group_id and v_member_names ? s.group_member_id::text
    group by s.expense_id) x;
  select coalesce(jsonb_agg(to_jsonb(e)||jsonb_build_object('currency_code',g.currency_code,
    'expense_payers',coalesce(v_payers->(e.id::text),'[]'),
    'expense_splits',coalesce(v_splits->(e.id::text),'[]'))
    order by e.occurred_at desc,e.created_at desc,e.id desc),'[]') into result
  from public.expenses e join public.groups g on g.id=e.group_id
  where e.group_id=p_group_id and e.status in ('posted','voided');
  return result;
end;
$$;

-- Grants restated in the guarded-RPC form. On a local stack both ACLs are
-- {postgres=X/postgres,authenticated=X/postgres} before and after this file.
-- The released settlement read revoked only from public
-- (20260801000000_settlement_recording.sql); the added anon revoke changes
-- access only where default privileges had granted anon EXECUTE.
revoke all on function public.get_group_settlements(uuid) from public,anon;
revoke all on function public.get_group_expense_export_snapshot(uuid) from public,anon;
grant execute on function public.get_group_settlements(uuid) to authenticated;
grant execute on function public.get_group_expense_export_snapshot(uuid) to authenticated;
commit;
