// Add from Kitchen: signed-in Menu staff get Kitchen's dish list (name,
// category, sizes, SRP). Kitchen's key lives only in this function's secrets
// (KITCHEN_SUPABASE_URL, KITCHEN_ANON_KEY), never in the Menu code, whose
// GitHub copy is public. Costs are never read. Read-only: nothing is written.
import { createClient } from 'npm:@supabase/supabase-js@2';

const URL = Deno.env.get('SUPABASE_URL')!;
const ANON = Deno.env.get('SUPABASE_ANON_KEY')!;
const SERVICE = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!;
const K_URL = (Deno.env.get('KITCHEN_SUPABASE_URL') ?? '').trim().replace(/\/+$/, '');
const K_KEY = (Deno.env.get('KITCHEN_ANON_KEY') ?? '').trim();

const CORS = {
  'Access-Control-Allow-Origin': 'https://tanawin-menu.tanawinbnb.workers.dev',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
};
const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { ...CORS, 'Content-Type': 'application/json' } });

const text = (v: unknown, max: number) =>
  typeof v === 'string'
    ? v.normalize('NFKC').replace(/[\u0000-\u001f\u007f]+/g, ' ').replace(/\s+/g, ' ').trim().slice(0, max)
    : '';
const money = (v: unknown) => {
  const n = typeof v === 'number' ? v : typeof v === 'string' && v.trim() !== '' ? Number(v) : NaN;
  return Number.isFinite(n) && n >= 0 && n <= 1e6 ? n : null;
};

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: CORS });
  if (req.method !== 'POST') return json({ error: 'post_only' }, 405);
  try {
    // 1) Only active Menu staff, proven by their own login token.
    const asCaller = createClient(URL, ANON, {
      global: { headers: { Authorization: req.headers.get('Authorization') ?? '' } },
    });
    const { data: { user } } = await asCaller.auth.getUser();
    if (!user) return json({ error: 'staff_only' }, 403);
    const admin = createClient(URL, SERVICE);
    const { data: me } = await admin
      .from('staff').select('slug').eq('auth_uid', user.id).eq('is_active', true).maybeSingle();
    if (!me) return json({ error: 'staff_only' }, 403);

    // 2) Kitchen settings present and pointing at a Supabase project.
    if (!/^https:\/\/[a-z0-9]+\.supabase\.co$/.test(K_URL) || !K_KEY) {
      return json({ error: 'not_configured' }, 503);
    }

    // 3) Read names, categories and sizes only, paged on the unique id.
    const out = [];
    let offset = 0;
    for (let page = 0; page < 20; page++) {
      const res = await fetch(
        `${K_URL}/rest/v1/recipes?select=id,name,category,tiers&order=id.asc&limit=1000&offset=${offset}`,
        { headers: { apikey: K_KEY, Authorization: `Bearer ${K_KEY}` }, signal: AbortSignal.timeout(10000) },
      );
      if (!res.ok) return json({ error: 'kitchen_unreachable' }, 502);
      const rows = await res.json();
      if (!Array.isArray(rows)) return json({ error: 'kitchen_unreachable' }, 502);
      for (const r of rows) {
        const name = text(r?.name, 80);
        if (!name) continue;
        const tiers = Array.isArray(r?.tiers) ? r.tiers.slice(0, 12) : [];
        out.push({
          name,
          category: text(r?.category, 40),
          sizes: tiers.map((t: { label?: unknown; price?: unknown }) => ({
            label: text(t?.label, 30) || 'each',
            price: money(t?.price),
          })),
        });
      }
      if (rows.length < 1000) break;
      offset += rows.length;
    }
    return json({ recipes: out });
  } catch (_e) {
    return json({ error: 'kitchen_unreachable' }, 502);
  }
});
