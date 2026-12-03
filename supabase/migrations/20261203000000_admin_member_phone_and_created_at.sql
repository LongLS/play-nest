-- Restrict full member phone numbers to the active Membership Admin role.
begin;

create or replace function public.admin_member_list(
  p_search text default null,p_active boolean default null,p_from timestamptz default null,p_to timestamptz default null,
  p_min_points int default null,p_max_points int default null,p_returning boolean default null,p_page int default 1,p_page_size int default 20)
returns jsonb language plpgsql security definer set search_path=public as $$
declare v_offset int; v_total bigint; v_rows jsonb;
begin
  if public.membership_role() is distinct from 'manager'::public.staff_role then
    raise exception 'Chỉ Admin được xem danh sách thành viên' using errcode = '42501';
  end if;
  p_page:=greatest(coalesce(p_page,1),1); p_page_size:=least(greatest(coalesce(p_page_size,20),1),100); v_offset:=(p_page-1)*p_page_size;
  select count(*) into v_total from public.members m where not m.is_demo
    and (p_search is null or p_search='' or m.member_code ilike '%'||p_search||'%' or coalesce(m.display_name,'') ilike '%'||p_search||'%')
    and (p_active is null or m.active=p_active) and (p_from is null or m.created_at>=p_from) and (p_to is null or m.created_at<p_to)
    and (p_min_points is null or m.available_points>=p_min_points) and (p_max_points is null or m.available_points<=p_max_points)
    and (p_returning is null or (m.visit_count>1)=p_returning);
  select coalesce(jsonb_agg(to_jsonb(x)),'[]'::jsonb) into v_rows from (
    select m.id,m.member_code,m.display_name,
      nullif(m.phone_encrypted,'ANONYMIZED') as phone,
      public.mask_phone(nullif(m.phone_encrypted,'ANONYMIZED')) as masked_phone,
      m.available_points,m.pending_points,m.visit_count,
      coalesce((select sum(e.eligible_amount) from public.earn_requests e where e.member_id=m.id and e.status='approved'),0) total_spend,
      (select max(e.occurred_at) from public.earn_requests e where e.member_id=m.id and e.status='approved') last_visit_at,
      m.active,m.phone_verified_at,m.created_at
    from public.members m where not m.is_demo
      and (p_search is null or p_search='' or m.member_code ilike '%'||p_search||'%' or coalesce(m.display_name,'') ilike '%'||p_search||'%')
      and (p_active is null or m.active=p_active) and (p_from is null or m.created_at>=p_from) and (p_to is null or m.created_at<p_to)
      and (p_min_points is null or m.available_points>=p_min_points) and (p_max_points is null or m.available_points<=p_max_points)
      and (p_returning is null or (m.visit_count>1)=p_returning)
    order by m.created_at desc limit p_page_size offset v_offset) x;
  return jsonb_build_object('rows',v_rows,'total',v_total,'page',p_page,'page_size',p_page_size);
end $$;

create or replace function public.admin_member_detail(p_member_id uuid)
returns jsonb language plpgsql security definer set search_path=public as $$
declare v_member jsonb;
begin
  if public.membership_role() is distinct from 'manager'::public.staff_role then
    raise exception 'Chỉ Admin được xem chi tiết thành viên' using errcode = '42501';
  end if;
  select jsonb_build_object('id',m.id,'member_code',m.member_code,'display_name',m.display_name,
    'phone',nullif(m.phone_encrypted,'ANONYMIZED'),'masked_phone',public.mask_phone(nullif(m.phone_encrypted,'ANONYMIZED')),
    'available_points',m.available_points,'pending_points',m.pending_points,'visit_count',m.visit_count,'active',m.active,'phone_verified_at',m.phone_verified_at,'phone_verification_method',m.phone_verification_method,'created_at',m.created_at,
    'visits',coalesce((select jsonb_agg(to_jsonb(v) order by v.occurred_at desc) from (select e.id,e.invoice_code,e.occurred_at,e.eligible_amount,e.points,e.status,e.review_reason from public.earn_requests e where e.member_id=m.id order by e.occurred_at desc limit 100) v),'[]'::jsonb),
    'ledger',coalesce((select jsonb_agg(to_jsonb(l) order by l.created_at desc) from (select p.type,p.points_delta,p.balance_after,p.reason,p.expires_at,p.created_at from public.point_ledger p where p.member_id=m.id order by p.created_at desc limit 100) l),'[]'::jsonb),
    'redemptions',coalesce((select jsonb_agg(to_jsonb(r) order by r.redeemed_at desc) from (select d.id,w.name reward_name,d.points_spent,d.verification_method,d.redeemed_at,u.display_name staff_name from public.redemptions d join public.rewards w on w.id=d.reward_id join public.program_users u on u.user_id=d.redeemed_by where d.member_id=m.id order by d.redeemed_at desc limit 100) r),'[]'::jsonb),
    'audit',coalesce((select jsonb_agg(to_jsonb(a) order by a.created_at desc) from (select action,details,created_at from public.membership_audit_log where entity_id=m.id::text order by created_at desc limit 100) a),'[]'::jsonb)) into v_member
  from public.members m where m.id=p_member_id;
  if v_member is null then raise exception 'Không tìm thấy thành viên'; end if;
  return v_member;
end $$;

revoke execute on function public.admin_member_list(text,boolean,timestamptz,timestamptz,int,int,boolean,int,int),
  public.admin_member_detail(uuid) from public,anon;
grant execute on function public.admin_member_list(text,boolean,timestamptz,timestamptz,int,int,boolean,int,int),
  public.admin_member_detail(uuid) to authenticated;

commit;
