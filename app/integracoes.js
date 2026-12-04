/* DFP Campo 2.14 — telas da integração e-Cidade + SEI LESTE (carregadas SOB DEMANDA: só quem abre Integrações, o contencioso ou
 * o detalhe de um documento baixa este arquivo; a abertura do app não muda). Guardado pelo service worker para o próximo uso.
 *
 *   DFP_Integracoes.iniciar(ctx)          ctx = funções do app (sb, escapeHtml, toast, papel, tem, hoje, fmtBRL, abrirDocumento, …)
 *   DFP_Integracoes.admin(el)              Administração › Integrações (administrador): painel, conectores, de-para, parâmetros, guia, SEI
 *   DFP_Integracoes.painel(el)             painel de pendências/problemas (chefia: Pós-Campo; admin: aba Painel)
 *   DFP_Integracoes.contencioso(el, o)     contencioso v3 (Pós-Campo; o.documentoId = só um auto, no detalhe do documento)
 *   DFP_Integracoes.documento(el, doc)     detalhe do documento: situação do auto, ações da chefia, SEI, integrações
 *
 * Regras: o banco decide (RLS + RPCs com papel e módulo); a tela só esconde o que não cabe ao papel. Toda mensagem do banco
 * passa por mensagemErro() (nunca o erro cru); todo texto vindo do servidor passa por escapeHtml; botões ficam desabilitados com
 * "Enviando…" (sem duplo envio); ação irreversível pede confirmação; alvos de toque ≥ 44 px.
 */
(function () {
  'use strict';
  const VERSAO = '2.14.2';
  let C = null;
  const esc = (s) => (C ? C.escapeHtml(s) : String(s == null ? '' : s).replace(/[&<>"']/g, (m) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[m])));
  // revisão de segurança 2 (N1): link que vem do servidor (SEI) vai para href só se for http(s) — nunca javascript:/data:
  const urlSegura = (u) => (/^https?:\/\//i.test(String(u || '').trim()) ? esc(String(u).trim()) : '#');
  const chefia = () => ['admin', 'diretor', 'coordenador'].includes(C.papel());
  const admin = () => C.papel() === 'admin';
  const B = 'min-h-[44px] px-3 rounded-xl text-xs font-extrabold';
  const BP = `${B} bg-[#3d4146] text-white`;
  const BS = `${B} border border-slate-300 bg-white text-slate-800`;
  const BD = `${B} border border-rose-300 bg-rose-50 text-rose-900`;
  const INP = 'mt-1 w-full min-h-[44px] rounded-lg border border-slate-300 px-2 text-sm font-normal bg-white';
  const LBL = 'block text-[11px] font-bold text-slate-700';

  // ------------------------------------------------------------------ rótulos em linguagem do usuário
  const SISTEMA = { ECIDADE: 'e-Cidade (tributário)', SEI: 'SEI (processo eletrônico)', GENERICO: 'Webhook genérico' };
  const MODO = { PULL: 'Agente na rede da prefeitura', PUSH: 'Middleware do município', DIRETO: 'Direto (o DFP chama o SEI)', MANUAL: 'Manual (guia / pacote)' };
  const MODOS_DE = { ECIDADE: ['PULL', 'MANUAL', 'PUSH'], SEI: ['MANUAL', 'PULL', 'DIRETO', 'PUSH'] };
  const EV_STATUS = { DEAD_LETTER: ['Não entregue (várias tentativas)', 'bg-rose-100 text-rose-900'], REJEITADO: ['Recusado pelo sistema', 'bg-amber-100 text-amber-950'],
    INCERTO: ['Sem confirmação — pode ter sido gravado', 'bg-violet-100 text-violet-950'], PENDENTE: ['Na fila', 'bg-slate-100 text-slate-800'],
    RESERVADO: ['Com o agente', 'bg-sky-100 text-sky-900'], ENTREGUE: ['Entregue ao agente', 'bg-sky-100 text-sky-900'], ENVIANDO: ['Enviando', 'bg-sky-100 text-sky-900'],
    CONCLUIDO: ['Concluído', 'bg-emerald-100 text-emerald-900'], SUCESSO: ['Concluído', 'bg-emerald-100 text-emerald-900'], DESCARTADO: ['Descartado', 'bg-slate-200 text-slate-700'] };
  const EVENTO = { 'auto.definitivo': 'Lançamento do auto no e-Cidade', 'auto.simular': 'Simulação do lançamento', 'auto.cancelamento_solicitado': 'Cancelamento do débito',
    'contribuinte.verificar': 'Conferência do contribuinte', 'ecidade.situacao_solicitada': 'Leitura da situação do débito', 'ecidade.reconciliacao_solicitada': 'Reconciliação diária',
    'ecidade.diagnostico_solicitado': 'Teste do e-Cidade', 'ecidade.vinculo_manual_solicitado': 'Vínculo de débito lançado à mão', 'sei.documento_registrar': 'Envio do documento ao SEI',
    'sei.andamento_lancar': 'Andamento no SEI', 'sei.processo_enviar': 'Envio do processo no SEI', 'sei.processo_concluir': 'Conclusão do processo no SEI',
    'sei.processo_verificar': 'Conferência do processo no SEI', 'sei.processo_consultar': 'Busca de processo no SEI', 'sei.descoberta_solicitada': 'Testar e descobrir (SEI)',
    'ecidade.debito_lancado': 'Débito lançado', 'ecidade.lancamento_simulado': 'Lançamento simulado', 'ecidade.lancamento_rejeitado': 'Lançamento recusado',
    'ecidade.situacao_atualizada': 'Situação do débito atualizada', 'ecidade.debito_cancelado': 'Débito cancelado', 'ecidade.cancelamento_rejeitado': 'Cancelamento recusado',
    'ecidade.diagnostico': 'Resultado do teste', 'ecidade.contribuinte_verificado': 'Contribuinte conferido', 'sei.processo_registrado': 'Processo criado no SEI',
    'sei.documento_registrado': 'Documento incluído no SEI', 'sei.documento_assinado': 'Documento assinado no SEI', 'sei.andamento_lancado': 'Andamento lançado',
    'sei.operacao_rejeitada': 'Operação recusada pelo SEI', 'sei.operacao_incerta': 'Operação no SEI sem confirmação', 'sei.descoberta': 'Resultado do Testar e descobrir',
    'multa.definitiva': 'Multa definitiva (tributário legado)' };
  const ACAO_PEND = { REENVIAR: 'Reenviar', DESCARTAR: 'Descartar', MARCAR_RESOLVIDA: 'Marcar como resolvida', INFORMAR_NUMCGM: 'Informar o CGM',
    CONFIRMAR_VALOR: 'Confirmar o valor', CONFIRMAR_SUJEITO: 'Confirmar autuado e domicílio', INFORMAR_PROTOCOLO_SEI: 'Informar o processo no SEI' };
  const PROC = { RASCUNHO: 'Rascunho', CANCELADO: 'Cancelado ou retificado', ANULADO: 'Anulado', AGUARDANDO_CIENCIA: 'Aguardando a ciência do autuado',
    CIENCIA_A_RENOVAR: 'Ciência a renovar', EM_PRAZO_DE_DEFESA: 'No prazo de defesa', CARENCIA_PROTOCOLO: 'Prazo vencido — aguardando defesas postadas no prazo (carência)',
    SUSPENSO: 'Defesa ou recurso em análise (cobrança suspensa)', PENDENTE_CONHECIMENTO: 'Defesa/recurso fora do prazo — falta decidir se será conhecido',
    DECIDIDO_1A: 'Decidido em 1ª instância — falta a ciência do autuado', DECIDIDO_2A: 'Decidido em 2ª instância — falta a ciência do autuado',
    EM_PRAZO_DE_RECURSO: 'No prazo de recurso', AGUARDANDO_REEXAME: 'Aguardando o reexame necessário (recurso de ofício)',
    AGUARDANDO_TERMO_REVELIA: 'Aguardando o termo de revelia', DEFINITIVO: 'Definitivo' };
  const FUNDAMENTO = { REVELIA: 'sem defesa no prazo (revelia)', SEM_RECURSO: 'sem recurso no prazo', DECISAO_FINAL: 'decisão final' };
  const BLOQUEIO = { ASSINATURA_NAO_VALIDA: 'a assinatura do auto não foi validada (ICP-Brasil, gov.br ou SEI)', SUSPENSAO_JUDICIAL: 'há suspensão judicial registrada',
    OBITO: 'há óbito do autuado registrado', DECISAO_PARCIAL_SEM_VALOR: 'falta o valor resultante da decisão parcial', VERIFICAR_PETICAO: 'há petição no SEI a conferir' };
  const SIT = { EM_PRAZO_DE_DEFESA: ['Em prazo de defesa', 'bg-sky-100 text-sky-900'], SUSPENSO: ['Exigibilidade suspensa', 'bg-amber-100 text-amber-950'],
    DEFINITIVO: ['Definitivo', 'bg-rose-100 text-rose-900'], ANULADO: ['Anulado', 'bg-slate-200 text-slate-700'], LANCADO: ['Lançado no tributário', 'bg-emerald-100 text-emerald-900'],
    DECIDIDO_AGUARDANDO_CIENCIA: ['Decidido — aguarda ciência da decisão', 'bg-amber-100 text-amber-950'], AGUARDANDO_CIENCIA: ['Aguardando ciência do auto', 'bg-slate-100 text-slate-800'],
    CIENCIA_A_RENOVAR: ['Ciência a renovar', 'bg-amber-100 text-amber-950'], EM_PRAZO_DE_RECURSO: ['Em prazo de recurso', 'bg-sky-100 text-sky-900'],
    AGUARDANDO_REEXAME: ['Aguardando reexame', 'bg-amber-100 text-amber-950'], AGUARDANDO_TERMO_REVELIA: ['Aguardando termo de revelia', 'bg-amber-100 text-amber-950'],
    ENVIADO: ['Enviado ao tributário', 'bg-emerald-50 text-emerald-900'], COBRANCA_ADMINISTRATIVA: ['Cobrança administrativa', 'bg-violet-100 text-violet-900'],
    PARCELADO: ['Parcelado', 'bg-violet-100 text-violet-900'], DIVIDA_ATIVA: ['Dívida ativa', 'bg-violet-100 text-violet-900'], PROTESTADO: ['Protestado', 'bg-violet-100 text-violet-900'],
    EXECUCAO_FISCAL: ['Execução fiscal', 'bg-violet-100 text-violet-900'], SUSPENSO_JUDICIAL: ['Suspenso judicialmente', 'bg-amber-100 text-amber-950'],
    PAGO: ['Pago', 'bg-emerald-100 text-emerald-900'], EXTINTO: ['Extinto', 'bg-slate-200 text-slate-700'], RASCUNHO: ['Rascunho', 'bg-slate-100'], CANCELADO: ['Cancelado', 'bg-slate-200 text-slate-700'] };
  const COBRANCA = { AGUARDANDO: 'aguardando lançamento', ENVIADO: 'enviado ao tributário (aguardando o retorno)', LANCADO: 'lançado no tributário',
    COBRANCA_ADMINISTRATIVA: 'cobrança administrativa', PARCELADO: 'parcelado', DIVIDA_ATIVA: 'inscrito em dívida ativa', PROTESTADO: 'protestado',
    EXECUCAO_FISCAL: 'execução fiscal', SUSPENSO_JUDICIAL: 'suspenso por decisão judicial', PAGO: 'pago', EXTINTO: 'extinto' };
  const RESULTADO = { PROCEDENTE: 'procedente (auto anulado)', IMPROCEDENTE: 'improcedente (auto mantido)', PARCIAL: 'parcialmente procedente',
    NAO_CONHECIDO: 'não conhecido (fora do prazo)', EM_ANALISE: 'em análise' };
  const SEI_SIT = { PENDENTE: 'aguardando envio ao SEI', EM_BLOCO: 'no bloco de assinatura do SEI', INCLUIDO: 'incluído no processo', ASSINADO: 'assinado no SEI',
    AUTENTICADO: 'autenticado no SEI', ERRO: 'com erro', INCERTO: 'sem confirmação (pode ter sido gravado)', DESCARTADO: 'descartado' };
  const SEI_PAPEL = { ATO: 'Documento do ato', COMPROVANTE_CIENCIA: 'Comprovante de ciência' };
  const SEI_ACAO = { andamento_lancar: 'Lançar andamento', processo_enviar: 'Enviar o processo', processo_concluir: 'Concluir o processo' };
  const SEI_RESOL = { CONHECIDO: 'processo já conhecido', CONHECIDO_NOVO: 'processo criado pelo DFP', ABRIR: 'o DFP abre um processo novo',
    INFORMAR: 'falta informar o número do processo', AGUARDAR: 'aguardando o processo ser criado' };
  const SEI_PEND = { PROTOCOLAR_NO_SEI: 'Protocolar no SEI (modo manual)', ASSINAR_NO_SEI: 'Assinar no SEI', ANDAMENTO_MANUAL: 'Lançar andamento no SEI (manual)',
    AGUARDANDO: 'Aguardando envio', ERRO: 'Envio com erro', INCERTO: 'Envio sem confirmação' };
  const MEIO_DECISAO = { PESSOAL: 'Pessoal', AR: 'AR (Correios)', ELETRONICO: 'Eletrônico com confirmação', EDITAL: 'Edital', COMPARECIMENTO: 'Comparecimento', DOMICILIO_ELETRONICO: 'Domicílio eletrônico' };

  // ------------------------------------------------------------------ utilidades
  function mensagemErro(e) {
    const code = e && e.code;
    let m = String((e && (e.message || e.error_description || e.msg)) || e || '');
    if (/^DFP:\s*/.test(m)) { m = m.replace(/^DFP:\s*([A-Z0-9_]{6,}:\s*)?/, ''); return m.charAt(0).toUpperCase() + m.slice(1); }
    if (/Failed to fetch|NetworkError|Load failed|ERR_|fetch|network/i.test(m) && !code) return 'Sem conexão com o servidor. Confira a internet e tente de novo.';
    if (code === '42501' || /permission denied|row-level security/i.test(m)) return 'Você não tem permissão para esta ação.';
    if (code === 'PGRST202' || /Could not find the function/i.test(m)) return 'Esta função ainda não está disponível no servidor do município (retaguarda anterior à 2.14). Avise o administrador.';
    if (code === '23505') return 'Este registro já existe.';
    if (['22023', '22P02', '23514', '22007', '22008', '22003'].includes(code)) return 'Dados inválidos: confira os campos e tente de novo.';
    return 'Não foi possível concluir agora. Tente de novo em instantes; se continuar, avise o administrador.';
  }
  async function rpc(nome, args) {
    try {
      const r = await C.sb().rpc(nome, args || {});
      return { data: r.data, error: r.error };
    } catch (e) { return { data: null, error: { message: String((e && e.message) || e) } }; }
  }
  // reconferência 3 (varredura): a data vem do servidor e vai para o HTML — a saída nunca leva caracteres de marcação (como o formatDateBR do app)
  const dataBR = (v) => (v ? String(v).slice(0, 10).split('-').reverse().join('/').replace(/[<>"'&`]/g, '') : '—');
  const dataHora = (v) => { if (!v) return '—'; const d = new Date(v); return isNaN(d) ? esc(v) : d.toLocaleString('pt-BR', { dateStyle: 'short', timeStyle: 'short' }); };
  const brl = (v) => (v == null || v === '' || !Number.isFinite(Number(v)) ? '—' : Number(v).toLocaleString('pt-BR', { style: 'currency', currency: 'BRL' }));
  const chip = (t, cor) => `<span class="inline-flex items-center px-2 py-0.5 rounded-full text-[10px] font-extrabold ${cor || 'bg-slate-100 text-slate-800'}">${esc(t)}</span>`;
  const h4 = (t) => `<h4 class="text-[11px] font-extrabold uppercase tracking-wide text-slate-500">${esc(t)}</h4>`;
  const vazio = (t) => `<p class="text-xs text-slate-500 rounded-xl bg-slate-50 border border-dashed border-slate-300 p-3">${t}</p>`;
  const carregando = '<p class="text-xs text-slate-500" aria-live="polite">Carregando…</p>';
  // recarga depois de uma ação: o que está na tela fica (sem piscar nem perder a rolagem) até chegar a versão nova
  function aguardando(el, manter) {
    if (manter && el.firstElementChild) el.setAttribute('aria-busy', 'true'); else el.innerHTML = carregando;
  }
  // revisão 2.14: formulário aberto, campo com algo digitado ou foco dentro = em edição — a recarga automática espera
  function mudouSelect(c) {   // sem option "selected" no HTML, o padrão é a 1ª
    const opts = Array.from(c.options);
    if (c.multiple) return opts.some((o) => o.selected !== o.defaultSelected);
    let def = opts.findIndex((o) => o.defaultSelected); if (def < 0) def = 0;
    return c.selectedIndex !== def;
  }
  function emEdicao(el) {
    if (!el || !el.firstElementChild) return false;
    if (el.contains(document.activeElement) && /^(INPUT|TEXTAREA|SELECT)$/.test(document.activeElement.tagName)) return true;
    if (el.querySelector('[data-pend-form] form, [data-cont-form] form')) return true;
    return Array.from(el.querySelectorAll('input, textarea, select')).some((c) => {
      if (c.type === 'checkbox' || c.type === 'radio') return c.checked !== c.defaultChecked;
      if (c.tagName === 'SELECT') return mudouSelect(c);
      return c.value !== c.defaultValue;
    });
  }
  function numeroBR(txt) {
    const t = String(txt == null ? '' : txt).trim().replace(/^R\$\s*/i, '');
    if (!t) return null;
    if (/^\d{1,3}(\.\d{3})+(,\d{1,2})?$/.test(t)) return Number(t.replace(/\./g, '').replace(',', '.'));
    if (/^\d{1,12}(,\d{1,2})?$/.test(t)) return Number(t.replace(',', '.'));
    if (/^\d{1,12}\.\d{1,2}$/.test(t)) return Number(t);
    return NaN;
  }
  function setPath(o, caminho, v) {
    const p = caminho.split('.'); let x = o;
    for (let i = 0; i < p.length - 1; i++) { if (!x[p[i]] || typeof x[p[i]] !== 'object') x[p[i]] = {}; x = x[p[i]]; }
    if (v === '' || v === null || v === undefined) delete x[p[p.length - 1]]; else x[p[p.length - 1]] = v;
  }
  function getPath(o, caminho) { return caminho.split('.').reduce((x, k) => (x && typeof x === 'object' ? x[k] : undefined), o); }

  // botão "Enviando…": desabilita, troca o texto, reabilita no fim (impede duplo envio)
  async function comBotao(btn, fn, texto = 'Enviando…') {
    if (!btn) return fn();
    if (btn.disabled || btn.dataset.enviando) return undefined;
    const antes = btn.innerHTML; btn.disabled = true; btn.dataset.enviando = '1'; btn.setAttribute('aria-busy', 'true'); btn.textContent = texto;
    try { return await fn(); } finally { btn.disabled = false; delete btn.dataset.enviando; btn.removeAttribute('aria-busy'); if (document.contains(btn)) btn.innerHTML = antes; }
  }
  // mensagem no campo: diz o que corrigir, foco no campo; some ao digitar
  function erroCampo(input, msg) {
    if (!input) return false;
    const id = (input.id || (input.id = 'int_' + Math.random().toString(36).slice(2, 9))) + '_erro';
    let p = document.getElementById(id);
    if (!p) { p = document.createElement('p'); p.id = id; p.className = 'mt-1 text-[11px] font-bold text-rose-700'; p.setAttribute('role', 'alert'); (input.closest('label') || input).insertAdjacentElement('afterend', p); }
    p.textContent = msg; input.setAttribute('aria-invalid', 'true'); input.setAttribute('aria-describedby', id);
    const limpar = () => { p.remove(); input.removeAttribute('aria-invalid'); input.removeEventListener('input', limpar); input.removeEventListener('change', limpar); };
    input.addEventListener('input', limpar); input.addEventListener('change', limpar);
    try { input.focus(); } catch (e) { /* */ }
    return false;
  }
  function avisoEm(el, tipo, html) {
    if (!el) return;
    const cor = { ok: 'bg-emerald-50 border-emerald-300 text-emerald-950', erro: 'bg-rose-50 border-rose-300 text-rose-950', alerta: 'bg-amber-50 border-amber-300 text-amber-950', info: 'bg-sky-50 border-sky-200 text-sky-950' }[tipo] || '';
    el.innerHTML = html ? `<div class="rounded-xl border p-2.5 text-xs font-semibold ${cor}" role="${tipo === 'erro' ? 'alert' : 'status'}">${html}</div>` : '';
  }

  // confirmação clara para ação irreversível (diálogo próprio: botões grandes, foco preso, Esc cancela)
  function confirmar({ titulo, texto, botao = 'Confirmar', perigo = false }) {
    return new Promise((ok) => {
      const fundo = document.createElement('div');
      fundo.id = 'intConfirmar';
      fundo.className = 'fixed inset-0 z-[95] bg-slate-900/70 flex items-end sm:items-center justify-center sm:p-4';
      fundo.setAttribute('role', 'alertdialog'); fundo.setAttribute('aria-modal', 'true'); fundo.setAttribute('aria-labelledby', 'intConfirmarTit');
      fundo.innerHTML = `<div class="w-full sm:max-w-md bg-white rounded-t-2xl sm:rounded-2xl p-4 space-y-3 shadow-xl">
          <h3 id="intConfirmarTit" class="text-base font-extrabold text-slate-900">${esc(titulo)}</h3>
          <div class="text-sm text-slate-700 space-y-2">${texto}</div>
          <div class="grid grid-cols-2 gap-2 pt-1">
            <button type="button" id="intConfirmarNao" class="${BS} min-h-[48px] text-sm">Cancelar</button>
            <button type="button" id="intConfirmarSim" class="${B} min-h-[48px] text-sm ${perigo ? 'bg-rose-700 text-white' : 'bg-[#3d4146] text-white'}">${esc(botao)}</button>
          </div></div>`;
      const voltar = document.activeElement;
      const fim = (v) => { document.removeEventListener('keydown', tecla, true); fundo.remove(); try { voltar && voltar.focus && voltar.focus(); } catch (e) { /* */ } ok(v); };
      const tecla = (ev) => {
        if (ev.key === 'Escape') { ev.preventDefault(); ev.stopPropagation(); fim(false); }
        if (ev.key === 'Tab') { const b = [fundo.querySelector('#intConfirmarNao'), fundo.querySelector('#intConfirmarSim')]; const i = b.indexOf(document.activeElement); ev.preventDefault(); b[(i + (ev.shiftKey ? 1 : 1)) % 2].focus(); }
      };
      fundo.addEventListener('click', (ev) => { if (ev.target === fundo) fim(false); });
      fundo.querySelector('#intConfirmarNao').addEventListener('click', () => fim(false));
      fundo.querySelector('#intConfirmarSim').addEventListener('click', () => fim(true));
      document.addEventListener('keydown', tecla, true);
      document.body.appendChild(fundo);
      fundo.querySelector(perigo ? '#intConfirmarNao' : '#intConfirmarSim').focus();
    });
  }
  // segredo mostrado UMA vez (copiar; nunca guardado no aparelho)
  function mostrarSegredo(segredo, conectorId, anteriorAte) {
    return new Promise((ok) => {
      const fundo = document.createElement('div');
      fundo.id = 'intSegredo';
      fundo.className = 'fixed inset-0 z-[95] bg-slate-900/70 flex items-end sm:items-center justify-center sm:p-4';
      fundo.setAttribute('role', 'dialog'); fundo.setAttribute('aria-modal', 'true'); fundo.setAttribute('aria-labelledby', 'intSegredoTit');
      fundo.innerHTML = `<div class="w-full sm:max-w-lg bg-white rounded-t-2xl sm:rounded-2xl p-4 space-y-3 shadow-xl">
        <h3 id="intSegredoTit" class="text-base font-extrabold text-slate-900">Segredo do conector — copie agora</h3>
        <p class="text-sm text-rose-800 font-bold">Este segredo aparece só desta vez. Guarde-o no arquivo de configuração do agente (config.toml) ou no cofre da TI; o DFP não mostra de novo.</p>
        <p class="text-xs text-slate-600">Conector: <code class="font-mono">${esc(conectorId)}</code>${anteriorAte ? ` · o segredo anterior continua aceito até ${esc(dataHora(anteriorAte))} (troque no agente até lá)` : ''}</p>
        <code id="intSegredoValor" class="block w-full break-all rounded-lg bg-slate-900 text-emerald-200 p-3 text-sm font-mono select-all">${esc(segredo)}</code>
        <div class="grid grid-cols-2 gap-2">
          <button type="button" id="intSegredoCopiar" class="${BS} min-h-[48px] text-sm">Copiar</button>
          <button type="button" id="intSegredoOk" class="${BP} min-h-[48px] text-sm">Já guardei</button>
        </div></div>`;
      const fim = () => { fundo.querySelector('#intSegredoValor').textContent = ''; fundo.remove(); ok(); };
      fundo.querySelector('#intSegredoCopiar').addEventListener('click', () => { C.copiar(segredo); C.toast('Segredo copiado. Cole no config.toml do agente.', 'success'); });
      fundo.querySelector('#intSegredoOk').addEventListener('click', fim);
      document.body.appendChild(fundo);
      fundo.querySelector('#intSegredoCopiar').focus();
    });
  }
  // eventos delegados uma vez por elemento-raiz; formulários do módulo não vazam para o detalhe do documento
  function ligar(el, mapa) {
    if (el.dataset.intLigado) { el._intMapa = mapa; return; }
    el.dataset.intLigado = '1'; el._intMapa = mapa;
    el.addEventListener('click', (ev) => {
      const b = ev.target.closest('[data-int]'); if (!b || !el.contains(b)) return;
      const f = el._intMapa[b.dataset.int]; if (!f) return;
      ev.preventDefault(); f(b, ev);
    });
    el.addEventListener('submit', (ev) => {
      ev.stopPropagation();
      const form = ev.target.closest('form[data-int-form]'); if (!form) return;
      ev.preventDefault();
      const f = el._intMapa['form:' + form.dataset.intForm]; if (f) f(form, ev.submitter || form.querySelector('button[type=submit]'));
    });
    el.addEventListener('change', (ev) => { const f = el._intMapa['change:' + (ev.target.dataset.intChange || '')]; if (f) f(ev.target, ev); });
  }

  // ================================================================== PAINEL (pendências, problemas, retornos, SEI a fazer)
  const estadoPainel = { dados: null, aba: 'pendencias', sei: null };
  async function painel(el, opts = {}, manter = false) {
    if (!manter && !opts.forcar && emEdicao(el)) return;   // sincronização automática com formulário aberto: não apaga
    aguardando(el, manter || !!el.querySelector('[data-int-painel]'));
    const { data, error } = await rpc('dfp_admin_integracao_painel', {});
    el.removeAttribute('aria-busy');
    if (error) { el.innerHTML = vazio(esc(mensagemErro(error))); return; }
    estadoPainel.dados = data || {};
    estadoPainel.sei = null;
    if (C.tem('integracao_sei')) { const r = await rpc('dfp_sei_pendentes', { p_limite: 100 }); estadoPainel.sei = r.error ? null : (r.data || []); }
    desenharPainel(el, opts);
  }
  function desenharPainel(el, opts) {
    const d = estadoPainel.dados; const t = d.totais || {};
    const pend = d.pendencias || []; const prob = d.problemas || []; const ret = d.retornos_nao_aplicados || []; const sei = estadoPainel.sei;
    const abas = [['pendencias', `Pendências (${pend.length})`], ['problemas', `Envios com problema (${prob.length})`], ['retornos', `Retornos (${ret.length})`]];
    if (Array.isArray(sei)) abas.push(['sei', `SEI a fazer (${sei.length})`]);
    if (!abas.some((a) => a[0] === estadoPainel.aba)) estadoPainel.aba = 'pendencias';
    const conectores = (d.conectores || []).filter((c) => c.sistema !== 'GENERICO');
    el.innerHTML = `<div class="space-y-3" data-int-painel>
      <div class="grid grid-cols-3 gap-2">
        ${[['Pendências abertas', t.pendencias_abertas || 0, 'text-amber-800'], ['Envios com problema', t.problemas || 0, 'text-rose-800'], ['Retornos não aplicados', ret.length, 'text-slate-800']]
          .map(([r, n, cor]) => `<div class="rounded-xl border border-slate-200 bg-white p-2.5"><p class="text-[10px] font-bold uppercase text-slate-500 leading-tight">${r}</p><p class="text-xl font-extrabold ${n ? cor : 'text-emerald-700'}">${Number(n)}</p></div>`).join('')}
      </div>
      ${conectores.length ? `<div class="flex gap-2 overflow-x-auto pb-1">${conectores.map((c) => `<div class="shrink-0 rounded-xl border ${c.pausado_motivo ? 'border-rose-300 bg-rose-50' : c.ativo ? 'border-emerald-200 bg-emerald-50/60' : 'border-slate-200 bg-slate-50'} p-2 text-[11px] max-w-[240px]">
          <p class="font-extrabold truncate">${esc(c.nome)}</p>
          <p class="text-slate-600">${esc(SISTEMA[c.sistema] || c.sistema)} · ${esc(MODO[c.modo] || c.modo)}</p>
          <p>${c.pausado_motivo ? chip('Pausado', 'bg-rose-600 text-white') : c.ativo ? chip(c.sistema === 'ECIDADE' && c.dry_run ? 'Ativo — simulação' : 'Ativo', 'bg-emerald-600 text-white') : chip('Inativo')}
            ${c.sem_contato_min != null && c.modo === 'PULL' ? `<span class="text-slate-500">· contato há ${c.sem_contato_min < 60 ? Number(c.sem_contato_min) + ' min' : Math.round(c.sem_contato_min / 60) + ' h'}</span>` : ''}</p></div>`).join('')}</div>` : ''}
      <div role="tablist" aria-label="Painel da integração" class="flex gap-1.5 overflow-x-auto pb-1">${abas.map(([k, r]) => `<button type="button" role="tab" aria-selected="${estadoPainel.aba === k}" data-int="aba-painel" data-aba="${k}"
          class="shrink-0 ${B} ${estadoPainel.aba === k ? 'bg-[#3d4146] text-white' : 'bg-white border border-slate-300 text-slate-700'}">${esc(r)}</button>`).join('')}
        <button type="button" data-int="atualizar-painel" class="shrink-0 ${BS}" aria-label="Atualizar o painel">↻ Atualizar</button></div>
      <div id="intPainelLista" class="space-y-2">${listaPainel()}</div>
    </div>`;
    ligar(el, acoesPainel(el, opts));
  }
  function listaPainel() {
    const d = estadoPainel.dados;
    if (estadoPainel.aba === 'pendencias') return (d.pendencias || []).map(cartaoPendencia).join('') || vazio('Nenhuma pendência aberta. Quando o e-Cidade ou o SEI precisarem de uma decisão humana (CGM, valor, processo, conferência), ela aparece aqui com a orientação.');
    if (estadoPainel.aba === 'problemas') return (d.problemas || []).map(cartaoProblema).join('') || vazio('Nenhum envio com problema. Envios recusados, não entregues ou sem confirmação aparecem aqui.');
    if (estadoPainel.aba === 'retornos') return (d.retornos_nao_aplicados || []).map(cartaoRetorno).join('') || vazio('Todos os retornos dos sistemas foram aplicados.');
    return (estadoPainel.sei || []).map((x) => `<div class="rounded-xl border border-slate-200 bg-white p-3 text-xs space-y-1">
        <p class="flex flex-wrap items-center gap-1.5"><strong>${esc(x.numero || '')}</strong> ${chip(SEI_PEND[x.pendencia] || x.pendencia, x.pendencia === 'ERRO' || x.pendencia === 'INCERTO' ? 'bg-rose-100 text-rose-900' : 'bg-amber-100 text-amber-950')}
          <span class="text-slate-500">desde ${esc(dataHora(x.desde))}</span></p>
        ${x.texto ? `<p class="text-slate-700">${esc(x.texto)}</p>` : ''}${x.motivo ? `<p class="text-slate-600">${esc(x.motivo)}</p>` : ''}
        ${x.documento_id ? `<button type="button" data-int="abrir-doc" data-doc="${esc(x.documento_id)}" class="${BS}">Abrir o documento</button>` : ''}</div>`).join('')
      || vazio('Nada a fazer no SEI agora.');
  }
  function cartaoPendencia(p) {
    const acoes = (p.acoes || []).filter((a) => ACAO_PEND[a]);
    return `<div class="rounded-xl border border-amber-200 bg-white p-3 text-xs space-y-2" data-pend="${esc(p.id)}">
      <div class="flex flex-wrap items-start justify-between gap-2"><p class="text-sm font-extrabold text-slate-900">${esc(p.titulo || p.tipo)}</p>
        <span class="text-[10px] text-slate-500">${esc(SISTEMA[p.sistema] || '')} · ${esc(dataHora(p.criada_em))}${p.ocorrencias > 1 ? ` · ${Number(p.ocorrencias)}×` : ''}</span></div>
      ${p.numero ? `<p>Documento <button type="button" data-int="abrir-doc" data-doc="${esc(p.documento_id)}" class="font-extrabold underline text-[#3d4146] min-h-[44px] px-1 inline-flex items-center">${esc(p.numero)}</button></p>` : ''}
      ${p.mensagem ? `<p class="text-slate-800">${esc(p.mensagem)}</p>` : ''}
      ${p.orientacao ? `<p class="rounded-lg bg-amber-50 border border-amber-200 p-2 text-amber-950"><strong>O que fazer:</strong> ${esc(p.orientacao)}</p>` : ''}
      <div data-pend-msg aria-live="polite"></div>
      <div class="flex flex-wrap gap-1.5">${acoes.map((a) => `<button type="button" data-int="pend-acao" data-acao="${esc(a)}" class="${a === 'DESCARTAR' ? BD : a === 'MARCAR_RESOLVIDA' ? BS : BP}">${esc(ACAO_PEND[a])}</button>`).join('')}</div>
      <div data-pend-form></div></div>`;
  }
  function cartaoProblema(e) {
    const [rot, cor] = EV_STATUS[e.status] || [e.status, 'bg-slate-100'];
    const a = e.acoes || {};
    const podeAdm = estadoPainel.dados.pode_administrar;
    return `<div class="rounded-xl border border-slate-200 bg-white p-3 text-xs space-y-2" data-evento="${esc(e.id)}">
      <p class="flex flex-wrap items-center gap-1.5"><strong class="text-sm">${esc(e.rotulo || EVENTO[e.evento] || e.evento)}</strong> ${chip(rot, cor)}</p>
      <p class="text-slate-600">${e.numero ? `Documento <button type="button" data-int="abrir-doc" data-doc="${esc(e.documento_id)}" class="font-extrabold underline text-[#3d4146] min-h-[44px] px-1 inline-flex items-center">${esc(e.numero)}</button> · ` : ''}${esc(SISTEMA[e.sistema] || e.sistema || '')} · ${Number(e.entregas || 0)} entrega(s) · ${esc(dataHora(e.atualizado_em))}</p>
      ${e.mensagem ? `<p class="text-slate-800"><span class="text-slate-500">O que aconteceu:</span> ${esc(String(e.mensagem).slice(0, 400))}</p>` : ''}
      ${e.ultimo_erro && (!e.mensagem || String(e.ultimo_erro) !== String(e.mensagem)) ? `<details class="text-[11px] text-slate-600"><summary class="min-h-[44px] flex items-center cursor-pointer font-bold">Detalhe técnico (para o suporte)</summary>
        <p class="pb-1 break-words">${esc(String(e.ultimo_erro).slice(0, 400))}${e.codigo ? ` <span class="text-slate-500">(${esc(e.codigo)})</span>` : ''}</p></details>` : ''}
      ${a.motivo ? `<p class="text-amber-900">${esc(a.motivo.charAt(0).toUpperCase() + a.motivo.slice(1))}.</p>` : ''}
      <div data-ev-msg aria-live="polite"></div>
      ${podeAdm ? `<div class="flex flex-wrap gap-1.5">
        ${a.reprocessar ? `<button type="button" data-int="ev-reprocessar" class="${BP}">Reenviar</button>` : ''}
        ${a.regerar ? `<button type="button" data-int="ev-regerar" class="${BS}">Regerar e reenviar</button>` : ''}
        ${a.descartar ? `<button type="button" data-int="ev-descartar" class="${BD}">Descartar</button>` : ''}</div><div data-ev-form></div>`
        : '<p class="text-slate-500">O administrador reenvia ou descarta este envio (Administração › Integrações).</p>'}</div>`;
  }
  function cartaoRetorno(r) {
    return `<div class="rounded-xl border border-slate-200 bg-white p-3 text-xs space-y-1.5" data-retorno="${esc(r.id)}">
      <p class="flex flex-wrap items-center gap-1.5"><strong class="text-sm">${esc(EVENTO[r.evento] || r.evento)}</strong> ${chip(r.resultado === 'PENDENCIA' ? 'Aguardando decisão' : 'Não aplicado', 'bg-amber-100 text-amber-950')}</p>
      <p class="text-slate-600">${r.numero ? `Documento <strong>${esc(r.numero)}</strong> · ` : ''}recebido em ${esc(dataHora(r.recebido_em))}${r.reaplicacoes ? ` · ${Number(r.reaplicacoes)} reaplicação(ões)` : ''}</p>
      ${r.erro ? `<p class="text-slate-800"><span class="text-slate-500">Motivo:</span> ${esc(String(r.erro).slice(0, 400))}</p>` : ''}
      <div data-ret-msg aria-live="polite"></div>
      ${r.pode_reaplicar ? `<button type="button" data-int="ret-reaplicar" class="${BP}">Reaplicar o retorno</button>` : '<p class="text-slate-500">Conteúdo expurgado (LGPD): peça o reenvio ao sistema de origem.</p>'}</div>`;
  }
  function formPendencia(p, acao) {
    const muni = C.municipio();
    if (acao === 'DESCARTAR') return `<form data-int-form="pend" data-acao="DESCARTAR" class="grid gap-2 rounded-lg border border-rose-200 p-2" novalidate>
        <label class="${LBL}">Motivo do descarte (mínimo 10 caracteres)<textarea name="justificativa" rows="2" class="${INP}" maxlength="500"></textarea></label>
        <div class="grid grid-cols-2 gap-2"><button type="button" data-int="pend-cancelar" class="${BS}">Voltar</button><button class="${BD}">Descartar pendência</button></div></form>`;
    if (acao === 'MARCAR_RESOLVIDA') return `<form data-int-form="pend" data-acao="MARCAR_RESOLVIDA" class="grid gap-2 rounded-lg border border-slate-200 p-2" novalidate>
        <label class="${LBL}">Como foi resolvida? (mínimo 15 caracteres — fica na trilha de auditoria)<textarea name="justificativa" rows="2" class="${INP}" maxlength="500"></textarea></label>
        <div class="grid grid-cols-2 gap-2"><button type="button" data-int="pend-cancelar" class="${BS}">Voltar</button><button class="${BP}">Marcar como resolvida</button></div></form>`;
    if (acao === 'INFORMAR_NUMCGM') return `<form data-int-form="pend" data-acao="INFORMAR_NUMCGM" class="grid gap-2 rounded-lg border border-slate-200 p-2" novalidate>
        <label class="${LBL}">Número do CGM do autuado no e-Cidade (confirmado com a Fazenda)<input name="numcgm" inputmode="numeric" maxlength="9" class="${INP}" /></label>
        <div class="grid grid-cols-2 gap-2"><button type="button" data-int="pend-cancelar" class="${BS}">Voltar</button><button class="${BP}">Informar o CGM</button></div></form>`;
    if (acao === 'CONFIRMAR_VALOR') return `<form data-int-form="pend" data-acao="CONFIRMAR_VALOR" class="grid gap-2 rounded-lg border border-slate-200 p-2" novalidate>
        <label class="${LBL}">Valor da multa (R$) conferido no auto<input name="valor" inputmode="decimal" placeholder="1.234,56" class="${INP}" /></label>
        <label class="${LBL}">Memória de cálculo (tabela, referência, dispositivo)<input name="memoria" maxlength="300" class="${INP}" /></label>
        <div class="grid grid-cols-2 gap-2"><button type="button" data-int="pend-cancelar" class="${BS}">Voltar</button><button class="${BP}">Confirmar o valor</button></div></form>`;
    if (acao === 'CONFIRMAR_SUJEITO') return carregando;   // preenchido com o que o auto já tem (acoesPainel › pend-acao)
    if (acao === 'INFORMAR_PROTOCOLO_SEI') return `<form data-int-form="pend" data-acao="INFORMAR_PROTOCOLO_SEI" class="grid gap-2 rounded-lg border border-slate-200 p-2" novalidate>
        <label class="${LBL}">Número do processo no SEI${muni.exemploSei ? ` (ex.: ${esc(muni.exemploSei)})` : ''}<input name="protocolo" maxlength="60" autocapitalize="characters" class="${INP} font-mono" /></label>
        <label class="${LBL}">Número do documento no SEI (só dígitos; obrigatório quando a inclusão ficou sem confirmação)<input name="documento_formatado" inputmode="numeric" maxlength="20" class="${INP} font-mono" /></label>
        <div class="grid grid-cols-2 gap-2"><button type="button" data-int="pend-cancelar" class="${BS}">Voltar</button><button class="${BP}">Informar</button></div></form>`;
    return '';
  }
  function formSujeito(nomeForm, s, comAcao) {
    const d = (s && s.domicilio) || {};
    const og = String(d.origem_informada || d.origem || '').toUpperCase();
    // revisão 2.14: a origem nunca vem pronta — a chefia escolhe de propósito (a origem libera ou não o cadastro no CGM)
    const opt = (v, r) => `<option value="${v}">${r}</option>`;
    const ROT_OG = { CADASTRO_MOBILIARIO: 'Cadastro mobiliário', BRASILAPI: 'Cadastro do CNPJ', DECLARADO_AUTUADO: 'Declarado pelo autuado', CHEFIA: 'Conferido pela chefia', ATO: 'Local da infração (não cria cadastro)' };
    const campo = (n, extra) => `name="${n}" data-int-change="sujeito-editado" ${extra || ''}`;
    return `<form data-int-form="${nomeForm}" ${comAcao ? 'data-acao="CONFIRMAR_SUJEITO"' : ''} class="grid grid-cols-2 gap-2 rounded-lg border border-slate-200 p-2" novalidate>
      <p class="col-span-2 text-[11px] text-slate-600">O CPF/CNPJ é o do auto (erro de sujeito passivo se corrige com novo auto). Informe o domicílio para o cadastro (CGM) — o local da infração não cria cadastro.</p>
      <label class="col-span-2 ${LBL}">Nome / razão social<input name="nome" maxlength="150" value="${esc(s && s.nome || '')}" class="${INP}" /></label>
      <label class="col-span-2 ${LBL}">Logradouro *<input ${campo('logradouro')} maxlength="100" value="${esc(d.logradouro || '')}" class="${INP}" /></label>
      <label class="${LBL}">Número<input ${campo('numero')} maxlength="20" value="${esc(d.numero || '')}" class="${INP}" /></label>
      <label class="${LBL}">Complemento<input ${campo('complemento')} maxlength="100" value="${esc(d.complemento || '')}" class="${INP}" /></label>
      <label class="${LBL}">Bairro<input ${campo('bairro')} maxlength="60" value="${esc(d.bairro || '')}" class="${INP}" /></label>
      <label class="${LBL}">CEP<input ${campo('cep')} inputmode="numeric" maxlength="10" value="${esc(d.cep || '')}" class="${INP}" /></label>
      <label class="${LBL}">Município (código IBGE) *<input ${campo('municipio_ibge')} inputmode="numeric" maxlength="7" value="${esc(d.municipio_ibge || '')}" class="${INP}" /></label>
      <label class="${LBL}">UF *<input ${campo('uf')} maxlength="2" autocapitalize="characters" value="${esc(d.uf || '')}" class="${INP} uppercase" /></label>
      <label class="col-span-2 ${LBL}">Cidade (nome, se não for este município)<input ${campo('municipio_nome')} maxlength="80" value="${esc(d.municipio_nome || '')}" class="${INP}" /></label>
      ${d.municipio_nome ? `<p class="col-span-2 text-[11px] text-slate-600">Cidade informada no auto: <strong>${esc(d.municipio_nome)}</strong> — confira o código IBGE dela.</p>` : ''}
      <label class="col-span-2 ${LBL}">De onde veio o domicílio? *<select name="origem" class="${INP}">
        <option value="" selected>Escolha a origem…</option>
        ${opt('CADASTRO_MOBILIARIO', 'Cadastro mobiliário do município')}${opt('BRASILAPI', 'Cadastro do CNPJ (Receita / BrasilAPI)')}${opt('DECLARADO_AUTUADO', 'Declarado pelo autuado')}${opt('CHEFIA', 'Conferido pela chefia')}${opt('ATO', 'Local da infração (não cria cadastro)')}</select></label>
      ${d.origem_informada ? `<p class="col-span-2 text-[11px] text-sky-900 bg-sky-50 rounded-lg p-2">O aparelho do fiscal informou a origem <strong>${esc(ROT_OG[String(d.origem_informada).toUpperCase()] || d.origem_informada)}</strong>: confira e confirme.</p>`
        : og ? `<p class="col-span-2 text-[11px] text-slate-600">Hoje o domicílio do auto está como: <strong>${esc(ROT_OG[og] || og)}</strong>.</p>` : ''}
      <div class="col-span-2 grid grid-cols-2 gap-2">${comAcao ? `<button type="button" data-int="pend-cancelar" class="${BS}">Voltar</button>` : '<span></span>'}<button class="${BP}">Confirmar autuado e domicílio</button></div></form>`;
  }
  function sugerirChefia(campo) {   // a chefia digitou/corrigiu o domicílio: a origem sugerida é "Conferido pela chefia"
    const f = campo.form; const og = f && f.elements.origem;
    if (og && !og.value) {
      og.value = 'CHEFIA';
      if (!f.querySelector('[data-sug-origem]')) (og.closest('label') || og).insertAdjacentHTML('afterend', '<p data-sug-origem class="col-span-2 text-[11px] font-semibold text-sky-900">Origem sugerida: "Conferido pela chefia", porque você editou o domicílio. Troque se veio de outra fonte.</p>');
    }
  }
  function lerSujeito(form) {
    const v = (n) => (form.elements[n] ? String(form.elements[n].value || '').trim() : '');
    if (!v('logradouro')) return erroCampo(form.elements.logradouro, 'Informe o logradouro do domicílio.');
    if (!/^\d{7}$/.test(v('municipio_ibge').replace(/\D/g, ''))) return erroCampo(form.elements.municipio_ibge, 'Código IBGE do município tem 7 dígitos (ex.: 3303302 = Niterói).');
    if (!/^[A-Za-z]{2}$/.test(v('uf'))) return erroCampo(form.elements.uf, 'Informe a UF com 2 letras.');
    if (v('cep') && !/^\d{8}$/.test(v('cep').replace(/\D/g, ''))) return erroCampo(form.elements.cep, 'O CEP tem 8 dígitos.');
    if (!v('origem')) return erroCampo(form.elements.origem, 'Escolha de onde veio o domicílio (se você mesmo conferiu, "Conferido pela chefia").');
    return { nome: v('nome') || undefined, domicilio: { logradouro: v('logradouro'), numero: v('numero'), complemento: v('complemento'), bairro: v('bairro'),
      municipio_ibge: v('municipio_ibge').replace(/\D/g, ''), uf: v('uf').toUpperCase(), cep: v('cep').replace(/\D/g, ''), origem: v('origem'),
      ...(v('municipio_nome') ? { municipio_nome: v('municipio_nome').slice(0, 80) } : {}) } };
  }
  function acoesPainel(el, opts) {
    const recarregar = () => painel(el, opts, true);
    const card = (b, sel) => b.closest(sel);
    const resolver = async (pend, acao, dados, btn) => {
      const r = await comBotao(btn, () => rpc('dfp_admin_resolver_pendencia', { p_id: Number(pend.dataset.pend), p_acao: acao, p_dados: dados || {} }));
      if (!r) return;
      const msg = pend.querySelector('[data-pend-msg]');
      if (r.error) { avisoEm(msg, 'erro', esc(mensagemErro(r.error))); return; }
      const res = r.data || {};
      if (res.status === 'ABERTA' && (res.resultado || {}).manter_aberta && (res.resultado || {}).aviso) {
        avisoEm(msg, 'ok', `Feito: ${esc(res.resultado.aviso)}`);
        pend.querySelector('[data-pend-form]').innerHTML = '';
        return;
      }
      if (res.status === 'ABERTA') {
        const x = res.resultado || {};
        avisoEm(msg, 'alerta', `Ainda não deu para concluir: ${esc(x.mensagem || x.aviso || x.situacao || x.status || 'o dado que faltava continua faltando')}${x.codigo ? ` <span class="text-slate-600">(${esc(x.codigo)})</span>` : ''}. A pendência continua aberta: corrija a causa e tente de novo.`);
        pend.querySelector('[data-pend-form]').innerHTML = '';
        return;
      }
      C.toast(res.status === 'DESCARTADA' ? 'Pendência descartada (registrada na trilha).' : 'Pendência resolvida.', 'success');
      recarregar();
    };
    return {
      'change:sujeito-editado': sugerirChefia,
      'aba-painel': (b) => { estadoPainel.aba = b.dataset.aba; desenharPainel(el, opts); try { el.querySelector(`[data-aba="${b.dataset.aba}"]`).focus(); } catch (e) { /* */ } },
      'atualizar-painel': (b) => comBotao(b, recarregar, 'Atualizando…'),
      'abrir-doc': (b) => { if (b.dataset.doc) C.abrirDocumento(b.dataset.doc, b); },
      'pend-cancelar': (b) => { card(b, '[data-pend]').querySelector('[data-pend-form]').innerHTML = ''; },
      'pend-acao': async (b) => {
        const pend = card(b, '[data-pend]'); const acao = b.dataset.acao;
        const p = (estadoPainel.dados.pendencias || []).find((x) => String(x.id) === pend.dataset.pend) || {};
        if (acao === 'REENVIAR') {
          if (p.tipo === 'SEI_INCERTO' && !(await confirmar({ titulo: 'Reenviar ao SEI?', perigo: true, botao: 'Reenviar mesmo assim',
            texto: '<p>A operação anterior pode ter sido gravada no SEI. Reenviar pode criar uma <strong>cópia</strong> do documento ou do processo.</p><p>Se possível, confira no SEI e use "Informar o processo no SEI" em vez de reenviar.</p>' }))) return;
          return resolver(pend, 'REENVIAR', {}, b);
        }
        const caixa = pend.querySelector('[data-pend-form]');
        caixa.innerHTML = formPendencia(p, acao);
        if (acao === 'CONFIRMAR_SUJEITO') {   // revisão 2.14: abre com o autuado e o domicílio do auto, nunca vazio nem com origem pronta
          const s = p.documento_id ? await rpc('dfp_auto_situacao', { p_documento_id: p.documento_id }) : { data: null };
          let suj = s.data && s.data.sujeito;
          if (!suj) {   // auto ainda sem o sujeito registrado: ao menos o nome do autuado (o local da infração NÃO é domicílio)
            const dd = await rpc('dfp_documento_detalhe', { p_id: p.documento_id });
            suj = { nome: (dd.data && dd.data.razao) || '' };
          }
          if (document.contains(caixa)) caixa.innerHTML = formSujeito('pend', suj, true);
        }
        const f = pend.querySelector('[data-pend-form] input, [data-pend-form] textarea'); if (f) f.focus();
      },
      'form:pend': async (form, btn) => {
        const pend = card(form, '[data-pend]'); const acao = form.dataset.acao; const v = (n) => String((form.elements[n] || {}).value || '').trim();
        let dados = {};
        if (acao === 'DESCARTAR') {
          if (v('justificativa').length < 10) return erroCampo(form.elements.justificativa, 'Escreva o motivo com pelo menos 10 caracteres.');
          if (!(await confirmar({ titulo: 'Descartar a pendência?', perigo: true, botao: 'Descartar', texto: '<p>A pendência sai do painel e o motivo fica registrado na trilha de auditoria. Não dá para desfazer.</p>' }))) return;
          dados = { justificativa: v('justificativa') };
        } else if (acao === 'MARCAR_RESOLVIDA') {
          if (v('justificativa').length < 15) return erroCampo(form.elements.justificativa, 'Descreva como foi resolvida com pelo menos 15 caracteres.');
          dados = { justificativa: v('justificativa') };
        } else if (acao === 'INFORMAR_NUMCGM') {
          if (!/^\d{1,9}$/.test(v('numcgm')) || Number(v('numcgm')) < 1) return erroCampo(form.elements.numcgm, 'O CGM é um número de até 9 dígitos.');
          dados = { numcgm: v('numcgm') };
        } else if (acao === 'CONFIRMAR_VALOR') {
          const n = numeroBR(v('valor'));
          if (!(n > 0)) return erroCampo(form.elements.valor, 'Informe o valor em reais, por exemplo 1.234,56.');
          dados = { valor: n, memoria: v('memoria') ? { texto: v('memoria') } : {} };
        } else if (acao === 'CONFIRMAR_SUJEITO') {
          const s = lerSujeito(form); if (!s) return;
          dados = { sujeito: s };
        } else if (acao === 'INFORMAR_PROTOCOLO_SEI') {
          if (v('protocolo').length < 5) return erroCampo(form.elements.protocolo, 'Informe o número do processo no SEI.');
          if (v('documento_formatado') && !/^\d{1,20}$/.test(v('documento_formatado').replace(/\s/g, ''))) return erroCampo(form.elements.documento_formatado, 'O número do documento no SEI tem só dígitos (ex.: 0012345).');
          const val = await rpc('dfp_sei_validar_numero', { p_numero: v('protocolo') });
          if (!val.error && val.data && val.data.valido === false) return erroCampo(form.elements.protocolo, `Número inválido: ${val.data.motivo || 'fora do formato'}.`);
          dados = { protocolo: (val.data && val.data.normalizado) || v('protocolo'), ...(v('documento_formatado') ? { documento_formatado: v('documento_formatado').replace(/\s/g, '') } : {}) };
        }
        return resolver(pend, acao, dados, btn);
      },
      'ev-reprocessar': async (b) => {
        const c = card(b, '[data-evento]');
        const r = await comBotao(b, () => rpc('dfp_admin_reprocessar_evento', { p_id: Number(c.dataset.evento) }));
        if (!r) return;
        if (r.error) { avisoEm(c.querySelector('[data-ev-msg]'), 'erro', esc(mensagemErro(r.error))); return; }
        C.toast('Envio colocado de novo na fila.', 'success'); recarregar();
      },
      'ev-regerar': async (b) => {
        const c = card(b, '[data-evento]');
        if (!(await confirmar({ titulo: 'Regerar e reenviar?', botao: 'Regerar e reenviar', texto: '<p>O DFP remonta os dados com o que está cadastrado agora (valor, autuado, de-para) e envia de novo, com a mesma chave (sem duplicar no destino).</p>' }))) return;
        const r = await comBotao(b, () => rpc('dfp_admin_regerar_evento', { p_id: Number(c.dataset.evento) }));
        if (!r) return;
        if (r.error) { avisoEm(c.querySelector('[data-ev-msg]'), 'erro', esc(mensagemErro(r.error))); return; }
        C.toast('Dados remontados e envio colocado na fila.', 'success'); recarregar();
      },
      'ev-descartar': (b) => {
        const c = card(b, '[data-evento]');
        c.querySelector('[data-ev-form]').innerHTML = `<form data-int-form="ev-descartar" class="grid gap-2 rounded-lg border border-rose-200 p-2" novalidate>
          <label class="${LBL}">Motivo do descarte (mínimo 10 caracteres)<textarea name="motivo" rows="2" maxlength="500" class="${INP}"></textarea></label>
          <div class="grid grid-cols-2 gap-2"><button type="button" data-int="ev-cancelar" class="${BS}">Voltar</button><button class="${BD}">Descartar o envio</button></div></form>`;
        c.querySelector('[data-ev-form] textarea').focus();
      },
      'ev-cancelar': (b) => { card(b, '[data-evento]').querySelector('[data-ev-form]').innerHTML = ''; },
      'form:ev-descartar': async (form, btn) => {
        const c = card(form, '[data-evento]'); const m = String(form.elements.motivo.value || '').trim();
        if (m.length < 10) return erroCampo(form.elements.motivo, 'Escreva o motivo com pelo menos 10 caracteres.');
        if (!(await confirmar({ titulo: 'Descartar o envio?', perigo: true, botao: 'Descartar', texto: '<p>O envio não será mais tentado. O motivo fica na trilha de auditoria. Não dá para desfazer.</p>' }))) return;
        const r = await comBotao(btn, () => rpc('dfp_admin_descartar_evento', { p_id: Number(c.dataset.evento), p_motivo: m }));
        if (!r) return;
        if (r.error) { avisoEm(c.querySelector('[data-ev-msg]'), 'erro', esc(mensagemErro(r.error))); return; }
        C.toast('Envio descartado.', 'success'); recarregar();
      },
      'ret-reaplicar': async (b) => {
        const c = card(b, '[data-retorno]');
        const r = await comBotao(b, () => rpc('dfp_admin_reaplicar_retorno', { p_entrada_id: Number(c.dataset.retorno) }));
        if (!r) return;
        if (r.error) { avisoEm(c.querySelector('[data-ret-msg]'), 'erro', esc(mensagemErro(r.error))); return; }
        const res = r.data || {};
        if (res.resultado && !['APLICADO', 'IGNORADO_DUPLICADO'].includes(res.resultado)) { avisoEm(c.querySelector('[data-ret-msg]'), 'alerta', `Ainda não foi aplicado: ${esc(res.erro || res.resultado)}.`); return; }
        C.toast('Retorno reaplicado.', 'success'); recarregar();
      },
    };
  }

  // ================================================================== ADMINISTRAÇÃO › INTEGRAÇÕES
  const estAdmin = { aba: 'painel', painel: null, presets: null, editando: null };
  function abasAdmin() {
    const ec = C.tem('integracao_ecidade'); const sei = C.tem('integracao_sei');
    const a = [['painel', 'Painel'], ['conectores', 'Conectores']];
    if (ec) a.push(['depara', 'De-para e-Cidade'], ['guia', 'Guia (manual)']);
    if (ec || C.tem('contencioso')) a.push(['parametros', 'Parâmetros da cobrança']);
    if (sei) a.push(['sei', 'SEI: descoberta e feriados']);
    return a;
  }
  async function adminView(el) {
    if (!C.tem('integracao_ecidade') && !C.tem('integracao_sei')) { el.innerHTML = ''; el.classList.add('hidden'); return; }
    el.classList.remove('hidden');
    const abas = abasAdmin();
    if (!abas.some((x) => x[0] === estAdmin.aba)) estAdmin.aba = 'painel';
    el.innerHTML = `<div class="space-y-3">
      <div class="flex flex-wrap items-center justify-between gap-2">
        <div><h3 class="text-base font-bold text-[#3d4146]">Integração e-Cidade e SEI</h3>
          <p class="text-xs text-slate-500">Lançamento do auto definitivo no e-Cidade e processos no SEI. Os segredos ficam só no servidor e no agente do município.</p></div></div>
      <div role="tablist" aria-label="Integração" class="flex gap-1.5 overflow-x-auto pb-1" id="intAdminAbas">${abas.map(([k, r]) => `<button type="button" role="tab" aria-selected="${estAdmin.aba === k}" data-int="aba-admin" data-aba="${k}"
        class="shrink-0 ${B} ${estAdmin.aba === k ? 'bg-[#3d4146] text-white' : 'bg-white border border-slate-300 text-slate-700'}">${esc(r)}</button>`).join('')}</div>
      <div id="intAdminCorpo"></div></div>`;
    ligar(el, { 'aba-admin': (b) => { estAdmin.aba = b.dataset.aba; adminView(el); } });
    const corpo = el.querySelector('#intAdminCorpo');
    if (estAdmin.aba === 'painel') return painel(corpo, { admin: true });
    if (estAdmin.aba === 'conectores') return conectoresView(corpo);
    if (estAdmin.aba === 'depara') return deparaView(corpo);
    if (estAdmin.aba === 'guia') return guiaView(corpo);
    if (estAdmin.aba === 'parametros') return parametrosView(corpo);
    if (estAdmin.aba === 'sei') return seiView(corpo);
  }

  // ------------------------------------------------------------------ conectores
  const CAMPOS = {
    ECIDADE: [
      ['dry_run', 'bool', 'Simulação: nada é gravado no e-Cidade (fica ligada até a homologação)', true],
      ['lancamento_automatico', 'bool', 'Lançar sozinho o auto definitivo (só depois da homologação)', false],
      ['instit', 'int', 'Instituição no e-Cidade (instit)'], ['coddepto', 'int', 'Departamento (coddepto)'],
      ['procdiver_padrao', 'int', 'Procedência de diversos padrão (procdiver)'], ['usuario_integracao.id_usuario', 'int', 'Usuário da integração no e-Cidade (id)'],
      ['usuario_integracao.login', 'txt', 'Login desse usuário (até 20 caracteres)'], ['valor_maximo', 'num', 'Valor máximo aceito por lançamento (R$)'],
      ['encoding', 'sel', 'Codificação do banco do e-Cidade', 'LATIN1', [['LATIN1', 'LATIN1 (padrão)'], ['UTF8', 'UTF8']]],
      ['reconciliacao_hora', 'hora', 'Hora da reconciliação diária'],
    ],
    SEI: [
      ['instancia_nome', 'txt', 'Nome da instância (aparece para os usuários)', 'SEI LESTE'],
      ['numeracao.preset', 'preset', 'Numeração dos processos', 'SEI_LESTE'],
      ['orgao.sigla', 'sigla', 'Sigla do órgão do município na instância (ex.: NIT)'],
      ['url_ws', 'url', 'Endereço do serviço do SEI (SeiWS.php) — agente ou direto'], ['url_wsdl', 'url', 'Endereço do WSDL da instância'],
      ['servico', 'txt', 'Identificação do serviço no SEI (sem a chave)'],
      ['unidade_geradora.id', 'txt', 'Unidade geradora no SEI (id)'], ['unidade_geradora.sigla', 'txt', 'Unidade geradora (sigla)'],
      ['estrategia_assinatura', 'sel', 'Assinatura', 'externo_assinado_dfp', [['externo_assinado_dfp', 'PDF assinado no DFP (gov.br/ICP) entra no SEI'], ['gerado_bloco_sei', 'Documento gerado e assinado no bloco do SEI']]],
      ['granularidade_processo', 'sel', 'Processo de cada documento', 'processo_da_demanda_ou_novo', [['processo_da_demanda_ou_novo', 'O da demanda (importada do SEI) ou um novo'], ['por_auto', 'Um processo por auto'], ['somente_anexar', 'Só anexar a processo existente'], ['por_fiscalizacao', 'Um por fiscalização']]],
      ['nivel_acesso', 'sel', 'Nível de acesso padrão', '1', [['1', 'Restrito (padrão)'], ['0', 'Público']]],
      ['hipoteses.PF', 'txt', 'Hipótese legal "Informação Pessoal" (id) — pessoa física'], ['hipoteses.PJ', 'txt', 'Hipótese legal para pessoa jurídica (id) — decida com a Controladoria'],
    ],
  };
  const SISTEMA_CHAVES = ['homologado_em', 'homologacao', 'fingerprints_aprovados', 'contrato_wsdl_sha256', 'contrato_verificado_em', 'versao_sei'];
  async function conectoresView(el, foco) {
    const alturaAntes = el.offsetHeight; el.style.minHeight = alturaAntes ? `${alturaAntes}px` : '';
    el.innerHTML = carregando;
    const { data, error } = await rpc('dfp_admin_integracao_painel', {});
    if (error) { el.innerHTML = vazio(esc(mensagemErro(error))); return; }
    estAdmin.painel = data || {};
    const lista = (data.conectores || []).filter((c) => c.sistema !== 'GENERICO');
    const sistemas = [C.tem('integracao_ecidade') && 'ECIDADE', C.tem('integracao_sei') && 'SEI'].filter(Boolean);
    el.innerHTML = `<div class="space-y-3">
      <div class="flex flex-wrap gap-2">${sistemas.map((s) => `<button type="button" data-int="con-novo" data-sistema="${s}" class="${BP}">+ Conector ${esc(SISTEMA[s])}</button>`).join('')}</div>
      <div id="intConForm"></div>
      <div class="space-y-3">${lista.map(cartaoConector).join('') || vazio('Nenhum conector do e-Cidade ou do SEI ainda. Comece pelo modo <strong>Manual</strong> (guia de implantação / pacote do SEI) e passe ao agente depois da homologação.')}</div></div>`;
    el.style.minHeight = '';
    ligar(el, acoesConectores(el));
    const alvo = foco && el.querySelector(`[data-con="${CSS.escape(foco)}"]`);
    if (alvo) alvo.scrollIntoView({ block: 'nearest' });
  }
  function cartaoConector(c) {
    const fila = c.fila || {}; const diag = c.ultimo_diagnostico;
    const bloqA = c.ativo ? [] : (c.bloqueios_ativacao || []); const bloqO = c.bloqueios_operacao || [];
    const usaSegredo = ['PULL', 'PUSH'].includes(c.modo);
    const testavel = ['PULL', 'DIRETO'].includes(c.modo) || (c.sistema === 'ECIDADE' && c.modo === 'PUSH');
    return `<div class="rounded-2xl border ${c.pausado_motivo ? 'border-rose-300' : 'border-slate-200'} bg-white p-3 text-xs space-y-2" data-con="${esc(c.id)}">
      <div class="flex flex-wrap items-start justify-between gap-2">
        <div class="min-w-0"><p class="text-sm font-extrabold text-slate-900">${esc(c.nome)}</p>
          <p class="text-slate-600">${esc(SISTEMA[c.sistema] || c.sistema)} · ${esc(MODO[c.modo] || c.modo)} · <code class="font-mono text-[10px]">${esc(c.id)}</code></p></div>
        <div class="flex flex-wrap gap-1">${c.ativo ? chip(c.sistema === 'ECIDADE' && c.dry_run ? 'Ativo — simulação' : 'Ativo', 'bg-emerald-600 text-white') : chip('Inativo')}
          ${c.homologado_em ? chip('Homologado', 'bg-sky-100 text-sky-900') : ''}${usaSegredo ? chip(c.tem_segredo ? 'Segredo gerado' : 'Sem segredo', c.tem_segredo ? 'bg-slate-100 text-slate-800' : 'bg-amber-100 text-amber-950') : ''}
          ${c.sistema === 'SEI' && c.modo === 'DIRETO' ? chip(c.tem_chave_sei ? 'Chave do SEI gravada' : 'Sem chave do SEI', c.tem_chave_sei ? 'bg-slate-100 text-slate-800' : 'bg-amber-100 text-amber-950') : ''}</div></div>
      ${c.pausado_motivo ? `<div class="rounded-lg bg-rose-50 border border-rose-300 p-2 text-rose-950"><strong>Pausado:</strong> ${esc(c.pausado_motivo)} <span class="text-rose-800">(${esc(dataHora(c.pausado_em))})</span>. Corrija no sistema externo e toque em Retomar.</div>` : ''}
      ${bloqA.length ? `<div class="rounded-lg bg-amber-50 border border-amber-200 p-2"><p class="font-extrabold text-amber-950">Para ativar falta:</p><ul class="list-disc pl-4 text-amber-950">${bloqA.map((x) => `<li>${esc(x)}</li>`).join('')}</ul></div>` : ''}
      ${c.ativo && bloqO.length ? `<div class="rounded-lg bg-slate-50 border border-slate-200 p-2"><p class="font-extrabold">Para operar de verdade${c.sistema === 'ECIDADE' ? ' (gravar no e-Cidade)' : ' (gravar no SEI)'} falta:</p><ul class="list-disc pl-4 text-slate-700">${bloqO.map((x) => `<li>${esc(x)}</li>`).join('')}</ul></div>` : ''}
      <p class="text-slate-600">${c.ultimo_contato_em ? `Último contato do agente: ${esc(dataHora(c.ultimo_contato_em))}` : (c.modo === 'PULL' ? 'O agente ainda não fez contato.' : '')}
        ${c.desvio_relogio_s != null && Math.abs(c.desvio_relogio_s) > 60 ? ` · <strong class="text-rose-800">relógio do agente fora de hora (${Number(c.desvio_relogio_s)} s)</strong>` : ''}
        ${Object.keys(fila).length ? ` · Fila: ${Object.entries(fila).map(([k, v]) => `${esc((EV_STATUS[k] || [k])[0].toLowerCase())} ${Number(v)}`).join(', ')}` : ''}</p>
      ${diag ? `<p class="${diag.ok ? 'text-emerald-800' : 'text-rose-800'} font-semibold">Último teste (${esc(dataHora(diag.recebido_em))}): ${diag.ok ? 'sem falhas' : 'com falhas — ' + esc((diag.falhas || []).join(', ') || 'veja as pendências')}${diag.versao_pacote ? ` · versão ${esc(diag.versao_pacote)}` : ''}</p>` : ''}
      ${c.homologado_em ? `<p class="text-slate-600">Homologado em ${esc(dataHora(c.homologado_em))}${getPath(c, 'config.homologacao.referencia') ? ` · ${esc(getPath(c, 'config.homologacao.referencia'))}` : ''}</p>` : ''}
      <div data-con-msg aria-live="polite"></div>
      <div class="flex flex-wrap gap-1.5">
        <button type="button" data-int="con-editar" class="${BS}">Editar</button>
        <button type="button" data-int="con-ativar" class="${c.ativo ? BS : BP}">${c.ativo ? 'Desativar' : 'Ativar'}</button>
        ${usaSegredo ? `<button type="button" data-int="con-segredo" class="${BS}">${c.tem_segredo ? 'Trocar o segredo' : 'Gerar o segredo'}</button>` : ''}
        ${c.sistema === 'SEI' && c.modo === 'DIRETO' ? `<button type="button" data-int="con-chave" class="${BS}">Chave do SEI</button>` : ''}
        ${testavel ? `<button type="button" data-int="con-testar" class="${BS}">${c.sistema === 'SEI' ? 'Testar e descobrir' : 'Testar'}</button>` : ''}
        ${c.modo !== 'MANUAL' ? `<button type="button" data-int="con-homologar" class="${BS}">${c.homologado_em ? 'Revogar homologação' : 'Registrar homologação'}</button>` : ''}
        ${c.sistema === 'ECIDADE' && c.modo !== 'MANUAL' ? `<button type="button" data-int="con-fingerprints" class="${BS}">Aprovar impressões digitais</button>` : ''}
        ${c.pausado_motivo ? `<button type="button" data-int="con-retomar" class="${BP}">Retomar</button>` : ''}
      </div><div data-con-form></div></div>`;
  }
  async function presets() {
    if (estAdmin.presets) return estAdmin.presets;
    try {
      const { data } = await C.sb().from('dfp_sei_presets').select('preset, nome, exemplo, legado, ordem').order('ordem');
      estAdmin.presets = (data || []).filter((p) => !p.legado);
    } catch (e) { estAdmin.presets = []; }
    if (!estAdmin.presets.length) estAdmin.presets = [{ preset: 'SEI_LESTE', nome: 'SEI LESTE — SEI Municípios RJ, Leste Fluminense', exemplo: 'NIT-050133/000334/2026' }];
    return estAdmin.presets;
  }
  async function formConector(sistema, c) {
    const cfg = (c && c.config) || {};
    const pres = sistema === 'SEI' ? await presets() : [];
    const modo = (c && c.modo) || MODOS_DE[sistema][0];
    const campo = ([k, tipo, rot, padrao, opcoes]) => {
      let v = getPath(cfg, k); if (v === undefined && !c) v = padrao;
      const nome = `cfg.${k}`;
      if (tipo === 'bool') return `<label class="col-span-2 flex items-start gap-2 min-h-[44px] text-xs font-bold text-slate-700"><input type="checkbox" name="${nome}" ${v === true || v === 'true' ? 'checked' : ''} class="w-5 h-5 mt-0.5 shrink-0" /> ${esc(rot)}</label>`;
      if (tipo === 'sel' || tipo === 'preset') {
        const ops = tipo === 'preset' ? pres.map((p) => [p.preset, `${p.nome} (ex.: ${p.exemplo})`]) : opcoes;
        return `<label class="col-span-2 ${LBL}">${esc(rot)}<select name="${nome}" class="${INP}">${ops.map(([o, r]) => `<option value="${esc(o)}" ${String(v) === o ? 'selected' : ''}>${esc(r)}</option>`).join('')}</select></label>`;
      }
      const it = { int: 'inputmode="numeric"', num: 'inputmode="decimal"', hora: 'type="time"', url: 'type="url" placeholder="https://…"', sigla: 'autocapitalize="characters" maxlength="10"', txt: 'maxlength="200"' }[tipo] || '';
      return `<label class="${tipo === 'url' || tipo === 'txt' ? 'col-span-2' : ''} ${LBL}">${esc(rot)}<input name="${nome}" ${it} value="${esc(v == null ? '' : v)}" class="${INP} ${tipo === 'url' ? 'font-mono' : ''}" /></label>`;
    };
    const conhecidas = new Set(CAMPOS[sistema].map((x) => x[0].split('.')[0]));
    const resto = {}; Object.keys(cfg).forEach((k) => { if (!conhecidas.has(k) && !SISTEMA_CHAVES.includes(k)) resto[k] = cfg[k]; });
    CAMPOS[sistema].forEach(([k]) => { const top = k.split('.')[0]; if (k.includes('.') && cfg[top] && typeof cfg[top] === 'object') { const sub = { ...cfg[top] }; delete sub[k.split('.')[1]]; CAMPOS[sistema].filter((x) => x[0].startsWith(top + '.')).forEach((x) => delete sub[x[0].split('.')[1]]); if (Object.keys(sub).length) resto[top] = sub; } });
    return `<form data-int-form="conector" data-sistema="${esc(sistema)}" ${c ? `data-id="${esc(c.id)}"` : ''} class="grid grid-cols-2 gap-2 rounded-2xl border-2 border-[#3d4146] bg-white p-3" novalidate>
      <p class="col-span-2 text-sm font-extrabold text-[#3d4146]">${c ? 'Editar' : 'Novo'} conector — ${esc(SISTEMA[sistema])}</p>
      <label class="col-span-2 ${LBL}">Nome *<input name="nome" required maxlength="120" value="${esc(c ? c.nome : (sistema === 'SEI' ? 'SEI LESTE' : 'e-Cidade da Prefeitura'))}" class="${INP}" /></label>
      <label class="col-span-2 ${LBL}">Como o DFP fala com o ${sistema === 'SEI' ? 'SEI' : 'e-Cidade'}? *<select name="modo" data-int-change="modo" class="${INP}">${MODOS_DE[sistema].map((m) => `<option value="${m}" ${m === modo ? 'selected' : ''}>${esc(MODO[m])}${m === 'MANUAL' ? ' — recomendado para começar' : m === 'PUSH' && sistema === 'SEI' ? ' (legado)' : ''}</option>`).join('')}</select></label>
      <label class="col-span-2 ${LBL} ${modo === 'PUSH' ? '' : 'hidden'}" data-so-push>Endereço do middleware (HTTPS)<input name="endpoint_url" type="url" value="${esc((c && c.endpoint_url) || '')}" placeholder="https://…" class="${INP} font-mono" /></label>
      ${CAMPOS[sistema].map(campo).join('')}
      <details class="col-span-2 rounded-lg border border-slate-200"><summary class="min-h-[44px] px-2 flex items-center cursor-pointer text-xs font-bold">Configuração avançada (JSON) — demais parâmetros</summary>
        <div class="p-2 space-y-1"><p class="text-[11px] text-slate-600">Ex.: séries, tipos de processo, unidades de destino, janela de lançamento. Nunca coloque senha, chave ou segredo aqui.</p>
        <textarea name="avancado" rows="5" spellcheck="false" class="${INP} font-mono text-xs">${esc(Object.keys(resto).length ? JSON.stringify(resto, null, 2) : '')}</textarea></div></details>
      <label class="col-span-2 flex items-start gap-2 min-h-[44px] text-xs font-bold text-slate-700"><input type="checkbox" name="ativo" ${c && c.ativo ? 'checked' : ''} class="w-5 h-5 mt-0.5 shrink-0" /> Ativo${sistema === 'ECIDADE' ? ' (com a simulação ligada, nada é gravado no e-Cidade)' : ''}</label>
      <div data-con-form-msg class="col-span-2" aria-live="polite"></div>
      <div class="col-span-2 grid grid-cols-2 gap-2"><button type="button" data-int="con-form-fechar" class="${BS}">Cancelar</button><button class="${BP}">Salvar conector</button></div></form>`;
  }
  function lerConector(form) {
    const sistema = form.dataset.sistema; const v = (n) => String((form.elements[n] || {}).value || '').trim();
    if (v('nome').length < 3) return erroCampo(form.elements.nome, 'Dê um nome ao conector (mínimo 3 caracteres).');
    let cfg = {};
    if (v('avancado')) {
      try { cfg = JSON.parse(v('avancado')); } catch (e) { return erroCampo(form.elements.avancado, 'O JSON da configuração avançada está mal formado: confira vírgulas, aspas e chaves.'); }
      if (!cfg || typeof cfg !== 'object' || Array.isArray(cfg)) return erroCampo(form.elements.avancado, 'A configuração avançada deve ser um objeto JSON { … }.');
    }
    for (const [k, tipo, rot] of CAMPOS[sistema]) {
      const el = form.elements[`cfg.${k}`]; if (!el) continue;
      if (tipo === 'bool') { setPath(cfg, k, !!el.checked); continue; }
      const t = String(el.value || '').trim();
      if (!t) { setPath(cfg, k, ''); continue; }
      if (tipo === 'int') { if (!/^\d{1,12}$/.test(t)) return erroCampo(el, `${rot}: só números.`); setPath(cfg, k, Number(t)); }
      else if (tipo === 'num') { const n = numeroBR(t); if (!(n > 0)) return erroCampo(el, `${rot}: valor em reais, ex.: 50.000,00.`); setPath(cfg, k, n); }
      else if (tipo === 'url') { if (!/^https?:\/\/\S+$/.test(t)) return erroCampo(el, 'Endereço deve começar com https://'); setPath(cfg, k, t); }
      else if (tipo === 'sigla') { if (!/^[A-Za-z][A-Za-z0-9]{1,9}$/.test(t)) return erroCampo(el, 'Sigla do órgão: letras e dígitos, ex.: NIT.'); setPath(cfg, k, t.toUpperCase()); }
      else setPath(cfg, k, t);
    }
    if (sistema === 'SEI' && v('modo') === 'DIRETO' && v('cfg.url_ws') && !/^https:\/\//.test(v('cfg.url_ws'))) return erroCampo(form.elements['cfg.url_ws'], 'No modo direto o endereço do SEI precisa ser HTTPS.');
    if (v('modo') === 'PUSH' && !/^https:\/\/\S+$/.test(v('endpoint_url'))) return erroCampo(form.elements.endpoint_url, 'Informe o endereço HTTPS do middleware.');
    const p = { sistema, modo: v('modo'), tipo: sistema, nome: v('nome'), ativo: !!form.elements.ativo.checked, config: cfg };
    if (form.dataset.id) p.id = form.dataset.id;
    if (v('modo') === 'PUSH') p.endpoint_url = v('endpoint_url');
    return p;
  }
  function acoesConectores(el) {
    const card = (b) => b.closest('[data-con]');
    const con = (b) => ((estAdmin.painel || {}).conectores || []).find((x) => x.id === card(b).dataset.con) || {};
    const msg = (b, tipo, html) => avisoEm(card(b).querySelector('[data-con-msg]'), tipo, html);
    // cartão em que o usuário mexeu: continua na tela depois de recarregar (ouvinte único por elemento)
    if (!el.dataset.conFocoLigado) {
      el.dataset.conFocoLigado = '1';
      el.addEventListener('click', (ev) => { const c = ev.target.closest('[data-con]'); if (c) el.dataset.conFoco = c.dataset.con; }, { capture: true });
    }
    const recarregar = (foco) => conectoresView(el, foco || el.dataset.conFoco);
    return {
      'con-novo': async (b) => { const box = el.querySelector('#intConForm'); box.innerHTML = await formConector(b.dataset.sistema, null); box.scrollIntoView({ block: 'nearest' }); box.querySelector('input[name=nome]').focus(); },
      'con-editar': async (b) => { const c = con(b); const box = card(b).querySelector('[data-con-form]'); box.innerHTML = await formConector(c.sistema, c); box.querySelector('input[name=nome]').focus(); },
      'con-form-fechar': (b) => { b.closest('form').remove(); },
      'change:modo': (s) => { const f = s.closest('form'); f.querySelector('[data-so-push]').classList.toggle('hidden', s.value !== 'PUSH'); },
      'form:conector': async (form, btn) => {
        const p = lerConector(form); if (!p) return;
        const r = await comBotao(btn, () => rpc('dfp_admin_salvar_conector', { p, p_segredo: null }), 'Salvando…');
        if (!r) return;
        if (r.error) { avisoEm(form.querySelector('[data-con-form-msg]'), 'erro', esc(mensagemErro(r.error))); return; }
        const d = r.data || {};
        C.toast(`Conector salvo${d.ativo ? ' e ativo' : ''}.`, 'success');
        for (const a of d.avisos || []) C.toast(a, 'warning');
        await recarregar(d.id);
        const novo = el.querySelector(`[data-con="${CSS.escape(d.id)}"]`);
        if (novo && !p.id && ['PULL', 'PUSH'].includes(d.modo)) avisoEm(novo.querySelector('[data-con-msg]'), 'info', 'Próximo passo: toque em <strong>Gerar o segredo</strong> e configure o agente do município com ele; depois ative o conector (em simulação) e use <strong>Testar</strong>.');
      },
      'con-ativar': async (b) => {
        const c = con(b);
        if (c.ativo && !(await confirmar({ titulo: 'Desativar o conector?', botao: 'Desativar', texto: '<p>Os envios param até você ativar de novo. Nada do que já foi enviado se perde.</p>' }))) return;
        const r = await comBotao(b, () => rpc('dfp_admin_salvar_conector', { p: { id: c.id, ativo: !c.ativo }, p_segredo: null }));
        if (!r) return;
        if (r.error) { msg(b, 'erro', esc(mensagemErro(r.error))); return; }
        C.toast(c.ativo ? 'Conector desativado.' : 'Conector ativado.', 'success'); recarregar();
      },
      'con-segredo': async (b) => {
        const c = con(b);
        if (c.tem_segredo && !(await confirmar({ titulo: 'Trocar o segredo?', botao: 'Gerar segredo novo', texto: '<p>O segredo atual continua aceito por 24 horas — troque no agente do município nesse prazo.</p>' }))) return;
        const r = await comBotao(b, () => rpc('dfp_admin_rotacionar_segredo', { p_conector: c.id }), 'Gerando…');
        if (!r) return;
        if (r.error) { msg(b, 'erro', esc(mensagemErro(r.error))); return; }
        await mostrarSegredo(r.data.segredo, c.id, r.data.anterior_valido_ate);
        recarregar();
      },
      'con-chave': (b) => {
        const c = con(b);
        card(b).querySelector('[data-con-form]').innerHTML = `<form data-int-form="chave" class="grid gap-2 rounded-lg border border-slate-200 p-2" novalidate>
          <p class="text-[11px] text-slate-600">Chave de acesso do serviço no SEI (modo direto). Fica no cofre do servidor e nunca volta à tela.${c.tem_chave_sei ? ' Já há uma chave gravada: informe outra para trocar.' : ''}</p>
          <label class="${LBL}">Chave de acesso<input name="chave" type="password" autocomplete="new-password" maxlength="512" class="${INP} font-mono" /></label>
          <div class="grid grid-cols-2 gap-2">${c.tem_chave_sei ? `<button type="button" data-int="con-chave-remover" class="${BD}">Remover a chave</button>` : `<button type="button" data-int="con-form-fechar" class="${BS}">Cancelar</button>`}<button class="${BP}">Gravar a chave</button></div></form>`;
        card(b).querySelector('[data-con-form] input').focus();
      },
      'form:chave': async (form, btn) => {
        const k = String(form.elements.chave.value || '');
        if (k.length < 8 || /\s/.test(k)) return erroCampo(form.elements.chave, 'A chave tem pelo menos 8 caracteres, sem espaços.');
        const r = await comBotao(btn, () => rpc('dfp_admin_salvar_chave_sei', { p_conector: card(form).dataset.con, p_chave: k }), 'Gravando…');
        form.elements.chave.value = '';
        if (!r) return;
        if (r.error) { avisoEm(card(form).querySelector('[data-con-msg]'), 'erro', esc(mensagemErro(r.error))); return; }
        C.toast(r.data.armazenamento === 'vault' ? 'Chave gravada no cofre do servidor.' : 'Chave gravada no servidor.', 'success'); recarregar();
      },
      'con-chave-remover': async (b) => {
        if (!(await confirmar({ titulo: 'Remover a chave do SEI?', perigo: true, botao: 'Remover', texto: '<p>Sem a chave, o modo direto não fala mais com o SEI.</p>' }))) return;
        const r = await comBotao(b, () => rpc('dfp_admin_salvar_chave_sei', { p_conector: card(b).dataset.con, p_chave: null }));
        if (!r) return;
        if (r.error) { msg(b, 'erro', esc(mensagemErro(r.error))); return; }
        C.toast('Chave do SEI removida.', 'success'); recarregar();
      },
      'con-testar': async (b) => {
        const r = await comBotao(b, () => rpc('dfp_admin_solicitar_diagnostico', { p_conector: card(b).dataset.con }), 'Pedindo…');
        if (!r) return;
        if (r.error) { msg(b, 'erro', esc(mensagemErro(r.error))); return; }
        msg(b, 'ok', r.data.ja_pendente ? 'Já há um teste pedido: o resultado aparece aqui quando o agente responder.' : 'Teste pedido ao agente. O resultado aparece aqui em alguns minutos (toque em Atualizar no Painel).');
      },
      'con-homologar': (b) => {
        const c = con(b);
        if (c.homologado_em) {
          return (async () => {
            if (!(await confirmar({ titulo: 'Revogar a homologação?', perigo: true, botao: 'Revogar', texto: `<p>${c.sistema === 'ECIDADE' ? 'O e-Cidade volta à simulação: nada é gravado de verdade.' : 'A gravação no SEI é suspensa.'}</p>` }))) return;
            const r = await comBotao(b, () => rpc('dfp_admin_homologar_conector', { p_conector: c.id, p_ata: null }));
            if (!r) return;
            if (r.error) { msg(b, 'erro', esc(mensagemErro(r.error))); return; }
            C.toast('Homologação revogada.', 'success'); recarregar();
          })();
        }
        card(b).querySelector('[data-con-form]').innerHTML = `<form data-int-form="homologar" class="grid grid-cols-2 gap-2 rounded-lg border border-slate-200 p-2" novalidate>
          <p class="col-span-2 text-[11px] text-slate-600">Registre a ata da homologação (Fazenda + Procuradoria + TI). ${c.sistema === 'ECIDADE' ? 'Exige o último teste do agente sem falhas.' : 'Exige o teste de contrato do WSDL (Testar e descobrir).'}</p>
          <label class="col-span-2 ${LBL}">Referência da ata *<input name="referencia" maxlength="200" placeholder="Ata nº 12/2026" class="${INP}" /></label>
          <label class="${LBL}">Data da ata *<input name="data" type="date" max="${esc(C.hoje())}" class="${INP}" /></label>
          <label class="${LBL}">Participantes<input name="participantes" maxlength="300" placeholder="Fazenda, Procuradoria, TI" class="${INP}" /></label>
          <div class="col-span-2 grid grid-cols-2 gap-2"><button type="button" data-int="con-form-fechar" class="${BS}">Cancelar</button><button class="${BP}">Registrar homologação</button></div></form>`;
        card(b).querySelector('[data-con-form] input').focus();
      },
      'form:homologar': async (form, btn) => {
        const v = (n) => String(form.elements[n].value || '').trim();
        if (v('referencia').length < 3) return erroCampo(form.elements.referencia, 'Informe a referência da ata (ex.: Ata nº 12/2026).');
        if (!/^\d{4}-\d{2}-\d{2}$/.test(v('data'))) return erroCampo(form.elements.data, 'Informe a data da ata.');
        if (v('data') > C.hoje()) return erroCampo(form.elements.data, 'A data da ata não pode estar no futuro.');
        const r = await comBotao(btn, () => rpc('dfp_admin_homologar_conector', { p_conector: card(form).dataset.con, p_ata: { referencia: v('referencia'), data: v('data'), participantes: v('participantes') } }));
        if (!r) return;
        if (r.error) { avisoEm(card(form).querySelector('[data-con-msg]'), 'erro', esc(mensagemErro(r.error))); return; }
        C.toast('Homologação registrada.', 'success'); recarregar();
      },
      'con-fingerprints': (b) => {
        card(b).querySelector('[data-con-form]').innerHTML = `<form data-int-form="fingerprints" class="grid gap-2 rounded-lg border border-slate-200 p-2" novalidate>
          <p class="text-[11px] text-slate-600">Aprova as impressões digitais das funções oficiais do e-Cidade do último teste. Faça isso só depois de rodar a bateria de homologação na versão atual do e-Cidade.</p>
          <label class="${LBL}">Bateria de homologação executada (mínimo 15 caracteres)<textarea name="justificativa" rows="2" maxlength="500" class="${INP}"></textarea></label>
          <div class="grid grid-cols-2 gap-2"><button type="button" data-int="con-form-fechar" class="${BS}">Cancelar</button><button class="${BP}">Aprovar</button></div></form>`;
        card(b).querySelector('[data-con-form] textarea').focus();
      },
      'form:fingerprints': async (form, btn) => {
        const j = String(form.elements.justificativa.value || '').trim();
        if (j.length < 15) return erroCampo(form.elements.justificativa, 'Descreva a bateria executada (mínimo 15 caracteres).');
        const r = await comBotao(btn, () => rpc('dfp_admin_aprovar_fingerprints', { p_conector: card(form).dataset.con, p_justificativa: j }));
        if (!r) return;
        if (r.error) { avisoEm(card(form).querySelector('[data-con-msg]'), 'erro', esc(mensagemErro(r.error))); return; }
        C.toast('Impressões digitais aprovadas.', 'success'); recarregar();
      },
      'con-retomar': async (b) => {
        const r = await comBotao(b, () => rpc('dfp_admin_retomar_conector', { p_conector: card(b).dataset.con }));
        if (!r) return;
        if (r.error) { msg(b, 'erro', esc(mensagemErro(r.error))); return; }
        C.toast('Conector retomado.', 'success'); recarregar();
      },
    };
  }

  // ------------------------------------------------------------------ de-para do e-Cidade
  async function deparaView(el, manter = false) {
    aguardando(el, manter);
    const [m, d] = await Promise.all([rpc('dfp_admin_ecidade_mapa_listar', {}),
      C.sb().from('tenant_lei_dispositivos').select('id, rotulo, texto').eq('status_validacao', 'ativo').order('ordem').limit(400).then((x) => x, () => ({ data: [] }))]);
    el.removeAttribute('aria-busy');
    if (m.error) { el.innerHTML = vazio(esc(mensagemErro(m.error))); return; }
    const disp = (d && d.data) || [];
    const linhas = m.data || [];
    const podeEditar = admin();
    el.innerHTML = `<div class="space-y-3">
      <p class="text-xs text-slate-600">Para cada infração, a procedência (procdiver) e a receita esperada no e-Cidade. A linha <strong>*</strong> vale para as infrações sem linha própria. A Fazenda confirma os códigos.</p>
      ${podeEditar ? `<form data-int-form="depara" class="grid grid-cols-2 gap-2 rounded-2xl border border-slate-200 bg-white p-3" novalidate>
        <p class="col-span-2 text-sm font-extrabold text-[#3d4146]">Nova linha do de-para</p>
        <label class="col-span-2 ${LBL}">Infração *<select name="chave_infracao" class="${INP}"><option value="*">* (todas as infrações sem linha própria)</option>${disp.map((x) => `<option value="${esc(x.id)}">${esc(x.rotulo)} — ${esc(String(x.texto || '').slice(0, 70))}</option>`).join('')}</select></label>
        <label class="col-span-2 ${LBL}">Descrição<input name="descricao" maxlength="200" class="${INP}" /></label>
        <label class="${LBL}">Modo<select name="modo_lancamento" class="${INP}"><option value="DIVERSOS">Diversos (padrão)</option><option value="AUTO_FISCAL_LEGADO">Auto fiscal (legado)</option></select></label>
        <label class="${LBL}">Procedência (procdiver) *<input name="procdiver" inputmode="numeric" class="${INP}" /></label>
        <label class="${LBL}">Receita esperada<input name="receita_esperada" inputmode="numeric" class="${INP}" /></label>
        <label class="${LBL}">Procedência da dívida esperada<input name="proced_divida_esperada" inputmode="numeric" class="${INP}" /></label>
        <label class="${LBL}">Vigente a partir de<input name="vigencia_inicio" type="date" class="${INP}" /></label>
        <label class="${LBL}">Vigente até (opcional)<input name="vigencia_fim" type="date" class="${INP}" /></label>
        <div data-depara-msg class="col-span-2" aria-live="polite"></div>
        <button class="col-span-2 ${BP}">Salvar linha</button></form>` : '<p class="text-xs text-slate-500">Só o administrador altera o de-para.</p>'}
      <div class="space-y-2">${linhas.map((x) => `<div class="rounded-xl border ${x.ativo ? 'border-slate-200 bg-white' : 'border-slate-200 bg-slate-50 opacity-70'} p-3 text-xs space-y-1" data-mapa="${esc(x.id)}">
          <p class="font-extrabold">${x.chave_infracao === '*' ? '* Todas as infrações' : esc(x.dispositivo || x.chave_infracao)} ${x.ativo ? '' : chip('Desativada')}</p>
          ${x.descricao ? `<p class="text-slate-600">${esc(x.descricao)}</p>` : ''}
          <p class="text-slate-700">${esc(x.modo_lancamento === 'DIVERSOS' ? 'Diversos' : 'Auto fiscal')} · procdiver ${esc(x.procdiver ?? '—')} · receita ${esc(x.receita_esperada ?? '—')} · vigência ${esc(dataBR(x.vigencia_inicio))}${x.vigencia_fim ? ' a ' + esc(dataBR(x.vigencia_fim)) : ''}</p>
          <div data-mapa-msg aria-live="polite"></div>
          ${podeEditar && x.ativo ? `<button type="button" data-int="mapa-remover" class="${BD}">Desativar</button>` : ''}</div>`).join('') || vazio('Nenhuma linha no de-para. Sem ele, o lançamento fica pendente ("Infração sem receita/procedência mapeada").')}</div></div>`;
    ligar(el, {
      'form:depara': async (form, btn) => {
        const v = (n) => String((form.elements[n] || {}).value || '').trim();
        const p = { chave_infracao: v('chave_infracao') || '*', descricao: v('descricao'), modo_lancamento: v('modo_lancamento') };
        for (const k of ['procdiver', 'receita_esperada', 'proced_divida_esperada']) {
          if (!v(k)) continue;
          if (!/^\d{1,9}$/.test(v(k))) return erroCampo(form.elements[k], 'Código do e-Cidade: só números.');
          p[k] = Number(v(k));
        }
        if (p.modo_lancamento === 'DIVERSOS' && p.procdiver == null) return erroCampo(form.elements.procdiver, 'Informe a procedência de diversos (procdiver).');
        if (v('vigencia_inicio')) p.vigencia_inicio = v('vigencia_inicio');
        if (v('vigencia_fim')) { if (v('vigencia_inicio') && v('vigencia_fim') < v('vigencia_inicio')) return erroCampo(form.elements.vigencia_fim, 'O fim da vigência é antes do início.'); p.vigencia_fim = v('vigencia_fim'); }
        const r = await comBotao(btn, () => rpc('dfp_admin_ecidade_mapa_salvar', { p }), 'Salvando…');
        if (!r) return;
        if (r.error && r.error.code === '23505') return erroCampo(form.elements.vigencia_inicio, 'Já há uma linha desta infração começando nesta data: informe a data em que a nova procedência passa a valer.');
        if (r.error) { avisoEm(form.querySelector('[data-depara-msg]'), 'erro', esc(mensagemErro(r.error))); return; }
        C.toast('Linha do de-para salva.', 'success'); deparaView(el, true);
      },
      'mapa-remover': async (b) => {
        const c = b.closest('[data-mapa]');
        const motivo = await pedirTexto('Desativar a linha do de-para?', 'Motivo (mínimo 10 caracteres)', 10);
        if (!motivo) return;
        const r = await comBotao(b, () => rpc('dfp_admin_ecidade_mapa_remover', { p_id: Number(c.dataset.mapa), p_motivo: motivo }));
        if (!r) return;
        if (r.error) { avisoEm(c.querySelector('[data-mapa-msg]'), 'erro', esc(mensagemErro(r.error))); return; }
        C.toast('Linha desativada.', 'success'); deparaView(el, true);
      },
    });
  }
  // pergunta um texto obrigatório (motivo) num diálogo
  function pedirTexto(titulo, rotulo, minimo) {
    return new Promise((ok) => {
      const fundo = document.createElement('div');
      fundo.id = 'intPedirTexto';
      fundo.className = 'fixed inset-0 z-[95] bg-slate-900/70 flex items-end sm:items-center justify-center sm:p-4';
      fundo.setAttribute('role', 'dialog'); fundo.setAttribute('aria-modal', 'true');
      fundo.innerHTML = `<form class="w-full sm:max-w-md bg-white rounded-t-2xl sm:rounded-2xl p-4 space-y-3 shadow-xl" novalidate>
        <h3 class="text-base font-extrabold">${esc(titulo)}</h3>
        <label class="${LBL}">${esc(rotulo)}<textarea name="t" rows="3" maxlength="500" class="${INP}"></textarea></label>
        <div class="grid grid-cols-2 gap-2"><button type="button" data-nao class="${BS} min-h-[48px]">Cancelar</button><button class="${BD} min-h-[48px]">Confirmar</button></div></form>`;
      const fim = (v) => { fundo.remove(); ok(v); };
      fundo.querySelector('[data-nao]').addEventListener('click', () => fim(''));
      fundo.querySelector('form').addEventListener('submit', (ev) => {
        ev.preventDefault(); const t = String(ev.target.elements.t.value || '').trim();
        if (t.length < minimo) { erroCampo(ev.target.elements.t, `Escreva pelo menos ${minimo} caracteres.`); return; }
        fim(t);
      });
      fundo.addEventListener('keydown', (ev) => { if (ev.key === 'Escape') fim(''); });
      document.body.appendChild(fundo);
      fundo.querySelector('textarea').focus();
    });
  }

  // ------------------------------------------------------------------ guia de implantação (e-Cidade em modo manual)
  async function guiaView(el) {
    el.innerHTML = carregando;
    const { data, error } = await rpc('dfp_ecidade_guia_implantacao', {});
    if (error) { el.innerHTML = vazio(esc(mensagemErro(error))); return; }
    const itens = data.itens || [];
    const texto = (x) => [`Auto ${x.numero} (versão ${x.versao})`, `CPF/CNPJ: ${x.cpf_cnpj || ''}`, `Nome: ${x.nome || ''}`, x.numcgm_conhecido ? `CGM: ${x.numcgm_conhecido}` : '',
      `Procedência (procdiver): ${x.procdiver ?? ''}`, x.receita ? `Receita esperada: ${x.receita}` : '', `Valor: ${x.valor ?? ''}`, `Vencimento: ${dataBR(x.vencimento)}`,
      `Data de operação: ${dataBR(x.data_operacao)}`, `Observação (com o marcador): ${x.observacao || ''}`, x.processo_sei ? `Processo SEI: ${x.processo_sei}` : ''].filter(Boolean).join('\n');
    el.innerHTML = `<div class="space-y-3">
      <div class="rounded-xl bg-sky-50 border border-sky-200 p-3 text-xs text-sky-950"><p class="font-extrabold">Como lançar à mão no e-Cidade</p><p>${esc(data.instrucao || '')}</p></div>
      ${itens.length ? `<button type="button" data-int="guia-baixar" class="${BP}">Baixar a guia (${itens.length} auto(s))</button>` : ''}
      <div class="space-y-2">${itens.map((x, i) => x.erro ? `<div class="rounded-xl border border-rose-200 bg-rose-50 p-3 text-xs"><p class="font-extrabold">Auto ${esc(x.numero)}</p><p class="text-rose-900">Falta: ${esc(x.erro.mensagem || x.erro.codigo)}</p></div>`
        : `<div class="rounded-xl border border-slate-200 bg-white p-3 text-xs space-y-1" data-guia="${i}">
          <p class="font-extrabold text-sm">Auto ${esc(x.numero)} · ${esc(brl(x.valor))}</p>
          <p>${esc(x.nome || '')} · ${esc(x.cpf_cnpj || '')}${x.numcgm_conhecido ? ` · CGM ${esc(x.numcgm_conhecido)}` : ''}</p>
          <p>procdiver ${esc(x.procdiver ?? '—')} · vencimento ${esc(dataBR(x.vencimento))} · operação ${esc(dataBR(x.data_operacao))}</p>
          <p class="font-mono text-[11px] break-all bg-slate-50 rounded p-1.5">${esc(x.observacao || '')}</p>
          <div class="flex flex-wrap gap-1.5"><button type="button" data-int="guia-copiar" class="${BS}">Copiar os dados</button>
            <button type="button" data-int="abrir-doc" data-doc="${esc(x.documento_id)}" class="${BS}">Abrir o auto (informar o numpre)</button></div></div>`).join('')
        || vazio('Nenhum auto definitivo aguardando lançamento manual.')}</div></div>`;
    ligar(el, {
      'guia-copiar': (b) => { const x = itens[Number(b.closest('[data-guia]').dataset.guia)]; C.copiar(texto(x)); C.toast('Dados copiados: cole na tela Diversos › Inclusão do e-Cidade.', 'success'); },
      'guia-baixar': () => { C.baixarTexto(`guia-ecidade-${C.hoje()}.txt`, [data.instrucao || '', '', ...itens.filter((x) => !x.erro).map((x) => texto(x) + '\n')].join('\n')); },
      'abrir-doc': (b) => C.abrirDocumento(b.dataset.doc, b),
    });
  }

  // ------------------------------------------------------------------ parâmetros jurídicos da cobrança
  const FUNDAMENTOS = [['lei_posturas', 'Lei de posturas (fundamento do auto)'], ['lei_processo_administrativo', 'Lei do processo administrativo'],
    ['artigo_defesa', 'Artigo da defesa'], ['artigo_recurso', 'Artigo do recurso'], ['artigo_pagamento', 'Artigo do pagamento'],
    ['lei_encargos', 'Lei dos encargos do crédito não tributário (sem ela o lançamento real não liga)'], ['lei_prescricao_intercorrente', 'Lei municipal da prescrição intercorrente'],
    ['ato_orgao_inscricao', 'Ato do órgão competente para inscrever em dívida'], ['parecer_procuradoria', 'Parecer da Procuradoria']];
  const PRAZOS = [['recurso_dias', 'Prazo de recurso (dias)', 1, 90], ['instancias', 'Instâncias administrativas (1 ou 2)', 1, 2], ['pagamento_dias', 'Prazo de pagamento (dias)', 1, 365],
    ['carencia_protocolo_dias_uteis', 'Carência para defesas postadas no prazo (dias úteis)', 0, 30], ['alerta_parado_dias', 'Alerta de processo parado (dias)', 30, 3650]];
  const PRAZOS_BOOL = [['recurso_uteis', 'Prazo de recurso em dias úteis'], ['termo_revelia', 'A lei exige termo de revelia'], ['tempestividade_pela_postagem', 'Defesa vale pela data da postagem (Correios)'],
    ['recurso_oficio', 'Recurso de ofício (reexame) quando a decisão favorece o autuado']];
  async function parametrosView(el) {
    el.innerHTML = carregando;
    const { data, error } = await rpc('dfp_cobranca_parametros', {});
    if (error) { el.innerHTML = vazio(esc(mensagemErro(error))); return; }
    const p = data || {}; const f = p.fundamento || {}; const z = p.prazos || {}; const pode = admin();
    const dis = pode ? '' : 'disabled';
    el.innerHTML = `<form data-int-form="parametros" class="space-y-3" novalidate>
      ${(p.pendencias_configuracao || []).length ? `<div class="rounded-xl bg-amber-50 border border-amber-300 p-3 text-xs text-amber-950"><p class="font-extrabold">Falta configurar:</p><ul class="list-disc pl-4">${p.pendencias_configuracao.map((x) => `<li>${esc(x)}</li>`).join('')}</ul></div>` : '<p class="text-xs text-emerald-800 font-bold">Parâmetros essenciais preenchidos.</p>'}
      <fieldset class="rounded-xl border border-slate-200 bg-white p-3 grid grid-cols-1 sm:grid-cols-2 gap-2"><legend class="px-1 text-sm font-extrabold text-[#3d4146]">Fundamento legal</legend>
        ${FUNDAMENTOS.map(([k, r]) => `<label class="${LBL}">${esc(r)}<input name="f.${k}" maxlength="300" value="${esc(f[k] || '')}" ${dis} class="${INP}" /></label>`).join('')}</fieldset>
      <fieldset class="rounded-xl border border-slate-200 bg-white p-3 grid grid-cols-2 gap-2"><legend class="px-1 text-sm font-extrabold text-[#3d4146]">Prazos</legend>
        ${PRAZOS.map(([k, r, a, b]) => `<label class="${LBL}">${esc(r)}<input name="z.${k}" type="number" min="${a}" max="${b}" value="${esc(z[k] ?? '')}" ${dis} class="${INP}" /></label>`).join('')}
        <label class="${LBL}">Prescrição intercorrente (dias; só com a lei)<input name="z.prescricao_intercorrente_dias" type="number" min="30" max="3650" value="${esc(z.prescricao_intercorrente_dias ?? '')}" ${dis} class="${INP}" /></label>
        ${PRAZOS_BOOL.map(([k, r]) => `<label class="col-span-2 flex items-start gap-2 min-h-[44px] text-xs font-bold text-slate-700"><input type="checkbox" name="z.${k}" ${z[k] ? 'checked' : ''} ${dis} class="w-5 h-5 mt-0.5 shrink-0" /> ${esc(r)}</label>`).join('')}</fieldset>
      <fieldset class="rounded-xl border border-slate-200 bg-white p-3 space-y-2"><legend class="px-1 text-sm font-extrabold text-[#3d4146]">Proteção de dados</legend>
        <label class="flex items-start gap-2 min-h-[44px] text-xs font-bold text-slate-700"><input type="checkbox" name="lgpd.compartilhamento_registrado" ${(p.lgpd || {}).compartilhamento_registrado ? 'checked' : ''} ${dis} class="w-5 h-5 mt-0.5 shrink-0" /> O compartilhamento de dados com o e-Cidade está registrado (LGPD)</label></fieldset>
      <div data-par-msg aria-live="polite"></div>
      ${pode ? `<button class="w-full ${BP} min-h-[48px] text-sm">Salvar parâmetros</button>` : '<p class="text-xs text-slate-500">Só o administrador altera os parâmetros.</p>'}</form>`;
    ligar(el, {
      'form:parametros': async (form, btn) => {
        const out = { fundamento: {}, prazos: {}, lgpd: {} };
        for (const [k] of FUNDAMENTOS) out.fundamento[k] = String(form.elements['f.' + k].value || '').trim();
        for (const [k, r, a, b] of PRAZOS) {
          const el2 = form.elements['z.' + k]; const t = String(el2.value || '').trim();
          if (!t) continue;
          const n = Number(t); if (!Number.isInteger(n) || n < a || n > b) return erroCampo(el2, `${r}: entre ${a} e ${b}.`);
          out.prazos[k] = n;
        }
        const pi = String(form.elements['z.prescricao_intercorrente_dias'].value || '').trim();
        if (pi) { if (!out.fundamento.lei_prescricao_intercorrente) return erroCampo(form.elements['f.lei_prescricao_intercorrente'], 'O prazo de prescrição intercorrente só vale com a lei municipal que o prevê.'); out.prazos.prescricao_intercorrente_dias = Number(pi); }
        else out.prazos.prescricao_intercorrente_dias = null;
        for (const [k] of PRAZOS_BOOL) out.prazos[k] = !!form.elements['z.' + k].checked;
        out.lgpd.compartilhamento_registrado = !!form.elements['lgpd.compartilhamento_registrado'].checked;
        const r = await comBotao(btn, () => rpc('dfp_admin_salvar_cobranca', { p: out }), 'Salvando…');
        if (!r) return;
        if (r.error) { avisoEm(form.querySelector('[data-par-msg]'), 'erro', esc(mensagemErro(r.error))); return; }
        C.toast('Parâmetros salvos.', 'success'); parametrosView(el);
      },
    });
  }

  // ------------------------------------------------------------------ SEI: descoberta e feriados
  async function seiView(el) {
    el.innerHTML = carregando;
    const { data: pd, error: pe } = await rpc('dfp_admin_integracao_painel', {});
    if (pe) { el.innerHTML = vazio(esc(mensagemErro(pe))); return; }
    const sei = (pd.conectores || []).filter((c) => c.sistema === 'SEI');
    if (!sei.length) { el.innerHTML = vazio('Cadastre o conector do SEI (aba Conectores) para ver a descoberta e importar os feriados.'); return; }
    const c = sei.find((x) => x.ativo) || sei[0];
    const { data, error } = await rpc('dfp_admin_sei_descoberta', { p_conector: c.id });
    if (error) { el.innerHTML = vazio(esc(mensagemErro(error))); return; }
    const d = data || {}; const fer = (d.feriados || []).filter((f) => f && f.data);
    const lista = (t, arr, fmt) => (Array.isArray(arr) && arr.length ? `<details class="rounded-lg border border-slate-200"><summary class="min-h-[44px] px-2 flex items-center cursor-pointer text-xs font-bold">${esc(t)} (${arr.length})</summary>
      <ul class="p-2 text-[11px] space-y-0.5 max-h-56 overflow-y-auto">${arr.map((x) => `<li><code class="font-mono">${esc(x.id ?? '')}</code> ${esc(fmt(x))}</li>`).join('')}</ul></details>` : '');
    el.innerHTML = `<div class="space-y-3">
      <div class="rounded-xl border border-slate-200 bg-white p-3 text-xs space-y-1">
        <p class="text-sm font-extrabold">${esc(c.nome)} · ${esc(MODO[c.modo] || c.modo)}</p>
        ${d.recebido_em ? `<p>Último "Testar e descobrir": ${esc(dataHora(d.recebido_em))}${d.versao_sei ? ` · SEI ${esc(d.versao_sei)}` : ''}</p>` : '<p class="text-amber-900">Ainda não houve "Testar e descobrir" (conector no agente ou direto, ativo).</p>'}
        ${d.contrato_ok === true ? `<p class="text-emerald-800 font-bold">Contrato do WSDL conferido${d.contrato_verificado_em ? ` em ${esc(dataHora(d.contrato_verificado_em))}` : ''}.</p>` : d.contrato_ok === false ? `<p class="text-rose-800 font-bold">O WSDL da instância diverge do contrato: ${esc((d.divergencias || []).join('; '))}</p>` : ''}
        <p>Consulta ("Buscar no SEI"): ${d.leitura_liberada ? '<strong class="text-emerald-800">liberada</strong>' : '<strong class="text-amber-900">ainda não liberada</strong>'}${d.orgao_sigla ? ` · órgão ${esc(d.orgao_sigla)}` : ''}</p>
        ${(d.bloqueios_escrita || []).length ? `<div class="rounded-lg bg-amber-50 border border-amber-200 p-2"><p class="font-extrabold">Para gravar no SEI falta:</p><ul class="list-disc pl-4">${d.bloqueios_escrita.map((x) => `<li>${esc(x)}</li>`).join('')}</ul></div>` : ''}
      </div>
      ${lista('Unidades do órgão', d.unidades_do_orgao, (x) => `${x.sigla || ''} — ${x.descricao || ''}`)}
      ${d.outras_unidades ? `<p class="text-[11px] text-slate-500">${Number(d.outras_unidades)} unidade(s) de outros órgãos da instância foram omitidas.</p>` : ''}
      ${lista('Tipos de processo', d.tipos_procedimento, (x) => x.nome || '')}${lista('Séries (tipos de documento)', d.series, (x) => x.nome || '')}${lista('Hipóteses legais', d.hipoteses_legais, (x) => x.nome || '')}
      <div class="rounded-xl border border-slate-200 bg-white p-3 text-xs space-y-2">
        <p class="text-sm font-extrabold">Feriados do SEI</p>
        ${fer.length ? `<form data-int-form="feriados" class="space-y-2" novalidate><p class="text-slate-600">Marque os feriados que entram no calendário de prazos do município.</p>
          <div class="grid grid-cols-1 sm:grid-cols-2 gap-1.5">${fer.map((f) => `<label class="flex items-center gap-2 min-h-[44px] rounded-lg border border-slate-200 px-2"><input type="checkbox" name="d" value="${esc(String(f.data).includes('/') ? String(f.data).split('/').reverse().join('-') : f.data)}" checked class="w-5 h-5" /> ${esc(f.data)} — ${esc(f.descricao || '')}</label>`).join('')}</div>
          <div data-fer-msg aria-live="polite"></div><button class="${BP}">Importar os feriados marcados</button></form>` : '<p class="text-slate-500">A lista de feriados chega com o "Testar e descobrir".</p>'}</div>
      ${(d.servidores || []).length ? `<div class="rounded-xl border border-slate-200 bg-white p-3 text-xs"><p class="font-extrabold">Sigla no SEI dos servidores</p><p class="text-slate-600">Edite em Administração › Equipe (coluna "Sigla SEI").</p>
        <ul class="mt-1 space-y-0.5">${d.servidores.map((s) => `<li>${esc(s.nome)} — ${s.sei_sigla ? `<code class="font-mono">${esc(s.sei_sigla)}</code>` : '<span class="text-amber-900">sem sigla</span>'}</li>`).join('')}</ul></div>` : ''}
    </div>`;
    ligar(el, {
      'form:feriados': async (form, btn) => {
        const datas = Array.from(form.querySelectorAll('input[name=d]:checked')).map((x) => x.value).filter((x) => /^\d{4}-\d{2}-\d{2}$/.test(x));
        if (!datas.length) { avisoEm(form.querySelector('[data-fer-msg]'), 'alerta', 'Marque pelo menos um feriado.'); return; }
        const r = await comBotao(btn, () => rpc('dfp_admin_sei_importar_feriados', { p_conector: c.id, p_datas: datas }), 'Importando…');
        if (!r) return;
        if (r.error) { avisoEm(form.querySelector('[data-fer-msg]'), 'erro', esc(mensagemErro(r.error))); return; }
        avisoEm(form.querySelector('[data-fer-msg]'), 'ok', `${Number(r.data.incluidos)} feriado(s) incluído(s); o calendário tem ${Number(r.data.total)}.`);
        C.toast('Feriados importados para o calendário de prazos.', 'success');
      },
    });
  }

  // ================================================================== CONTENCIOSO v3 (Pós-Campo e detalhe do auto)
  const estCont = { dados: null };
  // cartão do contencioso de UM auto, montado pelo id (situação do auto + processos do contencioso): vale para qualquer auto,
  // não só para os 300 mais recentes do painel, e não baixa o painel inteiro a cada detalhe aberto
  async function autoContencioso(documentoId, doc) {
    const [s, c] = await Promise.all([rpc('dfp_auto_situacao', { p_documento_id: documentoId }),
      C.sb().from('dfp_contencioso').select('*').eq('documento_id', documentoId).order('instancia').then((x) => x, (e) => ({ error: e }))]);
    if (s.error) return { error: s.error };
    if (c.error) return { error: c.error };
    const d = s.data || {}; const hoje = d.hoje || C.hoje();
    const k = (d.constituicoes || []).filter((x) => !x.anulada_em).pop();
    const dias = (v) => (v ? Math.max(0, Math.round((new Date(hoje + 'T12:00:00') - new Date(String(v).slice(0, 10) + 'T12:00:00')) / 86400000)) : null);
    const cob = d.cobranca ? { situacao: d.cobranca.situacao, numpre: d.cobranca.numpre, vencimento: d.cobranca.vencimento,
      simulacao: d.cobranca.simulacao && typeof d.cobranca.simulacao === 'object' ? d.cobranca.simulacao.situacao : d.cobranca.simulacao } : null;
    return { data: { documento_id: documentoId, numero: d.numero || (doc && doc.numero), razao: (doc && (doc.razao || doc.razao_social)) || '',
      multa: (doc && doc.multa) || '', multa_valor: d.valor && d.valor.valor != null ? Number(d.valor.valor) : null,
      situacao: d.situacao, processo: d.processo || {}, cobranca: cob,
      constituicao: k ? { versao: k.versao, data: k.data, fundamento: k.fundamento, valor: k.valor, vencimento: k.vencimento } : null,
      processos: (c.data || []).map((p) => ({ id: p.id, instancia: p.instancia, tipo: p.tipo, protocolo: p.protocolo, protocolado_em: p.protocolado_em, status: p.status,
        suspende: p.suspende_exigibilidade, tempestiva: p.tempestiva, conhecida: p.conhecida,
        conhecimento_pendente: p.status === 'EM_ANALISE' && p.conhecida == null && p.tempestiva === false, valor_resultante: p.valor_resultante,
        ciencia_decisao_em: p.ciencia_decisao_em, prazo_recurso_vencimento: p.prazo_recurso_vencimento, reexame_pendente: p.reexame_pendente,
        decisao_final: p.decisao_final, parado_dias: dias(p.ultima_movimentacao) })) } };
  }
  async function contencioso(el, opts = {}, manter = false) {
    if (!manter && !opts.forcar && emEdicao(el)) return;   // fundamentação da decisão sendo digitada: não apaga
    aguardando(el, manter || !!el.querySelector('[data-auto]'));
    if (opts.documentoId) {   // detalhe de um auto: pelo id (qualquer auto, sem o limite do painel)
      const r = await autoContencioso(opts.documentoId, opts.doc);
      el.removeAttribute('aria-busy');
      if (r.error) { el.innerHTML = vazio(esc(mensagemErro(r.error))); return; }
      el.innerHTML = cartaoAuto(r.data);
      ligar(el, acoesContencioso(el, opts));
      return;
    }
    const { data, error } = await rpc('dfp_contencioso_painel', {});
    el.removeAttribute('aria-busy');
    if (error) { el.innerHTML = vazio(esc(mensagemErro(error))); return; }
    estCont.dados = data || {};
    let autos = data.autos || [];
    if (opts.documentoId) autos = autos.filter((a) => a.documento_id === opts.documentoId);
    el.innerHTML = (autos.map(cartaoAuto).join('') || (opts.documentoId ? '' : vazio('Nenhum auto de infração emitido.')))
      + (!opts.documentoId && autos.length >= 300 ? '<p class="text-[11px] text-slate-600">Aqui estão os 300 autos mais recentes. Para um auto mais antigo, abra-o em Documentos › Consultar: o cartão do contencioso aparece no detalhe.</p>' : '');
    ligar(el, acoesContencioso(el, opts));
  }
  function cartaoAuto(a) {
    const [rot, cor] = SIT[a.situacao] || [a.situacao, 'bg-slate-100'];
    const pr = a.processo || {}; const procs = a.processos || [];
    const emAnalise = procs.find((p) => p.status === 'EM_ANALISE');
    const semCiencia = procs.filter((p) => ['PROCEDENTE', 'IMPROCEDENTE', 'PARCIAL', 'NAO_CONHECIDO'].includes(p.status) && !p.ciencia_decisao_em);
    const semValor = procs.find((p) => p.status === 'PARCIAL' && p.valor_resultante == null);
    const reexame = procs.find((p) => p.reexame_pendente);
    const cob = a.cobranca || {};
    const podeProtocolar = !emAnalise && !reexame && ['EM_PRAZO_DE_DEFESA', 'DEFINITIVO', 'DECIDIDO_AGUARDANDO_CIENCIA', 'EM_PRAZO_DE_RECURSO', 'AGUARDANDO_TERMO_REVELIA'].includes(a.situacao)
      && procs.length < 2 && !procs.some((p) => p.status === 'PROCEDENTE');
    const lancavel = a.situacao === 'DEFINITIVO' && pr.situacao === 'DEFINITIVO' && (!cob.situacao || cob.situacao === 'AGUARDANDO');
    const bloq = (pr.bloqueios || []).map((b) => BLOQUEIO[b] || b);
    return `<div class="rounded-xl border border-slate-200 bg-white p-3 text-xs space-y-2" data-auto="${esc(a.documento_id)}" data-numero="${esc(a.numero || '')}" data-razao="${esc(a.razao || '')}" data-valor="${a.multa_valor != null ? esc(String(a.multa_valor)) : ''}">
      <p class="flex flex-wrap items-center gap-1.5"><strong class="text-sm">${esc(a.numero)}</strong> · ${esc(a.razao || '')} · <span class="px-1.5 py-0.5 rounded-full font-bold ${cor}" data-situacao>${esc(rot)}</span>${a.multa_valor != null ? ` · ${esc(brl(a.multa_valor))}` : a.multa ? ` · ${esc(String(a.multa).slice(0, 60))}` : ''}</p>
      ${pr.situacao && PROC[pr.situacao] && pr.situacao !== a.situacao ? `<p class="text-slate-700">${esc(PROC[pr.situacao])}${pr.carencia_ate && pr.situacao === 'CARENCIA_PROTOCOLO' ? ` até ${esc(dataBR(pr.carencia_ate))}` : ''}${pr.fundamento ? ` — ${esc(FUNDAMENTO[pr.fundamento] || pr.fundamento)}` : ''}</p>` : ''}
      ${pr.prazo_defesa_vencimento && ['EM_PRAZO_DE_DEFESA', 'CARENCIA_PROTOCOLO'].includes(pr.situacao) ? `<p class="text-slate-600">Prazo de defesa até ${esc(dataBR(pr.prazo_defesa_vencimento))}.</p>` : ''}
      ${a.constituicao ? `<p class="text-slate-600">Constituído em ${esc(dataBR(a.constituicao.data))} (${esc(FUNDAMENTO[a.constituicao.fundamento] || a.constituicao.fundamento || '')}) · ${esc(brl(a.constituicao.valor))} · vence ${esc(dataBR(a.constituicao.vencimento))}</p>` : ''}
      ${cob.situacao && cob.situacao !== 'AGUARDANDO' ? `<p class="text-violet-900 font-semibold">Cobrança: ${esc(COBRANCA[cob.situacao] || cob.situacao)}${cob.numpre ? ` · numpre ${esc(cob.numpre)}` : ''}${cob.simulacao ? ` · simulação: ${esc(cob.simulacao)}` : ''}</p>` : ''}
      ${bloq.length && pr.situacao === 'DEFINITIVO' ? `<p class="rounded-lg bg-amber-50 border border-amber-200 p-2 text-amber-950">Não pode ser lançado ainda: ${esc(bloq.join('; '))}.</p>` : ''}
      ${procs.map((p) => `<div class="rounded-lg border border-slate-200 p-2 space-y-1" data-proc="${esc(p.id)}">
        <p class="font-bold">${Number(p.instancia) || 1}ª instância · ${esc(p.tipo === 'DEFESA' ? 'Defesa' : 'Recurso')} ${esc(p.protocolo)} de ${esc(dataBR(p.protocolado_em))} · ${esc(RESULTADO[p.status] || p.status)}</p>
        <p class="text-[11px] text-slate-600">${p.tempestiva === false ? '<strong class="text-amber-900">fora do prazo</strong> · ' : ''}${p.suspende ? 'suspende a cobrança · ' : ''}${p.valor_resultante != null ? `valor resultante ${esc(brl(p.valor_resultante))} · ` : ''}${p.ciencia_decisao_em ? `ciência da decisão em ${esc(dataBR(p.ciencia_decisao_em))} · ` : ''}${p.prazo_recurso_vencimento ? `recurso até ${esc(dataBR(p.prazo_recurso_vencimento))} · ` : ''}${p.reexame_pendente ? '<strong>reexame pendente</strong> · ' : ''}${p.prescricao ? `<strong class="${p.prescricao === 'PRESCRITO' ? 'text-rose-700' : 'text-amber-800'}">${p.prescricao === 'PRESCRITO' ? 'prescrição intercorrente' : 'processo parado'} (${Number(p.parado_dias)} dias)</strong>` : ''}</p></div>`).join('')}
      <div data-cont-msg aria-live="polite"></div>
      ${emAnalise && emAnalise.conhecimento_pendente ? `<form data-int-form="conhecimento" data-proc="${esc(emAnalise.id)}" class="grid grid-cols-2 gap-1.5 rounded-lg border border-amber-300 bg-amber-50 p-2" novalidate>
          <p class="col-span-2 font-extrabold text-amber-950">${esc(emAnalise.tipo === 'DEFESA' ? 'Defesa' : 'Recurso')} fora do prazo: conhecer ou não?</p>
          <select name="conhecida" class="${INP} mt-0"><option value="">Escolha…</option><option value="1">Conhecer (analisa o mérito)</option><option value="0">Não conhecer</option></select>
          <input name="texto" placeholder="Fundamentação (mín. 10)" maxlength="4000" class="${INP} mt-0" />
          <button class="col-span-2 ${BP}">Registrar o juízo de conhecimento</button></form>` : ''}
      ${emAnalise ? `<div class="grid grid-cols-2 gap-1.5" data-processo="${esc(emAnalise.id)}">
          <select data-resultado data-int-change="resultado" aria-label="Resultado da decisão" class="${INP} mt-0"><option value="" selected>Resultado da decisão…</option><option value="IMPROCEDENTE">Improcedente (mantém a multa)</option><option value="PARCIAL">Parcialmente procedente (reduz)</option><option value="PROCEDENTE">Procedente (anula o auto)</option></select>
          <input data-texto placeholder="Fundamentação da decisão" aria-label="Fundamentação da decisão" maxlength="4000" class="${INP} mt-0" />
          <input data-valor inputmode="decimal" placeholder="Valor resultante (R$) *" aria-label="Valor resultante" class="hidden ${INP} mt-0" />
          <input data-doc-sei placeholder="Nº do documento da decisão no SEI (opcional)" aria-label="Documento SEI da decisão" maxlength="80" class="${INP} mt-0" />
          <button type="button" data-int="decidir" data-decidir-proc class="col-span-2 ${BP}">Registrar decisão</button>
          <button type="button" data-int="agravamento" class="col-span-2 ${BS}">Vai agravar a multa? Registre antes a intimação para alegações</button></div>` : ''}
      ${semCiencia.map((p) => `<form data-int-form="ciencia" data-proc="${esc(p.id)}" class="grid grid-cols-2 gap-1.5 rounded-lg border border-slate-200 p-2" novalidate>
          <p class="col-span-2 font-extrabold">Ciência da decisão (${Number(p.instancia) || 1}ª instância) — abre o prazo de recurso</p>
          <input name="data" type="date" max="${esc(C.hoje())}" aria-label="Data da ciência" class="${INP} mt-0" />
          <select name="meio" aria-label="Meio da ciência" class="${INP} mt-0">${Object.entries(MEIO_DECISAO).map(([k, r]) => `<option value="${k}">${esc(r)}</option>`).join('')}</select>
          <button class="col-span-2 ${BP}">Registrar a ciência da decisão</button></form>`).join('')}
      ${semValor ? `<form data-int-form="valor-resultante" data-proc="${esc(semValor.id)}" class="grid grid-cols-2 gap-1.5 rounded-lg border border-amber-300 p-2" novalidate>
          <p class="col-span-2 font-extrabold text-amber-950">Decisão parcial sem o valor: informe o valor decidido</p>
          <input name="valor" inputmode="decimal" placeholder="Valor (R$)" class="${INP} mt-0" /><input name="texto" placeholder="Referência da decisão (mín. 10)" class="${INP} mt-0" />
          <button class="col-span-2 ${BP}">Informar o valor resultante</button></form>` : ''}
      ${reexame ? `<form data-int-form="reexame" data-proc="${esc(reexame.id)}" class="grid grid-cols-2 gap-1.5 rounded-lg border border-slate-300 p-2" novalidate>
          <p class="col-span-2 font-extrabold">Reexame necessário (autoridade superior)</p>
          <select name="confirma" class="${INP} mt-0"><option value="">Escolha…</option><option value="1">Confirmar a decisão</option><option value="0">Reformar a decisão</option></select>
          <input name="valor" inputmode="decimal" placeholder="Novo valor (só ao reformar, opcional)" class="${INP} mt-0" />
          <input name="texto" placeholder="Fundamentação (mín. 10)" class="col-span-2 ${INP} mt-0" />
          <button class="col-span-2 ${BP}">Registrar o reexame</button></form>` : ''}
      ${podeProtocolar ? `<div class="grid grid-cols-2 gap-1.5 rounded-lg border border-slate-200 p-2">
          <p class="col-span-2 font-extrabold">${procs.length ? 'Recurso (2ª instância)' : 'Defesa (1ª instância)'} protocolada</p>
          <input data-protocolo placeholder="Nº do protocolo" aria-label="Número do protocolo" maxlength="60" class="col-span-2 ${INP} mt-0" />
          <label class="text-[11px] font-bold text-slate-600">Data do protocolo<input data-data type="date" value="${esc(C.hoje())}" max="${esc(C.hoje())}" class="${INP}" /></label>
          <label class="text-[11px] font-bold text-slate-600">Postagem nos Correios (opcional)<input data-origem type="date" max="${esc(C.hoje())}" class="${INP}" /></label>
          <button type="button" data-int="protocolar" data-protocolar class="col-span-2 ${BS}">${procs.length ? 'Protocolar recurso' : 'Protocolar defesa'}</button></div>` : ''}
      ${lancavel ? `<button type="button" data-int="lancar" data-lancar class="w-full ${B} min-h-[48px] bg-rose-700 text-white">Lançar no tributário</button>` : ''}
      ${a.situacao === 'DEFINITIVO' && pr.situacao === 'CARENCIA_PROTOCOLO' ? `<p class="text-[11px] text-slate-600">O lançamento espera a carência das defesas postadas no prazo (até ${esc(dataBR(pr.carencia_ate))}).</p>` : ''}
      <div data-cont-form></div></div>`;
  }
  function acoesContencioso(el, opts) {
    const card = (b) => b.closest('[data-auto]');
    const msg = (b, tipo, html) => avisoEm(card(b).querySelector('[data-cont-msg]'), tipo, html);
    const depois = (texto) => { C.toast(texto, 'success'); contencioso(el, opts, true); if (opts.aoMudar) opts.aoMudar(); };
    const exec = async (b, fn, ok) => { const r = await comBotao(b, fn); if (!r) return; if (r.error) { msg(b, 'erro', esc(mensagemErro(r.error))); return; } depois(typeof ok === 'function' ? ok(r.data || {}) : ok); };
    return {
      'change:resultado': (s) => { const box = s.closest('[data-processo]'); box.querySelector('[data-valor]').classList.toggle('hidden', s.value !== 'PARCIAL'); },
      'decidir': async (b) => {
        const box = b.closest('[data-processo]');
        const res = box.querySelector('[data-resultado]').value; const texto = box.querySelector('[data-texto]').value.trim();
        if (!res) return erroCampo(box.querySelector('[data-resultado]'), 'Escolha o resultado da decisão.');
        if (texto.length < 10) return erroCampo(box.querySelector('[data-texto]'), 'Fundamente a decisão (mínimo 10 caracteres).');
        let valor = null;
        if (res === 'PARCIAL') {
          valor = numeroBR(box.querySelector('[data-valor]').value);
          if (!(valor > 0)) return erroCampo(box.querySelector('[data-valor]'), 'Na decisão parcial informe o valor resultante (ex.: 800,00).');
        }
        const c0 = card(b); const num = esc(c0.dataset.numero || 'deste auto');
        const efeito = { IMPROCEDENTE: '<p>A multa é <strong>mantida</strong>. Depois da ciência do autuado abre o prazo de recurso (ou o auto fica definitivo).</p>',
          PARCIAL: `<p>A multa passa a <strong>${esc(brl(valor))}</strong>. Depois da ciência do autuado abre o prazo de recurso.</p>`,
          PROCEDENTE: '<p>O auto será <strong>anulado</strong>. Se já foi lançado, o cancelamento vai ao tributário.</p>' }[res];
        if (!(await confirmar({ titulo: `Registrar a decisão do auto ${c0.dataset.numero || ''}?`.replace('  ', ' '), botao: 'Registrar a decisão', perigo: true,
          texto: `<p>Auto <strong>${num}</strong>${c0.dataset.razao ? ` — ${esc(c0.dataset.razao)}` : ''}: <strong>${esc(RESULTADO[res] || res)}</strong>.</p>${efeito}<p>A decisão fica registrada no processo e não se desfaz pelo app.</p>` }))) return;
        const docSei = box.querySelector('[data-doc-sei]').value.trim();
        await exec(b, () => rpc('dfp_contencioso_decidir', { p_id: box.dataset.processo, p_resultado: res, p_texto: texto, p_valor_resultante: valor, p_documento_sei: docSei || null }),
          (d) => (d.reexame_pendente ? 'Decisão registrada. Vai para o reexame necessário (recurso de ofício).' : 'Decisão registrada. Registre a ciência do autuado para abrir o prazo.'));
      },
      'agravamento': (b) => {
        const box = b.closest('[data-processo]');
        card(b).querySelector('[data-cont-form]').innerHTML = `<form data-int-form="agravamento" data-proc="${esc(box.dataset.processo)}" class="grid grid-cols-2 gap-1.5 rounded-lg border border-slate-300 p-2" novalidate>
          <p class="col-span-2 text-[11px] text-slate-600">Antes de uma decisão que aumente a multa, o recorrente tem de ser intimado para alegações (Lei 9.784, art. 64, parágrafo único).</p>
          <input name="data" type="date" max="${esc(C.hoje())}" aria-label="Data da intimação" class="${INP} mt-0" /><input name="referencia" placeholder="Referência da intimação" maxlength="300" class="${INP} mt-0" />
          <button class="col-span-2 ${BP}">Registrar a intimação para alegações</button></form>`;
      },
      'form:agravamento': async (form, btn) => {
        const v = (n) => String(form.elements[n].value || '').trim();
        if (!v('data')) return erroCampo(form.elements.data, 'Informe a data da intimação.');
        if (v('referencia').length < 3) return erroCampo(form.elements.referencia, 'Informe a referência (ex.: Ofício 12/2026).');
        await exec(btn, () => rpc('dfp_contencioso_cientificar_agravamento', { p_id: form.dataset.proc, p_data: v('data'), p_referencia: v('referencia') }), 'Intimação para alegações registrada.');
      },
      'form:conhecimento': async (form, btn) => {
        const v = (n) => String(form.elements[n].value || '').trim();
        if (!v('conhecida')) return erroCampo(form.elements.conhecida, 'Escolha conhecer ou não conhecer.');
        if (v('texto').length < 10) return erroCampo(form.elements.texto, 'Fundamente (mínimo 10 caracteres).');
        if (!(await confirmar({ titulo: v('conhecida') === '1' ? 'Conhecer a defesa/recurso fora do prazo?' : 'Não conhecer a defesa/recurso?', botao: 'Registrar', perigo: true,
          texto: v('conhecida') === '1' ? '<p>O mérito será analisado e a cobrança fica suspensa até a decisão.</p>' : '<p>Vale como se não houvesse defesa/recurso: o auto segue para definitivo.</p>' }))) return;
        await exec(btn, () => rpc('dfp_contencioso_conhecimento', { p_id: form.dataset.proc, p_conhecida: v('conhecida') === '1', p_texto: v('texto') }),
          (d) => (d.conhecida ? 'Conhecida: o mérito segue em análise e a cobrança fica suspensa.' : 'Não conhecida: vale como se não houvesse defesa/recurso.'));
      },
      'form:ciencia': async (form, btn) => {
        const v = (n) => String(form.elements[n].value || '').trim();
        if (!v('data')) return erroCampo(form.elements.data, 'Informe a data em que o autuado tomou ciência da decisão (a do AR, do termo ou da publicação).');
        if (v('data') > C.hoje()) return erroCampo(form.elements.data, 'A data não pode estar no futuro.');
        if (!(await confirmar({ titulo: 'Registrar a ciência da decisão?', botao: 'Registrar', perigo: true,
          texto: `<p>Ciência em <strong>${esc(dataBR(v('data')))}</strong> (${esc(MEIO_DECISAO[v('meio')] || v('meio'))}). A partir dessa data corre o prazo de recurso.</p>` }))) return;
        await exec(btn, () => rpc('dfp_contencioso_ciencia_decisao', { p_id: form.dataset.proc, p_data: v('data'), p_meio: v('meio') }),
          (d) => (d.prazo_recurso_vencimento ? `Ciência registrada. Prazo de recurso até ${dataBR(d.prazo_recurso_vencimento)}.` : 'Ciência registrada (decisão final).'));
      },
      'form:valor-resultante': async (form, btn) => {
        const n = numeroBR(form.elements.valor.value); const t = String(form.elements.texto.value || '').trim();
        if (!(n > 0)) return erroCampo(form.elements.valor, 'Informe o valor em reais, ex.: 800,00.');
        if (t.length < 10) return erroCampo(form.elements.texto, 'Informe a referência da decisão (mínimo 10 caracteres).');
        await exec(btn, () => rpc('dfp_contencioso_valor_resultante', { p_id: form.dataset.proc, p_valor: n, p_texto: t }), 'Valor resultante registrado.');
      },
      'form:reexame': async (form, btn) => {
        const v = (n) => String(form.elements[n].value || '').trim();
        if (!v('confirma')) return erroCampo(form.elements.confirma, 'Escolha confirmar ou reformar.');
        if (v('texto').length < 10) return erroCampo(form.elements.texto, 'Fundamente (mínimo 10 caracteres).');
        let valor = null;
        if (v('confirma') === '0' && v('valor')) { valor = numeroBR(v('valor')); if (!(valor > 0)) return erroCampo(form.elements.valor, 'Valor em reais, ex.: 800,00.'); }
        await exec(btn, () => rpc('dfp_contencioso_reexame', { p_id: form.dataset.proc, p_confirma: v('confirma') === '1', p_texto: v('texto'), p_valor: valor }),
          (d) => (d.resultado === 'REFORMADA' ? 'Decisão reformada no reexame: registre a ciência do autuado.' : 'Decisão confirmada no reexame.'));
      },
      'protocolar': async (b) => {
        const c = card(b); const proto = c.querySelector('[data-protocolo]'); const data = c.querySelector('[data-data]'); const orig = c.querySelector('[data-origem]');
        if (proto.value.trim().length < 3) return erroCampo(proto, 'Informe o número do protocolo.');
        if (!data.value) return erroCampo(data, 'Informe a data do protocolo.');
        if (orig.value && orig.value > data.value) return erroCampo(orig, 'A postagem não pode ser depois do protocolo.');
        await exec(b, () => rpc('dfp_contencioso_registrar', { p_documento_id: c.dataset.auto, p_protocolo: proto.value.trim(), p_data: data.value, p_protocolado_em_origem: orig.value || null }),
          (d) => (d.tempestiva ? `${d.tipo === 'RECURSO' ? 'Recurso' : 'Defesa'} registrado no prazo: a cobrança fica suspensa.${d.constituicao ? ' A constituição anterior foi desfeita.' : ''}`
            : `${d.tipo === 'RECURSO' ? 'Recurso' : 'Defesa'} registrado FORA do prazo: decida se será conhecido.`));
      },
      'lancar': async (b) => {
        const c0 = card(b); const num = c0.dataset.numero || '';
        if (!(await confirmar({ titulo: `Lançar o auto ${num} no tributário?`, botao: `Lançar ${num}`.trim(), perigo: true,
          texto: `<p>Auto <strong>${esc(num || 'selecionado')}</strong>${c0.dataset.razao ? ` — ${esc(c0.dataset.razao)}` : ''}${c0.dataset.valor ? ` · <strong>${esc(brl(Number(c0.dataset.valor)))}</strong>` : ''}.</p>`
            + '<p>O auto definitivo é constituído (uma vez) e enviado ao sistema tributário. Não se desfaz pelo app.</p>' }))) return;
        const r = await comBotao(b, () => rpc('dfp_contencioso_lancar', { p_documento_id: card(b).dataset.auto }));
        if (!r) return;
        if (r.error) { msg(b, 'erro', esc(mensagemErro(r.error))); return; }
        const d = r.data || {};
        const t = { ENVIADO: 'Enviado ao tributário. A situação muda quando o e-Cidade confirmar o lançamento.', SIMULACAO: 'e-Cidade em simulação (homologação): o lançamento foi só simulado.',
          SIMULACAO_JA_FEITA: 'A simulação deste auto já foi feita: o lançamento real sai depois da homologação.', MANUAL: 'e-Cidade em modo manual: lance pela guia de implantação e informe o numpre na cobrança do auto.',
          JA_ENVIADO: 'Este auto já tinha sido enviado.' }[d.status] || (d.eventos !== undefined ? `Lançamento enviado a ${Number(d.eventos)} sistema(s) tributário(s).` : 'Registrado.');
        depois(t);
      },
    };
  }

  // ================================================================== DETALHE DO DOCUMENTO
  async function documento(el, doc) {
    if (!el || !doc || !doc.id) return;
    const auto = doc.tipo === 'AUTO DE INFRAÇÃO';
    const sec = [];
    if (auto) sec.push('<section data-sec="auto" class="space-y-2"></section>');
    if (auto && chefia() && C.tem('contencioso') && !doc.cancelado) sec.push(`<section class="space-y-2">${h4('Contencioso e lançamento')}<div data-sec="contencioso"></div></section>`);
    if (C.tem('integracao_sei')) sec.push('<section data-sec="sei" class="space-y-2"></section>');
    if (C.tem('integracao_ecidade') || C.tem('integracao_sei')) sec.push('<section data-sec="integracoes" class="space-y-2"></section>');
    el.innerHTML = sec.join('');
    const tarefas = [];
    if (auto) tarefas.push(secaoAuto(el.querySelector('[data-sec="auto"]'), doc));
    const cont = el.querySelector('[data-sec="contencioso"]');
    if (cont) tarefas.push(contencioso(cont, { documentoId: doc.id, doc, forcar: true, aoMudar: () => secaoAuto(el.querySelector('[data-sec="auto"]'), doc, true) }));
    if (el.querySelector('[data-sec="sei"]')) tarefas.push(secaoSei(el.querySelector('[data-sec="sei"]'), doc));
    if (el.querySelector('[data-sec="integracoes"]')) tarefas.push(secaoIntegracoes(el.querySelector('[data-sec="integracoes"]'), doc));
    await Promise.all(tarefas);
  }
  async function secaoAuto(el, doc, manter = false) {
    if (!el) return;
    if (manter && el.firstElementChild) el.setAttribute('aria-busy', 'true'); else el.innerHTML = h4('Situação do auto') + carregando;
    const { data, error } = await rpc('dfp_auto_situacao', { p_documento_id: doc.id });
    el.removeAttribute('aria-busy');
    if (error) { el.innerHTML = h4('Situação do auto') + vazio(esc(mensagemErro(error))); return; }
    const s = data || {}; const pr = s.processo || {}; const val = s.valor || {}; const cob = s.cobranca || null; const suj = s.sujeito;
    const bloq = (pr.bloqueios || []).map((b) => BLOQUEIO[b] || b);
    const imp = (s.impedimentos || []).filter((i) => !i.encerrado_em);
    const ch = chefia();
    el.innerHTML = `${h4('Situação do auto')}
      <div class="rounded-xl border border-slate-200 p-3 space-y-1.5" data-auto-sit>
        <p class="text-sm font-extrabold text-slate-900" data-auto-processual>${esc(PROC[pr.situacao] || pr.situacao || '—')}${pr.fundamento ? ` <span class="font-semibold text-slate-600">— ${esc(FUNDAMENTO[pr.fundamento] || pr.fundamento)}</span>` : ''}</p>
        ${pr.prazo_defesa_vencimento ? `<p>Prazo de defesa: até ${esc(dataBR(pr.prazo_defesa_vencimento))}</p>` : ''}
        ${pr.carencia_ate ? `<p>Carência para defesas postadas no prazo: até ${esc(dataBR(pr.carencia_ate))}</p>` : ''}
        ${pr.prazo_recurso_vencimento ? `<p>Prazo de recurso: até ${esc(dataBR(pr.prazo_recurso_vencimento))}</p>` : ''}
        ${pr.data_constituicao ? `<p>Definitivo desde ${esc(dataBR(pr.data_constituicao))}</p>` : ''}
        <p>Valor: <strong>${esc(brl(val.valor))}</strong> ${val.valor == null ? chip('sem valor numérico', 'bg-amber-100 text-amber-950') : val.confirmado ? chip('confirmado', 'bg-emerald-100 text-emerald-900') : chip('a confirmar pela chefia', 'bg-amber-100 text-amber-950')}${val.alterado_por_decisao ? ' ' + chip('alterado por decisão', 'bg-sky-100 text-sky-900') : ''}</p>
        ${bloq.length ? `<p class="rounded-lg bg-amber-50 border border-amber-200 p-2 text-amber-950">Impede a constituição: ${esc(bloq.join('; '))}.</p>` : ''}
        ${cob ? `<p class="text-violet-900">Cobrança: <strong>${esc(COBRANCA[cob.situacao] || cob.situacao)}</strong>${cob.numpre ? ` · numpre ${esc(cob.numpre)}` : ''}${cob.valor_lancado != null ? ` · lançado ${esc(brl(cob.valor_lancado))}` : ''}${cob.valor_atualizado != null ? ` · atualizado ${esc(brl(cob.valor_atualizado))}` : ''}${cob.numero_cda ? ` · CDA ${esc(cob.numero_cda)}` : ''}${cob.divida && cob.divida.coddiv ? ` · inscrição ${esc(cob.divida.coddiv)} de ${esc(dataBR(cob.divida.dtinsc))}` : ''}${cob.ultimo_erro ? `<br><span class="text-rose-800">${esc(cob.ultimo_erro)}</span>` : ''}</p>` : ''}
        ${(s.constituicoes || []).length > 1 ? `<p class="text-[11px] text-slate-600">Versões: ${s.constituicoes.map((k) => `v${Number(k.versao)} ${esc(brl(k.valor))}${k.anulada_em ? ' (anulada)' : ''}`).join(' · ')}</p>` : ''}
        ${imp.length ? `<p class="text-rose-800">Impedimentos: ${imp.map((i) => esc(i.tipo === 'OBITO' ? 'óbito' : 'suspensão judicial') + ' desde ' + esc(dataBR(i.desde))).join('; ')}</p>` : ''}
        ${(s.revisoes || []).length ? `<p class="text-slate-600">Revisões: ${s.revisoes.map((r) => `${esc(r.acao === 'ANULAR' ? 'anulado' : 'reduzido para ' + brl(r.valor_novo))} em ${esc(dataBR(r.em))}`).join('; ')}</p>` : ''}
        ${s.revelia ? `<p class="text-slate-600">Termo de revelia em ${esc(dataBR(s.revelia.data))} (${esc(s.revelia.referencia)})</p>` : ''}
        ${ch && suj ? `<p class="text-slate-700">Autuado para o cadastro: <strong>${esc(suj.nome)}</strong> · domicílio ${esc([getPath(suj, 'domicilio.logradouro'), getPath(suj, 'domicilio.numero'), getPath(suj, 'domicilio.bairro')].filter(Boolean).join(', ') || '—')} ${chip(String(getPath(suj, 'domicilio.origem') || '—') === 'ATO' ? 'local da infração (não cria cadastro)' : 'origem: ' + String(getPath(suj, 'domicilio.origem') || '—').toLowerCase(), 'bg-slate-100 text-slate-800')}${getPath(suj, 'domicilio.origem_informada') ? ' ' + chip('informado pelo fiscal: ' + String(getPath(suj, 'domicilio.origem_informada')).toLowerCase(), 'bg-sky-100 text-sky-900') : ''}</p>` : ''}
        <div data-auto-msg aria-live="polite"></div>
      </div>
      ${ch && !doc.cancelado ? `<details class="rounded-xl border border-slate-200" data-auto-acoes><summary class="min-h-[44px] px-3 flex items-center cursor-pointer text-xs font-extrabold">Ações da chefia sobre o auto</summary>
        <div class="p-2 space-y-2">
          <div class="flex flex-wrap gap-1.5">
            <button type="button" data-int="auto-form" data-f="valor" class="${BS}">Confirmar o valor</button>
            <button type="button" data-int="auto-form" data-f="sujeito" class="${BS}">Confirmar autuado e domicílio</button>
            ${pr.situacao === 'AGUARDANDO_TERMO_REVELIA' ? `<button type="button" data-int="auto-form" data-f="revelia" class="${BP}">Registrar o termo de revelia</button>` : ''}
            <button type="button" data-int="auto-form" data-f="impedimento" class="${BS}">${imp.length ? 'Impedimentos' : 'Registrar impedimento'}</button>
            ${C.tem('contencioso') && !(s.revisoes || []).some((r) => r.acao === 'ANULAR') ? `<button type="button" data-int="auto-form" data-f="revisar" class="${BS}">Revisar de ofício</button>` : ''}
            ${C.tem('integracao_ecidade') && cob && !['AGUARDANDO', 'ENVIADO'].includes(cob.situacao) ? `<button type="button" data-int="auto-atualizar" class="${BS}">Atualizar a situação no e-Cidade</button>` : ''}
          </div><div data-auto-form></div></div></details>` : ''}`;
    ligar(el, acoesAuto(el, doc, s));
  }
  function acoesAuto(el, doc, s) {
    const box = () => el.querySelector('[data-auto-form]');
    const msg = (tipo, html) => avisoEm(el.querySelector('[data-auto-msg]'), tipo, html);
    const exec = async (btn, fn, ok) => { const r = await comBotao(btn, fn); if (!r) return; if (r.error) { avisoEm(box(), 'erro', esc(mensagemErro(r.error))); return; } C.toast(typeof ok === 'function' ? ok(r.data || {}) : ok, 'success'); secaoAuto(el, doc, true); };
    const val = s.valor || {}; const muni = C.municipio();
    return {
      'change:sujeito-editado': sugerirChefia,
      'auto-form': (b) => {
        const f = b.dataset.f;
        const imp = (s.impedimentos || []).filter((i) => !i.encerrado_em);
        const html = {
          valor: `<form data-int-form="auto-valor" class="grid grid-cols-2 gap-1.5 rounded-lg border border-slate-200 p-2" novalidate>
            <label class="${LBL}">Valor da multa (R$)<input name="valor" inputmode="decimal" value="${val.valor != null ? esc(String(val.valor).replace('.', ',')) : ''}" class="${INP}" /></label>
            <label class="${LBL}">Memória de cálculo<input name="memoria" maxlength="300" value="${esc(getPath(val, 'memoria.texto') || '')}" class="${INP}" /></label>
            <button class="col-span-2 ${BP}">Confirmar o valor</button></form>`,
          sujeito: formSujeito('auto-sujeito', s.sujeito || { nome: doc.razao || '' }, false),
          revelia: `<form data-int-form="auto-revelia" class="grid grid-cols-2 gap-1.5 rounded-lg border border-slate-200 p-2" novalidate>
            <label class="${LBL}">Data do termo<input name="data" type="date" max="${esc(C.hoje())}" class="${INP}" /></label>
            <label class="${LBL}">Referência<input name="referencia" maxlength="300" placeholder="Termo nº …" class="${INP}" /></label>
            <button class="col-span-2 ${BP}">Registrar o termo de revelia</button></form>`,
          impedimento: `${imp.map((i) => `<form data-int-form="auto-imp-encerrar" data-imp="${esc(i.id)}" data-tipo="${esc(i.tipo)}" class="grid grid-cols-2 gap-1.5 rounded-lg border border-rose-200 p-2" novalidate>
              <p class="col-span-2 font-bold">${esc(i.tipo === 'OBITO' ? 'Óbito' : 'Suspensão judicial')} desde ${esc(dataBR(i.desde))}</p>
              <input name="texto" placeholder="Fundamento do encerramento (mín. 10)" class="col-span-2 ${INP} mt-0" />
              <button class="col-span-2 ${BS}">Encerrar este impedimento</button></form>`).join('')}
            <form data-int-form="auto-imp" class="grid grid-cols-2 gap-1.5 rounded-lg border border-slate-200 p-2" novalidate>
              <label class="${LBL}">Tipo<select name="tipo" class="${INP}"><option value="SUSPENSAO_JUDICIAL">Suspensão judicial</option><option value="OBITO">Óbito do autuado</option></select></label>
              <label class="${LBL}">Desde<input name="data" type="date" max="${esc(C.hoje())}" value="${esc(C.hoje())}" class="${INP}" /></label>
              <label class="col-span-2 ${LBL}">Referência (processo judicial, certidão)<input name="referencia" maxlength="300" class="${INP}" /></label>
              <button class="col-span-2 ${BP}">Registrar impedimento</button></form>`,
          revisar: `<form data-int-form="auto-revisar" class="grid grid-cols-2 gap-1.5 rounded-lg border border-rose-200 p-2" novalidate>
            <p class="col-span-2 text-[11px] text-slate-600">Revisão de ofício (Lei 9.784, art. 65): anula ou reduz, nunca agrava. Depois do lançamento, o cancelamento vai ao tributário.</p>
            <label class="${LBL}">Ação<select name="acao" class="${INP}"><option value="REDUZIR">Reduzir o valor</option><option value="ANULAR">Anular o auto</option></select></label>
            <label class="${LBL}">Novo valor (R$, ao reduzir)<input name="valor" inputmode="decimal" class="${INP}" /></label>
            <label class="col-span-2 ${LBL}">Fundamentação (mín. 10)<textarea name="texto" rows="2" maxlength="4000" class="${INP}"></textarea></label>
            <label class="col-span-2 ${LBL}">Documento no SEI (opcional)<input name="documento_sei" maxlength="80" class="${INP}" /></label>
            <button class="col-span-2 ${BD}">Registrar a revisão</button></form>`,
        }[f];
        box().innerHTML = html || '';
        const i = box().querySelector('input, select, textarea'); if (i) i.focus();
      },
      'form:auto-valor': async (form, btn) => {
        const n = numeroBR(form.elements.valor.value);
        if (!(n > 0)) return erroCampo(form.elements.valor, 'Informe o valor em reais, ex.: 1.234,56.');
        const m = String(form.elements.memoria.value || '').trim();
        await exec(btn, () => rpc('dfp_auto_valor_confirmar', { p_documento_id: doc.id, p_valor: n, p_memoria: m ? { texto: m } : {} }),
          (d) => (d.constituicao === 'CONSTITUIDO' ? 'Valor confirmado. O auto foi constituído (definitivo).' : 'Valor confirmado.'));
      },
      'form:auto-sujeito': async (form, btn) => {
        const sj = lerSujeito(form); if (!sj) return;
        await exec(btn, () => rpc('dfp_auto_sujeito_confirmar', { p_documento_id: doc.id, p: sj }), 'Autuado e domicílio confirmados.');
      },
      'form:auto-revelia': async (form, btn) => {
        const v = (n) => String(form.elements[n].value || '').trim();
        if (!v('data')) return erroCampo(form.elements.data, 'Informe a data do termo.');
        if (v('referencia').length < 3) return erroCampo(form.elements.referencia, 'Informe a referência do termo.');
        await exec(btn, () => rpc('dfp_auto_registrar_revelia', { p_documento_id: doc.id, p_data: v('data'), p_referencia: v('referencia') }), 'Termo de revelia registrado.');
      },
      'form:auto-imp': async (form, btn) => {
        const v = (n) => String(form.elements[n].value || '').trim();
        if (v('referencia').length < 3) return erroCampo(form.elements.referencia, 'Informe a referência (processo judicial ou certidão).');
        await exec(btn, () => rpc('dfp_auto_impedimento', { p_documento_id: doc.id, p: { acao: 'REGISTRAR', tipo: v('tipo'), referencia: v('referencia'), data: v('data') } }), 'Impedimento registrado.');
      },
      'form:auto-imp-encerrar': async (form, btn) => {
        const t = String(form.elements.texto.value || '').trim();
        if (t.length < 10) return erroCampo(form.elements.texto, 'Fundamente o encerramento (mínimo 10 caracteres).');
        await exec(btn, () => rpc('dfp_auto_impedimento', { p_documento_id: doc.id, p: { acao: 'ENCERRAR', id: form.dataset.imp, tipo: form.dataset.tipo, texto: t } }), 'Impedimento encerrado.');
      },
      'form:auto-revisar': async (form, btn) => {
        const v = (n) => String(form.elements[n].value || '').trim();
        let n = null;
        if (v('acao') === 'REDUZIR') { n = numeroBR(v('valor')); if (!(n > 0)) return erroCampo(form.elements.valor, 'Informe o novo valor (menor que o atual).'); if (val.valor != null && n >= Number(val.valor)) return erroCampo(form.elements.valor, `A revisão só reduz: menos que ${brl(val.valor)}.`); }
        if (v('texto').length < 10) return erroCampo(form.elements.texto, 'Fundamente a revisão (mínimo 10 caracteres).');
        if (!(await confirmar({ titulo: v('acao') === 'ANULAR' ? 'Anular o auto?' : 'Reduzir o valor?', perigo: true, botao: 'Registrar a revisão',
          texto: `<p>${v('acao') === 'ANULAR' ? 'O auto deixa de valer.' : `O valor passa a ${esc(brl(n))}.`} A revisão fica na trilha de auditoria e não pode ser desfeita.</p>` }))) return;
        await exec(btn, () => rpc('dfp_auto_revisar', { p_documento_id: doc.id, p_acao: v('acao'), p_valor: n, p_texto: v('texto'), p_documento_sei: v('documento_sei') || null }), 'Revisão registrada.');
      },
      'auto-atualizar': async (b) => {
        const r = await comBotao(b, () => rpc('dfp_cobranca_atualizar', { p_documento_id: doc.id }), 'Pedindo…');
        if (!r) return;
        if (r.error) { msg('erro', esc(mensagemErro(r.error))); return; }
        msg('ok', r.data.status === 'JA_SOLICITADO' ? 'A leitura já foi pedida nesta hora: o resultado aparece quando o agente responder.' : 'Leitura pedida ao agente do e-Cidade. A situação atualiza em alguns minutos.');
      },
    };
  }

  async function secaoSei(el, doc) {
    el.innerHTML = h4('SEI') + carregando;
    const { data, error } = await rpc('dfp_sei_documento', { p_documento_id: doc.id });
    if (error) { el.innerHTML = h4('SEI') + vazio(esc(mensagemErro(error))); return; }
    const s = data || {};
    if (!s.disponivel) { el.innerHTML = ''; return; }
    const proc = s.processo; const res = s.resolucao; const docs = s.documentos || []; const cmds = s.comandos || [];
    const manual = s.modo === 'MANUAL';
    const meu = doc.fiscal_id ? doc.fiscal_id === C.usuarioId() : !chefia();
    const podeInformar = chefia() || meu;
    const naoAssinado = !doc.assinatura_meio && !doc.cancelado;
    el.innerHTML = `${h4((s.instancia_nome || 'SEI') + (s.modo ? ' · ' + (MODO[s.modo] || s.modo) : ''))}
      <div class="rounded-xl border border-slate-200 p-3 space-y-2" data-sei-box>
        ${proc ? `<p>Processo: <strong class="font-mono">${esc(proc.protocolo)}</strong>${proc.link_acesso ? ` · <a href="${urlSegura(proc.link_acesso)}" target="_blank" rel="noopener noreferrer" class="underline font-bold text-[#3d4146]">abrir no SEI</a>` : ''}${proc.verificado_em ? ` ${chip('conferido no SEI', 'bg-emerald-100 text-emerald-900')}` : ''}${proc.existe === false ? ` ${chip('não encontrado no SEI', 'bg-rose-100 text-rose-900')}` : ''}</p>`
          : res ? `<p>Processo: ${esc(SEI_RESOL[res.estado] || res.estado)}${res.protocolo ? ` — <span class="font-mono">${esc(res.protocolo)}</span>` : ''}${res.motivo ? `<br><span class="text-slate-600">${esc(res.motivo)}</span>` : ''}</p>` : '<p class="text-slate-600">Ainda sem processo no SEI.</p>'}
        ${docs.map((x) => `<div class="rounded-lg border ${x.duplicados && x.duplicados.length ? 'border-rose-300' : 'border-slate-200'} p-2 space-y-1">
          <p class="font-bold">${esc(SEI_PAPEL[x.papel] || x.papel)} · ${esc(SEI_SIT[x.situacao] || x.situacao)}${x.documento_formatado ? ` · nº SEI <span class="font-mono">${esc(x.documento_formatado)}</span>` : ''}${x.link_acesso ? ` · <a href="${urlSegura(x.link_acesso)}" target="_blank" rel="noopener noreferrer" class="underline">abrir</a>` : ''}</p>
          ${x.reconciliado ? `<p class="text-[11px] text-sky-900">Confirmado depois por conferência no SEI${typeof x.reconciliado === 'string' ? ` (${esc(x.reconciliado)})` : ''}.</p>` : ''}
          ${x.duplicados && x.duplicados.length ? `<p class="text-[11px] text-rose-900 font-bold">Há cópia(s) deste documento no processo: ${x.duplicados.map((d) => esc(typeof d === 'object' ? (d.documento_formatado || d.id_documento || JSON.stringify(d)) : d)).join(', ')}. O DFP ficou com a primeira; a chefia cancela as cópias no SEI.</p>` : ''}
          ${x.aviso_bloco ? `<p class="text-[11px] text-amber-900 font-bold">${esc(typeof x.aviso_bloco === 'string' ? x.aviso_bloco : 'Documento aguardando assinatura no bloco do SEI.')}</p>` : ''}
          ${x.motivo_espera ? `<p class="text-[11px] text-slate-600">${esc(x.motivo_espera)}</p>` : ''}${x.erro ? `<p class="text-[11px] text-rose-800">${esc(x.erro)}</p>` : ''}
          ${(x.assinaturas || []).length ? `<p class="text-[11px] text-slate-600">Assinado por ${x.assinaturas.map((a) => esc([a.nome, a.cargo].filter(Boolean).join(', '))).join('; ')}</p>` : ''}</div>`).join('')}
        ${cmds.length ? `<div class="space-y-1"><p class="text-[11px] font-extrabold text-slate-600">Andamentos</p>${cmds.map((c) => `<div class="flex flex-wrap items-center justify-between gap-2 text-[11px] border-l-2 border-slate-300 pl-2" data-cmd="${esc(c.id)}">
            <span>${esc(SEI_ACAO[c.acao] || c.acao)}${c.texto ? `: ${esc(c.texto)}` : ''} · ${esc(c.situacao === 'MANUAL' ? 'a fazer à mão' : c.situacao === 'CONCLUIDO_MANUAL' ? 'feito' : String(c.situacao || '').toLowerCase())}</span>
            ${c.situacao === 'MANUAL' && podeInformar ? `<button type="button" data-int="sei-cmd-feito" class="${BS}">Marcar como feito</button>` : ''}</div>`).join('')}</div>` : ''}
        <div data-sei-msg aria-live="polite"></div>
        <div class="flex flex-wrap gap-1.5">
          ${manual ? `<button type="button" data-int="sei-pacote" class="${BP}">Pacote para protocolar no SEI</button>` : ''}
          ${podeInformar && !doc.cancelado ? `<button type="button" data-int="sei-informar-abrir" class="${manual ? BS : BP}">${proc ? 'Corrigir o processo' : 'Informar o processo'}</button>` : ''}
          ${meu && naoAssinado && !manual && s.modo ? `<button type="button" data-int="sei-assinar" class="${BS}">Pedir assinatura no SEI</button>` : ''}
        </div>
        <div data-sei-form></div></div>`;
    ligar(el, acoesSei(el, doc, s));
  }
  function acoesSei(el, doc, s) {
    const box = () => el.querySelector('[data-sei-form]');
    const msg = (tipo, html) => avisoEm(el.querySelector('[data-sei-msg]'), tipo, html);
    const muni = C.municipio();
    return {
      'sei-informar-abrir': () => {
        const manual = s.modo === 'MANUAL';
        box().innerHTML = `<form data-int-form="sei-informar" class="grid grid-cols-2 gap-1.5 rounded-lg border border-slate-200 p-2" novalidate>
          <label class="col-span-2 ${LBL}">Número do processo no SEI${muni.exemploSei ? ` (ex.: ${esc(muni.exemploSei)})` : ''}<input name="protocolo" maxlength="60" autocapitalize="characters" value="${esc((s.processo || {}).protocolo || (s.resolucao || {}).protocolo || '')}" class="${INP} font-mono" /></label>
          <p data-sei-val class="col-span-2 text-[11px] text-slate-600" aria-live="polite"></p>
          ${manual || chefia() ? `<label class="${LBL}">Nº do documento no SEI (se já protocolou)<input name="documento_formatado" inputmode="numeric" maxlength="20" class="${INP} font-mono" /></label>
          <label class="${LBL}">Qual documento<select name="papel" class="${INP}"><option value="ATO">${esc(SEI_PAPEL.ATO)}</option><option value="COMPROVANTE_CIENCIA">${esc(SEI_PAPEL.COMPROVANTE_CIENCIA)}</option></select></label>` : '<p class="col-span-2 text-[11px] text-slate-600">Com o envio automático ao SEI você indica só o processo; a confirmação da inclusão é da chefia.</p>'}
          <button class="col-span-2 ${BP}">Informar</button></form>`;
        const inp = box().querySelector('input[name=protocolo]');
        inp.addEventListener('blur', async () => {
          const t = inp.value.trim(); const out = box().querySelector('[data-sei-val]'); if (!t || !out) return;
          const r = await rpc('dfp_sei_validar_numero', { p_numero: t });
          if (r.error || !r.data) return;
          out.textContent = r.data.valido ? `Formato conferido${r.data.normalizado && r.data.normalizado !== t ? `: ${r.data.normalizado}` : ''}.` : `Atenção: ${r.data.motivo || 'fora do formato'}.`;
          out.className = `col-span-2 text-[11px] font-bold ${r.data.valido ? 'text-emerald-800' : 'text-rose-800'}`;
        });
        inp.focus();
      },
      'form:sei-informar': async (form, btn) => {
        const v = (n) => String((form.elements[n] || {}).value || '').trim();
        if (v('protocolo').length < 5) return erroCampo(form.elements.protocolo, 'Informe o número do processo no SEI.');
        const df = v('documento_formatado').replace(/\s/g, '');
        if (df && !/^\d{1,20}$/.test(df)) return erroCampo(form.elements.documento_formatado, 'O número do documento no SEI tem só dígitos (ex.: 0012345).');
        const val = await rpc('dfp_sei_validar_numero', { p_numero: v('protocolo') });
        if (!val.error && val.data && val.data.valido === false) return erroCampo(form.elements.protocolo, `Número inválido: ${val.data.motivo || 'fora do formato'}.`);
        const r = await comBotao(btn, () => rpc('dfp_sei_informar_processo', { p_documento_id: doc.id, p_protocolo: (val.data && val.data.normalizado) || v('protocolo'),
          p_extra: { ...(df ? { documento_formatado: df } : {}), ...(v('papel') ? { papel: v('papel') } : {}) } }));
        if (!r) return;
        if (r.error) {
          const m = String(r.error.message || '');
          if (r.error.code === '42501' && /operação incerta/i.test(m)) {
            avisoEm(box(), 'alerta', '<strong>Há uma operação deste documento no SEI sem confirmação</strong> (pode ter sido gravada). Para não duplicar, quem confere no SEI e resolve é a chefia, em <strong>Pós-Campo › Integrações › Pendências</strong>. Avise a sua chefia.');
          } else if (r.error.code === '42501' && /chefia/i.test(m)) {
            avisoEm(box(), 'alerta', 'Com o envio automático ao SEI, <strong>confirmar a inclusão do documento é da chefia</strong>. Informe só o número do processo (sem o número do documento) ou peça à chefia para confirmar em Pós-Campo › Integrações.');
          } else avisoEm(box(), 'erro', esc(mensagemErro(r.error)));
          return;
        }
        C.toast('Processo informado.', 'success'); secaoSei(el, doc);
      },
      'sei-pacote': async (b) => {
        const r = await comBotao(b, () => rpc('dfp_sei_pacote', { p_documento_id: doc.id }), 'Montando…');
        if (!r) return;
        if (r.error) { msg('erro', esc(mensagemErro(r.error))); return; }
        const p = r.data || {};
        const passos = (p.passos || []).join('\n');
        box().innerHTML = `<div class="rounded-lg border-2 border-[#3d4146] p-2 space-y-2" data-sei-pacote>
          <p class="text-sm font-extrabold">Pacote para protocolar no ${esc(p.instancia_nome || 'SEI')}</p>
          ${(p.avisos || []).length ? `<ul class="list-disc pl-4 text-amber-900 text-[11px]">${p.avisos.map((a) => `<li>${esc(a)}</li>`).join('')}</ul>` : ''}
          <ol class="space-y-1.5 text-xs">${(p.passos || []).map((x, i) => `<li class="flex gap-2"><span class="shrink-0 w-6 h-6 rounded-full bg-[#3d4146] text-white text-[11px] font-extrabold flex items-center justify-center">${i + 1}</span><span>${esc(String(x).replace(/^\d+\.\s*/, ''))}</span></li>`).join('')}</ol>
          ${(p.documentos || []).map((d) => `<p class="text-[11px] text-slate-700">${esc(SEI_PAPEL[d.papel] || d.papel)}: ${esc(getPath(d, 'sei.serie_rotulo') || '')} nº ${esc(getPath(d, 'sei.numero') || '')} · arquivo <span class="font-mono">${esc(getPath(d, 'arquivo.nome') || '')}</span></p>`).join('')}
          <div class="grid grid-cols-2 gap-1.5"><button type="button" data-int="sei-copiar-passos" class="${BS}">Copiar os passos</button><button type="button" data-int="sei-informar-abrir" class="${BP}">Já protocolei: informar</button></div></div>`;
        box()._passos = passos;
      },
      'sei-copiar-passos': () => { C.copiar(box()._passos || ''); C.toast('Passos copiados.', 'success'); },
      'sei-cmd-feito': async (b) => {
        const id = b.closest('[data-cmd]').dataset.cmd;
        const r = await comBotao(b, () => rpc('dfp_sei_manual_concluir', { p_comando_id: Number(id), p_observacao: null }));
        if (!r) return;
        if (r.error) { msg('erro', esc(mensagemErro(r.error))); return; }
        C.toast('Marcado como feito no SEI.', 'success'); secaoSei(el, doc);
      },
      'sei-assinar': async (b) => {
        const r = await comBotao(b, () => rpc('dfp_sei_solicitar_assinatura', { p_documento_id: doc.id }));
        if (!r) return;
        if (r.error) { msg('alerta', esc(mensagemErro(r.error))); return; }
        msg('ok', 'Pedido de assinatura enviado ao SEI: assine no bloco de assinatura do SEI.');
      },
    };
  }

  async function secaoIntegracoes(el, doc) {
    el.innerHTML = h4('Integrações') + carregando;
    const { data, error } = await rpc('dfp_documento_integracoes', { p_documento_id: doc.id });
    if (error) {
      if (error.code === '42501') { el.innerHTML = ''; return; }   // quem não é chefia nem o fiscal autor não vê a linha do tempo
      el.innerHTML = h4('Integrações') + vazio(esc(mensagemErro(error))); return;
    }
    const d = data || {};
    const linhas = [...(d.saida || []).map((e) => ({ em: e.concluido_em || e.entregue_em || e.criado_em, t: `${e.rotulo || EVENTO[e.evento] || e.evento}`, s: (EV_STATUS[e.status] || [e.status])[0], erro: e.mensagem || e.erro, cor: (EV_STATUS[e.status] || [0, ''])[1] })),
      ...(d.entrada || []).map((e) => ({ em: e.recebido_em, t: `${EVENTO[e.evento] || e.evento}`, s: e.resultado === 'APLICADO' ? 'recebido e aplicado' : String(e.resultado || '').toLowerCase(), erro: e.erro, cor: e.resultado === 'APLICADO' ? 'bg-emerald-100 text-emerald-900' : 'bg-amber-100 text-amber-950' }))]
      .sort((a, b) => String(a.em || '').localeCompare(String(b.em || '')));
    if (!linhas.length && !(d.vinculos || []).length && !(d.pendencias || []).length) { el.innerHTML = ''; return; }
    el.innerHTML = `${h4('Integrações')}
      <div class="rounded-xl border border-slate-200 p-3 space-y-2">
        ${(d.vinculos || []).map((v) => `<p>${esc(SISTEMA[v.sistema] || v.sistema)}: ${v.sistema === 'ECIDADE' ? 'numpre' : 'chave'} <strong class="font-mono">${esc(v.chave_externa)}</strong>${v.situacao_externa ? ` · ${esc(COBRANCA[v.situacao_externa] || v.situacao_externa)}` : ''}${v.ativo ? '' : ' (substituído)'}</p>`).join('')}
        ${(d.pendencias || []).map((p) => `<p class="rounded-lg bg-amber-50 border border-amber-200 p-2 text-amber-950"><strong>${esc(p.titulo)}</strong>${p.mensagem ? `: ${esc(p.mensagem)}` : ''}</p>`).join('')}
        <ol class="space-y-1">${linhas.map((x) => `<li class="text-[11px] border-l-2 border-slate-300 pl-2"><span class="text-slate-500">${esc(dataHora(x.em))}</span> · ${esc(x.t)} ${chip(x.s, x.cor)}${x.erro ? `<br><span class="text-rose-800">${esc(String(x.erro).slice(0, 300))}</span>` : ''}</li>`).join('')}</ol></div>`;
  }

  window.DFP_Integracoes = {
    versao: VERSAO,
    iniciar(ctx) { C = ctx; return this; },
    admin: (el) => adminView(el),
    painel: (el, o) => painel(el, o || {}),
    contencioso: (el, o) => contencioso(el, o || {}),
    documento: (el, doc) => documento(el, doc),
    mensagemErro,
  };
})();
