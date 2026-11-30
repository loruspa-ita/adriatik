begin;

create function public.credit_live_stripe_payment(
 p_user uuid, p_session text, p_amount integer, p_credits integer
)
returns boolean language plpgsql security definer set search_path = '' as $$
begin
 if p_user is null or p_session is null or p_session !~ '^cs_live_[A-Za-z0-9]+$'
   or p_credits is null or p_credits not in (100, 500, 1000, 2000)
   or p_amount is distinct from p_credits then
  raise exception 'Pagamento non valido';
 end if;

 insert into public.stripe_payments (user_id, stripe_session_id, amount_cents, credits, currency, livemode)
 values (p_user, p_session, p_amount, p_credits, 'eur', true)
 on conflict (stripe_session_id) do nothing;
 if not found then return false; end if;

 update public.wallets set credits = credits + p_credits where user_id = p_user;
 if not found then raise exception 'Portafoglio non trovato'; end if;
 return true;
end;
$$;

revoke all on function public.credit_live_stripe_payment(uuid, text, integer, integer)
 from public, anon, authenticated;
grant execute on function public.credit_live_stripe_payment(uuid, text, integer, integer) to service_role;

commit;
