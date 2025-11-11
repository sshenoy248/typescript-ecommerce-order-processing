// functions/cron-advance/index.ts
// Scheduled Edge Function that promotes PENDING → PROCESSING via RPC.
// Configure a schedule in Supabase dashboard to hit this function every 5 minutes.

import 'jsr:@supabase/functions-js/edge-runtime.d.ts'

const SUPABASE_URL = Deno.env.get('SUPABASE_URL')!
const SERVICE_ROLE_KEY = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!

Deno.serve(async (_req) => {
  if (!SUPABASE_URL || !SERVICE_ROLE_KEY) {
    return new Response('Missing env', { status: 500 })
  }

  const resp = await fetch(`${SUPABASE_URL}/rest/v1/rpc/advance_pending_orders`, {
    method: 'POST',
    headers: {
      'Authorization': `Bearer ${SERVICE_ROLE_KEY}`,
      'apikey': SERVICE_ROLE_KEY,
      'Content-Type': 'application/json',
      'Prefer': 'return=representation',
    },
    body: JSON.stringify({})
  })

  const text = await resp.text()
  return new Response(text, { status: resp.status })
})
