// GymPro · sube el video de cómo se usa una máquina.
// La app manda: token (sesión del dueño o un profe), machine (id) y file (el video).
// Revisa la sesión en la base, guarda el archivo en el bucket público gp-videos y deja el link en la máquina.
// Variables que Supabase ya trae: SUPABASE_URL y SUPABASE_SERVICE_ROLE_KEY.

const BASE = Deno.env.get('SUPABASE_URL') ?? '';
const KEY = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY') ?? '';
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const MAX = 50 * 1024 * 1024;
const TIPOS: Record<string, string> = { 'video/mp4': 'mp4', 'video/quicktime': 'mov', 'video/webm': 'webm', 'video/3gpp': '3gp', 'video/x-m4v': 'm4v' };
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
  if (!r.ok) {
    const t = await r.text();
    if (t.includes('SESION')) return { error: 'Tu sesión venció. Entrá de nuevo.' };
    if (t.includes('PERMISO')) return { error: 'Solo el dueño o un profe pueden subir videos.' };
    throw new Error(`rpc ${fn} ${r.status}: ${t.slice(0, 300)}`);
  }
  return r.json();
}

Deno.serve(async (req: Request) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: cors });
  if (req.method !== 'POST') return json({ error: 'Método no permitido.' }, 405);
  const largo = Number(req.headers.get('content-length') ?? 0);
  if (largo > MAX + 1024 * 1024) return json({ error: 'El video pesa más de 50 MB. Grabá uno más corto.' }, 413);
  let f: FormData;
  try {
    f = await req.formData();
  } catch {
    return json({ error: 'Pedido inválido.' }, 400);
  }
  const token = String(f.get('token') ?? '');
  const machine = String(f.get('machine') ?? '');
  const file = f.get('file');
  if (!UUID.test(machine) || !(file instanceof File)) return json({ error: 'Pedido inválido.' }, 400);
  const ext = TIPOS[file.type];
  if (!ext) return json({ error: 'Ese formato de video no se puede subir. Probá con MP4 o MOV.' });
  if (file.size > MAX) return json({ error: 'El video pesa más de 50 MB. Grabá uno más corto.' });
  try {
    const ok = await rpc('gp__video_ok', { p_token: token, p_machine: machine });
    if (ok.error) return json({ error: ok.error });
    const ruta = `${ok.gym}/${machine}-${Date.now()}.${ext}`;
    const up = await fetch(`${BASE}/storage/v1/object/gp-videos/${ruta}`, {
      method: 'POST',
      headers: { apikey: KEY, Authorization: `Bearer ${KEY}`, 'Content-Type': file.type, 'x-upsert': 'false' },
      body: file.stream(),
      // @ts-ignore: Deno necesita esto para mandar un stream
      duplex: 'half',
    });
    if (!up.ok) throw new Error(`storage ${up.status}: ${(await up.text()).slice(0, 300)}`);
    const url = `${BASE}/storage/v1/object/public/gp-videos/${ruta}`;
    await rpc('gp__video_set', { p_machine: machine, p_gym: ok.gym, p_url: url });
    // Si había un video subido antes a este bucket, se borra para no ocupar lugar.
    const viejo = typeof ok.old === 'string' && ok.old.startsWith(`${BASE}/storage/v1/object/public/gp-videos/${ok.gym}/`)
      ? ok.old.slice(`${BASE}/storage/v1/object/public/gp-videos/`.length) : '';
    if (viejo) {
      await fetch(`${BASE}/storage/v1/object/gp-videos/${viejo}`, { method: 'DELETE', headers: { apikey: KEY, Authorization: `Bearer ${KEY}` } }).catch(() => {});
    }
    return json({ url });
  } catch (e) {
    console.error(e);
    return json({ error: 'No se pudo subir el video. Probá de nuevo.' }, 500);
  }
});
