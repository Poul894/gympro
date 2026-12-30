// GymPro · recibe los avisos de Mercado Pago y registra el pago en la caja del gimnasio.
// No confía en lo que dice el aviso: vuelve a pedirle el pago a Mercado Pago con el token del gimnasio
// y solo lo aplica si está aprobado, en pesos, por el monto completo y con una orden de ese gimnasio.
// Si el aviso llega dos veces, la segunda no hace nada.

const BASE = Deno.env.get('SUPABASE_URL') ?? '';
const KEY = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY') ?? '';
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const ok = () => new Response('ok');

async function rpc(fn: string, args: Record<string, unknown>) {
  const r = await fetch(`${BASE}/rest/v1/rpc/${fn}`, {
    method: 'POST',
    headers: { apikey: KEY, Authorization: `Bearer ${KEY}`, 'Content-Type': 'application/json' },
    body: JSON.stringify(args),
  });
  if (!r.ok) throw new Error(`rpc ${fn} ${r.status}: ${(await r.text()).slice(0, 300)}`);
  return r.json();
}

Deno.serve(async (req: Request) => {
  const u = new URL(req.url);
  const gym = u.searchParams.get('g') ?? '';
  if (!UUID.test(gym)) return ok();
  let b: Record<string, any> = {};
  try {
    b = await req.json();
  } catch { /* algunos avisos vienen solo con parámetros en la dirección */ }
  const type = b.type ?? b.topic ?? u.searchParams.get('type') ?? u.searchParams.get('topic');
  const pid = String(b.data?.id ?? u.searchParams.get('data.id') ?? u.searchParams.get('id') ?? '');
  if (type !== 'payment' || !/^\d{1,20}$/.test(pid)) return ok();
  try {
    const token = await rpc('gp__mp_token', { p_gym: gym });
    if (!token) return ok();
    const r = await fetch(`https://api.mercadopago.com/v1/payments/${pid}`, { headers: { Authorization: `Bearer ${token}` } });
    if (r.status === 404 || r.status === 401 || r.status === 403) return ok();
    if (!r.ok) return new Response('reintentar', { status: 502 });
    const p = await r.json();
    const order = String(p.external_reference ?? '');
    if (!UUID.test(order)) return ok();
    const res = await rpc('gp__mp_apply', {
      p_order: order, p_gym: gym, p_payment: String(p.id), p_status: String(p.status ?? ''),
      p_amount: Number(p.transaction_amount), p_currency: String(p.currency_id ?? ''),
    });
    console.log('pago', pid, p.status, JSON.stringify(res));
    return ok();
  } catch (e) {
    console.error(e);
    return new Response('reintentar', { status: 500 });
  }
});
