/* Ops Assistant Hub – data layer.
   Every read and write goes through database functions (see supabase-secure.sql) that check
   the person's login each time. The page never touches the table directly and never sees PIN hashes.
   Records are JSON documents addressed by a slash path such as "roster/fin-p" or
   "staff/fin-p/shifts/2026-12-03_open". Exposes window.opsDb(). */
(function () {
  const cfg = window.OPS_CONFIG || {};
  let client = null, api = null, token = null, signedOut = null;
  const listeners = new Set();

  const parentOf = p => p.split('/').slice(0, -1).join('/');
  const idOf = p => p.split('/').pop();
  const clone = o => JSON.parse(JSON.stringify(o ?? {}));
  const meta = { fromCache: false, hasPendingWrites: false };
  const newId = () => (crypto.randomUUID ? crypto.randomUUID() : String(Date.now()) + Math.random()).replace(/[^a-z0-9]/gi, '').slice(0, 20);

  async function rpc(fn, args) {
    const { data, error } = await client.rpc(fn, args);
    if (error) {
      const m = error.message || '';
      if (m.includes('not_signed_in')) {
        token = null;
        if (signedOut) signedOut();
        throw { code: 'revoked', message: 'Your session has ended. Please log in again.' };
      }
      if (m.includes('forbidden')) throw { code: 'forbidden', message: 'You do not have permission to do that.' };
      if (m.includes('username_taken')) throw { code: 'invalid_argument', message: 'That username is already taken.' };
      if (m.includes('bad_pin')) throw { code: 'invalid_argument', message: 'The PIN must be 5 digits.' };
      if (m.includes('bad_request')) throw { code: 'invalid_argument', message: 'That change could not be saved.' };
      throw { code: 'unavailable', message: m || 'Connection problem – try again.' };
    }
    return data;
  }

  function snap(path, data) {
    const d = data == null ? undefined : data;
    return { id: idOf(path), exists: d !== undefined, data: () => d, metadata: meta };
  }
  function merge(t, s) {
    for (const k in s) {
      const v = s[k];
      if (v && typeof v === 'object' && !Array.isArray(v)) {
        t[k] = t[k] && typeof t[k] === 'object' && !Array.isArray(t[k]) ? t[k] : {};
        merge(t[k], v);
      } else t[k] = v;
    }
    return t;
  }
  function notify(col) {
    for (const l of listeners) {
      if ((l.kind === 'doc' && parentOf(l.path) === col) || (l.kind === 'col' && l.path === col)) l.refresh();
    }
  }
  function refreshAll() { if (token) for (const l of listeners) l.refresh(); }
  function listen(kind, path, fetchOnce, next, error) {
    let alive = true, busy = false, again = false;
    const l = {
      kind, path,
      refresh: async () => {
        if (!alive || !token) return;
        if (busy) { again = true; return; }
        busy = true;
        do {
          again = false;
          try { const s = await fetchOnce(); if (alive) next(s); }
          catch (e) { if (alive && error && e.code !== 'revoked') error(e); }
        } while (again && alive);
        busy = false;
      }
    };
    listeners.add(l);
    l.refresh();
    return () => { alive = false; listeners.delete(l); };
  }

  function docRef(path) {
    const ref = {
      id: idOf(path), path,
      async get() { return snap(path, await rpc('hub_get', { p_token: token, p_path: path })); },
      async set(d) { await rpc('hub_set', { p_token: token, p_path: path, p_data: d }); notify(parentOf(path)); },
      async update(d) {
        const cur = await ref.get();
        if (!cur.exists) throw { code: 'invalid_argument', message: 'That record does not exist yet.' };
        await ref.set(merge(clone(cur.data()), d));
      },
      async delete() { await rpc('hub_delete', { p_token: token, p_path: path }); notify(parentOf(path)); },
      onSnapshot(next, error) { return listen('doc', path, ref.get, next, error); },
      collection(sub) { return colRef(path + '/' + sub); }
    };
    return ref;
  }

  function colRef(path, o = {}) {
    const q = {
      path,
      orderBy(field, dir = 'asc') { return colRef(path, { ...o, order: [field, dir] }); },
      limit(n) { return colRef(path, { ...o, limit: n }); },
      async get() {
        let rows = (await rpc('hub_list', { p_token: token, p_collection: path })) || [];
        if (o.order) {
          const [f, dir] = o.order, s = dir === 'desc' ? -1 : 1;
          rows.sort((a, b) => {
            const x = a.data ? a.data[f] : undefined, y = b.data ? b.data[f] : undefined;
            if (x === undefined && y === undefined) return 0;
            if (x === undefined) return 1;
            if (y === undefined) return -1;
            return (x < y ? -1 : x > y ? 1 : 0) * s;
          });
        } else rows.sort((a, b) => (a.path < b.path ? -1 : 1));
        if (o.limit) rows = rows.slice(0, o.limit);
        const docs = rows.map(r => snap(r.path, r.data));
        return { docs, size: docs.length, empty: !docs.length, docChanges: () => [], metadata: meta };
      },
      doc(id) { return docRef(path + '/' + (id || newId())); },
      async add(d) { const r = docRef(path + '/' + newId()); await r.set(d); return r; },
      onSnapshot(next, error) { return listen('col', path, q.get, next, error); }
    };
    return q;
  }

  window.opsDb = async function () {
    if (api) return api;
    const url = cfg.SUPABASE_URL || '', key = cfg.SUPABASE_ANON_KEY || '';
    if (!url || !key || /YOUR_/.test(url + key) || !window.supabase) return null;
    client = window.supabase.createClient(url, key, { auth: { persistSession: false } });
    setInterval(refreshAll, 20000);
    document.addEventListener('visibilitychange', () => { if (document.visibilityState === 'visible') refreshAll(); });
    api = {
      doc: docRef,
      collection: p => colRef(p),
      /* returns {token, member_id, role, name} or throws {code:'invalid'|'locked'} */
      async login(username, pin) {
        const r = await rpc('hub_login', { p_username: username, p_pin: pin });
        if (!r || r.error) throw { code: r && r.error === 'locked' ? 'locked' : 'invalid', message: '' };
        token = r.token;
        return r;
      },
      /* picks up a saved session; returns the person or null */
      async resume(t) {
        const r = await rpc('hub_whoami', { p_token: t });
        token = r ? t : null;
        return r;
      },
      async logout() { const t = token; token = null; listeners.clear(); if (t) { try { await rpc('hub_logout', { p_token: t }); } catch (e) {} } },
      async setPin(memberId, pin) { await rpc('hub_set_pin', { p_token: token, p_member: memberId, p_pin: pin }); },
      onSignedOut(cb) { signedOut = cb; }
    };
    return api;
  };
})();
