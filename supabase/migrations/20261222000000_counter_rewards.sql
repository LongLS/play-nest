-- Only the checked counter flow may call the legacy debit helper.
revoke execute on function public.redeem_reward(uuid,uuid,text,text) from public,anon,authenticated;

create function public.counter_rewards(p_member_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  member public.members;
  gifts jsonb;
begin
  if public.membership_role() is null then raise exception 'Cần đăng nhập nhân viên'; end if;
  perform public.process_member_point_expiry(p_member_id);
  select * into member from public.members where id=p_member_id and active;
  if not found then raise exception 'Thành viên không hoạt động'; end if;
  select jsonb_agg(jsonb_build_object(
    'id',r.id,'name',r.name,'cost',r.points_cost,'conditions',r.conditions,
    'requires_code',coalesce(r.voucher_value,0)>0 or r.name ilike '%voucher%'
  ) order by r.points_cost,r.name) into gifts
  from public.rewards r
  where r.active and r.archived_at is null
    and (r.starts_at is null or r.starts_at<=now())
    and (r.ends_at is null or r.ends_at>now())
    and (r.stock_limit is null or r.stock_limit > (
      select count(*) from public.redemptions d where d.reward_id=r.id and d.status in ('pending','fulfilled')))
    and (r.per_member_limit is null or r.per_member_limit > (
      select count(*) from public.redemptions d where d.reward_id=r.id and d.member_id=member.id
        and d.status in ('pending','fulfilled')));
  return jsonb_build_object('balance',member.available_points,'gifts',coalesce(gifts,'[]'::jsonb));
end $$;

create function public.counter_redeem(p_member_id uuid,p_reward_id uuid,p_cost int,p_invoice text,p_program text)
returns int language plpgsql security definer set search_path = '' as $$
declare
  invoice text := nullif(upper(trim(p_invoice)),'');
  promo text := nullif(trim(p_program),'');
  settings public.program_settings;
  catalog jsonb;
  gift jsonb;
  receipt uuid;
begin
  if not public.is_program_staff(auth.uid()) then raise exception 'Không có quyền đổi quà'; end if;
  if invoice is null or length(invoice)>80 then raise exception 'Mã hóa đơn không hợp lệ'; end if;
  perform pg_advisory_xact_lock(hashtextextended(invoice,0));
  select * into strict settings from public.program_settings where id=true;
  if promo is not null and not settings.allow_voucher_with_promotions then
    raise exception 'Không áp dụng cùng combo hoặc khuyến mãi';
  end if;
  if (select count(*) from public.redemptions where booking_code=invoice and status='fulfilled')
      >=settings.max_vouchers_per_booking then raise exception 'Hóa đơn đã đạt giới hạn đổi quà'; end if;
  perform 1 from public.members where id=p_member_id for update;
  perform 1 from public.rewards where id=p_reward_id for update;
  catalog := public.counter_rewards(p_member_id);
  select item into gift from jsonb_array_elements(catalog->'gifts') item where item->>'id'=p_reward_id::text;
  if gift is null or (gift->>'cost')::int is distinct from p_cost then
    raise exception 'Quà hoặc mức điểm đã thay đổi. Vui lòng tra cứu lại.';
  end if;
  if (gift->>'requires_code')::boolean then raise exception 'Voucher cần mã từ PlayNest Club'; end if;
  if exists(select 1 from public.redemptions where booking_code=invoice and member_id=p_member_id
    and reward_id=p_reward_id and status='fulfilled') then raise exception 'Quà đã trao trên hóa đơn này'; end if;
  receipt := public.redeem_reward(p_member_id,p_reward_id,'Tại quầy','Khách đồng ý đổi quà · '||invoice);
  update public.redemptions set status='fulfilled',fulfilled_by=auth.uid(),fulfilled_at=now(),
    booking_code=invoice,applied_program=promo where id=receipt;
  return (catalog->>'balance')::int-p_cost;
end $$;

revoke all on function public.counter_rewards(uuid),public.counter_redeem(uuid,uuid,int,text,text) from public,anon;
grant execute on function public.counter_rewards(uuid),public.counter_redeem(uuid,uuid,int,text,text) to authenticated;
notify pgrst,'reload schema';
