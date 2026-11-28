using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Net;
using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Web.Script.Serialization;

namespace SmartStockDbms
{
    public class AdminRecord
    {
        public int id { get; set; }
        public string username { get; set; }
        public string password_hash { get; set; }
        public string full_name { get; set; }
        public string role { get; set; }
        public string created_at { get; set; }
    }

    public class CategoryRecord
    {
        public int id { get; set; }
        public string name { get; set; }
        public string description { get; set; }
        public string created_at { get; set; }
    }

    public class SupplierRecord
    {
        public int id { get; set; }
        public string name { get; set; }
        public string email { get; set; }
        public string phone { get; set; }
        public string city { get; set; }
        public string created_at { get; set; }
    }

    public class ProductRecord
    {
        public int id { get; set; }
        public string sku { get; set; }
        public string name { get; set; }
        public int category_id { get; set; }
        public int supplier_id { get; set; }
        public double price { get; set; }
        public int stock_qty { get; set; }
        public string description { get; set; }
        public string created_at { get; set; }
        public string updated_at { get; set; }
    }

    public class OrderRecord
    {
        public int id { get; set; }
        public int product_id { get; set; }
        public string customer_name { get; set; }
        public int quantity { get; set; }
        public double unit_price { get; set; }
        public double total_amount { get; set; }
        public string status { get; set; }
        public string created_at { get; set; }
    }

    public class AuditLogRecord
    {
        public int id { get; set; }
        public string action_type { get; set; }
        public string table_name { get; set; }
        public int? record_id { get; set; }
        public string sql_preview { get; set; }
        public string actor { get; set; }
        public string created_at { get; set; }
    }

    public class DatabaseState
    {
        public Dictionary<string, int> nextIds { get; set; }
        public List<AdminRecord> admins { get; set; }
        public List<CategoryRecord> categories { get; set; }
        public List<SupplierRecord> suppliers { get; set; }
        public List<ProductRecord> products { get; set; }
        public List<OrderRecord> orders { get; set; }
        public List<AuditLogRecord> audit_logs { get; set; }
    }

    public class AdminSession
    {
        public string token { get; set; }
        public string username { get; set; }
        public string full_name { get; set; }
        public string role { get; set; }
        public DateTime expires_at { get; set; }
    }

    class Program
    {
        private static readonly object DbLock = new object();
        private static readonly JavaScriptSerializer Json = new JavaScriptSerializer { MaxJsonLength = 16 * 1024 * 1024 };
        private static readonly Dictionary<string, AdminSession> Sessions = new Dictionary<string, AdminSession>();

        private static string BaseDir;
        private static string PublicDir;
        private static string DbFilePath;
        private static string BackupSqlPath;
        private static DatabaseState Db;

        static void Main(string[] args)
        {
            BaseDir = AppDomain.CurrentDomain.BaseDirectory;
            if (!Directory.Exists(Path.Combine(BaseDir, "public")) && Directory.Exists(Path.Combine(Directory.GetCurrentDirectory(), "public")))
            {
                BaseDir = Directory.GetCurrentDirectory();
            }

            PublicDir = Path.Combine(BaseDir, "public");
            string dbDir = Path.Combine(BaseDir, "database");
            if (!Directory.Exists(dbDir)) Directory.CreateDirectory(dbDir);
            DbFilePath = Path.Combine(dbDir, "db.json");
            BackupSqlPath = Path.Combine(dbDir, "backup.sql");

            int port = 8080;
            if (args.Length > 0)
            {
                int parsed;
                if (int.TryParse(args[0], out parsed) && parsed > 0 && parsed < 65536) port = parsed;
            }

            LoadOrInitDatabase();

            HttpListener listener = new HttpListener();
            string prefix = "http://localhost:" + port + "/";
            listener.Prefixes.Add(prefix);
            listener.Start();

            Console.WriteLine("============================================================");
            Console.WriteLine("  SmartStock DBMS Server Running");
            Console.WriteLine("  URL      : " + prefix);
            Console.WriteLine("  Database : " + DbFilePath);
            Console.WriteLine("  SQL Dump : " + BackupSqlPath);
            Console.WriteLine("  Admin    : admin / admin123");
            Console.WriteLine("  Press Ctrl+C to stop the server.");
            Console.WriteLine("============================================================");

            while (true)
            {
                HttpListenerContext ctx = listener.GetContext();
                ThreadPool.QueueUserWorkItem(delegate(object state)
                {
                    HandleRequest((HttpListenerContext)state);
                }, ctx);
            }
        }

        private static string NowIso()
        {
            return DateTime.UtcNow.ToString("yyyy-MM-ddTHH:mm:ssZ", CultureInfo.InvariantCulture);
        }

        private static string Sha256Hex(string input)
        {
            using (SHA256 sha = SHA256.Create())
            {
                byte[] bytes = sha.ComputeHash(Encoding.UTF8.GetBytes(input ?? ""));
                StringBuilder sb = new StringBuilder();
                for (int i = 0; i < bytes.Length; i++) sb.Append(bytes[i].ToString("x2"));
                return sb.ToString();
            }
        }

        private static void LoadOrInitDatabase()
        {
            lock (DbLock)
            {
                if (File.Exists(DbFilePath))
                {
                    string raw = File.ReadAllText(DbFilePath, Encoding.UTF8);
                    Db = Json.Deserialize<DatabaseState>(raw);
                }
                if (Db == null)
                {
                    Db = new DatabaseState();
                }
                if (Db.nextIds == null) Db.nextIds = new Dictionary<string, int>();
                if (Db.admins == null) Db.admins = new List<AdminRecord>();
                if (Db.categories == null) Db.categories = new List<CategoryRecord>();
                if (Db.suppliers == null) Db.suppliers = new List<SupplierRecord>();
                if (Db.products == null) Db.products = new List<ProductRecord>();
                if (Db.orders == null) Db.orders = new List<OrderRecord>();
                if (Db.audit_logs == null) Db.audit_logs = new List<AuditLogRecord>();

                if (Db.admins.Count == 0)
                {
                    Db.admins.Add(new AdminRecord
                    {
                        id = NextId("admins"),
                        username = "admin",
                        password_hash = Sha256Hex("admin123"),
                        full_name = "System Administrator",
                        role = "Super Admin",
                        created_at = NowIso()
                    });
                }

                SaveDatabaseInternal();
            }
        }

        private static int NextId(string table)
        {
            int next;
            if (!Db.nextIds.TryGetValue(table, out next) || next < 1) next = 1;
            Db.nextIds[table] = next + 1;
            return next;
        }

        private static string SqlEscape(string val)
        {
            if (val == null) return "NULL";
            return "'" + val.Replace("'", "''") + "'";
        }

        private static void SaveDatabaseInternal()
        {
            string jsonText = Json.Serialize(Db);
            string tmpPath = DbFilePath + ".tmp";
            File.WriteAllText(tmpPath, jsonText, Encoding.UTF8);
            if (File.Exists(DbFilePath)) File.Delete(DbFilePath);
            File.Move(tmpPath, DbFilePath);

            // Auto-generate live SQL dump
            StringBuilder sql = new StringBuilder();
            sql.AppendLine("-- SmartStock DBMS Auto-Generated Live SQL Backup");
            sql.AppendLine("-- Generated at: " + NowIso());
            sql.AppendLine("CREATE DATABASE IF NOT EXISTS smartstock_db;");
            sql.AppendLine("USE smartstock_db;");
            sql.AppendLine();
            sql.AppendLine("DELETE FROM audit_logs; DELETE FROM orders; DELETE FROM products; DELETE FROM suppliers; DELETE FROM categories;");
            sql.AppendLine();

            foreach (CategoryRecord c in Db.categories)
            {
                sql.AppendLine(string.Format(CultureInfo.InvariantCulture,
                    "INSERT INTO categories (id, name, description) VALUES ({0}, {1}, {2});",
                    c.id, SqlEscape(c.name), SqlEscape(c.description)));
            }
            sql.AppendLine();
            foreach (SupplierRecord s in Db.suppliers)
            {
                sql.AppendLine(string.Format(CultureInfo.InvariantCulture,
                    "INSERT INTO suppliers (id, name, email, phone, city) VALUES ({0}, {1}, {2}, {3}, {4});",
                    s.id, SqlEscape(s.name), SqlEscape(s.email), SqlEscape(s.phone), SqlEscape(s.city)));
            }
            sql.AppendLine();
            foreach (ProductRecord p in Db.products)
            {
                sql.AppendLine(string.Format(CultureInfo.InvariantCulture,
                    "INSERT INTO products (id, sku, name, category_id, supplier_id, price, stock_qty, description) VALUES ({0}, {1}, {2}, {3}, {4}, {5}, {6}, {7});",
                    p.id, SqlEscape(p.sku), SqlEscape(p.name), p.category_id, p.supplier_id,
                    p.price.ToString("0.00", CultureInfo.InvariantCulture), p.stock_qty, SqlEscape(p.description)));
            }
            sql.AppendLine();
            foreach (OrderRecord o in Db.orders)
            {
                sql.AppendLine(string.Format(CultureInfo.InvariantCulture,
                    "INSERT INTO orders (id, product_id, customer_name, quantity, unit_price, total_amount, status) VALUES ({0}, {1}, {2}, {3}, {4}, {5}, {6});",
                    o.id, o.product_id, SqlEscape(o.customer_name), o.quantity,
                    o.unit_price.ToString("0.00", CultureInfo.InvariantCulture),
                    o.total_amount.ToString("0.00", CultureInfo.InvariantCulture),
                    SqlEscape(o.status)));
            }
            File.WriteAllText(BackupSqlPath, sql.ToString(), Encoding.UTF8);
        }

        private static void AddAuditLog(string actionType, string tableName, int? recordId, string sqlPreview, string actor)
        {
            Db.audit_logs.Add(new AuditLogRecord
            {
                id = NextId("audit_logs"),
                action_type = actionType,
                table_name = tableName,
                record_id = recordId,
                sql_preview = sqlPreview,
                actor = actor ?? "admin",
                created_at = NowIso()
            });
            if (Db.audit_logs.Count > 200)
            {
                Db.audit_logs.RemoveRange(0, Db.audit_logs.Count - 200);
            }
        }

        private static void HandleRequest(HttpListenerContext ctx)
        {
            HttpListenerRequest req = ctx.Request;
            HttpListenerResponse res = ctx.Response;
            res.Headers.Add("Access-Control-Allow-Origin", "*");
            res.Headers.Add("Access-Control-Allow-Headers", "Content-Type, Authorization");
            res.Headers.Add("Access-Control-Allow-Methods", "GET, POST, PUT, DELETE, OPTIONS");

            if (req.HttpMethod == "OPTIONS")
            {
                res.StatusCode = 204;
                res.Close();
                return;
            }

            string path = req.Url.AbsolutePath;
            string method = req.HttpMethod;

            try
            {
                if (path.StartsWith("/api/"))
                {
                    HandleApi(ctx, path, method);
                }
                else
                {
                    ServeStaticFile(ctx, path);
                }
            }
            catch (Exception ex)
            {
                SendError(res, 500, "Internal Server Error: " + ex.Message);
            }
        }

        private static AdminSession GetAuthenticatedAdmin(HttpListenerRequest req)
        {
            string auth = req.Headers["Authorization"];
            if (string.IsNullOrEmpty(auth) || !auth.StartsWith("Bearer ")) return null;
            string token = auth.Substring(7).Trim();
            lock (Sessions)
            {
                AdminSession s;
                if (Sessions.TryGetValue(token, out s))
                {
                    if (s.expires_at > DateTime.UtcNow) return s;
                    Sessions.Remove(token);
                }
            }
            return null;
        }

        private static void HandleApi(HttpListenerContext ctx, string path, string method)
        {
            HttpListenerRequest req = ctx.Request;
            HttpListenerResponse res = ctx.Response;

            if (path == "/api/health" && method == "GET")
            {
                SendJson(res, 200, new { ok = true, service = "SmartStock DBMS", time = NowIso() });
                return;
            }

            if (path == "/api/login" && method == "POST")
            {
                Dictionary<string, object> body = ReadJsonBody(req);
                string username = GetStr(body, "username");
                string password = GetStr(body, "password");
                string hash = Sha256Hex(password);

                AdminRecord found = null;
                lock (DbLock)
                {
                    found = Db.admins.FirstOrDefault(a =>
                        string.Equals(a.username, username, StringComparison.OrdinalIgnoreCase) &&
                        (a.password_hash == hash || a.password_hash == password));
                }

                if (found == null)
                {
                    SendError(res, 401, "Invalid username or password.");
                    return;
                }

                string token = Guid.NewGuid().ToString("N");
                AdminSession session = new AdminSession
                {
                    token = token,
                    username = found.username,
                    full_name = found.full_name,
                    role = found.role,
                    expires_at = DateTime.UtcNow.AddHours(12)
                };
                lock (Sessions) { Sessions[token] = session; }

                SendJson(res, 200, new
                {
                    token = token,
                    user = new { username = found.username, full_name = found.full_name, role = found.role }
                });
                return;
            }

            if (path == "/api/logout" && method == "POST")
            {
                string auth = req.Headers["Authorization"];
                if (!string.IsNullOrEmpty(auth) && auth.StartsWith("Bearer "))
                {
                    string token = auth.Substring(7).Trim();
                    lock (Sessions) { Sessions.Remove(token); }
                }
                SendJson(res, 200, new { ok = true });
                return;
            }

            if (path == "/api/me" && method == "GET")
            {
                AdminSession s = GetAuthenticatedAdmin(req);
                if (s == null) { SendError(res, 401, "Not authenticated"); return; }
                SendJson(res, 200, new { username = s.username, full_name = s.full_name, role = s.role });
                return;
            }

            if (path == "/api/dashboard" && method == "GET")
            {
                lock (DbLock)
                {
                    double inventoryValue = Db.products.Sum(p => p.price * p.stock_qty);
                    int totalUnits = Db.products.Sum(p => p.stock_qty);
                    int lowStockCount = Db.products.Count(p => p.stock_qty <= 5);
                    double totalRevenue = Db.orders.Sum(o => o.total_amount);

                    var categoryStats = Db.categories.Select(c => new
                    {
                        id = c.id,
                        name = c.name,
                        product_count = Db.products.Count(p => p.category_id == c.id),
                        stock_units = Db.products.Where(p => p.category_id == c.id).Sum(p => p.stock_qty),
                        stock_value = Math.Round(Db.products.Where(p => p.category_id == c.id).Sum(p => p.price * p.stock_qty), 2)
                    }).ToList();

                    var lowStockItems = Db.products
                        .Where(p => p.stock_qty <= 8)
                        .OrderBy(p => p.stock_qty)
                        .Select(p => EnrichProduct(p))
                        .ToList();

                    SendJson(res, 200, new
                    {
                        total_products = Db.products.Count,
                        total_categories = Db.categories.Count,
                        total_suppliers = Db.suppliers.Count,
                        total_orders = Db.orders.Count,
                        total_units = totalUnits,
                        inventory_value = Math.Round(inventoryValue, 2),
                        total_revenue = Math.Round(totalRevenue, 2),
                        low_stock_count = lowStockCount,
                        category_stats = categoryStats,
                        low_stock_items = lowStockItems
                    });
                }
                return;
            }

            // PRODUCTS
            if (path == "/api/products")
            {
                if (method == "GET")
                {
                    string q = (req.QueryString["q"] ?? "").Trim().ToLowerInvariant();
                    int catFilter = ParseInt(req.QueryString["category_id"], 0);
                    lock (DbLock)
                    {
                        var list = Db.products.AsEnumerable();
                        if (!string.IsNullOrEmpty(q))
                        {
                            list = list.Where(p =>
                                (p.name != null && p.name.ToLowerInvariant().Contains(q)) ||
                                (p.sku != null && p.sku.ToLowerInvariant().Contains(q)) ||
                                (p.description != null && p.description.ToLowerInvariant().Contains(q)));
                        }
                        if (catFilter > 0) list = list.Where(p => p.category_id == catFilter);
                        var enriched = list.OrderByDescending(p => p.id).Select(p => EnrichProduct(p)).ToList();
                        SendJson(res, 200, enriched);
                    }
                    return;
                }

                AdminSession admin = GetAuthenticatedAdmin(req);
                if (admin == null) { SendError(res, 401, "Admin login required."); return; }

                if (method == "POST")
                {
                    Dictionary<string, object> body = ReadJsonBody(req);
                    string sku = GetStr(body, "sku").ToUpperInvariant();
                    string name = GetStr(body, "name");
                    int categoryId = GetInt(body, "category_id", 0);
                    int supplierId = GetInt(body, "supplier_id", 0);
                    double price = GetDouble(body, "price", -1);
                    int stockQty = GetInt(body, "stock_qty", -1);
                    string description = GetStr(body, "description");

                    if (string.IsNullOrEmpty(sku) || string.IsNullOrEmpty(name))
                    {
                        SendError(res, 400, "SKU and Product Name are required.");
                        return;
                    }
                    if (price < 0 || stockQty < 0)
                    {
                        SendError(res, 400, "CHECK Constraint Violation: Price and Stock Quantity must be >= 0.");
                        return;
                    }

                    lock (DbLock)
                    {
                        if (Db.products.Any(p => string.Equals(p.sku, sku, StringComparison.OrdinalIgnoreCase)))
                        {
                            SendError(res, 409, "UNIQUE Constraint Violation: SKU '" + sku + "' already exists.");
                            return;
                        }
                        if (!Db.categories.Any(c => c.id == categoryId))
                        {
                            SendError(res, 400, "FOREIGN KEY Violation: Invalid category_id " + categoryId);
                            return;
                        }
                        if (!Db.suppliers.Any(s => s.id == supplierId))
                        {
                            SendError(res, 400, "FOREIGN KEY Violation: Invalid supplier_id " + supplierId);
                            return;
                        }

                        ProductRecord prod = new ProductRecord
                        {
                            id = NextId("products"),
                            sku = sku,
                            name = name,
                            category_id = categoryId,
                            supplier_id = supplierId,
                            price = Math.Round(price, 2),
                            stock_qty = stockQty,
                            description = description,
                            created_at = NowIso(),
                            updated_at = NowIso()
                        };
                        Db.products.Add(prod);
                        AddAuditLog("INSERT", "products", prod.id,
                            string.Format(CultureInfo.InvariantCulture,
                                "INSERT INTO products (sku, name, category_id, supplier_id, price, stock_qty) VALUES ({0}, {1}, {2}, {3}, {4}, {5});",
                                SqlEscape(prod.sku), SqlEscape(prod.name), prod.category_id, prod.supplier_id, prod.price.ToString("0.00", CultureInfo.InvariantCulture), prod.stock_qty),
                            admin.username);
                        SaveDatabaseInternal();
                        SendJson(res, 201, EnrichProduct(prod));
                    }
                    return;
                }

                if (method == "PUT")
                {
                    int id = ParseInt(req.QueryString["id"], 0);
                    Dictionary<string, object> body = ReadJsonBody(req);
                    if (id <= 0) id = GetInt(body, "id", 0);
                    if (id <= 0) { SendError(res, 400, "Valid product id is required."); return; }

                    string sku = GetStr(body, "sku").ToUpperInvariant();
                    string name = GetStr(body, "name");
                    int categoryId = GetInt(body, "category_id", 0);
                    int supplierId = GetInt(body, "supplier_id", 0);
                    double price = GetDouble(body, "price", -1);
                    int stockQty = GetInt(body, "stock_qty", -1);
                    string description = GetStr(body, "description");

                    if (string.IsNullOrEmpty(sku) || string.IsNullOrEmpty(name))
                    {
                        SendError(res, 400, "SKU and Product Name are required.");
                        return;
                    }
                    if (price < 0 || stockQty < 0)
                    {
                        SendError(res, 400, "CHECK Constraint Violation: Price and Stock Quantity must be >= 0.");
                        return;
                    }

                    lock (DbLock)
                    {
                        ProductRecord prod = Db.products.FirstOrDefault(p => p.id == id);
                        if (prod == null) { SendError(res, 404, "Product not found."); return; }

                        if (Db.products.Any(p => p.id != id && string.Equals(p.sku, sku, StringComparison.OrdinalIgnoreCase)))
                        {
                            SendError(res, 409, "UNIQUE Constraint Violation: SKU '" + sku + "' already exists.");
                            return;
                        }
                        if (!Db.categories.Any(c => c.id == categoryId))
                        {
                            SendError(res, 400, "FOREIGN KEY Violation: Invalid category_id " + categoryId);
                            return;
                        }
                        if (!Db.suppliers.Any(s => s.id == supplierId))
                        {
                            SendError(res, 400, "FOREIGN KEY Violation: Invalid supplier_id " + supplierId);
                            return;
                        }

                        prod.sku = sku;
                        prod.name = name;
                        prod.category_id = categoryId;
                        prod.supplier_id = supplierId;
                        prod.price = Math.Round(price, 2);
                        prod.stock_qty = stockQty;
                        prod.description = description;
                        prod.updated_at = NowIso();

                        AddAuditLog("UPDATE", "products", prod.id,
                            string.Format(CultureInfo.InvariantCulture,
                                "UPDATE products SET sku={0}, name={1}, category_id={2}, supplier_id={3}, price={4}, stock_qty={5} WHERE id={6};",
                                SqlEscape(prod.sku), SqlEscape(prod.name), prod.category_id, prod.supplier_id, prod.price.ToString("0.00", CultureInfo.InvariantCulture), prod.stock_qty, prod.id),
                            admin.username);
                        SaveDatabaseInternal();
                        SendJson(res, 200, EnrichProduct(prod));
                    }
                    return;
                }

                if (method == "DELETE")
                {
                    int id = ParseInt(req.QueryString["id"], 0);
                    if (id <= 0) { SendError(res, 400, "Valid product id is required."); return; }
                    lock (DbLock)
                    {
                        ProductRecord prod = Db.products.FirstOrDefault(p => p.id == id);
                        if (prod == null) { SendError(res, 404, "Product not found."); return; }
                        int refOrders = Db.orders.Count(o => o.product_id == id);
                        if (refOrders > 0)
                        {
                            SendError(res, 409, "FOREIGN KEY Constraint Violation (ON DELETE RESTRICT): Cannot delete product because " + refOrders + " order(s) reference it.");
                            return;
                        }
                        Db.products.Remove(prod);
                        AddAuditLog("DELETE", "products", id,
                            "DELETE FROM products WHERE id = " + id + ";",
                            admin.username);
                        SaveDatabaseInternal();
                        SendJson(res, 200, new { deleted = true, id = id });
                    }
                    return;
                }
            }

            // CATEGORIES
            if (path == "/api/categories")
            {
                if (method == "GET")
                {
                    lock (DbLock)
                    {
                        var list = Db.categories.Select(c => new
                        {
                            id = c.id,
                            name = c.name,
                            description = c.description,
                            created_at = c.created_at,
                            product_count = Db.products.Count(p => p.category_id == c.id)
                        }).ToList();
                        SendJson(res, 200, list);
                    }
                    return;
                }

                AdminSession admin = GetAuthenticatedAdmin(req);
                if (admin == null) { SendError(res, 401, "Admin login required."); return; }

                if (method == "POST")
                {
                    Dictionary<string, object> body = ReadJsonBody(req);
                    string name = GetStr(body, "name");
                    string desc = GetStr(body, "description");
                    if (string.IsNullOrEmpty(name)) { SendError(res, 400, "Category name is required."); return; }

                    lock (DbLock)
                    {
                        if (Db.categories.Any(c => string.Equals(c.name, name, StringComparison.OrdinalIgnoreCase)))
                        {
                            SendError(res, 409, "UNIQUE Constraint Violation: Category '" + name + "' already exists.");
                            return;
                        }
                        CategoryRecord cat = new CategoryRecord
                        {
                            id = NextId("categories"),
                            name = name,
                            description = desc,
                            created_at = NowIso()
                        };
                        Db.categories.Add(cat);
                        AddAuditLog("INSERT", "categories", cat.id,
                            "INSERT INTO categories (name, description) VALUES (" + SqlEscape(cat.name) + ", " + SqlEscape(cat.description) + ");",
                            admin.username);
                        SaveDatabaseInternal();
                        SendJson(res, 201, cat);
                    }
                    return;
                }

                if (method == "DELETE")
                {
                    int id = ParseInt(req.QueryString["id"], 0);
                    lock (DbLock)
                    {
                        CategoryRecord cat = Db.categories.FirstOrDefault(c => c.id == id);
                        if (cat == null) { SendError(res, 404, "Category not found."); return; }
                        int refCount = Db.products.Count(p => p.category_id == id);
                        if (refCount > 0)
                        {
                            SendError(res, 409, "FOREIGN KEY Constraint Violation (ON DELETE RESTRICT): Cannot delete category because " + refCount + " product(s) reference it.");
                            return;
                        }
                        Db.categories.Remove(cat);
                        AddAuditLog("DELETE", "categories", id, "DELETE FROM categories WHERE id = " + id + ";", admin.username);
                        SaveDatabaseInternal();
                        SendJson(res, 200, new { deleted = true, id = id });
                    }
                    return;
                }
            }

            // SUPPLIERS
            if (path == "/api/suppliers")
            {
                if (method == "GET")
                {
                    lock (DbLock)
                    {
                        var list = Db.suppliers.Select(s => new
                        {
                            id = s.id,
                            name = s.name,
                            email = s.email,
                            phone = s.phone,
                            city = s.city,
                            created_at = s.created_at,
                            product_count = Db.products.Count(p => p.supplier_id == s.id)
                        }).ToList();
                        SendJson(res, 200, list);
                    }
                    return;
                }

                AdminSession admin = GetAuthenticatedAdmin(req);
                if (admin == null) { SendError(res, 401, "Admin login required."); return; }

                if (method == "POST")
                {
                    Dictionary<string, object> body = ReadJsonBody(req);
                    string name = GetStr(body, "name");
                    string email = GetStr(body, "email");
                    string phone = GetStr(body, "phone");
                    string city = GetStr(body, "city");
                    if (string.IsNullOrEmpty(name) || string.IsNullOrEmpty(email))
                    {
                        SendError(res, 400, "Supplier name and email are required.");
                        return;
                    }

                    lock (DbLock)
                    {
                        if (Db.suppliers.Any(s => string.Equals(s.email, email, StringComparison.OrdinalIgnoreCase)))
                        {
                            SendError(res, 409, "UNIQUE Constraint Violation: Supplier email '" + email + "' already exists.");
                            return;
                        }
                        SupplierRecord sup = new SupplierRecord
                        {
                            id = NextId("suppliers"),
                            name = name,
                            email = email,
                            phone = phone,
                            city = city,
                            created_at = NowIso()
                        };
                        Db.suppliers.Add(sup);
                        AddAuditLog("INSERT", "suppliers", sup.id,
                            "INSERT INTO suppliers (name, email, phone, city) VALUES (" + SqlEscape(sup.name) + ", " + SqlEscape(sup.email) + ", " + SqlEscape(sup.phone) + ", " + SqlEscape(sup.city) + ");",
                            admin.username);
                        SaveDatabaseInternal();
                        SendJson(res, 201, sup);
                    }
                    return;
                }

                if (method == "DELETE")
                {
                    int id = ParseInt(req.QueryString["id"], 0);
                    lock (DbLock)
                    {
                        SupplierRecord sup = Db.suppliers.FirstOrDefault(s => s.id == id);
                        if (sup == null) { SendError(res, 404, "Supplier not found."); return; }
                        int refCount = Db.products.Count(p => p.supplier_id == id);
                        if (refCount > 0)
                        {
                            SendError(res, 409, "FOREIGN KEY Constraint Violation (ON DELETE RESTRICT): Cannot delete supplier because " + refCount + " product(s) reference it.");
                            return;
                        }
                        Db.suppliers.Remove(sup);
                        AddAuditLog("DELETE", "suppliers", id, "DELETE FROM suppliers WHERE id = " + id + ";", admin.username);
                        SaveDatabaseInternal();
                        SendJson(res, 200, new { deleted = true, id = id });
                    }
                    return;
                }
            }

            // ORDERS (Transactional stock update)
            if (path == "/api/orders")
            {
                if (method == "GET")
                {
                    lock (DbLock)
                    {
                        var list = Db.orders.OrderByDescending(o => o.id).Select(o =>
                        {
                            ProductRecord p = Db.products.FirstOrDefault(x => x.id == o.product_id);
                            return new
                            {
                                id = o.id,
                                product_id = o.product_id,
                                product_name = p != null ? p.name : "(Deleted)",
                                product_sku = p != null ? p.sku : "-",
                                customer_name = o.customer_name,
                                quantity = o.quantity,
                                unit_price = o.unit_price,
                                total_amount = o.total_amount,
                                status = o.status,
                                created_at = o.created_at
                            };
                        }).ToList();
                        SendJson(res, 200, list);
                    }
                    return;
                }

                if (method == "POST")
                {
                    Dictionary<string, object> body = ReadJsonBody(req);
                    int productId = GetInt(body, "product_id", 0);
                    string customerName = GetStr(body, "customer_name");
                    int qty = GetInt(body, "quantity", 0);

                    if (productId <= 0 || string.IsNullOrEmpty(customerName) || qty <= 0)
                    {
                        SendError(res, 400, "Valid product_id, customer_name, and quantity > 0 are required.");
                        return;
                    }

                    lock (DbLock)
                    {
                        ProductRecord prod = Db.products.FirstOrDefault(p => p.id == productId);
                        if (prod == null)
                        {
                            SendError(res, 404, "FOREIGN KEY Violation: Product not found.");
                            return;
                        }
                        if (prod.stock_qty < qty)
                        {
                            SendError(res, 409, "Insufficient stock: Available " + prod.stock_qty + ", requested " + qty + ".");
                            return;
                        }

                        prod.stock_qty -= qty;
                        prod.updated_at = NowIso();

                        OrderRecord ord = new OrderRecord
                        {
                            id = NextId("orders"),
                            product_id = prod.id,
                            customer_name = customerName,
                            quantity = qty,
                            unit_price = prod.price,
                            total_amount = Math.Round(prod.price * qty, 2),
                            status = "Completed",
                            created_at = NowIso()
                        };
                        Db.orders.Add(ord);
                        AddAuditLog("ORDER", "orders", ord.id,
                            string.Format(CultureInfo.InvariantCulture,
                                "BEGIN TRANSACTION; INSERT INTO orders (product_id, customer_name, quantity, total_amount) VALUES ({0}, {1}, {2}, {3}); UPDATE products SET stock_qty = stock_qty - {2} WHERE id = {0}; COMMIT;",
                                prod.id, SqlEscape(customerName), qty, ord.total_amount.ToString("0.00", CultureInfo.InvariantCulture)),
                            "storefront");
                        SaveDatabaseInternal();
                        SendJson(res, 201, ord);
                    }
                    return;
                }
            }

            // AUDIT LOGS
            if (path == "/api/logs" && method == "GET")
            {
                AdminSession admin = GetAuthenticatedAdmin(req);
                if (admin == null) { SendError(res, 401, "Admin login required."); return; }
                lock (DbLock)
                {
                    var list = Db.audit_logs.OrderByDescending(l => l.id).ToList();
                    SendJson(res, 200, list);
                }
                return;
            }

            // SCHEMA & ER METADATA
            if (path == "/api/schema" && method == "GET")
            {
                lock (DbLock)
                {
                    var tables = new object[]
                    {
                        new {
                            name = "categories",
                            row_count = Db.categories.Count,
                            columns = new object[] {
                                new { name = "id", type = "INT", key = "PK", nullable = false },
                                new { name = "name", type = "VARCHAR(80)", key = "UNIQUE", nullable = false },
                                new { name = "description", type = "VARCHAR(255)", key = "", nullable = true },
                                new { name = "created_at", type = "TIMESTAMP", key = "", nullable = false }
                            }
                        },
                        new {
                            name = "suppliers",
                            row_count = Db.suppliers.Count,
                            columns = new object[] {
                                new { name = "id", type = "INT", key = "PK", nullable = false },
                                new { name = "name", type = "VARCHAR(100)", key = "", nullable = false },
                                new { name = "email", type = "VARCHAR(120)", key = "UNIQUE", nullable = false },
                                new { name = "phone", type = "VARCHAR(30)", key = "", nullable = false },
                                new { name = "city", type = "VARCHAR(60)", key = "", nullable = false },
                                new { name = "created_at", type = "TIMESTAMP", key = "", nullable = false }
                            }
                        },
                        new {
                            name = "products",
                            row_count = Db.products.Count,
                            columns = new object[] {
                                new { name = "id", type = "INT", key = "PK", nullable = false },
                                new { name = "sku", type = "VARCHAR(40)", key = "UNIQUE", nullable = false },
                                new { name = "name", type = "VARCHAR(120)", key = "", nullable = false },
                                new { name = "category_id", type = "INT", key = "FK -> categories(id)", nullable = false },
                                new { name = "supplier_id", type = "INT", key = "FK -> suppliers(id)", nullable = false },
                                new { name = "price", type = "DECIMAL(10,2)", key = "CHECK>=0", nullable = false },
                                new { name = "stock_qty", type = "INT", key = "CHECK>=0", nullable = false },
                                new { name = "description", type = "TEXT", key = "", nullable = true }
                            }
                        },
                        new {
                            name = "orders",
                            row_count = Db.orders.Count,
                            columns = new object[] {
                                new { name = "id", type = "INT", key = "PK", nullable = false },
                                new { name = "product_id", type = "INT", key = "FK -> products(id)", nullable = false },
                                new { name = "customer_name", type = "VARCHAR(100)", key = "", nullable = false },
                                new { name = "quantity", type = "INT", key = "CHECK>0", nullable = false },
                                new { name = "unit_price", type = "DECIMAL(10,2)", key = "", nullable = false },
                                new { name = "total_amount", type = "DECIMAL(10,2)", key = "", nullable = false },
                                new { name = "status", type = "VARCHAR(30)", key = "", nullable = false }
                            }
                        },
                        new {
                            name = "admins",
                            row_count = Db.admins.Count,
                            columns = new object[] {
                                new { name = "id", type = "INT", key = "PK", nullable = false },
                                new { name = "username", type = "VARCHAR(50)", key = "UNIQUE", nullable = false },
                                new { name = "password_hash", type = "VARCHAR(255)", key = "", nullable = false },
                                new { name = "full_name", type = "VARCHAR(100)", key = "", nullable = false },
                                new { name = "role", type = "VARCHAR(30)", key = "", nullable = false }
                            }
                        },
                        new {
                            name = "audit_logs",
                            row_count = Db.audit_logs.Count,
                            columns = new object[] {
                                new { name = "id", type = "INT", key = "PK", nullable = false },
                                new { name = "action_type", type = "VARCHAR(20)", key = "", nullable = false },
                                new { name = "table_name", type = "VARCHAR(50)", key = "", nullable = false },
                                new { name = "record_id", type = "INT", key = "", nullable = true },
                                new { name = "sql_preview", type = "TEXT", key = "", nullable = false },
                                new { name = "actor", type = "VARCHAR(50)", key = "", nullable = false }
                            }
                        }
                    };
                    SendJson(res, 200, new { database = "smartstock_db", tables = tables });
                }
                return;
            }

            // LIVE SQL CONSOLE
            if (path == "/api/sql" && method == "POST")
            {
                AdminSession admin = GetAuthenticatedAdmin(req);
                if (admin == null) { SendError(res, 401, "Admin login required."); return; }

                Dictionary<string, object> body = ReadJsonBody(req);
                string query = GetStr(body, "query").Trim();
                if (string.IsNullOrEmpty(query)) { SendError(res, 400, "SQL query cannot be empty."); return; }

                lock (DbLock)
                {
                    object result = ExecuteSql(query, admin.username);
                    SendJson(res, 200, result);
                }
                return;
            }

            // EXPORT LIVE SQL BACKUP
            if (path == "/api/export/sql" && method == "GET")
            {
                string content;
                lock (DbLock)
                {
                    SaveDatabaseInternal();
                    content = File.ReadAllText(BackupSqlPath, Encoding.UTF8);
                }
                byte[] bytes = Encoding.UTF8.GetBytes(content);
                res.StatusCode = 200;
                res.ContentType = "application/sql; charset=utf-8";
                res.Headers.Add("Content-Disposition", "attachment; filename=\"smartstock_backup.sql\"");
                res.ContentLength64 = bytes.Length;
                res.OutputStream.Write(bytes, 0, bytes.Length);
                res.Close();
                return;
            }

            SendError(res, 404, "Endpoint not found.");
        }

        private static object EnrichProduct(ProductRecord p)
        {
            CategoryRecord cat = Db.categories.FirstOrDefault(c => c.id == p.category_id);
            SupplierRecord sup = Db.suppliers.FirstOrDefault(s => s.id == p.supplier_id);
            return new
            {
                id = p.id,
                sku = p.sku,
                name = p.name,
                category_id = p.category_id,
                category_name = cat != null ? cat.name : "Unknown",
                supplier_id = p.supplier_id,
                supplier_name = sup != null ? sup.name : "Unknown",
                price = p.price,
                stock_qty = p.stock_qty,
                description = p.description,
                created_at = p.created_at,
                updated_at = p.updated_at
            };
        }

        // ==================== MINI RELATIONAL SQL ENGINE ====================
        private static object ExecuteSql(string rawSql, string actor)
        {
            string sql = rawSql.Trim().TrimEnd(';').Trim();
            string upper = sql.ToUpperInvariant();

            if (upper == "SHOW TABLES")
            {
                var rows = new List<Dictionary<string, object>>
                {
                    new Dictionary<string, object> { { "table_name", "categories" }, { "rows", Db.categories.Count } },
                    new Dictionary<string, object> { { "table_name", "suppliers" }, { "rows", Db.suppliers.Count } },
                    new Dictionary<string, object> { { "table_name", "products" }, { "rows", Db.products.Count } },
                    new Dictionary<string, object> { { "table_name", "orders" }, { "rows", Db.orders.Count } },
                    new Dictionary<string, object> { { "table_name", "admins" }, { "rows", Db.admins.Count } },
                    new Dictionary<string, object> { { "table_name", "audit_logs" }, { "rows", Db.audit_logs.Count } }
                };
                return new { columns = new[] { "table_name", "rows" }, rows = rows, message = "6 tables in smartstock_db." };
            }

            Match descMatch = Regex.Match(sql, @"^(?:DESCRIBE|DESC)\s+([a-zA-Z_][a-zA-Z0-9_]*)$", RegexOptions.IgnoreCase);
            if (descMatch.Success)
            {
                string tbl = descMatch.Groups[1].Value.ToLowerInvariant();
                List<Dictionary<string, object>> tblRows = GetTableAsDicts(tbl);
                if (tblRows == null) throw new Exception("Unknown table '" + tbl + "'.");
                List<string> cols = tblRows.Count > 0 ? tblRows[0].Keys.ToList() : new List<string> { "id" };
                var rows = cols.Select(c => new Dictionary<string, object>
                {
                    { "field", c },
                    { "type", c == "id" || c.EndsWith("_id") || c == "stock_qty" || c == "quantity" ? "INT" : (c == "price" || c == "unit_price" || c == "total_amount" ? "DECIMAL(10,2)" : "VARCHAR") },
                    { "key", c == "id" ? "PRI" : (c.EndsWith("_id") ? "MUL (FK)" : "") }
                }).ToList();
                return new { columns = new[] { "field", "type", "key" }, rows = rows, message = "Described table " + tbl };
            }

            if (upper.StartsWith("SELECT "))
            {
                return ExecuteSelect(sql);
            }

            if (upper.StartsWith("DELETE FROM "))
            {
                Match m = Regex.Match(sql, @"^DELETE\s+FROM\s+([a-zA-Z_][a-zA-Z0-9_]*)\s+WHERE\s+id\s*=\s*(\d+)$", RegexOptions.IgnoreCase);
                if (!m.Success) throw new Exception("Supported DELETE syntax: DELETE FROM <table> WHERE id = <number>;");
                string tbl = m.Groups[1].Value.ToLowerInvariant();
                int id = int.Parse(m.Groups[2].Value);

                if (tbl == "products")
                {
                    ProductRecord p = Db.products.FirstOrDefault(x => x.id == id);
                    if (p == null) return new { columns = new string[0], rows = new List<object>(), message = "0 rows affected." };
                    if (Db.orders.Any(o => o.product_id == id)) throw new Exception("FOREIGN KEY Constraint Violation: orders reference product " + id);
                    Db.products.Remove(p);
                }
                else if (tbl == "categories")
                {
                    CategoryRecord c = Db.categories.FirstOrDefault(x => x.id == id);
                    if (c == null) return new { columns = new string[0], rows = new List<object>(), message = "0 rows affected." };
                    if (Db.products.Any(p => p.category_id == id)) throw new Exception("FOREIGN KEY Constraint Violation: products reference category " + id);
                    Db.categories.Remove(c);
                }
                else if (tbl == "suppliers")
                {
                    SupplierRecord s = Db.suppliers.FirstOrDefault(x => x.id == id);
                    if (s == null) return new { columns = new string[0], rows = new List<object>(), message = "0 rows affected." };
                    if (Db.products.Any(p => p.supplier_id == id)) throw new Exception("FOREIGN KEY Constraint Violation: products reference supplier " + id);
                    Db.suppliers.Remove(s);
                }
                else
                {
                    throw new Exception("DELETE via SQL console is supported on products, categories, suppliers.");
                }

                AddAuditLog("SQL_DELETE", tbl, id, rawSql, actor);
                SaveDatabaseInternal();
                return new { columns = new string[0], rows = new List<object>(), message = "1 row deleted from " + tbl + "." };
            }

            if (upper.StartsWith("UPDATE "))
            {
                Match m = Regex.Match(sql, @"^UPDATE\s+products\s+SET\s+(.+?)\s+WHERE\s+id\s*=\s*(\d+)$", RegexOptions.IgnoreCase);
                if (!m.Success) throw new Exception("Supported UPDATE syntax: UPDATE products SET price=..., stock_qty=... WHERE id = <number>;");
                string setPart = m.Groups[1].Value;
                int id = int.Parse(m.Groups[2].Value);
                ProductRecord prod = Db.products.FirstOrDefault(p => p.id == id);
                if (prod == null) throw new Exception("Product id " + id + " not found.");

                string[] parts = setPart.Split(',');
                foreach (string part in parts)
                {
                    string[] kv = part.Split(new[] { '=' }, 2);
                    if (kv.Length != 2) continue;
                    string k = kv[0].Trim().ToLowerInvariant();
                    string v = kv[1].Trim().Trim('\'', '"');
                    if (k == "name") prod.name = v;
                    else if (k == "price") prod.price = Math.Round(double.Parse(v, CultureInfo.InvariantCulture), 2);
                    else if (k == "stock_qty") prod.stock_qty = int.Parse(v, CultureInfo.InvariantCulture);
                    else if (k == "description") prod.description = v;
                }
                prod.updated_at = NowIso();
                AddAuditLog("SQL_UPDATE", "products", id, rawSql, actor);
                SaveDatabaseInternal();
                return new { columns = new string[0], rows = new List<object>(), message = "1 row updated in products." };
            }

            throw new Exception("Supported SQL commands: SHOW TABLES, DESCRIBE <table>, SELECT ... [JOIN ... WHERE ... ORDER BY ... LIMIT ...], UPDATE products SET ... WHERE id=..., DELETE FROM <table> WHERE id=...");
        }

        private static object ExecuteSelect(string sql)
        {
            // Parse basic SELECT <cols> FROM <table> [alias] [JOIN ...] [WHERE ...] [ORDER BY ...] [LIMIT n]
            Match m = Regex.Match(sql,
                @"^SELECT\s+(.+?)\s+FROM\s+([a-zA-Z_][a-zA-Z0-9_]*)(?:\s+(?:AS\s+)?([a-zA-Z_][a-zA-Z0-9_]*))?(.*)$",
                RegexOptions.IgnoreCase | RegexOptions.Singleline);
            if (!m.Success) throw new Exception("Invalid SELECT syntax.");

            string selectPart = m.Groups[1].Value.Trim();
            string baseTable = m.Groups[2].Value.ToLowerInvariant();
            string baseAlias = string.IsNullOrEmpty(m.Groups[3].Value) ? baseTable : m.Groups[3].Value.ToLowerInvariant();
            if (baseAlias == "inner" || baseAlias == "left" || baseAlias == "where" || baseAlias == "order" || baseAlias == "limit" || baseAlias == "join")
            {
                // regex grabbed keyword as alias; re-run without optional alias
                m = Regex.Match(sql, @"^SELECT\s+(.+?)\s+FROM\s+([a-zA-Z_][a-zA-Z0-9_]*)(.*)$", RegexOptions.IgnoreCase | RegexOptions.Singleline);
                selectPart = m.Groups[1].Value.Trim();
                baseTable = m.Groups[2].Value.ToLowerInvariant();
                baseAlias = baseTable;
            }
            string rest = m.Groups[m.Groups.Count - 1].Value.Trim();

            List<Dictionary<string, object>> baseRows = GetTableAsDicts(baseTable);
            if (baseRows == null) throw new Exception("Unknown table '" + baseTable + "'.");

            // Build prefixed row dictionaries for JOIN support
            List<Dictionary<string, object>> working = new List<Dictionary<string, object>>();
            foreach (Dictionary<string, object> r in baseRows)
            {
                Dictionary<string, object> row = new Dictionary<string, object>(StringComparer.OrdinalIgnoreCase);
                foreach (KeyValuePair<string, object> kv in r)
                {
                    row[baseAlias + "." + kv.Key] = kv.Value;
                    row[kv.Key] = kv.Value;
                }
                working.Add(row);
            }

            // Parse JOIN clauses
            Regex joinRegex = new Regex(@"^(?:INNER\s+|LEFT\s+)?JOIN\s+([a-zA-Z_][a-zA-Z0-9_]*)(?:\s+(?:AS\s+)?([a-zA-Z_][a-zA-Z0-9_]*))?\s+ON\s+([a-zA-Z0-9_.]+)\s*=\s*([a-zA-Z0-9_.]+)\s*(.*)$",
                RegexOptions.IgnoreCase | RegexOptions.Singleline);
            while (true)
            {
                Match jm = joinRegex.Match(rest);
                if (!jm.Success) break;
                string joinTable = jm.Groups[1].Value.ToLowerInvariant();
                string joinAlias = string.IsNullOrEmpty(jm.Groups[2].Value) ? joinTable : jm.Groups[2].Value.ToLowerInvariant();
                string leftKey = jm.Groups[3].Value.ToLowerInvariant();
                string rightKey = jm.Groups[4].Value.ToLowerInvariant();
                rest = jm.Groups[5].Value.Trim();

                List<Dictionary<string, object>> joinRows = GetTableAsDicts(joinTable);
                if (joinRows == null) throw new Exception("Unknown join table '" + joinTable + "'.");

                List<Dictionary<string, object>> joined = new List<Dictionary<string, object>>();
                foreach (Dictionary<string, object> w in working)
                {
                    foreach (Dictionary<string, object> jr in joinRows)
                    {
                        Dictionary<string, object> jrPref = new Dictionary<string, object>(StringComparer.OrdinalIgnoreCase);
                        foreach (KeyValuePair<string, object> kv in jr) jrPref[joinAlias + "." + kv.Key] = kv.Value;

                        object lv = w.ContainsKey(leftKey) ? w[leftKey] : (jrPref.ContainsKey(leftKey) ? jrPref[leftKey] : null);
                        object rv = jrPref.ContainsKey(rightKey) ? jrPref[rightKey] : (w.ContainsKey(rightKey) ? w[rightKey] : null);
                        if (lv != null && rv != null && Convert.ToString(lv, CultureInfo.InvariantCulture) == Convert.ToString(rv, CultureInfo.InvariantCulture))
                        {
                            Dictionary<string, object> merged = new Dictionary<string, object>(w, StringComparer.OrdinalIgnoreCase);
                            foreach (KeyValuePair<string, object> kv in jr)
                            {
                                merged[joinAlias + "." + kv.Key] = kv.Value;
                                if (!merged.ContainsKey(kv.Key)) merged[kv.Key] = kv.Value;
                            }
                            joined.Add(merged);
                        }
                    }
                }
                working = joined;
            }

            // Parse WHERE, ORDER BY, LIMIT
            string whereClause = null;
            string orderByCol = null;
            bool orderDesc = false;
            int limit = 200;

            Match limM = Regex.Match(rest, @"\s*LIMIT\s+(\d+)\s*$", RegexOptions.IgnoreCase);
            if (limM.Success)
            {
                limit = int.Parse(limM.Groups[1].Value);
                rest = rest.Substring(0, limM.Index).Trim();
            }

            Match ordM = Regex.Match(rest, @"\s*ORDER\s+BY\s+([a-zA-Z0-9_.]+)(?:\s+(ASC|DESC))?\s*$", RegexOptions.IgnoreCase);
            if (ordM.Success)
            {
                orderByCol = ordM.Groups[1].Value;
                orderDesc = string.Equals(ordM.Groups[2].Value, "DESC", StringComparison.OrdinalIgnoreCase);
                rest = rest.Substring(0, ordM.Index).Trim();
            }

            Match whM = Regex.Match(rest, @"^WHERE\s+(.+)$", RegexOptions.IgnoreCase | RegexOptions.Singleline);
            if (whM.Success)
            {
                whereClause = whM.Groups[1].Value.Trim();
            }

            if (!string.IsNullOrEmpty(whereClause))
            {
                working = working.Where(r => EvalWhere(r, whereClause)).ToList();
            }

            if (!string.IsNullOrEmpty(orderByCol))
            {
                working = orderDesc
                    ? working.OrderByDescending(r => GetRowVal(r, orderByCol), new LooseComparer()).ToList()
                    : working.OrderBy(r => GetRowVal(r, orderByCol), new LooseComparer()).ToList();
            }

            // Aggregates check (COUNT(*), SUM(col), AVG(col), MIN(col), MAX(col))
            if (Regex.IsMatch(selectPart, @"\b(COUNT|SUM|AVG|MIN|MAX)\s*\(", RegexOptions.IgnoreCase))
            {
                string[] exprs = SplitCommaTopLevel(selectPart);
                Dictionary<string, object> aggRow = new Dictionary<string, object>();
                List<string> cols = new List<string>();
                foreach (string rawExpr in exprs)
                {
                    string expr = rawExpr.Trim();
                    string alias = expr;
                    Match am = Regex.Match(expr, @"^(.+?)\s+AS\s+([a-zA-Z_][a-zA-Z0-9_]*)$", RegexOptions.IgnoreCase);
                    if (am.Success) { expr = am.Groups[1].Value.Trim(); alias = am.Groups[2].Value.Trim(); }

                    Match fm = Regex.Match(expr, @"^(COUNT|SUM|AVG|MIN|MAX)\s*\(\s*([^)]+)\s*\)$", RegexOptions.IgnoreCase);
                    if (fm.Success)
                    {
                        string fn = fm.Groups[1].Value.ToUpperInvariant();
                        string arg = fm.Groups[2].Value.Trim();
                        object val = 0;
                        if (fn == "COUNT") val = working.Count;
                        else
                        {
                            List<double> nums = working.Select(r => GetRowDouble(r, arg)).ToList();
                            if (nums.Count == 0) val = 0;
                            else if (fn == "SUM") val = Math.Round(nums.Sum(), 2);
                            else if (fn == "AVG") val = Math.Round(nums.Average(), 2);
                            else if (fn == "MIN") val = nums.Min();
                            else if (fn == "MAX") val = nums.Max();
                        }
                        cols.Add(alias);
                        aggRow[alias] = val;
                    }
                }
                return new { columns = cols, rows = new List<Dictionary<string, object>> { aggRow }, message = "Aggregate query returned 1 row." };
            }

            if (working.Count > limit) working = working.Take(limit).ToList();

            List<string> outCols = new List<string>();
            List<Dictionary<string, object>> outRows = new List<Dictionary<string, object>>();

            if (selectPart == "*")
            {
                if (working.Count > 0)
                {
                    outCols = working[0].Keys.Where(k => !k.Contains(".")).ToList();
                    foreach (Dictionary<string, object> r in working)
                    {
                        Dictionary<string, object> nr = new Dictionary<string, object>();
                        foreach (string c in outCols) nr[c] = r.ContainsKey(c) ? r[c] : null;
                        outRows.Add(nr);
                    }
                }
            }
            else
            {
                string[] exprs = SplitCommaTopLevel(selectPart);
                List<KeyValuePair<string, string>> projections = new List<KeyValuePair<string, string>>();
                foreach (string rawExpr in exprs)
                {
                    string expr = rawExpr.Trim();
                    string alias = expr.Contains(".") ? expr.Substring(expr.IndexOf('.') + 1) : expr;
                    Match am = Regex.Match(expr, @"^(.+?)\s+AS\s+([a-zA-Z_][a-zA-Z0-9_]*)$", RegexOptions.IgnoreCase);
                    if (am.Success) { expr = am.Groups[1].Value.Trim(); alias = am.Groups[2].Value.Trim(); }
                    outCols.Add(alias);
                    projections.Add(new KeyValuePair<string, string>(expr, alias));
                }
                foreach (Dictionary<string, object> r in working)
                {
                    Dictionary<string, object> nr = new Dictionary<string, object>();
                    foreach (KeyValuePair<string, string> p in projections)
                    {
                        nr[p.Value] = GetRowVal(r, p.Key);
                    }
                    outRows.Add(nr);
                }
            }

            return new { columns = outCols, rows = outRows, message = outRows.Count + " row(s) returned." };
        }

        private class LooseComparer : IComparer<object>
        {
            public int Compare(object x, object y)
            {
                if (x == null && y == null) return 0;
                if (x == null) return -1;
                if (y == null) return 1;
                double dx, dy;
                if (double.TryParse(Convert.ToString(x, CultureInfo.InvariantCulture), NumberStyles.Any, CultureInfo.InvariantCulture, out dx) &&
                    double.TryParse(Convert.ToString(y, CultureInfo.InvariantCulture), NumberStyles.Any, CultureInfo.InvariantCulture, out dy))
                {
                    return dx.CompareTo(dy);
                }
                return string.Compare(Convert.ToString(x, CultureInfo.InvariantCulture), Convert.ToString(y, CultureInfo.InvariantCulture), StringComparison.OrdinalIgnoreCase);
            }
        }

        private static string[] SplitCommaTopLevel(string s)
        {
            List<string> list = new List<string>();
            int depth = 0;
            int start = 0;
            for (int i = 0; i < s.Length; i++)
            {
                if (s[i] == '(') depth++;
                else if (s[i] == ')') depth--;
                else if (s[i] == ',' && depth == 0)
                {
                    list.Add(s.Substring(start, i - start));
                    start = i + 1;
                }
            }
            list.Add(s.Substring(start));
            return list.ToArray();
        }

        private static object GetRowVal(Dictionary<string, object> r, string key)
        {
            if (r.ContainsKey(key)) return r[key];
            string shortKey = key.Contains(".") ? key.Substring(key.IndexOf('.') + 1) : key;
            if (r.ContainsKey(shortKey)) return r[shortKey];
            return null;
        }

        private static double GetRowDouble(Dictionary<string, object> r, string expr)
        {
            if (expr.Contains("*"))
            {
                string[] parts = expr.Split('*');
                if (parts.Length == 2)
                {
                    return GetRowDouble(r, parts[0].Trim()) * GetRowDouble(r, parts[1].Trim());
                }
            }
            object v = GetRowVal(r, expr);
            double d;
            if (v != null && double.TryParse(Convert.ToString(v, CultureInfo.InvariantCulture), NumberStyles.Any, CultureInfo.InvariantCulture, out d)) return d;
            return 0;
        }

        private static bool EvalWhere(Dictionary<string, object> row, string where)
        {
            string[] conditions = Regex.Split(where, @"\s+AND\s+", RegexOptions.IgnoreCase);
            foreach (string cond in conditions)
            {
                Match m = Regex.Match(cond.Trim(), @"^([a-zA-Z0-9_.]+)\s*(=|!=|<>|>=|<=|>|<|LIKE)\s*(.+)$", RegexOptions.IgnoreCase);
                if (!m.Success) return true;
                string col = m.Groups[1].Value.Trim();
                string op = m.Groups[2].Value.ToUpperInvariant();
                string rawVal = m.Groups[3].Value.Trim().Trim('\'', '"');
                object cell = GetRowVal(row, col);
                string cellStr = cell == null ? "" : Convert.ToString(cell, CultureInfo.InvariantCulture);

                if (op == "LIKE")
                {
                    string pat = "^" + Regex.Escape(rawVal).Replace("%", ".*").Replace("_", ".") + "$";
                    if (!Regex.IsMatch(cellStr, pat, RegexOptions.IgnoreCase)) return false;
                    continue;
                }

                double numCell = 0, numVal = 0;
                bool bothNum = double.TryParse(cellStr, NumberStyles.Any, CultureInfo.InvariantCulture, out numCell) &&
                               double.TryParse(rawVal, NumberStyles.Any, CultureInfo.InvariantCulture, out numVal);
                int cmp = bothNum ? numCell.CompareTo(numVal) : string.Compare(cellStr, rawVal, StringComparison.OrdinalIgnoreCase);

                if (op == "=" && cmp != 0) return false;
                if ((op == "!=" || op == "<>") && cmp == 0) return false;
                if (op == ">" && cmp <= 0) return false;
                if (op == ">=" && cmp < 0) return false;
                if (op == "<" && cmp >= 0) return false;
                if (op == "<=" && cmp > 0) return false;
            }
            return true;
        }

        private static List<Dictionary<string, object>> GetTableAsDicts(string table)
        {
            if (table == "categories")
            {
                return Db.categories.Select(c => new Dictionary<string, object>
                {
                    { "id", c.id }, { "name", c.name }, { "description", c.description }, { "created_at", c.created_at }
                }).ToList();
            }
            if (table == "suppliers")
            {
                return Db.suppliers.Select(s => new Dictionary<string, object>
                {
                    { "id", s.id }, { "name", s.name }, { "email", s.email }, { "phone", s.phone }, { "city", s.city }, { "created_at", s.created_at }
                }).ToList();
            }
            if (table == "products")
            {
                return Db.products.Select(p => new Dictionary<string, object>
                {
                    { "id", p.id }, { "sku", p.sku }, { "name", p.name }, { "category_id", p.category_id }, { "supplier_id", p.supplier_id },
                    { "price", p.price }, { "stock_qty", p.stock_qty }, { "description", p.description }, { "created_at", p.created_at }
                }).ToList();
            }
            if (table == "orders")
            {
                return Db.orders.Select(o => new Dictionary<string, object>
                {
                    { "id", o.id }, { "product_id", o.product_id }, { "customer_name", o.customer_name },
                    { "quantity", o.quantity }, { "unit_price", o.unit_price }, { "total_amount", o.total_amount },
                    { "status", o.status }, { "created_at", o.created_at }
                }).ToList();
            }
            if (table == "admins")
            {
                return Db.admins.Select(a => new Dictionary<string, object>
                {
                    { "id", a.id }, { "username", a.username }, { "password_hash", "***REDACTED***" }, { "full_name", a.full_name }, { "role", a.role }
                }).ToList();
            }
            if (table == "audit_logs")
            {
                return Db.audit_logs.Select(l => new Dictionary<string, object>
                {
                    { "id", l.id }, { "action_type", l.action_type }, { "table_name", l.table_name },
                    { "record_id", l.record_id }, { "sql_preview", l.sql_preview }, { "actor", l.actor }, { "created_at", l.created_at }
                }).ToList();
            }
            return null;
        }

        // ==================== HTTP HELPERS ====================
        private static void ServeStaticFile(HttpListenerContext ctx, string path)
        {
            if (path == "/") path = "/index.html";
            string rel = path.TrimStart('/').Replace('/', Path.DirectorySeparatorChar);
            string fullPath = Path.GetFullPath(Path.Combine(PublicDir, rel));
            string pubFull = Path.GetFullPath(PublicDir);

            if (!fullPath.StartsWith(pubFull, StringComparison.OrdinalIgnoreCase) || !File.Exists(fullPath))
            {
                SendError(ctx.Response, 404, "File not found.");
                return;
            }

            string ext = Path.GetExtension(fullPath).ToLowerInvariant();
            string mime = "application/octet-stream";
            if (ext == ".html") mime = "text/html; charset=utf-8";
            else if (ext == ".css") mime = "text/css; charset=utf-8";
            else if (ext == ".js") mime = "application/javascript; charset=utf-8";
            else if (ext == ".json") mime = "application/json; charset=utf-8";
            else if (ext == ".svg") mime = "image/svg+xml";
            else if (ext == ".png") mime = "image/png";

            byte[] bytes = File.ReadAllBytes(fullPath);
            ctx.Response.StatusCode = 200;
            ctx.Response.ContentType = mime;
            ctx.Response.ContentLength64 = bytes.Length;
            ctx.Response.OutputStream.Write(bytes, 0, bytes.Length);
            ctx.Response.Close();
        }

        private static Dictionary<string, object> ReadJsonBody(HttpListenerRequest req)
        {
            using (StreamReader sr = new StreamReader(req.InputStream, Encoding.UTF8))
            {
                string raw = sr.ReadToEnd();
                if (string.IsNullOrEmpty(raw)) return new Dictionary<string, object>();
                Dictionary<string, object> dict = Json.Deserialize<Dictionary<string, object>>(raw);
                return dict ?? new Dictionary<string, object>();
            }
        }

        private static void SendJson(HttpListenerResponse res, int statusCode, object payload)
        {
            string json = Json.Serialize(payload);
            byte[] bytes = Encoding.UTF8.GetBytes(json);
            res.StatusCode = statusCode;
            res.ContentType = "application/json; charset=utf-8";
            res.ContentLength64 = bytes.Length;
            res.OutputStream.Write(bytes, 0, bytes.Length);
            res.Close();
        }

        private static void SendError(HttpListenerResponse res, int statusCode, string message)
        {
            SendJson(res, statusCode, new { error = message });
        }

        private static string GetStr(Dictionary<string, object> d, string key)
        {
            object v;
            if (d != null && d.TryGetValue(key, out v) && v != null) return Convert.ToString(v, CultureInfo.InvariantCulture).Trim();
            return "";
        }

        private static int GetInt(Dictionary<string, object> d, string key, int defVal)
        {
            object v;
            if (d != null && d.TryGetValue(key, out v) && v != null)
            {
                int res;
                if (int.TryParse(Convert.ToString(v, CultureInfo.InvariantCulture), out res)) return res;
            }
            return defVal;
        }

        private static double GetDouble(Dictionary<string, object> d, string key, double defVal)
        {
            object v;
            if (d != null && d.TryGetValue(key, out v) && v != null)
            {
                double res;
                if (double.TryParse(Convert.ToString(v, CultureInfo.InvariantCulture), NumberStyles.Any, CultureInfo.InvariantCulture, out res)) return res;
            }
            return defVal;
        }

        private static int ParseInt(string s, int defVal)
        {
            int res;
            if (!string.IsNullOrEmpty(s) && int.TryParse(s, out res)) return res;
            return defVal;
        }
    }
}
