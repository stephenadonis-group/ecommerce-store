# Phase — MySQL Database Guide (NovaStore on EKS)

This guide explains how to connect to the MySQL database running inside the EKS cluster and query the tables used by the NovaStore Spring Boot API.

It is the post-deploy companion to the Argo CD / Helm / CI docs — once the `novastore` app is **Synced** and pods are **Ready**, every command below works as-is.

---

## How the database is set up

NovaStore runs **one MySQL 8 pod** in the `novastore` namespace (Helm Deployment + PVC `mysql-pvc`, not a multi-replica StatefulSet). The Spring Boot backend uses a single database named **`novastore`**.

Hibernate (`ddl-auto: update`) plus SQL init / seed logic create and fill tables. Isolation is one shared schema (default database), not schema-per-service.

| Table | Description |
| --- | --- |
| `users` | Registered accounts (email, first/last name, bcrypt password, phone) |
| `categories` | Product categories (name, slug) |
| `products` | Catalog (title, price, stock, brand, category, rating, images metadata) |
| `product_images` | Extra product image URLs |
| `carts` | Cart header per user |
| `cart_items` | Lines in a cart (product, quantity) |
| `wishlists` | Wishlist header per user |
| `wishlist_products` | Products on a wishlist |
| `orders` | Placed orders (total, status, user, timestamps) |
| `order_items` | Lines on an order (product, quantity, price) |
| `reviews` | Product reviews |

The backend connects with:

```text
jdbc:mysql://mysql:3306/novastore?...
```

Credentials come from the Kubernetes Secret **`mysql-secret`** (`mysql-user`, `mysql-password`, `mysql-root-password`) — not from values committed to git.

---

## Step 1 — Point kubectl at the cluster

```bash
aws eks update-kubeconfig --name novastore-cluster --region us-east-1
# use your real cluster name / region

kubectl -n novastore get pods -l app=mysql
# Expect: mysql-…   1/1   Running
```

---

## Step 2 — Get the database password from the Secret

```bash
# App user password (what the backend uses)
DB_PASSWORD=$(kubectl get secret -n novastore mysql-secret \
  -o jsonpath='{.data.mysql-password}' | base64 -d)

DB_USER=$(kubectl get secret -n novastore mysql-secret \
  -o jsonpath='{.data.mysql-user}' | base64 -d)

echo "user=$DB_USER"
# Optional: echo "$DB_PASSWORD"   # avoid printing in shared terminals
```

Root (only if needed for admin tasks):

```bash
ROOT_PASSWORD=$(kubectl get secret -n novastore mysql-secret \
  -o jsonpath='{.data.mysql-root-password}' | base64 -d)
```

How this works:

- `kubectl get secret` reads the Secret object  
- `-o jsonpath='{.data.…}'` extracts the base64 field  
- `| base64 -d` decodes it  

---

## Step 3 — Connect to MySQL

Find the MySQL pod name (Deployment pods are not always `mysql-0`):

```bash
MYSQL_POD=$(kubectl -n novastore get pod -l app=mysql -o jsonpath='{.items[0].metadata.name}')
echo "$MYSQL_POD"
```

### Option A — Single query (one-liner)

```bash
kubectl -n novastore exec "$MYSQL_POD" -- \
  mysql -u"$DB_USER" -p"$DB_PASSWORD" novastore \
  -e "SHOW TABLES;"
```

### Option B — Interactive shell

```bash
kubectl -n novastore exec -it "$MYSQL_POD" -- \
  mysql -u"$DB_USER" -p"$DB_PASSWORD" novastore
```

You should see the `mysql>` prompt. Useful commands:

```sql
SHOW TABLES;
DESCRIBE users;
DESCRIBE orders;
SELECT COUNT(*) FROM products;
EXIT;
```

### Option C — As root (admin)

```bash
kubectl -n novastore exec -it "$MYSQL_POD" -- \
  mysql -uroot -p"$ROOT_PASSWORD" novastore
```

Prefer the app user for day-to-day reads. Use root only when you need grants or full admin rights.

---

## Step 4 — Query the core tables

### users

Login identity (what `/api/auth/register` and `/api/auth/login` use).

| Column | Typical use |
| --- | --- |
| `id` | Primary key; FK target for orders / carts |
| `email` | Unique login |
| `password` | Bcrypt hash (never store or display raw passwords) |
| `first_name` / `last_name` | Display name |
| `phone` | Optional |
| `created_at` | Signup time |

```bash
kubectl -n novastore exec "$MYSQL_POD" -- \
  mysql -u"$DB_USER" -p"$DB_PASSWORD" novastore -e \
  "SELECT id, email, first_name, last_name, created_at FROM users ORDER BY created_at DESC;"

kubectl -n novastore exec "$MYSQL_POD" -- \
  mysql -u"$DB_USER" -p"$DB_PASSWORD" novastore -e \
  "SELECT COUNT(*) AS total_users FROM users;"

kubectl -n novastore exec "$MYSQL_POD" -- \
  mysql -u"$DB_USER" -p"$DB_PASSWORD" novastore -e \
  "SELECT id, email, first_name FROM users WHERE email = 'stephenadonis@gmail.com';"
```

### categories

```bash
kubectl -n novastore exec "$MYSQL_POD" -- \
  mysql -u"$DB_USER" -p"$DB_PASSWORD" novastore -e \
  "SELECT id, name, slug FROM categories ORDER BY id;"
```

### products

Catalog rows (seeded / synced by the backend).

```bash
kubectl -n novastore exec "$MYSQL_POD" -- \
  mysql -u"$DB_USER" -p"$DB_PASSWORD" novastore -e \
  "SELECT id, title, brand, category, price, stock, rating FROM products ORDER BY id LIMIT 20;"

kubectl -n novastore exec "$MYSQL_POD" -- \
  mysql -u"$DB_USER" -p"$DB_PASSWORD" novastore -e \
  "SELECT COUNT(*) AS total_products FROM products;"

kubectl -n novastore exec "$MYSQL_POD" -- \
  mysql -u"$DB_USER" -p"$DB_PASSWORD" novastore -e \
  "SELECT category, COUNT(*) AS n,
          ROUND(AVG(price), 2) AS avg_price,
          ROUND(MIN(price), 2) AS min_price,
          ROUND(MAX(price), 2) AS max_price
   FROM products GROUP BY category ORDER BY n DESC;"
```

### orders + order_items

Orders are written when a logged-in user places an order through the API.

```bash
# Orders with customer email
kubectl -n novastore exec "$MYSQL_POD" -- \
  mysql -u"$DB_USER" -p"$DB_PASSWORD" novastore -e \
  "SELECT o.id AS order_id, u.email, u.first_name, u.last_name,
          o.total_amount, o.status, o.created_at
   FROM orders o
   JOIN users u ON o.user_id = u.id
   ORDER BY o.created_at DESC;"

# Line items for all orders
kubectl -n novastore exec "$MYSQL_POD" -- \
  mysql -u"$DB_USER" -p"$DB_PASSWORD" novastore -e \
  "SELECT oi.order_id, oi.product_id, oi.quantity, oi.price,
          (oi.quantity * oi.price) AS subtotal
   FROM order_items oi
   ORDER BY oi.order_id;"

# Full breakdown: who ordered what
kubectl -n novastore exec "$MYSQL_POD" -- \
  mysql -u"$DB_USER" -p"$DB_PASSWORD" novastore -e \
  "SELECT o.id AS order_id, u.email AS customer,
          p.title AS product, oi.quantity, oi.price AS unit_price,
          (oi.quantity * oi.price) AS subtotal,
          o.total_amount AS order_total, o.status, o.created_at
   FROM orders o
   JOIN users u ON o.user_id = u.id
   JOIN order_items oi ON oi.order_id = o.id
   LEFT JOIN products p ON oi.product_id = p.id
   ORDER BY o.id, p.title;"
```

### carts / cart_items

```bash
kubectl -n novastore exec "$MYSQL_POD" -- \
  mysql -u"$DB_USER" -p"$DB_PASSWORD" novastore -e \
  "SELECT c.id AS cart_id, u.email, ci.product_id, ci.quantity
   FROM carts c
   JOIN users u ON c.user_id = u.id
   LEFT JOIN cart_items ci ON ci.cart_id = c.id
   ORDER BY u.email;"
```

### wishlists

```bash
kubectl -n novastore exec "$MYSQL_POD" -- \
  mysql -u"$DB_USER" -p"$DB_PASSWORD" novastore -e \
  "SELECT w.id AS wishlist_id, u.email, wp.product_id
   FROM wishlists w
   JOIN users u ON w.user_id = u.id
   LEFT JOIN wishlist_products wp ON wp.wishlist_id = w.id
   ORDER BY u.email;"
```

### reviews

```bash
kubectl -n novastore exec "$MYSQL_POD" -- \
  mysql -u"$DB_USER" -p"$DB_PASSWORD" novastore -e \
  "SELECT * FROM reviews ORDER BY id DESC LIMIT 20;"
```

---

## Step 5 — Dashboard / sanity queries

```bash
# Row counts
kubectl -n novastore exec "$MYSQL_POD" -- \
  mysql -u"$DB_USER" -p"$DB_PASSWORD" novastore -e \
  "SELECT
     (SELECT COUNT(*) FROM users) AS users,
     (SELECT COUNT(*) FROM products) AS products,
     (SELECT COUNT(*) FROM categories) AS categories,
     (SELECT COUNT(*) FROM orders) AS orders,
     (SELECT COUNT(*) FROM order_items) AS order_items,
     (SELECT COALESCE(SUM(total_amount), 0) FROM orders) AS revenue;"

# Orders by status
kubectl -n novastore exec "$MYSQL_POD" -- \
  mysql -u"$DB_USER" -p"$DB_PASSWORD" novastore -e \
  "SELECT status, COUNT(*) AS n, SUM(total_amount) AS volume
   FROM orders GROUP BY status;"

# Top products by order quantity
kubectl -n novastore exec "$MYSQL_POD" -- \
  mysql -u"$DB_USER" -p"$DB_PASSWORD" novastore -e \
  "SELECT p.title, SUM(oi.quantity) AS qty_sold, SUM(oi.quantity * oi.price) AS revenue
   FROM order_items oi
   JOIN products p ON p.id = oi.product_id
   GROUP BY p.id, p.title
   ORDER BY qty_sold DESC
   LIMIT 10;"
```

If `products` is `0` after a fresh deploy, the backend seed may still be running or failed — check backend logs and that MySQL was Ready before the backend finished starting.

---

## Quick copy-paste: interactive session

```bash
aws eks update-kubeconfig --name novastore-cluster --region us-east-1

MYSQL_POD=$(kubectl -n novastore get pod -l app=mysql -o jsonpath='{.items[0].metadata.name}')
DB_USER=$(kubectl get secret -n novastore mysql-secret -o jsonpath='{.data.mysql-user}' | base64 -d)
DB_PASSWORD=$(kubectl get secret -n novastore mysql-secret -o jsonpath='{.data.mysql-password}' | base64 -d)

kubectl -n novastore exec -it "$MYSQL_POD" -- \
  mysql -u"$DB_USER" -p"$DB_PASSWORD" novastore
```

Inside `mysql>`:

```sql
SHOW TABLES;
SELECT id, email, first_name FROM users LIMIT 10;
SELECT COUNT(*) FROM products;
SELECT id, total_amount, status, created_at FROM orders ORDER BY created_at DESC LIMIT 10;
EXIT;
```

---

## Connection details (reference)

| Setting | Value |
| --- | --- |
| Host (in-cluster) | `mysql.novastore.svc.cluster.local` (or `mysql` inside the namespace) |
| Port | `3306` |
| Database | `novastore` |
| Username | from Secret key `mysql-user` |
| Password | from Secret key `mysql-password` |
| Root password | from Secret key `mysql-root-password` |
| Namespace | `novastore` |
| Label selector | `app=mysql` |
| Service | `mysql` |
| PVC | `mysql-pvc` |
| Secret | `mysql-secret` |

The backend env vars map as:

| Env | Secret key |
| --- | --- |
| `DB_USERNAME` | `mysql-user` |
| `DB_PASSWORD` | `mysql-password` |
| `DB_URL` | `jdbc:mysql://mysql:3306/novastore?...` |

**Production:** do not put real passwords in `values.yaml` in git. Use the in-cluster Secret (External Secrets / Sealed Secrets / one-time apply). Rotate credentials carefully: MySQL data dir keeps the password that was set at first init; changing only the Secret without aligning MySQL users causes `Access denied`.

---

## Connecting from your laptop (optional)

Port-forward the Service, then use any MySQL client (CLI, DBeaver, TablePlus):

```bash
kubectl -n novastore port-forward svc/mysql 3307:3306
```

| Setting | Value |
| --- | --- |
| Host | `127.0.0.1` |
| Port | `3307` |
| Database | `novastore` |
| Username | value of `mysql-user` |
| Password | value of `mysql-password` |

Stop with `Ctrl-C` in the port-forward terminal.

---

## Troubleshooting

| Symptom | Likely cause | Fix |
| --- | --- | --- |
| `Access denied for user` | Secret does not match users created at first PVC init | Align Secret with existing MySQL users, or recreate PVC **only if** you accept data loss |
| `Can't connect to MySQL server` | Pod not Ready / wrong pod name | `kubectl -n novastore get pods -l app=mysql` |
| `Unable to lock ./ibdata1` | Two MySQL pods on one PVC | Scale Deployment to 1; delete extra pods |
| `products` count is 0 | Seed did not run or backend started too early | Check backend logs; restart backend after MySQL is Ready |
| Empty `orders` | No authenticated checkout yet | Place an order via the UI/API while logged in |
| `kubectl exec` TLS timeout | API ↔ kubelet connectivity | Fix node/API health; retry later |

---

## Related docs

- Argo CD (NovaStore Application)  
- GitHub Actions (image + values bump)  
- Traefik / HTTPS  
- Observability (Actuator metrics — separate from SQL access)  
