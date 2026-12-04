/* Cliente Supabase SIMULADO para testes E2E: mesma API usada pelo app, apontando para bridge.py. */
(function () {
  function b64(u) { let s = ''; for (let i = 0; i < u.length; i += 0x8000) s += String.fromCharCode.apply(null, u.subarray(i, i + 0x8000)); return btoa(s); }
  function createClient(url, key, opts) {
    const storageKey = (opts && opts.auth && opts.auth.storageKey) || 'sb-auth';
    // revisão de segurança 2.14.1 (A1/B6): como o gotrue-js real com persistSession, a sessão é LIDA DO ARMAZENAMENTO a cada
    // chamada (__loadSession) — não fica presa na memória do cliente. Assim o teste vê o que o app real vê: a sessão que outra aba
    // gravou, a que o app apagou no logout e a que a biblioteca manteve.
    const lerSessao = () => { try { const s = JSON.parse(localStorage.getItem(storageKey) || 'null'); return s && s.user ? s : null; } catch (e) { return null; } };
    // como o supabase-js real: a opção global.fetch (o app passa o fetch com tempo-limite, v2.14.1) é usada em TODAS as chamadas
    const f = (opts && opts.global && typeof opts.global.fetch === 'function') ? opts.global.fetch : ((u, o) => fetch(u, o));
    const listeners = [];
    const emitLocal = (ev, s) => listeners.forEach((cb) => { try { cb(ev, s); } catch (e) {} });
    // como o gotrue-js real: os eventos de sessão vão também para as OUTRAS abas (BroadcastChannel com o nome da chave), que
    // avisam os seus ouvintes (onAuthStateChange) — ex.: outra aba entra com outro usuário → SIGNED_IN com a sessão dele aqui
    let canal = null;
    try { canal = new BroadcastChannel(storageKey); canal.onmessage = (m) => { if (m && m.data) emitLocal(m.data.event, m.data.session); }; } catch (e) { canal = null; }
    const emit = (ev, s) => { try { if (canal) canal.postMessage({ event: ev, session: s }); } catch (e) {} emitLocal(ev, s); };
    const erroRede = (e) => ({ message: `${(e && e.name) || 'TypeError'}: ${(e && e.message) || 'Failed to fetch'}`, details: String(e && e.message || e), hint: '',
      code: `${e && e.code != null ? e.code : ''}` });
    // revisão 2.14: como o cliente real (postgrest-js/storage-js/gotrue-js), falha de rede NÃO lança — volta como objeto de erro
    // { message: 'TypeError: Failed to fetch', code: '' }; os caminhos "sem rede" dos testes passam a ser os de produção
    async function call(path, body, sessao) {
      const s = sessao === undefined ? lerSessao() : sessao;
      let res;
      try {
        res = await f(url + path, {
          method: 'POST',
          headers: { 'Content-Type': 'application/json', ...(s && s.access_token ? { authorization: 'Bearer ' + s.access_token } : {}) },
          body: JSON.stringify({ ...body, sub: s && s.user ? s.user.id : null })
        });
      } catch (e) {
        // o real (postgrest-js) devolve "<nome do erro>: <mensagem>" (ex.: "TypeError: Failed to fetch", "TimeoutError: …") e
        // code = e.code do erro, se houver: o tempo esgotado (DOMException "TimeoutError") chega com code "23", não vazio
        return { error: erroRede(e), rede: true };
      }
      try { return await res.json(); } catch (e) { return { error: { message: 'Erro de comunicação (resposta inválida)', code: String(res.status || '') } }; }
    }
    function setSession(s) {
      if (s) localStorage.setItem(storageKey, JSON.stringify(s)); else localStorage.removeItem(storageKey);
    }
    // /logout do servidor (gotrue: POST {url}/auth/v1/logout?scope=…, com o token da sessão)
    async function logoutNoServidor(token, scope) {
      try {
        const res = await f(url + '/auth/logout', { method: 'POST', headers: { 'Content-Type': 'application/json', authorization: 'Bearer ' + token },
          body: JSON.stringify({ token, scope: scope || 'global' }) });
        // como o real: 404/401/403 (sessão já inexistente) contam como saída feita
        if (res.ok || [401, 403, 404].includes(res.status)) return { error: null };
        return { error: { name: 'AuthApiError', message: 'HTTP ' + res.status, status: res.status } };
      } catch (e) {
        // como o gotrue-js real: falha de rede ou tempo esgotado → AuthRetryableFetchError (status 0)
        return { error: { name: 'AuthRetryableFetchError', message: (e && e.message) || 'Failed to fetch', status: 0 } };
      }
    }
    const auth = {
      async getSession() { return { data: { session: lerSessao() }, error: null }; },
      onAuthStateChange(cb) { listeners.push(cb); return { data: { subscription: { unsubscribe() {} } } }; },
      async signInWithPassword({ email, password }) {
        const r = await call('/auth/password', { email, password }, null);
        if (r.error) return { data: { session: null }, error: r.rede ? { name: 'AuthRetryableFetchError', message: r.error.message, status: 0 } : r.error };
        setSession(r.session); emit('SIGNED_IN', r.session);
        return { data: { session: r.session, user: r.session.user }, error: null };
      },
      async signInWithOtp({ email }) { const r = await call('/auth/otp', { email }, null); return { data: {}, error: r.error || null }; },
      async verifyOtp({ email, token }) {
        const r = await call('/auth/verify', { email, token }, null);
        if (r.error) return { data: {}, error: r.error };
        setSession(r.session); emit('SIGNED_IN', r.session);
        return { data: { session: r.session }, error: null };
      },
      async updateUser({ password, data }) { const r = await call('/auth/update', { password, data }); return { data: {}, error: r.error || null }; },
      // como o gotrue-js 2.67 real (_signOut): chama o /logout do servidor com o token da sessão (qualquer escopo); se a resposta é
      // falha de rede ou tempo esgotado, devolve o erro e NÃO apaga a sessão guardada (era o que o simulado antigo fazia — e escondia
      // o A1 da revisão de segurança); só apaga com resposta do servidor (ou 401/403/404)
      async signOut(o) {
        const scope = (o && o.scope) || 'global';
        const s = lerSessao();
        if (s && s.access_token) {
          const r = await logoutNoServidor(s.access_token, scope);
          if (r.error) return { error: r.error };
        }
        if (scope !== 'others') { setSession(null); try { localStorage.removeItem(storageKey + '-code-verifier'); } catch (e) {} emit('SIGNED_OUT', null); }
        return { error: null };
      },
      // como o real (GoTrueAdminApi.signOut(jwt, scope)): só o /logout do servidor com o token dado; não mexe na sessão guardada
      admin: { async signOut(jwt, scope) { const r = await logoutNoServidor(jwt, scope || 'global'); return { data: null, error: r.error }; } },
      async startAutoRefresh() {},
      async stopAutoRefresh() {}
    };
    async function rpc(fn, args) {
      const r = await call('/rpc/' + fn, { args: args || {} });
      return { data: r.data === undefined ? null : r.data, error: r.error || null };
    }
    function from(table) {
      const q = { table, op: 'select', columns: '*', filters: [], order: null, range: null, limit: null, values: null, head: false, returning: false };
      const b = {
        select(cols, o) { q.columns = (cols || '*').replace(/\s+/g, ''); q.returning = true; if (o && o.head) q.head = true; return b; },
        insert(v) { q.op = 'insert'; q.values = v; return b; },
        update(v) { q.op = 'update'; q.values = v; return b; },
        upsert(v, o) { q.op = 'upsert'; q.values = v; q.onConflict = (o && o.onConflict) || null; return b; },
        delete() { q.op = 'delete'; return b; },
        eq(c, v) { q.filters.push([c, '=', v]); return b; },
        neq(c, v) { q.filters.push([c, '<>', v]); return b; },
        gte(c, v) { q.filters.push([c, '>=', v]); return b; },
        lte(c, v) { q.filters.push([c, '<=', v]); return b; },
        ilike(c, v) { q.filters.push([c, 'ilike', v]); return b; },
        in(c, v) { q.filters.push([c, 'in', v]); return b; },
        is(c, v) { q.filters.push([c, 'is', v]); return b; },
        // como o postgrest-js: or('col.not.is.null,col2.eq.x') — a ponte traduz a expressão (só is/eq/neq, com ou sem not)
        or(expr) { q.filters.push(['__or__', 'or', String(expr)]); return b; },
        order(c, o) { q.order = [c, !(o && o.ascending === false)]; return b; },
        range(a, z) { q.range = [a, z]; return b; },
        limit(n) { q.limit = n; return b; },
        maybeSingle() { q.single = 'maybe'; return b; },
        single() { q.single = 'one'; return b; },
        then(res, rej) {
          return call('/table', { q }).then((r) => ({ data: r.data === undefined ? null : r.data, error: r.error || null, count: r.count })).then(res, rej);
        }
      };
      return b;
    }
    const storage = {
      from(bucket) {
        return {
          // guarda o CONTEÚDO (base64) na ponte: o teste confere que o PDF guardado é o mesmo cujo hash foi registrado
          async upload(path, body) {
            let conteudo = null;
            try { if (body && body.arrayBuffer) conteudo = b64(new Uint8Array(await body.arrayBuffer())); else if (body instanceof ArrayBuffer) conteudo = b64(new Uint8Array(body)); } catch (e) {}
            const r = await call('/storage/upload', { bucket, path, conteudo });
            return { data: r.data || null, error: r.error || null };
          },
          async createSignedUrl(path) { return { data: { signedUrl: url + '/storage/teste/' + encodeURIComponent(path) }, error: null }; },
          async download(path) {
            const r = await call('/storage/download', { bucket, path });
            if (r.error || !r.conteudo) return { data: null, error: r.error || { message: 'Object not found' } };
            const bin = atob(r.conteudo); const u = new Uint8Array(bin.length); for (let i = 0; i < bin.length; i++) u[i] = bin.charCodeAt(i);
            return { data: new Blob([u], { type: 'application/pdf' }), error: null };
          },
          getPublicUrl() { return { data: { publicUrl: '' } }; }
        };
      }
    };
    // Edge Functions com a sessão do usuário (como o supabase-js real: Authorization com o token da sessão)
    const functions = {
      async invoke(nome, opts) {
        const session = lerSessao();
        try {
          const res = await f(url + '/functions/v1/' + nome, {
            method: 'POST', headers: { 'Content-Type': 'application/json', authorization: 'Bearer ' + (session ? session.access_token : '') },
            body: JSON.stringify({ ...((opts && opts.body) || {}), sub: session && session.user ? session.user.id : null })
          });
          const data = await res.json();
          return res.ok ? { data, error: null } : { data: null, error: { message: (data && (data.error || data.message)) || ('HTTP ' + res.status) } };
        } catch (e) { return { data: null, error: { message: String(e) } }; }
      }
    };
    return { auth, rpc, from, storage, functions };
  }
  window.supabase = { createClient };
})();
