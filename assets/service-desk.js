(function () {
        /* ---- Connection (publishable key: safe to be public; access is enforced by database rules) ---- */
        const CFG = window.SH_CONFIG || {}; const SUPABASE_URL = CFG.SUPABASE_URL || ''; const SUPABASE_KEY = CFG.SUPABASE_KEY || '';
        if (!SUPABASE_URL || !SUPABASE_KEY || SUPABASE_URL.includes('YOUR-PROJECT')) {document.getElementById('view').innerHTML = '<div class="empty">Setup needed: open config.js and paste your Supabase Project URL and publishable key.</div>'; return }
        const BUCKET = 'issue-photos';

        const $ = s => document.querySelector(s); const view = $('#view');
        const esc = v => String(v ?? '').replace(/[&<>"']/g, c => ({'&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;'}[c]));
        const fmt = iso => {if (!iso) return ''; const d = new Date(iso); return isNaN(d) ? '' : d.toLocaleString('en-IN', {dateStyle: 'medium', timeStyle: 'short'})};
        const sCls = s => 's-' + String(s || '').replace(/\s+/g, '-');
        const STATUSES = ['Open', 'In progress', 'Resolved', 'Closed'];
        const ADVICE = ['Patient', 'Clinician', 'Patient / clinician'];
        function note(m) {const n = $('#note'); if (m) {n.textContent = m; n.hidden = false} else n.hidden = true}

        if (!window.supabase) {view.innerHTML = '<div class="empty">Could not load. Check your internet connection and refresh.</div>'; return }
        const sb = window.supabase.createClient(SUPABASE_URL, SUPABASE_KEY);

        let session = null, me = null;
        let cats = [], products = [], library = [], spares = [], checks = [], tickets = [], team = [], issueHistory = null;
        let issueHistoryLoading = false, issueHistoryError = '', issueStatsCache = null;
        let loaded = false, busy = false, pending = false;
        let filter = {status: '', cat: '', q: '', deleted: false}, libFilter = {q: '', cat: ''};
        let form = null, libEdit = null, authMode = 'in', authMsg = '', recovery = false;
        const dd = {}, hist = {}, histError = {}, photoUrls = {};
        const isAdmin = () => me && me.role === 'Admin';
        const canWrite = () => me && (me.role === 'Admin' || me.role === 'Engineer');

        /* ---------- Auth ---------- */
        sb.auth.onAuthStateChange((ev, s) => {session = s; if (ev === 'PASSWORD_RECOVERY') {recovery = true} start()});
        async function start() {
          if (!session) {me = null; $('#nav').hidden = true; document.body.classList.add('out'); $('#who').innerHTML = ''; renderAuth(); return }
          const wasAuthView = !!$('#authf');
          document.body.classList.remove('out'); $('#who').innerHTML = `<div class="wname" title="${esc(session.user.email)}">${esc(session.user.email)}</div><button id="signout">Sign out</button>`;
          if (recovery) {renderRecovery(); return }
          if (wasAuthView) view.innerHTML = '<div class="empty" role="status">Signing in…</div>';
          if (!me) {
            const {data, error} = await sb.rpc('my_profile');
            if (error) {view.innerHTML = `<div class="empty">Could not check your access: ${esc(error.message)}</div>`; return }
            me = data && data[0] || null
          }
          if (!me) {$('#nav').hidden = true; document.body.classList.add('out'); view.innerHTML = `<div class="auth card"><h2>Waiting for access</h2><p>You're signed in as <b>${esc(session.user.email)}</b>, but this email isn't on the service team list yet.</p><p class="sub" style="margin:0">Ask your admin to add this email under Team, then refresh this page.</p></div>`; return }
          $('#nav').hidden = false; document.body.classList.remove('out'); $('#navteam').hidden = !isAdmin();
          $('#who').innerHTML = `<div class="avatar">${esc((me.full_name || '?').trim().charAt(0).toUpperCase())}</div><div><div class="wname" title="${esc(me.full_name)}">${esc(me.full_name)}</div><div class="wrole">${esc(me.role)}</div></div><button id="signout" title="Sign out">Sign out</button>`;
          if (wasAuthView) render();
          if (!loaded) await loadAll();
          if (wasAuthView) render(); else schedule()
        }
        function renderAuth() {
          const t = authMode;
          view.innerHTML = `<div class="auth"><div class="authbrand"><div class="authlogos"><img class="authsleep" src="SleepHealth_Logo_Color.svg" alt="SleepHealth Solutions" onerror="this.outerHTML=\'<span class=txt>SleepHealth Solutions</span>\'"></div><div class="authtag">Engineered For Each Breath</div></div><div class="card"><h1 style="font-size:26px">${t === 'up' ? 'Create your password' : t === 'reset' ? 'Reset password' : 'Sign in'}</h1>
  <p class="sub">${t === 'up' ? 'Use the work email your admin added to the team.' : t === 'reset' ? 'We will email you a link to set a new password.' : 'SleepHealth service team only.'}</p>
  <form id="authf" novalidate><label for="ae">Email</label><input id="ae" type="email" autocomplete="email" required>
  ${t !== 'reset' ? `<label for="ap" style="margin-top:10px">Password</label><input id="ap" type="password" autocomplete="${t === 'up' ? 'new-password' : 'current-password'}" minlength="8" required>` : ''}
  <button class="btn" style="margin-top:14px;width:100%;justify-content:center" type="submit">${t === 'up' ? 'Create password' : t === 'reset' ? 'Send reset link' : 'Sign in'}</button>
  ${authMsg ? `<div class="${authMsg.startsWith('✓') ? 'ok' : 'err'}">${esc(authMsg.replace('✓ ', ''))}</div>` : ''}</form>
  <div class="row" style="margin-top:14px;justify-content:space-between;font-size:14px">
  ${t !== 'in' ? '<a href="#" data-auth="in">Back to sign in</a>' : '<a href="#" data-auth="up">First time? Create password</a><a href="#" data-auth="reset">Forgot password</a>'}</div></div><p class="authfoot">Meril providing complete solutions for sleep health tech</p></div>`
        }
        function renderRecovery() {view.innerHTML = `<div class="auth card"><h2>Set a new password</h2><form id="recf" novalidate><label for="np">New password (8+ characters)</label><input id="np" type="password" autocomplete="new-password" minlength="8"><button class="btn" style="margin-top:12px" type="submit">Save password</button>${authMsg ? `<div class="err">${esc(authMsg)}</div>` : ''}</form></div>`}

        /* ---------- Data ---------- */
        const TSEL_LEGACY = '*,ticket_no,issue_code,issue_other,description,priority,route,status,root_cause,solution,spare_part,calibration_done,is_deleted,created_by,created_at,updated_at,closed_at,device_units(id,serial_no,version,install_date,warranty_till,products(id,name,category_id,product_type),customers(name,phone,city,dealer_or_doctor)),check_results(check_code,result),issue_photos(file_url,is_deleted)';
        const TSEL = TSEL_LEGACY.replace('issue_other,', 'issue_other,technician_name,technician_email,date_extracted,');
        let appFieldsAvailable = null;
        function missingAppFieldsError(error) {
          const message = error && error.message || String(error);
          return /column issues\.(technician_name|technician_email|date_extracted) does not exist/i.test(message)
            || /could not find the '(technician_name|technician_email|date_extracted)' column of 'issues' in the schema cache/i.test(message)
        }
        function catName(id) {const c = cats.find(x => x.id === id); return c ? c.name : ''}
        function norm(r) {
          const d = r.device_units || {}, p = d.products || {}, c = d.customers || {}; const ch = {}; for (const x of r.check_results || []) ch[x.check_code] = x.result;
          return {
            complaint: Object.fromEntries(complaintFields.map(([key]) => [key, r[key] || ''])), registerNo: r.register_no, id: r.ticket_no, category: catName(p.category_id), categoryId: p.category_id, product: p.name || '', productId: p.id, productType: p.product_type || 'Device', serial: d.serial_no || '', version: d.version || '', installDate: d.install_date || '', warrantyTill: d.warranty_till || '',
            customerName: c.name || '', phone: c.phone || '', city: c.city || '', dealer: c.dealer_or_doctor || '', technicianName: r.technician_name || '', technicianEmail: r.technician_email || '', dateExtracted: r.date_extracted || '', issueCode: r.issue_code || '', issueOther: r.issue_other || '', description: r.description || '', priority: r.priority, route: r.route, status: r.status,
            rootCause: r.root_cause || '', solution: r.solution || '', sparePart: r.spare_part || 'None', calibrationDone: !!r.calibration_done, deleted: !!r.is_deleted, createdBy: r.created_by, createdAt: r.created_at, updatedAt: r.updated_at, closedAt: r.closed_at, checks: ch,
            photos: (r.issue_photos || []).filter(x => !x.is_deleted).map(x => x.file_url)
          }
        }
        async function q(p) {const {data, error} = await p; if (error) throw error; return data}
        async function loadIssueHistory() {
          const columns = 'ticket_no,created_at,issue_code,issue_other,description,is_deleted,device_units!inner(product_id)';
          const pageSize = 1000;
          const first = await sb.from('issues').select(columns, {count: 'exact'}).order('created_at', {ascending: false}).order('ticket_no', {ascending: false}).range(0, pageSize - 1);
          if (first.error) throw first.error;
          const rows = first.data || [];
          while (first.count === null ? rows.length % pageSize === 0 && rows.length > 0 : rows.length < first.count) {
            const page = await q(sb.from('issues').select(columns).order('created_at', {ascending: false}).order('ticket_no', {ascending: false}).range(rows.length, rows.length + pageSize - 1));
            if (!page.length) {
              if (first.count !== null && rows.length < first.count) throw new Error('Could not read the complete ticket history for issue frequency.');
              break
            }
            rows.push(...page);
            if (first.count === null && page.length < pageSize) break
          }
          issueHistory = rows.map(r => {
            const d = r.device_units || {};
            return {id: r.ticket_no, createdAt: r.created_at || '', productId: d.product_id, issueCode: r.issue_code || '', issueOther: r.issue_other || '', description: r.description || '', deleted: !!r.is_deleted}
          });
          issueStatsCache = null
        }
        function normalizedIssueText(value) {return String(value || '').trim().toLowerCase().replace(/\s+/g, ' ')}
        function textIssueKey(value) {const text = normalizedIssueText(value); return text ? 'text:' + text : ''}
        function historyIssueKey(t) {
          if (t.issueCode) return 'code:' + String(t.issueCode).trim().toUpperCase();
          if (t.issueOther && t.issueOther.trim().toLowerCase() !== 'app / web issue') return textIssueKey(t.issueOther);
          return textIssueKey(t.description)
        }
        function formIssueKey(f) {
          if (catName(f.categoryId) === 'Apps / web') return textIssueKey(f.description);
          if (f.issueCode && f.issueCode !== '__other') return 'code:' + String(f.issueCode).trim().toUpperCase();
          return f.issueCode === '__other' ? textIssueKey(f.issueOther) : ''
        }
        function historyIssueLabel(t) {
          const item = t.issueCode && lib(t.issueCode);
          if (item) return `${item.code} · ${item.problem}`;
          if (t.issueOther && t.issueOther.trim().toLowerCase() !== 'app / web issue') return t.issueOther;
          return t.description || 'Unspecified issue'
        }
        function issueHistoryStats() {
          if (issueStatsCache) return issueStatsCache;
          const productTotals = new Map(), issuesByProduct = new Map();
          for (const t of issueHistory || []) {
            if (t.deleted || t.productId == null) continue;
            const productId = String(t.productId);
            productTotals.set(productId, (productTotals.get(productId) || 0) + 1);
            const issueKey = historyIssueKey(t);
            if (!issueKey) continue;
            const key = `${productId}\u001f${issueKey}`;
            let entry = issuesByProduct.get(key);
            if (!entry) {
              entry = {productId: t.productId, issueKey, label: historyIssueLabel(t), count: 0, ticketIds: []};
              issuesByProduct.set(key, entry)
            }
            entry.count++;
            entry.ticketIds.push(t.id)
          }
          issueStatsCache = {productTotals, issuesByProduct};
          return issueStatsCache
        }
        function syncIssueHistoryTicket(t) {
          if (!issueHistory) return;
          const index = issueHistory.findIndex(row => row.id === t.id);
          if (index >= 0) issueHistory.splice(index, 1);
          if (!t.deleted) issueHistory.unshift({id: t.id, createdAt: t.createdAt || '', productId: t.productId, issueCode: t.issueCode, issueOther: t.issueOther, description: t.description, deleted: false});
          issueStatsCache = null
        }
        function renderIssueInsight(f) {
          if (!f.productId) return '';
          if (issueHistoryLoading) return '<div class="issue-insight" role="status"><span>Checking historical issue frequency…</span></div>';
          if (issueHistoryError) return `<div class="issue-insight" role="status"><span>Historical issue frequency is unavailable: ${esc(issueHistoryError)}</span></div>`;
          if (!issueHistory) return '';
          const key = formIssueKey(f);
          if (!key) return '<div class="issue-insight"><span>Choose an issue or describe one to check its history.</span></div>';
          const stats = issueHistoryStats(), productId = String(f.productId);
          const entry = stats.issuesByProduct.get(`${productId}\u001f${key}`);
          const wasTicket = f.editId && issueHistory.some(t => t.id === f.editId && !t.deleted);
          const total = Math.max(0, (stats.productTotals.get(productId) || 0) - (wasTicket ? 1 : 0));
          const matches = entry ? entry.ticketIds.filter(id => id !== f.editId) : [];
          const percent = total ? Math.round(matches.length / total * 1000) / 10 : 0;
          const product = products.find(p => String(p.id) === productId);
          const links = matches.slice(0, 3).map(id => `<a href="#t-${esc(id)}">${esc(id)}</a>`).join(', ');
          const recurrence = matches.length
            ? `Previously reported ${matches.length} time${matches.length === 1 ? '' : 's'} for ${esc(product && product.name || 'this product')}${links ? ` · ${links}` : ''}`
            : 'No exact repeat found for this product.';
          const frequency = total
            ? `${percent}% (${matches.length} of ${total} previous product tickets)`
            : 'No previous tickets for this product yet.';
          return `<div class="issue-insight ${matches.length ? 'is-repeat' : ''}" role="status">
    <div><strong>${matches.length ? 'Recurring issue' : 'Repeat check'}</strong><span>${recurrence}</span></div>
    <div><strong>Historical frequency</strong><span>${frequency}</span></div>
    <small>Based on all non-removed historical tickets for this product; this is not a prediction. Free-text issues match after case and whitespace normalization.</small>
  </div>`
        }
        function renderCommonIssues() {
          if (issueHistoryLoading) return '<div class="card" style="margin-top:18px"><h2>Most common issues by product</h2><p class="sub" style="margin:0">Calculating historical frequencies…</p></div>';
          if (issueHistoryError) return `<div class="card" style="margin-top:18px"><h2>Most common issues by product</h2><p class="err" role="status">Could not calculate historical issue frequency: ${esc(issueHistoryError)}</p></div>`;
          if (!issueHistory) return '';
          const stats = issueHistoryStats();
          const rows = [...stats.issuesByProduct.values()].map(entry => {
            const productId = String(entry.productId), total = stats.productTotals.get(productId) || 0;
            const product = products.find(p => String(p.id) === productId);
            return {...entry, productName: product && product.name || 'Unknown product', total, percent: total ? Math.round(entry.count / total * 1000) / 10 : 0}
          }).sort((a, b) => b.count - a.count || b.percent - a.percent).slice(0, 5);
          return `<div class="card" style="margin-top:18px"><h2>Most common issues by product</h2><p class="sub" style="margin:0 0 8px">Historical share of all non-removed tickets for each product—not a prediction of future risk.</p>
    ${rows.length ? rows.map(row => `<div class="frequency-item"><div class="frequency-head"><span class="frequency-product">${esc(row.productName)}</span><span class="frequency-meta">${row.count} ticket${row.count === 1 ? '' : 's'} · ${row.percent}% of ${row.total}</span></div><div class="frequency-issue">${esc(row.label)}</div><div class="frequency-track" aria-label="${row.percent}% historical frequency"><i style="width:${Math.max(1, row.percent)}%"></i></div></div>`).join('') : '<p class="sub" style="margin:0">No historical issue data yet.</p>'}
  </div>`
        }
        async function loadAll() {
          try {
            [cats, products, library, spares, checks] = await Promise.all([
              q(sb.from('categories').select('id,name').order('id')),
              q(sb.from('products').select('id,name,category_id,product_type,is_active').order('name')),
              q(sb.from('issue_library').select('*').order('code')),
              q(sb.from('spare_parts').select('*')),
              q(sb.from('repair_checks').select('*').order('sort_order'))]);
            await loadTickets(); if (isAdmin()) await loadTeam(); loaded = true; note('');
            issueHistoryLoading = true;
            loadIssueHistory().then(() => {issueHistoryLoading = false; schedule()}).catch(e => {issueHistoryLoading = false; issueHistoryError = e.message || String(e); schedule()})
          }
          catch (e) {note('Could not load data: ' + e.message)}
        }
        async function loadTickets() {
          let rows;
          if (appFieldsAvailable === false) rows = await q(sb.from('issues').select(TSEL_LEGACY).order('updated_at', {ascending: false}).limit(2000));
          else {
            try {
              rows = await q(sb.from('issues').select(TSEL).order('updated_at', {ascending: false}).limit(2000));
              appFieldsAvailable = true
            } catch (e) {
              if (!missingAppFieldsError(e)) throw e;
              appFieldsAvailable = false;
              rows = await q(sb.from('issues').select(TSEL_LEGACY).order('updated_at', {ascending: false}).limit(2000))
            }
          }
          const imported = [];
          for (let offset = 0;; offset += 500) {
            const page = await q(sb.from('complaints').select('id,complaint_id,product_name,serial_number,customer_name,contact_phone,description,failure_mode,status,is_archived,is_draft,updated_at').order('id').range(offset, offset + 499));
            imported.push(...page.map(c => ({
              id: c.complaint_id, complaintRecordId: c.id, product: c.product_name,
              category: catName(products.find(p => p.name === c.product_name || p.name.includes(c.product_name))?.category_id),
              serial: c.serial_number, customerName: c.customer_name, phone: c.contact_phone,
              issueOther: c.failure_mode || c.description || (c.is_draft ? 'Incomplete issue' : ''),
              status: c.status, deleted: c.is_archived, updatedAt: c.updated_at
            })));
            if (page.length < 500) break;
          }
          tickets = [...rows.map(norm), ...imported].sort((a,b) => String(b.updatedAt).localeCompare(String(a.updatedAt)))
        }
        async function loadTeam() {team = await q(sb.from('app_users').select('id,full_name,email,role,is_active,auth_user_id').order('full_name'))}
        async function refreshTicket(id) {
          const fields = appFieldsAvailable === false ? TSEL_LEGACY : TSEL;
          const rows = await q(sb.from('issues').select(fields).eq('ticket_no', id)); const t = rows[0] && norm(rows[0]);
          const i = tickets.findIndex(x => x.id === id); if (t) {if (i >= 0) tickets[i] = t; else tickets.unshift(t); syncIssueHistoryTicket(t)} delete hist[id]; delete histError[id]; return t
        }
        async function loadHist(id) {
          if (hist[id] || histError[id]) return; hist[id] = 'loading';
          const actorFields = isAdmin() ? 'app_users(full_name,email)' : 'app_users(full_name)';
          try {hist[id] = await q(sb.from('issue_updates').select(`id,user_id,at,old_status,new_status,note,${actorFields}`).eq('ticket_no', id).order('at')); delete histError[id]}
          catch (e) {hist[id] = []; histError[id] = e.message || String(e)}
          schedule()
        }
        async function loadPhotos(t) {
          const paths = t.photos.filter(p => !p.startsWith('artifact-asset/') && !(p in photoUrls)); if (!paths.length) return;
          for (const p of paths) photoUrls[p] = '';
          const {data} = await sb.storage.from(BUCKET).createSignedUrls(paths, 3600); for (const x of data || []) if (x.signedUrl) photoUrls[x.path] = x.signedUrl; schedule()
        }
        setInterval(async () => {if (document.visibilityState === 'visible' && me && loaded && !busy) {try {await loadTickets(); schedule()} catch (e) { } } }, 60000);

        /* ---------- Routing / render ---------- */
        function route() {
          const h = location.hash.slice(1); if (/^complaint-(?:edit-)?\d+$/.test(h)) return {name:'imported',id:h}; if (h.startsWith('t-')) return {name: 'ticket', id: h.slice(2)}; if (h.startsWith('edit-')) return {name: 'new', id: h.slice(5)};
          if (['new', 'library', 'products', 'team'].includes(h)) return {name: h}; return {name: 'tickets'}
        }
        function schedule() {const a = document.activeElement; if (a && view.contains(a) && /INPUT|TEXTAREA|SELECT/.test(a.tagName)) {pending = true; return } render()}
        document.addEventListener('focusout', () => setTimeout(() => {if (!pending) return; const a = document.activeElement; if (!(a && view.contains(a) && /INPUT|TEXTAREA|SELECT/.test(a.tagName))) {pending = false; render()} }, 150));
        function render() {
          pending = false; if (!me) return; const r = route();
          for (const a of document.querySelectorAll('#nav a')) a.classList.toggle('on', a.dataset.r === (['ticket','imported'].includes(r.name) ? 'tickets' : r.name));
          if (!loaded) {view.innerHTML = '<p class="sub">Loading tickets…</p>'; return }
          const imported = r.name === 'ticket' && tickets.find(t => t.id === r.id && t.complaintRecordId);
          if (r.name === 'imported' || imported) {
            if (!window.CCR) { view.textContent = 'Ticket details could not load'; return }
            const hash = location.hash.slice(1);
            if (view.querySelector('.ccr')?.dataset.route === hash) return;
            window.CCR.show({sb,view,canWrite,isAdmin,loadTickets}, imported ? 'complaint-' + imported.complaintRecordId : r.id);
            return
          }
          if (r.name === 'new') return renderForm(r.id); if (r.name === 'ticket') return renderTicket(r.id); if (r.name === 'library') return renderLibrary();
          if (r.name === 'products') return renderProducts(); if (r.name === 'team' && isAdmin()) return renderTeam(); return renderList()
        }
        const lib = c => library.find(l => l.code === c);
        const libFor = catId => library.filter(l => l.category_id === catId && l.is_active);
        const issueTitle = t => {const l = lib(t.issueCode); return l ? l.problem : (t.issueOther || 'Other issue')};

        function renderList() {
          const live = tickets.filter(t => !t.deleted); const count = s => live.filter(t => t.status === s).length;
          let rows = filter.deleted ? tickets.filter(t => t.deleted) : live;
          if (filter.status) rows = rows.filter(t => t.status === filter.status); if (filter.cat) rows = rows.filter(t => t.category === filter.cat);
          if (filter.q) {const s = filter.q.toLowerCase(); rows = rows.filter(t => [t.id, t.productType === 'App' ? t.version : t.serial, t.customerName, t.phone, t.product, issueTitle(t)].join(' ').toLowerCase().includes(s))}
          view.innerHTML = `<div class="row" style="justify-content:space-between"><div><h1>Service tickets</h1><p class="sub" style="margin:0">${live.length} active ticket${live.length === 1 ? '' : 's'}</p></div>
  <div class="row"><button class="btn alt" data-act="csv">Download CSV</button>${canWrite() ? '<a class="btn" href="#new">+ New issue</a>' : ''}</div></div>
  ${appFieldsAvailable === false ? '<div class="err" role="status" style="margin:12px 0">Database upgrade required for Apps / web technician fields. Existing tickets are available, but Apps / web tickets cannot be saved until database_app_ticket_fields_upgrade.sql is applied.</div>' : ''}
  <div class="stats">${[...new Set([...STATUSES, ...live.map(t => t.status)])].map(s => `<button class="stat ${filter.status === s ? 'on' : ''}" data-act="fstatus" data-v="${s}"><div class="n">${count(s)}</div><span class="pill ${sCls(s)}">${s}</span></button>`).join('')}</div>
  <div class="row" style="margin-bottom:14px"><input id="fq" placeholder="Search ticket, app version / serial, customer or phone" value="${esc(filter.q)}" style="flex:2 1 260px">
  <select id="fcat" style="flex:1 1 160px"><option value="">All categories</option>${cats.map(c => `<option ${filter.cat === c.name ? 'selected' : ''}>${esc(c.name)}</option>`).join('')}</select>
  ${isAdmin() ? `<label style="display:flex;gap:6px;align-items:center;margin:0;font-weight:400"><input type="checkbox" id="fdel" style="width:auto;min-height:0" ${filter.deleted ? 'checked' : ''}> Removed tickets</label>` : ''}</div>
  ${rows.length ? `<div class="scroll ticket-table"><table class="stack"><thead><tr><th>Ticket</th><th>Issue</th><th>Product</th><th>Serial / app version</th><th>Status</th><th>Updated</th></tr></thead><tbody>
  ${rows.map(t => `<tr class="click" data-act="open" data-id="${esc(t.id)}"><td class="mono"><a href="#t-${esc(t.id)}">${esc(t.id)}</a></td><td>${esc(issueTitle(t))}</td><td>${esc(t.product)}<div class="sub" style="margin:0;font-size:13px">${esc(t.category)}</div></td><td class="mono">${esc(t.productType === 'App' ? t.version || '—' : t.serial)}</td><td><span class="pill ${sCls(t.status)}">${esc(t.status)}</span></td><td class="mono">${esc(fmt(t.updatedAt))}</td></tr>`).join('')}
  </tbody></table></div><div class="ticket-cards">${rows.map(t => `<a class="ticket-card" href="#t-${esc(t.id)}" aria-label="Open ticket ${esc(t.id)}">
    <div class="ticket-card-head"><span class="ticket-card-id mono">${esc(t.id)}</span><span class="pill ${sCls(t.status)}">${esc(t.status)}</span></div>
    <div class="ticket-card-issue">${esc(issueTitle(t))}</div>
    <div class="ticket-card-product"><span>${esc(t.product)}</span><span class="ticket-card-category">${esc(t.category)}</span></div>
    <div class="ticket-card-meta"><span>${esc(t.productType === 'App' ? t.version ? 'Version ' + t.version : 'App ticket' : t.serial ? 'Serial ' + t.serial : 'No serial')}</span><time>${esc(fmt(t.updatedAt))}</time></div>
  </a>`).join('')}</div>`: `<div class="empty">${tickets.length ? 'No tickets match these filters.' : 'No tickets yet.'}</div>`}
  ${renderCommonIssues()}`
        }

        const complaintFields = [
          ["model_no", "Model No.", "text"],
          ["batch_lot_no", "Batch/Lot No.", "text"],
          ["contact_email", "Contact email", "email"],
          ["complaint_source", "Complaint source", ["Customer", "Sales", "Hospital", "Distributor"]],
          ["complaint_category", "Complaint category", ["Technical", "Mechanical", "Electrical", "Software", "Packaging", "Pressure Control", "Other"]],
          ["date_received", "Date of complaint", "date"],
          ["date_occurred", "Date of occurrence", "date"],
          ["severity", "Severity", ["To be assessed", "Critical", "Major", "Minor"]],
          ["failure_mode", "Failure mode", "textarea"],
          ["investigation", "Investigation", "textarea"],
          ["root_cause", "Root cause", "textarea"],
          ["solution", "Corrective action", "textarea"],
          ["preventive_action", "Preventive action", "textarea"],
          ["history_notes", "Complaint history register", "textarea"],
          ["target_closure_date", "Target closure date", "date"],
          ["authorised_person", "Authorised person", "text"],
        ];
        function complaintInputs(values, sharedFailureMode) {
          const visibleFields = sharedFailureMode ? complaintFields.filter(([key]) => key !== 'failure_mode') : complaintFields;
          return visibleFields.map(([key, label, type]) => {
            const value = values[key] || '';
            let control;
            if (Array.isArray(type)) {
              const options = type.map(option => `<option ${option === value ? 'selected' : ''}>${esc(option)}</option>`);
              control = `<select name="${key}"><option value="">Choose…</option>${options.join('')}</select>`;
            } else if (type === 'textarea') {
              control = `<textarea name="${key}">${esc(value)}</textarea>`;
            } else {
              control = `<input name="${key}" type="${type}" value="${esc(value)}">`;
            }
            return `<label>${esc(label)}${control}</label>`;
          }).join('');
        }
        function blankForm() {return {date_received: new Intl.DateTimeFormat("sv-SE", {timeZone:"Asia/Kolkata"}).format(new Date()), editId: null, categoryId: 2, productId: '', serial: '', technicianName: '', technicianEmail: '', dateExtracted: '', installDate: '', warrantyTill: '', version: '', issueCode: '', issueOther: '', description: '', priority: 'Normal', files: [], err: {}}}
        function appDeviceKey() {return 'APP-' + Date.now().toString(36).toUpperCase() + '-' + Math.random().toString(36).slice(2, 10).toUpperCase()}
        function renderForm(editId) {
          if (!canWrite()) {view.innerHTML = '<h1>New issue</h1><div class="empty">Your role can view tickets but not add them.</div>'; return }
          if (!form || form.editId !== (editId || null)) {
            form = blankForm(); if (editId) {
              const t = tickets.find(x => x.id === editId); if (!t) {view.innerHTML = '<p class="sub">Ticket not found.</p>'; return }
              Object.assign(form, t.complaint, {separateFailureMode: Boolean(t.issueOther && t.complaint.failure_mode && t.issueOther !== t.complaint.failure_mode), editId, updatedAt: t.updatedAt, categoryId: t.categoryId, productId: String(t.productId), serial: t.serial, technicianName: t.technicianName, technicianEmail: t.technicianEmail, dateExtracted: t.dateExtracted, installDate: t.installDate, warrantyTill: t.warrantyTill, version: t.version, issueCode: t.issueCode || (t.issueOther ? '__other' : ''), issueOther: t.issueOther, description: t.description, priority: t.priority})
            }
          }
          const f = form, e = f.err; const prods = products.filter(p => p.category_id === f.categoryId && p.is_active); const libs = libFor(f.categoryId); const L = lib(f.issueCode); const isApp = catName(f.categoryId) === 'Apps / web';
          const sharedFailureMode = !isApp && f.issueCode === '__other' && !f.separateFailureMode;
          view.innerHTML = `<h1>${f.editId ? 'Edit ' + esc(f.editId) : 'Log a new issue'}</h1><p class="sub">Fields marked * are required.</p><form id="tform" novalidate>
  <div class="card"><h2>${isApp ? 'Application' : 'Device'}</h2><div class="grid2">
   <div><label class="req">Category</label><select name="categoryId">${cats.map(c => `<option value="${c.id}" ${f.categoryId === c.id ? 'selected' : ''}>${esc(c.name)}</option>`).join('')}</select></div>
   <div><label class="req">${isApp ? 'App / website' : 'Product name'}</label><select name="productId"><option value="">Choose…</option>${prods.map(p => `<option value="${p.id}" ${String(f.productId) === String(p.id) ? 'selected' : ''}>${esc(p.name)}</option>`).join('')}</select>${prods.length ? '' : '<div class="err">No products in this category yet.</div>'}</div>
   ${isApp ? `<div><label>App version</label><input name="version" value="${esc(f.version)}" placeholder="e.g. 2.4.1"></div>` : `<div><label class="req">Serial no.</label><input name="serial" value="${esc(f.serial)}" autocomplete="off"></div>
   <div><label>Firmware / app version</label><input name="version" value="${esc(f.version)}"></div>
   <div><label>Install date</label><input type="date" name="installDate" value="${esc(f.installDate)}"></div>
   <div><label>Warranty till</label><input type="date" name="warrantyTill" value="${esc(f.warrantyTill)}"></div>`}</div></div>
  ${isApp && appFieldsAvailable === false ? '<div class="err" role="status">Database upgrade required before Apps / web tickets can be saved. Run database_app_ticket_fields_upgrade.sql, then reload.</div>' : ''}
  ${isApp ? `<div class="card"><h2>Technician / extraction details</h2><div class="grid2">
   <div><label>Technician name</label><input name="technicianName" value="${esc(f.technicianName)}" autocomplete="name"></div>
   <div><label>Technician email ID</label><input type="email" name="technicianEmail" value="${esc(f.technicianEmail)}" autocomplete="email" inputmode="email"></div>
   <div><label>Date extracted</label><input type="date" name="dateExtracted" value="${esc(f.dateExtracted)}"></div>
  </div></div>` : ''}
  <div class="card"><h2>Issue</h2>
   ${isApp ? '<p class="sub" style="margin-top:0">Describe what happened in the app or website. Include any error message.</p>' : `<label class="req">Issue from library</label>
   <select name="issueCode"><option value="">Choose…</option>${libs.map(l => `<option value="${esc(l.code)}" ${f.issueCode === l.code ? 'selected' : ''}>${esc(l.code)} · ${esc(l.problem)}</option>`).join('')}<option value="__other" ${f.issueCode === '__other' ? 'selected' : ''}>Other (not in library)</option></select>
   ${L ? `<div class="hint"><b>Likely cause:</b> ${esc(L.cause)}<br><b>Manual fix:</b> ${esc(L.solution)}<br><b>Handled by:</b> ${esc(L.handled_by)}</div>` : ''}
   ${f.issueCode === '__other' ? `<div style="margin-top:10px"><label class="req">${sharedFailureMode ? 'Failure mode / issue type' : 'Issue type'}</label><input name="issueOther" value="${esc(sharedFailureMode ? f.failure_mode || f.issueOther : f.issueOther)}"></div>` : ''}`}
   <div style="margin-top:12px"><label class="req">${isApp ? 'Describe the app / website issue' : 'Complaint description (what the customer reported)'}</label><textarea name="description" placeholder="${isApp ? 'What were you trying to do? What happened?' : ''}">${esc(f.description)}</textarea></div>
   ${renderIssueInsight(f)}
   <div class="grid2" style="margin-top:12px">${complaintInputs(f, sharedFailureMode)}</div>
   <div class="grid2" style="margin-top:12px"><div><label>Priority</label><select name="priority">${['Low', 'Normal', 'High', 'Urgent'].map(p => `<option ${f.priority === p ? 'selected' : ''}>${p}</option>`).join('')}</select></div></div>
   <div style="margin-top:12px"><label>Add photos</label><input type="file" id="files" accept="image/*" multiple><div class="sub" style="font-size:13px;margin:4px 0 0">${isApp ? 'App screenshots or website error messages.' : "Device, screen, mask or tubing. Avoid the patient's face."}</div>
   <div class="photos" style="margin-top:8px">${f.files.map((x, i) => `<img src="${x.url}" alt="New photo ${i + 1}">`).join('')}</div></div></div>

  ${e.save ? `<div class="err" style="margin-bottom:10px">${esc(e.save)}</div>` : ''}
  <div class="row"><button class="btn" type="submit" ${busy || isApp && appFieldsAvailable === false ? 'disabled' : ''}>${busy ? 'Saving…' : f.editId ? 'Save changes' : 'Create ticket'}</button><a class="btn alt" href="${f.editId ? '#t-' + esc(f.editId) : '#tickets'}" data-act="cancelform">Cancel</a></div></form>`
        }
        function shrink(file) {
          return new Promise(res => {
            const img = new Image(); const u = URL.createObjectURL(file);
            img.onload = () => {const k = Math.min(1, 1600 / Math.max(img.width, img.height)); const c = document.createElement('canvas'); c.width = Math.round(img.width * k); c.height = Math.round(img.height * k); c.getContext('2d').drawImage(img, 0, 0, c.width, c.height); URL.revokeObjectURL(u); c.toBlob(b => res(b || file), 'image/jpeg', .85)};
            img.onerror = () => {URL.revokeObjectURL(u); res(file)}; img.src = u
          })
        }
        async function uploadPhotos(ticket, files) {
          for (const x of files) {
            const b = await shrink(x.file); const path = `${ticket}/${Date.now()}-${Math.random().toString(36).slice(2, 8)}.jpg`;
            const up = await sb.storage.from(BUCKET).upload(path, b, {contentType: 'image/jpeg'}); if (up.error) throw up.error;
            const ins = await sb.from('issue_photos').insert({ticket_no: ticket, file_url: path}); if (ins.error) throw ins.error; URL.revokeObjectURL(x.url)
          }
        }
        async function saveForm() {
          const f = form, isApp = catName(f.categoryId) === 'Apps / web'; if (isApp && !f.serial) f.serial = appDeviceKey(); f.err = {};
          if (!isApp && f.issueCode === '__other' && !f.separateFailureMode) {
            f.issueOther = f.failure_mode || f.issueOther;
            f.failure_mode = f.issueOther;
          }
          if (isApp && appFieldsAvailable === false) {f.err.save = 'Database upgrade required before Apps / web tickets can be saved. Run database_app_ticket_fields_upgrade.sql, then reload.'; render(); return}
          if (isApp && f.technicianEmail && !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(f.technicianEmail.trim())) {f.err.save = 'Enter a valid technician email address.'; render(); return}
          if (f.contact_email && !document.querySelector('#tform [name="contact_email"]').validity.valid) {f.err.save = 'Enter a valid contact email.'; render(); return}
          busy = true; render();
          try {
            const no = await q(sb.rpc('save_complaint_ticket', {
              complaint: Object.fromEntries(complaintFields.map(([key]) => [key, f[key] || null])),
              j: {
                ticket_no: f.editId, expected_updated_at: f.updatedAt, product_id: f.productId, serial: f.serial,
                version: f.version, install_date: isApp ? '' : f.installDate, warranty_till: isApp ? '' : f.warrantyTill, issue_code: isApp ? '' : f.issueCode === '__other' ? '' : f.issueCode, issue_other: isApp ? 'App / web issue' : f.issueCode === '__other' ? f.issueOther : '',
                technician_name: isApp ? f.technicianName : '', technician_email: isApp ? f.technicianEmail : '', date_extracted: isApp ? f.dateExtracted : '',
                description: f.description, priority: f.priority
              }
            }));
            // The ticket is committed even if a later photo upload fails.
            let uploadError;
            try { if (f.files.length) await uploadPhotos(no, f.files) } catch (error) { uploadError = error }
            delete dd[no]; form = null; busy = false;
            try { await refreshTicket(no) } catch (error) { note('Ticket ' + no + ' saved. Reload to view it.'); location.hash = '#tickets'; return }
            if (uploadError) note('Ticket ' + no + ' saved. Check its photos before retrying an upload.');
            location.hash = '#t-' + no
          }
          catch (e) {busy = false; f.err.save = e.message || 'Could not save.'; render()}
        }

        function draft(t) {if (!dd[t.id]) dd[t.id] = {rootCause: t.rootCause, solution: t.solution, sparePart: t.sparePart, calibrationDone: t.calibrationDone, note: '', err: '', files: []}; return dd[t.id]}
        const needsChecks = t => t.route === 'repair' && checks.some(c => c.category_id === t.categoryId);
        const calParts = () => spares.filter(s => s.needs_calibration_after).map(s => s.name);
        function actorHtml(h) {
          const u = h && h.app_users, name = u && u.full_name || 'System', email = isAdmin() && u && u.email;
          return `${esc(name)}${email ? ` · <a href="mailto:${esc(email)}">${esc(email)}</a>` : ''}`
        }
        function emailHtml(email) {
          return isAdmin() && email ? ` · <a href="mailto:${esc(email)}">${esc(email)}</a>` : ''
        }
        function renderTicket(id) {
          const t = tickets.find(x => x.id === id); if (!t) {view.innerHTML = `<h1>Ticket not found</h1><p class="sub"><a href="#tickets">Back to tickets</a></p>`; return }
          const d = draft(t), L = lib(t.issueCode); loadHist(id); loadPhotos(t); const H = Array.isArray(hist[id]) ? hist[id] : null;
          const creatorEvent = H && H.find(h => h.note === 'Ticket created');
          const creator = team.find(u => String(u.id) === String(t.createdBy)) || (creatorEvent && creatorEvent.app_users);
          const createdBy = creator && creator.full_name || 'Not recorded';
          const creatorEmail = creator && creator.email || '';
          const finishEvent = H && H.slice().reverse().find(h => h.new_status === 'Resolved' || h.new_status === 'Closed');
          const latestEvent = H && H.length ? H[H.length - 1] : null;
          const appTicket = t.productType === 'App';
          const infoRows = appTicket
            ? [['Category', t.category], ['Product', t.product], ['App version', t.version], ['Technician name', t.technicianName], ['Technician email ID', t.technicianEmail], ['Date extracted', t.dateExtracted], ['Customer', t.customerName], ['Phone', t.phone], ['City', t.city], ['Dealer / doctor', t.dealer]]
            : [['Category', t.category], ['Product', t.product], ['Serial no.', t.serial], ['Version', t.version], ['Install date', t.installDate], ['Warranty till', t.warrantyTill], ['Customer', t.customerName], ['Phone', t.phone], ['City', t.city], ['Dealer / doctor', t.dealer]];
          const hasWorkflow = canWrite() && !t.deleted;
          const shownInActions = new Set();
          if (hasWorkflow && t.status !== 'Open') {
            shownInActions.add('root_cause');
            shownInActions.add('solution');
          } else if (!t.deleted && (!hasWorkflow || t.route === 'advice')) {
            shownInActions.add('solution');
          }
          if (t.complaint.failure_mode === issueTitle(t)) shownInActions.add('failure_mode');
          infoRows.push(['Register Sr No.', t.registerNo], ...complaintFields.filter(([key]) => !shownInActions.has(key)).map(([key, label]) => [label, t.complaint[key]]));
          if (t.closedAt && !(hasWorkflow && t.status === 'Closed')) infoRows.push(['Actual closure date', fmt(t.closedAt)]);
          view.innerHTML = `<p style="margin:0 0 6px"><a href="#tickets">← All tickets</a></p>
  <div class="row" style="justify-content:space-between"><div><h1 class="mono">${esc(t.id)}</h1><div class="row"><span class="pill ${sCls(t.status)}">${esc(t.status)}</span><span class="pill p-${t.route}">${t.route === 'advice' ? 'Patient / doctor advice' : 'Repair'}</span>${t.deleted ? '<span class="pill s-Closed">Removed</span>' : ''}<span class="sub" style="margin:0;font-size:14px">${esc(t.priority)} priority · opened ${esc(fmt(t.createdAt))}</span></div></div>
  ${canWrite() && !t.deleted ? `<a class="btn alt" href="#edit-${esc(t.id)}">Edit details</a>` : ''}</div>
  <div class="detail" style="margin-top:18px"><div>
   <div class="card"><h2>${esc(issueTitle(t))}</h2>${L ? `<div class="hint"><b>${esc(L.code)}</b> · Likely cause: ${esc(L.cause)}<br><b>Manual fix:</b> ${esc(L.solution)}<br><span class="sub" style="font-size:13px">Handled by ${esc(L.handled_by)}${L.manual_ref ? ' · ' + esc(L.manual_ref) : ''}</span></div>` : ''}
    <h3 style="margin-top:14px">Customer report</h3><p style="margin:0;white-space:pre-wrap">${esc(t.description)}</p>
    <h3 style="margin-top:14px">Photos</h3><div class="photos">${t.photos.map(p => p.startsWith('artifact-asset/') ? '<span class="sub" style="font-size:13px">1 photo kept in the old app</span>' : photoUrls[p] ? `<a href="${esc(photoUrls[p])}" target="_blank" rel="noopener"><img src="${esc(photoUrls[p])}" alt="Issue photo"></a>` : '<span class="sub" style="font-size:13px">Loading…</span>').join('') || '<span class="sub" style="font-size:14px">No photos.</span>'}</div>
    ${canWrite() && !t.deleted ? `<div style="margin-top:10px"><input type="file" id="tfiles" data-id="${esc(t.id)}" accept="image/*" multiple aria-label="Add photos"></div>` : ''}</div>
   <div class="card"><h2>${appTicket ? 'Customer and app' : 'Customer and device'}</h2><table><tbody>${infoRows.filter(r => r[1]).map(r => `<tr><th style="width:40%">${r[0]}</th><td>${esc(r[1])}</td></tr>`).join('')}</tbody></table></div>
  </div><div>
   ${isAdmin() ? `<div class="card"><h2>Audit summary</h2><p><b>Created by:</b> ${esc(createdBy)}${emailHtml(creatorEmail)}</p><p class="when">Created ${esc(fmt(t.createdAt))}</p>${finishEvent ? `<p><b>Last finished by:</b> ${actorHtml(finishEvent)}</p><p class="when">${esc(finishEvent.new_status)} · ${esc(fmt(finishEvent.at))}</p>` : ''}${latestEvent ? `<p><b>Latest action:</b> ${esc(latestEvent.note || (latestEvent.new_status ? 'Status changed' : 'Ticket updated'))}</p><p class="when">${actorHtml(latestEvent)} · ${esc(fmt(latestEvent.at))}</p>` : ''}</div>` : ''}
   ${actionsHtml(t, d)}
   <div class="card"><h2>${isAdmin() ? 'Audit trail' : 'History'}</h2>${histError[id] ? `<div class="err">Could not load ticket history: ${esc(histError[id])}</div>` : H ? H.length ? `<ul class="hist">${[...H].reverse().map(h => `<li>${h.new_status ? `<span class="pill ${sCls(h.new_status)}">${esc(h.new_status)}</span> ` : ''}${esc(h.note || '')}<div class="when">${actorHtml(h)} · ${esc(fmt(h.at))}</div></li>`).join('')}</ul>` : '<p class="sub">No activity recorded yet.</p>' : '<p class="sub">Loading…</p>'}
   ${canWrite() && !t.deleted ? `<div style="margin-top:10px"><label for="dnote">Add a note</label><textarea id="dnote" data-f="note">${esc(d.note)}</textarea><button class="btn alt sm" style="margin-top:8px" data-act="note" data-id="${esc(t.id)}">Add note</button></div>` : ''}</div>
   ${isAdmin() ? `<div class="card">${t.deleted ? `<button class="btn alt" data-act="restore" data-id="${esc(t.id)}">Restore ticket</button>` : `<button class="btn warn" data-act="remove" data-id="${esc(t.id)}">Remove ticket</button><div class="sub" style="font-size:13px;margin:6px 0 0">Removed tickets are hidden, never erased.</div>`}</div>` : ''}
  </div></div>`}
        function actionsHtml(t, d) {
          const id = esc(t.id); const err = d.err ? `<div class="err">${esc(d.err)}</div>` : '';
          if (t.deleted) return '<div class="card"><h2>Removed</h2><p class="sub" style="margin:0">This ticket is hidden from the list.</p></div>';
          if (!canWrite()) return t.solution ? `<div class="card"><h2>Corrective action</h2><p>${esc(t.solution)}</p></div>` : '';
          if (t.status === 'Open') return `<div class="card"><h2>Next step</h2><label>Route</label><select data-act="route" data-id="${id}"><option value="repair" ${t.route !== 'advice' ? 'selected' : ''}>Repair (device fault)</option><option value="advice" ${t.route === 'advice' ? 'selected' : ''}>Patient / doctor advice (no repair)</option></select>
    ${t.route === 'advice' ? `<div style="margin-top:12px"><label class="req" for="dsol">Advice given</label><textarea id="dsol" data-f="solution">${esc(d.solution)}</textarea>${err}<button class="btn" style="margin-top:10px" data-act="advice" data-id="${id}">Close with advice</button></div>` : `<button class="btn" style="margin-top:12px" data-act="start" data-id="${id}">Start repair</button>`}</div>`;
          if (t.status === 'In progress') {
            const needCal = calParts().includes(d.sparePart); const cs = checks.filter(c => c.category_id === t.categoryId);
            return `<div class="card"><h2>Repair</h2><label for="dsp">Spare part used</label><select id="dsp" data-f="sparePart">${spares.map(s => `<option ${d.sparePart === s.name ? 'selected' : ''}>${esc(s.name)}</option>`).join('')}</select>
    ${needCal ? `<div class="hint">Pressure calibration is required after replacing the ${esc(d.sparePart.toLowerCase())}.</div>` : ''}
    <label style="display:flex;gap:8px;align-items:center;margin-top:10px;font-weight:400"><input type="checkbox" data-f="calibrationDone" style="width:auto;min-height:0" ${d.calibrationDone ? 'checked' : ''}> Pressure calibrated</label>
    <div style="margin-top:10px"><label class="req" for="drc">Root cause</label><textarea id="drc" data-f="rootCause">${esc(d.rootCause)}</textarea></div>
    <div style="margin-top:10px"><label class="req" for="dsol">Solution (what fixed it)</label><textarea id="dsol" data-f="solution">${esc(d.solution)}</textarea></div>
    ${needsChecks(t) ? `<h3 style="margin-top:14px">Post-repair checks</h3>${cs.map(c => `<div class="check"><div><b>${esc(c.name)}</b>${c.is_optional ? ' <span class="sub" style="font-size:12px">optional</span>' : ''}<div class="c">${esc(c.criteria)} · ${esc(c.manual_ref || '')}</div></div><div class="seg"><button class="pass ${t.checks[c.code] === 'pass' ? 'on' : ''}" data-act="chk" data-id="${id}" data-c="${esc(c.code)}" data-v="pass">Pass</button><button class="fail ${t.checks[c.code] === 'fail' ? 'on' : ''}" data-act="chk" data-id="${id}" data-c="${esc(c.code)}" data-v="fail">Fail</button></div></div>`).join('')}` : '<p class="sub" style="font-size:14px;margin:12px 0 0">No post-repair checklist for this category yet.</p>'}
    ${err}<div class="row" style="margin-top:12px"><button class="btn alt" data-act="saveprog" data-id="${id}">Save progress</button><button class="btn" data-act="resolve" data-id="${id}">Mark resolved</button></div></div>`
          }
          const sum = `${t.sparePart && t.sparePart !== 'None' ? `<p style="margin:0 0 6px"><b>Spare part:</b> ${esc(t.sparePart)}${t.calibrationDone ? ' · pressure calibrated' : ''}</p>` : ''}${t.rootCause ? `<p style="margin:0 0 6px"><b>Root cause:</b> ${esc(t.rootCause)}</p>` : ''}<p style="margin:0 0 6px"><b>${t.route === 'advice' ? 'Advice given' : 'Solution'}:</b> ${esc(t.solution)}</p>`;
          if (t.status === 'Resolved') return `<div class="card"><h2>Resolved</h2>${sum}<div class="row" style="margin-top:10px"><button class="btn" data-act="close" data-id="${id}">Close: customer confirmed</button><button class="btn alt" data-act="back" data-id="${id}">Back to repair</button></div></div>`;
          return `<div class="card"><h2>Closed</h2>${sum}<p class="sub" style="font-size:14px">Closed ${esc(fmt(t.closedAt))}</p><label for="dre">Problem came back? Reason</label><textarea id="dre" data-f="note">${esc(d.note)}</textarea>${err}<button class="btn alt" style="margin-top:8px" data-act="reopen" data-id="${id}">Reopen ticket</button></div>`
        }
        async function upd(id, data) {busy = true; try {await q(sb.from('issues').update(data).eq('ticket_no', id)); await refreshTicket(id); note('')} catch (e) {note('Could not save: ' + e.message)} busy = false; render()}

        function renderLibrary() {
          let rows = library.slice(); if (libFilter.cat) rows = rows.filter(l => catName(l.category_id) === libFilter.cat);
          if (libFilter.q) {const s = libFilter.q.toLowerCase(); rows = rows.filter(l => [l.code, l.problem, l.cause, l.solution].join(' ').toLowerCase().includes(s))} const E = libEdit;
          view.innerHTML = `<div class="row" style="justify-content:space-between"><div><h1>Issue library</h1><p class="sub" style="margin:0">${library.length} known issues. These fill the issue list on new tickets.</p></div>${isAdmin() && !E ? '<button class="btn" data-act="libnew">+ Add issue</button>' : ''}</div>
  ${E ? `<form id="lform" class="card" style="margin-top:14px" novalidate><h2>${E.isNew ? 'Add issue' : 'Edit ' + esc(E.code)}</h2><div class="grid2">
   <div><label class="req">Code</label><input name="code" value="${esc(E.code)}" ${E.isNew ? '' : 'readonly'} placeholder="e.g. COPD-01"></div>
   <div><label class="req">Category</label><select name="category_id">${cats.map(c => `<option value="${c.id}" ${E.category_id === c.id ? 'selected' : ''}>${esc(c.name)}</option>`).join('')}</select></div>
   <div><label class="req">Problem (symptom)</label><input name="problem" value="${esc(E.problem)}"></div><div><label>Possible cause</label><input name="cause" value="${esc(E.cause)}"></div>
   <div><label>Solution</label><input name="solution" value="${esc(E.solution)}"></div>
   <div><label>Handled by</label><select name="handled_by">${['Patient', 'Patient / clinician', 'Clinician', 'Service center', 'Service engineer'].map(c => `<option ${E.handled_by === c ? 'selected' : ''}>${c}</option>`).join('')}</select></div>
   <div><label>Spare part</label><input name="spare_part" value="${esc(E.spare_part)}"></div><div><label>Manual ref</label><input name="manual_ref" value="${esc(E.manual_ref)}"></div></div>
   ${E.err ? `<div class="err">${esc(E.err)}</div>` : ''}<div class="row" style="margin-top:12px"><button class="btn" type="submit">Save issue</button><button type="button" class="btn alt" data-act="libcancel">Cancel</button></div></form>` : ''}
  <div class="row" style="margin:14px 0"><input id="lq" placeholder="Search issues" value="${esc(libFilter.q)}" style="flex:2 1 240px"><select id="lcat" style="flex:1 1 160px"><option value="">All categories</option>${cats.map(c => `<option ${libFilter.cat === c.name ? 'selected' : ''}>${esc(c.name)}</option>`).join('')}</select></div>
  ${rows.length ? `<div class="scroll"><table class="stack"><thead><tr><th>Code</th><th>Problem</th><th>Cause</th><th>Solution</th><th>Handled by</th>${isAdmin() ? '<th></th>' : ''}</tr></thead><tbody>
  ${rows.map(l => `<tr><td class="mono">${esc(l.code)}</td><td>${esc(l.problem)}</td><td>${esc(l.cause)}</td><td>${esc(l.solution)}</td><td>${esc(l.handled_by)}</td>${isAdmin() ? `<td><button class="btn alt sm" data-act="libedit" data-code="${esc(l.code)}">Edit</button></td>` : ''}</tr>`).join('')}</tbody></table></div>` : '<div class="empty">No issues here yet.</div>'}`
        }

        let prodErr = '';
        function renderProducts() {
          view.innerHTML = `<h1>Products</h1><p class="sub">The products each category offers on new tickets.</p>
  ${isAdmin() ? `<form id="pform" class="card row" novalidate><select name="category_id" style="flex:1 1 150px">${cats.map(c => `<option value="${c.id}">${esc(c.name)}</option>`).join('')}</select><input name="name" placeholder="Product or model name" style="flex:2 1 220px"><select name="type" style="flex:1 1 110px"><option>Device</option><option>App</option></select><button class="btn" type="submit">Add product</button>${prodErr ? `<div class="err" style="flex-basis:100%">${esc(prodErr)}</div>` : ''}</form>` : ''}
  <div class="grid2">${cats.map(c => {const ps = products.filter(p => p.category_id === c.id && p.is_active); return `<div class="card"><h2>${esc(c.name)}</h2>${ps.length ? ps.map(p => `<div class="row" style="justify-content:space-between;border-top:1px solid var(--line);padding:8px 0"><span>${esc(p.name)} <span class="sub" style="font-size:13px">${esc(p.product_type)}</span></span>${isAdmin() ? `<button class="btn alt sm" data-act="pdel" data-id="${p.id}">Remove</button>` : ''}</div>`).join('') : '<p class="sub" style="margin:0">No products yet.</p>'}</div>`}).join('')}</div>`
        }

        let teamMsg = '';
        function renderTeam() {
          view.innerHTML = `<h1>Team</h1><p class="sub">Only people listed here can sign in and see data. After you add someone, they open this site and choose "First time? Create password" with the same email.</p>
  <form id="mform" class="card" novalidate><div class="grid2"><div><label class="req">Work email</label><input name="email" type="email"></div><div><label>Name</label><input name="name"></div>
  <div><label>Role</label><select name="role"><option>Engineer</option><option>Viewer</option><option>Admin</option></select><div class="sub" style="font-size:13px;margin:4px 0 0">Engineer: log and repair tickets. Viewer: read only. Admin: everything, plus team, library and removing tickets.</div></div></div>
  <button class="btn" style="margin-top:12px" type="submit">Add to team</button>${teamMsg ? `<div class="${teamMsg.startsWith('✓') ? 'ok' : 'err'}">${esc(teamMsg.replace('✓ ', ''))}</div>` : ''}</form>
  <div class="scroll"><table class="stack"><thead><tr><th>Name</th><th>Email</th><th>Role</th><th>Login</th><th></th></tr></thead><tbody>
  ${team.map(u => `<tr><td>${esc(u.full_name)}</td><td>${esc(u.email || '')}</td><td>${u.id === me.id ? esc(u.role) : `<select data-act="setrole" data-id="${u.id}" aria-label="Role">${['Admin', 'Engineer', 'Viewer'].map(r => `<option ${u.role === r ? 'selected' : ''}>${r}</option>`).join('')}</select>`}</td><td>${u.auth_user_id ? 'Active' : 'Not signed up yet'}${u.is_active ? '' : ' · disabled'}</td><td>${u.id === me.id ? '' : `<button class="btn alt sm" data-act="toggleuser" data-id="${u.id}">${u.is_active ? 'Disable' : 'Enable'}</button>`}</td></tr>`).join('')}</tbody></table></div>`
        }

        function csv() {
          const cols = [['Ticket', 'id'], ['Category', 'category'], ['Product', 'product'], ['Serial / app version', t => t.productType === 'App' ? t.version : t.serial], ['Technician name', 'technicianName'], ['Technician email ID', 'technicianEmail'], ['Date extracted', 'dateExtracted'], ['Customer', 'customerName'], ['Phone', 'phone'], ['City', 'city'], ['Issue code', 'issueCode'], ['Issue', t => issueTitle(t)], ['Description', 'description'], ['Status', 'status'], ['Route', 'route'], ['Priority', 'priority'], ['Spare part', 'sparePart'], ['Root cause', 'rootCause'], ['Solution', 'solution'], ['Created', 'createdAt'], ['Updated', 'updatedAt'], ['Closed', 'closedAt'], ['Removed', 'deleted']];
          const cell = v => {v = String(v ?? ''); if (/^[=+\-@]/.test(v)) v = "'" + v; return '"' + v.replace(/"/g, '""') + '"'};
          const lines = [cols.map(c => cell(c[0])).join(',')].concat(tickets.map(t => cols.map(c => cell(typeof c[1] === 'function' ? c[1](t) : t[c[1]])).join(',')));
          const a = document.createElement('a'); a.href = URL.createObjectURL(new Blob(['﻿' + lines.join('\r\n')], {type: 'text/csv'})); a.download = 'service-tickets-' + new Date().toISOString().slice(0, 10) + '.csv'; document.body.appendChild(a); a.click(); a.remove()
        }

        /* ---------- Events ---------- */
        const armed = {}; function twice(b, k) {if (armed[k]) {delete armed[k]; return true} armed[k] = 1; b.textContent = 'Click again to confirm'; setTimeout(() => {if (armed[k]) {delete armed[k]; render()} }, 4000); return false}
        document.addEventListener('click', async ev => {
          if (ev.target.id === 'signout') {await sb.auth.signOut(); loaded = false; me = null; location.hash = ''; return }
          const au = ev.target.closest('[data-auth]'); if (au) {ev.preventDefault(); authMode = au.dataset.auth; authMsg = ''; renderAuth(); return }
          const b = ev.target.closest('[data-act]'); if (!b || busy) return; const act = b.dataset.act, id = b.dataset.id;
          if (act === 'open') {if (!ev.target.closest('a')) location.hash = '#t-' + id; return }
          if (act === 'fstatus') {filter.status = filter.status === b.dataset.v ? '' : b.dataset.v; render(); return }
          if (act === 'csv') {csv(); return }
          if (act === 'cancelform') {form = null; return }
          if (act === 'libnew') {libEdit = {isNew: true, code: '', category_id: 2, problem: '', cause: '', solution: '', handled_by: 'Service engineer', spare_part: '', manual_ref: '', err: ''}; render(); return }
          if (act === 'libedit') {libEdit = {...lib(b.dataset.code), isNew: false, err: ''}; render(); return }
          if (act === 'libcancel') {libEdit = null; render(); return }
          if (act === 'pdel') {if (!twice(b, 'p' + id)) return; try {await q(sb.from('products').update({is_active: false}).eq('id', id)); products = await q(sb.from('products').select('id,name,category_id,product_type,is_active').order('name'))} catch (e) {note(e.message)} render(); return }
          if (act === 'toggleuser') {const u = team.find(x => String(x.id) === id); try {await q(sb.from('app_users').update({is_active: !u.is_active}).eq('id', id)); await loadTeam()} catch (e) {note(e.message)} render(); return }
          const t = tickets.find(x => x.id === id); if (!t) return; const d = draft(t);
          if (act === 'start') return upd(id, {status: 'In progress', last_note: 'Repair started'});
          if (act === 'advice') {if (!d.solution.trim()) {d.err = 'Write the advice given before closing.'; render(); return } d.err = ''; return upd(id, {solution: d.solution.trim(), status: 'Closed', last_note: 'Closed with advice'})}
          if (act === 'saveprog') return upd(id, {root_cause: d.rootCause, solution: d.solution, spare_part: d.sparePart, calibration_done: d.calibrationDone, last_note: 'Repair progress saved'});
          if (act === 'resolve') {
            const errs = []; if (!d.rootCause.trim()) errs.push('root cause'); if (!d.solution.trim()) errs.push('solution');
            if (calParts().includes(d.sparePart) && !d.calibrationDone) errs.push('pressure calibration');
            if (needsChecks(t)) {const miss = checks.filter(c => c.category_id === t.categoryId && !c.is_optional && t.checks[c.code] !== 'pass'); if (miss.length) errs.push('passing checks: ' + miss.map(c => c.name).join(', '))}
            if (errs.length) {d.err = 'Still needed: ' + errs.join('; ') + '.'; render(); return } d.err = '';
            return upd(id, {root_cause: d.rootCause.trim(), solution: d.solution.trim(), spare_part: d.sparePart, calibration_done: d.calibrationDone, status: 'Resolved', last_note: 'Repair done, checks passed'})
          }
          if (act === 'close') return upd(id, {status: 'Closed', last_note: 'Customer confirmed'});
          if (act === 'back') return upd(id, {status: 'In progress', last_note: 'Sent back to repair'});
          if (act === 'reopen') {if (!d.note.trim()) {d.err = 'Say why the ticket is reopened.'; render(); return } const n = d.note.trim(); d.note = ''; d.err = ''; return upd(id, {status: 'Open', last_note: 'Reopened: ' + n})}
          if (act === 'note') {if (!d.note.trim()) return; const n = d.note.trim(); busy = true; try {await q(sb.from('issue_updates').insert({ticket_no: id, note: n})); d.note = ''; delete hist[id]} catch (e) {note('Could not add note: ' + e.message)} busy = false; render(); return }
          if (act === 'chk') {
            const v = t.checks[b.dataset.c] === b.dataset.v ? '' : b.dataset.v; busy = true;
            try {
              if (v) await q(sb.from('check_results').upsert({ticket_no: id, check_code: b.dataset.c, result: v})); else await q(sb.from('check_results').delete().eq('ticket_no', id).eq('check_code', b.dataset.c));
              t.checks[b.dataset.c] = v
            } catch (e) {note('Could not save check: ' + e.message)} busy = false; render(); return
          }
          if (act === 'remove') {if (!twice(b, 'rm' + id)) return; return upd(id, {is_deleted: true, last_note: 'Ticket removed by admin'})}
          if (act === 'restore') return upd(id, {is_deleted: false, last_note: 'Ticket restored'});
        });
        document.addEventListener('input', ev => {
          const el = ev.target;
          if (el.closest('#tform') && el.name && form) {form[el.name] = el.value; if (el.name === 'issueOther' && !form.separateFailureMode) form.failure_mode = el.value; if (el.name === 'description' || el.name === 'issueOther') schedule(); return }
          if (el.closest('#lform') && el.name && libEdit) {libEdit[el.name] = el.value; return }
          if (el.id === 'fq' || el.id === 'lq') {(el.id === 'fq' ? filter : libFilter).q = el.value; clearTimeout(window.__q); window.__q = setTimeout(() => {const p = el.selectionStart, i = el.id; render(); const n = document.getElementById(i); if (n) {n.focus(); n.setSelectionRange(p, p)} }, 250); return }
          if (el.dataset.f) {const r = route(); const t = tickets.find(x => x.id === r.id); if (t) draft(t)[el.dataset.f] = el.type === 'checkbox' ? el.checked : el.value}
        });
        document.addEventListener('change', async ev => {
          const el = ev.target;
          if (el.closest('#tform')) {
            if (el.id === 'files') {for (const file of el.files) form.files.push({file, url: URL.createObjectURL(file)}); pending = false; render(); return }
            if (el.name === 'categoryId') {form.categoryId = Number(el.value); form.productId = ''; form.serial = catName(form.categoryId) === 'Apps / web' ? appDeviceKey() : ''; form.version = ''; form.technicianName = ''; form.technicianEmail = ''; form.dateExtracted = ''; form.issueCode = ''; form.issueOther = ''; form.installDate = ''; form.warrantyTill = ''; pending = false; render(); return }
            if (el.name === 'productId') {form.productId = el.value; pending = false; render(); return}
            if (el.name === 'issueCode') {form.issueCode = el.value; pending = false; render(); return }
          }
          if (el.id === 'tfiles') {const id = el.dataset.id; busy = true; note('Uploading photos…'); try {await uploadPhotos(id, [...el.files].map(file => ({file, url: ''}))); await refreshTicket(id); note('')} catch (e) {note('Could not upload: ' + e.message)} busy = false; render(); return }
          if (el.id === 'fcat') {filter.cat = el.value; render(); return } if (el.id === 'fdel') {filter.deleted = el.checked; render(); return } if (el.id === 'lcat') {libFilter.cat = el.value; render(); return }
          if (el.dataset.act === 'route') {const v = el.value; return upd(el.dataset.id, {route: v, last_note: v === 'advice' ? 'Routed to patient / doctor advice' : 'Routed to repair'})}
          if (el.dataset.act === 'setrole') {try {await q(sb.from('app_users').update({role: el.value}).eq('id', el.dataset.id)); await loadTeam()} catch (e) {note(e.message)} render(); return }
          if (el.dataset.f === 'sparePart' || el.dataset.f === 'calibrationDone') {pending = false; render()}
        });
        document.addEventListener('submit', async ev => {
          ev.preventDefault(); const f = ev.target;
          if (f.id === 'authf') {
            const email = $('#ae').value.trim(), pw = $('#ap') ? $('#ap').value : ''; authMsg = '';
            if (!email) {authMsg = 'Enter your email.'; renderAuth(); return }
            if (authMode !== 'reset' && pw.length < 8) {authMsg = 'Password must be at least 8 characters.'; renderAuth(); $('#ae').value = email; return }
            let r; if (authMode === 'in') r = await sb.auth.signInWithPassword({email, password: pw});
            else if (authMode === 'up') {r = await sb.auth.signUp({email, password: pw, options: {emailRedirectTo: location.origin + location.pathname}}); if (!r.error && !r.data.session) {authMsg = '✓ Check your inbox and click the confirmation link, then sign in.'; authMode = 'in'} }
            else {r = await sb.auth.resetPasswordForEmail(email, {redirectTo: location.origin + location.pathname}); if (!r.error) authMsg = '✓ If this email is registered, a reset link is on its way.'}
            if (r && r.error) authMsg = /database error|not on the/i.test(r.error.message) ? 'This email is not on the SleepHealth service team list. Ask your admin to add it first.' : r.error.message; if (!session) {renderAuth(); const e = $('#ae'); if (e) e.value = email} return
          }
          if (f.id === 'recf') {
            const pw = $('#np').value; if (pw.length < 8) {authMsg = 'Password must be at least 8 characters.'; renderRecovery(); return }
            const r = await sb.auth.updateUser({password: pw}); if (r.error) {authMsg = r.error.message; renderRecovery(); return } recovery = false; authMsg = ''; start(); return
          }
          if (f.id === 'tform') {if (!busy) saveForm(); return }
          if (f.id === 'lform') {
            const E = libEdit; E.code = (E.code || '').trim(); if (!/^[A-Za-z0-9_-]{2,40}$/.test(E.code)) {E.err = 'Code: letters, digits, - or _ only.'; render(); return }
            if (E.isNew && lib(E.code)) {E.err = 'That code already exists.'; render(); return } if (!E.problem.trim()) {E.err = 'Write the problem.'; render(); return }
            const row = {code: E.code, category_id: Number(E.category_id), problem: E.problem.trim(), cause: E.cause || null, solution: E.solution || null, handled_by: E.handled_by, spare_part: E.spare_part || null, manual_ref: E.manual_ref || null, source: E.isNew ? 'Field experience' : E.source, updated_at: new Date().toISOString()};
            try {await q(E.isNew ? sb.from('issue_library').insert(row) : sb.from('issue_library').update(row).eq('code', E.code)); library = await q(sb.from('issue_library').select('*').order('code')); libEdit = null} catch (e) {E.err = e.message} render(); return
          }
          if (f.id === 'pform') {
            const fd = new FormData(f); const name = String(fd.get('name') || '').trim(); if (!name) {prodErr = 'Enter a product name.'; render(); return }
            try {await q(sb.from('products').upsert({category_id: Number(fd.get('category_id')), name, product_type: fd.get('type'), is_active: true}, {onConflict: 'category_id,name'})); prodErr = ''; products = await q(sb.from('products').select('id,name,category_id,product_type,is_active').order('name'))} catch (e) {prodErr = e.message} render(); return
          }
          if (f.id === 'mform') {const fd = new FormData(f); try {await q(sb.rpc('add_member', {p_email: fd.get('email'), p_name: fd.get('name'), p_role: fd.get('role')})); teamMsg = '✓ Added. Ask them to open this site and choose "First time? Create password".'; await loadTeam()} catch (e) {teamMsg = e.message} render(); return }
        });
        window.addEventListener('hashchange', () => {if (route().name !== 'new') form = null; window.scrollTo(0, 0); render()});
      })();
