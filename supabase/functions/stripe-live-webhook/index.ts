import { createClient } from "npm:@supabase/supabase-js@2";
import { creditPack, liveStripe, Stripe } from "../_shared/stripe-live.ts";

const cryptoProvider = Stripe.createSubtleCryptoProvider();
const reply = (message: string, status = 200) => new Response(message, { status });

Deno.serve(async (request) => {
  if (request.method !== "POST") return reply("Method not allowed", 405);
  const stripe = liveStripe();
  const signingSecret = Deno.env.get("STRIPE_LIVE_WEBHOOK_SECRET");
  if (!stripe || !signingSecret?.startsWith("whsec_")) return reply("Configuration required", 503);
  const signature = request.headers.get("Stripe-Signature");
  if (!signature) return reply("Missing signature", 400);

  let event: Stripe.Event;
  try {
    event = await stripe.webhooks.constructEventAsync(
      await request.text(), signature, signingSecret, undefined, cryptoProvider,
    );
  } catch {
    return reply("Invalid signature", 400);
  }
  if (!event.livemode) return reply("Live event required", 400);
  if (event.type === "checkout.session.async_payment_failed") return reply("Payment failed");
  if (event.type !== "checkout.session.completed" &&
    event.type !== "checkout.session.async_payment_succeeded") return reply("Event ignored");

  try {
    const received = event.data.object;
    if (received.metadata?.product !== "adriatika_credits") return reply("Other product");
    const session = await stripe.checkout.sessions.retrieve(received.id, { expand: ["line_items"] });
    if (session.payment_status === "unpaid") return reply("Awaiting payment");
    const pack = creditPack(Number(session.metadata?.credits));
    const userId = session.client_reference_id;
    const items = session.line_items?.data;
    if (!session.livemode || session.mode !== "payment" || session.status !== "complete" ||
      session.payment_status !== "paid" || session.currency !== "eur" ||
      !session.id.startsWith("cs_live_") || !userId || !pack ||
      session.amount_total !== pack.cents || session.metadata?.product !== "adriatika_credits" ||
      session.line_items?.has_more || items?.length !== 1 || items[0].price?.id !== pack.price ||
      items[0].quantity !== 1) {
      console.error("Adriatika live checkout validation failed", event.id);
      return reply("Invalid payment", 422);
    }
    const admin = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, {
      auth: { persistSession: false, autoRefreshToken: false },
    });
    const { error } = await admin.rpc("credit_live_stripe_payment", {
      p_user: userId, p_session: session.id, p_amount: session.amount_total, p_credits: pack.credits,
    });
    if (error) throw error;
    return reply("Payment processed");
  } catch {
    console.error("Adriatika live payment processing failed", event.id);
    return reply("Processing error", 500);
  }
});
