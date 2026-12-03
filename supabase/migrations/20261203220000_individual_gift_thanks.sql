alter table public.gifts add column thanked boolean;

create function public.respond_individual_gift(p_gift bigint, p_accept boolean)
returns text language plpgsql security definer set search_path='' as $$
declare
 v_status text;
begin
 v_status := public.respond_gift(p_gift, p_accept);
 if v_status = 'accepted' then
  update public.gifts set thanked = false
  where id = p_gift and receiver_id = auth.uid() and sender_id <> receiver_id;
 end if;
 return v_status;
end;
$$;

create function public.thank_gift(p_gift bigint)
returns void language plpgsql security definer set search_path='' as $$
declare
 v_user uuid := auth.uid();
 v_sender uuid;
begin
 if v_user is null or public.get_moderation_status() is distinct from 'allowed' then
  raise exception 'Accesso negato';
 end if;
 perform pg_advisory_xact_lock(44001);
 update public.gifts g set thanked = true
 where g.id = p_gift and g.receiver_id = v_user and g.sender_id <> v_user
   and g.status = 'accepted' and g.thanked = false
   and exists (select 1 from public.club_sessions s where s.id = g.session_id and s.ended_at is null)
 returning g.sender_id into v_sender;
 if not found then
  raise exception 'Ringraziamento non disponibile';
 end if;
 insert into public.messages(user_id, message)
 select v_user, '❤️ ' || receiver.username || ' ringrazia ' || sender.username || ' per il drink!'
 from public.profiles receiver cross join public.profiles sender
 where receiver.id = v_user and sender.id = v_sender;
end;
$$;

revoke all on function public.respond_individual_gift(bigint, boolean), public.thank_gift(bigint)
from public, anon, authenticated;
grant execute on function public.respond_individual_gift(bigint, boolean), public.thank_gift(bigint)
to authenticated;
