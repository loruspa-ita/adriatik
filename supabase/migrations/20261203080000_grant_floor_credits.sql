create function public.grant_floor_credits(p_session bigint, p_users uuid[], p_amount integer)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
    caller uuid := auth.uid();
    recipients uuid[];
    credited integer;
begin
    if caller is null or not public.is_admin() then
        raise exception 'Accesso non autorizzato.';
    end if;
    if p_amount is null or p_amount not between 1 and 10000 then
        raise exception 'Importo non valido.';
    end if;

    perform 1 from public.club_sessions
    where id = p_session and ended_at is null
    for share;
    if not found then
        raise exception 'La serata è chiusa.';
    end if;

    select array_agg(distinct recipient) into recipients
    from unnest(p_users) as users(recipient)
    where recipient <> caller;
    if recipients is null then
        raise exception 'Nessun destinatario in pista.';
    end if;

    update public.wallets
    set credits = credits + p_amount
    where user_id = any(recipients);
    get diagnostics credited = row_count;
    if credited <> cardinality(recipients) then
        raise exception 'Un destinatario non ha un portafoglio. Nessun credito assegnato.';
    end if;

    insert into public.messages(user_id, message)
    values (caller, format('🎧 Il DJ offre %s crediti a tutti in pista!', p_amount));

    return credited;
end;
$$;

revoke all on function public.grant_floor_credits(bigint, uuid[], integer) from public, anon, authenticated;
grant execute on function public.grant_floor_credits(bigint, uuid[], integer) to authenticated;
