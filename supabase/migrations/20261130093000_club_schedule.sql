begin;

create extension if not exists pg_cron;

create table public.club_schedule (
 id boolean primary key default true check (id),
 opens_at timestamptz not null,
 closes_at timestamptz not null check (closes_at > opens_at),
 scheduled_by uuid not null references auth.users(id) on delete cascade,
 session_id bigint,
 status text not null default 'pending' check (status in ('pending', 'active', 'completed', 'missed'))
);

alter table public.club_schedule enable row level security;
revoke all on public.club_schedule from public, anon, authenticated;
grant select on public.club_schedule to authenticated;
create policy read_club_schedule_as_dj on public.club_schedule for select to authenticated
 using ((select public.is_admin()));

-- The DJ and the scheduled job use the same opening and closing operations.
CREATE OR REPLACE FUNCTION public.open_club_internal(p_actor uuid)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
    session_id bigint;
begin
    perform pg_advisory_xact_lock(44001);

    select id into session_id
    from public.club_sessions
    where ended_at is null;

    if session_id is null then
        insert into public.club_sessions (started_by)
        values (p_actor)
        returning id into session_id;
    end if;

    update public.club_settings
    set is_open = true,
        updated_at = now()
    where id = 1;

    return session_id;
end;
$function$
;
CREATE OR REPLACE FUNCTION public.close_club_internal()
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
    v_session bigint;
    v_gift public.gifts%rowtype;
begin

    perform pg_advisory_xact_lock(44001);

    select id into v_session
    from public.club_sessions
    where ended_at is null;

    if v_session is not null then

        for v_gift in

            select *
            from public.gifts
            where session_id = v_session
            and status = 'pending'
            for update

        loop

            if v_gift.is_free then

                update public.free_chupitos
                set status = 'available'
                where session_id = v_session
                and user_id = v_gift.sender_id;

            else

                update public.wallets
                set credits = credits + v_gift.price
                where user_id = v_gift.sender_id;

                if not found then
                    raise exception 'Portafoglio non trovato';
                end if;

            end if;

            update public.gifts
            set status = 'rejected',
                responded_at = now()
            where id = v_gift.id;

        end loop;

        update public.club_sessions
        set ended_at = now()
        where id = v_session;

    end if;

    update public.club_settings
    set is_open = false,
        updated_at = now()
    where id = 1;

end;
$function$
;

create or replace function public.open_club()
returns bigint language plpgsql security definer set search_path='' as $$
begin
 if not public.is_admin() then raise exception 'Accesso non autorizzato'; end if;
 return public.open_club_internal(auth.uid());
end;
$$;

create or replace function public.close_club()
returns void language plpgsql security definer set search_path='' as $$
begin
 if not public.is_admin() then raise exception 'Accesso non autorizzato'; end if;
 perform public.close_club_internal();
end;
$$;

create function public.rome_schedule_time(p_local timestamp)
returns timestamptz language plpgsql stable set search_path='' as $$
declare
 v_time timestamptz := p_local at time zone 'Europe/Rome';
begin
 if not isfinite(p_local) or v_time at time zone 'Europe/Rome' <> p_local
  or (v_time - interval '1 hour') at time zone 'Europe/Rome' = p_local
  or (v_time + interval '1 hour') at time zone 'Europe/Rome' = p_local then
  raise exception 'Scegli un orario univoco. Controlla il cambio tra ora solare e legale.';
 end if;
 return v_time;
end;
$$;

create function public.save_club_schedule(p_opens_local timestamp, p_closes_local timestamp)
returns void language plpgsql security definer set search_path='' as $$
declare
 v_open timestamptz;
 v_close timestamptz;
begin
 if not public.is_admin() then raise exception 'Accesso non autorizzato'; end if;
 v_open := public.rome_schedule_time(p_opens_local);
 v_close := public.rome_schedule_time(p_closes_local);
 if v_open is null or v_close is null or v_open <= clock_timestamp() or v_close <= v_open then
  raise exception 'Indica un orario futuro di apertura e una chiusura successiva.';
 end if;

 perform pg_advisory_xact_lock(44001);
 if exists (select 1 from public.club_schedule where status = 'active') then
  raise exception 'C’è già una serata programmata in corso.';
 end if;
 insert into public.club_schedule(id, opens_at, closes_at, scheduled_by)
 values (true, v_open, v_close, auth.uid())
 on conflict (id) do update set opens_at=excluded.opens_at, closes_at=excluded.closes_at,
 scheduled_by=excluded.scheduled_by, status='pending', session_id=null;
end;
$$;

create function public.cancel_club_schedule()
returns void language plpgsql security definer set search_path='' as $$
begin
 if not public.is_admin() then raise exception 'Accesso non autorizzato'; end if;
 perform pg_advisory_xact_lock(44001);
 delete from public.club_schedule where id and status in ('pending', 'active');
end;
$$;

create function public.run_club_schedule()
returns void language plpgsql security definer set search_path='' as $$
declare
 v_schedule public.club_schedule%rowtype;
 v_now timestamptz;
 v_session bigint;
begin
 perform pg_advisory_xact_lock(44001);
 v_now := clock_timestamp();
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

 select id into v_session from public.club_sessions where ended_at is null;
 if v_session is distinct from v_schedule.session_id then
  update public.club_schedule set status='completed' where id;
 elsif v_schedule.closes_at <= v_now then
  perform public.close_club_internal();
  update public.club_schedule set status='completed' where id;
 end if;
end;
$$;

revoke all on function public.open_club_internal(uuid), public.close_club_internal(),
 public.rome_schedule_time(timestamp), public.run_club_schedule(),
 public.save_club_schedule(timestamp,timestamp), public.cancel_club_schedule()
 from public, anon, authenticated, service_role;
grant execute on function public.save_club_schedule(timestamp,timestamp), public.cancel_club_schedule()
 to authenticated;

select cron.schedule('adriatika-club-schedule', '* * * * *', 'select public.run_club_schedule()');

commit;
