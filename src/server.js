require('dotenv').config();
const express = require('express');
const helmet = require('helmet');
const morgan = require('morgan');
const { Pool } = require('pg');
const path = require('path');

const app = express();
const pool = new Pool({ connectionString: process.env.DATABASE_URL, ssl: process.env.DB_SSL === 'true' ? { rejectUnauthorized: false } : undefined });
app.use(helmet({ contentSecurityPolicy: false }));
app.use(express.json({ limit: '32kb' }));
app.use(morgan('tiny'));
app.use(express.static(path.join(__dirname, '..', 'public')));
const asyncRoute = fn => (req,res,next) => Promise.resolve(fn(req,res,next)).catch(next);
const adminOnly = (req,res,next) => {
  const key = process.env.ADMIN_API_KEY;
  if (key && req.get('x-admin-key') !== key) return res.status(401).json({error:'Admin key is missing or invalid'});
  next();
};
const validEmail = s => typeof s === 'string' && /^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(s);

app.get('/api/health', asyncRoute(async (_req,res) => { await pool.query('SELECT 1'); res.json({ok:true}); }));
app.get('/api/categories', asyncRoute(async (_req,res) => {
  const {rows}=await pool.query('SELECT category_id,name,slug FROM commerce.categories WHERE is_active ORDER BY name'); res.json(rows);
}));
app.get('/api/products', asyncRoute(async (req,res) => {
  const values=[]; let filter='';
  if (req.query.category) { values.push(req.query.category); filter='AND EXISTS (SELECT 1 FROM commerce.product_categories pc JOIN commerce.categories c USING(category_id) WHERE pc.product_id=p.product_id AND c.slug=$1)'; }
  if (req.query.search) { values.push(`%${String(req.query.search).slice(0,80)}%`); filter+=` AND (p.name ILIKE $${values.length} OR p.description ILIKE $${values.length} OR p.sku ILIKE $${values.length})`; }
  const {rows}=await pool.query(`SELECT p.product_id,p.sku,p.name,p.description,p.currency,p.unit_price,s.name AS seller_name,COALESCE(i.on_hand-i.reserved,0) AS available,COALESCE(array_agg(DISTINCT c.name) FILTER (WHERE c.name IS NOT NULL),'{}') AS categories FROM commerce.products p JOIN commerce.sellers s USING(seller_id) LEFT JOIN commerce.inventory i USING(product_id) LEFT JOIN commerce.product_categories pc USING(product_id) LEFT JOIN commerce.categories c USING(category_id) WHERE p.is_active AND s.status='active' ${filter} GROUP BY p.product_id,s.name,i.on_hand,i.reserved ORDER BY p.created_at DESC`,values);
  res.json(rows);
}));
app.get('/api/dashboard', asyncRoute(async (_req,res) => {
 const sql=`SELECT (SELECT count(*) FROM commerce.products WHERE is_active) products,
 (SELECT count(*) FROM commerce.customers) customers,
 (SELECT count(*) FROM commerce.commerce_orders WHERE placed_at >= date_trunc('month',now()) AND status NOT IN ('cancelled','refunded')) month_orders,
 (SELECT COALESCE(sum(grand_total),0) FROM commerce.commerce_orders WHERE placed_at >= date_trunc('month',now()) AND status IN ('paid','processing','shipped','delivered')) month_sales,
 (SELECT count(*) FROM commerce.inventory i JOIN commerce.products p USING(product_id) WHERE p.is_active AND i.on_hand-i.reserved <= 5) low_stock`;
 const [{rows:[stats]}]=await Promise.all([pool.query(sql)]); res.json(stats);
}));
app.get('/api/orders', asyncRoute(async (req,res) => {
 const limit=Math.min(Math.max(Number(req.query.limit)||50,1),100);
 const {rows}=await pool.query(`SELECT o.order_id,o.order_number,o.status,o.currency,o.subtotal,o.discount_total,o.shipping_total,o.tax_total,o.grand_total,o.placed_at,c.first_name,c.last_name,c.email,count(oi.order_item_id)::int AS item_count FROM commerce.commerce_orders o JOIN commerce.customers c USING(customer_id) LEFT JOIN commerce.order_items oi USING(order_id) GROUP BY o.order_id,c.customer_id ORDER BY o.placed_at DESC LIMIT $1`,[limit]); res.json(rows);
}));
app.post('/api/orders', asyncRoute(async (req,res) => {
 const {firstName,lastName,email,phone,items,address}=req.body||{};
 if (!firstName||!lastName||!validEmail(email)||!Array.isArray(items)||items.length<1||items.length>30||!address?.line1||!address?.city||!address?.postalCode||!address?.countryCode) return res.status(400).json({error:'Enter valid customer, delivery address, and cart details'});
 const client=await pool.connect();
 try {
  await client.query('BEGIN');
  let {rows}=await client.query(`INSERT INTO commerce.customers(email,first_name,last_name,phone) VALUES(lower($1),$2,$3,$4) ON CONFLICT(email) DO UPDATE SET first_name=excluded.first_name,last_name=excluded.last_name,phone=COALESCE(excluded.phone,commerce.customers.phone) RETURNING customer_id`,[email.trim(),String(firstName).trim(),String(lastName).trim(),phone||null]);
  const customerId=rows[0].customer_id;
  const currencies=[...new Set(items.map(x=>String(x.currency||'INR').toUpperCase()))];
  if(currencies.length!==1) throw Object.assign(new Error('All items must use the same currency'),{status:400});
  let cart=await client.query(`INSERT INTO commerce.shopping_carts(customer_id,currency) VALUES($1,$2) RETURNING cart_id`,[customerId,currencies[0]]);
  for(const item of items){ const q=Number(item.quantity); if(!Number.isInteger(q)||q<1||q>99) throw Object.assign(new Error('Invalid item quantity'),{status:400}); await client.query(`INSERT INTO commerce.cart_items(cart_id,product_id,quantity) VALUES($1,$2,$3) ON CONFLICT(cart_id,product_id) DO UPDATE SET quantity=excluded.quantity`,[cart.rows[0].cart_id,item.productId,q]); }
  const addr={recipient:`${firstName} ${lastName}`,line1:address.line1,line2:address.line2||null,city:address.city,region:address.region||null,postal_code:address.postalCode,country_code:String(address.countryCode).toUpperCase(),phone:phone||null};
  const placed=await client.query('SELECT commerce.place_order($1,$2,$3::jsonb,0,0,$4) AS order_id',[customerId,cart.rows[0].cart_id,JSON.stringify(addr),req.body.discountCode||null]);
  await client.query('COMMIT'); res.status(201).json({orderId:placed.rows[0].order_id,message:'Order received. Payment is pending.'});
 }catch(err){await client.query('ROLLBACK');throw err;}finally{client.release();}
}));
app.patch('/api/orders/:id/status',adminOnly,asyncRoute(async(req,res)=>{
 const allowed=['processing','shipped','delivered','cancelled']; if(!allowed.includes(req.body.status)) return res.status(400).json({error:'Unsupported order status'});
 const {rows}=await pool.query(`UPDATE commerce.commerce_orders SET status=$2 WHERE order_id=$1 AND status IN ('paid','processing','shipped','pending_payment') RETURNING order_id,status`,[req.params.id,req.body.status]);
 if(!rows.length)return res.status(404).json({error:'Order not found or cannot be updated'});res.json(rows[0]);
}));
app.patch('/api/inventory/:productId',adminOnly,asyncRoute(async(req,res)=>{
 const quantity=Number(req.body.onHand); if(!Number.isInteger(quantity)||quantity<0)return res.status(400).json({error:'onHand must be a nonnegative integer'});
 const client=await pool.connect();try{await client.query('BEGIN');const before=await client.query('SELECT on_hand,reserved FROM commerce.inventory WHERE product_id=$1 FOR UPDATE',[req.params.productId]);if(!before.rows.length||quantity<before.rows[0].reserved)throw Object.assign(new Error('Product not found or quantity is below reserved stock'),{status:400});const {rows}=await client.query('UPDATE commerce.inventory SET on_hand=$2 WHERE product_id=$1 RETURNING product_id,on_hand,reserved',[req.params.productId,quantity]);const difference=Math.abs(quantity-before.rows[0].on_hand);if(difference)await client.query(`INSERT INTO commerce.inventory_movements(product_id,movement_type,quantity,note) VALUES($1,'adjustment',$2,'Stock adjustment via admin')`,[req.params.productId,difference]);await client.query('COMMIT');res.json(rows[0]);}catch(e){await client.query('ROLLBACK');throw e;}finally{client.release();}
}));
app.get('/api/reports/sales', asyncRoute(async(req,res)=>{
 const start=req.query.start||new Date(Date.now()-30*864e5).toISOString();const end=req.query.end||new Date().toISOString();
 const {rows}=await pool.query(`SELECT date_trunc('day',placed_at)::date AS day,currency,count(*)::int AS orders,sum(subtotal) AS subtotal,sum(discount_total) AS discounts,sum(grand_total) AS sales FROM commerce.commerce_orders WHERE placed_at >= $1 AND placed_at < $2 AND status IN ('paid','processing','shipped','delivered') GROUP BY 1,2 ORDER BY 1`,[start,end]);res.json(rows);
}));
app.use((err,_req,res,_next)=>{console.error(err);res.status(err.status||500).json({error:err.status?err.message:'Something went wrong. Please try again.'});});
const port=Number(process.env.PORT)||3000;
app.listen(port,()=>console.log(`Commerce Desk listening on port ${port}`));
