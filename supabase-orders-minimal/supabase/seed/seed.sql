-- seed.sql: create a dummy user and sample orders (for local dev)
-- Note: In real projects, you typically use the Auth API to create users.
-- Here we just prepare empty tables; you can insert after authenticating.

-- Example insert AFTER you've got a user with id = auth.uid()
-- insert into public.orders(customer_id, status, currency) values ('00000000-0000-0000-0000-000000000000','PENDING','USD');
