// Origines autorisées à appeler les fonctions depuis un navigateur.
// Par défaut : le site et l'aperçu Lovable. Sur un serveur auto-hébergé, la
// variable ORIGINES_AUTORISEES (adresses séparées par des virgules) remplace
// cette liste ; la première adresse sert de valeur par défaut.
const PAR_DEFAUT = [
  'https://mamission.abodje.com',
  'https://id-preview--48053639-f024-48f2-9a7f-481753672501.lovable.app',
];
const LISTE = (Deno.env.get('ORIGINES_AUTORISEES') ?? '')
  .split(',').map((o) => o.trim()).filter((o) => /^https?:\/\/[^/\s]+$/.test(o));
const ORIGINES = LISTE.length > 0 ? LISTE : PAR_DEFAUT;
const ALLOWED_ORIGINS = new Set(ORIGINES);

export function corsFor(req: Request): Record<string, string> {
  const origin = req.headers.get('Origin') ?? '';
  return {
    'Access-Control-Allow-Origin': ALLOWED_ORIGINS.has(origin) ? origin : ORIGINES[0],
    'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type, x-supabase-client-platform, x-supabase-client-platform-version, x-supabase-client-runtime, x-supabase-client-runtime-version',
    'Vary': 'Origin',
  };
}

export function jsonResponse(req: Request, status: number, body: unknown): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...corsFor(req), 'Content-Type': 'application/json', 'Cache-Control': 'no-store' },
  });
}

export function escapeHtml(s: string): string {
  return s.replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]!));
}
