begin;
select no_plan();
-- Parity for 20261222010000_export_read_fencing.sql. The released bodies of the
-- three export reads are copied verbatim below into pg_temp (only their names,
-- and the wrapper's call to the copied settlement read, change). Every caller
-- below reads both versions on one populated fixture, and the captured result
-- or error must be identical. Controls prove the comparison detects a changed
-- order, row set, name, amount and authorization result.

-- Owner, admin, member, member removed later, outsider (owner of a second
-- group), registered member who never completed onboarding, and a member who
-- later deletes their account (de-identified to "Deleted member").
insert into auth.users(id,email) values
 ('f2020000-0000-4000-8000-000000000001','fence-owner@example.test'),
 ('f2020000-0000-4000-8000-000000000002','fence-admin@example.test'),
 ('f2020000-0000-4000-8000-000000000003','fence-member@example.test'),
 ('f2020000-0000-4000-8000-000000000004','fence-removed@example.test'),
 ('f2020000-0000-4000-8000-000000000005','fence-outsider@example.test'),
 ('f2020000-0000-4000-8000-000000000006','fence-unonboarded@example.test'),
 ('f2020000-0000-4000-8000-000000000007','fence-leaver@example.test');
select set_config('request.jwt.claim.sub','f2020000-0000-4000-8000-000000000002',true);
select public.complete_profile('Fence admin');
select set_config('request.jwt.claim.sub','f2020000-0000-4000-8000-000000000003',true);
select public.complete_profile(U&'Fence "member" \00DCn\00EFcode');
select set_config('request.jwt.claim.sub','f2020000-0000-4000-8000-000000000004',true);
select public.complete_profile('Fence removed');
select set_config('request.jwt.claim.sub','f2020000-0000-4000-8000-000000000007',true);
select public.complete_profile('Fence leaver');
select set_config('request.jwt.claim.sub','f2020000-0000-4000-8000-000000000005',true);
select public.complete_profile('Fence outsider');
insert into public.groups(id,name,currency_code) values('f2020000-0000-4000-8000-0000000000b2','Fence other','JPY');
insert into public.group_members(id,group_id,display_name) values
 ('f2020000-0000-4000-8000-0000000002a1','f2020000-0000-4000-8000-0000000000b2','Other guest');
select public.create_expense('f2020000-0000-4000-8000-0000000000b2','Other group maximum',9223372036854775807,'2026-01-05 10:00:00+00',
 jsonb_build_array(jsonb_build_object('member_id',(select id from public.group_members where group_id='f2020000-0000-4000-8000-0000000000b2' and user_id=auth.uid()),'amount_minor',9223372036854775807)),
 jsonb_build_array(jsonb_build_object('member_id','f2020000-0000-4000-8000-0000000002a1','amount_minor',9223372036854775807)),gen_random_uuid());
select public.record_settlement('f2020000-0000-4000-8000-0000000000b2','f2020000-0000-4000-8000-0000000002a1',
 (select id from public.group_members where group_id='f2020000-0000-4000-8000-0000000000b2' and user_id=auth.uid()),1,'2026-01-06 10:00:00+00',gen_random_uuid());

select set_config('request.jwt.claim.sub','f2020000-0000-4000-8000-000000000001',true);
select public.complete_profile('Fence owner');
insert into public.groups(id,name,currency_code) values('f2020000-0000-4000-8000-0000000000b1','Fence ledger','AUD');
insert into public.group_members(id,group_id,user_id,display_name) values
 ('f2020000-0000-4000-8000-000000000102','f2020000-0000-4000-8000-0000000000b1','f2020000-0000-4000-8000-000000000002','Fence admin'),
 ('f2020000-0000-4000-8000-000000000103','f2020000-0000-4000-8000-0000000000b1','f2020000-0000-4000-8000-000000000003',U&'Fence "member" \00DCn\00EFcode'),
 ('f2020000-0000-4000-8000-000000000104','f2020000-0000-4000-8000-0000000000b1','f2020000-0000-4000-8000-000000000004','Fence removed'),
 ('f2020000-0000-4000-8000-000000000105','f2020000-0000-4000-8000-0000000000b1','f2020000-0000-4000-8000-000000000007','Fence leaver'),
 ('f2020000-0000-4000-8000-000000000106','f2020000-0000-4000-8000-0000000000b1','f2020000-0000-4000-8000-000000000006','Fence unonboarded');
insert into public.group_members(id,group_id,display_name) values
 ('f2020000-0000-4000-8000-000000000107','f2020000-0000-4000-8000-0000000000b1','Guest ''one'''),
 ('f2020000-0000-4000-8000-000000000108','f2020000-0000-4000-8000-0000000000b1','Guest two'),
 ('f2020000-0000-4000-8000-000000000109','f2020000-0000-4000-8000-0000000000b1','Voided settlement payer'),
 ('f2020000-0000-4000-8000-00000000010a','f2020000-0000-4000-8000-0000000000b1','Voided settlement receiver'),
 ('f2020000-0000-4000-8000-00000000010b','f2020000-0000-4000-8000-0000000000b1','Voided expense payer'),
 ('f2020000-0000-4000-8000-00000000010c','f2020000-0000-4000-8000-0000000000b1','Voided expense participant');
select public.set_group_member_role('f2020000-0000-4000-8000-0000000000b1','f2020000-0000-4000-8000-000000000102','admin');
select set_config('test.owner_member',(select id::text from public.group_members where group_id='f2020000-0000-4000-8000-0000000000b1' and user_id=auth.uid()),true);

-- E1 and E2 share occurred_at (and created_at, one transaction), so their
-- order comes from the id tie-break. E1 has two payers and four splits.
select public.create_expense('f2020000-0000-4000-8000-0000000000b1','Shared dinner',1000,'2026-01-05 10:00:00+00',
 jsonb_build_array(jsonb_build_object('member_id',current_setting('test.owner_member'),'amount_minor',600),
   jsonb_build_object('member_id','f2020000-0000-4000-8000-000000000102','amount_minor',400)),
 jsonb_build_array(jsonb_build_object('member_id','f2020000-0000-4000-8000-000000000103','amount_minor',250),
   jsonb_build_object('member_id','f2020000-0000-4000-8000-000000000107','amount_minor',250),
   jsonb_build_object('member_id',current_setting('test.owner_member'),'amount_minor',250),
   jsonb_build_object('member_id','f2020000-0000-4000-8000-000000000104','amount_minor',250)),gen_random_uuid());
select public.create_expense('f2020000-0000-4000-8000-0000000000b1','Same instant taxi',777,'2026-01-05 10:00:00+00',
 jsonb_build_array(jsonb_build_object('member_id','f2020000-0000-4000-8000-000000000103','amount_minor',777)),
 jsonb_build_array(jsonb_build_object('member_id',current_setting('test.owner_member'),'amount_minor',777)),gen_random_uuid());
select public.create_expense('f2020000-0000-4000-8000-0000000000b1','Removed member repays',250,'2026-01-07 09:00:00+00',
 jsonb_build_array(jsonb_build_object('member_id','f2020000-0000-4000-8000-000000000104','amount_minor',250)),
 jsonb_build_array(jsonb_build_object('member_id',current_setting('test.owner_member'),'amount_minor',250)),gen_random_uuid());
select public.create_expense('f2020000-0000-4000-8000-0000000000b1','Large amount',900000000000000000,'2026-01-03 08:00:00+00',
 jsonb_build_array(jsonb_build_object('member_id','f2020000-0000-4000-8000-000000000102','amount_minor',900000000000000000)),
 jsonb_build_array(jsonb_build_object('member_id','f2020000-0000-4000-8000-000000000108','amount_minor',899999999999999999),
   jsonb_build_object('member_id','f2020000-0000-4000-8000-000000000106','amount_minor',1)),gen_random_uuid());
select set_config('test.voided_expense',(public.create_expense('f2020000-0000-4000-8000-0000000000b1','Voided snack',50,'2026-01-08 12:00:00+00',
 jsonb_build_array(jsonb_build_object('member_id','f2020000-0000-4000-8000-000000000107','amount_minor',50)),
 jsonb_build_array(jsonb_build_object('member_id','f2020000-0000-4000-8000-000000000103','amount_minor',50)),gen_random_uuid())).id::text,true);
select public.void_expense(current_setting('test.voided_expense')::uuid);
-- These two guests appear in no other row, so their names reach the export only
-- if member IDs are gathered from voided expenses too.
select set_config('test.voided_only_expense',(public.create_expense('f2020000-0000-4000-8000-0000000000b1','Voided between guests',60,'2026-01-02 12:00:00+00',
 jsonb_build_array(jsonb_build_object('member_id','f2020000-0000-4000-8000-00000000010b','amount_minor',60)),
 jsonb_build_array(jsonb_build_object('member_id','f2020000-0000-4000-8000-00000000010c','amount_minor',60)),gen_random_uuid())).id::text,true);
select public.void_expense(current_setting('test.voided_only_expense')::uuid);
-- A draft is never exported.
insert into public.expenses(group_id,description,total_amount_minor,occurred_at,status,created_by)
values('f2020000-0000-4000-8000-0000000000b1','Unposted draft',5,'2026-01-09 12:00:00+00','draft',auth.uid());

-- S1 and S2 share settled_at; S3 is voided; S4 and S5 net the removed member to zero.
select public.record_settlement('f2020000-0000-4000-8000-0000000000b1','f2020000-0000-4000-8000-000000000103',current_setting('test.owner_member')::uuid,100,'2026-01-10 10:00:00+00',gen_random_uuid());
select public.record_settlement('f2020000-0000-4000-8000-0000000000b1','f2020000-0000-4000-8000-000000000107','f2020000-0000-4000-8000-000000000102',30,'2026-01-10 10:00:00+00',gen_random_uuid());
select set_config('test.voided_settlement',(public.record_settlement('f2020000-0000-4000-8000-0000000000b1','f2020000-0000-4000-8000-000000000103',current_setting('test.owner_member')::uuid,5,'2026-01-11 10:00:00+00',gen_random_uuid())).id::text,true);
select public.void_settlement(current_setting('test.voided_settlement')::uuid);
-- S6 is voided and is the only row that references either of its guests.
select set_config('test.voided_only_settlement',(public.record_settlement('f2020000-0000-4000-8000-0000000000b1','f2020000-0000-4000-8000-000000000109','f2020000-0000-4000-8000-00000000010a',7,'2026-01-09 10:00:00+00',gen_random_uuid())).id::text,true);
select public.void_settlement(current_setting('test.voided_only_settlement')::uuid);
select public.record_settlement('f2020000-0000-4000-8000-0000000000b1','f2020000-0000-4000-8000-000000000104','f2020000-0000-4000-8000-000000000103',10,'2026-01-12 10:00:00+00',gen_random_uuid());
select public.record_settlement('f2020000-0000-4000-8000-0000000000b1','f2020000-0000-4000-8000-000000000103','f2020000-0000-4000-8000-000000000104',10,'2026-01-12 11:00:00+00',gen_random_uuid());
select public.remove_group_member('f2020000-0000-4000-8000-0000000000b1','f2020000-0000-4000-8000-000000000104');
-- The leaver pays, is repaid, and deletes their account through the trusted
-- Auth deletion path, which de-identifies the membership in place.
select public.create_expense('f2020000-0000-4000-8000-0000000000b1','Leaver lunch',120,'2026-01-04 12:00:00+00',
 jsonb_build_array(jsonb_build_object('member_id','f2020000-0000-4000-8000-000000000105','amount_minor',120)),
 jsonb_build_array(jsonb_build_object('member_id',current_setting('test.owner_member'),'amount_minor',120)),gen_random_uuid());
select public.record_settlement('f2020000-0000-4000-8000-0000000000b1',current_setting('test.owner_member')::uuid,'f2020000-0000-4000-8000-000000000105',120,'2026-01-13 10:00:00+00',gen_random_uuid());
delete from auth.users where id='f2020000-0000-4000-8000-000000000007';
-- The owner's other groups: no rows at all, settlements only, expenses only.
insert into public.groups(id,name,currency_code) values
 ('f2020000-0000-4000-8000-0000000000b3','Fence empty','AUD'),
 ('f2020000-0000-4000-8000-0000000000b4','Fence settlements only','AUD'),
 ('f2020000-0000-4000-8000-0000000000b5','Fence expenses only','AUD');
insert into public.group_members(id,group_id,display_name) values
 ('f2020000-0000-4000-8000-000000000401','f2020000-0000-4000-8000-0000000000b4','Settlement guest'),
 ('f2020000-0000-4000-8000-000000000501','f2020000-0000-4000-8000-0000000000b5','Expense guest');
select public.record_settlement('f2020000-0000-4000-8000-0000000000b4','f2020000-0000-4000-8000-000000000401',
 (select id from public.group_members where group_id='f2020000-0000-4000-8000-0000000000b4' and user_id=auth.uid()),15,'2026-01-14 10:00:00+00',gen_random_uuid());
select public.create_expense('f2020000-0000-4000-8000-0000000000b5','Only expense',25,'2026-01-14 11:00:00+00',
 jsonb_build_array(jsonb_build_object('member_id',(select id from public.group_members where group_id='f2020000-0000-4000-8000-0000000000b5' and user_id=auth.uid()),'amount_minor',25)),
 jsonb_build_array(jsonb_build_object('member_id','f2020000-0000-4000-8000-000000000501','amount_minor',25)),gen_random_uuid());
-- Released bodies, verbatim except for their names (20260801000000_settlement_recording.sql
-- and 20261025030000_consistent_ledger_exports.sql).
create function pg_temp.old_get_group_settlements(p_group_id uuid)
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

  return query
  select
    settlement.id,
    settlement.paying_member_id,
    paying_member.display_name,
    settlement.receiving_member_id,
    receiving_member.display_name,
    settlement.amount_minor,
    settlement.settled_at,
    settlement.voided_at is not null,
    settlement.voided_at,
    settlement.created_at
  from public.settlements as settlement
  join public.group_members as paying_member
    on paying_member.id = settlement.paying_member_id
    and paying_member.group_id = settlement.group_id
  join public.group_members as receiving_member
    on receiving_member.id = settlement.receiving_member_id
    and receiving_member.group_id = settlement.group_id
  where settlement.group_id = p_group_id
  order by settlement.settled_at desc, settlement.created_at desc, settlement.id desc;
end;
$$;
create function pg_temp.old_get_group_expense_export_snapshot(p_group_id uuid)
returns jsonb language plpgsql stable security definer set search_path=pg_catalog as $$
declare result jsonb;
begin
  if auth.uid() is null or not app_private.is_active_group_member(p_group_id,auth.uid())
     or not exists(select 1 from public.profiles where id=auth.uid() and onboarding_completed_at is not null) then
    raise exception 'Group is unavailable';
  end if;
  select coalesce(jsonb_agg(to_jsonb(e)||jsonb_build_object('currency_code',g.currency_code,
    'expense_payers',(select coalesce(jsonb_agg(to_jsonb(p)||jsonb_build_object('group_members',jsonb_build_object('display_name',m.display_name)) order by p.group_member_id),'[]')
       from public.expense_payers p join public.group_members m on m.id=p.group_member_id where p.expense_id=e.id),
    'expense_splits',(select coalesce(jsonb_agg(to_jsonb(s)||jsonb_build_object('group_members',jsonb_build_object('display_name',m.display_name)) order by s.group_member_id),'[]')
       from public.expense_splits s join public.group_members m on m.id=s.group_member_id where s.expense_id=e.id))
    order by e.occurred_at desc,e.created_at desc,e.id desc),'[]') into result
  from public.expenses e join public.groups g on g.id=e.group_id
  where e.group_id=p_group_id and e.status in ('posted','voided');
  return result;
end;
$$;
create function pg_temp.old_get_group_settlement_export_snapshot(p_group_id uuid)
returns jsonb language sql stable security definer set search_path=pg_catalog as $$
select coalesce(jsonb_agg(to_jsonb(s) order by s.settled_at desc,s.settlement_id desc),'[]')
from pg_temp.old_get_group_settlements(p_group_id) s;
$$;

-- Runs one read as a caller and captures its whole result or its error.
create function pg_temp.capture(p_sub text,p_sql text) returns jsonb language plpgsql volatile as $$
declare v jsonb;
begin
  perform set_config('request.jwt.claim.sub',coalesce(p_sub,''),true);
  execute p_sql into v;
  return jsonb_build_object('result',v);
exception when others then
  return jsonb_build_object('sqlstate',sqlstate,'message',sqlerrm);
end;
$$;
-- The settlement read is a set: keep its row order in the captured array.
create function pg_temp.read_sql(p_kind text,p_function text,p_group uuid) returns text language sql immutable as $$
select case p_kind
  when 'set' then format('select coalesce(jsonb_agg(to_jsonb(t) order by t.ordinality),''[]'') from %s(%L::uuid) with ordinality t',p_function,p_group)
  else format('select %s(%L::uuid)',p_function,p_group) end;
$$;
-- Scans of group_members (sequential plus index) in this transaction so far.
create function pg_temp.member_scans() returns bigint language sql volatile as $$
select pg_stat_get_xact_numscans('public.group_members'::regclass)
  +coalesce((select sum(pg_stat_get_xact_numscans(i.indexrelid)) from pg_index i where i.indrelid='public.group_members'::regclass),0)::bigint;
$$;
create function pg_temp.scans_during(p_sub text,p_sql text) returns bigint language plpgsql volatile as $$
declare v_before bigint;
begin
  perform set_config('request.jwt.claim.sub',p_sub,true);
  v_before:=pg_temp.member_scans();
  execute p_sql;
  return pg_temp.member_scans()-v_before;
end;
$$;
-- Comparison controls: each perturbs one property of the released result.
create function pg_temp.ctl_reversed(p_group_id uuid) returns jsonb language sql volatile as $$
select jsonb_agg(x.v order by x.n desc) from jsonb_array_elements(pg_temp.old_get_group_settlement_export_snapshot(p_group_id)) with ordinality x(v,n);
$$;
create function pg_temp.ctl_missing_row(p_group_id uuid) returns jsonb language sql volatile as $$
select pg_temp.old_get_group_expense_export_snapshot(p_group_id)-(-1);
$$;
create function pg_temp.ctl_renamed(p_group_id uuid) returns jsonb language sql volatile as $$
select jsonb_set(pg_temp.old_get_group_expense_export_snapshot(p_group_id),'{0,expense_splits,0,group_members,display_name}','"Renamed"');
$$;
create function pg_temp.ctl_amount(p_group_id uuid) returns jsonb language sql volatile as $$
select jsonb_set(s,'{0,amount_minor}',to_jsonb((s->0->>'amount_minor')::bigint+1)) from pg_temp.old_get_group_settlement_export_snapshot(p_group_id) s;
$$;
create function pg_temp.ctl_unauthorized(p_group_id uuid) returns jsonb language plpgsql volatile as $$
begin
  perform set_config('request.jwt.claim.sub','f2020000-0000-4000-8000-000000000001',true);
  return pg_temp.old_get_group_expense_export_snapshot(p_group_id);
end;
$$;

-- Released attributes, read from the catalog at 1c6c9ac before this migration.
create function pg_temp.attributes(p regprocedure) returns jsonb language sql stable as $$
select jsonb_build_object('security_definer',p.prosecdef,'volatility',p.provolatile,'config',p.proconfig,'acl',p.proacl::text[],
 'owner',p.proowner::regrole::text,'language',l.lanname,'returns_set',p.proretset,'result',pg_get_function_result(p.oid),
 'arguments',pg_get_function_arguments(p.oid),'parallel',p.proparallel,'strict',p.proisstrict,'leakproof',p.proleakproof,
 'cost',p.procost,'rows',p.prorows)
from pg_proc p join pg_language l on l.oid=p.prolang where p.oid=$1;
$$;
select is(pg_temp.attributes('public.get_group_settlements(uuid)'),
 '{"acl": ["postgres=X/postgres", "authenticated=X/postgres"], "cost": 100, "rows": 1000, "owner": "postgres", "config": ["search_path=pg_catalog"], "result": "TABLE(settlement_id uuid, paying_member_id uuid, paying_member_name text, receiving_member_id uuid, receiving_member_name text, amount_minor bigint, settled_at timestamp with time zone, is_voided boolean, voided_at timestamp with time zone, created_at timestamp with time zone)", "strict": false, "language": "plpgsql", "parallel": "u", "arguments": "p_group_id uuid", "leakproof": false, "volatility": "s", "returns_set": true, "security_definer": true}'::jsonb,
 'settlement read keeps its signature, grants, definer rights and search path');
select is(pg_temp.attributes('public.get_group_expense_export_snapshot(uuid)'),
 '{"acl": ["postgres=X/postgres", "authenticated=X/postgres"], "cost": 100, "rows": 0, "owner": "postgres", "config": ["search_path=pg_catalog"], "result": "jsonb", "strict": false, "language": "plpgsql", "parallel": "u", "arguments": "p_group_id uuid", "leakproof": false, "volatility": "s", "returns_set": false, "security_definer": true}'::jsonb,
 'expense export keeps its signature, grants, definer rights and search path');
select is(pg_temp.attributes('public.get_group_settlement_export_snapshot(uuid)'),
 '{"acl": ["postgres=X/postgres", "authenticated=X/postgres"], "cost": 100, "rows": 0, "owner": "postgres", "config": ["search_path=pg_catalog"], "result": "jsonb", "strict": false, "language": "sql", "parallel": "u", "arguments": "p_group_id uuid", "leakproof": false, "volatility": "s", "returns_set": false, "security_definer": true}'::jsonb,
 'settlement export wrapper is unchanged');

create temporary table fence_reads(ord integer,kind text,new_function text,old_function text,label text);
insert into fence_reads values
 (1,'set','public.get_group_settlements','pg_temp.old_get_group_settlements','settlement read'),
 (2,'scalar','public.get_group_settlement_export_snapshot','pg_temp.old_get_group_settlement_export_snapshot','settlement export'),
 (3,'scalar','public.get_group_expense_export_snapshot','pg_temp.old_get_group_expense_export_snapshot','expense export');
create temporary table fence_callers(ord integer,sub text,group_id uuid,label text);
insert into fence_callers values
 (1,'f2020000-0000-4000-8000-000000000001','f2020000-0000-4000-8000-0000000000b1','owner'),
 (2,'f2020000-0000-4000-8000-000000000002','f2020000-0000-4000-8000-0000000000b1','admin'),
 (3,'f2020000-0000-4000-8000-000000000003','f2020000-0000-4000-8000-0000000000b1','member'),
 (4,'f2020000-0000-4000-8000-000000000004','f2020000-0000-4000-8000-0000000000b1','removed member'),
 (5,'f2020000-0000-4000-8000-000000000005','f2020000-0000-4000-8000-0000000000b1','outsider'),
 (6,'f2020000-0000-4000-8000-000000000006','f2020000-0000-4000-8000-0000000000b1','member without onboarding'),
 (7,null,'f2020000-0000-4000-8000-0000000000b1','no session subject'),
 (8,'f2020000-0000-4000-8000-0000000000ff','f2020000-0000-4000-8000-0000000000b1','unknown subject'),
 (9,'f2020000-0000-4000-8000-000000000005','f2020000-0000-4000-8000-0000000000b2','outsider in own group'),
 (10,'f2020000-0000-4000-8000-000000000001','f2020000-0000-4000-8000-0000000000b2','owner in other group'),
 (11,'f2020000-0000-4000-8000-000000000001','f2020000-0000-4000-8000-0000000000ee','owner, unknown group'),
 (12,'f2020000-0000-4000-8000-000000000007','f2020000-0000-4000-8000-0000000000b1','deleted account'),
 (13,'f2020000-0000-4000-8000-000000000001','f2020000-0000-4000-8000-0000000000b3','owner, empty group'),
 (14,'f2020000-0000-4000-8000-000000000001','f2020000-0000-4000-8000-0000000000b4','owner, settlements only'),
 (15,'f2020000-0000-4000-8000-000000000001','f2020000-0000-4000-8000-0000000000b5','owner, expenses only');
grant select on fence_reads,fence_callers to authenticated;

set local role authenticated;
-- Anchors: the released results are non-trivial on this fixture.
select is(jsonb_array_length((pg_temp.capture('f2020000-0000-4000-8000-000000000001',pg_temp.read_sql('scalar','pg_temp.old_get_group_expense_export_snapshot','f2020000-0000-4000-8000-0000000000b1')))->'result'),7,
 'released expense export: five posted and two voided expenses, no draft');
select is(jsonb_array_length((pg_temp.capture('f2020000-0000-4000-8000-000000000003',pg_temp.read_sql('set','pg_temp.old_get_group_settlements','f2020000-0000-4000-8000-0000000000b1')))->'result'),7,
 'released settlement read: seven settlements including two voided ones');
select is((select to_jsonb(m) - array['created_at','updated_at','removed_at'] from public.group_members m where m.id='f2020000-0000-4000-8000-000000000105'),
 '{"id":"f2020000-0000-4000-8000-000000000105","role":"member","user_id":null,"group_id":"f2020000-0000-4000-8000-0000000000b1","display_name":"Deleted member"}'::jsonb,
 'the leaver membership is de-identified in place');
select is((select count(*) from jsonb_array_elements((pg_temp.capture('f2020000-0000-4000-8000-000000000001',pg_temp.read_sql('set','pg_temp.old_get_group_settlements','f2020000-0000-4000-8000-0000000000b1')))->'result') r
  where r->>'receiving_member_name'='Deleted member'),1::bigint,
 'released settlement read names the de-identified participant');
select is((select count(*) from jsonb_array_elements((pg_temp.capture('f2020000-0000-4000-8000-000000000001',pg_temp.read_sql('scalar','pg_temp.old_get_group_expense_export_snapshot','f2020000-0000-4000-8000-0000000000b1')))->'result') e,
  jsonb_array_elements(e->'expense_payers') p where p->'group_members'->>'display_name'='Deleted member'),1::bigint,
 'released expense export names the de-identified payer');
select is(pg_temp.capture('f2020000-0000-4000-8000-000000000004',pg_temp.read_sql('scalar','pg_temp.old_get_group_expense_export_snapshot','f2020000-0000-4000-8000-0000000000b1')),
 '{"sqlstate":"P0001","message":"Group is unavailable"}'::jsonb,'released expense export refuses a removed member');
select is(pg_temp.capture(null,pg_temp.read_sql('set','pg_temp.old_get_group_settlements','f2020000-0000-4000-8000-0000000000b1')),
 '{"sqlstate":"P0001","message":"Authentication is required to load settlements"}'::jsonb,'released settlement read names the missing session');
select is((select count(*) from jsonb_array_elements((pg_temp.capture('f2020000-0000-4000-8000-000000000001',pg_temp.read_sql('set','pg_temp.old_get_group_settlements','f2020000-0000-4000-8000-0000000000b1')))->'result') r
  where r->>'paying_member_name'='Voided settlement payer' and r->>'receiving_member_name'='Voided settlement receiver' and (r->>'is_voided')::boolean),1::bigint,
 'released settlement read names both guests of the voided-only settlement');
select is((select jsonb_build_array(e->'expense_payers'->0->'group_members'->'display_name',e->'expense_splits'->0->'group_members'->'display_name')
  from jsonb_array_elements((pg_temp.capture('f2020000-0000-4000-8000-000000000001',pg_temp.read_sql('scalar','pg_temp.old_get_group_expense_export_snapshot','f2020000-0000-4000-8000-0000000000b1')))->'result') e
  where e->>'description'='Voided between guests' and e->>'status'='voided'),'["Voided expense payer","Voided expense participant"]'::jsonb,
 'released expense export names both guests of the voided-only expense');
select is(jsonb_build_array(pg_temp.capture('f2020000-0000-4000-8000-000000000001',pg_temp.read_sql('set','pg_temp.old_get_group_settlements','f2020000-0000-4000-8000-0000000000b3')),
  pg_temp.capture('f2020000-0000-4000-8000-000000000001',pg_temp.read_sql('scalar','pg_temp.old_get_group_settlement_export_snapshot','f2020000-0000-4000-8000-0000000000b3')),
  pg_temp.capture('f2020000-0000-4000-8000-000000000001',pg_temp.read_sql('scalar','pg_temp.old_get_group_expense_export_snapshot','f2020000-0000-4000-8000-0000000000b3'))),
 '[{"result":[]},{"result":[]},{"result":[]}]'::jsonb,'released reads of an empty group are empty arrays, not null');
select is(jsonb_build_array(jsonb_array_length((pg_temp.capture('f2020000-0000-4000-8000-000000000001',pg_temp.read_sql('set','pg_temp.old_get_group_settlements','f2020000-0000-4000-8000-0000000000b4')))->'result'),
  jsonb_array_length((pg_temp.capture('f2020000-0000-4000-8000-000000000001',pg_temp.read_sql('scalar','pg_temp.old_get_group_expense_export_snapshot','f2020000-0000-4000-8000-0000000000b4')))->'result'),
  jsonb_array_length((pg_temp.capture('f2020000-0000-4000-8000-000000000001',pg_temp.read_sql('set','pg_temp.old_get_group_settlements','f2020000-0000-4000-8000-0000000000b5')))->'result'),
  jsonb_array_length((pg_temp.capture('f2020000-0000-4000-8000-000000000001',pg_temp.read_sql('scalar','pg_temp.old_get_group_expense_export_snapshot','f2020000-0000-4000-8000-0000000000b5')))->'result')),
 '[1,0,0,1]'::jsonb,'the settlements-only and expenses-only groups each hold one row of one kind');

-- Parity: identical result or identical error for every caller, group and read.
select is(pg_temp.capture(c.sub,pg_temp.read_sql(r.kind,r.new_function,c.group_id)),
          pg_temp.capture(c.sub,pg_temp.read_sql(r.kind,r.old_function,c.group_id)),
          r.label||' parity: '||c.label)
from fence_callers c cross join fence_reads r order by c.ord,r.ord;

-- The comparison detects each kind of difference.
select ok(n ? 'result' and n is distinct from o,'control: reversed settlement order is detected')
from (select pg_temp.capture('f2020000-0000-4000-8000-000000000001','select pg_temp.ctl_reversed(''f2020000-0000-4000-8000-0000000000b1'')') n,
             pg_temp.capture('f2020000-0000-4000-8000-000000000001',pg_temp.read_sql('scalar','pg_temp.old_get_group_settlement_export_snapshot','f2020000-0000-4000-8000-0000000000b1')) o) x;
select ok(n ? 'result' and n is distinct from o,'control: a missing expense row is detected')
from (select pg_temp.capture('f2020000-0000-4000-8000-000000000001','select pg_temp.ctl_missing_row(''f2020000-0000-4000-8000-0000000000b1'')') n,
             pg_temp.capture('f2020000-0000-4000-8000-000000000001',pg_temp.read_sql('scalar','pg_temp.old_get_group_expense_export_snapshot','f2020000-0000-4000-8000-0000000000b1')) o) x;
select ok(n ? 'result' and n is distinct from o,'control: a changed participant name is detected')
from (select pg_temp.capture('f2020000-0000-4000-8000-000000000001','select pg_temp.ctl_renamed(''f2020000-0000-4000-8000-0000000000b1'')') n,
             pg_temp.capture('f2020000-0000-4000-8000-000000000001',pg_temp.read_sql('scalar','pg_temp.old_get_group_expense_export_snapshot','f2020000-0000-4000-8000-0000000000b1')) o) x;
select ok(n ? 'result' and n is distinct from o,'control: a changed amount is detected')
from (select pg_temp.capture('f2020000-0000-4000-8000-000000000001','select pg_temp.ctl_amount(''f2020000-0000-4000-8000-0000000000b1'')') n,
             pg_temp.capture('f2020000-0000-4000-8000-000000000001',pg_temp.read_sql('scalar','pg_temp.old_get_group_settlement_export_snapshot','f2020000-0000-4000-8000-0000000000b1')) o) x;
select ok(n ? 'result' and o ? 'sqlstate','control: rows returned where the released read refused is detected')
from (select pg_temp.capture('f2020000-0000-4000-8000-000000000004','select pg_temp.ctl_unauthorized(''f2020000-0000-4000-8000-0000000000b1'')') n,
             pg_temp.capture('f2020000-0000-4000-8000-000000000004',pg_temp.read_sql('scalar','pg_temp.old_get_group_expense_export_snapshot','f2020000-0000-4000-8000-0000000000b1')) o) x;

-- Fencing. The other group gains 5000 members, 5000 settlements and one expense
-- with 5000 payers and 5000 splits, and statistics are taken, so the plans below
-- do not depend on what autovacuum last recorded. ANALYZE writes relpages and
-- reltuples in place, so those survive the rollback and can change later plans,
-- never results. Two things are bounded:
-- 1. group_members. After the authorization lookup, a read may look up
--    group_members once per member that its group's rows reference, never once
--    per row and never by reading other groups' members.
-- 2. settlements, expense_payers and expense_splits. A read may read its own
--    group's rows twice (once to gather member IDs, once to build the result),
--    never other groups' rows.
-- Rows read adds sequential-scan rows to index entries returned, so it counts
-- sequential, index, index-only and bitmap reads alike.
-- The group_members bound allows one entry for the authorization lookup and one
-- per update of the table so far, because an index can return an entry for each
-- superseded row version (role change, removal, de-identification).
-- The other bounds allow 1000 more entries than two reads of the group's rows.
-- The group IDs are fixed, so on a database where this file already ran and
-- rolled back, the group_id indexes can still return its dead entries until a
-- vacuum: measured up to 14 more per export. Reading the other group costs 5000.
-- Custom plans are forced because this fixture has so few groups that a generic
-- plan estimates a large share of each table and was measured reading all of it.
reset role;
set local plan_cache_mode=force_custom_plan;
insert into public.group_members(group_id,display_name)
select 'f2020000-0000-4000-8000-0000000000b2','Other bulk guest '||g from generate_series(1,5000) g;
insert into public.settlements(group_id,paying_member_id,receiving_member_id,amount_minor)
select m.group_id,m.id,'f2020000-0000-4000-8000-0000000002a1',1 from public.group_members m
where m.group_id='f2020000-0000-4000-8000-0000000000b2' and m.display_name like 'Other bulk guest %';
insert into public.expenses(id,group_id,description,total_amount_minor,status)
values('f2020000-0000-4000-8000-0000000002e1','f2020000-0000-4000-8000-0000000000b2','Other bulk expense',5000,'draft');
insert into public.expense_payers(expense_id,group_id,group_member_id,amount_minor)
select 'f2020000-0000-4000-8000-0000000002e1',m.group_id,m.id,1 from public.group_members m
where m.group_id='f2020000-0000-4000-8000-0000000000b2' and m.display_name like 'Other bulk guest %';
insert into public.expense_splits(expense_id,group_id,group_member_id,amount_minor)
select 'f2020000-0000-4000-8000-0000000002e1',m.group_id,m.id,1 from public.group_members m
where m.group_id='f2020000-0000-4000-8000-0000000000b2' and m.display_name like 'Other bulk guest %';
update public.expenses set status='posted' where id='f2020000-0000-4000-8000-0000000002e1';
-- A third group of the owner's, with a random ID so no index holds its entries
-- from earlier rolled-back runs: 200 settlements and 200 expenses. A read may scan
-- each table twice (about 10400 rows); rereading per row costs 40000 or more.
select set_config('request.jwt.claim.sub','f2020000-0000-4000-8000-000000000001',true);
select set_config('test.repeat_group',gen_random_uuid()::text,true),set_config('test.repeat_guest',gen_random_uuid()::text,true);
insert into public.groups(id,name,currency_code) values(current_setting('test.repeat_group')::uuid,'Fence repeat','AUD');
insert into public.group_members(id,group_id,display_name) values(current_setting('test.repeat_guest')::uuid,current_setting('test.repeat_group')::uuid,'Repeat guest');
insert into public.settlements(group_id,paying_member_id,receiving_member_id,amount_minor)
select m.group_id,m.id,current_setting('test.repeat_guest')::uuid,1 from public.group_members m,generate_series(1,200)
where m.group_id=current_setting('test.repeat_group')::uuid and m.user_id is not null;
insert into public.expenses(group_id,description,total_amount_minor,status)
select current_setting('test.repeat_group')::uuid,'Repeat expense',1,'draft' from generate_series(1,200);
insert into public.expense_payers(expense_id,group_id,group_member_id,amount_minor)
select e.id,e.group_id,current_setting('test.repeat_guest')::uuid,1 from public.expenses e where e.group_id=current_setting('test.repeat_group')::uuid;
insert into public.expense_splits(expense_id,group_id,group_member_id,amount_minor)
select e.id,e.group_id,current_setting('test.repeat_guest')::uuid,1 from public.expenses e where e.group_id=current_setting('test.repeat_group')::uuid;
update public.expenses set status='posted' where group_id=current_setting('test.repeat_group')::uuid;
analyze public.group_members,public.settlements,public.expense_payers,public.expense_splits;
select set_config('test.settlement_refs',(select count(distinct r.member_id) from public.settlements s
  cross join lateral (values (s.paying_member_id),(s.receiving_member_id)) r(member_id)
  where s.group_id='f2020000-0000-4000-8000-0000000000b1')::text,true);
select set_config('test.expense_refs',(select count(distinct x.member_id) from (
  select p.group_member_id as member_id from public.expense_payers p where p.group_id='f2020000-0000-4000-8000-0000000000b1'
  union all
  select s.group_member_id from public.expense_splits s where s.group_id='f2020000-0000-4000-8000-0000000000b1') x)::text,true);
select is(current_setting('test.settlement_refs')::bigint,8::bigint,'anchor: the group''s settlements reference eight members');
select is(current_setting('test.expense_refs')::bigint,10::bigint,'anchor: the group''s payer and split rows reference ten members');
select is((select jsonb_build_array(
  (select count(*) from (select r.member_id from public.settlements s cross join lateral (values (s.paying_member_id),(s.receiving_member_id)) r(member_id)
    where s.group_id='f2020000-0000-4000-8000-0000000000b1' group by r.member_id having bool_and(s.voided_at is not null)) v),
  (select count(*) from (select x.member_id from (select p.expense_id,p.group_member_id as member_id from public.expense_payers p
      union all select s.expense_id,s.group_member_id from public.expense_splits s) x join public.expenses e on e.id=x.expense_id
    where e.group_id='f2020000-0000-4000-8000-0000000000b1' group by x.member_id having bool_and(e.status='voided')) v))),
 '[2,2]'::jsonb,'anchor: two members are referenced only by a voided settlement and two only by a voided expense');
select cmp_ok((select count(*) from public.group_members),'>',5000::bigint,'anchor: group_members holds more than 5000 rows');
create function pg_temp.table_rows_read(p_table regclass) returns bigint language sql volatile as $$
select pg_stat_get_xact_tuples_returned(p_table)
  +coalesce((select sum(pg_stat_get_xact_tuples_returned(i.indexrelid)) from pg_index i where i.indrelid=p_table),0)::bigint;
$$;
create function pg_temp.rows_read_during(p_sub text,p_sql text,p_table regclass default 'public.group_members') returns bigint language plpgsql volatile as $$
declare v_before bigint;
begin
  perform set_config('request.jwt.claim.sub',p_sub,true);
  v_before:=pg_temp.table_rows_read(p_table);
  execute p_sql;
  return pg_temp.table_rows_read(p_table)-v_before;
end;
$$;
select set_config('test.member_slack',(1+pg_stat_get_xact_tuples_updated('public.group_members'::regclass))::text,true);
select set_config('test.settlement_passes',(2*(select count(*) from public.settlements))::text,true),
 set_config('test.payer_passes',(2*(select count(*) from public.expense_payers))::text,true),set_config('test.split_passes',(2*(select count(*) from public.expense_splits))::text,true);
select set_config('test.settlement_bound',(1000+2*(select count(*) from public.settlements where group_id='f2020000-0000-4000-8000-0000000000b1'))::text,true);
select set_config('test.payer_bound',(1000+2*(select count(*) from public.expense_payers where group_id='f2020000-0000-4000-8000-0000000000b1'))::text,true);
select set_config('test.split_bound',(1000+2*(select count(*) from public.expense_splits where group_id='f2020000-0000-4000-8000-0000000000b1'))::text,true);
select cmp_ok(pg_temp.rows_read_during('f2020000-0000-4000-8000-000000000001',
  $$select jsonb_object_agg(m.id::text,m.display_name) from public.group_members m where m.group_id='f2020000-0000-4000-8000-0000000000b1'$$),
 '>',current_setting('test.expense_refs')::bigint+current_setting('test.member_slack')::bigint,'control: a by-group member read, removed members included, exceeds the bound');
select cmp_ok(pg_temp.rows_read_during('f2020000-0000-4000-8000-000000000001',$$select count(distinct s.paying_member_id) from public.settlements s$$,'public.settlements'),
 '>',current_setting('test.settlement_bound')::bigint,'control: gathering member IDs from every group''s settlements exceeds the bound');
select cmp_ok(pg_temp.rows_read_during('f2020000-0000-4000-8000-000000000001',$$select count(distinct p.group_member_id) from public.expense_payers p$$,'public.expense_payers'),
 '>',current_setting('test.payer_bound')::bigint,'control: gathering member IDs from every group''s payers exceeds the bound');
select cmp_ok(pg_temp.rows_read_during('f2020000-0000-4000-8000-000000000001',$$select count(distinct s.group_member_id) from public.expense_splits s$$,'public.expense_splits'),
 '>',current_setting('test.split_bound')::bigint,'control: gathering member IDs from every group''s splits exceeds the bound');
set local role authenticated;
select cmp_ok(pg_temp.scans_during('f2020000-0000-4000-8000-000000000001',pg_temp.read_sql('set','public.get_group_settlements','f2020000-0000-4000-8000-0000000000b1')),
 '<=',1+current_setting('test.settlement_refs')::bigint,'settlement read scans group_members at most once per referenced member after authorization');
select cmp_ok(pg_temp.scans_during('f2020000-0000-4000-8000-000000000001',pg_temp.read_sql('scalar','public.get_group_settlement_export_snapshot','f2020000-0000-4000-8000-0000000000b1')),
 '<=',1+current_setting('test.settlement_refs')::bigint,'settlement export scans group_members at most once per referenced member after authorization');
select cmp_ok(pg_temp.scans_during('f2020000-0000-4000-8000-000000000001',pg_temp.read_sql('scalar','public.get_group_expense_export_snapshot','f2020000-0000-4000-8000-0000000000b1')),
 '<=',1+current_setting('test.expense_refs')::bigint,'expense export scans group_members at most once per referenced member after authorization');
select cmp_ok(pg_temp.rows_read_during('f2020000-0000-4000-8000-000000000001',pg_temp.read_sql('set','public.get_group_settlements','f2020000-0000-4000-8000-0000000000b1')),
 '<=',current_setting('test.settlement_refs')::bigint+current_setting('test.member_slack')::bigint,'settlement read reads group_members rows only for referenced members');
select cmp_ok(pg_temp.rows_read_during('f2020000-0000-4000-8000-000000000001',pg_temp.read_sql('scalar','public.get_group_settlement_export_snapshot','f2020000-0000-4000-8000-0000000000b1')),
 '<=',current_setting('test.settlement_refs')::bigint+current_setting('test.member_slack')::bigint,'settlement export reads group_members rows only for referenced members');
select cmp_ok(pg_temp.rows_read_during('f2020000-0000-4000-8000-000000000001',pg_temp.read_sql('scalar','public.get_group_expense_export_snapshot','f2020000-0000-4000-8000-0000000000b1')),
 '<=',current_setting('test.expense_refs')::bigint+current_setting('test.member_slack')::bigint,'expense export reads group_members rows only for referenced members');
select cmp_ok(pg_temp.rows_read_during('f2020000-0000-4000-8000-000000000001',pg_temp.read_sql('set','public.get_group_settlements','f2020000-0000-4000-8000-0000000000b1'),'public.settlements'),
 '<=',current_setting('test.settlement_bound')::bigint,'settlement read reads only its own group''s settlements');
select cmp_ok(pg_temp.rows_read_during('f2020000-0000-4000-8000-000000000001',pg_temp.read_sql('scalar','public.get_group_settlement_export_snapshot','f2020000-0000-4000-8000-0000000000b1'),'public.settlements'),
 '<=',current_setting('test.settlement_bound')::bigint,'settlement export reads only its own group''s settlements');
select cmp_ok(pg_temp.rows_read_during('f2020000-0000-4000-8000-000000000001',pg_temp.read_sql('scalar','public.get_group_expense_export_snapshot','f2020000-0000-4000-8000-0000000000b1'),'public.expense_payers'),
 '<=',current_setting('test.payer_bound')::bigint,'expense export reads only its own group''s payers');
select cmp_ok(pg_temp.rows_read_during('f2020000-0000-4000-8000-000000000001',pg_temp.read_sql('scalar','public.get_group_expense_export_snapshot','f2020000-0000-4000-8000-0000000000b1'),'public.expense_splits'),
 '<=',current_setting('test.split_bound')::bigint,'expense export reads only its own group''s splits');
select cmp_ok(pg_temp.rows_read_during('f2020000-0000-4000-8000-000000000001',pg_temp.read_sql('set','public.get_group_settlements',current_setting('test.repeat_group')::uuid),'public.settlements'),
 '<=',current_setting('test.settlement_passes')::bigint,'settlement read does not reread settlements per row');
select cmp_ok(pg_temp.rows_read_during('f2020000-0000-4000-8000-000000000001',pg_temp.read_sql('scalar','public.get_group_expense_export_snapshot',current_setting('test.repeat_group')::uuid),'public.expense_payers'),
 '<=',current_setting('test.payer_passes')::bigint,'expense export does not reread payers per row');
select cmp_ok(pg_temp.rows_read_during('f2020000-0000-4000-8000-000000000001',pg_temp.read_sql('scalar','public.get_group_expense_export_snapshot',current_setting('test.repeat_group')::uuid),'public.expense_splits'),
 '<=',current_setting('test.split_passes')::bigint,'expense export does not reread splits per row');
-- The released join shapes look up members per row (controls).
select cmp_ok(pg_temp.scans_during('f2020000-0000-4000-8000-000000000001',pg_temp.read_sql('scalar','pg_temp.old_get_group_settlement_export_snapshot','f2020000-0000-4000-8000-0000000000b1')),
 '>',1+current_setting('test.settlement_refs')::bigint,'control: the released settlement join scans group_members more than once per referenced member');
select cmp_ok(pg_temp.scans_during('f2020000-0000-4000-8000-000000000001',pg_temp.read_sql('scalar','pg_temp.old_get_group_expense_export_snapshot','f2020000-0000-4000-8000-0000000000b1')),
 '>',1+current_setting('test.expense_refs')::bigint,'control: the released expense subplans scan group_members more than once per referenced member');
select cmp_ok(pg_temp.rows_read_during('f2020000-0000-4000-8000-000000000001',pg_temp.read_sql('scalar','pg_temp.old_get_group_settlement_export_snapshot','f2020000-0000-4000-8000-0000000000b1')),
 '>',current_setting('test.settlement_refs')::bigint+current_setting('test.member_slack')::bigint,'control: the released settlement join exceeds the bound');
select cmp_ok(pg_temp.rows_read_during('f2020000-0000-4000-8000-000000000001',pg_temp.read_sql('scalar','pg_temp.old_get_group_expense_export_snapshot','f2020000-0000-4000-8000-0000000000b1')),
 '>',current_setting('test.expense_refs')::bigint+current_setting('test.member_slack')::bigint,'control: the released expense subplans exceed the bound');

-- Anonymous callers still have no execute right.
reset role;
set local role anon;
select throws_ok($$select * from public.get_group_settlements('f2020000-0000-4000-8000-0000000000b1')$$,'42501',null,'anon cannot run the settlement read');
select throws_ok($$select public.get_group_settlement_export_snapshot('f2020000-0000-4000-8000-0000000000b1')$$,'42501',null,'anon cannot run the settlement export');
select throws_ok($$select public.get_group_expense_export_snapshot('f2020000-0000-4000-8000-0000000000b1')$$,'42501',null,'anon cannot run the expense export');
reset role;

-- Archived history stays exportable, with the same result.
select set_config('request.jwt.claim.sub','f2020000-0000-4000-8000-000000000001',true);
select public.archive_group('f2020000-0000-4000-8000-0000000000b1');
set local role authenticated;
select is(pg_temp.capture(c.sub,pg_temp.read_sql(r.kind,r.new_function,c.group_id)),
          pg_temp.capture(c.sub,pg_temp.read_sql(r.kind,r.old_function,c.group_id)),
          r.label||' parity after archive: '||c.label)
from fence_callers c cross join fence_reads r where c.ord in (1,3,4,12) order by c.ord,r.ord;
reset role;

-- Ordering. Six rows per table, labelled by the last digit of their IDs. Row 5 is
-- dated last but created first, row 1 is created last but has the lowest ID, and
-- rows 3, 4, 6 and 7 tie on both. So dropping, reversing or swapping any key shows.
-- Insertion order is neither ascending nor descending. Only sequential scans are
-- allowed: the history cursor and (group_id, group_member_id) indexes return rows
-- already in the expected order, which hides a missing key. Replica mode keeps
-- created_at, which the insert triggers would overwrite.
select set_config('request.jwt.claim.sub','f2020000-0000-4000-8000-000000000001',true);
create temporary table fence_order(ord,n,dated,made) as values (1,4,'2026-02-02'::timestamptz,'2026-02-02'::timestamptz),(2,1,'2026-02-02','2026-02-03'),(3,7,'2026-02-02','2026-02-02'),
 (4,5,'2026-02-03','2026-02-01'),(5,3,'2026-02-02','2026-02-02'),(6,6,'2026-02-02','2026-02-02');
insert into public.groups(id,name,currency_code) values('f2020000-0000-4000-8000-0000000000b6','Fence order','AUD');
insert into public.group_members(id,group_id,display_name)
select ('f2020000-0000-4000-8000-00000000060'||n)::uuid,'f2020000-0000-4000-8000-0000000000b6','Order guest' from generate_series(1,5) n; set local session_replication_role=replica;
insert into public.settlements(id,group_id,paying_member_id,receiving_member_id,amount_minor,settled_at,created_at)
select ('f2020000-0000-4000-8000-00000000070'||n)::uuid,'f2020000-0000-4000-8000-0000000000b6','f2020000-0000-4000-8000-000000000601','f2020000-0000-4000-8000-000000000602',ord,dated,made from fence_order order by ord;
insert into public.expenses(id,group_id,description,total_amount_minor,status,occurred_at,created_at)
select ('f2020000-0000-4000-8000-00000000080'||n)::uuid,'f2020000-0000-4000-8000-0000000000b6','Order '||ord,15,'posted',dated,made from fence_order order by ord;
insert into public.expense_payers(expense_id,group_id,group_member_id,amount_minor)
select 'f2020000-0000-4000-8000-000000000805','f2020000-0000-4000-8000-0000000000b6',('f2020000-0000-4000-8000-00000000060'||n)::uuid,ord from unnest(array[3,5,1,4,2]) with ordinality x(n,ord) order by ord;
insert into public.expense_splits(expense_id,group_id,group_member_id,amount_minor)
select 'f2020000-0000-4000-8000-000000000805','f2020000-0000-4000-8000-0000000000b6',('f2020000-0000-4000-8000-00000000060'||n)::uuid,ord from unnest(array[2,5,3,1,4]) with ordinality x(n,ord) order by ord;
set local session_replication_role=origin; set local enable_indexscan=off; set local enable_indexonlyscan=off; set local enable_bitmapscan=off;
create function pg_temp.id_order(p_rows jsonb,p_key text) returns text language sql immutable as $$
select string_agg(right(r->>p_key,1),'' order by n) from jsonb_array_elements(p_rows) with ordinality x(r,n);
$$;
set local role authenticated;
select is(pg_temp.id_order(pg_temp.capture('f2020000-0000-4000-8000-000000000001',pg_temp.read_sql(r.kind,f.name,'f2020000-0000-4000-8000-0000000000b6'))->'result','settlement_id'),
 case r.ord when 1 then '517643' else '576431' end,f.name||' order')
from fence_reads r cross join lateral (values (1,r.new_function),(2,r.old_function)) f(n,name) where r.ord<3 order by r.ord,f.n;
select is(jsonb_build_array(pg_temp.id_order(v,'id'),pg_temp.id_order(v->0->'expense_payers','group_member_id'),pg_temp.id_order(v->0->'expense_splits','group_member_id')),'["517643","12345","12345"]'::jsonb,f.name||' order, with payers and splits')
from fence_reads r cross join lateral (values (1,r.new_function),(2,r.old_function)) f(n,name)
cross join lateral (select pg_temp.capture('f2020000-0000-4000-8000-000000000001',pg_temp.read_sql(r.kind,f.name,'f2020000-0000-4000-8000-0000000000b6'))->'result' as v) x where r.ord=3 order by f.n;
reset role;
select * from finish();
rollback;
