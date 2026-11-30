import { createClient } from "npm:@supabase/supabase-js@2";
import { creditPack, liveStripe } from "../_shared/stripe-live.ts";

const origins = new Set(["https://adriatika.it", "https://www.adriatika.it"]);

Deno.serve(async (request) => {
  const origin = request.headers.get("Origin") ?? "";
  if (!origins.has(origin)) return new Response(null, { status: 403 });
  const headers = {
    "Access-Control-Allow-Origin": origin,
    "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
    "Access-Control-Allow-Methods": "POST, OPTIONS",
    "Cache-Control": "no-store",
    "Vary": "Origin",
  };
  const reply = (error: string, status: number) => Response.json({ error }, { status, headers });
  if (request.method === "OPTIONS") return new Response(null, { status: 204, headers });
  if (request.method !== "POST") return reply("Metodo non consentito.", 405);
  const stripe = liveStripe();
  if (Deno.env.get("STRIPE_LIVE_CHECKOUT_ENABLED") !== "true" || !stripe ||
    !Deno.env.get("STRIPE_LIVE_WEBHOOK_SECRET")?.startsWith("whsec_")) {
    return reply("Ricariche non ancora disponibili.", 503);
  }
  const token = request.headers.get("Authorization")?.match(/^Bearer (\S+)$/i)?.[1];
  if (!token) return reply("Accedi per ricaricare.", 401);
  try {
    const supabase = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_ANON_KEY")!, {
      auth: { persistSession: false, autoRefreshToken: false },
      global: { headers: { Authorization: "Bearer " + token } },
    });
    const { data: { user }, error } = await supabase.auth.getUser(token);
    if (error || !user) return reply("Accedi per ricaricare.", 401);
    const { data: wallet, error: walletError } = await supabase.from("wallets")
      .select("user_id").eq("user_id", user.id).maybeSingle();
    if (walletError) return reply("Impossibile verificare il portafoglio.", 503);
    if (!wallet) return reply("Completa il tuo profilo prima di ricaricare.", 403);

    const body = await request.json().catch(() => null);
    const packageCredits: unknown = body?.credits;
    const pack = creditPack(packageCredits);
    if (!pack) return reply("Pacchetto non disponibile.", 400);
    const price = await stripe.prices.retrieve(pack.price);
    if (!price.livemode || !price.active || price.currency !== "eur" ||
      price.type !== "one_time" || price.unit_amount !== pack.cents) {
      return reply("Prezzo non disponibile.", 503);
    }
    const session = await stripe.checkout.sessions.create({
      mode: "payment",
      integration_identifier: "adriatika-credits-wgrtmvpk",
      adaptive_pricing: { enabled: false },
      line_items: [{ price: pack.price, quantity: 1 }],
      client_reference_id: user.id,
      customer_email: user.email,
      metadata: { credits: String(pack.credits), product: "adriatika_credits" },
      success_url: origin + "/?payment=success&session_id={CHECKOUT_SESSION_ID}",
      cancel_url: origin + "/?payment=cancelled",
    });
    if (!session.livemode || !session.url) return reply("Checkout non disponibile.", 503);
    return Response.json({ url: session.url }, { headers });
  } catch {
    return reply("Impossibile avviare la ricarica.", 502);
  }
});
