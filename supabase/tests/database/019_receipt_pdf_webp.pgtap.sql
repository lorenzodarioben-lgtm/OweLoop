begin;
select no_plan();
insert into auth.users(id,email) values
 ('a7777777-1111-4111-8111-111111111101','receipt-format-owner@example.test'),
 ('a7777777-1111-4111-8111-111111111102','receipt-format-reader@example.test');
select set_config('request.jwt.claim.sub','a7777777-1111-4111-8111-111111111102',true);select public.complete_profile('Format reader');
select set_config('request.jwt.claim.sub','a7777777-1111-4111-8111-111111111101',true);select public.complete_profile('Format owner');
insert into public.groups(id,name,currency_code) values('a7777777-1111-4111-8111-111111111100','Receipt formats','AUD');
insert into public.group_members(group_id,user_id,display_name) values('a7777777-1111-4111-8111-111111111100','a7777777-1111-4111-8111-111111111102','Reader');
select set_config('test.format_expense',(public.create_expense('a7777777-1111-4111-8111-111111111100','Format test',101,now(),
 jsonb_build_array(jsonb_build_object('member_id',m.id,'amount_minor',101)),jsonb_build_array(jsonb_build_object('member_id',m.id,'amount_minor',101)),gen_random_uuid())).id::text,true)
 from public.group_members m where m.user_id=auth.uid();
create function pg_temp.receipt_bucket_types() returns text[] language plpgsql as $$
declare t text[];
begin
 if to_regclass('storage.buckets') is null then return null; end if;
 execute 'select allowed_mime_types from storage.buckets where id=''oweloop-receipts''' into t;
 return t;
end $$;
select case when pg_temp.receipt_bucket_types() is null then skip('Storage schema or receipt bucket absent in this database',1)
 else is(pg_temp.receipt_bucket_types(),array['image/png','image/jpeg','image/webp','application/pdf'],'private bucket accepts exactly the four receipt types') end;

-- Table constraint (as the owner role, bypassing the RPC).
select lives_ok($$insert into public.expense_receipts(id,expense_id,group_id,object_key,sha256,mime_type,size_bytes,created_by)
 values('a7777777-1111-4111-8111-111111111190',current_setting('test.format_expense')::uuid,'a7777777-1111-4111-8111-111111111100','constraint/webp.webp',repeat('a',64),'image/webp',10,null)$$,'constraint admits WebP');
select lives_ok($$insert into public.expense_receipts(id,expense_id,group_id,object_key,sha256,mime_type,size_bytes,created_by)
 values('a7777777-1111-4111-8111-111111111191',current_setting('test.format_expense')::uuid,'a7777777-1111-4111-8111-111111111100','constraint/pdf.pdf',repeat('a',64),'application/pdf',10,null)$$,'constraint admits PDF');
select throws_ok($$insert into public.expense_receipts(id,expense_id,group_id,object_key,sha256,mime_type,size_bytes,created_by)
 values(gen_random_uuid(),current_setting('test.format_expense')::uuid,'a7777777-1111-4111-8111-111111111100','constraint/gif.gif',repeat('a',64),'image/gif',10,null)$$,'23514',null,'constraint rejects other image types');
select throws_ok($$insert into public.expense_receipts(id,expense_id,group_id,object_key,sha256,mime_type,size_bytes,created_by)
 values(gen_random_uuid(),current_setting('test.format_expense')::uuid,'a7777777-1111-4111-8111-111111111100','constraint/html.html',repeat('a',64),'text/html',10,null)$$,'23514',null,'constraint rejects active document types');
delete from public.expense_receipts where id in ('a7777777-1111-4111-8111-111111111190','a7777777-1111-4111-8111-111111111191');

-- Anonymous callers cannot reserve any type.
set local role anon;
select throws_ok($$select public.reserve_expense_receipt(gen_random_uuid(),current_setting('test.format_expense')::uuid,repeat('0',64),'application/pdf',100)$$,'42501',null,'anonymous cannot reserve a PDF');
reset role;

-- Uploader reserves both new types with type-derived opaque keys.
set local role authenticated;
select set_config('request.jwt.claim.sub','a7777777-1111-4111-8111-111111111101',true);
select is((public.reserve_expense_receipt('a7777777-1111-4111-8111-111111111110',current_setting('test.format_expense')::uuid,repeat('0',64),'image/webp',100)).object_key,
 current_setting('test.format_expense')||'/a7777777-1111-4111-8111-111111111110.webp','WebP intent gets an opaque .webp key');
select is((public.reserve_expense_receipt('a7777777-1111-4111-8111-111111111111',current_setting('test.format_expense')::uuid,repeat('1',64),'application/pdf',4194304)).object_key,
 current_setting('test.format_expense')||'/a7777777-1111-4111-8111-111111111111.pdf','PDF intent at the size bound gets an opaque .pdf key');
select is((public.reserve_expense_receipt('a7777777-1111-4111-8111-111111111112',current_setting('test.format_expense')::uuid,repeat('2',64),'image/jpeg',100)).object_key,
 current_setting('test.format_expense')||'/a7777777-1111-4111-8111-111111111112.jpg','JPEG keys are unchanged');
select is((public.reserve_expense_receipt('a7777777-1111-4111-8111-111111111113',current_setting('test.format_expense')::uuid,repeat('3',64),'image/png',100)).object_key,
 current_setting('test.format_expense')||'/a7777777-1111-4111-8111-111111111113.png','PNG keys are unchanged');
select lives_ok($$select public.reserve_expense_receipt('a7777777-1111-4111-8111-111111111111',current_setting('test.format_expense')::uuid,repeat('1',64),'application/pdf',4194304)$$,'same PDF intent replay');
select throws_ok($$select public.reserve_expense_receipt('a7777777-1111-4111-8111-111111111111',current_setting('test.format_expense')::uuid,repeat('1',64),'image/webp',4194304)$$,'P0001','Receipt identity is unavailable','identity binds declared type');
select throws_ok($$select public.reserve_expense_receipt(gen_random_uuid(),current_setting('test.format_expense')::uuid,repeat('0',64),'application/pdf',4194305)$$,'P0001','Invalid receipt','PDF size bound enforced');
select throws_ok($$select public.reserve_expense_receipt(gen_random_uuid(),current_setting('test.format_expense')::uuid,repeat('0',64),'image/gif',100)$$,'P0001','Invalid receipt','GIF rejected');
select throws_ok($$select public.reserve_expense_receipt(gen_random_uuid(),current_setting('test.format_expense')::uuid,repeat('0',64),'application/x-pdf',100)$$,'P0001','Invalid receipt','PDF alias rejected');
select throws_ok($$select public.reserve_expense_receipt(gen_random_uuid(),current_setting('test.format_expense')::uuid,repeat('0',64),'text/html',100)$$,'P0001','Invalid receipt','HTML rejected');
select throws_ok($$select public.finish_expense_receipt('a7777777-1111-4111-8111-111111111111',auth.uid(),false)$$,'42501',null,'uploader cannot confirm an unchecked PDF');

-- Another current member sees neither pending intent and cannot delete them.
select set_config('request.jwt.claim.sub','a7777777-1111-4111-8111-111111111102',true);
select is(jsonb_array_length(public.get_expense_receipts(current_setting('test.format_expense')::uuid)->'receipts'),0,'member cannot read pending WebP or PDF');
select throws_ok($$select public.delete_expense_receipt('a7777777-1111-4111-8111-111111111111')$$,'P0001','Receipt deletion is unavailable','member cannot delete uploader PDF');
select throws_ok($$select public.reserve_expense_receipt(gen_random_uuid(),current_setting('test.format_expense')::uuid,repeat('0',64),'image/svg+xml',100)$$,'P0001','Invalid receipt','member cannot reserve SVG');

-- An outsider is denied before the type is considered.
select set_config('request.jwt.claim.sub','a7777777-1111-4111-8111-111111111199',true);
select throws_ok($$select public.reserve_expense_receipt(gen_random_uuid(),current_setting('test.format_expense')::uuid,repeat('0',64),'application/pdf',100)$$,'P0001','Receipt upload is unavailable','outsider cannot reserve a PDF');
select is((select count(*) from public.expense_receipts),0::bigint,'outsider metadata hidden by RLS');
reset role;

-- Only the trusted gateway completes; then current members read both formats.
set local role service_role;
select lives_ok($$select public.finish_expense_receipt('a7777777-1111-4111-8111-111111111110','a7777777-1111-4111-8111-111111111101',false)$$,'gateway completes WebP');
select lives_ok($$select public.finish_expense_receipt('a7777777-1111-4111-8111-111111111111','a7777777-1111-4111-8111-111111111101',false)$$,'gateway completes PDF');
select throws_ok($$select public.claim_stale_receipt('a7777777-1111-4111-8111-111111111111',now())$$,'P0001','Receipt is not stale','cleanup never claims a ready PDF');
reset role;
set local role authenticated;
select set_config('request.jwt.claim.sub','a7777777-1111-4111-8111-111111111102',true);
select is((select array_agg(r->>'mime_type' order by r->>'mime_type') from jsonb_array_elements(public.get_expense_receipts(current_setting('test.format_expense')::uuid)->'receipts') r),
 array['application/pdf','image/webp'],'member reads ready WebP and PDF only');
select set_config('request.jwt.claim.sub','a7777777-1111-4111-8111-111111111101',true);
select lives_ok($$select public.delete_expense_receipt('a7777777-1111-4111-8111-111111111111')$$,'uploader may delete a ready PDF');
select is((select state from public.expense_receipts where id='a7777777-1111-4111-8111-111111111111'),'deleting','PDF delete revokes reads first');
reset role;
select is((select count(*) from public.expenses where group_id='a7777777-1111-4111-8111-111111111100'),1::bigint,'new formats never create ledger expenses');
select * from finish();
rollback;
