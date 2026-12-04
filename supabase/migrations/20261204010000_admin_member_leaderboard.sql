begin;

create or replace function public.admin_member_leaderboard(p_rank_by text)
returns table (place bigint, member_code text, display_name text, score bigint)
language plpgsql stable security definer
set search_path = public
as $$
begin
  if public.membership_role() is distinct from 'manager'::public.staff_role then
    raise exception 'Chỉ Admin được xem bảng xếp hạng thành viên' using errcode = '42501';
  end if;

  if p_rank_by is null or p_rank_by not in ('points', 'returns') then
    raise exception 'Kiểu xếp hạng không hợp lệ' using errcode = '22023';
  end if;

  return query
  with scores as (
    select m.member_code, m.display_name, m.available_points::bigint as score
    from public.members m
    where p_rank_by = 'points' and m.active and not m.is_demo and m.available_points > 0

    union all

    select m.member_code, m.display_name, count(*) - 1 as score
    from public.members m
    join public.earn_requests e on e.member_id = m.id and e.status = 'approved'
    where p_rank_by = 'returns' and m.active and not m.is_demo
    group by m.id, m.member_code, m.display_name
    having count(*) > 1
  ), ranked as (
    select rank() over (order by s.score desc) as place, s.member_code, s.display_name, s.score
    from scores s
  )
  select r.place, r.member_code, r.display_name, r.score
  from ranked r
  order by r.place, r.member_code
  limit 10;
end;
$$;

revoke all on function public.admin_member_leaderboard(text) from public, anon;
grant execute on function public.admin_member_leaderboard(text) to authenticated;

commit;
