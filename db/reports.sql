-- Sales by day (captured/paid orders; excludes cancelled and refunded orders)
SELECT date_trunc('day',o.placed_at)::date AS sales_date, o.currency,
       count(*) AS order_count, sum(o.subtotal) AS gross_subtotal,
       sum(o.discount_total) AS discounts, sum(o.tax_total) AS tax,
       sum(o.shipping_total) AS shipping, sum(o.grand_total) AS net_sales
FROM commerce.commerce_orders o
WHERE o.status IN ('paid','processing','shipped','delivered')
  AND o.placed_at >= $1 AND o.placed_at < $2
GROUP BY 1,2 ORDER BY 1,2;

-- Best-selling products by units and net item revenue
SELECT oi.product_id, oi.sku_snapshot, oi.product_name_snapshot,
       sum(oi.quantity) AS units_sold, sum(oi.line_total) AS net_item_revenue
FROM commerce.order_items oi JOIN commerce.commerce_orders o USING(order_id)
WHERE o.status IN ('paid','processing','shipped','delivered')
  AND o.placed_at >= $1 AND o.placed_at < $2
GROUP BY oi.product_id,oi.sku_snapshot,oi.product_name_snapshot
ORDER BY units_sold DESC, net_item_revenue DESC LIMIT $3;

-- Customer purchasing analytics (lifetime and recent 90-day behavior)
SELECT c.customer_id,c.email,c.first_name,c.last_name,
       count(o.order_id) FILTER (WHERE o.status IN ('paid','processing','shipped','delivered')) AS completed_orders,
       coalesce(sum(o.grand_total) FILTER (WHERE o.status IN ('paid','processing','shipped','delivered')),0) AS lifetime_spend,
       max(o.placed_at) FILTER (WHERE o.status IN ('paid','processing','shipped','delivered')) AS last_purchase_at,
       count(o.order_id) FILTER (WHERE o.placed_at >= now()-interval '90 days'
         AND o.status IN ('paid','processing','shipped','delivered')) AS orders_last_90_days
FROM commerce.customers c LEFT JOIN commerce.commerce_orders o USING(customer_id)
GROUP BY c.customer_id ORDER BY lifetime_spend DESC;

-- Current inventory and reorder candidates
SELECT p.seller_id,p.product_id,p.sku,p.name,i.on_hand,i.reserved,
       i.on_hand-i.reserved AS available
FROM commerce.products p JOIN commerce.inventory i USING(product_id)
WHERE p.is_active AND i.on_hand-i.reserved <= $1
ORDER BY available,p.sku;
