alter table public.dj_sound_pad
    drop constraint dj_sound_pad_effect_check,
    add constraint dj_sound_pad_effect_check
        check (effect in ('sirena', 'adriatika', 'su-le-mani', 'rave', 'rissa', 'po-po'));

create or replace function public.play_dj_sound(p_session bigint, p_effect text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
    if auth.uid() is null or not public.is_admin() then
        raise exception 'Accesso non autorizzato.';
    end if;
    if p_effect is null or p_effect not in ('sirena', 'adriatika', 'su-le-mani', 'rave', 'rissa', 'po-po') then
        raise exception 'Effetto sconosciuto.';
    end if;

    perform 1 from public.club_sessions
    where id = p_session and ended_at is null
    for share;
    if not found then
        raise exception 'La pista è chiusa.';
    end if;

    update public.dj_sound_pad
    set session_id = p_session, effect = p_effect, played_at = clock_timestamp()
    where id and played_at <= clock_timestamp() - interval '2 seconds';
    if not found then
        raise exception 'Aspetta due secondi tra un effetto e l’altro.';
    end if;
end;
$$;
