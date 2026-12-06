(() => {
  if (!window.rims || typeof window.rims.getSessionUser !== 'function') return;

  const root = document.getElementById('root');
  let app = null;
  let unsubscribe = null;
  let lastSnapshot = null;
  let lastDetail = null;
  let loading = false;

  function node(tag, className, text) {
    const element = document.createElement(tag);
    if (className) element.className = className;
    if (text !== undefined) element.textContent = text;
    return element;
  }

  function createApp(user) {
    app = node('div', 'im-app');
    app.innerHTML = `
      <header class="im-header">
        <a class="im-brand" href="#im-overview">Restaurant IMS</a>
        <div class="im-user">
          <span class="im-role">Inventory Manager</span>
          <span class="im-user-name"></span>
          <button class="im-signout" type="button">Sign out</button>
        </div>
      </header>
      <nav class="im-nav" aria-label="Inventory manager">
        <a href="#" data-tab="overview">Overview</a>
        <a href="#" data-tab="stock">Stock</a>
        <a href="#" data-tab="items">Items &amp; restock</a>
        <a href="#" data-tab="batches">Batches <span class="im-nav-count is-warning" data-count="batches" hidden></span></a>
        <a href="#" data-tab="sustainability">Sustainability <span class="im-nav-count is-neutral" data-count="sustainability" hidden></span></a>
        <a href="#" data-tab="orders">Orders</a>
        <a href="#" data-tab="reports">Reports</a>
        <a href="#" data-tab="usage">Usage history</a>
        <a href="#" data-tab="history">Adjustment history</a>
        <a href="#" data-tab="staff">Staff accounts</a>
      </nav>
      <main class="im-main" id="im-overview">
        <div class="im-page-heading">
          <div>
            <p class="im-eyebrow">INVENTORY CONTROL</p>
            <h1 class="im-title">Stock overview</h1>
            <p class="im-subtitle">Review stock levels and record verified counts.</p>
          </div>
          <button class="im-refresh" type="button">Refresh data</button>
        </div>
        <div class="im-message" role="status" aria-live="polite" hidden></div>
        <div class="im-tab" data-tab="overview">
        <section class="im-metrics" aria-label="Inventory summary">
          <article class="im-metric"><span>Items tracked</span><strong class="im-total">—</strong></article>
          <article class="im-metric"><span>At or below low-stock level</span><strong class="im-low-count">—</strong></article>
          <article class="im-metric"><span>Out of stock</span><strong class="im-out-count">—</strong></article>
        </section>
        <section class="im-section" aria-labelledby="im-low-title">
          <div class="im-section-heading">
            <div><p class="im-eyebrow">ATTENTION</p><h2 id="im-low-title">Low-stock alerts</h2></div>
          </div>
          <div class="im-low-list"></div>
        </section>
        </div>
        <div class="im-tab" data-tab="stock" hidden>
        <section class="im-section" id="im-stock" aria-labelledby="im-stock-title">
          <div class="im-section-heading">
            <div><p class="im-eyebrow">STOCK COUNTS</p><h2 id="im-stock-title">Inventory items</h2></div>
          </div>
          <div class="im-stock-list"></div>
        </section>
        </div>
        <div class="im-tab" data-tab="usage" hidden>
        <section class="im-section" id="im-usage" aria-labelledby="im-usage-title">
          <div class="im-section-heading">
            <div><p class="im-eyebrow">COMPLETED ORDERS</p><h2 id="im-usage-title">Usage history</h2></div>
            <label class="im-usage-filter">Inventory item
              <select class="im-usage-select" aria-label="Filter usage history by inventory item"></select>
            </label>
          </div>
          <p class="im-usage-note">Daily usage from completed orders over the past 8 weeks. Manual count corrections are not included.</p>
          <div class="im-usage-list"></div>
        </section>
        </div>
        <div class="im-tab" data-tab="history" hidden>
        <section class="im-section" id="im-history" aria-labelledby="im-history-title">
          <div class="im-section-heading">
            <div><p class="im-eyebrow">AUDIT TRAIL</p><h2 id="im-history-title">Recent adjustments</h2></div>
            <span class="im-history-note">Latest 50 changes</span>
          </div>
          <div class="im-history-list"></div>
        </section>
        </div>
        <div class="im-tab" data-tab="items" hidden>
        <section class="im-section" aria-labelledby="im-items-title">
          <div class="im-section-heading">
            <div><p class="im-eyebrow">CATALOGUE</p><h2 id="im-items-title">Items</h2></div>
            <button class="im-save im-add-item" type="button">Add item</button>
          </div>
          <p class="im-usage-note">Record each delivery with Restock so it gets its own expiry date. Orders use the batch that expires first.</p>
          <div class="im-items-list"></div>
        </section>
        </div>
        <div class="im-tab" data-tab="batches" hidden>
        <section class="im-section" aria-labelledby="im-batches-title">
          <div class="im-section-heading">
            <div><p class="im-eyebrow">EXPIRY</p><h2 id="im-batches-title">Batches in stock</h2></div>
            <label class="im-check"><input type="checkbox" class="im-soon-only"> Only show batches expiring in 3 days or less</label>
          </div>
          <div class="im-batches-list"></div>
        </section>
        </div>
        <div class="im-tab" data-tab="sustainability" hidden>
        <section class="im-section" aria-labelledby="im-sust-title">
          <div class="im-section-heading">
            <div><p class="im-eyebrow">WASTE AND SURPLUS</p><h2 id="im-sust-title">Sustainability section</h2></div>
            <div class="im-heading-actions">
              <button class="im-small-button im-sust-add" type="button">Log other waste</button>
              <button class="im-small-button im-close-day" type="button">Close the day</button>
              <button class="im-save im-sust-clear" type="button">Clear section</button>
            </div>
          </div>
          <p class="im-usage-note">Stock that can't be used goes here. Every 5 minutes the app moves hot-storage stock from earlier days, expired cold stock, and cold stock held for 30 days. When you clear the section, edible items go to charity, biodegradable items become fertilizer, and the rest is recycled.</p>
          <div class="im-sust-summary"></div>
          <div class="im-sust-list"></div>
        </section>
        </div>
        <div class="im-tab" data-tab="orders" hidden>
        <section class="im-section" aria-labelledby="im-orders-title">
          <div class="im-section-heading">
            <div><h2 id="im-orders-title">All orders</h2></div>
          </div>
          <p class="im-usage-note">Receptionists and kitchen staff only see open orders and those completed in the last 2 hours. Every order is kept here.</p>
          <form class="im-orders-filter" aria-label="Filter orders">
            <label class="im-field"><span>From</span><input type="date" name="from" required></label>
            <label class="im-field"><span>To</span><input type="date" name="to" required></label>
            <label class="im-field"><span>Status</span><select name="status">
              <option value="">Any status</option><option value="Pending">Pending</option>
              <option value="Preparing">Preparing</option><option value="Completed">Completed</option>
            </select></label>
            <label class="im-field im-orders-search"><span>Search</span><input type="search" name="search" placeholder="Order ID or customer"></label>
            <button class="im-save" type="submit">Show orders</button>
          </form>
          <p class="im-orders-summary" role="status"></p>
          <div class="im-orders-list"></div>
        </section>
        </div>
        <div class="im-tab" data-tab="reports" hidden>
        <section class="im-section im-report-controls" aria-labelledby="im-reports-title">
          <div class="im-section-heading">
            <div><p class="im-eyebrow">REPORTS</p><h2 id="im-reports-title">Choose a report</h2></div>
          </div>
          <div class="im-report-forms">
            <form class="im-form-inline" data-report="daily">
              <label class="im-field"><span>End-of-day inventory report for</span><input type="date" name="date" required></label>
              <button class="im-save" type="submit">Show day</button>
            </form>
            <form class="im-form-inline" data-report="weekly">
              <label class="im-field"><span>Weekly sustainability report, week ending</span><input type="date" name="date" required></label>
              <button class="im-save" type="submit">Show week</button>
            </form>
          </div>
        </section>
        <section class="im-section im-report" aria-live="polite" hidden>
          <div class="im-section-heading">
            <div><p class="im-eyebrow im-report-kind"></p><h2 class="im-report-title"></h2></div>
            <button class="im-small-button im-print" type="button">Print</button>
          </div>
          <div class="im-report-body"></div>
        </section>
        </div>
        <div class="im-tab" data-tab="staff" hidden>
        <section class="im-section" aria-labelledby="im-staff-title">
          <div class="im-section-heading">
            <div><p class="im-eyebrow">ACCESS</p><h2 id="im-staff-title">Staff accounts</h2></div>
          </div>
          <p class="im-usage-note">Every account works as soon as it signs up. If someone forgets their password, use Reset password and give them the new one. Passwords can't be looked up, only replaced. A disabled account can't sign in until it is enabled again.</p>
          <div class="im-staff-list"></div>
        </section>
        </div>
      </main>
      <dialog class="im-dialog" aria-labelledby="im-dialog-title">
        <form method="dialog" class="im-form">
          <h2 id="im-dialog-title"></h2>
          <div class="im-form-fields"></div>
          <p class="im-form-error" role="alert" hidden></p>
          <div class="im-form-actions">
            <button type="button" class="im-small-button im-dialog-cancel">Cancel</button>
            <button type="submit" class="im-small-button is-primary im-dialog-submit"></button>
          </div>
        </form>
      </dialog>`;

    app.querySelector('.im-user-name').textContent = user.name;
    app.querySelectorAll('.im-nav a[data-tab]').forEach((link) => {
      link.addEventListener('click', (event) => {
        event.preventDefault();
        showTab(link.dataset.tab);
      });
    });
    showTab('overview');
    app.querySelector('.im-add-item').addEventListener('click', () => openItemForm(null));
    app.querySelector('.im-soon-only').addEventListener('change', () => { if (lastDetail) renderBatches(lastDetail); });
    app.querySelector('.im-sust-add').addEventListener('click', openAddWasteForm);
    const ordersForm = app.querySelector('.im-orders-filter');
    ordersForm.elements.to.value = today();
    ordersForm.elements.from.value = addDays(today(), -6);
    ordersForm.elements.to.max = today();
    ordersForm.addEventListener('submit', (event) => { event.preventDefault(); loadOrders(); });
    app.querySelectorAll('form[data-report]').forEach((form) => {
      form.elements.date.max = today();
      form.elements.date.value = today();
      form.addEventListener('submit', (event) => {
        event.preventDefault();
        showReport(form.dataset.report, form.elements.date.value);
      });
    });
    app.querySelector('.im-print').addEventListener('click', () => window.print());
    app.querySelector('.im-close-day').addEventListener('click', closeDay);
    app.querySelector('.im-sust-clear').addEventListener('click', clearSustainability);
    app.querySelector('.im-dialog-cancel').addEventListener('click', () => app.querySelector('.im-dialog').close());
    app.querySelector('.im-signout').addEventListener('click', () => window.location.reload());
    app.querySelector('.im-refresh').addEventListener('click', () => refresh({ clearMessage: true }).catch(() => {}));
    app.querySelector('.im-usage-select').addEventListener('change', () => {
      if (lastSnapshot) renderUsageHistory(lastSnapshot.usageHistory || [], lastSnapshot.inventory || []);
    });
    document.body.append(app);
    unsubscribe = window.rims.onChanged(() => refresh().catch(() => {}));
  }

  const TAB_TITLES = {
    overview: ['Stock overview', 'Review stock levels and record verified counts.'],
    stock: ['Stock counts', 'Correct counts after a stock check, and see the recommended level for today.'],
    usage: ['Usage history', 'How much of each item completed orders used, day by day.'],
    history: ['Adjustment history', 'Every change to stock, newest first.'],
    items: ['Items and restocking', 'Add new items, change their settings, and record deliveries.'],
    batches: ['Batches', 'Each delivery is a batch with its own expiry date.'],
    orders: ['Orders', 'Every order, including those older than 2 hours.'],
    reports: ['Reports', 'End-of-day stock movements and the weekly sustainability summary.'],
    sustainability: ['Sustainability', 'Waste and surplus, ready for charity, fertilizer or recycling.'],
    staff: ['Staff accounts', 'Every account, when it last signed in, password resets, and disabling accounts.'],
  };

  function showTab(name) {
    if (!app) return;
    const message = app.querySelector('.im-message');
    if (message) { message.hidden = true; message.textContent = ''; }   // a message belongs to the tab it came from
    if (name === 'orders') loadOrders();
    app.querySelectorAll('.im-tab').forEach((tab) => { tab.hidden = tab.dataset.tab !== name; });
    app.querySelectorAll('.im-nav a[data-tab]').forEach((link) => {
      if (link.dataset.tab === name) link.setAttribute('aria-current', 'page');
      else link.removeAttribute('aria-current');
    });
    const [title, subtitle] = TAB_TITLES[name] || TAB_TITLES.overview;
    app.querySelector('.im-title').textContent = title;
    app.querySelector('.im-subtitle').textContent = subtitle;
  }

  const STATUS_LABELS = { active: 'Active', pending: 'Waiting for approval', disabled: 'Disabled' };
  const ROLE_LABELS = { receptionist: 'Receptionist', kitchen: 'Kitchen staff', manager: 'Inventory manager' };

  async function runAction(action, successMessage) {
    try {
      await action();
      await refresh();
      showMessage(successMessage, false);
      return true;
    } catch (error) {
      showMessage(error.message || 'Something went wrong.', true);
      return false;
    }
  }

  // A readable temporary password: two words-ish chunks and digits, e.g. "kite-mango-4821"
  function suggestPassword() {
    const words = ['apple', 'basil', 'cedar', 'delta', 'ember', 'fig', 'ginger', 'harbor', 'iris', 'juniper',
      'kite', 'lemon', 'maple', 'nutmeg', 'olive', 'pepper', 'quartz', 'river', 'saffron', 'tulip'];
    const pick = () => words[window.crypto.getRandomValues(new Uint32Array(1))[0] % words.length];
    const digits = String(window.crypto.getRandomValues(new Uint32Array(1))[0] % 9000 + 1000);
    return `${pick()}-${pick()}-${digits}`;
  }

  function openResetPasswordForm(member) {
    openForm({
      title: `Reset password for ${member.name}`,
      submitLabel: 'Set new password',
      fields: [
        { name: 'password', label: 'New password (at least 8 characters)', value: suggestPassword(), required: true,
          hint: `Suggested for you. You can type your own. Give it to ${member.name} (${member.id}); their old password stops working.` },
      ],
      onSubmit: async (v) => {
        if (!v.password || v.password.length < 8) throw new Error('Password must be at least 8 characters');
        await window.rims.manager('resetStaffPassword', { staffId: member.id, password: v.password });
        return member.id === currentUserId
          ? `Your password is now ${v.password}. Use it the next time you sign in; it won't be shown again.`
          : `New password for ${member.name} (${member.id}): ${v.password}. Give it to them; it won't be shown again.`;
      },
    });
  }

  let currentUserId = null;
  function renderStaff(staff, user) {
    currentUserId = user.id;
    const container = app.querySelector('.im-staff-list');
    container.replaceChildren();

    const table = document.createElement('table');
    table.className = 'im-usage-table im-staff-table';
    table.innerHTML = '<thead><tr><th scope="col">Name</th><th scope="col">Staff ID</th><th scope="col">Role</th><th scope="col">Last signed in</th><th scope="col">Status</th><th scope="col"><span class="im-visually-hidden">Actions</span></th></tr></thead>';
    const body = document.createElement('tbody');
    staff.forEach((member) => {
      const row = document.createElement('tr');
      const statusCell = node('td');
      statusCell.append(node('span', `im-status is-${member.status}`, STATUS_LABELS[member.status] || member.status));

      const actions = node('td', 'im-row-actions');
      const button = (label, status, message, danger) => {
        const b = node('button', `im-small-button${danger ? ' is-danger' : ''}`, label);
        b.type = 'button';
        b.addEventListener('click', () => runAction(
          () => window.rims.manager('setStaffStatus', { staffId: member.id, status }), message));
        actions.append(b);
      };
      const reset = node('button', 'im-small-button', 'Reset password');
      reset.type = 'button';
      reset.addEventListener('click', () => openResetPasswordForm(member));
      actions.append(reset);
      if (member.id === user.id) actions.append(node('span', 'im-muted im-you', 'You'));
      else if (member.status === 'active') button('Disable', 'disabled', `${member.name} disabled.`, true);
      else button('Enable', 'active', `${member.name} enabled.`);

      row.append(node('td', '', member.name), node('td', '', member.id), node('td', '', ROLE_LABELS[member.role] || member.role),
        node('td', member.lastLoginAt ? '' : 'im-muted', member.lastLoginAt ? formatDateTime(member.lastLoginAt) : 'Never'),
        statusCell, actions);
      body.append(row);
    });
    table.append(body);
    container.append(table);
  }

  // ---- Shared form dialog
  // fields: [{ name, label, type: text|number|date|select|checkbox, value, options, required, min, hint }]
  function openForm({ title, fields, submitLabel, onSubmit }) {
    const dialog = app.querySelector('.im-dialog');
    const form = dialog.querySelector('form');
    const holder = dialog.querySelector('.im-form-fields');
    const error = dialog.querySelector('.im-form-error');
    dialog.querySelector('#im-dialog-title').textContent = title;
    dialog.querySelector('.im-dialog-submit').textContent = submitLabel;
    error.hidden = true;
    holder.replaceChildren();
    fields.forEach((field) => {
      const label = node('label', field.type === 'checkbox' ? 'im-check' : 'im-field');
      let input;
      if (field.type === 'select') {
        input = document.createElement('select');
        field.options.forEach(([value, text]) => {
          const option = document.createElement('option');
          option.value = value; option.textContent = text;
          input.append(option);
        });
      } else {
        input = document.createElement('input');
        input.type = field.type || 'text';
        if (field.min !== undefined) input.min = String(field.min);
        if (field.max !== undefined) input.max = String(field.max);
      }
      input.name = field.name;
      if (field.required) input.required = true;
      if (field.type === 'checkbox') input.checked = Boolean(field.value);
      else if (field.value !== undefined && field.value !== null) input.value = String(field.value);
      if (field.type === 'checkbox') label.append(input, ` ${field.label}`);
      else label.append(node('span', '', field.label), input);
      if (field.suggestions && field.suggestions.length) {
        const list = document.createElement('datalist');
        list.id = `im-list-${field.name}`;
        field.suggestions.forEach((value) => { const option = document.createElement('option'); option.value = value; list.append(option); });
        input.setAttribute('list', list.id);
        input.autocomplete = 'off';
        label.append(list);
      }
      if (field.hint) {
        const hint = node('small', 'im-muted', field.hint);
        hint.id = `im-hint-${field.name}`;
        input.setAttribute('aria-describedby', hint.id);
        label.append(hint);
      }
      holder.append(label);
    });
    form.onsubmit = async (event) => {
      event.preventDefault();
      const values = {};
      fields.forEach((field) => {
        const input = form.elements[field.name];
        if (field.type === 'checkbox') values[field.name] = input.checked;
        else if (field.type === 'number') values[field.name] = input.value === '' ? null : Number(input.value);
        else values[field.name] = input.value.trim() === '' ? null : input.value.trim();
      });
      const submit = dialog.querySelector('.im-dialog-submit');
      submit.disabled = true;
      try {
        const message = await onSubmit(values);
        dialog.close();
        await refresh();
        showMessage(message, false);
      } catch (err) {
        error.textContent = err.message || 'Something went wrong.';
        error.hidden = false;
      } finally {
        submit.disabled = false;
      }
    };
    dialog.showModal();
    holder.querySelector('input, select')?.focus();
  }

  const today = () => {
    const d = new Date();
    return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;
  };
  const addDays = (iso, days) => {
    const d = new Date(`${iso}T00:00:00`);
    d.setDate(d.getDate() + days);
    return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;
  };
  const formatDate = (iso) => (iso ? new Date(`${iso}T00:00:00`).toLocaleDateString(undefined, { day: 'numeric', month: 'short', year: 'numeric' }) : '—');

  function expiryLabel(daysLeft) {
    if (daysLeft === null || daysLeft === undefined) return ['No expiry', 'is-disabled'];
    if (daysLeft < 0) return [`Expired ${-daysLeft} day${daysLeft === -1 ? '' : 's'} ago`, 'is-expired'];
    if (daysLeft === 0) return ['Expires today', 'is-expired'];
    if (daysLeft <= 3) return [`Expires in ${daysLeft} day${daysLeft === 1 ? '' : 's'}`, 'is-pending'];
    return [`${daysLeft} days left`, 'is-active'];
  }

  // ---- Items & restock
  function openItemForm(item) {
    openForm({
      title: item ? `Edit ${item.name}` : 'Add item',
      submitLabel: item ? 'Save changes' : 'Add item',
      fields: [
        { name: 'name', label: 'Name', value: item?.name, required: true },
        { name: 'storage', label: 'Storage', type: 'select', value: item?.storage || 'Cold',
          options: [['Hot', 'Hot (cooked and fresh items)'], ['Cold', 'Cold (dry and packaged items)']] },
        { name: 'unit', label: 'Unit', value: item?.unit, required: true, hint: 'For example kg, pack, can or bunch' },
        { name: 'low', label: 'Low-stock level', type: 'number', min: 0, value: item?.low ?? 5, required: true },
        { name: 'shelfLifeDays', label: 'Shelf life in days', type: 'number', min: 1, value: item?.shelfLifeDays,
          hint: 'Used to fill in the expiry date when you restock. Leave empty if it does not expire.' },
        { name: 'edible', label: 'Can be eaten (expired stock can go to donation or compost)', type: 'checkbox', value: item ? item.edible : true },
      ],
      onSubmit: async (v) => {
        await window.rims.manager('saveItem', { itemId: item?.id ?? null, ...v });
        return item ? `${v.name} saved.` : `${v.name} added. Use Restock to record its first delivery.`;
      },
    });
  }

  function openRestockForm(item) {
    const received = lastDetail?.today || today();
    openForm({
      title: `Restock ${item.name}`,
      submitLabel: 'Add to stock',
      fields: [
        { name: 'quantity', label: `Quantity received (${item.unit})`, type: 'number', min: 1, required: true },
        { name: 'receivedOn', label: 'Received on', type: 'date', value: received, max: received, required: true },
        { name: 'expiresOn', label: 'Expires on', type: 'date',
          value: item.shelfLifeDays ? addDays(received, item.shelfLifeDays) : '',
          hint: item.shelfLifeDays ? `Filled in from the ${item.shelfLifeDays}-day shelf life. Change it to match the label.` : 'Leave empty if it does not expire.' },
        { name: 'supplier', label: 'Supplier (optional)', value: item.lastSupplier || '', suggestions: lastDetail?.suppliers || [],
          hint: item.lastSupplier ? `Filled in from the last delivery of ${item.name}. Change or clear it.` : 'Who delivered it. Leave empty if you don\'t track suppliers.' },
      ],
      onSubmit: async (v) => {
        await window.rims.manager('restock', { itemId: item.id, ...v });
        return `Added ${v.quantity} ${item.unit} of ${item.name}${v.supplier ? ` from ${v.supplier}` : ''}.`;
      },
    });
  }

  function renderItems(detail) {
    const container = app.querySelector('.im-items-list');
    container.replaceChildren();
    if (!detail.items.length) {
      container.append(node('p', 'im-empty', 'No items yet. Use Add item to create one.'));
      return;
    }
    const table = document.createElement('table');
    table.className = 'im-usage-table im-items-table';
    table.innerHTML = '<thead><tr><th scope="col">Item</th><th scope="col">Storage</th><th scope="col">In stock</th><th scope="col">Low at</th><th scope="col">Shelf life</th><th scope="col">Next expiry</th><th scope="col"><span class="im-visually-hidden">Actions</span></th></tr></thead>';
    const body = document.createElement('tbody');
    detail.items.forEach((item) => {
      const row = document.createElement('tr');
      const stock = node('td', item.qty <= item.low ? 'im-text-warning' : '', `${formatQuantity(item.qty)} ${item.unit}`);
      const actions = node('td', 'im-row-actions');
      const restock = node('button', 'im-small-button is-primary', 'Restock');
      restock.type = 'button';
      restock.addEventListener('click', () => openRestockForm(item));
      const edit = node('button', 'im-small-button', 'Edit');
      edit.type = 'button';
      edit.addEventListener('click', () => openItemForm(item));
      const remove = node('button', 'im-small-button is-danger', 'Remove');
      remove.type = 'button';
      remove.addEventListener('click', () => {
        const extra = item.qty > 0 ? ` Its ${formatQuantity(item.qty)} ${item.unit} in stock will be written off.` : '';
        if (!window.confirm(`Remove ${item.name}? It won't be available for new orders.${extra} Its history is kept.`)) return;
        runAction(() => window.rims.manager('deleteItem', { itemId: item.id }), `${item.name} removed.`);
      });
      actions.append(restock, edit, remove);
      row.append(
        node('td', 'im-strong', item.name), node('td', '', item.storage), stock,
        node('td', '', `${item.low} ${item.unit}`),
        node('td', '', item.shelfLifeDays ? `${item.shelfLifeDays} day${item.shelfLifeDays === 1 ? '' : 's'}` : 'Does not expire'),
        node('td', '', formatDate(item.nextExpiry)), actions);
      body.append(row);
    });
    table.append(body);
    container.append(table);
  }

  function renderBatches(detail) {
    const container = app.querySelector('.im-batches-list');
    container.replaceChildren();
    const soonOnly = app.querySelector('.im-soon-only').checked;
    const batches = detail.batches.filter((b) => !soonOnly || (b.daysLeft !== null && b.daysLeft <= 3));
    const urgent = detail.batches.filter((b) => b.daysLeft !== null && b.daysLeft <= 3).length;
    const count = app.querySelector('[data-count="batches"]');
    count.textContent = String(urgent);
    count.hidden = urgent === 0;
    if (!batches.length) {
      container.append(node('p', 'im-empty', soonOnly ? 'Nothing expires in the next 3 days.' : 'No stock yet. Restock an item to add a batch.'));
      return;
    }
    const table = document.createElement('table');
    table.className = 'im-usage-table im-batches-table';
    table.innerHTML = '<thead><tr><th scope="col">Item</th><th scope="col">Quantity</th><th scope="col">Received</th><th scope="col">Supplier</th><th scope="col">Expires</th><th scope="col">Status</th><th scope="col"><span class="im-visually-hidden">Actions</span></th></tr></thead>';
    const body = document.createElement('tbody');
    batches.forEach((batch) => {
      const row = document.createElement('tr');
      const [label, cls] = expiryLabel(batch.daysLeft);
      const status = node('td');
      status.append(node('span', `im-status ${cls}`, label));
      const actions = node('td', 'im-row-actions');
      const edit = node('button', 'im-small-button', 'Correct');
      edit.type = 'button';
      edit.addEventListener('click', () => openForm({
        title: `Correct ${batch.itemName} batch`,
        submitLabel: 'Save batch',
        fields: [
          { name: 'quantity', label: `Quantity (${batch.unit})`, type: 'number', min: 0, value: batch.qty, required: true,
            hint: 'Set to 0 if this batch has been used up or thrown away.' },
          { name: 'expiresOn', label: 'Expires on', type: 'date', value: batch.expiresOn || '', min: batch.receivedOn },
          { name: 'supplier', label: 'Supplier (optional)', value: batch.supplier || '', suggestions: lastDetail?.suppliers || [] },
        ],
        onSubmit: async (v) => {
          await window.rims.manager('updateBatch', { batchId: batch.id, ...v });
          return `${batch.itemName} batch updated.`;
        },
      }));
      const move = node('button', 'im-small-button', 'Move out');
      move.type = 'button';
      move.addEventListener('click', () => openForm({
        title: `Move ${batch.itemName} to sustainability`,
        submitLabel: 'Move out of stock',
        fields: [
          { name: 'quantity', label: `Quantity (${batch.unit}, up to ${formatQuantity(batch.qty)})`, type: 'number',
            min: 1, max: batch.qty, value: batch.qty, required: true },
          { name: 'category', label: 'Category', type: 'select', value: 'biodegradable', options: CATEGORY_OPTIONS },
        ],
        onSubmit: async (v) => {
          await window.rims.manager('moveToSustainability', { batchId: batch.id, ...v });
          return `Moved ${v.quantity} ${batch.unit} of ${batch.itemName} to sustainability.`;
        },
      }));
      actions.append(edit, move);
      row.append(node('td', 'im-strong', batch.itemName), node('td', '', `${formatQuantity(batch.qty)} ${batch.unit}`),
        node('td', '', formatDate(batch.receivedOn)), node('td', batch.supplier ? '' : 'im-muted', batch.supplier || '—'),
        node('td', '', formatDate(batch.expiresOn)), status, actions);
      body.append(row);
    });
    table.append(body);
    container.append(table);
  }

  // ---- Sustainability
  const HISTORY_LABELS = {
    ORDER_COMPLETED: 'Used by an order', MANUAL_ADJUSTMENT: 'Stock count corrected', RESTOCK: 'Restocked',
    BATCH_CORRECTION: 'Batch corrected', ITEM_REMOVED: 'Item removed', MOVED_TO_SUSTAINABILITY: 'Moved to sustainability',
    DEMO_RESET: 'Demo data reset',
  };
  const CATEGORY_OPTIONS = [
    ['edible', 'Edible (goes to charity)'],
    ['biodegradable', 'Biodegradable (becomes fertilizer)'],
    ['non_biodegradable', 'Non-biodegradable (recycled)'],
  ];
  const CATEGORY_LABELS = { edible: 'Edible', biodegradable: 'Biodegradable', non_biodegradable: 'Non-biodegradable' };
  const USE_LABELS = { charity: 'charity', fertilizer: 'fertilizer', recycling: 'recycling' };
  const REASON_LABELS = { manual: 'Moved by hand', end_of_day: 'End of day (hot storage)', expired: 'Expired', max_hold_period: 'Held 30 days' };
  const formatDateTime = (value) => new Date(value).toLocaleString(undefined, { day: 'numeric', month: 'short', hour: 'numeric', minute: '2-digit' });

  function openAddWasteForm() {
    openForm({
      title: 'Log other waste',
      submitLabel: 'Add to section',
      fields: [
        { name: 'description', label: 'What is it?', required: true, hint: 'For example: cardboard boxes, used cooking oil' },
        { name: 'quantity', label: 'Quantity', type: 'number', min: 1, value: 1, required: true },
        { name: 'unit', label: 'Unit', value: 'pcs', required: true },
        { name: 'category', label: 'Category', type: 'select', value: 'non_biodegradable', options: CATEGORY_OPTIONS },
      ],
      onSubmit: async (v) => {
        await window.rims.manager('addSustainability', v);
        return `${v.description} added to the sustainability section.`;
      },
    });
  }

  function closeDay() {
    if (!window.confirm('Close the day? All hot-storage stock left today will move to the sustainability section. Do this after the kitchen has finished for the day.')) return;
    let moved = null;
    runAction(async () => { moved = await window.rims.manager('closeDay', { closeDay: true }); }, '').then((ok) => {
      if (!ok || !moved) return;
      const total = moved.hotEndOfDay + moved.coldExpired + moved.coldHeld30Days;
      showMessage(total === 0 ? 'Day closed. Nothing needed to be moved.'
        : `Day closed. Moved ${moved.hotEndOfDay} hot batch${moved.hotEndOfDay === 1 ? '' : 'es'}` +
          (moved.coldExpired ? `, ${moved.coldExpired} expired cold batch${moved.coldExpired === 1 ? '' : 'es'}` : '') +
          (moved.coldHeld30Days ? `, ${moved.coldHeld30Days} batch${moved.coldHeld30Days === 1 ? '' : 'es'} held 30 days` : '') +
          ' to sustainability.', false);
    });
  }

  function clearSustainability() {
    if (!window.confirm('Clear the sustainability section? Edible items go to charity, biodegradable items become fertilizer, and the rest is recycled. Do this once the items have actually left the restaurant.')) return;
    let result = null;
    runAction(async () => { result = await window.rims.manager('clearSustainability'); }, '').then((ok) => {
      if (!ok || !result) return;
      const parts = Object.entries(result).map(([use, n]) => `${n} to ${USE_LABELS[use] || use}`);
      showMessage(`Section cleared: ${parts.join(', ')}.`, false);
    });
  }

  function renderSustainability(data) {
    const open = data.open || [];
    const count = app.querySelector('[data-count="sustainability"]');
    count.textContent = String(open.length);
    count.hidden = open.length === 0;
    app.querySelector('.im-sust-clear').disabled = open.length === 0;

    const summary = app.querySelector('.im-sust-summary');
    summary.replaceChildren();
    Object.keys(CATEGORY_LABELS).forEach((category) => {
      const entries = open.filter((x) => x.category === category);
      const totals = {};
      entries.forEach((x) => { totals[x.unit] = (totals[x.unit] || 0) + x.qty; });
      const card = node('div', `im-sust-card is-${category}`);
      card.append(node('span', 'im-sust-card-label', CATEGORY_LABELS[category]),
        node('strong', '', entries.length ? Object.entries(totals).map(([u, q]) => `${formatQuantity(q)} ${u}`).join(' + ') : 'Empty'),
        node('span', 'im-muted', `${entries.length} entr${entries.length === 1 ? 'y' : 'ies'}`));
      summary.append(card);
    });
    const last = node('p', 'im-muted im-sust-last', data.lastClearance ? `Last cleared ${formatDateTime(data.lastClearance)}.` : 'Not cleared yet.');
    summary.append(last);

    const container = app.querySelector('.im-sust-list');
    container.replaceChildren();
    if (!open.length) {
      container.append(node('p', 'im-empty', 'The section is empty. Use Move out on the Batches tab, or Log other waste, to add something.'));
      return;
    }
    const table = document.createElement('table');
    table.className = 'im-usage-table im-sust-table';
    table.innerHTML = '<thead><tr><th scope="col">What</th><th scope="col">Quantity</th><th scope="col">Why</th><th scope="col">Moved</th><th scope="col">Category</th></tr></thead>';
    const body = document.createElement('tbody');
    open.forEach((entry) => {
      const row = document.createElement('tr');
      const select = document.createElement('select');
      select.setAttribute('aria-label', `Category for ${entry.description}`);
      CATEGORY_OPTIONS.forEach(([value]) => {
        const option = document.createElement('option');
        option.value = value; option.textContent = CATEGORY_LABELS[value];
        select.append(option);
      });
      select.value = entry.category;
      select.addEventListener('change', () => runAction(
        () => window.rims.manager('setSustainabilityCategory', { id: entry.id, category: select.value }),
        `${entry.description} is now ${CATEGORY_LABELS[select.value].toLowerCase()}.`));
      const categoryCell = node('td');
      categoryCell.append(select);
      row.append(node('td', 'im-strong', entry.description), node('td', '', `${formatQuantity(entry.qty)} ${entry.unit}`),
        node('td', '', REASON_LABELS[entry.reason] || entry.reason),
        node('td', '', `${formatDateTime(entry.movedAt)} · ${entry.movedBy}`), categoryCell);
      body.append(row);
    });
    table.append(body);
    container.append(table);
  }

  // ---- Orders (manager only: the database sends other roles only recent orders)
  async function loadOrders() {
    const form = app.querySelector('.im-orders-filter');
    const container = app.querySelector('.im-orders-list');
    const summary = app.querySelector('.im-orders-summary');
    try {
      const result = await window.rims.manager('orderHistory', {
        from: form.elements.from.value || null, to: form.elements.to.value || null,
        status: form.elements.status.value || null, search: form.elements.search.value.trim() || null,
      });
      container.replaceChildren();
      const c = result.counts || {};
      summary.textContent = `${formatDate(result.from)} to ${formatDate(result.to)}: ${c.total || 0} orders (${c.completed || 0} completed, ${c.open || 0} open).`
        + (result.orders.length < (c.total || 0) ? ` Showing ${result.orders.length} that match the filters.` : '');
      if (!result.orders.length) {
        container.append(node('p', 'im-empty', 'No orders match these filters.'));
        return;
      }
      const table = document.createElement('table');
      table.className = 'im-usage-table im-orders-table';
      table.innerHTML = '<caption class="im-visually-hidden">Orders</caption><thead><tr><th scope="col">Order</th><th scope="col">Customer</th><th scope="col">Items</th><th scope="col">Placed</th><th scope="col">Completed</th><th scope="col">Taken by</th><th scope="col">Cooked by</th><th scope="col">Status</th></tr></thead>';
      const body = document.createElement('tbody');
      const STATUS_CLASS = { Pending: 'is-pending', Preparing: 'is-info', Completed: 'is-active' };
      result.orders.forEach((order) => {
        const row = document.createElement('tr');
        const status = node('td');
        status.append(node('span', `im-status ${STATUS_CLASS[order.status] || ''}`, order.status));
        row.append(node('td', 'im-strong', order.id), node('td', '', order.customer), node('td', '', order.items || ''),
          node('td', '', formatDateTime(order.createdAt)), node('td', '', order.completedAt ? formatDateTime(order.completedAt) : '—'),
          node('td', '', order.takenBy || '—'), node('td', '', order.cookedBy || '—'), status);
        body.append(row);
      });
      table.append(body);
      container.append(table);
    } catch (error) {
      showMessage(error.message || 'Could not load orders.', true);
    }
  }

  // ---- Reports
  function cell(tag, text, className) {
    const el = node(tag, className || '', text);
    return el;
  }
  function reportTable(headers, rows, numericFrom) {
    const table = document.createElement('table');
    table.className = 'im-usage-table im-report-table';
    const head = document.createElement('tr');
    headers.forEach((h, i) => { const th = cell('th', h, i >= numericFrom ? 'is-number' : ''); th.scope = 'col'; head.append(th); });
    const thead = document.createElement('thead'); thead.append(head);
    const body = document.createElement('tbody');
    rows.forEach((values) => {
      const tr = document.createElement('tr');
      values.forEach((v, i) => tr.append(cell('td', String(v), i >= numericFrom ? 'is-number' : '')));
      body.append(tr);
    });
    table.append(thead, body);
    return table;
  }
  function stat(label, value) {
    const box = node('div', 'im-report-stat');
    box.append(node('strong', '', String(value)), node('span', 'im-muted', label));
    return box;
  }

  async function showReport(kind, date) {
    const section = app.querySelector('.im-report');
    const body = app.querySelector('.im-report-body');
    try {
      const report = await window.rims.manager(kind === 'daily' ? 'dailyReport' : 'weeklyReport',
        kind === 'daily' ? { date } : { weekEnd: date });
      body.replaceChildren();
      section.hidden = false;
      if (kind === 'daily') {
        app.querySelector('.im-report-kind').textContent = 'END-OF-DAY INVENTORY REPORT';
        app.querySelector('.im-report-title').textContent = formatDate(report.date);
        const stats = node('div', 'im-report-stats');
        const sum = (key) => report.items.reduce((n, item) => n + (item[key] ? 1 : 0), 0);
        stats.append(stat('orders placed', report.ordersPlaced), stat('orders completed', report.ordersCompleted),
          stat('items restocked', sum('restocked')), stat('items moved to sustainability', sum('movedOut')));
        body.append(stats);
        const fmt = (n, unit) => (n ? `${formatQuantity(n)} ${unit}` : '—');
        body.append(reportTable(['Item', 'Storage', 'Restocked', 'Used by orders', 'Moved out', 'Corrections', 'Closing stock'],
          report.items.map((i) => [i.name, i.storage, fmt(i.restocked, i.unit), fmt(i.used, i.unit), fmt(i.movedOut, i.unit),
            i.adjusted ? `${i.adjusted > 0 ? '+' : ''}${formatQuantity(i.adjusted)} ${i.unit}` : '—',
            `${formatQuantity(i.closingStock)} ${i.unit}${i.closingStock <= i.low ? ' (low)' : ''}`]), 2));
        body.append(node('h3', 'im-report-subtitle', 'Moved to the sustainability section'));
        body.append(report.transfers.length
          ? reportTable(['What', 'Quantity', 'Category', 'Why'], report.transfers.map((t) => [t.description,
            `${formatQuantity(t.qty)} ${t.unit}`, CATEGORY_LABELS[t.category], REASON_LABELS[t.reason] || t.reason]), 9)
          : node('p', 'im-empty', 'Nothing was moved out on this day.'));
      } else {
        app.querySelector('.im-report-kind').textContent = 'WEEKLY SUSTAINABILITY REPORT';
        app.querySelector('.im-report-title').textContent = `${formatDate(report.from)} to ${formatDate(report.to)}`;
        const stats = node('div', 'im-report-stats');
        const total = report.entries.length;
        stats.append(stat('entries moved to sustainability', total),
          stat('went to charity', report.cleared.charity || 0), stat('became fertilizer', report.cleared.fertilizer || 0),
          stat('recycled', report.cleared.recycling || 0));
        body.append(stats);
        body.append(node('h3', 'im-report-subtitle', 'By category'));
        body.append(reportTable(['Category', 'Entries', 'Total'], Object.keys(CATEGORY_LABELS).map((c) => {
          const row = report.byCategory.find((x) => x.category === c);
          return [CATEGORY_LABELS[c], row ? row.entries : 0,
            row ? Object.entries(row.quantities).map(([u, q]) => `${formatQuantity(q)} ${u}`).join(' + ') : '—'];
        }), 1));
        body.append(node('h3', 'im-report-subtitle', 'Why items were moved'));
        body.append(reportTable(['Reason', 'Entries'], Object.keys(REASON_LABELS).map((r) => [REASON_LABELS[r], report.byReason[r] || 0]), 1));
        body.append(node('h3', 'im-report-subtitle', 'All entries'));
        body.append(total
          ? reportTable(['Date', 'What', 'Quantity', 'Category', 'Why', 'Went to'], report.entries.map((e) => [
            formatDateTime(e.movedAt), e.description, `${formatQuantity(e.qty)} ${e.unit}`, CATEGORY_LABELS[e.category],
            REASON_LABELS[e.reason] || e.reason, e.usedFor ? USE_LABELS[e.usedFor].replace(/^./, (c) => c.toUpperCase()) : 'Still in the section']), 9)
          : node('p', 'im-empty', 'Nothing was moved to the sustainability section this week.'));
      }
    } catch (error) {
      showMessage(error.message || 'Could not load the report.', true);
    }
  }

  function showMessage(message, isError) {
    if (!app) return;
    const element = app.querySelector('.im-message');
    element.textContent = message;
    element.classList.toggle('is-error', Boolean(isError));
    element.hidden = !message;
  }

  function databaseMessage(error) {
    const message = error.message || '';
    if (message.includes('rims.api_inventory_manager_snapshot') ||
        message.includes('rims.api_update_inventory')) {
      return 'Database setup is incomplete. Ask the administrator to run database/migrations/001_staff_signup.sql.';
    }
    return message || 'Could not load inventory data.';
  }

  function renderLowStock(items) {
    const container = app.querySelector('.im-low-list');
    container.replaceChildren();
    const lowItems = items.filter((item) => Number(item.qty) <= Number(item.low));
    app.querySelector('.im-low-count').textContent = String(lowItems.length);

    if (lowItems.length === 0) {
      container.append(node('p', 'im-empty', 'All items are above their low-stock levels.'));
      return;
    }

    lowItems.forEach((item) => {
      const alert = node('article', 'im-low-item');
      const details = node('div');
      const isOut = Number(item.qty) === 0;
      details.append(
        node('strong', '', item.name),
        node('span', 'im-muted', `${item.storage} storage`)
      );
      alert.append(
        details,
        node('span', 'im-low-quantity', `${isOut ? 'Out of stock' : 'Low stock'} · ${item.qty} ${item.unit} · low at ${item.low}`)
      );
      container.append(alert);
    });
  }

  function formatQuantity(value) {
    return new Intl.NumberFormat(undefined, { maximumFractionDigits: 2 }).format(Number(value) || 0);
  }

  function renderStock(items, user, weekdayMeans, currentWeekday) {
    const container = app.querySelector('.im-stock-list');
    container.replaceChildren();
    const weekdayNames = ['Sunday', 'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday'];
    const meanByItem = new Map();
    weekdayMeans.forEach((entry) => {
      if (!meanByItem.has(entry.itemId)) meanByItem.set(entry.itemId, new Map());
      meanByItem.get(entry.itemId).set(Number(entry.weekday), {
        mean: Number(entry.meanUsage),
        daysWithUsage: Number(entry.daysWithUsage) || 0,
      });
    });

    items.forEach((item) => {
      const isLow = Number(item.qty) <= Number(item.low);
      const isOut = Number(item.qty) === 0;
      const weekday = Number.isInteger(currentWeekday) ? currentWeekday : new Date().getDay();
      const itemMeans = meanByItem.get(item.id) || new Map();
      const todayUsage = itemMeans.get(weekday) || { mean: 0, daysWithUsage: 0 };
      const meanToday = todayUsage.mean;
      const recommended = Math.max(Number(item.low), Math.ceil(meanToday));
      const card = node('article', `im-stock-card${isLow ? ' is-low' : ''}`);
      const top = node('div', 'im-stock-top');
      const title = node('div');
      title.append(node('h3', '', item.name), node('span', 'im-muted', `${item.storage} storage`));
      top.append(
        title,
        node(
          'span',
          `im-stock-badge${isLow ? ' is-low' : ''}${isOut ? ' is-out' : ''}`,
          isOut ? 'Out of stock' : isLow ? 'Low stock' : 'In stock'
        )
      );

      const current = node('p', 'im-current-count', `${item.qty} ${item.unit}`);
      const form = node('form', 'im-count-form');
      const label = node('label');
      label.append(
        document.createTextNode(`New count (${item.unit})`),
        (() => {
          const input = document.createElement('input');
          input.type = 'number';
          input.name = 'quantity';
          input.min = '0';
          input.step = '1';
          input.required = true;
          input.value = String(item.qty);
          input.setAttribute('aria-label', `New stock count for ${item.name} in ${item.unit}`);
          return input;
        })()
      );
      const save = node('button', 'im-save', 'Save count');
      save.type = 'submit';
      form.append(label, save);
      form.addEventListener('submit', async (event) => {
        event.preventDefault();
        const quantity = Number(form.elements.quantity.value);
        if (!Number.isSafeInteger(quantity) || quantity < 0) {
          showMessage('Enter a whole-number stock count of zero or more.', true);
          return;
        }

        save.disabled = true;
        save.textContent = 'Saving…';
        try {
          await window.rims.updateInventory({
            staffId: user.id,
            itemId: item.id,
            quantity,
          });
          await refresh();
          showMessage(`Updated ${item.name} to ${quantity} ${item.unit}.`, false);
        } catch (error) {
          showMessage(error.message || `Could not update ${item.name}.`, true);
        } finally {
          save.disabled = false;
          save.textContent = 'Save count';
        }
      });

      const weekdayDetails = node('details', 'im-weekday-means');
      weekdayDetails.append(node('summary', '', 'Mean usage by weekday (last 8 occurrences)'));
      const weekdayList = node('ul');
      weekdayNames.forEach((name, day) => {
        const usage = itemMeans.get(day) || { mean: 0, daysWithUsage: 0 };
        weekdayList.append(node(
          'li',
          '',
          usage.daysWithUsage
            ? `${name}: ${formatQuantity(usage.mean)} ${item.unit}/day`
            : `${name}: no recorded usage`
        ));
      });
      weekdayDetails.append(weekdayList);

      card.append(
        top,
        current,
        node('p', 'im-threshold', `Low-stock level: ${item.low} ${item.unit}`),
        node('p', 'im-recommended', `Recommended stock level (${weekdayNames[weekday]} mean): ${recommended} ${item.unit}`),
        node(
          'p',
          'im-mean-today',
          todayUsage.daysWithUsage
            ? `Mean ${weekdayNames[weekday]} usage: ${formatQuantity(meanToday)} ${item.unit}/day`
            : `No recorded ${weekdayNames[weekday]} usage; using low-stock level.`
        ),
        weekdayDetails,
        form
      );
      container.append(card);
    });
  }

  function renderUsageHistory(history, items) {
    const container = app.querySelector('.im-usage-list');
    const select = app.querySelector('.im-usage-select');
    const selected = select.value;
    select.replaceChildren();

    const allOption = document.createElement('option');
    allOption.value = 'all';
    allOption.textContent = 'All items';
    select.append(allOption);
    items.forEach((item) => {
      const option = document.createElement('option');
      option.value = item.id;
      option.textContent = item.name;
      select.append(option);
    });
    select.value = items.some((item) => item.id === selected) ? selected : 'all';

    const rows = history.filter((entry) => select.value === 'all' || entry.itemId === select.value);
    container.replaceChildren();
    if (rows.length === 0) {
      container.append(node('p', 'im-empty', 'No completed-order usage is recorded for this selection in the past 8 weeks.'));
      return;
    }

    const table = document.createElement('table');
    table.className = 'im-usage-table';
    table.innerHTML = '<thead><tr><th scope="col">Item</th><th scope="col">Date</th><th scope="col">Weekday</th><th scope="col">Used</th></tr></thead>';
    const body = document.createElement('tbody');
    rows.forEach((entry) => {
      const row = document.createElement('tr');
      const date = new Date(`${entry.usageDate}T00:00:00`);
      const dateCell = node('td', '', Number.isNaN(date.getTime()) ? entry.usageDate : date.toLocaleDateString());
      const dayCell = node('td', '', Number.isNaN(date.getTime()) ? '' : date.toLocaleDateString(undefined, { weekday: 'long' }));
      row.append(
        node('td', '', entry.itemName),
        dateCell,
        dayCell,
        node('td', '', `${formatQuantity(entry.quantity)} ${items.find((item) => item.id === entry.itemId)?.unit || ''}`)
      );
      body.append(row);
    });
    table.append(body);
    container.append(table);
  }

  function renderHistory(history, items) {
    const container = app.querySelector('.im-history-list');
    container.replaceChildren();
    if (history.length === 0) {
      container.append(node('p', 'im-empty', 'No stock adjustments have been recorded yet.'));
      return;
    }

    const units = new Map(items.map((item) => [item.id, item.unit]));
    history.forEach((entry) => {
      const row = node('article', 'im-history-row');
      const details = node('div');
      details.append(
        node('strong', '', entry.itemName),
        node('span', 'im-muted', `${HISTORY_LABELS[entry.reason] || entry.reason.replaceAll('_', ' ')} · ${entry.staffName || 'Automatic'}`)
      );
      const difference = Number(entry.change);
      const change = node(
        'strong',
        `im-history-change${difference < 0 ? ' is-negative' : ''}`,
        `${difference > 0 ? '+' : ''}${difference} ${units.get(entry.itemId) || ''}`
      );
      const date = new Date(entry.loggedAt);
      const timestamp = node('time', 'im-muted', Number.isNaN(date.getTime()) ? '' : date.toLocaleString());
      if (!Number.isNaN(date.getTime())) timestamp.dateTime = date.toISOString();
      row.append(details, change, timestamp);
      container.append(row);
    });
  }

  function renderSnapshot(snapshot, user) {
    const items = snapshot.inventory || [];
    const history = snapshot.history || [];
    const weekdayMeans = snapshot.weekdayMeans || [];
    const outOfStock = items.filter((item) => Number(item.qty) === 0).length;
    app.querySelector('.im-total').textContent = String(items.length);
    app.querySelector('.im-out-count').textContent = String(outOfStock);
    renderLowStock(items);
    renderStock(items, user, weekdayMeans, snapshot.currentWeekday);
    renderUsageHistory(snapshot.usageHistory || [], items);
    renderHistory(history, items);
  }

  // clearMessage: only when the person asks for a refresh. Automatic refreshes
  // (after a save, or when another PC changes data) keep the current message.
  async function refresh({ clearMessage = false } = {}) {
    if (!app || loading) return;
    const user = window.rims.getSessionUser();
    if (!user || user.role !== 'manager') return;
    loading = true;
    try {
      const [snapshot, staff, detail, sustainability] = await Promise.all([
        window.rims.inventoryManagerSnapshot(user.id),
        window.rims.manager('staffList'),
        window.rims.manager('stockDetail'),
        window.rims.manager('sustainability'),
      ]);
      lastSnapshot = snapshot;
      lastDetail = detail;
      renderSnapshot(lastSnapshot, user);
      renderStaff(staff || [], user);
      renderItems(detail);
      renderBatches(detail);
      renderSustainability(sustainability);
      if (clearMessage) showMessage('', false);
    } catch (error) {
      showMessage(databaseMessage(error), true);
      throw error;
    } finally {
      loading = false;
    }
  }

  function sync() {
    const user = window.rims.getSessionUser();
    if (user && user.role === 'manager' && !document.querySelector('.login-card')) {
      if (!app) createApp(user);
      if (!lastSnapshot) refresh().catch(() => {});
      if (root) root.style.display = 'none';
      return;
    }

    if (app) {
      if (unsubscribe) unsubscribe();
      unsubscribe = null;
      app.remove();
      app = null;
      lastSnapshot = null;
    }
    if (root) root.style.display = '';
  }

  new MutationObserver(sync).observe(root, { childList: true, subtree: true });
  sync();
})();
