# Supabase Orders Minimal

A minimal, production-friendly Supabase implementation for an E‑commerce Order Processing backend with the following features:

- Create an order with multiple items (idempotent)
- Retrieve order details by ID
- Update order status with a strict state machine
- List all orders, optionally filtered by status
- Cancel order only if `PENDING`
- Background job every 5 minutes to promote `PENDING → PROCESSING`

## Quick start

### Prereqs
- [Supabase CLI](https://supabase.com/docs/guides/cli) installed and logged in
- Docker (for local dev) **or** a Supabase project in the cloud

### Local (recommended for dev)
```bash
# Start the local stack
supabase start

# Reset DB with schema and seed (creates tables, policies, RPCs, cron)
supabase db reset

# (Optional) Run Edge Function locally (if you choose the edge scheduler route)
supabase functions serve --env-file ./functions/.env.local
```

### Cloud
1. Create a Supabase project.
2. In the SQL editor, run the contents of `supabase/migrations/0001_init.sql`.
3. Optionally run `supabase/seed/seed.sql` for test users/orders.
4. **Scheduling**: Prefer `pg_cron` (already in the migration). If using Edge Functions instead:
   - Deploy the function: `supabase functions deploy cron-advance --project-ref <REF>`
   - Add a schedule in the Supabase dashboard to call the function every 5 minutes.

## Authentication model
- Uses Supabase Auth. We expect `orders.customer_id = auth.uid()` (the Supabase user id).
- Row Level Security (RLS) enforces per-user access.

## Endpoints (REST via PostgREST)
- Create order (RPC): `POST /rest/v1/rpc/create_order`
- Get order with items: `GET /rest/v1/orders?id=eq.<id>&select=*,order_items(*)`
- List orders (filter): `GET /rest/v1/orders?status=eq.PROCESSING`
- Update status (RPC): `POST /rest/v1/rpc/update_order_status`
- Cancel (RPC): `POST /rest/v1/rpc/cancel_order`

See `scripts/examples.http` for copy/paste requests.

## Scheduling the background job
- **Option A (default):** `pg_cron` scheduled in the migration runs every 5 minutes:
  - Calls `public.advance_pending_orders()`
- **Option B:** Scheduled Edge Function (`functions/cron-advance`) invokes the RPC with the service role key.

## Files
- `supabase/migrations/0001_init.sql` – schema, RLS, RPCs, and `pg_cron` schedule
- `functions/cron-advance/index.ts` – Edge Function alternative to run the auto-advance
- `scripts/examples.http` – HTTP examples for REST/RPC calls (for VSCode REST Client / Insomnia / Postman)
- `.env.example` – placeholders for keys if you use the Edge Function

## Notes
- RPCs are `SECURITY DEFINER` and keep business rules in SQL transactions.
- Only the `service_role` may execute the cron RPC directly.
- Realtime can be enabled on `orders` for UI updates.

---

### License
MIT
