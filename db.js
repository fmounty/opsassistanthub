/* Ops Assistant Hub – data layer.
   Stores every record as a JSON document in one Supabase table ("docs"),
   addressed by a slash path such as "roster/fin-p" or "staff/fin-p/shifts/2026-12-03_open".
   Exposes window.opsDb() -> a small document API used by index.html. */
(function () {
  const cfg = window.OPS_CONFIG || {};
  let client = null, api = null;
  const listeners = new Set();

  const parentOf = p => p.split('/').slice(0, -1).join('/');
  const idOf = p => p.split('/').pop();
  const clone = o => JSON.parse(JSON.stringify(o ?? {}));
  const meta = { fromCache: false, hasPendingWrites: false };
  const fail = e => ({ code: 'unavailable', message: (e && e.message) || String(e) });
  const newId = () => (crypto.randomUUID ? crypto.randomUUID() : String(Date.now()) + Math.random()).replace(/[^a-z0-9]/gi, '').slice(0, 20);

  function snap(path, row) {
    const data = row ? row.data : undefined;
    return { id: idOf(path), exists: !!row, data: () => data, metadata: meta };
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
  function refreshAll() { for (const l of listeners) l.refresh(); }
  function listen(kind, path, fetchOnce, next, error) {
    let alive = true, busy = false, again = false;
    const l = {
      kind, path,
      refresh: async () => {
        if (!alive) return;
        if (busy) { again = true; return; }
        busy = true;
        do {
          again = false;
          try { const s = await fetchOnce(); if (alive) next(s); }
          catch (e) { if (alive && error) error(e && e.code ? e : fail(e)); }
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
      async get() {
        const { data, error } = await client.from('docs').select('data').eq('path', path).maybeSingle();
        if (error) throw fail(error);
        return snap(path, data);
      },
      async set(d) {
        const { error } = await client.from('docs').upsert({ path, collection: parentOf(path), data: d, updated_at: new Date().toISOString() });
        if (error) throw fail(error);
        notify(parentOf(path));
      },
      async update(d) {
        const cur = await ref.get();
        if (!cur.exists) throw { code: 'invalid_argument', message: 'That record does not exist yet.' };
        await ref.set(merge(clone(cur.data()), d));
      },
      async delete() {
        const { error } = await client.from('docs').delete().eq('path', path);
        if (error) throw fail(error);
        notify(parentOf(path));
      },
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
        const { data, error } = await client.from('docs').select('path,data').eq('collection', path);
        if (error) throw fail(error);
        let rows = data.slice();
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
        const docs = rows.map(r => snap(r.path, r));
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
    client = window.supabase.createClient(url, key);
    // live updates from other devices; falls back to a 30-second refresh
    try {
      client.channel('docs-changes')
        .on('postgres_changes', { event: '*', schema: 'public', table: 'docs' }, p => {
          const col = (p.new && p.new.collection) || (p.old && p.old.collection);
          col ? notify(col) : refreshAll();
        })
        .subscribe();
    } catch (e) { /* realtime unavailable: polling below still works */ }
    setInterval(refreshAll, 30000);
    api = { doc: docRef, collection: p => colRef(p) };
    return api;
  };
})();
