begin;
select no_plan();

-- Contract of the lock-first voids (20261222000000_void_lock_order). The
-- concurrent ordering itself needs two sessions, so this file guards it only
-- structurally (source order, below), and pins the sequential contract:
-- signatures, privileges, messages and their precedence, authorization by
-- current membership, and financial parity.

select is((select pg_get_function_result('public.void_expense(uuid)'::regprocedure)),'expenses','void_expense keeps its return type');
select is((select pg_get_function_result('public.void_settlement(uuid)'::regprocedure)),'settlements','void_settlement keeps its return type');
select is((select prosecdef from pg_proc where oid='public.void_expense(uuid)'::regprocedure),true,'void_expense is security definer');
select is((select prosecdef from pg_proc where oid='public.void_settlement(uuid)'::regprocedure),true,'void_settlement is security definer');
select is((select proconfig from pg_proc where oid='public.void_expense(uuid)'::regprocedure),array['search_path=pg_catalog'],'void_expense pins search_path');
select is((select proconfig from pg_proc where oid='public.void_settlement(uuid)'::regprocedure),array['search_path=pg_catalog'],'void_settlement pins search_path');
select is(has_function_privilege('authenticated','public.void_expense(uuid)','execute'),true,'authenticated may void expenses');
select is(has_function_privilege('authenticated','public.void_settlement(uuid)','execute'),true,'authenticated may void settlements');
select is(has_function_privilege('anon','public.void_expense(uuid)','execute'),false,'anon cannot void expenses');
select is(has_function_privilege('anon','public.void_settlement(uuid)','execute'),false,'anon cannot void settlements');
select is(has_function_privilege('public','public.void_expense(uuid)','execute'),false,'PUBLIC cannot void expenses');
select is(has_function_privilege('public','public.void_settlement(uuid)','execute'),false,'PUBLIC cannot void settlements');
select is(has_function_privilege('service_role','public.void_expense(uuid)','execute'),false,'service_role has no void_expense grant');
select is(has_function_privilege('service_role','public.void_settlement(uuid)','execute'),false,'service_role has no void_settlement grant');

-- Structural guard on the lock order, not a behavioural test: it reads the
-- deployed source and requires the first authorization call to follow a select
-- on public.groups that carries FOR UPDATE in the same statement, so it catches
-- both authorizing before the lock and dropping the lock. Comments are stripped
-- and whitespace and case normalised; a rename or rewrite of either call makes
-- it fail and must be re-proved, not loosened.
create function pg_temp.void_lock_source(p_function regprocedure) returns text language sql as $$
  select lower(regexp_replace(regexp_replace(pg_get_functiondef(p_function),'--[^\n]*','','g'),'\s+',' ','g')) $$;
select ok(strpos(s,'app_private.can_manage_expense(')>0
 and substr(s,1,strpos(s,'app_private.can_manage_expense(')) ~ 'from public\.groups [^;]*\mfor update ?;',
 'void_expense authorizes only after locking the group row (structural)')
from (select pg_temp.void_lock_source('public.void_expense(uuid)'::regprocedure) s) source;
select ok(strpos(s,'app_private.can_manage_settlement(')>0
 and substr(s,1,strpos(s,'app_private.can_manage_settlement(')) ~ 'from public\.groups [^;]*\mfor update ?;',
 'void_settlement authorizes only after locking the group row (structural)')
from (select pg_temp.void_lock_source('public.void_settlement(uuid)'::regprocedure) s) source;
-- Structural guard on the re-read, not a behavioural test: between the group
-- lock and the first authorization call there must be a select from the voided
-- table that carries FOR UPDATE in the same statement, so authorization and the
-- status checks read a row snapshot taken under the group lock. It catches
-- reading the row only before the lock. Same normalised source; a rename or
-- rewrite makes it fail and must be re-proved, not loosened.
select ok(strpos(s,'app_private.can_manage_expense(')>0
 and substr(s,1,strpos(s,'app_private.can_manage_expense(')) ~ 'from public\.groups [^;]*\mfor update ?;.*\mselect [^;]*\mfrom public\.expenses\M[^;]*\mfor update ?;',
 'void_expense re-reads the expense with FOR UPDATE after the group lock and before authorizing (structural)')
from (select pg_temp.void_lock_source('public.void_expense(uuid)'::regprocedure) s) source;
select ok(strpos(s,'app_private.can_manage_settlement(')>0
 and substr(s,1,strpos(s,'app_private.can_manage_settlement(')) ~ 'from public\.groups [^;]*\mfor update ?;.*\mselect [^;]*\mfrom public\.settlements\M[^;]*\mfor update ?;',
 'void_settlement re-reads the settlement with FOR UPDATE after the group lock and before authorizing (structural)')
from (select pg_temp.void_lock_source('public.void_settlement(uuid)'::regprocedure) s) source;

-- Owner O; admins R (to be removed), D (to be demoted), X (account deleted);
-- outsider U; guest member Q carries the remaining balances. R is a zero-net
-- participant: it pays the settlement and shares the expense, so either void
-- going through would move its balance off zero; D and X stay out of the ledger.
insert into auth.users(id,email) values
 ('e2020000-0000-4000-8000-000000000001','void-lock-owner@example.test'),
 ('e2020000-0000-4000-8000-000000000002','void-lock-removed@example.test'),
 ('e2020000-0000-4000-8000-000000000003','void-lock-demoted@example.test'),
 ('e2020000-0000-4000-8000-000000000004','void-lock-deleted@example.test'),
 ('e2020000-0000-4000-8000-000000000005','void-lock-outsider@example.test');
select set_config('request.jwt.claim.sub','e2020000-0000-4000-8000-000000000002',true);
select public.complete_profile('Void lock removed');
select set_config('request.jwt.claim.sub','e2020000-0000-4000-8000-000000000003',true);
select public.complete_profile('Void lock demoted');
select set_config('request.jwt.claim.sub','e2020000-0000-4000-8000-000000000004',true);
select public.complete_profile('Void lock deleted');
select set_config('request.jwt.claim.sub','e2020000-0000-4000-8000-000000000005',true);
select public.complete_profile('Void lock outsider');
select set_config('request.jwt.claim.sub','e2020000-0000-4000-8000-000000000001',true);
select public.complete_profile('Void lock owner');
insert into public.groups(id,name,currency_code) values
 ('e2020000-0000-4000-8000-000000000100','Void lock','AUD'),
 ('e2020000-0000-4000-8000-000000000200','Void lock archived','AUD');
insert into public.group_members(id,group_id,user_id,display_name,role) values
 ('e2020000-0000-4000-8000-000000000102','e2020000-0000-4000-8000-000000000100','e2020000-0000-4000-8000-000000000002','Void lock removed','member'),
 ('e2020000-0000-4000-8000-000000000103','e2020000-0000-4000-8000-000000000100','e2020000-0000-4000-8000-000000000003','Void lock demoted','member'),
 ('e2020000-0000-4000-8000-000000000104','e2020000-0000-4000-8000-000000000100','e2020000-0000-4000-8000-000000000004','Void lock deleted','member');
insert into public.group_members(id,group_id,display_name) values
 ('e2020000-0000-4000-8000-000000000109','e2020000-0000-4000-8000-000000000100','Void lock guest'),
 ('e2020000-0000-4000-8000-000000000209','e2020000-0000-4000-8000-000000000200','Void lock archived guest');
select public.set_group_member_role('e2020000-0000-4000-8000-000000000100',id,'admin')
from public.group_members where id in ('e2020000-0000-4000-8000-000000000102','e2020000-0000-4000-8000-000000000103','e2020000-0000-4000-8000-000000000104');

create temporary table void_lock_balances(stage text primary key, rows text) on commit drop;
-- Nonzero rows only: group_balance_rows omits removed members whose balance is
-- zero, so the zero rows change with membership, not with the ledger.
create function pg_temp.void_lock_balance_text(p_group_id uuid) returns text language sql as $$
  select coalesce(string_agg(b.group_member_id::text||':'||b.net_balance_minor::text,',' order by b.group_member_id),'')
  from app_private.group_balance_rows(p_group_id) b where b.net_balance_minor<>0 $$;
insert into void_lock_balances values('before settlement',pg_temp.void_lock_balance_text('e2020000-0000-4000-8000-000000000100'));
select set_config('test.void_lock_settlement',(public.record_settlement('e2020000-0000-4000-8000-000000000100',
 'e2020000-0000-4000-8000-000000000102',m.id,300,now(),gen_random_uuid())).id::text,true)
 from public.group_members m where m.group_id='e2020000-0000-4000-8000-000000000100' and m.user_id=auth.uid();
insert into void_lock_balances values('before expense',pg_temp.void_lock_balance_text('e2020000-0000-4000-8000-000000000100'));
select set_config('test.void_lock_expense',(public.create_expense('e2020000-0000-4000-8000-000000000100','Void lock dinner',1000,now(),
 jsonb_build_array(jsonb_build_object('member_id',m.id,'amount_minor',1000)),
 jsonb_build_array(jsonb_build_object('member_id',m.id,'amount_minor',400),jsonb_build_object('member_id','e2020000-0000-4000-8000-000000000102','amount_minor',300),
  jsonb_build_object('member_id','e2020000-0000-4000-8000-000000000109','amount_minor',300)),
 gen_random_uuid())).id::text,true)
 from public.group_members m where m.group_id='e2020000-0000-4000-8000-000000000100' and m.user_id=auth.uid();
insert into void_lock_balances values('posted',pg_temp.void_lock_balance_text('e2020000-0000-4000-8000-000000000100'));
select isnt((select rows from void_lock_balances where stage='posted'),(select rows from void_lock_balances where stage='before expense'),'the posted expense moves balances (parity checks below are falsifiable)');
select isnt((select rows from void_lock_balances where stage='before expense'),(select rows from void_lock_balances where stage='before settlement'),'the settlement moves balances (parity checks below are falsifiable)');
create function pg_temp.void_lock_member_balance(p_member_id uuid) returns bigint language sql as $$
  select coalesce(sum(b.net_balance_minor),0)::bigint
  from app_private.group_balance_rows('e2020000-0000-4000-8000-000000000100') b where b.group_member_id=p_member_id $$;
select ok(strpos((select rows from void_lock_balances where stage='before expense'),'e2020000-0000-4000-8000-000000000102:300')>0,'the settlement alone puts admin R at +300');
select is((select amount_minor from public.expense_splits where expense_id=current_setting('test.void_lock_expense')::uuid and group_member_id='e2020000-0000-4000-8000-000000000102'),300::bigint,'admin R owes 300 of the expense');
select is(pg_temp.void_lock_member_balance('e2020000-0000-4000-8000-000000000102'),0::bigint,'admin R nets to zero across the expense and settlement');

-- Each admin is a manager before the membership change, so each rejection
-- below is caused by that change and not by a weaker fixture.
select ok(app_private.can_manage_expense(current_setting('test.void_lock_expense')::uuid,u.id)
 and app_private.can_manage_settlement(current_setting('test.void_lock_settlement')::uuid,u.id),'admin '||u.email||' manages before the change')
from auth.users u where u.id in ('e2020000-0000-4000-8000-000000000002','e2020000-0000-4000-8000-000000000003','e2020000-0000-4000-8000-000000000004') order by u.id;

select public.remove_group_member('e2020000-0000-4000-8000-000000000100','e2020000-0000-4000-8000-000000000102');
select public.set_group_member_role('e2020000-0000-4000-8000-000000000100','e2020000-0000-4000-8000-000000000103','member');
delete from auth.users where id='e2020000-0000-4000-8000-000000000004';
select is((select user_id from public.group_members where id='e2020000-0000-4000-8000-000000000104'),null::uuid,'deleted admin membership is de-identified');

select set_config('request.jwt.claim.sub','e2020000-0000-4000-8000-000000000002',true);
select throws_ok($$select public.void_expense(current_setting('test.void_lock_expense')::uuid)$$,'P0001','Only an active expense manager can void this expense','removed admin cannot void an expense');
select throws_ok($$select public.void_settlement(current_setting('test.void_lock_settlement')::uuid)$$,'P0001','Only an active settlement manager can void this settlement','removed admin cannot void a settlement');
select set_config('request.jwt.claim.sub','e2020000-0000-4000-8000-000000000003',true);
select throws_ok($$select public.void_expense(current_setting('test.void_lock_expense')::uuid)$$,'P0001','Only an active expense manager can void this expense','demoted admin cannot void an expense it did not create');
select throws_ok($$select public.void_settlement(current_setting('test.void_lock_settlement')::uuid)$$,'P0001','Only an active settlement manager can void this settlement','demoted admin cannot void a settlement it did not record');
select set_config('request.jwt.claim.sub','e2020000-0000-4000-8000-000000000004',true);
select throws_ok($$select public.void_expense(current_setting('test.void_lock_expense')::uuid)$$,'P0001','Only an active expense manager can void this expense','de-identified admin cannot void an expense');
select throws_ok($$select public.void_settlement(current_setting('test.void_lock_settlement')::uuid)$$,'P0001','Only an active settlement manager can void this settlement','de-identified admin cannot void a settlement');
-- Outsiders get the manager message for an existing row, not "not found": the
-- existing oracle, unchanged by the lock order.
select set_config('request.jwt.claim.sub','e2020000-0000-4000-8000-000000000005',true);
select throws_ok($$select public.void_expense(current_setting('test.void_lock_expense')::uuid)$$,'P0001','Only an active expense manager can void this expense','outsider gets the manager message for an existing expense');
select throws_ok($$select public.void_settlement(current_setting('test.void_lock_settlement')::uuid)$$,'P0001','Only an active settlement manager can void this settlement','outsider gets the manager message for an existing settlement');
select set_config('request.jwt.claim.sub','',true);
select throws_ok($$select public.void_expense(current_setting('test.void_lock_expense')::uuid)$$,'P0001','Only an active expense manager can void this expense','unauthenticated caller cannot void an expense');
select throws_ok($$select public.void_settlement(current_setting('test.void_lock_settlement')::uuid)$$,'P0001','Only an active settlement manager can void this settlement','unauthenticated caller cannot void a settlement');

select set_config('request.jwt.claim.sub','e2020000-0000-4000-8000-000000000001',true);
select is((select status::text from public.expenses where id=current_setting('test.void_lock_expense')::uuid),'posted','rejected voids leave the expense posted');
select is((select voided_at from public.settlements where id=current_setting('test.void_lock_settlement')::uuid),null::timestamptz,'rejected voids leave the settlement active');
select is(pg_temp.void_lock_balance_text('e2020000-0000-4000-8000-000000000100'),(select rows from void_lock_balances where stage='posted'),'rejected voids leave balances unchanged');
select is(pg_temp.void_lock_member_balance('e2020000-0000-4000-8000-000000000102'),0::bigint,'removed admin balance stays at zero after the rejected voids');
select throws_ok($$select public.void_expense('e2020000-0000-4000-8000-0000000009ff')$$,'P0001','Expense not found','missing expense keeps its message');
select throws_ok($$select public.void_settlement('e2020000-0000-4000-8000-0000000009ff')$$,'P0001','Settlement is unavailable','missing settlement keeps its message');

-- Positive control: the active owner voids; balances return exactly to the
-- pre-expense, then pre-settlement, state, with one audit event by the owner.
select is((public.void_expense(current_setting('test.void_lock_expense')::uuid)).status::text,'voided','active owner voids the expense');
select ok((select voided_at is not null from public.expenses where id=current_setting('test.void_lock_expense')::uuid),'void stamps voided_at');
select is((select count(*)::int from public.expense_events where expense_id=current_setting('test.void_lock_expense')::uuid and event_type='expense_voided' and acting_user_id='e2020000-0000-4000-8000-000000000001'),1,'one expense_voided event by the owner');
select is(pg_temp.void_lock_balance_text('e2020000-0000-4000-8000-000000000100'),(select rows from void_lock_balances where stage='before expense'),'voided expense balance effect equals the pre-expense balances');
select throws_ok($$select public.void_expense(current_setting('test.void_lock_expense')::uuid)$$,'P0001','Expense is already voided','second void is rejected');
select is((select count(*)::int from public.expense_events where expense_id=current_setting('test.void_lock_expense')::uuid and event_type='expense_voided'),1,'rejected second void adds no audit event');
select ok((public.void_settlement(current_setting('test.void_lock_settlement')::uuid)).voided_at is not null,'active owner voids the settlement');
select is(pg_temp.void_lock_balance_text('e2020000-0000-4000-8000-000000000100'),(select rows from void_lock_balances where stage='before settlement'),'voided settlement balance effect equals the pre-settlement balances');
select throws_ok($$select public.void_settlement(current_setting('test.void_lock_settlement')::uuid)$$,'P0001','Settlement is already voided','second settlement void is rejected');

-- Archived group: an active owner gets the archived message; a manager check
-- still precedes it for an outsider.
select set_config('test.void_lock_archived_expense',(public.create_expense('e2020000-0000-4000-8000-000000000200','Archived dinner',300,now(),
 jsonb_build_array(jsonb_build_object('member_id',m.id,'amount_minor',300)),
 jsonb_build_array(jsonb_build_object('member_id','e2020000-0000-4000-8000-000000000209','amount_minor',300)),
 gen_random_uuid())).id::text,true)
 from public.group_members m where m.group_id='e2020000-0000-4000-8000-000000000200' and m.user_id=auth.uid();
select set_config('test.void_lock_archived_settlement',(public.record_settlement('e2020000-0000-4000-8000-000000000200',
 'e2020000-0000-4000-8000-000000000209',m.id,300,now(),gen_random_uuid())).id::text,true)
 from public.group_members m where m.group_id='e2020000-0000-4000-8000-000000000200' and m.user_id=auth.uid();
select public.archive_group('e2020000-0000-4000-8000-000000000200');
select throws_ok($$select public.void_expense(current_setting('test.void_lock_archived_expense')::uuid)$$,'P0001','Expenses cannot be changed in an archived group','archived group blocks an expense void');
select throws_ok($$select public.void_settlement(current_setting('test.void_lock_archived_settlement')::uuid)$$,'P0001','Settlements cannot be changed in an archived group','archived group blocks a settlement void');
select is((select status::text from public.expenses where id=current_setting('test.void_lock_archived_expense')::uuid),'posted','archived expense stays posted');
select is((select voided_at from public.settlements where id=current_setting('test.void_lock_archived_settlement')::uuid),null::timestamptz,'archived settlement stays active');
select set_config('request.jwt.claim.sub','e2020000-0000-4000-8000-000000000005',true);
select throws_ok($$select public.void_expense(current_setting('test.void_lock_archived_expense')::uuid)$$,'P0001','Only an active expense manager can void this expense','manager check precedes the archived check');
select throws_ok($$select public.void_settlement(current_setting('test.void_lock_archived_settlement')::uuid)$$,'P0001','Only an active settlement manager can void this settlement','settlement manager check precedes the archived check');

select * from finish();
rollback;
