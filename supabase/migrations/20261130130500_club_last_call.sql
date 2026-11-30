begin;

alter table public.club_sessions
 add column closing_at timestamptz,
 add column closing_by uuid;

create table public.last_call_claims (
 session_id bigint references public.club_sessions(id),
 user_id uuid references public.profiles(id) on delete cascade,
 primary key (session_id, user_id)
);
alter table public.last_call_claims enable row level security;
revoke all on public.last_call_claims from public, anon, authenticated;
grant select on public.last_call_claims to authenticated;
create policy read_own_last_call_claim on public.last_call_claims
 for select to authenticated using (user_id = (select auth.uid()));

create function public.begin_last_call(p_actor uuid, p_starts_at timestamptz)
returns timestamptz language plpgsql set search_path='' as $$
declare
 v_deadline timestamptz;
begin
 perform pg_advisory_xact_lock(44001);
 update public.club_sessions
 set closing_at = p_starts_at + interval '10 minutes', closing_by = p_actor
 where ended_at is null and closing_at is null
 returning closing_at into v_deadline;
 if v_deadline is null then
  select closing_at into v_deadline from public.club_sessions where ended_at is null;
 end if;
 return v_deadline;
end;
$$;

create function public.start_last_call()
returns timestamptz language plpgsql security definer set search_path='' as $$
begin
 if not public.is_admin() then raise exception 'Accesso non autorizzato'; end if;
 return public.begin_last_call(auth.uid(), clock_timestamp());
end;
$$;

create or replace function public.close_club()
returns void language plpgsql security definer set search_path='' as $$
begin
 perform public.start_last_call();
end;
$$;

create function public.claim_last_call_chupito(p_session bigint)
returns void language plpgsql security definer set search_path='' as $$
declare
 v_user uuid := auth.uid();
 v_session public.club_sessions%rowtype;
 v_product bigint;
 v_gift bigint;
begin
 if v_user is null or public.can_access_club() is distinct from true then
  raise exception 'Accesso negato';
 end if;
 perform pg_advisory_xact_lock(44001);
 select * into v_session from public.club_sessions where ended_at is null;
 if v_session.id is distinct from p_session or v_session.closing_at is null or v_session.closing_at <= clock_timestamp() then
  raise exception 'Il giro di chiusura è terminato';
 end if;
 select id into v_product from public.products where name = 'Chupito' and active;
 if not found then raise exception 'Chupito non disponibile'; end if;

 insert into public.last_call_claims(session_id, user_id) values (v_session.id, v_user)
 on conflict do nothing;
 if not found then raise exception 'Hai già ritirato il tuo chupito'; end if;

 insert into public.gifts(sender_id, receiver_id, product_id, price, status, session_id, is_free)
 values(v_session.closing_by, v_user, v_product, 0, 'pending', v_session.id, false)
 returning id into v_gift;
 update public.gifts set status='accepted', responded_at=now() where id=v_gift;
end;
$$;

create or replace function public.run_club_schedule()
returns void language plpgsql security definer set search_path='' as $$
declare
 v_schedule public.club_schedule%rowtype;
 v_now timestamptz;
 v_session bigint;
 v_deadline timestamptz;
begin
 perform pg_advisory_xact_lock(44001);
 v_now := clock_timestamp();

 select id, closing_at into v_session, v_deadline from public.club_sessions where ended_at is null;
 if v_deadline <= v_now then
  perform public.close_club_internal();
  v_session := null;
 end if;

 select * into v_schedule from public.club_schedule where id and status in ('pending', 'active');
 if not found then return; end if;

 if v_schedule.status = 'pending' then
  if v_schedule.closes_at <= v_now or not exists (
   select 1 from public.admins where user_id=v_schedule.scheduled_by
  ) then
   update public.club_schedule set status='missed' where id;
  elsif v_schedule.opens_at <= v_now then
   v_session := public.open_club_internal(v_schedule.scheduled_by);
   update public.club_schedule set status='active', session_id=v_session where id;
  end if;
  return;
 end if;

 if v_session is distinct from v_schedule.session_id then
  update public.club_schedule set status='completed' where id;
 elsif v_schedule.closes_at <= v_now and v_deadline is null then
  v_deadline := public.begin_last_call(v_schedule.scheduled_by, v_schedule.closes_at);
  if v_deadline <= v_now then
   perform public.close_club_internal();
   update public.club_schedule set status='completed' where id;
  end if;
 end if;
end;
$$;

revoke all on function public.begin_last_call(uuid,timestamptz),
 public.start_last_call(), public.claim_last_call_chupito(bigint)
 from public, anon, authenticated, service_role;
grant execute on function public.start_last_call(), public.claim_last_call_chupito(bigint) to authenticated;

select cron.schedule('adriatika-club-schedule', '5 seconds', 'select public.run_club_schedule()');

commit;
