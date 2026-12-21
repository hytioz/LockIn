import { createClient } from 'https://esm.sh/@supabase/supabase-js@2';

const allowedOrigins = new Set([
  'https://hytioz.github.io',
  'http://localhost:5173',
  'http://127.0.0.1:5173',
]);

function originAllowed(origin: string | null) {
  if (!origin) return true;
  if (allowedOrigins.has(origin)) return true;
  try {
    const url = new URL(origin);
    return url.protocol === 'http:' && ['localhost', '127.0.0.1'].includes(url.hostname);
  } catch {
    return false;
  }
}

function corsHeaders(origin: string | null) {
  return {
    'Access-Control-Allow-Origin': origin && originAllowed(origin) ? origin : 'https://hytioz.github.io',
    'Access-Control-Allow-Headers': 'authorization, apikey, content-type',
    'Access-Control-Allow-Methods': 'GET, OPTIONS',
    'Vary': 'Origin',
  };
}

function jsonResponse(body: unknown, status: number, origin: string | null) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...corsHeaders(origin), 'Content-Type': 'application/json; charset=utf-8', 'Cache-Control': 'no-store' },
  });
}

function httpsUrl(value: unknown): string {
  if (typeof value !== 'string') return '';
  try {
    const url = new URL(value);
    return url.protocol === 'https:' ? url.href : '';
  } catch {
    return '';
  }
}

function normalizeItems(payload: any) {
  const rows = Array.isArray(payload?.data?.data)
    ? payload.data.data
    : Array.isArray(payload?.results)
      ? payload.results
      : [];

  return rows.flatMap((row: any) => {
    const file = row?.file || {};
    const full = file?.md?.gif || file?.sm?.gif || file?.hd?.gif || row?.media_formats?.gif;
    const preview = file?.xs?.preview || file?.sm?.preview || file?.xs?.gif || file?.sm?.gif || full;
    const url = httpsUrl(full?.url || row?.url || row?.gif_url);
    const previewUrl = httpsUrl(preview?.url || full?.url || row?.url || row?.gif_url);
    if (!url || !previewUrl) return [];
    const width = Math.min(2048, Math.max(1, Number(full?.width || full?.dims?.[0]) || 320));
    const height = Math.min(2048, Math.max(1, Number(full?.height || full?.dims?.[1]) || 180));
    return [{
      url,
      previewUrl,
      width,
      height,
      title: String(row?.content_description || row?.title || 'GIF').slice(0, 100),
    }];
  }).slice(0, 18);
}

Deno.serve(async (request) => {
  const origin = request.headers.get('Origin');
  if (request.method === 'OPTIONS') return new Response('ok', { headers: corsHeaders(origin) });
  if (request.method !== 'GET') return jsonResponse({ error: 'Method not allowed.' }, 405, origin);
  if (!originAllowed(origin)) return jsonResponse({ error: 'Origin not allowed.' }, 403, origin);

  const authorization = request.headers.get('Authorization') || '';
  const token = authorization.replace(/^Bearer\s+/i, '');
  const supabaseUrl = Deno.env.get('SUPABASE_URL');
  const anonKey = Deno.env.get('SUPABASE_ANON_KEY');
  if (!token || !supabaseUrl || !anonKey) return jsonResponse({ error: 'Authentication required.' }, 401, origin);

  const authClient = createClient(supabaseUrl, anonKey, {
    global: { headers: { Authorization: `Bearer ${token}` } },
    auth: { persistSession: false, autoRefreshToken: false },
  });
  const { data: userData, error: authError } = await authClient.auth.getUser(token);
  if (authError || !userData.user) return jsonResponse({ error: 'Authentication required.' }, 401, origin);

  // KLIPY requires written approval before a custom server proxy is used.
  // Do not set this flag until that approval is granted; GIPHY keys cannot be used here.
  if (Deno.env.get('GIF_SEARCH_PROXY_APPROVED') !== 'true') {
    return jsonResponse({ error: 'The GIF provider must approve this server proxy before it can be enabled.' }, 503, origin);
  }
  const appKey = Deno.env.get('GIF_SEARCH_API_KEY');
  if (!appKey) return jsonResponse({ error: 'GIF search is not configured on the server.' }, 503, origin);

  const url = new URL(request.url);
  const query = (url.searchParams.get('q') || '').trim();
  if (query.length > 80) return jsonResponse({ error: 'Search query is too long.' }, 400, origin);
  const mode = query ? 'search' : 'trending';
  const providerUrl = new URL(`https://api.klipy.com/api/v1/${encodeURIComponent(appKey)}/gifs/${mode}`);
  providerUrl.searchParams.set('page', '1');
  providerUrl.searchParams.set('per_page', '18');
  providerUrl.searchParams.set('content_filter', 'high');
  providerUrl.searchParams.set('format_filter', 'gif');
  providerUrl.searchParams.set('locale', 'FR');
  if (query) providerUrl.searchParams.set('q', query);

  try {
    const response = await fetch(providerUrl, { headers: { Accept: 'application/json' }, signal: AbortSignal.timeout(9000) });
    if (!response.ok) return jsonResponse({ error: 'The GIF provider search failed.' }, 502, origin);
    const items = normalizeItems(await response.json());
    return jsonResponse({ results: items }, 200, origin);
  } catch (error) {
    console.error('GIF provider request failed:', error);
    return jsonResponse({ error: 'The GIF provider is temporarily unavailable.' }, 502, origin);
  }
});
