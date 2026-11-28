const state = {
  mode: window.location.hash === '#admin' ? 'admin' : 'store',
  adminTab: 'dashboard',
  token: localStorage.getItem('smartstock_token') || '',
  user: null,
  products: [],
  categories: [],
  suppliers: [],
  orders: [],
  logs: [],
  dashboard: null,
  schema: null,
  storeCategoryFilter: 0,
  storePage: 1,
  pageSize: 16,
  slideIndex: 0,
  slideTimer: null,
  orderStatusFilter: 'All',
  activeOrderProduct: null,
  paymentMethod: 'bKash',
  selectedCourier: 'Steadfast',
  confirmResolver: null
};

const DELIVERY_STATUSES = ['Pending', 'Processing', 'Shipped', 'Delivered', 'Cancelled'];
const COURIERS = ['Steadfast', 'Pathao', 'RedX', 'Sundarban', 'Self Delivery', 'Not Assigned'];

function formatBDT(amount) {
  return '৳' + Math.round(Number(amount || 0)).toLocaleString('en-US');
}

function brandLogoPath(name) {
  const k = (name || '').toLowerCase();
  if (k.includes('bkash')) return '/images/brands/bkash.svg';
  if (k.includes('nagad')) return '/images/brands/nagad.svg';
  if (k.includes('bank')) return '/images/brands/bank.svg';
  if (k.includes('visa')) return '/images/brands/visa.svg';
  if (k.includes('steadfast')) return '/images/brands/steadfast.svg';
  if (k.includes('pathao')) return '/images/brands/pathao.svg';
  return '';
}

function renderBrandImgOrText(name) {
  const src = brandLogoPath(name);
  if (src) return `<img src="${src}" alt="${esc(name)}" class="brand-logo-sm" />`;
  return `<code>${esc(name)}</code>`;
}

async function api(url, opts = {}) {
  const headers = Object.assign({ 'Content-Type': 'application/json' }, opts.headers || {});
  if (state.token) headers['Authorization'] = 'Bearer ' + state.token;
  const res = await fetch(url, Object.assign({}, opts, { headers, cache: 'no-store' }));
  const data = await res.json().catch(() => ({}));
  if (!res.ok) throw new Error(data.error || 'Request failed (' + res.status + ')');
  return data;
}

function showToast(msg, isError = false) {
  const el = document.getElementById('toast');
  el.textContent = msg;
  el.className = 'toast' + (isError ? ' error' : '');
  clearTimeout(window._toastTimer);
  window._toastTimer = setTimeout(() => el.classList.add('hidden'), 3600);
}

function askConfirm(title, message) {
  document.getElementById('confirmTitle').textContent = title;
  document.getElementById('confirmMessage').textContent = message;
  document.getElementById('confirmModal').classList.remove('hidden');
  return new Promise(resolve => { state.confirmResolver = resolve; });
}

function resolveConfirm(choice) {
  document.getElementById('confirmModal').classList.add('hidden');
  if (state.confirmResolver) {
    state.confirmResolver(choice);
    state.confirmResolver = null;
  }
}

function esc(str) {
  return String(str == null ? '' : str)
    .replace(/&/g, '&amp;').replace(/</g, '&lt;')
    .replace(/>/g, '&gt;').replace(/"/g, '&quot;');
}

function statusBadgeClass(status) {
  switch (status) {
    case 'Delivered': return 'st-delivered';
    case 'Shipped': return 'st-shipped';
    case 'Processing': return 'st-processing';
    case 'Cancelled': return 'st-cancelled';
    default: return 'st-pending';
  }
}

async function init() {
  await loadCatalogData();
  if (state.token) {
    try { state.user = await api('/api/me'); }
    catch (_) { state.token = ''; localStorage.removeItem('smartstock_token'); }
  }
  switchMode(state.mode);
}

async function loadCatalogData() {
  const [products, categories, suppliers] = await Promise.all([
    api('/api/products'),
    api('/api/categories'),
    api('/api/suppliers')
  ]);
  state.products = products;
  state.categories = categories;
  state.suppliers = suppliers;
  populateDropdowns();
}

function populateDropdowns() {
  const catFilter = document.getElementById('adminProductCatFilter');
  const prodCat = document.getElementById('prodCategory');
  const prodSup = document.getElementById('prodSupplier');

  catFilter.innerHTML = '<option value="0">All Categories</option>' +
    state.categories.map(c => `<option value="${c.id}">${esc(c.name)}</option>`).join('');
  prodCat.innerHTML = state.categories.map(c => `<option value="${c.id}">${esc(c.name)}</option>`).join('');
  prodSup.innerHTML = state.suppliers.map(s => `<option value="${s.id}">${esc(s.name)} (${esc(s.city)})</option>`).join('');
}

function switchMode(mode) {
  state.mode = mode;
  window.location.hash = mode === 'admin' ? '#admin' : '#store';
  document.getElementById('storeShell').classList.toggle('hidden', mode !== 'store');
  document.getElementById('adminShell').classList.toggle('hidden', mode !== 'admin');

  if (mode === 'store') {
    loadCatalogData().then(() => {
      renderSlideshow();
      startSlideAutoPlay();
      renderStore(false);
    });
  } else {
    stopSlideAutoPlay();
    updateAuthUI();
    if (state.user) refreshAdminData();
  }
}

function updateAuthUI() {
  const loggedIn = !!state.user;
  document.getElementById('loginPanel').classList.toggle('hidden', loggedIn);
  document.getElementById('adminWorkspace').classList.toggle('hidden', !loggedIn);
  const badge = document.getElementById('adminBadge');
  if (loggedIn) badge.textContent = `${state.user.full_name} (${state.user.username})`;
}

async function handleLogin(e) {
  e.preventDefault();
  const errEl = document.getElementById('loginError');
  errEl.classList.add('hidden');
  try {
    const username = document.getElementById('loginUser').value.trim();
    const password = document.getElementById('loginPass').value;
    const res = await api('/api/login', { method: 'POST', body: JSON.stringify({ username, password }) });
    state.token = res.token;
    state.user = res.user;
    localStorage.setItem('smartstock_token', res.token);
    updateAuthUI();
    await refreshAdminData();
    showToast('Signed in to Voltex Admin!');
  } catch (err) {
    errEl.textContent = err.message;
    errEl.classList.remove('hidden');
  }
}

async function logout() {
  try { await api('/api/logout', { method: 'POST' }); } catch (_) {}
  state.token = '';
  state.user = null;
  localStorage.removeItem('smartstock_token');
  updateAuthUI();
  showToast('Signed out.');
}

// ==================== HERO SLIDESHOW ====================
function getFeaturedSlides() {
  const picks = [1, 2, 4, 23, 24, 51, 64, 65];
  const slides = [];
  for (const id of picks) {
    const found = state.products.find(p => p.id === id);
    if (found) slides.push(found);
  }
  return slides.length > 0 ? slides : state.products.slice(0, 6);
}

function renderSlideshow() {
  const slides = getFeaturedSlides();
  if (slides.length === 0) return;
  if (state.slideIndex >= slides.length) state.slideIndex = 0;
  if (state.slideIndex < 0) state.slideIndex = slides.length - 1;
  const item = slides[state.slideIndex];

  document.getElementById('heroSlideshow').innerHTML = `
    <div class="slide-grid">
      <div>
        <span class="hero-tag">FEATURED IN ${esc(item.category_name)}</span>
        <h1 class="slide-title">${esc(item.name)}</h1>
        <p class="slide-desc">${esc(item.description)}</p>
        <div class="slide-price-row">
          <span class="slide-price">${formatBDT(item.price)}</span>
          <button class="btn btn-primary" ${item.stock_qty === 0 ? 'disabled' : ''} onclick="openOrderModal(${item.id})">
            ${item.stock_qty === 0 ? 'Out of Stock' : 'Order Now &rarr;'}
          </button>
          <button class="btn btn-glass" onclick="openQuickView(${item.id})">Quick View</button>
        </div>
      </div>
      <div class="slide-img-wrap">
        <div class="slide-img-glow" style="background:linear-gradient(135deg,#3b82f6,#a855f7)"></div>
        <img class="slide-img-main" src="${esc(item.image_url)}" alt="${esc(item.name)}" />
      </div>
    </div>
  `;

  document.getElementById('slideDots').innerHTML = slides.map((_, idx) =>
    `<button class="slide-dot ${idx === state.slideIndex ? 'active' : ''}" onclick="goToSlide(${idx})" aria-label="Slide ${idx + 1}"></button>`
  ).join('');

  // Restart progress bar animation cleanly
  const fill = document.getElementById('slideProgressFill');
  fill.style.animation = 'none';
  void fill.offsetWidth;
  fill.style.animation = 'progressGrow 5s linear infinite';
}

function stepSlide(delta) {
  const slides = getFeaturedSlides();
  if (!slides.length) return;
  state.slideIndex = (state.slideIndex + delta + slides.length) % slides.length;
  renderSlideshow();
  startSlideAutoPlay();
}

function goToSlide(idx) {
  state.slideIndex = idx;
  renderSlideshow();
  startSlideAutoPlay();
}

function startSlideAutoPlay() {
  stopSlideAutoPlay();
  state.slideTimer = setInterval(() => {
    const slides = getFeaturedSlides();
    if (slides.length > 1) {
      state.slideIndex = (state.slideIndex + 1) % slides.length;
      renderSlideshow();
    }
  }, 5000);
}

function stopSlideAutoPlay() {
  if (state.slideTimer) {
    clearInterval(state.slideTimer);
    state.slideTimer = null;
  }
}

// ==================== STOREFRONT SEARCH, FILTER & GRID ====================
function onStoreSearchInput() {
  const val = document.getElementById('storeSearch').value;
  document.getElementById('clearSearchBtn').classList.toggle('hidden', !val);
  renderStore(true);
}

function clearStoreSearch() {
  document.getElementById('storeSearch').value = '';
  document.getElementById('clearSearchBtn').classList.add('hidden');
  renderStore(true);
}

function setStoreFilter(catId) {
  state.storeCategoryFilter = catId;
  renderStore(true);
}

function goToPage(page) {
  state.storePage = page;
  renderStore(false);
  document.querySelector('.store-toolbar').scrollIntoView({ behavior: 'smooth', block: 'start' });
}

function renderStore(resetPage = false) {
  if (resetPage) state.storePage = 1;

  const pills = document.getElementById('storeCategoryPills');
  const allCats = [{ id: 0, name: `All Items (${state.products.length})` }, ...state.categories.map(c => ({
    id: c.id,
    name: `${c.name} (${state.products.filter(p => p.category_id === c.id).length})`
  }))];
  pills.innerHTML = allCats.map(c =>
    `<button class="pill ${state.storeCategoryFilter === c.id ? 'active' : ''}" onclick="setStoreFilter(${c.id})">${esc(c.name)}</button>`
  ).join('');

  const q = document.getElementById('storeSearch').value.trim().toLowerCase();
  let filtered = state.products.filter(p => {
    const matchCat = state.storeCategoryFilter === 0 || p.category_id === state.storeCategoryFilter;
    const matchQ = !q ||
      p.name.toLowerCase().includes(q) ||
      p.sku.toLowerCase().includes(q) ||
      p.category_name.toLowerCase().includes(q) ||
      (p.description || '').toLowerCase().includes(q);
    return matchCat && matchQ;
  });

  const sortBy = document.getElementById('storeSort').value;
  if (sortBy === 'price_asc') filtered = [...filtered].sort((a, b) => a.price - b.price);
  else if (sortBy === 'price_desc') filtered = [...filtered].sort((a, b) => b.price - a.price);
  else if (sortBy === 'newest') filtered = [...filtered].sort((a, b) => b.id - a.id);
  else filtered = [...filtered].sort((a, b) => a.id - b.id);

  const totalPages = Math.max(1, Math.ceil(filtered.length / state.pageSize));
  if (state.storePage > totalPages) state.storePage = totalPages;
  const startIdx = (state.storePage - 1) * state.pageSize;
  const pageItems = filtered.slice(startIdx, startIdx + state.pageSize);

  document.getElementById('storeResultCount').textContent =
    `Showing ${pageItems.length} of ${filtered.length} products`;

  const grid = document.getElementById('storeGrid');
  if (pageItems.length === 0) {
    grid.innerHTML = '<div class="card">No products match your search.</div>';
    document.getElementById('storePagination').innerHTML = '';
    return;
  }

  grid.innerHTML = pageItems.map((p, idx) => {
    const badgeClass = p.stock_qty === 0 ? 'stock-out' : (p.stock_qty <= 5 ? 'stock-low' : 'stock-ok');
    const badgeText = p.stock_qty === 0 ? 'Out of Stock' : (p.stock_qty <= 5 ? `Only ${p.stock_qty} Left` : `${p.stock_qty} In Stock`);
    return `
      <article class="prod-card" style="animation-delay:${Math.min(idx * 35, 360)}ms">
        <div class="prod-media" onclick="openQuickView(${p.id})">
          <img class="prod-blur-bg" src="${esc(p.image_url)}" alt="" />
          <img class="prod-img-main" src="${esc(p.image_url)}" alt="${esc(p.name)}" loading="lazy" />
          <div class="media-badges">
            <span class="sku-pill">${esc(p.sku)}</span>
            <span class="stock-badge ${badgeClass}">${badgeText}</span>
          </div>
          <span class="quick-view-chip">Quick View</span>
        </div>
        <div class="prod-body">
          <div>
            <div class="prod-meta">${esc(p.category_name)} &bull; ${esc(p.supplier_name)}</div>
            <h3 class="prod-title">${esc(p.name)}</h3>
            <p class="prod-desc">${esc(p.description || 'Quality Voltex item with warranty.')}</p>
          </div>
          <div class="prod-bottom">
            <div class="price">${formatBDT(p.price)}</div>
            <button class="btn btn-primary btn-sm" ${p.stock_qty === 0 ? 'disabled' : ''} onclick="openOrderModal(${p.id})">
              ${p.stock_qty === 0 ? 'Sold Out' : 'Order Now &rarr;'}
            </button>
          </div>
        </div>
      </article>
    `;
  }).join('');

  const pagEl = document.getElementById('storePagination');
  if (totalPages <= 1) {
    pagEl.innerHTML = '';
  } else {
    let html = `<button class="page-btn" ${state.storePage === 1 ? 'disabled' : ''} onclick="goToPage(${state.storePage - 1})">&laquo; Prev</button>`;
    for (let i = 1; i <= totalPages; i++) {
      html += `<button class="page-btn ${i === state.storePage ? 'active' : ''}" onclick="goToPage(${i})">${i}</button>`;
    }
    html += `<button class="page-btn" ${state.storePage === totalPages ? 'disabled' : ''} onclick="goToPage(${state.storePage + 1})">Next &raquo;</button>`;
    pagEl.innerHTML = html;
  }
}

function openQuickView(prodId) {
  const p = state.products.find(x => x.id === prodId);
  if (!p) return;
  document.getElementById('qvCategory').textContent = `${p.category_name} • ${p.sku}`;
  document.getElementById('qvTitle').textContent = p.name;
  document.getElementById('qvBlurBg').src = p.image_url;
  document.getElementById('qvImg').src = p.image_url;
  document.getElementById('qvMeta').textContent = `Supplied by ${p.supplier_name}`;
  document.getElementById('qvDesc').textContent = p.description || '';
  document.getElementById('qvPrice').textContent = formatBDT(p.price);

  const badgeClass = p.stock_qty === 0 ? 'stock-out' : (p.stock_qty <= 5 ? 'stock-low' : 'stock-ok');
  const badgeText = p.stock_qty === 0 ? 'Out of Stock' : `${p.stock_qty} units available`;
  document.getElementById('qvStockBadge').innerHTML = `<span class="stock-badge ${badgeClass}">${badgeText}</span>`;

  const btn = document.getElementById('qvOrderBtn');
  btn.disabled = p.stock_qty === 0;
  btn.textContent = p.stock_qty === 0 ? 'Sold Out' : 'Order Now →';
  btn.onclick = () => { closeQuickView(); openOrderModal(p.id); };

  document.getElementById('quickViewModal').classList.remove('hidden');
}

function closeQuickView() {
  document.getElementById('quickViewModal').classList.add('hidden');
}

// ==================== CHECKOUT, COURIER & PAYMENT WINDOW (BDT) ====================
function openOrderModal(prodId) {
  const p = state.products.find(x => x.id === prodId);
  if (!p) return;
  state.activeOrderProduct = p;
  document.getElementById('checkoutStep1').classList.remove('hidden');
  document.getElementById('checkoutStep2').classList.add('hidden');
  document.getElementById('orderProdId').value = p.id;
  document.getElementById('orderProdThumb').src = p.image_url;
  document.getElementById('orderProdName').textContent = `${p.name} (${p.sku})`;
  document.getElementById('orderProdMeta').textContent = `Unit Price: ${formatBDT(p.price)} | Available: ${p.stock_qty}`;
  document.getElementById('orderCustomer').value = '';
  document.getElementById('orderPhone').value = '';
  document.getElementById('orderAddress').value = '';
  document.getElementById('orderQty').value = 1;
  document.getElementById('orderQty').max = p.stock_qty;
  document.getElementById('orderError').classList.add('hidden');
  selectCourier('Steadfast');
  selectPaymentMethod('bKash');
  updateOrderTotal();
  document.getElementById('orderModal').classList.remove('hidden');
}

function closeOrderModal() {
  document.getElementById('orderModal').classList.add('hidden');
}

function updateOrderTotal() {
  if (!state.activeOrderProduct) return;
  const qty = Math.max(1, parseInt(document.getElementById('orderQty').value || '1', 10));
  const total = qty * state.activeOrderProduct.price;
  document.getElementById('orderTotalBadge').textContent = formatBDT(total);
  document.getElementById('payNowBtn').textContent = `Pay Now (${formatBDT(total)})`;
}

function selectCourier(courier) {
  state.selectedCourier = courier;
  document.querySelectorAll('.courier-option').forEach(btn => {
    btn.classList.toggle('active', btn.dataset.courier === courier);
  });
}

function selectPaymentMethod(method) {
  state.paymentMethod = method;
  document.querySelectorAll('.pay-option').forEach(btn => {
    btn.classList.toggle('active', btn.dataset.method === method);
  });
  const box = document.getElementById('paymentDynamicFields');
  if (method === 'bKash' || method === 'Nagad') {
    box.innerHTML = `
      <div class="form-row">
        <div class="form-group"><label>${method} Wallet Number *</label><input id="payAccountInput" type="text" placeholder="017XXXXXXXX" required /></div>
        <div class="form-group"><label>${method} PIN / Verification</label><input id="payExtraInput" type="password" placeholder="••••" maxlength="6" /></div>
      </div>
    `;
  } else if (method === 'Bank Transfer') {
    box.innerHTML = `
      <div class="form-row">
        <div class="form-group"><label>Bank Name *</label><input id="payExtraInput" type="text" placeholder="e.g., Dutch-Bangla / City Bank" required /></div>
        <div class="form-group"><label>Account / Reference Number *</label><input id="payAccountInput" type="text" placeholder="A/C 1204-5588-901" required /></div>
      </div>
    `;
  } else {
    box.innerHTML = `
      <div class="form-group"><label>Visa Card Number *</label><input id="payAccountInput" type="text" placeholder="4532 8810 2231 4409" required /></div>
      <div class="form-row">
        <div class="form-group"><label>Expiry (MM/YY) *</label><input id="payExtraInput" type="text" placeholder="12/28" maxlength="5" required /></div>
        <div class="form-group"><label>CVV *</label><input type="password" placeholder="123" maxlength="4" required /></div>
      </div>
    `;
  }
}

async function submitOrder(e) {
  e.preventDefault();
  const errEl = document.getElementById('orderError');
  errEl.classList.add('hidden');
  const payBtn = document.getElementById('payNowBtn');
  payBtn.disabled = true;
  payBtn.textContent = 'Processing Payment...';

  try {
    const product_id = parseInt(document.getElementById('orderProdId').value, 10);
    const customer_name = document.getElementById('orderCustomer').value.trim();
    const customer_phone = document.getElementById('orderPhone').value.trim();
    const delivery_address = document.getElementById('orderAddress').value.trim();
    const quantity = parseInt(document.getElementById('orderQty').value, 10);
    const payment_account = document.getElementById('payAccountInput').value.trim();

    const order = await api('/api/orders', {
      method: 'POST',
      body: JSON.stringify({
        product_id, customer_name, customer_phone, delivery_address,
        quantity, delivery_courier: state.selectedCourier,
        payment_method: state.paymentMethod, payment_account
      })
    });

    document.getElementById('checkoutStep1').classList.add('hidden');
    document.getElementById('checkoutStep2').classList.remove('hidden');
    document.getElementById('receiptDetails').innerHTML = `
      <div class="receipt-row"><span>Order ID</span><strong>#${order.id}</strong></div>
      <div class="receipt-row"><span>Customer</span><strong>${esc(order.customer_name)}</strong></div>
      <div class="receipt-row"><span>Item</span><strong>${esc(order.product_name)} &times; ${order.quantity}</strong></div>
      <div class="receipt-row"><span>Amount Paid</span><strong>${formatBDT(order.total_amount)}</strong></div>
      <div class="receipt-row"><span>Payment Method</span><span>${renderBrandImgOrText(order.payment_method)} (${esc(order.payment_status)})</span></div>
      <div class="receipt-row"><span>Transaction Ref</span><code>${esc(order.payment_ref)}</code></div>
      <div class="receipt-row"><span>Delivery Courier</span><span>${renderBrandImgOrText(order.delivery_courier)} <code>${esc(order.tracking_code)}</code></span></div>
      <div class="receipt-row"><span>Delivery Status</span><span class="status-badge ${statusBadgeClass(order.delivery_status)}">${esc(order.delivery_status)}</span></div>
    `;

    await loadCatalogData();
    renderSlideshow();
    renderStore(false);
    showToast('Payment confirmed! Order #' + order.id + ' placed.');
  } catch (err) {
    errEl.textContent = err.message;
    errEl.classList.remove('hidden');
  } finally {
    payBtn.disabled = false;
    updateOrderTotal();
  }
}

// ==================== TRACK ORDER & SUPPORT CENTER ====================
async function openTrackModal() {
  document.getElementById('trackSearchInput').value = '';
  document.getElementById('trackModal').classList.remove('hidden');
  await searchOrdersForTracking();
}

function closeTrackModal() {
  document.getElementById('trackModal').classList.add('hidden');
}

async function searchOrdersForTracking() {
  const q = document.getElementById('trackSearchInput').value.trim();
  const wrap = document.getElementById('trackResultsWrap');
  try {
    const orders = await api('/api/orders/track?q=' + encodeURIComponent(q));
    if (orders.length === 0) {
      wrap.innerHTML = '<div class="muted">No matching orders found.</div>';
      return;
    }
    wrap.innerHTML = orders.map(o => `
      <div class="track-card">
        <div>
          <div><strong>Order #${o.id}</strong> &bull; ${esc(o.product_name)} (&times;${o.quantity})</div>
          <div class="muted">${esc(o.customer_name)} &bull; Paid ${formatBDT(o.total_amount)} via ${esc(o.payment_method)}</div>
          <div style="margin-top:6px;display:flex;gap:8px;align-items:center;flex-wrap:wrap">
            ${renderBrandImgOrText(o.delivery_courier)}
            <code>${esc(o.tracking_code)}</code>
          </div>
        </div>
        <span class="status-badge ${statusBadgeClass(o.delivery_status)}">${esc(o.delivery_status)}</span>
      </div>
    `).join('');
  } catch (err) {
    wrap.innerHTML = `<div class="alert alert-error">${esc(err.message)}</div>`;
  }
}

function openSupportModal(tab = 'help') {
  document.getElementById('supportModal').classList.remove('hidden');
  switchSupportTab(tab);
}

function closeSupportModal() {
  document.getElementById('supportModal').classList.add('hidden');
}

function switchSupportTab(tab) {
  document.querySelectorAll('#supportModal .pill').forEach(p => p.classList.toggle('active', p.dataset.sup === tab));
  const body = document.getElementById('supportBody');
  if (tab === 'help') {
    body.innerHTML = `
      <div class="support-box">
        <h4 style="margin:0 0 8px">Send a Quick Support Request</h4>
        <form onsubmit="submitSupportTicket(event)">
          <div class="form-row">
            <div class="form-group"><label>Your Name *</label><input id="supTickName" type="text" required placeholder="e.g., Tanvir" /></div>
            <div class="form-group"><label>Phone / Email *</label><input id="supTickContact" type="text" required placeholder="017XXXXXXXX" /></div>
          </div>
          <div class="form-group"><label>How can Voltex Support help you? *</label><textarea id="supTickMsg" rows="3" required placeholder="Ask about order delivery, warranty, or product stock..."></textarea></div>
          <button type="submit" class="btn btn-primary">Send Support Message</button>
        </form>
      </div>
    `;
  } else if (tab === 'whatsapp') {
    body.innerHTML = `
      <div class="support-box">
        <h4 style="margin:0 0 6px">Voltex WhatsApp Desk</h4>
        <p class="muted">Reach our support agents directly on WhatsApp every day from 9:00 AM to 11:00 PM.</p>
        <p><strong>WhatsApp Number:</strong> <code>+880 1700-000000</code></p>
        <p><strong>Demo Email:</strong> <code>support@voltexstore.bd</code></p>
        <a class="btn btn-pay" href="https://wa.me/8801700000000?text=Hello%20Voltex%20Support!" target="_blank">Open WhatsApp Chat &rarr;</a>
      </div>
    `;
  } else if (tab === 'warranty') {
    body.innerHTML = `
      <div class="support-box">
        <h4 style="margin:0 0 8px">7-Day Replacement &amp; Official Warranty</h4>
        <ul class="muted" style="padding-left:18px;margin:0">
          <li>7-day instant replacement for any manufacturing defect.</li>
          <li>1-year to 3-year brand warranty on Electronics, Networking &amp; Audio gear.</li>
          <li>Keep your Voltex digital Order ID &amp; Transaction Ref for quick claims.</li>
        </ul>
      </div>
    `;
  } else {
    body.innerHTML = `
      <div class="support-box">
        <h4 style="margin:0 0 8px">Delivery &amp; Payment Options</h4>
        <p class="muted">All orders are dispatched via <strong>Steadfast Courier</strong> or <strong>Pathao Parcel</strong> (24h inside Dhaka, 48-72h nationwide).</p>
        <div class="trust-logos" style="margin-top:10px">
          <img src="/images/brands/bkash.svg" alt="bKash" />
          <img src="/images/brands/nagad.svg" alt="Nagad" />
          <img src="/images/brands/bank.svg" alt="Bank" />
          <img src="/images/brands/visa.svg" alt="Visa" />
          <img src="/images/brands/steadfast.svg" alt="Steadfast" />
          <img src="/images/brands/pathao.svg" alt="Pathao" />
        </div>
      </div>
    `;
  }
}

function submitSupportTicket(e) {
  e.preventDefault();
  closeSupportModal();
  showToast('Support ticket submitted! Voltex Care will reach out shortly.');
}

// ==================== ADMIN PANEL ====================
const TAB_TITLES = {
  dashboard: 'Dashboard Overview',
  products: 'Products & Stock Control',
  orders: 'Orders & Courier Delivery',
  categories: 'Categories',
  suppliers: 'Suppliers',
  sql: 'SQL Console & ER Schema',
  logs: 'Database Audit Log'
};

function switchAdminTab(tab) {
  state.adminTab = tab;
  document.getElementById('adminPageTitle').textContent = TAB_TITLES[tab] || 'Admin Panel';
  document.querySelectorAll('.sb-btn').forEach(b => b.classList.toggle('active', b.dataset.tab === tab));
  document.querySelectorAll('.tab-pane').forEach(p => p.classList.add('hidden'));
  document.getElementById('tab-' + tab).classList.remove('hidden');
  refreshAdminData();
}

async function refreshAdminData() {
  if (!state.user) return;
  try {
    await loadCatalogData();
    const [dashboard, orders, logs, schema] = await Promise.all([
      api('/api/dashboard'),
      api('/api/orders'),
      api('/api/logs'),
      api('/api/schema')
    ]);
    state.dashboard = dashboard;
    state.orders = orders;
    state.logs = logs;
    state.schema = schema;

    const pendPill = document.getElementById('pendingOrderBadge');
    if (dashboard.pending_orders > 0) {
      pendPill.textContent = dashboard.pending_orders;
      pendPill.classList.remove('hidden');
    } else {
      pendPill.classList.add('hidden');
    }

    renderDashboard();
    renderAdminProducts();
    renderOrders();
    renderCategories();
    renderSuppliers();
    renderSchema();
    renderLogs();
  } catch (err) {
    showToast(err.message, true);
  }
}

function renderDashboard() {
  const d = state.dashboard;
  if (!d) return;
  document.getElementById('kpiGrid').innerHTML = `
    <div class="kpi-card">
      <div class="kpi-label">Total Products</div>
      <div class="kpi-value">${d.total_products}</div>
      <div class="kpi-sub">${d.total_units} units (${d.out_of_stock_count} out of stock)</div>
    </div>
    <div class="kpi-card">
      <div class="kpi-label">Inventory Valuation</div>
      <div class="kpi-value">${formatBDT(d.inventory_value)}</div>
      <div class="kpi-sub">${d.total_categories} categories &bull; ${d.total_suppliers} suppliers</div>
    </div>
    <div class="kpi-card">
      <div class="kpi-label">Revenue &amp; Orders</div>
      <div class="kpi-value">${formatBDT(d.total_revenue)}</div>
      <div class="kpi-sub">${d.total_orders} total orders</div>
    </div>
    <div class="kpi-card">
      <div class="kpi-label">Delivery Pipeline</div>
      <div class="kpi-value" style="color:var(--warn)">${d.pending_orders} Pending</div>
      <div class="kpi-sub">${d.shipped_orders} shipped &bull; ${d.delivered_orders} delivered</div>
    </div>
  `;

  const maxVal = Math.max(1, ...d.category_stats.map(c => c.stock_value));
  document.getElementById('categoryBars').innerHTML = d.category_stats.map(c => {
    const pct = Math.round((c.stock_value / maxVal) * 100);
    return `
      <div>
        <div class="bar-row-top">
          <span>${esc(c.name)} (${c.product_count} items)</span>
          <span>${formatBDT(c.stock_value)}</span>
        </div>
        <div class="bar-track"><div class="bar-fill" style="width:${pct}%"></div></div>
      </div>
    `;
  }).join('');

  document.getElementById('courierBars').innerHTML = (d.courier_stats || []).map(c => `
    <div class="courier-stat-pill">
      ${renderBrandImgOrText(c.name)}
      <strong>${c.count} orders</strong>
    </div>
  `).join('');

  if (d.low_stock_items.length === 0) {
    document.getElementById('lowStockTable').innerHTML = '<p class="muted">All items are well stocked.</p>';
  } else {
    document.getElementById('lowStockTable').innerHTML = `
      <table>
        <thead><tr><th>SKU</th><th>Item</th><th>Stock</th></tr></thead>
        <tbody>
          ${d.low_stock_items.slice(0, 12).map(p => `
            <tr>
              <td><code>${esc(p.sku)}</code></td>
              <td>${esc(p.name)}</td>
              <td><span class="stock-badge ${p.stock_qty === 0 ? 'stock-out' : (p.stock_qty <= 5 ? 'stock-low' : 'stock-ok')}">${p.stock_qty === 0 ? 'Out (0)' : p.stock_qty}</span></td>
            </tr>
          `).join('')}
        </tbody>
      </table>
    `;
  }
}

function renderAdminProducts() {
  const outCount = state.products.filter(p => p.stock_qty === 0).length;
  const remBtn = document.getElementById('removeOutBtn');
  remBtn.classList.toggle('hidden', outCount === 0);
  if (outCount > 0) remBtn.textContent = `Remove All Out-of-Stock (${outCount})`;

  const q = document.getElementById('adminProductSearch').value.trim().toLowerCase();
  const catId = parseInt(document.getElementById('adminProductCatFilter').value || '0', 10);
  const stockFilter = document.getElementById('adminProductStockFilter').value;

  const rows = state.products.filter(p => {
    const matchCat = catId === 0 || p.category_id === catId;
    const matchQ = !q || p.name.toLowerCase().includes(q) || p.sku.toLowerCase().includes(q);
    const matchStock = stockFilter === 'all' ||
      (stockFilter === 'in' && p.stock_qty > 5) ||
      (stockFilter === 'low' && p.stock_qty > 0 && p.stock_qty <= 5) ||
      (stockFilter === 'out' && p.stock_qty === 0);
    return matchCat && matchQ && matchStock;
  });

  document.getElementById('adminProductsBody').innerHTML = rows.map(p => `
    <tr>
      <td>
        <div style="display:flex;align-items:center;gap:10px">
          <img src="${esc(p.image_url)}" alt="" class="admin-thumb" />
          <div><strong>${esc(p.name)}</strong><div class="muted" style="font-size:0.74rem">#${p.id}</div></div>
        </div>
      </td>
      <td><code>${esc(p.sku)}</code></td>
      <td>${esc(p.category_name)}</td>
      <td>${esc(p.supplier_name)}</td>
      <td><strong>${formatBDT(p.price)}</strong></td>
      <td><span class="stock-badge ${p.stock_qty === 0 ? 'stock-out' : (p.stock_qty <= 5 ? 'stock-low' : 'stock-ok')}">${p.stock_qty === 0 ? 'Out (0)' : p.stock_qty}</span></td>
      <td class="action-cell">
        <button class="btn btn-glass btn-sm" onclick="openProductModal(${p.id})">Edit</button>
        <button class="btn btn-danger btn-sm" onclick="deleteProduct(${p.id})">Remove</button>
      </td>
    </tr>
  `).join('') || '<tr><td colspan="7" class="muted">No products match filter.</td></tr>';
}

function openProductModal(id = null) {
  document.getElementById('prodError').classList.add('hidden');
  if (id) {
    const p = state.products.find(x => x.id === id);
    if (!p) return;
    document.getElementById('productModalTitle').textContent = 'Edit Item #' + p.id;
    document.getElementById('prodId').value = p.id;
    document.getElementById('prodSku').value = p.sku;
    document.getElementById('prodName').value = p.name;
    document.getElementById('prodCategory').value = p.category_id;
    document.getElementById('prodSupplier').value = p.supplier_id;
    document.getElementById('prodPrice').value = p.price;
    document.getElementById('prodStock').value = p.stock_qty;
    document.getElementById('prodImageUrl').value = p.image_url || '/images/products/p01.svg';
    document.getElementById('prodDesc').value = p.description || '';
  } else {
    document.getElementById('productModalTitle').textContent = 'Add New Item';
    document.getElementById('prodId').value = '';
    document.getElementById('prodSku').value = '';
    document.getElementById('prodName').value = '';
    document.getElementById('prodPrice').value = '';
    document.getElementById('prodStock').value = '';
    document.getElementById('prodImageUrl').value = '/images/products/p01.svg';
    document.getElementById('prodDesc').value = '';
  }
  document.getElementById('productModal').classList.remove('hidden');
}

function closeProductModal() {
  document.getElementById('productModal').classList.add('hidden');
}

async function saveProduct(e) {
  e.preventDefault();
  const errEl = document.getElementById('prodError');
  errEl.classList.add('hidden');
  const id = document.getElementById('prodId').value;
  const payload = {
    sku: document.getElementById('prodSku').value.trim(),
    name: document.getElementById('prodName').value.trim(),
    category_id: parseInt(document.getElementById('prodCategory').value, 10),
    supplier_id: parseInt(document.getElementById('prodSupplier').value, 10),
    price: parseFloat(document.getElementById('prodPrice').value),
    stock_qty: parseInt(document.getElementById('prodStock').value, 10),
    image_url: document.getElementById('prodImageUrl').value.trim(),
    description: document.getElementById('prodDesc').value.trim()
  };

  try {
    if (id) {
      await api('/api/products?id=' + id, { method: 'PUT', body: JSON.stringify(payload) });
      showToast('Item updated in Voltex database.');
    } else {
      await api('/api/products', { method: 'POST', body: JSON.stringify(payload) });
      showToast('New item added to Voltex!');
    }
    closeProductModal();
    await refreshAdminData();
  } catch (err) {
    errEl.textContent = err.message;
    errEl.classList.remove('hidden');
  }
}

async function deleteProduct(id) {
  const ok = await askConfirm('Remove Product #' + id, 'Remove this product from Voltex? Past order history remains safely preserved.');
  if (!ok) return;
  try {
    await api('/api/products?id=' + id, { method: 'DELETE' });
    showToast('Product removed.');
    await refreshAdminData();
  } catch (err) {
    showToast(err.message, true);
  }
}

async function removeAllOutOfStock() {
  const ok = await askConfirm('Remove Out-of-Stock Items', 'Remove all products that currently have 0 stock? Past order records will still be preserved.');
  if (!ok) return;
  try {
    const res = await api('/api/products/remove-out-of-stock', { method: 'POST' });
    showToast(`Removed ${res.removed} out-of-stock product(s).`);
    await refreshAdminData();
  } catch (err) {
    showToast(err.message, true);
  }
}

function setOrderStatusFilter(status) {
  state.orderStatusFilter = status;
  renderOrders();
}

function renderOrders() {
  const pills = ['All', ...DELIVERY_STATUSES];
  document.getElementById('orderStatusFilterPills').innerHTML = pills.map(s => {
    const count = s === 'All' ? state.orders.length : state.orders.filter(o => o.delivery_status === s).length;
    return `<button class="pill ${state.orderStatusFilter === s ? 'active' : ''}" onclick="setOrderStatusFilter('${s}')">${s} (${count})</button>`;
  }).join('');

  const filtered = state.orders.filter(o => state.orderStatusFilter === 'All' || o.delivery_status === state.orderStatusFilter);

  document.getElementById('ordersBody').innerHTML = filtered.map(o => `
    <tr>
      <td><strong>#${o.id}</strong><div class="muted" style="font-size:0.74rem">${esc(o.created_at)}</div></td>
      <td>
        <strong>${esc(o.customer_name)}</strong>
        <div class="muted" style="font-size:0.76rem">${esc(o.customer_phone)} &bull; ${esc(o.delivery_address)}</div>
      </td>
      <td>
        ${esc(o.product_name)} <code>${esc(o.product_sku)}</code>
        <div class="muted" style="font-size:0.76rem">${o.quantity} &times; ${formatBDT(o.unit_price)} = <strong>${formatBDT(o.total_amount)}</strong></div>
      </td>
      <td>
        ${renderBrandImgOrText(o.payment_method)}
        <div class="muted" style="font-size:0.73rem">${esc(o.payment_ref)}</div>
      </td>
      <td>
        <select class="status-select" onchange="updateOrderCourier(${o.id}, this.value)">
          ${COURIERS.map(c => `<option value="${c}" ${o.delivery_courier === c ? 'selected' : ''}>${c}</option>`).join('')}
        </select>
        <div style="margin-top:4px;display:flex;align-items:center;gap:6px">
          ${renderBrandImgOrText(o.delivery_courier)} <code>${esc(o.tracking_code)}</code>
        </div>
      </td>
      <td><span class="status-badge ${statusBadgeClass(o.delivery_status)}">${esc(o.delivery_status)}</span></td>
      <td>
        <div class="action-cell">
          <select class="status-select" onchange="updateOrderStatus(${o.id}, this.value)">
            ${DELIVERY_STATUSES.map(st => `<option value="${st}" ${o.delivery_status === st ? 'selected' : ''}>${st}</option>`).join('')}
          </select>
          ${o.delivery_status === 'Pending' ? `<button class="btn btn-glass btn-sm" onclick="updateOrderStatus(${o.id}, 'Shipped')">Ship</button>` : ''}
          ${o.delivery_status !== 'Delivered' ? `<button class="btn btn-success-soft btn-sm" onclick="updateOrderStatus(${o.id}, 'Delivered')">Delivered</button>` : ''}
        </div>
      </td>
    </tr>
  `).join('') || '<tr><td colspan="7" class="muted">No orders match this status.</td></tr>';
}

async function updateOrderStatus(id, newStatus) {
  try {
    await api('/api/orders?id=' + id, { method: 'PUT', body: JSON.stringify({ delivery_status: newStatus }) });
    showToast(`Order #${id} marked as ${newStatus}`);
    await refreshAdminData();
  } catch (err) {
    showToast(err.message, true);
  }
}

async function updateOrderCourier(id, newCourier) {
  try {
    const res = await api('/api/orders?id=' + id, { method: 'PUT', body: JSON.stringify({ delivery_courier: newCourier }) });
    showToast(`Order #${id} assigned to ${newCourier} (${res.tracking_code})`);
    await refreshAdminData();
  } catch (err) {
    showToast(err.message, true);
  }
}

function renderCategories() {
  document.getElementById('categoriesBody').innerHTML = state.categories.map(c => `
    <tr>
      <td>#${c.id}</td><td><strong>${esc(c.name)}</strong></td><td>${esc(c.description || '-')}</td><td>${c.product_count}</td>
      <td><button class="btn btn-danger btn-sm" onclick="deleteCategory(${c.id})">Delete</button></td>
    </tr>
  `).join('');
}

async function createCategory(e) {
  e.preventDefault();
  try {
    await api('/api/categories', { method: 'POST', body: JSON.stringify({ name: document.getElementById('catName').value.trim(), description: document.getElementById('catDesc').value.trim() }) });
    document.getElementById('catName').value = ''; document.getElementById('catDesc').value = '';
    showToast('Category added!'); await refreshAdminData();
  } catch (err) { showToast(err.message, true); }
}

async function deleteCategory(id) {
  try { await api('/api/categories?id=' + id, { method: 'DELETE' }); showToast('Category deleted.'); await refreshAdminData(); }
  catch (err) { showToast(err.message, true); }
}

function renderSuppliers() {
  document.getElementById('suppliersBody').innerHTML = state.suppliers.map(s => `
    <tr>
      <td>#${s.id}</td><td><strong>${esc(s.name)}</strong><div class="muted">${esc(s.phone)}</div></td>
      <td>${esc(s.email)}</td><td>${esc(s.city)}</td><td>${s.product_count}</td>
      <td><button class="btn btn-danger btn-sm" onclick="deleteSupplier(${s.id})">Delete</button></td>
    </tr>
  `).join('');
}

async function createSupplier(e) {
  e.preventDefault();
  try {
    await api('/api/suppliers', {
      method: 'POST',
      body: JSON.stringify({
        name: document.getElementById('supName').value.trim(), email: document.getElementById('supEmail').value.trim(),
        phone: document.getElementById('supPhone').value.trim(), city: document.getElementById('supCity').value.trim()
      })
    });
    document.getElementById('supName').value = ''; document.getElementById('supEmail').value = '';
    document.getElementById('supPhone').value = ''; document.getElementById('supCity').value = '';
    showToast('Supplier added!'); await refreshAdminData();
  } catch (err) { showToast(err.message, true); }
}

async function deleteSupplier(id) {
  try { await api('/api/suppliers?id=' + id, { method: 'DELETE' }); showToast('Supplier deleted.'); await refreshAdminData(); }
  catch (err) { showToast(err.message, true); }
}

function setSqlPreset(q) { document.getElementById('sqlInput').value = q; runSqlQuery(); }

async function runSqlQuery() {
  const query = document.getElementById('sqlInput').value.trim();
  const status = document.getElementById('sqlStatus');
  const wrap = document.getElementById('sqlResultWrap');
  status.textContent = 'Running...';
  try {
    const res = await api('/api/sql', { method: 'POST', body: JSON.stringify({ query }) });
    status.textContent = res.message || 'Success';
    if (!res.columns || res.columns.length === 0) {
      wrap.innerHTML = `<div class="muted">${esc(res.message)}</div>`;
      await refreshAdminData(); return;
    }
    wrap.innerHTML = `
      <table>
        <thead><tr>${res.columns.map(c => `<th>${esc(c)}</th>`).join('')}</tr></thead>
        <tbody>${res.rows.map(r => `<tr>${res.columns.map(c => `<td>${esc(r[c])}</td>`).join('')}</tr>`).join('')}</tbody>
      </table>
    `;
  } catch (err) {
    status.textContent = 'Error';
    wrap.innerHTML = `<div class="alert alert-error">${esc(err.message)}</div>`;
  }
}

function renderSchema() {
  if (!state.schema) return;
  document.getElementById('schemaGrid').innerHTML = state.schema.tables.map(t => `
    <div class="card schema-card">
      <div class="schema-head"><strong>${esc(t.name)}</strong><span class="stock-badge st-processing">${t.row_count} rows</span></div>
      ${t.columns.map(c => `<div class="schema-col"><span><strong>${esc(c.name)}</strong> <span class="muted">${esc(c.type)}</span></span>${c.key ? `<span class="key-tag ${c.key === 'PK' ? 'pk' : ''}">${esc(c.key)}</span>` : ''}</div>`).join('')}
    </div>
  `).join('');
}

function renderLogs() {
  document.getElementById('logsBody').innerHTML = state.logs.map(l => `
    <tr>
      <td>#${l.id}</td><td><code>${esc(l.action_type)}</code></td><td><code>${esc(l.table_name)}</code></td>
      <td>${l.record_id != null ? '#' + l.record_id : '-'}</td><td><code>${esc(l.sql_preview)}</code></td>
      <td>${esc(l.actor)}</td><td class="muted">${esc(l.created_at)}</td>
    </tr>
  `).join('');
}

init();
