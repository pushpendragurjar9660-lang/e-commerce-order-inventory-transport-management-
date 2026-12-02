# Commerce Desk

A deploy-ready Node.js + PostgreSQL e-commerce website. Customers can browse products, add items to a cart, and submit orders. The operations dashboard shows inventory, current orders, and sales. The backend uses transactions to prevent overselling.

## Run locally in VS Code

1. Install Node.js 20+ and PostgreSQL 15+.
2. Open this folder in VS Code, then copy `.env.example` to `.env` and set `DATABASE_URL` and a strong `ADMIN_API_KEY`.
3. Create the database, apply its schema, seed demo items, and start the app:

```sh
createdb commerce
psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -f db/schema.sql
psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -f db/seed.sql
npm install
npm run dev
```

Open `http://localhost:3000`.

## Deploy

The included `Dockerfile` and `render.yaml` work with Render. Create a managed PostgreSQL database, apply `db/schema.sql` and `db/seed.sql`, then set `DATABASE_URL`, `DB_SSL=true`, and `ADMIN_API_KEY` in your service environment. Render builds the Docker image and starts the website automatically.

Before live payments, connect a payment provider webhook and update the payment/order state only after a verified provider event. The current checkout intentionally creates payment-pending orders, so it never handles card data itself.

## Set up

Create a database, then apply the schema:

```sh
psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -f db/schema.sql
```

Run `db/reports.sql` in a client that supports `$1`, `$2`, and `$3` bind parameters (date range start, date range end, and product limit). The objects are in the `commerce` schema.

## Checkout lifecycle

1. Add catalog products and an `inventory` row for each sellable product. Stock changes should also be recorded in `inventory_movements`.
2. Create an active `shopping_carts` row and corresponding `cart_items`.
3. In one database transaction, call `place_order(customer_id, cart_id, shipping_address_json, shipping_total, tax_total, discount_code)`. It locks stock rows, rejects insufficient stock, snapshots item prices, reserves inventory, records the discount and converts the cart. Any error rolls back the full checkout.
4. Record the payment provider result in `payments`. After a captured payment, call `confirm_order_paid(order_id)` to convert reservations into sales and decrement on-hand stock.
5. For an unpaid cancellation, call `cancel_unpaid_order(order_id)` to release reservations. Fulfillment services update order/delivery statuses and append delivery events.

The payment provider must be called outside the database transaction. Use `payments.idempotency_key` for retry-safe payment ingestion. `shipping_total` and `tax_total` are supplied by the caller because tax/shipping rules depend on jurisdiction and fulfillment policy. Store addresses on an order as JSON snapshots so subsequent customer address edits do not alter historical orders.

## Design notes

- Money uses fixed precision `numeric(12,2)` and every order has a currency. A cart only accepts products in its currency at checkout.
- Inventory is separated from the movement ledger; `on_hand` and `reserved` are the current balance, while `inventory_movements` explains the changes.
- Product name, SKU, and price are snapshotted on order items to preserve transaction history when catalog data changes.
- Payment and delivery records are separate from order state because orders may have multiple payment attempts or shipments.
- The database does not store card numbers or security codes. Keep only provider references and tokenized method labels.
- Enforce application/database roles in deployment: checkout role may execute checkout functions, while analytics roles should receive read-only access.
