import Stripe from "npm:stripe@23.2.0";

export { Stripe };

export function liveStripe() {
  const key = Deno.env.get("STRIPE_LIVE_API_KEY");
  if (!key || !/^(rk|sk)_live_/.test(key)) return null;
  return new Stripe(key);
}

export function creditPack(credits: unknown) {
  if (typeof credits !== "number" || ![100, 500, 1000, 2000].includes(credits)) return null;
  const price = Deno.env.get("STRIPE_LIVE_PRICE_" + credits);
  if (!price?.startsWith("price_")) return null;
  return { credits, price, cents: credits };
}
