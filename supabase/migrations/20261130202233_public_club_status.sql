create or replace function public.get_public_club_status()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
 select jsonb_build_object(
   'is_open', settings.is_open,
   'next_opening', case when not settings.is_open then public.get_next_club_opening() end
 )
 from public.club_settings as settings
 where settings.id = 1;
$$;

revoke all on function public.get_public_club_status() from public, anon, authenticated;
grant execute on function public.get_public_club_status() to anon, authenticated;
