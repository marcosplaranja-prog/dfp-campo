#!/usr/bin/env python3
"""v2.14.1 (layout do celular): medição das TELAS PRINCIPAIS em 360x740 e 390x844 — usada pela suíte run_correcoes_campo (cenário
layout_celular), que falha se aparecer:
  - sobra horizontal: a página rola de lado, ou um elemento visível passa da largura da tela (fora de faixas com rolagem lateral própria,
    como a barra de pílulas da ficha) — inclusive o que fica CORTADO por um contêiner com overflow escondido;
  - alvo < 44 px: botão/link/aba/resumo de quadro/"botão" de arquivo com largura ou altura menor que 44 px (links dentro de uma frase
    ficam de fora, como no critério 2.5.5 da WCAG);
  - rótulo cortado: o texto do botão não cabe na caixa dele (ex.: "Docum…" na barra de baixo);
  - botão coberto: com o botão rolado até o meio da tela (o mais perto possível), o ponto do centro dele (document.elementFromPoint)
    é de OUTRO elemento — barra de baixo fixa, cabeçalho fixo, faixa de aviso — ou fica fora da tela.
Não é a auditoria completa de acessibilidade (WCAG fica para a Fase 6): só layout e alcance dos botões."""

MEDIR_JS = r"""(arg) => {
  const escopos = (arg && arg.escopos) || ['body'];
  const semRolar = !!(arg && arg.semRolar);   // confere a tela COMO ESTÁ (ex.: barra fixa depois de rolar a página)
  const W = document.documentElement.clientWidth, H = innerHeight;
  const vis = (el) => {
    if (!el || !el.isConnected || !el.getClientRects().length) return false;
    // conteúdo de <details> fechado (fora do <summary>) não aparece, mesmo com caixa calculada
    for (let d = el.closest('details'); d; d = d.parentElement && d.parentElement.closest('details')) {
      if (!d.open && !el.closest('summary')) return false;
    }
    if (el.checkVisibility && !el.checkVisibility({ contentVisibilityAuto: true, opacityProperty: true, visibilityProperty: true })) return false;
    const cs = getComputedStyle(el);
    if (cs.visibility === 'hidden' || cs.display === 'none' || Number(cs.opacity) === 0) return false;
    const r = el.getBoundingClientRect();
    return r.width > 0.5 && r.height > 0.5;
  };
  const nome = (el) => {
    const id = el.id ? '#' + el.id : '';
    const ds = [...el.attributes].filter((a) => a.name.startsWith('data-') && a.name !== 'data-lucide').slice(0, 1).map((a) => `[${a.name}${a.value ? '="' + a.value.slice(0, 24) + '"' : ''}]`).join('');
    const txt = (el.getAttribute('aria-label') || el.textContent || '').replace(/\s+/g, ' ').trim().slice(0, 38);
    return `${el.tagName.toLowerCase()}${id}${ds}${txt ? ' "' + txt + '"' : ''}`;
  };
  const rolaLado = (el) => {   // dentro de uma faixa com rolagem lateral própria (ex.: pílulas da ficha): a sobra é de propósito
    for (let p = el.parentElement; p && p !== document.body && p !== document.documentElement; p = p.parentElement) {
      const ox = getComputedStyle(p).overflowX;
      if (ox === 'auto' || ox === 'scroll') return p;
    }
    return null;
  };
  const raizes = escopos.flatMap((s) => [...document.querySelectorAll(s)]).filter(vis);
  const dentro = (el) => raizes.some((r) => r === el || r.contains(el));
  const res = { largura: W, altura: H, rolagemLateral: Math.max(document.documentElement.scrollWidth, document.body.scrollWidth) - W, sobra: [], pequenos: [], cobertos: [], cortados: [] };
  // 1) sobra horizontal (só o elemento mais de fora que sobra; filhos dele não repetem a mesma linha)
  const sobram = new Set();
  for (const el of document.querySelectorAll('body *')) {
    if (!vis(el) || !dentro(el)) continue;
    if (el.closest('.sr-only, .sr-skip-link, #toastContainer, svg')) continue;
    const r = el.getBoundingClientRect();
    if (r.right <= W + 1 && r.left >= -1) continue;
    if (rolaLado(el)) continue;
    if (el.parentElement && sobram.has(el.parentElement)) { sobram.add(el); continue; }
    sobram.add(el);
    res.sobra.push(`${nome(el)} (${Math.round(r.left)}→${Math.round(r.right)} de ${W})`);
  }
  // 2) alvos de toque
  const SEL = 'button, a[href], [role="button"], [role="link"], [role="tab"], [role="switch"], summary, select, label:has(> input[type="file"])';
  const alvos = [...document.querySelectorAll(SEL)].filter((el) => vis(el) && dentro(el) && !el.disabled
    && !el.closest('.sr-only, .sr-skip-link, #toastContainer'));
  const emFrase = (el) => el.tagName === 'A' && getComputedStyle(el).display === 'inline'
    && [...el.parentElement.childNodes].some((n) => n !== el && n.nodeType === 3 && n.textContent.trim());
  for (const el of alvos) {
    if (emFrase(el)) continue;
    const r = el.getBoundingClientRect();
    if (r.width < 43.5 || r.height < 43.5) res.pequenos.push(`${nome(el)} (${Math.round(r.width)}x${Math.round(r.height)})`);
    // texto do botão cortado ("Docum…", rótulo escondido pela caixa)
    const cortado = [el, ...el.querySelectorAll('*')].find((x) => {
      if (!vis(x) || x.closest('svg, .sr-only')) return false;
      const cs = getComputedStyle(x);
      const corta = cs.textOverflow === 'ellipsis' || /(hidden|clip)/.test(cs.overflowX);
      return corta && x.scrollWidth > x.clientWidth + 1 && (x.textContent || '').trim();
    });
    if (cortado) res.cortados.push(`${nome(el)} (texto de ${cortado.scrollWidth}px numa caixa de ${cortado.clientWidth}px)`);
  }
  // 3) cobertos: rola o alvo até o meio (o mais perto possível) e confere quem está no centro dele
  const x0 = scrollX, y0 = scrollY;
  const roladores = [];
  for (const el of alvos) {
    const rl = rolaLado(el); if (rl) roladores.push([rl, rl.scrollLeft]);
    if (semRolar) { if (rl) { const a = el.getBoundingClientRect(), b = rl.getBoundingClientRect(); rl.scrollLeft += (a.left + a.width / 2) - (b.left + b.width / 2); } }
    else { try { el.scrollIntoView({ block: 'center', inline: 'nearest', behavior: 'instant' }); } catch (e) { el.scrollIntoView(); } }
    const r = el.getBoundingClientRect();
    const cx = Math.min(Math.max(r.left + r.width / 2, 0), W - 1), cy = r.top + r.height / 2;
    let motivo = '';
    if (cy < 0 || cy > H - 1 || r.left + r.width / 2 < 0 || r.left + r.width / 2 > W) motivo = 'fora da tela';
    else {
      const hit = document.elementFromPoint(cx, cy);
      const ok = hit && (hit === el || el.contains(hit) || (el.tagName === 'LABEL' && el.control === hit));
      if (!ok) motivo = 'coberto por ' + (hit ? nome(hit.closest('[id]') || hit) : 'nada');
    }
    if (motivo) res.cobertos.push(`${nome(el)} — ${motivo}`);
  }
  for (const [rl, sl] of roladores.reverse()) rl.scrollLeft = sl;   // de trás para a frente: cada faixa volta ao ponto de antes
  window.scrollTo(x0, y0);
  res.alvos = alvos.length;
  return res;
}"""


def medir(page, tela, escopos=None, sem_rolar=False):
    """mede a tela atual; escopos = seletores das partes medidas (padrão: a página inteira)"""
    page.evaluate("() => document.querySelectorAll('#toastContainer > div').forEach((t) => t.remove())")
    r = page.evaluate(MEDIR_JS, {'escopos': escopos or ['body'], 'semRolar': sem_rolar})
    r['tela'] = tela
    return r


def problemas(r):
    n = len(r['sobra']) + len(r['pequenos']) + len(r['cobertos']) + len(r['cortados']) + (1 if r['rolagemLateral'] > 1 else 0)
    return n


def tabela(medidas):
    """tabela em texto (Markdown) — uma linha por tela/tamanho"""
    linhas = ['| Tela | Tamanho | Rolagem lateral (px) | Sobra horizontal | Alvos < 44 px | Botões cobertos | Rótulos cortados | Alvos medidos |',
              '|---|---|---|---|---|---|---|---|']
    for r in medidas:
        linhas.append(f"| {r['tela']} | {r['largura']}x{r['altura']} | {max(0, r['rolagemLateral'])} | {len(r['sobra'])} | {len(r['pequenos'])} | "
                      f"{len(r['cobertos'])} | {len(r.get('cortados', []))} | {r['alvos']} |")
    return '\n'.join(linhas)


def detalhes(medidas, limite=12):
    out = []
    for r in medidas:
        if not problemas(r):
            continue
        out.append(f"## {r['tela']} ({r['largura']}x{r['altura']})")
        for k, rot in (('sobra', 'sobra'), ('pequenos', '< 44 px'), ('cobertos', 'coberto'), ('cortados', 'cortado')):
            for x in r[k][:limite]:
                out.append(f'  - {rot}: {x}')
            if len(r[k]) > limite:
                out.append(f'  - … e mais {len(r[k]) - limite} ({rot})')
    return '\n'.join(out)
