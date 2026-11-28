param(
    [int]$Port = 8080
)

$ErrorActionPreference = 'Stop'
$BaseDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$PublicDir = Join-Path $BaseDir 'public'
$DbDir = Join-Path $BaseDir 'database'
if (-not (Test-Path $DbDir)) { New-Item -ItemType Directory -Path $DbDir | Out-Null }
$DbFilePath = Join-Path $DbDir 'db.json'
$BackupSqlPath = Join-Path $DbDir 'backup.sql'

$script:Sessions = @{}
$script:Db = $null
$script:ValidDeliveryStatuses = @('Pending', 'Processing', 'Shipped', 'Delivered', 'Cancelled')
$script:ValidPaymentMethods = @('bKash', 'Nagad', 'Bank Transfer', 'Visa Card')
$script:ValidCouriers = @('Steadfast', 'Pathao', 'RedX', 'Sundarban', 'Self Delivery', 'Not Assigned')

function Get-NowIso {
    return [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ', [Globalization.CultureInfo]::InvariantCulture)
}

function Get-Sha256Hex([string]$Text) {
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $bytes = [System.Text.Encoding]::UTF8.GetBytes($Text)
        $hash = $sha.ComputeHash($bytes)
        return -join ($hash | ForEach-Object { $_.ToString('x2') })
    } finally {
        $sha.Dispose()
    }
}

function Sql-Escape([string]$Val) {
    if ($null -eq $Val) { return 'NULL' }
    return "'" + $Val.Replace("'", "''") + "'"
}

function Ensure-ArrayList($Val) {
    $list = New-Object System.Collections.ArrayList
    if ($null -ne $Val) {
        foreach ($item in @($Val)) {
            if ($null -ne $item) { [void]$list.Add($item) }
        }
    }
    return ,$list
}

function Next-Id([string]$Table) {
    $cur = 1
    if ($script:Db.nextIds.ContainsKey($Table) -and [int]$script:Db.nextIds[$Table] -ge 1) {
        $cur = [int]$script:Db.nextIds[$Table]
    }
    $script:Db.nextIds[$Table] = $cur + 1
    return $cur
}

function Has-Prop($Obj, [string]$Name) {
    return ($null -ne $Obj -and $null -ne $Obj.PSObject.Properties[$Name])
}

function New-TrackingCode([string]$Courier, [int]$OrderId) {
    $prefix = switch ($Courier) {
        'Steadfast'     { 'SF' }
        'Pathao'        { 'PTH' }
        'RedX'          { 'RDX' }
        'Sundarban'     { 'SND' }
        'Self Delivery' { 'SLF' }
        default         { 'TRK' }
    }
    if ($Courier -eq 'Not Assigned' -or -not $Courier) { return '-' }
    $randPart = Get-Random -Minimum 100 -Maximum 999
    return "$prefix-$($OrderId.ToString('D3'))$randPart"
}

function Load-Database {
    if (Test-Path $DbFilePath) {
        $rawText = [System.IO.File]::ReadAllText($DbFilePath, [System.Text.Encoding]::UTF8)
        $raw = $rawText | ConvertFrom-Json
        $nextMap = @{}
        if ($null -ne $raw.nextIds) {
            foreach ($prop in $raw.nextIds.PSObject.Properties) {
                $nextMap[$prop.Name] = [int]$prop.Value
            }
        }
        $script:Db = [PSCustomObject]@{
            nextIds    = $nextMap
            admins     = Ensure-ArrayList $raw.admins
            categories = Ensure-ArrayList $raw.categories
            suppliers  = Ensure-ArrayList $raw.suppliers
            products   = Ensure-ArrayList $raw.products
            orders     = Ensure-ArrayList $raw.orders
            audit_logs = Ensure-ArrayList $raw.audit_logs
        }
    } else {
        $script:Db = [PSCustomObject]@{
            nextIds    = @{ admins = 1; categories = 1; suppliers = 1; products = 1; orders = 1; audit_logs = 1 }
            admins     = New-Object System.Collections.ArrayList
            categories = New-Object System.Collections.ArrayList
            suppliers  = New-Object System.Collections.ArrayList
            products   = New-Object System.Collections.ArrayList
            orders     = New-Object System.Collections.ArrayList
            audit_logs = New-Object System.Collections.ArrayList
        }
    }

    if ($script:Db.admins.Count -eq 0) {
        [void]$script:Db.admins.Add([PSCustomObject]@{
            id            = Next-Id 'admins'
            username      = 'admin'
            password_hash = Get-Sha256Hex 'admin123'
            full_name     = 'System Administrator'
            role          = 'Super Admin'
            created_at    = Get-NowIso
        })
    }

    for ($i = 0; $i -lt $script:Db.orders.Count; $i++) {
        $o = $script:Db.orders[$i]
        $prod = $null
        if ($null -ne $o.product_id) {
            $prod = $script:Db.products | Where-Object { [int]$_.id -eq [int]$o.product_id } | Select-Object -First 1
        }
        if (-not (Has-Prop $o 'product_name')) { $o | Add-Member -NotePropertyName 'product_name' -NotePropertyValue $(if ($prod) { $prod.name } else { 'Archived Item' }) }
        if (-not (Has-Prop $o 'product_sku')) { $o | Add-Member -NotePropertyName 'product_sku' -NotePropertyValue $(if ($prod) { $prod.sku } else { 'ARCHIVED' }) }
        if (-not (Has-Prop $o 'customer_phone')) { $o | Add-Member -NotePropertyName 'customer_phone' -NotePropertyValue 'N/A' }
        if (-not (Has-Prop $o 'delivery_address')) { $o | Add-Member -NotePropertyName 'delivery_address' -NotePropertyValue 'Dhaka, Bangladesh' }
        if (-not (Has-Prop $o 'payment_method')) { $o | Add-Member -NotePropertyName 'payment_method' -NotePropertyValue 'bKash' }
        if (-not (Has-Prop $o 'payment_ref')) { $o | Add-Member -NotePropertyName 'payment_ref' -NotePropertyValue ("TRX-" + ([int]$o.id).ToString('D5')) }
        if (-not (Has-Prop $o 'payment_status')) { $o | Add-Member -NotePropertyName 'payment_status' -NotePropertyValue 'Paid' }
        if (-not (Has-Prop $o 'delivery_courier')) { $o | Add-Member -NotePropertyName 'delivery_courier' -NotePropertyValue 'Steadfast' }
        if (-not (Has-Prop $o 'tracking_code')) { $o | Add-Member -NotePropertyName 'tracking_code' -NotePropertyValue (New-TrackingCode $o.delivery_courier ([int]$o.id)) }
        if (-not (Has-Prop $o 'delivery_status')) { $o | Add-Member -NotePropertyName 'delivery_status' -NotePropertyValue 'Pending' }
        if (-not (Has-Prop $o 'updated_at')) { $o | Add-Member -NotePropertyName 'updated_at' -NotePropertyValue $o.created_at }
    }

    Save-Database
}

function Save-Database {
    $serializable = [ordered]@{
        nextIds    = $script:Db.nextIds
        admins     = @($script:Db.admins)
        categories = @($script:Db.categories)
        suppliers  = @($script:Db.suppliers)
        products   = @($script:Db.products)
        orders     = @($script:Db.orders)
        audit_logs = @($script:Db.audit_logs)
    }
    $jsonText = $serializable | ConvertTo-Json -Depth 10
    $tmpPath = "$DbFilePath.tmp"
    [System.IO.File]::WriteAllText($tmpPath, $jsonText, [System.Text.Encoding]::UTF8)
    Move-Item -Path $tmpPath -Destination $DbFilePath -Force

    $sb = New-Object System.Text.StringBuilder
    [void]$sb.AppendLine('-- SmartStock DBMS Auto-Generated Live SQL Backup')
    [void]$sb.AppendLine('-- Generated at: ' + (Get-NowIso))
    [void]$sb.AppendLine('CREATE DATABASE IF NOT EXISTS smartstock_db;')
    [void]$sb.AppendLine('USE smartstock_db;')
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine('DELETE FROM audit_logs; DELETE FROM orders; DELETE FROM products; DELETE FROM suppliers; DELETE FROM categories;')
    [void]$sb.AppendLine('')

    foreach ($c in $script:Db.categories) {
        [void]$sb.AppendLine(("INSERT INTO categories (id, name, description) VALUES ({0}, {1}, {2});" -f $c.id, (Sql-Escape $c.name), (Sql-Escape $c.description)))
    }
    [void]$sb.AppendLine('')
    foreach ($s in $script:Db.suppliers) {
        [void]$sb.AppendLine(("INSERT INTO suppliers (id, name, email, phone, city) VALUES ({0}, {1}, {2}, {3}, {4});" -f $s.id, (Sql-Escape $s.name), (Sql-Escape $s.email), (Sql-Escape $s.phone), (Sql-Escape $s.city)))
    }
    [void]$sb.AppendLine('')
    foreach ($p in $script:Db.products) {
        $priceStr = ([double]$p.price).ToString('0.00', [Globalization.CultureInfo]::InvariantCulture)
        [void]$sb.AppendLine(("INSERT INTO products (id, sku, name, category_id, supplier_id, price, stock_qty, description) VALUES ({0}, {1}, {2}, {3}, {4}, {5}, {6}, {7});" -f $p.id, (Sql-Escape $p.sku), (Sql-Escape $p.name), $p.category_id, $p.supplier_id, $priceStr, $p.stock_qty, (Sql-Escape $p.description)))
    }
    [void]$sb.AppendLine('')
    foreach ($o in $script:Db.orders) {
        $upStr = ([double]$o.unit_price).ToString('0.00', [Globalization.CultureInfo]::InvariantCulture)
        $totStr = ([double]$o.total_amount).ToString('0.00', [Globalization.CultureInfo]::InvariantCulture)
        $pidSql = if ($null -eq $o.product_id) { 'NULL' } else { [string]$o.product_id }
        [void]$sb.AppendLine(("INSERT INTO orders (id, product_id, product_name, product_sku, customer_name, quantity, unit_price, total_amount, payment_method, payment_ref, payment_status, delivery_courier, tracking_code, delivery_status) VALUES ({0}, {1}, {2}, {3}, {4}, {5}, {6}, {7}, {8}, {9}, {10}, {11}, {12}, {13});" -f $o.id, $pidSql, (Sql-Escape $o.product_name), (Sql-Escape $o.product_sku), (Sql-Escape $o.customer_name), $o.quantity, $upStr, $totStr, (Sql-Escape $o.payment_method), (Sql-Escape $o.payment_ref), (Sql-Escape $o.payment_status), (Sql-Escape $o.delivery_courier), (Sql-Escape $o.tracking_code), (Sql-Escape $o.delivery_status)))
    }

    [System.IO.File]::WriteAllText($BackupSqlPath, $sb.ToString(), [System.Text.Encoding]::UTF8)
}

function Add-AuditLog([string]$ActionType, [string]$TableName, $RecordId, [string]$SqlPreview, [string]$Actor) {
    [void]$script:Db.audit_logs.Add([PSCustomObject]@{
        id          = Next-Id 'audit_logs'
        action_type = $ActionType
        table_name  = $TableName
        record_id   = $RecordId
        sql_preview = $SqlPreview
        actor       = if ($Actor) { $Actor } else { 'admin' }
        created_at  = Get-NowIso
    })
    while ($script:Db.audit_logs.Count -gt 200) {
        $script:Db.audit_logs.RemoveAt(0)
    }
}

function Enrich-Product($p) {
    $cat = $script:Db.categories | Where-Object { [int]$_.id -eq [int]$p.category_id } | Select-Object -First 1
    $sup = $script:Db.suppliers | Where-Object { [int]$_.id -eq [int]$p.supplier_id } | Select-Object -First 1
    return [ordered]@{
        id            = [int]$p.id
        sku           = $p.sku
        name          = $p.name
        category_id   = [int]$p.category_id
        category_name = if ($cat) { $cat.name } else { 'Unknown' }
        supplier_id   = [int]$p.supplier_id
        supplier_name = if ($sup) { $sup.name } else { 'Unknown' }
        price         = [double]$p.price
        stock_qty     = [int]$p.stock_qty
        image_url     = if (Has-Prop $p 'image_url' -and $p.image_url) { $p.image_url } else { '/images/products/p01.svg' }
        description   = $p.description
        created_at    = $p.created_at
        updated_at    = $p.updated_at
    }
}

function Format-Order($o) {
    $prod = $null
    if ($null -ne $o.product_id) {
        $prod = $script:Db.products | Where-Object { [int]$_.id -eq [int]$o.product_id } | Select-Object -First 1
    }
    return [ordered]@{
        id               = [int]$o.id
        product_id       = if ($null -eq $o.product_id) { $null } else { [int]$o.product_id }
        product_name     = if ($prod) { $prod.name } elseif ($o.product_name) { $o.product_name } else { '(Removed Item)' }
        product_sku      = if ($prod) { $prod.sku } elseif ($o.product_sku) { $o.product_sku } else { '-' }
        product_removed  = ($null -eq $prod)
        customer_name    = $o.customer_name
        customer_phone   = $o.customer_phone
        delivery_address = $o.delivery_address
        quantity         = [int]$o.quantity
        unit_price       = [double]$o.unit_price
        total_amount     = [double]$o.total_amount
        payment_method   = $o.payment_method
        payment_ref      = $o.payment_ref
        payment_status   = $o.payment_status
        delivery_courier = $o.delivery_courier
        tracking_code    = $o.tracking_code
        delivery_status  = $o.delivery_status
        created_at       = $o.created_at
        updated_at       = $o.updated_at
    }
}

function Send-Json($Res, [int]$StatusCode, $Payload, [switch]$AsArray) {
    if ($AsArray) {
        $items = @($Payload)
        if ($items.Count -eq 0) {
            $json = '[]'
        } elseif ($items.Count -eq 1) {
            $json = '[' + ($items[0] | ConvertTo-Json -Depth 10 -Compress) + ']'
        } else {
            $json = $items | ConvertTo-Json -Depth 10 -Compress
        }
    } else {
        $json = $Payload | ConvertTo-Json -Depth 10 -Compress
    }
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($json)
    $Res.StatusCode = $StatusCode
    $Res.ContentType = 'application/json; charset=utf-8'
    $Res.Headers['Cache-Control'] = 'no-store, no-cache, must-revalidate'
    $Res.ContentLength64 = $bytes.Length
    $Res.OutputStream.Write($bytes, 0, $bytes.Length)
    $Res.Close()
}

function Send-Error($Res, [int]$StatusCode, [string]$Message) {
    Send-Json $Res $StatusCode ([ordered]@{ error = $Message })
}

function Read-JsonBody($Req) {
    $sr = New-Object System.IO.StreamReader($Req.InputStream, [System.Text.Encoding]::UTF8)
    try {
        $raw = $sr.ReadToEnd()
        if ([string]::IsNullOrWhiteSpace($raw)) { return [PSCustomObject]@{} }
        return ($raw | ConvertFrom-Json)
    } finally {
        $sr.Dispose()
    }
}

function Get-AuthenticatedAdmin($Req) {
    $auth = $Req.Headers['Authorization']
    if ([string]::IsNullOrEmpty($auth) -or -not $auth.StartsWith('Bearer ')) { return $null }
    $token = $auth.Substring(7).Trim()
    if ($script:Sessions.ContainsKey($token)) {
        $s = $script:Sessions[$token]
        if ($s.expires_at -gt [DateTime]::UtcNow) { return $s }
        $script:Sessions.Remove($token)
    }
    return $null
}

function Get-TableRows([string]$Table) {
    switch ($Table.ToLowerInvariant()) {
        'categories' { return @($script:Db.categories) }
        'suppliers'  { return @($script:Db.suppliers) }
        'products'   { return @($script:Db.products) }
        'orders'     { return @($script:Db.orders) }
        'audit_logs' { return @($script:Db.audit_logs) }
        'admins'     {
            return @($script:Db.admins | ForEach-Object {
                [PSCustomObject]@{
                    id            = $_.id
                    username      = $_.username
                    password_hash = '***REDACTED***'
                    full_name     = $_.full_name
                    role          = $_.role
                }
            })
        }
        default { return $null }
    }
}

function Split-CommaTopLevel([string]$Text) {
    $parts = New-Object System.Collections.ArrayList
    $depth = 0; $start = 0
    for ($i = 0; $i -lt $Text.Length; $i++) {
        $ch = $Text[$i]
        if ($ch -eq '(') { $depth++ }
        elseif ($ch -eq ')') { $depth-- }
        elseif ($ch -eq ',' -and $depth -eq 0) {
            [void]$parts.Add($Text.Substring($start, $i - $start))
            $start = $i + 1
        }
    }
    [void]$parts.Add($Text.Substring($start))
    return ,$parts.ToArray()
}

function Get-RowValue($Row, [string]$Key) {
    if ($Row.Contains($Key)) { return $Row[$Key] }
    if ($Key.Contains('.')) {
        $short = $Key.Substring($Key.IndexOf('.') + 1)
        if ($Row.Contains($short)) { return $Row[$short] }
    }
    return $null
}

function Get-RowDouble($Row, [string]$Expr) {
    if ($Expr.Contains('*')) {
        $p = $Expr.Split('*')
        if ($p.Length -eq 2) { return (Get-RowDouble $Row $p[0].Trim()) * (Get-RowDouble $Row $p[1].Trim()) }
    }
    $v = Get-RowValue $Row $Expr
    $d = 0.0
    if ($null -ne $v -and [double]::TryParse([string]$v, [Globalization.NumberStyles]::Any, [Globalization.CultureInfo]::InvariantCulture, [ref]$d)) { return $d }
    return 0.0
}

function Eval-Where($Row, [string]$WhereClause) {
    $conds = [regex]::Split($WhereClause, '\s+AND\s+', 'IgnoreCase')
    foreach ($c in $conds) {
        $m = [regex]::Match($c.Trim(), '^([a-zA-Z0-9_.]+)\s*(=|!=|<>|>=|<=|>|<|LIKE)\s*(.+)$', 'IgnoreCase')
        if (-not $m.Success) { continue }
        $col = $m.Groups[1].Value.Trim()
        $op = $m.Groups[2].Value.ToUpperInvariant()
        $rawVal = $m.Groups[3].Value.Trim().Trim("'", '"')
        $cell = Get-RowValue $Row $col
        $cellStr = if ($null -eq $cell) { '' } else { [Convert]::ToString($cell, [Globalization.CultureInfo]::InvariantCulture) }
        if ($op -eq 'LIKE') {
            $pat = '^' + [regex]::Escape($rawVal).Replace('%', '.*').Replace('_', '.') + '$'
            if (-not [regex]::IsMatch($cellStr, $pat, 'IgnoreCase')) { return $false }
            continue
        }
        $numCell = 0.0; $numVal = 0.0
        $isNum1 = [double]::TryParse($cellStr, [Globalization.NumberStyles]::Any, [Globalization.CultureInfo]::InvariantCulture, [ref]$numCell)
        $isNum2 = [double]::TryParse($rawVal, [Globalization.NumberStyles]::Any, [Globalization.CultureInfo]::InvariantCulture, [ref]$numVal)
        $cmp = if ($isNum1 -and $isNum2) { $numCell.CompareTo($numVal) } else { [string]::Compare($cellStr, $rawVal, $true) }
        if ($op -eq '=' -and $cmp -ne 0) { return $false }
        if (($op -eq '!=' -or $op -eq '<>') -and $cmp -eq 0) { return $false }
        if ($op -eq '>' -and $cmp -le 0) { return $false }
        if ($op -eq '>=' -and $cmp -lt 0) { return $false }
        if ($op -eq '<' -and $cmp -ge 0) { return $false }
        if ($op -eq '<=' -and $cmp -gt 0) { return $false }
    }
    return $true
}

function Execute-SqlQuery([string]$RawSql, [string]$Actor) {
    $sql = $RawSql.Trim().TrimEnd(';').Trim()
    $upper = $sql.ToUpperInvariant()

    if ($upper -eq 'SHOW TABLES') {
        $rows = @(
            [ordered]@{ table_name = 'categories'; rows = $script:Db.categories.Count },
            [ordered]@{ table_name = 'suppliers'; rows = $script:Db.suppliers.Count },
            [ordered]@{ table_name = 'products'; rows = $script:Db.products.Count },
            [ordered]@{ table_name = 'orders'; rows = $script:Db.orders.Count },
            [ordered]@{ table_name = 'admins'; rows = $script:Db.admins.Count },
            [ordered]@{ table_name = 'audit_logs'; rows = $script:Db.audit_logs.Count }
        )
        return [ordered]@{ columns = @('table_name', 'rows'); rows = $rows; message = '6 tables in smartstock_db.' }
    }

    $descMatch = [regex]::Match($sql, '^(?:DESCRIBE|DESC)\s+([a-zA-Z_][a-zA-Z0-9_]*)$', 'IgnoreCase')
    if ($descMatch.Success) {
        $tbl = $descMatch.Groups[1].Value.ToLowerInvariant()
        $tRows = Get-TableRows $tbl
        if ($null -eq $tRows) { throw "Unknown table '$tbl'." }
        $cols = if ($tRows.Count -gt 0) { @($tRows[0].PSObject.Properties.Name) } else { @('id') }
        $rows = @($cols | ForEach-Object {
            $c = $_
            $type = if ($c -eq 'id' -or $c.EndsWith('_id') -or $c -eq 'stock_qty' -or $c -eq 'quantity') { 'INT' }
                    elseif ($c -eq 'price' -or $c -eq 'unit_price' -or $c -eq 'total_amount') { 'DECIMAL(10,2)' }
                    else { 'VARCHAR' }
            $key = if ($c -eq 'id') { 'PRI' } elseif ($c.EndsWith('_id')) { 'MUL (FK)' } else { '' }
            [ordered]@{ field = $c; type = $type; key = $key }
        })
        return [ordered]@{ columns = @('field', 'type', 'key'); rows = $rows; message = "Described table $tbl." }
    }

    if ($upper.StartsWith('SELECT ')) {
        $m = [regex]::Match($sql, '^SELECT\s+(.+?)\s+FROM\s+([a-zA-Z_][a-zA-Z0-9_]*)(?:\s+(?:AS\s+)?([a-zA-Z_][a-zA-Z0-9_]*))?(.*)$', 'IgnoreCase,Singleline')
        if (-not $m.Success) { throw 'Invalid SELECT syntax.' }
        $selectPart = $m.Groups[1].Value.Trim()
        $baseTable = $m.Groups[2].Value.ToLowerInvariant()
        $baseAlias = if ($m.Groups[3].Value) { $m.Groups[3].Value.ToLowerInvariant() } else { $baseTable }
        $rest = $m.Groups[4].Value.Trim()
        if ($baseAlias -in @('inner','left','where','order','limit','join')) {
            $m2 = [regex]::Match($sql, '^SELECT\s+(.+?)\s+FROM\s+([a-zA-Z_][a-zA-Z0-9_]*)(.*)$', 'IgnoreCase,Singleline')
            $selectPart = $m2.Groups[1].Value.Trim()
            $baseTable = $m2.Groups[2].Value.ToLowerInvariant()
            $baseAlias = $baseTable
            $rest = $m2.Groups[3].Value.Trim()
        }

        $baseRows = Get-TableRows $baseTable
        if ($null -eq $baseRows) { throw "Unknown table '$baseTable'." }

        $working = New-Object System.Collections.ArrayList
        foreach ($r in $baseRows) {
            $dict = [ordered]@{}
            foreach ($p in $r.PSObject.Properties) {
                $dict["$baseAlias.$($p.Name)"] = $p.Value
                $dict[$p.Name] = $p.Value
            }
            [void]$working.Add($dict)
        }

        $joinRegex = [regex]'^(?:INNER\s+|LEFT\s+)?JOIN\s+([a-zA-Z_][a-zA-Z0-9_]*)(?:\s+(?:AS\s+)?([a-zA-Z_][a-zA-Z0-9_]*))?\s+ON\s+([a-zA-Z0-9_.]+)\s*=\s*([a-zA-Z0-9_.]+)\s*(.*)$'
        while ($true) {
            $jm = $joinRegex.Match($rest)
            if (-not $jm.Success) { break }
            $jTable = $jm.Groups[1].Value.ToLowerInvariant()
            $jAlias = if ($jm.Groups[2].Value) { $jm.Groups[2].Value.ToLowerInvariant() } else { $jTable }
            $leftKey = $jm.Groups[3].Value.ToLowerInvariant()
            $rightKey = $jm.Groups[4].Value.ToLowerInvariant()
            $rest = $jm.Groups[5].Value.Trim()

            $jRows = Get-TableRows $jTable
            if ($null -eq $jRows) { throw "Unknown join table '$jTable'." }

            $joined = New-Object System.Collections.ArrayList
            foreach ($w in $working) {
                foreach ($jr in $jRows) {
                    $jrPref = [ordered]@{}
                    foreach ($p in $jr.PSObject.Properties) { $jrPref["$jAlias.$($p.Name)"] = $p.Value }
                    $lv = if ($w.Contains($leftKey)) { $w[$leftKey] } elseif ($jrPref.Contains($leftKey)) { $jrPref[$leftKey] } else { $null }
                    $rv = if ($jrPref.Contains($rightKey)) { $jrPref[$rightKey] } elseif ($w.Contains($rightKey)) { $w[$rightKey] } else { $null }
                    if ($null -ne $lv -and $null -ne $rv -and [string]$lv -eq [string]$rv) {
                        $merged = [ordered]@{}
                        foreach ($k in $w.Keys) { $merged[$k] = $w[$k] }
                        foreach ($p in $jr.PSObject.Properties) {
                            $merged["$jAlias.$($p.Name)"] = $p.Value
                            if (-not $merged.Contains($p.Name)) { $merged[$p.Name] = $p.Value }
                        }
                        [void]$joined.Add($merged)
                    }
                }
            }
            $working = $joined
        }

        $limit = 200
        $limM = [regex]::Match($rest, '\s*LIMIT\s+(\d+)\s*$', 'IgnoreCase')
        if ($limM.Success) {
            $limit = [int]$limM.Groups[1].Value
            $rest = $rest.Substring(0, $limM.Index).Trim()
        }

        $orderCol = $null; $orderDesc = $false
        $ordM = [regex]::Match($rest, '\s*ORDER\s+BY\s+([a-zA-Z0-9_.]+)(?:\s+(ASC|DESC))?\s*$', 'IgnoreCase')
        if ($ordM.Success) {
            $orderCol = $ordM.Groups[1].Value
            $orderDesc = $ordM.Groups[2].Value -ieq 'DESC'
            $rest = $rest.Substring(0, $ordM.Index).Trim()
        }

        $whM = [regex]::Match($rest, '^WHERE\s+(.+)$', 'IgnoreCase,Singleline')
        if ($whM.Success) {
            $whereClause = $whM.Groups[1].Value.Trim()
            $filtered = New-Object System.Collections.ArrayList
            foreach ($r in $working) {
                if (Eval-Where $r $whereClause) { [void]$filtered.Add($r) }
            }
            $working = $filtered
        }

        if ($orderCol) {
            $sorted = $working | Sort-Object -Property @{
                Expression = {
                    $v = Get-RowValue $_ $orderCol
                    $d = 0.0
                    if ($null -ne $v -and [double]::TryParse([string]$v, [Globalization.NumberStyles]::Any, [Globalization.CultureInfo]::InvariantCulture, [ref]$d)) { return $d }
                    return [string]$v
                }
            } -Descending:$orderDesc
            $working = Ensure-ArrayList $sorted
        }

        if ([regex]::IsMatch($selectPart, '\b(COUNT|SUM|AVG|MIN|MAX)\s*\(', 'IgnoreCase')) {
            $exprs = Split-CommaTopLevel $selectPart
            $aggRow = [ordered]@{}
            $cols = New-Object System.Collections.ArrayList
            foreach ($rawExpr in $exprs) {
                $expr = $rawExpr.Trim()
                $alias = $expr
                $am = [regex]::Match($expr, '^(.+?)\s+AS\s+([a-zA-Z_][a-zA-Z0-9_]*)$', 'IgnoreCase')
                if ($am.Success) { $expr = $am.Groups[1].Value.Trim(); $alias = $am.Groups[2].Value.Trim() }
                $fm = [regex]::Match($expr, '^(COUNT|SUM|AVG|MIN|MAX)\s*\(\s*([^)]+)\s*\)$', 'IgnoreCase')
                if ($fm.Success) {
                    $fn = $fm.Groups[1].Value.ToUpperInvariant()
                    $arg = $fm.Groups[2].Value.Trim()
                    $val = 0
                    if ($fn -eq 'COUNT') { $val = $working.Count }
                    else {
                        $nums = @($working | ForEach-Object { Get-RowDouble $_ $arg })
                        if ($nums.Count -gt 0) {
                            $mStat = $nums | Measure-Object -Sum -Average -Minimum -Maximum
                            if ($fn -eq 'SUM') { $val = [Math]::Round($mStat.Sum, 2) }
                            elseif ($fn -eq 'AVG') { $val = [Math]::Round($mStat.Average, 2) }
                            elseif ($fn -eq 'MIN') { $val = $mStat.Minimum }
                            elseif ($fn -eq 'MAX') { $val = $mStat.Maximum }
                        }
                    }
                    [void]$cols.Add($alias)
                    $aggRow[$alias] = $val
                }
            }
            return [ordered]@{ columns = @($cols); rows = @($aggRow); message = 'Aggregate query returned 1 row.' }
        }

        if ($working.Count -gt $limit) {
            $working = Ensure-ArrayList ($working | Select-Object -First $limit)
        }

        $outCols = New-Object System.Collections.ArrayList
        $outRows = New-Object System.Collections.ArrayList
        if ($selectPart -eq '*') {
            if ($working.Count -gt 0) {
                foreach ($k in $working[0].Keys) { if (-not $k.Contains('.')) { [void]$outCols.Add($k) } }
                foreach ($r in $working) {
                    $nr = [ordered]@{}
                    foreach ($c in $outCols) { $nr[$c] = $r[$c] }
                    [void]$outRows.Add($nr)
                }
            }
        } else {
            $exprs = Split-CommaTopLevel $selectPart
            $projs = @()
            foreach ($rawExpr in $exprs) {
                $expr = $rawExpr.Trim()
                $alias = if ($expr.Contains('.')) { $expr.Substring($expr.IndexOf('.') + 1) } else { $expr }
                $am = [regex]::Match($expr, '^(.+?)\s+AS\s+([a-zA-Z_][a-zA-Z0-9_]*)$', 'IgnoreCase')
                if ($am.Success) { $expr = $am.Groups[1].Value.Trim(); $alias = $am.Groups[2].Value.Trim() }
                [void]$outCols.Add($alias)
                $projs += [PSCustomObject]@{ expr = $expr; alias = $alias }
            }
            foreach ($r in $working) {
                $nr = [ordered]@{}
                foreach ($p in $projs) { $nr[$p.alias] = Get-RowValue $r $p.expr }
                [void]$outRows.Add($nr)
            }
        }
        return [ordered]@{ columns = @($outCols); rows = @($outRows); message = "$($outRows.Count) row(s) returned." }
    }

    if ($upper.StartsWith('DELETE FROM ')) {
        $m = [regex]::Match($sql, '^DELETE\s+FROM\s+([a-zA-Z_][a-zA-Z0-9_]*)\s+WHERE\s+id\s*=\s*(\d+)$', 'IgnoreCase')
        if (-not $m.Success) { throw 'Supported DELETE syntax: DELETE FROM <table> WHERE id = <number>;' }
        $tbl = $m.Groups[1].Value.ToLowerInvariant()
        $id = [int]$m.Groups[2].Value
        if ($tbl -eq 'products') {
            $item = $script:Db.products | Where-Object { [int]$_.id -eq $id } | Select-Object -First 1
            if ($null -eq $item) { return [ordered]@{ columns = @(); rows = @(); message = '0 rows affected.' } }
            foreach ($o in $script:Db.orders) {
                if ($null -ne $o.product_id -and [int]$o.product_id -eq $id) { $o.product_id = $null }
            }
            [void]$script:Db.products.Remove($item)
        } elseif ($tbl -eq 'categories') {
            $item = $script:Db.categories | Where-Object { [int]$_.id -eq $id } | Select-Object -First 1
            if ($null -eq $item) { return [ordered]@{ columns = @(); rows = @(); message = '0 rows affected.' } }
            if ($script:Db.products | Where-Object { [int]$_.category_id -eq $id }) { throw "FOREIGN KEY Constraint Violation: products reference category $id" }
            [void]$script:Db.categories.Remove($item)
        } elseif ($tbl -eq 'suppliers') {
            $item = $script:Db.suppliers | Where-Object { [int]$_.id -eq $id } | Select-Object -First 1
            if ($null -eq $item) { return [ordered]@{ columns = @(); rows = @(); message = '0 rows affected.' } }
            if ($script:Db.products | Where-Object { [int]$_.supplier_id -eq $id }) { throw "FOREIGN KEY Constraint Violation: products reference supplier $id" }
            [void]$script:Db.suppliers.Remove($item)
        } else {
            throw 'DELETE via SQL console is supported on products, categories, suppliers.'
        }
        Add-AuditLog 'SQL_DELETE' $tbl $id $RawSql $Actor
        Save-Database
        return [ordered]@{ columns = @(); rows = @(); message = "1 row deleted from $tbl." }
    }

    if ($upper.StartsWith('UPDATE ')) {
        $m = [regex]::Match($sql, '^UPDATE\s+products\s+SET\s+(.+?)\s+WHERE\s+id\s*=\s*(\d+)$', 'IgnoreCase')
        if (-not $m.Success) { throw 'Supported UPDATE syntax: UPDATE products SET price=..., stock_qty=... WHERE id = <number>;' }
        $setPart = $m.Groups[1].Value
        $id = [int]$m.Groups[2].Value
        $prod = $script:Db.products | Where-Object { [int]$_.id -eq $id } | Select-Object -First 1
        if ($null -eq $prod) { throw "Product id $id not found." }
        foreach ($part in $setPart.Split(',')) {
            $kv = $part.Split('=', 2)
            if ($kv.Length -ne 2) { continue }
            $k = $kv[0].Trim().ToLowerInvariant()
            $v = $kv[1].Trim().Trim("'", '"')
            if ($k -eq 'name') { $prod.name = $v }
            elseif ($k -eq 'price') { $prod.price = [Math]::Round([double]$v, 2) }
            elseif ($k -eq 'stock_qty') { $prod.stock_qty = [int]$v }
            elseif ($k -eq 'description') { $prod.description = $v }
        }
        $prod.updated_at = Get-NowIso
        Add-AuditLog 'SQL_UPDATE' 'products' $id $RawSql $Actor
        Save-Database
        return [ordered]@{ columns = @(); rows = @(); message = '1 row updated in products.' }
    }

    throw 'Supported SQL: SHOW TABLES, DESCRIBE <table>, SELECT ... [JOIN ... WHERE ... ORDER BY ... LIMIT ...], UPDATE products SET ... WHERE id=..., DELETE FROM <table> WHERE id=...'
}

function Serve-Static($Ctx, [string]$Path) {
    if ($Path -eq '/') { $Path = '/index.html' }
    $rel = $Path.TrimStart('/').Replace('/', [IO.Path]::DirectorySeparatorChar)
    $full = [IO.Path]::GetFullPath((Join-Path $PublicDir $rel))
    $pubFull = [IO.Path]::GetFullPath($PublicDir)
    if (-not $full.StartsWith($pubFull, [StringComparison]::OrdinalIgnoreCase) -or -not (Test-Path $full)) {
        Send-Error $Ctx.Response 404 'File not found.'
        return
    }
    $ext = [IO.Path]::GetExtension($full).ToLowerInvariant()
    $mime = switch ($ext) {
        '.html' { 'text/html; charset=utf-8' }
        '.css'  { 'text/css; charset=utf-8' }
        '.js'   { 'application/javascript; charset=utf-8' }
        '.json' { 'application/json; charset=utf-8' }
        '.svg'  { 'image/svg+xml' }
        default { 'application/octet-stream' }
    }
    $bytes = [IO.File]::ReadAllBytes($full)
    $Ctx.Response.StatusCode = 200
    $Ctx.Response.ContentType = $mime
    $Ctx.Response.Headers['Cache-Control'] = 'no-store, no-cache, must-revalidate'
    $Ctx.Response.ContentLength64 = $bytes.Length
    $Ctx.Response.OutputStream.Write($bytes, 0, $bytes.Length)
    $Ctx.Response.Close()
}

function Delete-ProductWithSetNull([int]$Id, [string]$Actor) {
    $prod = $script:Db.products | Where-Object { [int]$_.id -eq $Id } | Select-Object -First 1
    if ($null -eq $prod) { return $false }
    $affectedOrders = 0
    foreach ($o in $script:Db.orders) {
        if ($null -ne $o.product_id -and [int]$o.product_id -eq $Id) {
            if (-not $o.product_name) { $o.product_name = $prod.name }
            if (-not $o.product_sku) { $o.product_sku = $prod.sku }
            $o.product_id = $null
            $affectedOrders++
        }
    }
    [void]$script:Db.products.Remove($prod)
    $sqlNote = if ($affectedOrders -gt 0) {
        "BEGIN; UPDATE orders SET product_id = NULL WHERE product_id = $Id; DELETE FROM products WHERE id = $Id; COMMIT;"
    } else {
        "DELETE FROM products WHERE id = $Id;"
    }
    Add-AuditLog 'DELETE' 'products' $Id $sqlNote $Actor
    return $true
}

function Handle-Api($Ctx, [string]$Path, [string]$Method) {
    $req = $Ctx.Request
    $res = $Ctx.Response

    if ($Path -eq '/api/health' -and $Method -eq 'GET') {
        Send-Json $res 200 ([ordered]@{ ok = $true; service = 'SmartStock DBMS'; version = '3.0'; time = Get-NowIso })
        return
    }

    if ($Path -eq '/api/login' -and $Method -eq 'POST') {
        $body = Read-JsonBody $req
        $u = ([string]$body.username).Trim()
        $p = [string]$body.password
        $hash = Get-Sha256Hex $p
        $found = $script:Db.admins | Where-Object {
            $_.username -ieq $u -and ($_.password_hash -eq $hash -or $_.password_hash -eq $p)
        } | Select-Object -First 1
        if ($null -eq $found) { Send-Error $res 401 'Invalid username or password.'; return }
        $token = [Guid]::NewGuid().ToString('N')
        $script:Sessions[$token] = [PSCustomObject]@{
            token      = $token
            username   = $found.username
            full_name  = $found.full_name
            role       = $found.role
            expires_at = [DateTime]::UtcNow.AddHours(12)
        }
        Send-Json $res 200 ([ordered]@{
            token = $token
            user  = [ordered]@{ username = $found.username; full_name = $found.full_name; role = $found.role }
        })
        return
    }

    if ($Path -eq '/api/logout' -and $Method -eq 'POST') {
        $auth = $req.Headers['Authorization']
        if ($auth -and $auth.StartsWith('Bearer ')) { $script:Sessions.Remove($auth.Substring(7).Trim()) }
        Send-Json $res 200 ([ordered]@{ ok = $true })
        return
    }

    if ($Path -eq '/api/me' -and $Method -eq 'GET') {
        $s = Get-AuthenticatedAdmin $req
        if ($null -eq $s) { Send-Error $res 401 'Not authenticated'; return }
        Send-Json $res 200 ([ordered]@{ username = $s.username; full_name = $s.full_name; role = $s.role })
        return
    }

    if ($Path -eq '/api/dashboard' -and $Method -eq 'GET') {
        $invVal = 0.0; $units = 0; $low = 0; $outCount = 0
        foreach ($p in $script:Db.products) {
            $invVal += ([double]$p.price * [int]$p.stock_qty)
            $units += [int]$p.stock_qty
            if ([int]$p.stock_qty -eq 0) { $outCount++ }
            elseif ([int]$p.stock_qty -le 5) { $low++ }
        }
        $rev = 0.0; $pendingOrders = 0; $shippedOrders = 0; $deliveredOrders = 0
        foreach ($o in $script:Db.orders) {
            $rev += [double]$o.total_amount
            if ($o.delivery_status -eq 'Delivered') { $deliveredOrders++ }
            elseif ($o.delivery_status -eq 'Shipped') { $shippedOrders++ }
            elseif ($o.delivery_status -ne 'Cancelled') { $pendingOrders++ }
        }
        $catStats = @($script:Db.categories | ForEach-Object {
            $cid = [int]$_.id
            $prods = @($script:Db.products | Where-Object { [int]$_.category_id -eq $cid })
            $sv = 0.0; $su = 0
            foreach ($x in $prods) { $sv += ([double]$x.price * [int]$x.stock_qty); $su += [int]$x.stock_qty }
            [ordered]@{
                id            = $cid
                name          = $_.name
                product_count = $prods.Count
                stock_units   = $su
                stock_value   = [Math]::Round($sv, 2)
            }
        })
        $courierStats = @('Steadfast', 'Pathao', 'RedX', 'Sundarban', 'Self Delivery') | ForEach-Object {
            $cn = $_
            $cnt = @($script:Db.orders | Where-Object { $_.delivery_courier -eq $cn }).Count
            [ordered]@{ name = $cn; count = $cnt }
        }
        $lowItems = @($script:Db.products | Where-Object { [int]$_.stock_qty -le 8 } | Sort-Object stock_qty | ForEach-Object { Enrich-Product $_ })
        Send-Json $res 200 ([ordered]@{
            total_products     = $script:Db.products.Count
            total_categories   = $script:Db.categories.Count
            total_suppliers    = $script:Db.suppliers.Count
            total_orders       = $script:Db.orders.Count
            pending_orders     = $pendingOrders
            shipped_orders     = $shippedOrders
            delivered_orders   = $deliveredOrders
            total_units        = $units
            inventory_value    = [Math]::Round($invVal, 2)
            total_revenue      = [Math]::Round($rev, 2)
            low_stock_count    = $low
            out_of_stock_count = $outCount
            category_stats     = $catStats
            courier_stats      = $courierStats
            low_stock_items    = $lowItems
        })
        return
    }

    if (($Path -eq '/api/products/out-of-stock' -and $Method -eq 'DELETE') -or ($Path -eq '/api/products/remove-out-of-stock' -and $Method -eq 'POST')) {
        $admin = Get-AuthenticatedAdmin $req
        if ($null -eq $admin) { Send-Error $res 401 'Admin login required.'; return }
        $zeroIds = @($script:Db.products | Where-Object { [int]$_.stock_qty -le 0 } | ForEach-Object { [int]$_.id })
        $removed = 0
        foreach ($zid in $zeroIds) {
            if (Delete-ProductWithSetNull $zid $admin.username) { $removed++ }
        }
        if ($removed -gt 0) { Save-Database }
        Send-Json $res 200 ([ordered]@{ removed = $removed })
        return
    }

    if ($Path -eq '/api/products') {
        if ($Method -eq 'GET') {
            $list = @($script:Db.products | Sort-Object id -Descending | ForEach-Object { Enrich-Product $_ })
            Send-Json $res 200 $list -AsArray
            return
        }
        $admin = Get-AuthenticatedAdmin $req
        if ($null -eq $admin) { Send-Error $res 401 'Admin login required.'; return }

        if ($Method -eq 'POST') {
            $b = Read-JsonBody $req
            $sku = ([string]$b.sku).Trim().ToUpperInvariant()
            $name = ([string]$b.name).Trim()
            $cid = [int]$b.category_id
            $sid = [int]$b.supplier_id
            $price = [double]$b.price
            $qty = [int]$b.stock_qty
            $imgUrl = ([string]$b.image_url).Trim()
            if (-not $imgUrl) {
                $fallbackNum = (($cid - 1) * 15 + 1)
                if ($fallbackNum -lt 1 -or $fallbackNum -gt 76) { $fallbackNum = 1 }
                $imgUrl = '/images/products/p' + $fallbackNum.ToString('D2') + '.svg'
            }
            $desc = ([string]$b.description).Trim()

            if (-not $sku -or -not $name) { Send-Error $res 400 'SKU and Product Name are required.'; return }
            if ($price -lt 0 -or $qty -lt 0) { Send-Error $res 400 'CHECK Constraint Violation: Price and Stock Quantity must be >= 0.'; return }
            if ($script:Db.products | Where-Object { $_.sku -ieq $sku }) { Send-Error $res 409 "UNIQUE Constraint Violation: SKU '$sku' already exists."; return }
            if (-not ($script:Db.categories | Where-Object { [int]$_.id -eq $cid })) { Send-Error $res 400 "FOREIGN KEY Violation: Invalid category_id $cid"; return }
            if (-not ($script:Db.suppliers | Where-Object { [int]$_.id -eq $sid })) { Send-Error $res 400 "FOREIGN KEY Violation: Invalid supplier_id $sid"; return }

            $prod = [PSCustomObject]@{
                id          = Next-Id 'products'
                sku         = $sku
                name        = $name
                category_id = $cid
                supplier_id = $sid
                price       = [Math]::Round($price, 2)
                stock_qty   = $qty
                image_url   = $imgUrl
                description = $desc
                created_at  = Get-NowIso
                updated_at  = Get-NowIso
            }
            [void]$script:Db.products.Add($prod)
            $pStr = $prod.price.ToString('0.00', [Globalization.CultureInfo]::InvariantCulture)
            Add-AuditLog 'INSERT' 'products' $prod.id "INSERT INTO products (sku, name, category_id, supplier_id, price, stock_qty) VALUES ($(Sql-Escape $sku), $(Sql-Escape $name), $cid, $sid, $pStr, $qty);" $admin.username
            Save-Database
            Send-Json $res 201 (Enrich-Product $prod)
            return
        }

        if ($Method -eq 'PUT') {
            $id = [int]$req.QueryString['id']
            $b = Read-JsonBody $req
            if ($id -le 0 -and $b.id) { $id = [int]$b.id }
            $prod = $script:Db.products | Where-Object { [int]$_.id -eq $id } | Select-Object -First 1
            if ($null -eq $prod) { Send-Error $res 404 'Product not found.'; return }

            $sku = ([string]$b.sku).Trim().ToUpperInvariant()
            $name = ([string]$b.name).Trim()
            $cid = [int]$b.category_id
            $sid = [int]$b.supplier_id
            $price = [double]$b.price
            $qty = [int]$b.stock_qty
            $imgUrl = ([string]$b.image_url).Trim()
            $desc = ([string]$b.description).Trim()

            if (-not $sku -or -not $name) { Send-Error $res 400 'SKU and Product Name are required.'; return }
            if ($price -lt 0 -or $qty -lt 0) { Send-Error $res 400 'CHECK Constraint Violation: Price and Stock Quantity must be >= 0.'; return }
            if ($script:Db.products | Where-Object { [int]$_.id -ne $id -and $_.sku -ieq $sku }) { Send-Error $res 409 "UNIQUE Constraint Violation: SKU '$sku' already exists."; return }
            if (-not ($script:Db.categories | Where-Object { [int]$_.id -eq $cid })) { Send-Error $res 400 "FOREIGN KEY Violation: Invalid category_id $cid"; return }
            if (-not ($script:Db.suppliers | Where-Object { [int]$_.id -eq $sid })) { Send-Error $res 400 "FOREIGN KEY Violation: Invalid supplier_id $sid"; return }

            $prod.sku = $sku; $prod.name = $name; $prod.category_id = $cid; $prod.supplier_id = $sid
            $prod.price = [Math]::Round($price, 2); $prod.stock_qty = $qty; $prod.description = $desc
            if ($imgUrl) {
                if (Has-Prop $prod 'image_url') { $prod.image_url = $imgUrl }
                else { $prod | Add-Member -NotePropertyName 'image_url' -NotePropertyValue $imgUrl }
            }
            $prod.updated_at = Get-NowIso
            $pStr = $prod.price.ToString('0.00', [Globalization.CultureInfo]::InvariantCulture)
            Add-AuditLog 'UPDATE' 'products' $id "UPDATE products SET sku=$(Sql-Escape $sku), name=$(Sql-Escape $name), price=$pStr, stock_qty=$qty WHERE id=$id;" $admin.username
            Save-Database
            Send-Json $res 200 (Enrich-Product $prod)
            return
        }

        if ($Method -eq 'DELETE') {
            $id = [int]$req.QueryString['id']
            if (-not (Delete-ProductWithSetNull $id $admin.username)) {
                Send-Error $res 404 'Product not found.'
                return
            }
            Save-Database
            Send-Json $res 200 ([ordered]@{ deleted = $true; id = $id })
            return
        }
    }

    if ($Path -eq '/api/categories') {
        if ($Method -eq 'GET') {
            $list = @($script:Db.categories | ForEach-Object {
                $cid = [int]$_.id
                [ordered]@{
                    id            = $cid
                    name          = $_.name
                    description   = $_.description
                    created_at    = $_.created_at
                    product_count = @($script:Db.products | Where-Object { [int]$_.category_id -eq $cid }).Count
                }
            })
            Send-Json $res 200 $list -AsArray
            return
        }
        $admin = Get-AuthenticatedAdmin $req
        if ($null -eq $admin) { Send-Error $res 401 'Admin login required.'; return }
        if ($Method -eq 'POST') {
            $b = Read-JsonBody $req
            $name = ([string]$b.name).Trim()
            $desc = ([string]$b.description).Trim()
            if (-not $name) { Send-Error $res 400 'Category name is required.'; return }
            if ($script:Db.categories | Where-Object { $_.name -ieq $name }) { Send-Error $res 409 "UNIQUE Constraint Violation: Category '$name' already exists."; return }
            $cat = [PSCustomObject]@{ id = Next-Id 'categories'; name = $name; description = $desc; created_at = Get-NowIso }
            [void]$script:Db.categories.Add($cat)
            Add-AuditLog 'INSERT' 'categories' $cat.id "INSERT INTO categories (name, description) VALUES ($(Sql-Escape $name), $(Sql-Escape $desc));" $admin.username
            Save-Database
            Send-Json $res 201 $cat
            return
        }
        if ($Method -eq 'DELETE') {
            $id = [int]$req.QueryString['id']
            $cat = $script:Db.categories | Where-Object { [int]$_.id -eq $id } | Select-Object -First 1
            if ($null -eq $cat) { Send-Error $res 404 'Category not found.'; return }
            $ref = @($script:Db.products | Where-Object { [int]$_.category_id -eq $id }).Count
            if ($ref -gt 0) { Send-Error $res 409 "FOREIGN KEY Constraint Violation (ON DELETE RESTRICT): Cannot delete category because $ref product(s) reference it."; return }
            [void]$script:Db.categories.Remove($cat)
            Add-AuditLog 'DELETE' 'categories' $id "DELETE FROM categories WHERE id = $id;" $admin.username
            Save-Database
            Send-Json $res 200 ([ordered]@{ deleted = $true; id = $id })
            return
        }
    }

    if ($Path -eq '/api/suppliers') {
        if ($Method -eq 'GET') {
            $list = @($script:Db.suppliers | ForEach-Object {
                $sid = [int]$_.id
                [ordered]@{
                    id            = $sid
                    name          = $_.name
                    email         = $_.email
                    phone         = $_.phone
                    city          = $_.city
                    created_at    = $_.created_at
                    product_count = @($script:Db.products | Where-Object { [int]$_.supplier_id -eq $sid }).Count
                }
            })
            Send-Json $res 200 $list -AsArray
            return
        }
        $admin = Get-AuthenticatedAdmin $req
        if ($null -eq $admin) { Send-Error $res 401 'Admin login required.'; return }
        if ($Method -eq 'POST') {
            $b = Read-JsonBody $req
            $name = ([string]$b.name).Trim()
            $email = ([string]$b.email).Trim()
            $phone = ([string]$b.phone).Trim()
            $city = ([string]$b.city).Trim()
            if (-not $name -or -not $email) { Send-Error $res 400 'Supplier name and email are required.'; return }
            if ($script:Db.suppliers | Where-Object { $_.email -ieq $email }) { Send-Error $res 409 "UNIQUE Constraint Violation: Supplier email '$email' already exists."; return }
            $sup = [PSCustomObject]@{ id = Next-Id 'suppliers'; name = $name; email = $email; phone = $phone; city = $city; created_at = Get-NowIso }
            [void]$script:Db.suppliers.Add($sup)
            Add-AuditLog 'INSERT' 'suppliers' $sup.id "INSERT INTO suppliers (name, email, phone, city) VALUES ($(Sql-Escape $name), $(Sql-Escape $email), $(Sql-Escape $phone), $(Sql-Escape $city));" $admin.username
            Save-Database
            Send-Json $res 201 $sup
            return
        }
        if ($Method -eq 'DELETE') {
            $id = [int]$req.QueryString['id']
            $sup = $script:Db.suppliers | Where-Object { [int]$_.id -eq $id } | Select-Object -First 1
            if ($null -eq $sup) { Send-Error $res 404 'Supplier not found.'; return }
            $ref = @($script:Db.products | Where-Object { [int]$_.supplier_id -eq $id }).Count
            if ($ref -gt 0) { Send-Error $res 409 "FOREIGN KEY Constraint Violation (ON DELETE RESTRICT): Cannot delete supplier because $ref product(s) reference it."; return }
            [void]$script:Db.suppliers.Remove($sup)
            Add-AuditLog 'DELETE' 'suppliers' $id "DELETE FROM suppliers WHERE id = $id;" $admin.username
            Save-Database
            Send-Json $res 200 ([ordered]@{ deleted = $true; id = $id })
            return
        }
    }

    if ($Path -eq '/api/orders/track' -and $Method -eq 'GET') {
        $q = ([string]$req.QueryString['q']).Trim()
        $ql = $q.ToLowerInvariant()
        $list = @($script:Db.orders | Sort-Object id -Descending | Where-Object {
            if (-not $q) { $true }
            else {
                ([string]$_.id -eq $q.TrimStart('#')) -or
                ($_.customer_name -and $_.customer_name.ToLowerInvariant().Contains($ql)) -or
                ($_.tracking_code -and $_.tracking_code.ToLowerInvariant().Contains($ql)) -or
                ($_.payment_ref -and $_.payment_ref.ToLowerInvariant().Contains($ql))
            }
        } | Select-Object -First 20 | ForEach-Object { Format-Order $_ })
        Send-Json $res 200 $list -AsArray
        return
    }

    if ($Path -eq '/api/orders') {
        if ($Method -eq 'GET') {
            $list = @($script:Db.orders | Sort-Object id -Descending | ForEach-Object { Format-Order $_ })
            Send-Json $res 200 $list -AsArray
            return
        }
        if ($Method -eq 'POST') {
            $b = Read-JsonBody $req
            $pid_ = [int]$b.product_id
            $cust = ([string]$b.customer_name).Trim()
            $phone = ([string]$b.customer_phone).Trim()
            $addr = ([string]$b.delivery_address).Trim()
            $qty = [int]$b.quantity
            $pm = ([string]$b.payment_method).Trim()
            $pAcct = ([string]$b.payment_account).Trim()
            $courier = ([string]$b.delivery_courier).Trim()

            if (-not $pm) { $pm = 'bKash' }
            if ($pm -notin $script:ValidPaymentMethods) { Send-Error $res 400 "Unsupported payment method: $pm"; return }
            if (-not $courier) { $courier = 'Steadfast' }
            if ($courier -notin $script:ValidCouriers) { Send-Error $res 400 "Unsupported courier: $courier"; return }
            if ($pid_ -le 0 -or -not $cust -or $qty -le 0) { Send-Error $res 400 'Valid product_id, customer_name, and quantity > 0 are required.'; return }
            if (-not $pAcct) { Send-Error $res 400 "Please enter your $pm account / card details."; return }

            $prod = $script:Db.products | Where-Object { [int]$_.id -eq $pid_ } | Select-Object -First 1
            if ($null -eq $prod) { Send-Error $res 404 'FOREIGN KEY Violation: Product not found.'; return }
            if ([int]$prod.stock_qty -lt $qty) { Send-Error $res 409 "Insufficient stock: Available $($prod.stock_qty), requested $qty."; return }

            $prod.stock_qty = [int]$prod.stock_qty - $qty
            $prod.updated_at = Get-NowIso

            $ordId = Next-Id 'orders'
            $maskedAcct = if ($pAcct.Length -gt 4) { '***' + $pAcct.Substring($pAcct.Length - 4) } else { $pAcct }
            $trxId = "TRX-" + [DateTime]::UtcNow.ToString('HHmmss') + "-" + $ordId.ToString('D3')
            $payRef = "$trxId ($maskedAcct)"
            $trkCode = New-TrackingCode $courier $ordId

            $ord = [PSCustomObject]@{
                id               = $ordId
                product_id       = $pid_
                product_name     = $prod.name
                product_sku      = $prod.sku
                customer_name    = $cust
                customer_phone   = if ($phone) { $phone } else { 'N/A' }
                delivery_address = if ($addr) { $addr } else { 'Standard Delivery' }
                quantity         = $qty
                unit_price       = [double]$prod.price
                total_amount     = [Math]::Round([double]$prod.price * $qty, 2)
                payment_method   = $pm
                payment_ref      = $payRef
                payment_status   = 'Paid'
                delivery_courier = $courier
                tracking_code    = $trkCode
                delivery_status  = 'Pending'
                created_at       = Get-NowIso
                updated_at       = Get-NowIso
            }
            [void]$script:Db.orders.Add($ord)
            $totStr = $ord.total_amount.ToString('0.00', [Globalization.CultureInfo]::InvariantCulture)
            Add-AuditLog 'ORDER' 'orders' $ord.id "BEGIN TRANSACTION; INSERT INTO orders (product_id, customer_name, quantity, total_amount, payment_method, delivery_courier, delivery_status) VALUES ($pid_, $(Sql-Escape $cust), $qty, $totStr, $(Sql-Escape $pm), $(Sql-Escape $courier), 'Pending'); UPDATE products SET stock_qty = stock_qty - $qty WHERE id = $pid_; COMMIT;" 'storefront'
            Save-Database
            Send-Json $res 201 (Format-Order $ord)
            return
        }
        if ($Method -eq 'PUT') {
            $admin = Get-AuthenticatedAdmin $req
            if ($null -eq $admin) { Send-Error $res 401 'Admin login required.'; return }
            $id = [int]$req.QueryString['id']
            $b = Read-JsonBody $req
            if ($id -le 0 -and $b.id) { $id = [int]$b.id }
            $ord = $script:Db.orders | Where-Object { [int]$_.id -eq $id } | Select-Object -First 1
            if ($null -eq $ord) { Send-Error $res 404 'Order not found.'; return }

            if (Has-Prop $b 'delivery_status' -and $b.delivery_status) {
                $newStatus = ([string]$b.delivery_status).Trim()
                if ($newStatus -notin $script:ValidDeliveryStatuses) {
                    Send-Error $res 400 'Invalid delivery_status.'
                    return
                }
                $ord.delivery_status = $newStatus
            }
            if (Has-Prop $b 'delivery_courier' -and $b.delivery_courier) {
                $newCourier = ([string]$b.delivery_courier).Trim()
                if ($newCourier -notin $script:ValidCouriers) {
                    Send-Error $res 400 'Invalid delivery_courier.'
                    return
                }
                if ($ord.delivery_courier -ne $newCourier) {
                    $ord.delivery_courier = $newCourier
                    $ord.tracking_code = New-TrackingCode $newCourier ([int]$ord.id)
                }
            }
            if (Has-Prop $b 'tracking_code' -and ([string]$b.tracking_code).Trim()) {
                $ord.tracking_code = ([string]$b.tracking_code).Trim()
            }

            $ord.updated_at = Get-NowIso
            Add-AuditLog 'UPDATE' 'orders' $id "UPDATE orders SET delivery_courier = $(Sql-Escape $ord.delivery_courier), tracking_code = $(Sql-Escape $ord.tracking_code), delivery_status = $(Sql-Escape $ord.delivery_status) WHERE id = $id;" $admin.username
            Save-Database
            Send-Json $res 200 (Format-Order $ord)
            return
        }
    }

    if ($Path -eq '/api/logs' -and $Method -eq 'GET') {
        $admin = Get-AuthenticatedAdmin $req
        if ($null -eq $admin) { Send-Error $res 401 'Admin login required.'; return }
        $list = @($script:Db.audit_logs | Sort-Object id -Descending)
        Send-Json $res 200 $list -AsArray
        return
    }

    if ($Path -eq '/api/schema' -and $Method -eq 'GET') {
        $tables = @(
            [ordered]@{ name = 'categories'; row_count = $script:Db.categories.Count; columns = @(
                @{ name='id'; type='INT'; key='PK' }, @{ name='name'; type='VARCHAR(80)'; key='UNIQUE' }, @{ name='description'; type='VARCHAR(255)'; key='' }
            )},
            [ordered]@{ name = 'suppliers'; row_count = $script:Db.suppliers.Count; columns = @(
                @{ name='id'; type='INT'; key='PK' }, @{ name='name'; type='VARCHAR(100)'; key='' }, @{ name='email'; type='VARCHAR(120)'; key='UNIQUE' }, @{ name='city'; type='VARCHAR(60)'; key='' }
            )},
            [ordered]@{ name = 'products'; row_count = $script:Db.products.Count; columns = @(
                @{ name='id'; type='INT'; key='PK' }, @{ name='sku'; type='VARCHAR(40)'; key='UNIQUE' }, @{ name='name'; type='VARCHAR(120)'; key='' },
                @{ name='category_id'; type='INT'; key='FK -> categories(id)' }, @{ name='supplier_id'; type='INT'; key='FK -> suppliers(id)' },
                @{ name='price'; type='DECIMAL(10,2)'; key='CHECK>=0' }, @{ name='stock_qty'; type='INT'; key='CHECK>=0' },
                @{ name='image_url'; type='VARCHAR(255)'; key='' }
            )},
            [ordered]@{ name = 'orders'; row_count = $script:Db.orders.Count; columns = @(
                @{ name='id'; type='INT'; key='PK' }, @{ name='product_id'; type='INT'; key='FK (SET NULL)' },
                @{ name='product_name'; type='VARCHAR(120)'; key='SNAPSHOT' }, @{ name='customer_name'; type='VARCHAR(100)'; key='' },
                @{ name='total_amount'; type='DECIMAL(10,2)'; key='' }, @{ name='payment_method'; type='VARCHAR(40)'; key='' },
                @{ name='delivery_courier'; type='VARCHAR(40)'; key='Steadfast/Pathao' }, @{ name='tracking_code'; type='VARCHAR(50)'; key='' },
                @{ name='delivery_status'; type='VARCHAR(30)'; key='Pending/Shipped/Delivered' }
            )},
            [ordered]@{ name = 'admins'; row_count = $script:Db.admins.Count; columns = @(
                @{ name='id'; type='INT'; key='PK' }, @{ name='username'; type='VARCHAR(50)'; key='UNIQUE' }, @{ name='password_hash'; type='VARCHAR(255)'; key='' }, @{ name='role'; type='VARCHAR(30)'; key='' }
            )},
            [ordered]@{ name = 'audit_logs'; row_count = $script:Db.audit_logs.Count; columns = @(
                @{ name='id'; type='INT'; key='PK' }, @{ name='action_type'; type='VARCHAR(20)'; key='' }, @{ name='table_name'; type='VARCHAR(50)'; key='' }, @{ name='sql_preview'; type='TEXT'; key='' }
            )}
        )
        Send-Json $res 200 ([ordered]@{ database = 'smartstock_db'; tables = $tables })
        return
    }

    if ($Path -eq '/api/sql' -and $Method -eq 'POST') {
        $admin = Get-AuthenticatedAdmin $req
        if ($null -eq $admin) { Send-Error $res 401 'Admin login required.'; return }
        $b = Read-JsonBody $req
        $q = ([string]$b.query).Trim()
        if (-not $q) { Send-Error $res 400 'SQL query cannot be empty.'; return }
        $result = Execute-SqlQuery $q $admin.username
        Send-Json $res 200 $result
        return
    }

    if ($Path -eq '/api/export/sql' -and $Method -eq 'GET') {
        Save-Database
        $content = [IO.File]::ReadAllText($BackupSqlPath, [System.Text.Encoding]::UTF8)
        $bytes = [System.Text.Encoding]::UTF8.GetBytes($content)
        $res.StatusCode = 200
        $res.ContentType = 'application/sql; charset=utf-8'
        $res.Headers.Add('Content-Disposition', 'attachment; filename="smartstock_backup.sql"')
        $res.ContentLength64 = $bytes.Length
        $res.OutputStream.Write($bytes, 0, $bytes.Length)
        $res.Close()
        return
    }

    Send-Error $res 404 'Endpoint not found.'
}

Load-Database

$listener = New-Object System.Net.HttpListener
$prefix = "http://localhost:$Port/"
$listener.Prefixes.Add($prefix)
$listener.Start()

Write-Host '============================================================' -ForegroundColor Cyan
Write-Host '  Voltex Store & DBMS v4.0 Running' -ForegroundColor Green
Write-Host "  URL      : $prefix"
Write-Host "  Database : $DbFilePath"
Write-Host "  SQL Dump : $BackupSqlPath"
Write-Host '  Admin    : admin / admin123'
Write-Host '  Press Ctrl+C to stop the server.'
Write-Host '============================================================' -ForegroundColor Cyan

try {
    while ($listener.IsListening) {
        $ctx = $listener.GetContext()
        $res = $ctx.Response
        $res.Headers.Add('Access-Control-Allow-Origin', '*')
        $res.Headers.Add('Access-Control-Allow-Headers', 'Content-Type, Authorization')
        $res.Headers.Add('Access-Control-Allow-Methods', 'GET, POST, PUT, DELETE, OPTIONS')

        if ($ctx.Request.HttpMethod -eq 'OPTIONS') {
            $res.StatusCode = 204
            $res.Close()
            continue
        }

        try {
            $path = $ctx.Request.Url.AbsolutePath
            if ($path.StartsWith('/api/')) {
                Handle-Api $ctx $path $ctx.Request.HttpMethod
            } else {
                Serve-Static $ctx $path
            }
        } catch {
            try { Send-Error $res 500 $_.Exception.Message } catch {}
        }
    }
} finally {
    $listener.Stop()
}
