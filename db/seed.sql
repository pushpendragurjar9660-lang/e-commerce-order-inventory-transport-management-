-- Optional demo catalog; safe to re-run.
SET search_path TO commerce, public;
INSERT INTO sellers(name,email) VALUES ('Demo Store','seller@example.com') ON CONFLICT(email) DO NOTHING;
INSERT INTO categories(name,slug,description) VALUES
 ('Electronics','electronics','Devices and accessories'),('Home','home','Home essentials'),('Fashion','fashion','Clothing and accessories')
ON CONFLICT(slug) DO NOTHING;
WITH s AS (SELECT seller_id FROM sellers WHERE email='seller@example.com'),
p AS (
 INSERT INTO products(seller_id,sku,name,description,currency,unit_price)
 SELECT s.seller_id,v.sku,v.name,v.description,'INR',v.price FROM s CROSS JOIN (VALUES
  ('DEMO-001','Wireless Headphones','Bluetooth headphones with long battery life',2499.00),
  ('DEMO-002','Desk Lamp','Warm LED lamp with adjustable neck',1299.00),
  ('DEMO-003','Everyday Backpack','Water-resistant daily backpack',1899.00),
  ('DEMO-004','Insulated Bottle','750 ml stainless steel bottle',799.00),
  ('DEMO-005','Mechanical Keyboard','Compact keyboard with tactile switches',3999.00),
  ('DEMO-006','Cotton T-Shirt','Soft regular-fit cotton tee',699.00)
 ) AS v(sku,name,description,price)
 ON CONFLICT(seller_id,sku) DO UPDATE SET name=excluded.name,description=excluded.description,unit_price=excluded.unit_price
 RETURNING product_id,sku
)
INSERT INTO inventory(product_id,on_hand) SELECT product_id, CASE WHEN sku='DEMO-001' THEN 18 WHEN sku='DEMO-002' THEN 32 WHEN sku='DEMO-003' THEN 12 WHEN sku='DEMO-004' THEN 40 WHEN sku='DEMO-005' THEN 8 ELSE 24 END FROM p
ON CONFLICT(product_id) DO NOTHING;
WITH p AS (SELECT product_id,sku FROM products WHERE sku IN ('DEMO-001','DEMO-005')),
c AS (SELECT category_id FROM categories WHERE slug='electronics')
INSERT INTO product_categories(product_id,category_id) SELECT p.product_id,c.category_id FROM p CROSS JOIN c ON CONFLICT DO NOTHING;
WITH p AS (SELECT product_id FROM products WHERE sku='DEMO-002'),c AS (SELECT category_id FROM categories WHERE slug='home')
INSERT INTO product_categories SELECT p.product_id,c.category_id FROM p CROSS JOIN c ON CONFLICT DO NOTHING;
WITH p AS (SELECT product_id FROM products WHERE sku IN ('DEMO-003','DEMO-006')),c AS (SELECT category_id FROM categories WHERE slug='fashion')
INSERT INTO product_categories SELECT p.product_id,c.category_id FROM p CROSS JOIN c ON CONFLICT DO NOTHING;
