-- ============================================================
-- SmartStock DBMS - Store & Inventory Management System
-- Microsoft SQL Server (T-SQL) Compatible Schema
-- ============================================================

IF DB_ID('smartstock_db') IS NULL
    CREATE DATABASE smartstock_db;
GO

USE smartstock_db;
GO

IF OBJECT_ID('audit_logs', 'U') IS NOT NULL DROP TABLE audit_logs;
IF OBJECT_ID('orders', 'U') IS NOT NULL DROP TABLE orders;
IF OBJECT_ID('products', 'U') IS NOT NULL DROP TABLE products;
IF OBJECT_ID('suppliers', 'U') IS NOT NULL DROP TABLE suppliers;
IF OBJECT_ID('categories', 'U') IS NOT NULL DROP TABLE categories;
IF OBJECT_ID('admins', 'U') IS NOT NULL DROP TABLE admins;
GO

CREATE TABLE admins (
    id INT IDENTITY(1,1) PRIMARY KEY,
    username NVARCHAR(50) NOT NULL UNIQUE,
    password_hash NVARCHAR(255) NOT NULL,
    full_name NVARCHAR(100) NOT NULL,
    role NVARCHAR(30) NOT NULL DEFAULT 'Administrator',
    created_at DATETIME2 DEFAULT GETDATE()
);

CREATE TABLE categories (
    id INT IDENTITY(1,1) PRIMARY KEY,
    name NVARCHAR(80) NOT NULL UNIQUE,
    description NVARCHAR(255) NULL,
    created_at DATETIME2 DEFAULT GETDATE()
);

CREATE TABLE suppliers (
    id INT IDENTITY(1,1) PRIMARY KEY,
    name NVARCHAR(100) NOT NULL,
    email NVARCHAR(120) NOT NULL UNIQUE,
    phone NVARCHAR(30) NOT NULL,
    city NVARCHAR(60) NOT NULL,
    created_at DATETIME2 DEFAULT GETDATE()
);

CREATE TABLE products (
    id INT IDENTITY(1,1) PRIMARY KEY,
    sku NVARCHAR(40) NOT NULL UNIQUE,
    name NVARCHAR(120) NOT NULL,
    category_id INT NOT NULL,
    supplier_id INT NOT NULL,
    price DECIMAL(10, 2) NOT NULL CHECK (price >= 0),
    stock_qty INT NOT NULL DEFAULT 0 CHECK (stock_qty >= 0),
    image_url NVARCHAR(255) NULL,
    description NVARCHAR(MAX) NULL,
    created_at DATETIME2 DEFAULT GETDATE(),
    updated_at DATETIME2 DEFAULT GETDATE(),
    CONSTRAINT fk_products_category FOREIGN KEY (category_id) REFERENCES categories(id),
    CONSTRAINT fk_products_supplier FOREIGN KEY (supplier_id) REFERENCES suppliers(id)
);

CREATE TABLE orders (
    id INT IDENTITY(1,1) PRIMARY KEY,
    product_id INT NULL,
    product_name NVARCHAR(120) NOT NULL,
    product_sku NVARCHAR(40) NOT NULL,
    customer_name NVARCHAR(100) NOT NULL,
    customer_phone NVARCHAR(30) NULL,
    delivery_address NVARCHAR(255) NULL,
    quantity INT NOT NULL CHECK (quantity > 0),
    unit_price DECIMAL(10, 2) NOT NULL,
    total_amount DECIMAL(10, 2) NOT NULL,
    payment_method NVARCHAR(40) NOT NULL DEFAULT 'bKash',
    payment_ref NVARCHAR(80) NOT NULL,
    payment_status NVARCHAR(30) NOT NULL DEFAULT 'Paid',
    delivery_courier NVARCHAR(40) NOT NULL DEFAULT 'Steadfast',
    tracking_code NVARCHAR(50) NOT NULL,
    delivery_status NVARCHAR(30) NOT NULL DEFAULT 'Pending',
    created_at DATETIME2 DEFAULT GETDATE(),
    updated_at DATETIME2 DEFAULT GETDATE(),
    CONSTRAINT fk_orders_product FOREIGN KEY (product_id) REFERENCES products(id) ON DELETE SET NULL
);

CREATE TABLE audit_logs (
    id INT IDENTITY(1,1) PRIMARY KEY,
    action_type NVARCHAR(20) NOT NULL,
    table_name NVARCHAR(50) NOT NULL,
    record_id INT NULL,
    sql_preview NVARCHAR(MAX) NOT NULL,
    actor NVARCHAR(50) NOT NULL DEFAULT 'admin',
    created_at DATETIME2 DEFAULT GETDATE()
);
GO
