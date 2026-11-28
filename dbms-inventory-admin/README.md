# SmartStock DBMS — Store & Inventory Management System

A full-stack **Database Management System (DBMS)** course project featuring a live **Storefront Catalog**, a protected **Admin Panel** (Add/Edit/Delete items, categories, suppliers, orders), a **Live SQL Query Console**, an **ER Schema Explorer**, and persistent local database storage.

## Project Structure

- `start.bat` — One-click Windows launcher (starts the server and opens the browser)
- `server.ps1` — Zero-dependency PowerShell HTTP server + Relational Database Engine (`Server.cs` is also included as C# source)
- `public/` — Web frontend (`index.html`, `styles.css`, `app.js`)
- `database/`
  - `db.json` — Live persistent relational database storage
  - `backup.sql` — Auto-generated live SQL dump updated on every write
  - `mysql_schema.sql` — Ready-to-import MySQL 8.0 script (for MySQL Workbench)
  - `mssql_schema.sql` — Ready-to-import SQL Server script (for SSMS)

## How to Execute (Windows)

### Method 1: Double-Click (Easiest)
1. Open the folder: `C:\Users\pc\.gemini\antigravity\scratch\dbms-inventory-admin`
2. Double-click **`start.bat`**.
3. Your browser will open **`http://localhost:8080/`** automatically.

### Method 2: PowerShell / Terminal
```powershell
cd C:\Users\pc\.gemini\antigravity\scratch\dbms-inventory-admin
powershell -NoProfile -ExecutionPolicy Bypass -File .\server.ps1 8080
```
Then open **http://localhost:8080/** in your browser.

## Admin Credentials
- **Username:** `admin`
- **Password:** `admin123`

## Relational Database Schema (6 Tables)
1. `admins` (`id` PK, `username` UNIQUE, `password_hash`, `full_name`, `role`)
2. `categories` (`id` PK, `name` UNIQUE, `description`)
3. `suppliers` (`id` PK, `name`, `email` UNIQUE, `phone`, `city`)
4. `products` (`id` PK, `sku` UNIQUE, `name`, `category_id` FK, `supplier_id` FK, `price` CHECK>=0, `stock_qty` CHECK>=0)
5. `orders` (`id` PK, `product_id` FK, `customer_name`, `quantity` CHECK>0, `unit_price`, `total_amount`, `status`)
6. `audit_logs` (`id` PK, `action_type`, `table_name`, `record_id`, `sql_preview`, `actor`, `created_at`)
