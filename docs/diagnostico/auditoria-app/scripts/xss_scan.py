"""Varredura estática: interpolações ${...} dentro de template literals do index.html que NÃO passam por escapeHtml/esc
e que mencionam campos típicos de dado digitado/servidor. Saída: arquivo:linha e a expressão (para triagem manual)."""
import re, sys
src = open(sys.argv[1], encoding='utf-8').read().split('\n')
SUSP = re.compile(r'(razao|Razao|endereco|Endereco|nome|Nome|obs|Obs|referencia|Referencia|bairro|Bairro|cnpj|Cnpj|email|caption|label|titulo|mensagem|message|motivo|texto|Texto|descricao|parecer|Parecer|irreg|relato|fato|exig|coord|matricula|numero|processo|erro|error|msg|nota|detalhe|assunto|orient)')
OK = re.compile(r'^\s*(escapeHtml|esc|escHtml|Number|fmtBRL|formatDateBR|Math\.|String\(Number|parseInt|\(?\d)')
out = []
for i, l in enumerate(src, 1):
    if '${' not in l:
        continue
    for m in re.finditer(r'\$\{([^{}]*(?:\{[^{}]*\}[^{}]*)*)\}', l):
        e = m.group(1).strip()
        if OK.match(e) or 'escapeHtml(' in e.split('?')[0][:40] or e.startswith("escapeHtml"):
            continue
        if SUSP.search(e) and not re.search(r'(Cls|cls|class|cor|Cor|COR|icon|Icon|id\b|Id\b|\.length|count|Count|total|qtd|idx|i\b|n\b)', e):
            out.append(f'{i}: ${{{e[:110]}}}')
print('\n'.join(out)); print(len(out), 'ocorrências para triagem', file=sys.stderr)
