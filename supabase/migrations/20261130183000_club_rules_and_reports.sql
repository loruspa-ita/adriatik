create table public.club_rules_acceptances (
    user_id uuid not null references auth.users(id) on delete cascade,
    rules_version text not null,
    accepted_at timestamptz not null default now(),
    primary key (user_id, rules_version)
);

alter table public.club_rules_acceptances enable row level security;
revoke all on public.club_rules_acceptances from anon, authenticated;
grant select on public.club_rules_acceptances to authenticated;
create policy "Read own rules acceptance" on public.club_rules_acceptances
    for select to authenticated using ((select auth.uid()) = user_id);

create function public.accept_club_rules(p_version text) returns void
language plpgsql security definer set search_path = ''
as $$
begin
    if auth.uid() is null or p_version is distinct from '2026-11-30' then
        raise exception 'Aggiorna la pagina e accetta il regolamento corrente';
    end if;
    insert into public.club_rules_acceptances (user_id, rules_version)
    values (auth.uid(), p_version) on conflict do nothing;
end;
$$;
revoke all on function public.accept_club_rules(text) from public, anon;
grant execute on function public.accept_club_rules(text) to authenticated;

create function public.record_signup_club_rules() returns trigger
language plpgsql security definer set search_path = ''
as $$
begin
    if new.raw_user_meta_data ->> 'club_rules_version' = '2026-11-30' then
        insert into public.club_rules_acceptances (user_id, rules_version)
        values (new.id, '2026-11-30') on conflict do nothing;
    end if;
    return new;
end;
$$;
revoke all on function public.record_signup_club_rules() from public, anon, authenticated;
create trigger record_signup_club_rules after insert on auth.users
for each row execute function public.record_signup_club_rules();

create function public.require_club_rules_for_chat() returns trigger
language plpgsql security definer set search_path = ''
as $$
begin
    if auth.uid() is not null and not exists (
        select 1 from public.club_rules_acceptances
        where user_id = auth.uid() and rules_version = '2026-11-30'
    ) then
        raise exception 'Accetta il regolamento di Adriatika prima di scrivere in chat';
    end if;
    return new;
end;
$$;
revoke all on function public.require_club_rules_for_chat() from public, anon, authenticated;
create trigger require_rules_public_chat before insert on public.messages
for each row execute function public.require_club_rules_for_chat();
create trigger require_rules_private_chat before insert on public.private_messages
for each row execute function public.require_club_rules_for_chat();

alter table public.user_reports add column private_message_id bigint;

create function public.report_private_message(p_message bigint, p_reason text) returns bigint
language plpgsql security definer set search_path = ''
as $$
declare
    v_reporter uuid := auth.uid();
    v_sender uuid;
    v_snapshot text;
    v_id bigint;
begin
    if v_reporter is null then
        raise exception 'Accesso richiesto';
    end if;
    select sender_id, message into v_sender, v_snapshot
    from public.private_messages
    where id = p_message and receiver_id = v_reporter and sender_id <> v_reporter;
    if not found then
        raise exception 'Messaggio non trovato';
    end if;

    -- Riusa la convalida del motivo e il limite condiviso con le segnalazioni pubbliche.
    v_id := public.report_user(v_sender, p_reason);
    update public.user_reports
    set private_message_id = p_message, message_snapshot = v_snapshot
    where id = v_id;
    return v_id;
end;
$$;
revoke all on function public.report_private_message(bigint, text) from public, anon;
grant execute on function public.report_private_message(bigint, text) to authenticated;
