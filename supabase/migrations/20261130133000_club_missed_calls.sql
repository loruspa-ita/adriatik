begin;

create table public.club_missed_calls (
 id bigint generated always as identity primary key,
 session_id bigint not null references public.club_sessions(id),
 sender_id uuid not null references public.profiles(id) on delete cascade,
 receiver_id uuid not null references public.profiles(id) on delete cascade,
 created_at timestamptz not null default clock_timestamp(),
 delivered_at timestamptz,
 check (sender_id <> receiver_id)
);
create index club_missed_calls_by_sender on public.club_missed_calls(sender_id, created_at);
create index club_missed_calls_pending on public.club_missed_calls(receiver_id, session_id, id)
 where delivered_at is null;
alter table public.club_missed_calls enable row level security;
revoke all on public.club_missed_calls from public, anon, authenticated;
grant select on public.club_missed_calls to authenticated;
create policy read_received_missed_calls on public.club_missed_calls
 for select to authenticated using (
 receiver_id = (select auth.uid()) and (select public.can_access_club())
 and not exists (
  select 1 from public.blocked_users b where b.blocker_id = receiver_id and b.blocked_id = sender_id
 )
);
alter publication supabase_realtime add table public.club_missed_calls;

create function public.send_club_missed_call(p_receiver uuid)
returns void language plpgsql security definer set search_path='' as $$
declare
 v_sender uuid := auth.uid();
 v_session bigint;
 v_now timestamptz;
begin
 if v_sender is null or p_receiver is null or p_receiver = v_sender
    or public.get_moderation_status() is distinct from 'allowed' then
  raise exception 'Squillo non disponibile';
 end if;

 perform pg_advisory_xact_lock(hashtext('adriatika-missed-call'), hashtext(v_sender::text));
 v_now := clock_timestamp();
 select id into v_session from public.club_sessions
 where ended_at is null and (closing_at is null or closing_at > v_now);
 if v_session is null then raise exception 'La discoteca è chiusa'; end if;
 if not exists (select 1 from public.profiles where id = p_receiver)
 or exists (
  select 1 from public.blocked_users b
  where (b.blocker_id = v_sender and b.blocked_id = p_receiver)
     or (b.blocker_id = p_receiver and b.blocked_id = v_sender)
 ) or exists (
  select 1 from public.moderation_actions m
  where m.user_id = p_receiver and m.revoked_at is null
  and (m.action_type = 'ban' or (m.action_type = 'kick' and m.session_id = v_session))
 ) then raise exception 'Questa persona non è disponibile'; end if;

 if exists (
  select 1 from public.club_missed_calls r where r.sender_id = v_sender
  and r.receiver_id = p_receiver and r.created_at > v_now - interval '30 seconds'
 ) or (
  select count(*) from public.club_missed_calls r where r.sender_id = v_sender
  and r.created_at > v_now - interval '1 minute'
 ) >= 5 then
  raise exception 'Aspetta un po’ prima di fare un altro squillo';
 end if;

 delete from public.club_missed_calls where sender_id = v_sender
  and created_at < v_now - interval '2 minutes';
 insert into public.club_missed_calls(session_id,sender_id,receiver_id,created_at)
 values(v_session,v_sender,p_receiver,v_now);
end;
$$;

create function public.receive_club_missed_calls()
returns table(sender_name text) language plpgsql security definer set search_path='' as $$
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
  returning r.id,r.sender_id
 )
 select p.username::text from delivered d join public.profiles p on p.id=d.sender_id order by d.id;
end;
$$;

revoke all on function public.send_club_missed_call(uuid), public.receive_club_missed_calls()
 from public, anon, authenticated, service_role;
grant execute on function public.send_club_missed_call(uuid), public.receive_club_missed_calls() to authenticated;

commit;
