begin;
-- ADR 0020 extends ADR 0016 to WebP images and PDF documents. The trusted gateway
-- still sniffs content; this allow-list binds what an intent may declare.
alter table public.expense_receipts drop constraint expense_receipts_mime_type_check;
alter table public.expense_receipts add constraint expense_receipts_mime_type_check
 check(mime_type in ('image/png','image/jpeg','image/webp','application/pdf'));

create or replace function public.reserve_expense_receipt(p_receipt_id uuid,p_expense_id uuid,p_sha256 text,p_mime_type text,p_size_bytes integer)
returns public.expense_receipts language plpgsql security definer set search_path=pg_catalog as $$
declare e public.expenses; g public.groups; r public.expense_receipts;
begin
 select * into e from public.expenses where id=p_expense_id;
 select * into g from public.groups where id=e.group_id for update;
 if e.id is null or not app_private.is_active_group_member(e.group_id,auth.uid())
   or not exists(select 1 from public.profiles where id=auth.uid() and onboarding_completed_at is not null)
   or g.archived_at is not null or e.status<>'posted' then raise exception 'Receipt upload is unavailable'; end if;
 if p_receipt_id is null or p_sha256 is null or p_sha256 !~ '^[0-9a-f]{64}$'
   or p_mime_type is null or p_mime_type not in ('image/png','image/jpeg','image/webp','application/pdf')
   or p_size_bytes is null or p_size_bytes not between 1 and 4194304 then raise exception 'Invalid receipt'; end if;
 -- Global ID lock prevents concurrent cross-group reuse of one upload identity.
 perform pg_advisory_xact_lock(hashtextextended('receipt:'||p_receipt_id::text,0));
 select * into r from public.expense_receipts where id=p_receipt_id;
 if found then
   if r.created_by is distinct from auth.uid() or r.expense_id<>p_expense_id or r.sha256<>p_sha256
     or r.mime_type<>p_mime_type or r.size_bytes<>p_size_bytes or r.state not in ('pending','ready') then raise exception 'Receipt identity is unavailable'; end if;
   return r;
 end if;
 if (select count(*) from public.expense_receipts where expense_id=e.id and state<>'deleted')>=20 then raise exception 'Expense receipt limit reached'; end if;
 insert into public.expense_receipts(id,expense_id,group_id,object_key,sha256,mime_type,size_bytes,created_by)
 values(p_receipt_id,e.id,e.group_id,e.id::text||'/'||p_receipt_id::text||case p_mime_type
   when 'image/png' then '.png' when 'image/jpeg' then '.jpg' when 'image/webp' then '.webp' when 'application/pdf' then '.pdf' end,
   p_sha256,p_mime_type,p_size_bytes,auth.uid()) returning * into r;
 insert into public.receipt_events(receipt_id,group_id,event_type,actor_id) values(r.id,r.group_id,'reserved',auth.uid());
 return r;
end;
$$;
revoke all on function public.reserve_expense_receipt(uuid,uuid,text,text,integer) from public,anon;
grant execute on function public.reserve_expense_receipt(uuid,uuid,text,text,integer) to authenticated;

-- Widen only the bucket configuration the previous migration created. Any other
-- configuration (public, unbounded, or a different type list) stops the upgrade.
do $$ begin
 if to_regclass('storage.buckets') is not null then
   insert into storage.buckets(id,name,public,file_size_limit,allowed_mime_types)
   values('oweloop-receipts','oweloop-receipts',false,4194304,array['image/png','image/jpeg','image/webp','application/pdf']) on conflict(id) do nothing;
   update storage.buckets set allowed_mime_types=array['image/png','image/jpeg','image/webp','application/pdf']
    where id='oweloop-receipts' and not public and file_size_limit=4194304 and allowed_mime_types=array['image/png','image/jpeg'];
   if exists(select 1 from storage.buckets where id='oweloop-receipts' and (public or file_size_limit is null or file_size_limit>4194304
      or allowed_mime_types is distinct from array['image/png','image/jpeg','image/webp','application/pdf'])) then
     raise exception 'Existing receipt bucket configuration is unsafe';
   end if;
 end if;
end $$;
commit;
