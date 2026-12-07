begin;

-- Optional inclusive end date (ADR 0019). Null keeps the schedule open-ended.
alter table public.expense_schedules
 add column end_date date check(end_date between date '2000-01-01' and date '2100-12-31'),
 add constraint expense_schedules_end_on_or_after_anchor check(end_date is null or end_date>=anchor_date);

-- The original five- and eight-argument functions stay for clients that do not
-- send p_end_date: they never write end_date, so an edit through them keeps it,
-- and the constraint above rejects a calendar edit that would pass it.
-- p_end_date has no default here so PostgREST resolves named calls without ambiguity.
create function public.create_expense_schedule(p_template_id uuid,p_name text,p_cadence text,p_anchor_date date,p_timezone text,p_end_date date)
returns public.expense_schedules language plpgsql security definer set search_path=pg_catalog as $$
declare t public.expense_templates; g public.groups; result public.expense_schedules;
begin
 select * into t from public.expense_templates where id=p_template_id;
 select * into g from public.groups where id=t.group_id for update;
 select * into t from public.expense_templates where id=p_template_id;
 if t.id is null or not app_private.is_active_group_member(t.group_id,auth.uid())
   or not exists(select 1 from public.profiles where id=auth.uid() and onboarding_completed_at is not null)
   or g.archived_at is not null then raise exception 'Template is unavailable'; end if;
 if p_name is null or char_length(btrim(p_name)) not between 1 and 80
   or p_cadence is null or p_cadence not in ('daily','weekly','fortnightly','monthly')
   or p_anchor_date is null or p_anchor_date not between date '2000-01-01' and date '2100-12-31'
   or p_timezone is null or not exists(select 1 from pg_timezone_names where name=p_timezone)
   or (p_end_date is not null and (p_end_date<p_anchor_date or p_end_date>date '2100-12-31'))
   then raise exception 'Invalid schedule configuration'; end if;
 if (select count(*) from public.expense_schedules where group_id=t.group_id)>=100 then raise exception 'Group schedule limit reached'; end if;
 insert into public.expense_schedules(group_id,template_id,template_name,payload,name,cadence,anchor_date,timezone,end_date,created_by)
 values(t.group_id,t.id,t.name,t.payload,btrim(p_name),p_cadence,p_anchor_date,p_timezone,p_end_date,auth.uid()) returning * into result;
 return result;
end;
$$;

create function public.update_expense_schedule(p_schedule_id uuid,p_expected_revision bigint,
 p_name text,p_cadence text,p_anchor_date date,p_timezone text,p_enabled boolean,p_end_date date,p_cancel boolean default false)
returns public.expense_schedules language plpgsql security definer set search_path=pg_catalog as $$
declare s public.expense_schedules; g public.groups; calendar_changed boolean;
begin
 select * into s from public.expense_schedules where id=p_schedule_id;
 select * into g from public.groups where id=s.group_id for update;
 select * into s from public.expense_schedules where id=p_schedule_id;
 if s.id is null or not app_private.is_active_group_member(s.group_id,auth.uid())
   or not(coalesce(s.created_by=auth.uid(),false) or app_private.is_group_admin(s.group_id,auth.uid()))
   or g.archived_at is not null or s.cancelled_at is not null then raise exception 'Schedule is unavailable'; end if;
 if p_expected_revision is null or s.revision<>p_expected_revision then raise exception 'Schedule changed; reload before editing'; end if;
 if p_name is null or char_length(btrim(p_name)) not between 1 and 80
   or p_cadence is null or p_cadence not in ('daily','weekly','fortnightly','monthly')
   or p_anchor_date is null or p_anchor_date not between date '2000-01-01' and date '2100-12-31'
   or p_timezone is null or not exists(select 1 from pg_timezone_names where name=p_timezone)
   or p_enabled is null or p_cancel is null
   or (p_end_date is not null and (p_end_date<p_anchor_date or p_end_date>date '2100-12-31'))
   then raise exception 'Invalid schedule configuration'; end if;
 -- A changed end date cannot fall before today, so no date up to today is newly
 -- excluded from discovery; discovered occurrences are never rewritten by it.
 if p_end_date is distinct from s.end_date and p_end_date<(now() at time zone p_timezone)::date
   then raise exception 'End dates must be today or later'; end if;
 calendar_changed:=(s.cadence,s.anchor_date,s.timezone) is distinct from (p_cadence,p_anchor_date,p_timezone);
 if calendar_changed and p_anchor_date<=(now() at time zone p_timezone)::date then raise exception 'Calendar edits must start tomorrow or later'; end if;
 if calendar_changed then
   -- Retain old due history; supersede only future unposted proposals.
   update public.expense_occurrences set state='skipped' where schedule_id=s.id and state='pending'
      and due_date>(now() at time zone s.timezone)::date;
 end if;
 update public.expense_schedules set name=btrim(p_name),cadence=p_cadence,anchor_date=p_anchor_date,timezone=p_timezone,
   end_date=p_end_date,enabled=p_enabled and not p_cancel,cancelled_at=case when p_cancel then now() else null end,
   revision=revision+1 where id=s.id returning * into s;
 return s;
end;
$$;

-- Same signature and body as before, plus the end-date bound on discovery and
-- on the derived next date. Existing occurrences and can_review are unchanged.
create or replace function public.get_expense_schedule_page(p_group_id uuid,p_before_date date default null,p_before_id uuid default null)
returns jsonb language plpgsql security definer set search_path=pg_catalog as $$
declare g public.groups; result jsonb;
begin
 select * into g from public.groups where id=p_group_id for update;
 if not app_private.is_active_group_member(p_group_id,auth.uid())
   or not exists(select 1 from public.profiles where id=auth.uid() and onboarding_completed_at is not null)
   then raise exception 'Group is unavailable'; end if;
 if num_nonnulls(p_before_date,p_before_id) not in (0,2) then raise exception 'Invalid occurrence cursor'; end if;
 if g.archived_at is null then
   insert into public.expense_occurrences(schedule_id,group_id,revision,due_date,payload)
   select s.id,s.group_id,s.revision,d.day,s.payload from public.expense_schedules s
   cross join lateral (select (now() at time zone s.timezone)::date+i as day from generate_series(-90,0) i) d
   where s.group_id=p_group_id and s.enabled and s.cancelled_at is null
     and app_private.schedule_due(s.anchor_date,s.cadence,d.day)
     and (s.end_date is null or d.day<=s.end_date)
     -- Pauses/name edits do not regenerate calendar identities in later revisions.
     and not exists(select 1 from public.expense_occurrences o where o.schedule_id=s.id and o.due_date=d.day)
   on conflict do nothing;
 end if;
 select jsonb_build_object('schedules',(select coalesce(jsonb_agg(to_jsonb(s)||jsonb_build_object(
   'next_due_date',(select min(day) from (select greatest((now() at time zone s.timezone)::date+1,s.anchor_date)+i as day from generate_series(0,31) i) days
      where app_private.schedule_due(s.anchor_date,s.cadence,day) and (s.end_date is null or day<=s.end_date)),
   'can_edit',g.archived_at is null and s.cancelled_at is null and (coalesce(s.created_by=auth.uid(),false) or app_private.is_group_admin(s.group_id,auth.uid()))) order by s.created_at,s.id),'[]')
   from public.expense_schedules s where s.group_id=p_group_id),
   'occurrences',(select coalesce(jsonb_agg(row order by due_date desc,id desc),'[]') from (
     select o.due_date,o.id,to_jsonb(o)||jsonb_build_object('name',s.name,'template_name',s.template_name,
       'can_review',o.state='pending' and s.enabled and s.cancelled_at is null and g.archived_at is null
          and o.due_date<=(now() at time zone s.timezone)::date,
       'timezone',s.timezone) as row
     from public.expense_occurrences o join public.expense_schedules s on s.id=o.schedule_id
     where o.group_id=p_group_id and (p_before_id is null or (o.due_date,o.id)<(p_before_date,p_before_id))
     order by o.due_date desc,o.id desc limit 51) page)) into result;
 return result;
end;
$$;

revoke all on function public.create_expense_schedule(uuid,text,text,date,text,date) from public,anon;
revoke all on function public.update_expense_schedule(uuid,bigint,text,text,date,text,boolean,date,boolean) from public,anon;
revoke all on function public.get_expense_schedule_page(uuid,date,uuid) from public,anon;
grant execute on function public.create_expense_schedule(uuid,text,text,date,text,date),
 public.update_expense_schedule(uuid,bigint,text,text,date,text,boolean,date,boolean),
 public.get_expense_schedule_page(uuid,date,uuid) to authenticated;
commit;
