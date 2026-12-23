begin;
-- Voids take the group lock before evaluating caller authorization, the order
-- every membership writer (removal, demotion, account deletion) already uses.
-- Before this, a void authorized on a pre-lock snapshot and then waited on the
-- group lock. A two-session reproduction against the previous definitions posted
-- an expense void for a caller removed, demoted or de-identified while it
-- waited, and a settlement void for a removed caller; a settlement void by a
-- caller de-identified while it waited was already rejected. The unlocked
-- group_id read is safe: protect_expense_fields and protect_settlement_history
-- keep group_id immutable. Messages, their order
-- and the not-found versus manager distinction are unchanged; the client maps
-- them (expenses_error_mapper, settlements_error_mapper).

create or replace function public.void_expense(p_expense_id uuid)
returns public.expenses
language plpgsql
security definer
set search_path = pg_catalog
as $$
declare
  v_group_id uuid;
  v_expense public.expenses;
  v_group_archived_at timestamptz;
begin
  select expense.group_id
  into v_group_id
  from public.expenses as expense
  where expense.id = p_expense_id;
  if not found then
    raise exception 'Expense not found';
  end if;
  select group_record.archived_at
  into v_group_archived_at
  from public.groups as group_record
  where group_record.id = v_group_id
  for update;
  -- Re-read under the row lock so status reflects any void that committed
  -- while this call waited on the group lock.
  select expense.*
  into v_expense
  from public.expenses as expense
  where expense.id = p_expense_id
  for update;
  if not found then
    raise exception 'Expense not found';
  end if;
  -- Authorization is evaluated on a snapshot taken after the group lock.
  if not app_private.can_manage_expense(v_expense.id, auth.uid()) then
    raise exception 'Only an active expense manager can void this expense';
  end if;
  if v_group_archived_at is not null then
    raise exception 'Expenses cannot be changed in an archived group';
  end if;
  if v_expense.status = 'voided'::public.expense_status then
    raise exception 'Expense is already voided';
  end if;
  update public.expenses
  set status = 'voided'::public.expense_status,
      voided_at = now()
  where id = p_expense_id
  returning * into v_expense;
  return v_expense;
end;
$$;

create or replace function public.void_settlement(p_settlement_id uuid)
returns public.settlements
language plpgsql
security definer
set search_path = pg_catalog
as $$
declare
  v_group_id uuid;
  v_settlement public.settlements;
  v_archived_at timestamptz;
begin
  select settlement.group_id
  into v_group_id
  from public.settlements as settlement
  where settlement.id = p_settlement_id;
  if not found then
    raise exception 'Settlement is unavailable';
  end if;
  select group_record.archived_at
  into v_archived_at
  from public.groups as group_record
  where group_record.id = v_group_id
  for update;
  select settlement.*
  into v_settlement
  from public.settlements as settlement
  where settlement.id = p_settlement_id
  for update;
  if not found then
    raise exception 'Settlement is unavailable';
  end if;
  if not app_private.can_manage_settlement(v_settlement.id, auth.uid()) then
    raise exception 'Only an active settlement manager can void this settlement';
  end if;
  if v_archived_at is not null then
    raise exception 'Settlements cannot be changed in an archived group';
  end if;
  if v_settlement.voided_at is not null then
    raise exception 'Settlement is already voided';
  end if;
  update public.settlements
  set voided_at = now()
  where id = v_settlement.id
  returning * into v_settlement;
  return v_settlement;
end;
$$;

revoke all on function public.void_expense(uuid) from public, anon;
revoke all on function public.void_settlement(uuid) from public, anon;
grant execute on function public.void_expense(uuid) to authenticated;
grant execute on function public.void_settlement(uuid) to authenticated;

commit;
