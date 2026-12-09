-- Link lịch ICS đọc thẻ qua calendar_token mà không cần khóa quản trị (service role).
-- Hàm chạy với quyền chủ sở hữu nhưng chỉ trả đúng các thẻ của người có token đó.
create or replace function public.calendar_cards(p_token uuid)
returns table (id bigint, card_id text, nickname text, last4 text, statement_day int, due_day int)
language sql stable security definer set search_path = public as
$$
  select uc.id, uc.card_id, uc.nickname, uc.last4, uc.statement_day, uc.due_day
  from user_cards uc
  join profiles p on p.id = uc.user_id
  where p.calendar_token = p_token
$$;

revoke all on function public.calendar_cards(uuid) from public;
grant execute on function public.calendar_cards(uuid) to anon, authenticated;
