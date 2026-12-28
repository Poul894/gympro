// GymPro · crea el link de pago de Mercado Pago (Checkout Pro) para una cuota, un saldo o una venta del kiosco.
// La app la llama con la sesión del socio (paga él) o de recepción/dueño (link para mandarle al socio).
// El Access Token de Mercado Pago lo guarda cada gimnasio en la base (Configuración). Acá no va ninguna clave.
// Variables que Supabase ya trae: SUPABASE_URL y SUPABASE_SERVICE_ROLE_KEY. Opcional: APP_URL (dirección de la app).

const BASE = Deno.env.get('SUPABASE_URL') ?? '';
const KEY = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY') ?? '';
const APP = Deno.env.get('APP_URL') ?? '';
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const cors = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, apikey, content-type, x-client-info',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
};
const json = (b: unknown, status = 200) =>
  new Response(JSON.stringify(b), { status, headers: { ...cors, 'Content-Type': 'application/json' } });

async function rpc(fn: string, args: Record<string, unknown>) {
  const r = await fetch(`${BASE}/rest/v1/rpc/${fn}`, {
    method: 'POST',
    headers: { apikey: KEY, Authorization: `Bearer ${KEY}`, 'Content-Type': 'application/json' },
    body: JSON.stringify(args),
  });
  if (!r.ok) throw new Error(`rpc ${fn} ${r.status}: ${(await r.text()).slice(0, 300)}`);
  return r.json();
}

// Adónde vuelve el socio después de pagar. Solo direcciones https.
function backUrl(pedido: unknown): URL | null {
  try {
    const p = typeof pedido === 'string' && pedido ? new URL(pedido) : null;
    const u = APP ? new URL(APP) : p;
    if (!u || u.protocol !== 'https:') return null;
    const gym = p?.searchParams.get('gym');
    if (APP && gym) u.searchParams.set('gym', gym);
    return u;
  } catch {
    return null;
  }
}

Deno.serve(async (req: Request) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: cors });
  if (req.method !== 'POST') return json({ error: 'Método no permitido.' }, 405);
  let b: Record<string, unknown>;
  try {
    b = await req.json();
  } catch {
    return json({ error: 'Pedido inválido.' }, 400);
  }
  const kind = b.p_kind;
  if (kind !== 'cuota' && kind !== 'saldo' && kind !== 'kiosco') return json({ error: 'Pago no válido.' }, 400);
  const id = (v: unknown) => (typeof v === 'string' && UUID.test(v) ? v : null);
  // Venta del kiosco: lista de productos [{id, q}]. Los precios los pone la base, no la app.
  const items = kind === 'kiosco' && Array.isArray(b.p_items)
    ? b.p_items.slice(0, 30).map((x: Record<string, unknown>) => ({ id: id(x?.id), q: Number.isInteger(x?.q) ? x.q : 0 }))
    : null;
  try {
    const o = await rpc('gp__mp_order', { p_token: String(b.p_token ?? ''), p_kind: kind, p_member: id(b.p_member), p_plan: id(b.p_plan), p_items: items });
    if (o.error) return json({ error: o.error });
    const pref: Record<string, unknown> = {
      items: [{ id: o.order, title: `${o.title} · ${o.gym_name}`.slice(0, 250), quantity: 1, unit_price: Number(o.amount), currency_id: 'ARS' }],
      external_reference: o.order,
      notification_url: `${BASE}/functions/v1/mp-webhook?g=${o.gym}`,
      metadata: { gympro_order: o.order },
    };
    const back = backUrl(b.p_back);
    if (back) {
      const con = (k: string) => {
        const u = new URL(back);
        u.searchParams.set('mp', k);
        return u.toString();
      };
      pref.back_urls = { success: con('ok'), pending: con('pend'), failure: con('no') };
      pref.auto_return = 'approved';
    }
    const r = await fetch('https://api.mercadopago.com/checkout/preferences', {
      method: 'POST',
      headers: { Authorization: `Bearer ${o.token}`, 'Content-Type': 'application/json', 'X-Idempotency-Key': o.order },
      body: JSON.stringify(pref),
    });
    const p = await r.json().catch(() => ({}));
    if (!r.ok || !p.init_point) {
      console.error('Mercado Pago no creó la preferencia', r.status, JSON.stringify(p).slice(0, 500));
      return json({
        error: r.status === 401
          ? 'Mercado Pago rechazó el Access Token del gimnasio. El dueño tiene que cargarlo de nuevo en Configuración.'
          : 'Mercado Pago no respondió. Probá de nuevo en un rato.',
      });
    }
    return json({ order: o.order, url: p.init_point, amount: Number(o.amount), title: o.title });
  } catch (e) {
    console.error(e);
    return json({ error: 'No se pudo crear el pago. Probá de nuevo.' }, 500);
  }
});
