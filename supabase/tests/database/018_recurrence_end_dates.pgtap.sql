begin;
select no_plan();
-- Calendar "today" for every schedule below is the UTC date of this transaction.
select set_config('test.today',(now() at time zone 'UTC')::date::text,true);

select has_column('public','expense_schedules','end_date','schedules carry an optional end date');
select ok(not has_function_privilege('anon','public.create_expense_schedule(uuid,text,text,date,text,date)','execute'),'anon cannot create with end date');
select ok(not has_function_privilege('anon','public.update_expense_schedule(uuid,bigint,text,text,date,text,boolean,date,boolean)','execute'),'anon cannot edit end date');
select ok(not has_function_privilege('anon','public.get_expense_schedule_page(uuid,date,uuid)','execute'),'anon cannot discover');
select ok(has_function_privilege('authenticated','public.create_expense_schedule(uuid,text,text,date,text,date)','execute'),'authenticated may call create with end date');
select ok(has_function_privilege('authenticated','public.update_expense_schedule(uuid,bigint,text,text,date,text,boolean,date,boolean)','execute'),'authenticated may call edit with end date');

insert into auth.users(id,email) values
 ('f4444444-1111-4111-8111-111111111101','end-owner@example.test'),
 ('f4444444-1111-4111-8111-111111111102','end-member@example.test'),
 ('f4444444-1111-4111-8111-111111111103','end-outsider@example.test');
select set_config('request.jwt.claim.sub','f4444444-1111-4111-8111-111111111103',true); select public.complete_profile('End outsider');
select set_config('request.jwt.claim.sub','f4444444-1111-4111-8111-111111111102',true); select public.complete_profile('End member');
select set_config('request.jwt.claim.sub','f4444444-1111-4111-8111-111111111101',true); select public.complete_profile('End owner');
insert into public.groups(id,name,currency_code) values('f4444444-1111-4111-8111-111111111100','Ending schedules','AUD');
insert into public.group_members(group_id,user_id,display_name) values('f4444444-1111-4111-8111-111111111100','f4444444-1111-4111-8111-111111111102','End member');
set local role authenticated;
select set_config('test.template',(public.save_expense_template('f4444444-1111-4111-8111-111111111100','Pinned','{"description":"Pinned draft","amount":"10.00","split_method":"equal"}')).id::text,true);

-- Open-ended: unchanged behaviour through the original five-argument create.
select set_config('test.open',(public.create_expense_schedule(current_setting('test.template')::uuid,'Open','daily','2000-01-01','UTC')).id::text,true);
select is((select end_date from public.expense_schedules where id=current_setting('test.open')::uuid),null::date,'original create leaves schedule open-ended');
-- Ending schedule: end ten days ago, created with the new signature.
select set_config('test.ending',(public.create_expense_schedule(current_setting('test.template')::uuid,'Ending','daily','2000-01-01','UTC',current_setting('test.today')::date-10)).id::text,true);
-- Ends today: today is the last due date.
select set_config('test.today_end',(public.create_expense_schedule(current_setting('test.template')::uuid,'Ends today','daily','2000-01-01','UTC',current_setting('test.today')::date)).id::text,true);
select set_config('test.null_end',(public.create_expense_schedule(current_setting('test.template')::uuid,'Explicit null','daily','2000-01-01','UTC',null::date)).id::text,true);
select set_config('test.page',public.get_expense_schedule_page('f4444444-1111-4111-8111-111111111100')::text,true);

select is((select count(*) from public.expense_occurrences where schedule_id=current_setting('test.open')::uuid),91::bigint,'null end date discovers the full bounded window');
select is((select count(*) from public.expense_occurrences where schedule_id=current_setting('test.null_end')::uuid),91::bigint,'explicit null end date is open-ended');
select is((select count(*) from public.expense_occurrences where schedule_id=current_setting('test.ending')::uuid),81::bigint,'discovery stops at the end date');
select is((select max(due_date) from public.expense_occurrences where schedule_id=current_setting('test.ending')::uuid),current_setting('test.today')::date-10,'occurrence on the end date is due (inclusive)');
select is((select count(*) from public.expense_occurrences where schedule_id=current_setting('test.ending')::uuid and due_date=current_setting('test.today')::date-9),0::bigint,'day after the end date is not due');
select is((select max(due_date) from public.expense_occurrences where schedule_id=current_setting('test.today_end')::uuid),current_setting('test.today')::date,'end date today keeps today due');
select is((select x->>'next_due_date' from jsonb_array_elements(current_setting('test.page')::jsonb->'schedules') x where x->>'id'=current_setting('test.today_end')),null,'no upcoming date after the end date');
select is((select x->>'next_due_date' from jsonb_array_elements(current_setting('test.page')::jsonb->'schedules') x where x->>'id'=current_setting('test.open')),(current_setting('test.today')::date+1)::text,'open schedule still shows tomorrow');
select is((select x->>'end_date' from jsonb_array_elements(current_setting('test.page')::jsonb->'schedules') x where x->>'id'=current_setting('test.ending')),(current_setting('test.today')::date-10)::text,'page exposes the end date');
select is((select count(*) from public.expenses),0::bigint,'end dates never post money');

-- End before start is rejected on create and edit; the table also refuses it.
select throws_ok($$select public.create_expense_schedule(current_setting('test.template')::uuid,'Backwards','daily','2026-06-02','UTC','2026-06-01')$$,'P0001','Invalid schedule configuration','create rejects end before start');
select lives_ok($$select public.create_expense_schedule(current_setting('test.template')::uuid,'Single day','daily','2026-06-01','UTC','2026-06-01')$$,'end equal to start is allowed');
select throws_ok($$select public.update_expense_schedule(id,revision,name,cadence,anchor_date,timezone,enabled,anchor_date-1) from public.expense_schedules where id=current_setting('test.open')::uuid$$,'P0001','Invalid schedule configuration','edit rejects end before start');
select throws_ok($$select public.update_expense_schedule(id,revision,name,cadence,current_setting('test.today')::date+5,timezone,enabled,current_setting('test.today')::date+4) from public.expense_schedules where id=current_setting('test.open')::uuid$$,'P0001','Invalid schedule configuration','calendar edit cannot move start past the end date');
select throws_ok($$select public.update_expense_schedule(id,revision,name,cadence,anchor_date,timezone,enabled,current_setting('test.today')::date-1) from public.expense_schedules where id=current_setting('test.open')::uuid$$,'P0001','End dates must be today or later','a changed end date cannot be in the past');

-- "Today" is the schedule's own calendar day. At any UTC hour, Pago Pago (UTC-11)
-- is on the UTC date or the day before, and Kiritimati (UTC+14) on the UTC date
-- or the day after, so a check on the UTC date fails one of these two.
select set_config('test.pago',(public.create_expense_schedule(current_setting('test.template')::uuid,'Pago Pago','weekly','2000-01-01','Pacific/Pago_Pago')).id::text,true);
select set_config('test.kiri',(public.create_expense_schedule(current_setting('test.template')::uuid,'Kiritimati','weekly','2000-01-01','Pacific/Kiritimati')).id::text,true);
select lives_ok($$select public.update_expense_schedule(id,revision,name,cadence,anchor_date,timezone,enabled,(now() at time zone 'Pacific/Pago_Pago')::date) from public.expense_schedules where id=current_setting('test.pago')::uuid$$,'end date today in the schedule timezone is accepted');
select throws_ok($$select public.update_expense_schedule(id,revision,name,cadence,anchor_date,timezone,enabled,(now() at time zone 'Pacific/Kiritimati')::date-1) from public.expense_schedules where id=current_setting('test.kiri')::uuid$$,'P0001','End dates must be today or later','yesterday in the schedule timezone is rejected');

-- An unchanged past end date does not block a rename or a cancel.
select lives_ok($$select public.update_expense_schedule(id,revision,'Ending (renamed)',cadence,anchor_date,timezone,enabled,end_date) from public.expense_schedules where id=current_setting('test.ending')::uuid$$,'rename keeps an unchanged past end date');
select is((select (name,end_date)::text from public.expense_schedules where id=current_setting('test.ending')::uuid),('Ending (renamed)',current_setting('test.today')::date-10)::text,'renamed with the past end date kept');
select set_config('test.cancel',(public.create_expense_schedule(current_setting('test.template')::uuid,'Ended then cancelled','daily','2000-01-01','UTC',current_setting('test.today')::date-10)).id::text,true);
select lives_ok($$select public.update_expense_schedule(id,revision,name,cadence,anchor_date,timezone,false,end_date,true) from public.expense_schedules where id=current_setting('test.cancel')::uuid$$,'cancel keeps an unchanged past end date');
select is((select cancelled_at is not null and end_date=current_setting('test.today')::date-10 from public.expense_schedules where id=current_setting('test.cancel')::uuid),true,'cancelled with the past end date kept');

-- Monthly month end: C is the latest end of a month shorter than 31 days from
-- ninety days ago through tomorrow (one always exists), anchored on the 31st
-- before it, so C is the clamped occurrence. Daily-window dates are discovered;
-- tomorrow is the next date.
select set_config('test.clamp',(select max(d)::date::text from generate_series(current_setting('test.today')::date-90,current_setting('test.today')::date+1,interval '1 day') d
  where extract(day from d+interval '1 day')=1 and extract(day from d)<31),true);
select set_config('test.clamp_anchor',(date_trunc('month',current_setting('test.clamp')::date)-interval '1 day')::date::text,true);
select set_config('test.month_in',(public.create_expense_schedule(current_setting('test.template')::uuid,'Month end included','monthly',current_setting('test.clamp_anchor')::date,'UTC',current_setting('test.clamp')::date)).id::text,true);
select set_config('test.month_out',(public.create_expense_schedule(current_setting('test.template')::uuid,'Month end excluded','monthly',current_setting('test.clamp_anchor')::date,'UTC',current_setting('test.clamp')::date-1)).id::text,true);
-- Weekly: the end is the day before the due date six days ago.
select set_config('test.week',(public.create_expense_schedule(current_setting('test.template')::uuid,'Weekly ending','weekly',current_setting('test.today')::date-90,'UTC',current_setting('test.today')::date-7)).id::text,true);
select set_config('test.page2',public.get_expense_schedule_page('f4444444-1111-4111-8111-111111111100')::text,true);
select ok(exists(select 1 from public.expense_occurrences where schedule_id=current_setting('test.month_in')::uuid and due_date=current_setting('test.clamp')::date)
  or (select x->>'next_due_date' from jsonb_array_elements(current_setting('test.page2')::jsonb->'schedules') x where x->>'id'=current_setting('test.month_in'))=current_setting('test.clamp'),'month end on the end date is due');
select is((select count(*) from public.expense_occurrences where schedule_id=current_setting('test.month_out')::uuid and due_date=current_setting('test.clamp')::date),0::bigint,'month end after the end date is not discovered');
select is((select x->>'next_due_date' from jsonb_array_elements(current_setting('test.page2')::jsonb->'schedules') x where x->>'id'=current_setting('test.month_out')),null,'month end after the end date is not the next date');
select is((select count(*) from public.expense_occurrences where schedule_id=current_setting('test.week')::uuid and due_date=current_setting('test.today')::date-6),0::bigint,'weekly date the day after the end date is not due');
select is((select max(due_date) from public.expense_occurrences where schedule_id=current_setting('test.week')::uuid),current_setting('test.today')::date-13,'weekly dates before the end date stay due');
select is((select count(*) from public.expense_occurrences where schedule_id=current_setting('test.week')::uuid),12::bigint,'weekly discovery stops at the end date');

-- Post one past occurrence, skip another, and leave the rest pending.
reset role;
create function pg_temp.post_occurrence(p_id uuid,p_operation uuid) returns uuid language sql as $$
 select (public.post_scheduled_expense(p_id,'f4444444-1111-4111-8111-111111111100','Explicit confirmation',1000,'2026-10-01 12:00+00',
   jsonb_build_array(jsonb_build_object('member_id',m.id,'amount_minor',1000)),
   jsonb_build_array(jsonb_build_object('member_id',m.id,'amount_minor',1000)),p_operation,null)).id
 from public.group_members m where m.group_id='f4444444-1111-4111-8111-111111111100' and m.user_id='f4444444-1111-4111-8111-111111111101';
$$;
set local role authenticated;
select set_config('test.posted',(select id::text from public.expense_occurrences where schedule_id=current_setting('test.open')::uuid and due_date=current_setting('test.today')::date-1),true);
select set_config('test.expense',pg_temp.post_occurrence(current_setting('test.posted')::uuid,'f4444444-1111-4111-8111-111111111199')::text,true);
select public.skip_expense_occurrence(id) from public.expense_occurrences where schedule_id=current_setting('test.open')::uuid and due_date=current_setting('test.today')::date-2;
reset role;
create temp table before_end_change as select id,due_date,state,revision,expense_id from public.expense_occurrences where schedule_id=current_setting('test.open')::uuid;
grant select on before_end_change to authenticated;
set local role authenticated;

-- Setting an end date today is a new revision and leaves every occurrence as it was.
select is((public.update_expense_schedule(id,revision,name,cadence,anchor_date,timezone,enabled,current_setting('test.today')::date)).revision,2::bigint,'setting an end date makes a new revision')
 from public.expense_schedules where id=current_setting('test.open')::uuid;
select public.get_expense_schedule_page('f4444444-1111-4111-8111-111111111100');
select is((select count(*) from public.expense_occurrences where schedule_id=current_setting('test.open')::uuid),91::bigint,'end date creates and removes no occurrence');
select is((select count(*) from public.expense_occurrences o join before_end_change b using(id)
  where o.schedule_id=current_setting('test.open')::uuid and (o.due_date,o.state,o.revision,o.expense_id) is not distinct from (b.due_date,b.state,b.revision,b.expense_id)),91::bigint,
  'every occurrence keeps its date, state, revision and expense');
select is((select state from public.expense_occurrences where id=current_setting('test.posted')::uuid),'completed','posted occurrence stays completed');
select is((select count(*) from public.expense_occurrences where schedule_id=current_setting('test.open')::uuid and state='pending'),89::bigint,'pending proposals stay pending');
select is((select x->>'can_review' from jsonb_array_elements(public.get_expense_schedule_page('f4444444-1111-4111-8111-111111111100')->'occurrences') x where x->>'due_date'=current_setting('test.today') and x->>'name'='Open'),'true','pending proposal on the end date stays reviewable');
select is((select count(*) from public.expenses),1::bigint,'end-date edit posts nothing');

-- Extending a past end date: a new revision; old proposals keep their revision.
select is((public.update_expense_schedule(id,revision,name,cadence,anchor_date,timezone,enabled,current_setting('test.today')::date+30)).revision,3::bigint,'extending makes a new revision')
 from public.expense_schedules where id=current_setting('test.ending')::uuid;
select public.get_expense_schedule_page('f4444444-1111-4111-8111-111111111100');
select is((select count(*) from public.expense_occurrences where schedule_id=current_setting('test.ending')::uuid and revision=1),81::bigint,'earlier proposals keep the earlier revision');
select is((select count(*) from public.expense_occurrences where schedule_id=current_setting('test.ending')::uuid and revision=3),10::bigint,'later discovery uses the new revision');
select is((select count(*) from (select due_date from public.expense_occurrences where schedule_id=current_setting('test.ending')::uuid group by due_date having count(*)>1) d),0::bigint,'occurrence dates stay unique');

-- An unchanged past end date does not block an unrelated edit; clearing reopens.
select lives_ok($$select public.update_expense_schedule(id,revision,'Ending renamed',cadence,anchor_date,timezone,enabled,end_date) from public.expense_schedules where id=current_setting('test.today_end')::uuid$$,'rename keeps the existing end date');
select is((select x->>'end_date' from jsonb_array_elements(public.get_expense_schedule_page('f4444444-1111-4111-8111-111111111100')->'schedules') x where x->>'id'=current_setting('test.today_end')),current_setting('test.today'),'rename preserved end date');
select is((public.update_expense_schedule(id,revision,name,cadence,anchor_date,timezone,enabled,null::date)).end_date,null::date,'clearing the end date makes the schedule open-ended')
 from public.expense_schedules where id=current_setting('test.today_end')::uuid;
select is((select x->>'next_due_date' from jsonb_array_elements(public.get_expense_schedule_page('f4444444-1111-4111-8111-111111111100')->'schedules') x where x->>'id'=current_setting('test.today_end')),(current_setting('test.today')::date+1)::text,'cleared schedule shows tomorrow again');

-- The original eight-argument edit keeps an end date it does not know about.
select public.update_expense_schedule(id,revision,'Open via old edit',cadence,anchor_date,timezone,enabled) from public.expense_schedules where id=current_setting('test.open')::uuid;
select is((select end_date from public.expense_schedules where id=current_setting('test.open')::uuid),current_setting('test.today')::date,'original edit preserves the end date');
select throws_ok($$select public.update_expense_schedule(id,revision,name,cadence,current_setting('test.today')::date+5,timezone,enabled) from public.expense_schedules where id=current_setting('test.open')::uuid$$,'23514',null,'original edit cannot move start past the end date');
select throws_ok($$select public.update_expense_schedule(id,1,name,cadence,anchor_date,timezone,enabled,null::date) from public.expense_schedules where id=current_setting('test.open')::uuid$$,'P0001','Schedule changed; reload before editing','stale end-date edit rejected');

-- Unauthorized callers.
select set_config('request.jwt.claim.sub','f4444444-1111-4111-8111-111111111102',true);
select throws_ok($$select public.update_expense_schedule(id,revision,name,cadence,anchor_date,timezone,enabled,null::date) from public.expense_schedules where id=current_setting('test.open')::uuid$$,'P0001','Schedule is unavailable','ordinary member cannot change another creator''s end date');
select set_config('request.jwt.claim.sub','f4444444-1111-4111-8111-111111111103',true);
select throws_ok($$select public.update_expense_schedule(current_setting('test.open')::uuid,3,'Outsider','daily','2000-01-01','UTC',true,null::date)$$,'P0001','Schedule is unavailable','outsider cannot change an end date');
select throws_ok($$select public.create_expense_schedule(current_setting('test.template')::uuid,'Outsider','daily','2000-01-01','UTC',null::date)$$,'P0001','Template is unavailable','outsider cannot create with an end date');
reset role;
set local role anon;
select throws_ok($$select public.update_expense_schedule(current_setting('test.open')::uuid,3,'Anon','daily','2000-01-01','UTC',true,null::date)$$,'42501',null,'anon cannot execute the end-date edit');
reset role;
select is((select end_date from public.expense_schedules where id=current_setting('test.open')::uuid),current_setting('test.today')::date,'denied callers changed nothing');

-- Archive keeps the edit closed.
select set_config('request.jwt.claim.sub','f4444444-1111-4111-8111-111111111101',true);
set local role authenticated;
select public.archive_group('f4444444-1111-4111-8111-111111111100');
select throws_ok($$select public.update_expense_schedule(id,revision,name,cadence,anchor_date,timezone,enabled,null::date) from public.expense_schedules where id=current_setting('test.open')::uuid$$,'P0001','Schedule is unavailable','archived group rejects end-date edit');
reset role;
select throws_ok($$update public.expense_schedules set end_date=anchor_date-1 where name='Single day'$$,'23514',null,'table refuses an end date before the start');
select * from finish();
rollback;
