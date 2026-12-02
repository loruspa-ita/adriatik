create function public.convert_pista_points(p_blocks integer)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
    caller uuid := auth.uid();
begin
    if caller is null then
        raise exception 'Accedi per convertire i Punti Pista.';
    end if;
    if p_blocks is null or p_blocks < 1 or p_blocks > 21474836 then
        raise exception 'Quantità di Punti Pista non valida.';
    end if;

    update public.wallets
    set pista_points = pista_points - p_blocks * 100,
        credits = credits + p_blocks * 10
    where user_id = caller and pista_points >= p_blocks * 100;

    if not found then
        raise exception 'Punti Pista insufficienti. Il saldo potrebbe essere cambiato.';
    end if;

    return p_blocks * 10;
end;
$$;

revoke all on function public.convert_pista_points(integer) from public, anon, authenticated;
grant execute on function public.convert_pista_points(integer) to authenticated;
