-- PostgreSQL 15+ schema for centralized e-commerce transaction management.
-- Apply with: psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -f db/schema.sql
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgcrypto;
CREATE SCHEMA IF NOT EXISTS commerce;
SET search_path TO commerce, public;

CREATE TYPE seller_status AS ENUM ('active','suspended','closed');
CREATE TYPE cart_status AS ENUM ('active','converted','abandoned');
CREATE TYPE order_status AS ENUM ('pending_payment','paid','processing','shipped','delivered','cancelled','refunded');
CREATE TYPE payment_status AS ENUM ('pending','authorized','captured','failed','refunded','partially_refunded');
CREATE TYPE delivery_status AS ENUM ('label_created','in_transit','out_for_delivery','delivered','exception','returned');
CREATE TYPE inventory_movement_type AS ENUM ('receipt','reservation','release','sale','return','adjustment');

CREATE TABLE customers (
  customer_id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  email text NOT NULL UNIQUE,
  first_name text NOT NULL,
  last_name text NOT NULL,
  phone text,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CHECK (email = lower(email)), CHECK (length(trim(email)) > 3)
);
CREATE TABLE customer_addresses (
  address_id uuid PRIMARY KEY DEFAULT gen_random_uuid(), customer_id uuid NOT NULL REFERENCES customers ON DELETE CASCADE,
  label text, recipient_name text NOT NULL, line1 text NOT NULL, line2 text, city text NOT NULL,
  region text, postal_code text NOT NULL, country_code char(2) NOT NULL, phone text,
  is_default boolean NOT NULL DEFAULT false, created_at timestamptz NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX one_default_address_per_customer ON customer_addresses(customer_id) WHERE is_default;

CREATE TABLE sellers (
  seller_id uuid PRIMARY KEY DEFAULT gen_random_uuid(), name text NOT NULL, email text NOT NULL UNIQUE,
  status seller_status NOT NULL DEFAULT 'active', created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE categories (
  category_id uuid PRIMARY KEY DEFAULT gen_random_uuid(), parent_category_id uuid REFERENCES categories ON DELETE SET NULL,
  name text NOT NULL, slug text NOT NULL UNIQUE, description text, is_active boolean NOT NULL DEFAULT true,
  CHECK (parent_category_id IS NULL OR parent_category_id <> category_id)
);
CREATE TABLE products (
  product_id uuid PRIMARY KEY DEFAULT gen_random_uuid(), seller_id uuid NOT NULL REFERENCES sellers,
  sku text NOT NULL, name text NOT NULL, description text, currency char(3) NOT NULL DEFAULT 'USD',
  unit_price numeric(12,2) NOT NULL CHECK (unit_price >= 0), is_active boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT now(), updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (seller_id, sku), UNIQUE (product_id, seller_id)
);
CREATE TABLE product_categories (
  product_id uuid NOT NULL REFERENCES products ON DELETE CASCADE,
  category_id uuid NOT NULL REFERENCES categories ON DELETE CASCADE,
  PRIMARY KEY (product_id, category_id)
);
CREATE TABLE inventory (
  product_id uuid PRIMARY KEY REFERENCES products ON DELETE CASCADE,
  on_hand integer NOT NULL DEFAULT 0 CHECK (on_hand >= 0),
  reserved integer NOT NULL DEFAULT 0 CHECK (reserved >= 0 AND reserved <= on_hand),
  updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE VIEW inventory_availability AS
  SELECT product_id, on_hand, reserved, on_hand - reserved AS available
  FROM commerce.inventory;
CREATE TABLE inventory_movements (
  movement_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  product_id uuid NOT NULL REFERENCES products, movement_type inventory_movement_type NOT NULL,
  quantity integer NOT NULL CHECK (quantity > 0), reference_type text, reference_id uuid,
  note text, created_at timestamptz NOT NULL DEFAULT now(), created_by text DEFAULT current_user
);
CREATE INDEX inventory_movements_product_time_idx ON inventory_movements(product_id, created_at DESC);

CREATE TABLE shopping_carts (
  cart_id uuid PRIMARY KEY DEFAULT gen_random_uuid(), customer_id uuid NOT NULL REFERENCES customers,
  status cart_status NOT NULL DEFAULT 'active', currency char(3) NOT NULL DEFAULT 'USD',
  created_at timestamptz NOT NULL DEFAULT now(), updated_at timestamptz NOT NULL DEFAULT now(),
  converted_at timestamptz
);
CREATE UNIQUE INDEX one_active_cart_per_customer ON shopping_carts(customer_id) WHERE status='active';
CREATE TABLE cart_items (
  cart_id uuid NOT NULL REFERENCES shopping_carts ON DELETE CASCADE,
  product_id uuid NOT NULL REFERENCES products, quantity integer NOT NULL CHECK (quantity > 0),
  added_at timestamptz NOT NULL DEFAULT now(), PRIMARY KEY (cart_id, product_id)
);

CREATE TABLE discounts (
  discount_id uuid PRIMARY KEY DEFAULT gen_random_uuid(), code text NOT NULL UNIQUE,
  description text, discount_type text NOT NULL CHECK (discount_type IN ('percent','fixed')),
  value numeric(12,2) NOT NULL CHECK (value > 0), currency char(3),
  starts_at timestamptz NOT NULL, ends_at timestamptz NOT NULL,
  min_subtotal numeric(12,2) NOT NULL DEFAULT 0 CHECK (min_subtotal >= 0),
  max_uses integer CHECK (max_uses IS NULL OR max_uses > 0), uses_count integer NOT NULL DEFAULT 0 CHECK (uses_count >= 0),
  is_active boolean NOT NULL DEFAULT true, CHECK (ends_at > starts_at),
  CHECK ((discount_type='percent' AND value <= 100 AND currency IS NULL) OR (discount_type='fixed' AND currency IS NOT NULL))
);
CREATE TABLE commerce_orders (
  order_id uuid PRIMARY KEY DEFAULT gen_random_uuid(), order_number bigint GENERATED ALWAYS AS IDENTITY UNIQUE,
  customer_id uuid NOT NULL REFERENCES customers, status order_status NOT NULL DEFAULT 'pending_payment',
  currency char(3) NOT NULL, subtotal numeric(12,2) NOT NULL CHECK (subtotal >= 0),
  discount_total numeric(12,2) NOT NULL DEFAULT 0 CHECK (discount_total >= 0),
  shipping_total numeric(12,2) NOT NULL DEFAULT 0 CHECK (shipping_total >= 0),
  tax_total numeric(12,2) NOT NULL DEFAULT 0 CHECK (tax_total >= 0),
  grand_total numeric(12,2) NOT NULL CHECK (grand_total >= 0),
  shipping_address jsonb NOT NULL, billing_address jsonb,
  placed_at timestamptz NOT NULL DEFAULT now(), updated_at timestamptz NOT NULL DEFAULT now(),
  CHECK (grand_total = subtotal - discount_total + shipping_total + tax_total),
  UNIQUE (order_id, customer_id)
);
CREATE INDEX orders_customer_date_idx ON commerce_orders(customer_id, placed_at DESC);
CREATE INDEX orders_status_date_idx ON commerce_orders(status, placed_at DESC);
CREATE TABLE order_items (
  order_item_id uuid PRIMARY KEY DEFAULT gen_random_uuid(), order_id uuid NOT NULL REFERENCES commerce_orders,
  product_id uuid REFERENCES products ON DELETE SET NULL, seller_id uuid REFERENCES sellers ON DELETE SET NULL,
  sku_snapshot text NOT NULL, product_name_snapshot text NOT NULL,
  quantity integer NOT NULL CHECK (quantity > 0), unit_price numeric(12,2) NOT NULL CHECK (unit_price >= 0),
  line_discount numeric(12,2) NOT NULL DEFAULT 0 CHECK (line_discount >= 0),
  line_total numeric(12,2) NOT NULL CHECK (line_total >= 0),
  CHECK (line_total = unit_price * quantity - line_discount)
);
CREATE INDEX order_items_order_idx ON order_items(order_id);
CREATE INDEX order_items_product_idx ON order_items(product_id);
CREATE TABLE order_discounts (
  order_id uuid NOT NULL REFERENCES commerce_orders, discount_id uuid REFERENCES discounts ON DELETE SET NULL,
  code_snapshot text NOT NULL, amount numeric(12,2) NOT NULL CHECK (amount >= 0),
  PRIMARY KEY (order_id, code_snapshot)
);
CREATE TABLE payments (
  payment_id uuid PRIMARY KEY DEFAULT gen_random_uuid(), order_id uuid NOT NULL REFERENCES commerce_orders,
  provider text NOT NULL, provider_reference text, idempotency_key text UNIQUE,
  amount numeric(12,2) NOT NULL CHECK (amount > 0), currency char(3) NOT NULL,
  status payment_status NOT NULL DEFAULT 'pending', method text,
  created_at timestamptz NOT NULL DEFAULT now(), updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (provider, provider_reference)
);
CREATE INDEX payments_order_idx ON payments(order_id, created_at DESC);
CREATE TABLE deliveries (
  delivery_id uuid PRIMARY KEY DEFAULT gen_random_uuid(), order_id uuid NOT NULL REFERENCES commerce_orders,
  carrier text, tracking_number text UNIQUE, status delivery_status NOT NULL DEFAULT 'label_created',
  shipped_at timestamptz, delivered_at timestamptz, created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE delivery_events (
  event_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY, delivery_id uuid NOT NULL REFERENCES deliveries ON DELETE CASCADE,
  status delivery_status NOT NULL, description text, location text, occurred_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX delivery_events_timeline_idx ON delivery_events(delivery_id, occurred_at);
CREATE TABLE order_status_history (
  history_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY, order_id uuid NOT NULL REFERENCES commerce_orders,
  old_status order_status, new_status order_status NOT NULL, changed_at timestamptz NOT NULL DEFAULT now(), changed_by text DEFAULT current_user, note text
);

-- Keep modification timestamps and order status history consistent.
CREATE FUNCTION set_updated_at() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN NEW.updated_at := now(); RETURN NEW; END $$;
CREATE TRIGGER customers_updated_at BEFORE UPDATE ON customers FOR EACH ROW EXECUTE FUNCTION set_updated_at();
CREATE TRIGGER products_updated_at BEFORE UPDATE ON products FOR EACH ROW EXECUTE FUNCTION set_updated_at();
CREATE TRIGGER inventory_updated_at BEFORE UPDATE ON inventory FOR EACH ROW EXECUTE FUNCTION set_updated_at();
CREATE TRIGGER carts_updated_at BEFORE UPDATE ON shopping_carts FOR EACH ROW EXECUTE FUNCTION set_updated_at();
CREATE TRIGGER orders_updated_at BEFORE UPDATE ON commerce_orders FOR EACH ROW EXECUTE FUNCTION set_updated_at();
CREATE TRIGGER payments_updated_at BEFORE UPDATE ON payments FOR EACH ROW EXECUTE FUNCTION set_updated_at();
CREATE FUNCTION record_order_status_change() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  IF TG_OP='INSERT' THEN
    INSERT INTO order_status_history(order_id,new_status) VALUES (NEW.order_id,NEW.status);
  ELSIF NEW.status IS DISTINCT FROM OLD.status THEN
    INSERT INTO order_status_history(order_id,old_status,new_status) VALUES (NEW.order_id,OLD.status,NEW.status);
  END IF;
  RETURN NEW;
END $$;
CREATE TRIGGER order_status_history_trigger AFTER INSERT OR UPDATE OF status ON commerce_orders
FOR EACH ROW EXECUTE FUNCTION record_order_status_change();

-- Atomic cart checkout. Reserves stock and snapshots price/SKU/name under row locks.
-- Shipping/tax must be calculated by the caller and supplied explicitly.
CREATE FUNCTION place_order(
  p_customer_id uuid, p_cart_id uuid, p_shipping_address jsonb,
  p_shipping_total numeric DEFAULT 0, p_tax_total numeric DEFAULT 0,
  p_discount_code text DEFAULT NULL
) RETURNS uuid LANGUAGE plpgsql AS $$
DECLARE
  v_order_id uuid := gen_random_uuid(); v_currency char(3); v_subtotal numeric(12,2);
  v_discount numeric(12,2) := 0; v_discount_id uuid; v_discount_type text; v_discount_value numeric(12,2);
  v_min numeric(12,2); v_max_uses integer; v_uses integer; v_starts timestamptz; v_ends timestamptz;
  v_total numeric(12,2); rec record;
BEGIN
  IF p_shipping_total < 0 OR p_tax_total < 0 THEN RAISE EXCEPTION 'Shipping and tax must be nonnegative'; END IF;
  SELECT currency INTO v_currency FROM shopping_carts
    WHERE cart_id=p_cart_id AND customer_id=p_customer_id AND status='active' FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Active cart not found'; END IF;
  IF NOT EXISTS (SELECT 1 FROM cart_items WHERE cart_id=p_cart_id) THEN RAISE EXCEPTION 'Cart is empty'; END IF;
  IF EXISTS (SELECT 1 FROM cart_items ci LEFT JOIN products p USING(product_id) LEFT JOIN inventory i USING(product_id)
             WHERE ci.cart_id=p_cart_id AND (p.product_id IS NULL OR NOT p.is_active OR i.product_id IS NULL)) THEN
    RAISE EXCEPTION 'Cart contains an unavailable product';
  END IF;

  -- Lock inventory rows in deterministic product order to avoid overselling and reduce deadlocks.
  FOR rec IN
    SELECT ci.product_id, ci.quantity, p.seller_id, p.sku, p.name, p.unit_price, p.currency,
           i.on_hand, i.reserved
    FROM cart_items ci JOIN products p USING(product_id) JOIN inventory i USING(product_id)
    WHERE ci.cart_id=p_cart_id AND p.is_active
    ORDER BY ci.product_id FOR UPDATE OF i
  LOOP
    IF rec.currency <> v_currency THEN RAISE EXCEPTION 'All cart products must use cart currency'; END IF;
    IF rec.quantity > rec.on_hand-rec.reserved THEN RAISE EXCEPTION 'Insufficient stock for SKU %',rec.sku; END IF;
  END LOOP;
  SELECT COALESCE(sum(ci.quantity*p.unit_price),0)::numeric(12,2) INTO v_subtotal
  FROM cart_items ci JOIN products p USING(product_id)
  WHERE ci.cart_id=p_cart_id AND p.is_active AND p.currency=v_currency;
  IF v_subtotal <= 0 THEN RAISE EXCEPTION 'Cart has no purchasable items'; END IF;

  IF p_discount_code IS NOT NULL THEN
    SELECT discount_id,discount_type,value,min_subtotal,max_uses,uses_count,starts_at,ends_at
    INTO v_discount_id,v_discount_type,v_discount_value,v_min,v_max_uses,v_uses,v_starts,v_ends
    FROM discounts WHERE code=upper(trim(p_discount_code)) AND is_active FOR UPDATE;
    IF NOT FOUND OR now() < v_starts OR now() >= v_ends THEN RAISE EXCEPTION 'Discount code is invalid or inactive'; END IF;
    IF v_max_uses IS NOT NULL AND v_uses >= v_max_uses THEN RAISE EXCEPTION 'Discount usage limit reached'; END IF;
    IF v_subtotal < v_min THEN RAISE EXCEPTION 'Order does not meet discount minimum'; END IF;
    IF v_discount_type='fixed' THEN
      IF (SELECT currency FROM discounts WHERE discount_id=v_discount_id) <> v_currency THEN RAISE EXCEPTION 'Discount currency mismatch'; END IF;
      v_discount := LEAST(v_discount_value,v_subtotal);
    ELSE v_discount := round(v_subtotal*v_discount_value/100,2); END IF;
  END IF;
  v_total := v_subtotal-v_discount+p_shipping_total+p_tax_total;
  INSERT INTO commerce_orders(order_id,customer_id,currency,subtotal,discount_total,shipping_total,tax_total,grand_total,shipping_address)
  VALUES(v_order_id,p_customer_id,v_currency,v_subtotal,v_discount,p_shipping_total,p_tax_total,v_total,p_shipping_address);

  FOR rec IN
    SELECT ci.product_id,ci.quantity,p.seller_id,p.sku,p.name,p.unit_price
    FROM cart_items ci JOIN products p USING(product_id)
    WHERE ci.cart_id=p_cart_id AND p.is_active ORDER BY ci.product_id
  LOOP
    UPDATE inventory SET reserved=reserved+rec.quantity WHERE product_id=rec.product_id;
    INSERT INTO inventory_movements(product_id,movement_type,quantity,reference_type,reference_id)
    VALUES(rec.product_id,'reservation',rec.quantity,'order',v_order_id);
    INSERT INTO order_items(order_id,product_id,seller_id,sku_snapshot,product_name_snapshot,quantity,unit_price,line_total)
    VALUES(v_order_id,rec.product_id,rec.seller_id,rec.sku,rec.name,rec.quantity,rec.unit_price,rec.quantity*rec.unit_price);
  END LOOP;
  IF p_discount_code IS NOT NULL THEN
    INSERT INTO order_discounts(order_id,discount_id,code_snapshot,amount)
    VALUES(v_order_id,v_discount_id,upper(trim(p_discount_code)),v_discount);
    UPDATE discounts SET uses_count=uses_count+1 WHERE discount_id=v_discount_id;
  END IF;
  UPDATE shopping_carts SET status='converted',converted_at=now() WHERE cart_id=p_cart_id;
  RETURN v_order_id;
END $$;

-- Capture confirmation: converts reserved stock into a sale. Call once payment is captured.
CREATE FUNCTION confirm_order_paid(p_order_id uuid) RETURNS void LANGUAGE plpgsql AS $$
DECLARE rec record;
BEGIN
  PERFORM 1 FROM commerce_orders WHERE order_id=p_order_id AND status='pending_payment' FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Order is not awaiting payment'; END IF;
  IF COALESCE((SELECT sum(amount) FROM payments WHERE order_id=p_order_id AND status='captured'),0)
       < (SELECT grand_total FROM commerce_orders WHERE order_id=p_order_id) THEN
    RAISE EXCEPTION 'Captured payments do not cover the order total';
  END IF;
  FOR rec IN SELECT product_id,sum(quantity)::integer quantity FROM order_items WHERE order_id=p_order_id AND product_id IS NOT NULL GROUP BY product_id ORDER BY product_id
  LOOP
    UPDATE inventory SET on_hand=on_hand-rec.quantity,reserved=reserved-rec.quantity WHERE product_id=rec.product_id;
    INSERT INTO inventory_movements(product_id,movement_type,quantity,reference_type,reference_id)
    VALUES(rec.product_id,'sale',rec.quantity,'order',p_order_id);
  END LOOP;
  UPDATE commerce_orders SET status='paid' WHERE order_id=p_order_id;
END $$;

-- Release reservations when an unpaid order is cancelled.
CREATE FUNCTION cancel_unpaid_order(p_order_id uuid) RETURNS void LANGUAGE plpgsql AS $$
DECLARE rec record;
BEGIN
  PERFORM 1 FROM commerce_orders WHERE order_id=p_order_id AND status='pending_payment' FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Order is not awaiting payment'; END IF;
  FOR rec IN SELECT product_id,sum(quantity)::integer quantity FROM order_items WHERE order_id=p_order_id AND product_id IS NOT NULL GROUP BY product_id ORDER BY product_id
  LOOP
    UPDATE inventory SET reserved=reserved-rec.quantity WHERE product_id=rec.product_id;
    INSERT INTO inventory_movements(product_id,movement_type,quantity,reference_type,reference_id)
    VALUES(rec.product_id,'release',rec.quantity,'order',p_order_id);
  END LOOP;
  UPDATE commerce_orders SET status='cancelled' WHERE order_id=p_order_id;
END $$;

COMMIT;
