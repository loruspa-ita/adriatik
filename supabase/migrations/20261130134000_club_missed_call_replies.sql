begin;

alter table public.club_missed_calls add column reply_to bigint unique;

create function public.answer_club_missed_call(p_call bigint)
returns void language plpgsql security definer set search_path='' as $$
declare
 v_user uuid := auth.uid();
 v_call public.club_missed_calls%rowtype;
begin
 if v_user is null or public.get_moderation_status() is distinct from 'allowed' then
  raise exception 'Risposta non disponibile';
 end if;
 select r.* into v_call from public.club_missed_calls r
 join public.club_sessions s on s.id=r.session_id
 where r.id=p_call and r.receiver_id=v_user and r.reply_to is null
   and r.delivered_at is not null
   and r.created_at > clock_timestamp()-interval '2 minutes'
   and s.ended_at is null and (s.closing_at is null or s.closing_at > clock_timestamp())
 for share of r;
 if not found then raise exception 'Questo squillo non è più disponibile'; end if;
 if exists (
  select 1 from public.blocked_users b
  where (b.blocker_id=v_user and b.blocked_id=v_call.sender_id)
     or (b.blocker_id=v_call.sender_id and b.blocked_id=v_user)
 ) then raise exception 'Risposta non disponibile'; end if;

 insert into public.club_missed_calls(session_id,sender_id,receiver_id,reply_to)
 values(v_call.session_id,v_user,v_call.sender_id,v_call.id)
 on conflict (reply_to) do nothing;
end;
$$;

create function public.collect_club_missed_calls()
returns table(call_id bigint, sender_name text, is_reply boolean) language plpgsql security definer set search_path='' as $$
declare
 v_receiver uuid := auth.uid();
begin
 if v_receiver is null or public.can_access_club() is distinct from true then return; end if;
 return query
 with delivered as (
  update public.club_missed_calls r set delivered_at = clock_timestamp()
  from public.club_sessions s
  where r.receiver_id = v_receiver and r.delivered_at is null
   and r.session_id = s.id and s.ended_at is null
   and (s.closing_at is null or s.closing_at > clock_timestamp())
   and r.created_at > clock_timestamp() - interval '2 minutes'
   and not exists (
    select 1 from public.blocked_users b
    where (b.blocker_id = v_receiver and b.blocked_id = r.sender_id)
       or (b.blocker_id = r.sender_id and b.blocked_id = v_receiver)
   )
  returning r.id,r.sender_id,r.reply_to
 )
 select d.id,p.username::text,d.reply_to is not null from delivered d join public.profiles p on p.id=d.sender_id order by d.id;
end;
$$;

create or replace function public.receive_club_missed_calls()
returns table(sender_name text) language sql security definer set search_path='' as $$
 select r.sender_name from public.collect_club_missed_calls() r;
$$;

revoke all on function public.answer_club_missed_call(bigint), public.collect_club_missed_calls()
 from public, anon, authenticated, service_role;
grant execute on function public.answer_club_missed_call(bigint), public.collect_club_missed_calls()
 to authenticated;

commit;
