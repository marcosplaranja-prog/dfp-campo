<?php
declare(strict_types=1);
/*
 * DFP Campo 2.14 — verificação da assinatura do PUSH (DFP → middleware do município) em PHP.
 *
 * Prova (lote J) de que um middleware PHP consegue conferir o push do DFP com a mesma regra das Edge Functions
 * (supabase/functions/_shared/integracao/assinatura.ts; contrato v2, README "Push"):
 *
 *   X-DFP-Assinatura: t=<unix em segundos>,v1=<hex HMAC_SHA256(segredo, "<t>.<corpo>")>   (um ou mais v1: rotação)
 *   aceitar só se |agora - t| <= 300 s e hash_equals() com algum v1; recusar X-DFP-Evento-Id repetido (replay).
 *
 * Uso:
 *   php verificar_hmac.php --vetor
 *       confere o vetor de referência (RETAGUARDA-2.14 §6.7) e os casos negativos; sai 0 (aprovado) ou 1.
 *   DFP_PUSH_SEGREDO=... DFP_PUSH_CABECALHO='t=...,v1=...' [DFP_PUSH_AGORA=<unix>] php verificar_hmac.php --verificar < corpo
 *       confere um push arbitrário (corpo pela entrada padrão, byte a byte); imprime JSON {ok, motivo}; sai 0/1.
 *   DFP_PUSH_SEGREDO=... DFP_PUSH_REGISTRO=/tmp/x.jsonl php -S 127.0.0.1:8837 verificar_hmac.php
 *       middleware de exemplo: recebe o push, confere a assinatura, a janela e o replay; responde 200 (aceito),
 *       401 (assinatura/janela) ou 409 (X-DFP-Evento-Id já recebido — o DFP trata 409 como "já entregue").
 *       DFP_PUSH_SEGREDO_ANTERIOR (opcional) = segredo anterior durante a rotação (24 h).
 * Dados fictícios. Sem dependências além do PHP 7.4+ (hash_hmac, hash_equals).
 */

const DFP_JANELA_S = 300;

/** Lê "t=<unix>,v1=<hex64>[,v1=...]"; null se o formato não for o do contrato. */
function dfp_ler_assinatura(?string $cab): ?array
{
    if ($cab === null || $cab === '' || strlen($cab) > 600) {
        return null;
    }
    $t = null;
    $v1 = [];
    foreach (explode(',', $cab) as $parte) {
        $kv = explode('=', trim($parte), 2);
        if (count($kv) !== 2) {
            continue;
        }
        [$k, $v] = $kv;
        if ($k === 't') {
            if ($t !== null || !preg_match('/^\d{1,12}$/', $v)) {
                return null;
            }
            $t = (int) $v;
        } elseif ($k === 'v1') {
            if (!preg_match('/^[0-9a-fA-F]{64}$/', $v)) {
                return null;
            }
            $v1[] = strtolower($v);
        }
    }
    if ($t === null || count($v1) === 0 || count($v1) > 4) {
        return null;
    }
    return ['t' => $t, 'v1' => $v1];
}

/**
 * Confere o push. $segredos = [atual, anterior?]. Devolve ['ok' => bool, 'motivo' => string, 'indice' => ?int].
 * Ordem: formato → janela → HMAC (em tempo constante, contra cada v1 e cada segredo).
 */
function dfp_verificar_push(array $segredos, ?string $cabecalho, string $corpo, int $agora, int $janela = DFP_JANELA_S): array
{
    $a = dfp_ler_assinatura($cabecalho);
    if ($a === null) {
        return ['ok' => false, 'motivo' => 'FORMATO', 'indice' => null];
    }
    if (abs($agora - $a['t']) > $janela) {
        return ['ok' => false, 'motivo' => 'JANELA', 'indice' => null];
    }
    $msg = $a['t'] . '.' . $corpo;
    foreach (array_values($segredos) as $i => $s) {
        if (!is_string($s) || $s === '') {
            continue;
        }
        $esperado = hash_hmac('sha256', $msg, $s);
        foreach ($a['v1'] as $v) {
            if (hash_equals($esperado, $v)) {
                return ['ok' => true, 'motivo' => 'OK', 'indice' => $i];
            }
        }
    }
    return ['ok' => false, 'motivo' => 'ASSINATURA', 'indice' => null];
}

/** Registro de X-DFP-Evento-Id já recebidos (arquivo com trava): true se é a primeira vez. */
function dfp_registrar_evento(string $arquivo, string $eventoId, array $extra): bool
{
    $f = fopen($arquivo, 'c+');
    if ($f === false) {
        throw new RuntimeException('registro inacessível');
    }
    try {
        flock($f, LOCK_EX);
        $vistos = stream_get_contents($f);
        if ($eventoId !== '' && strpos((string) $vistos, '"evento_id":"' . $eventoId . '"') !== false) {
            return false;
        }
        fseek($f, 0, SEEK_END);
        fwrite($f, json_encode(['evento_id' => $eventoId] + $extra, JSON_UNESCAPED_UNICODE | JSON_UNESCAPED_SLASHES) . "\n");
        fflush($f);
        return true;
    } finally {
        flock($f, LOCK_UN);
        fclose($f);
    }
}

function dfp_segredo_do_ambiente(string $nome): ?string
{
    $v = getenv($nome);
    if (is_string($v) && $v !== '') {
        return $v;
    }
    $arq = getenv($nome . '_ARQUIVO');
    if (is_string($arq) && $arq !== '' && is_readable($arq)) {
        return rtrim((string) file_get_contents($arq), "\r\n");
    }
    return null;
}

// ------------------------------------------------------------------------------------------------ middleware (php -S)
if (PHP_SAPI === 'cli-server') {
    header('Content-Type: application/json; charset=utf-8');
    $resp = function (int $st, array $j): void {
        http_response_code($st);
        echo json_encode($j, JSON_UNESCAPED_UNICODE | JSON_UNESCAPED_SLASHES);
    };
    if (($_SERVER['REQUEST_METHOD'] ?? '') !== 'POST') {
        $resp(405, ['ok' => false, 'motivo' => 'METODO']);
        return;
    }
    $segredos = [dfp_segredo_do_ambiente('DFP_PUSH_SEGREDO'), dfp_segredo_do_ambiente('DFP_PUSH_SEGREDO_ANTERIOR')];
    $corpo = (string) file_get_contents('php://input');
    $cab = $_SERVER['HTTP_X_DFP_ASSINATURA'] ?? null;
    $r = dfp_verificar_push($segredos, $cab, $corpo, time());
    $registro = getenv('DFP_PUSH_REGISTRO') ?: sys_get_temp_dir() . '/dfp-push-registro.jsonl';
    if (!$r['ok']) {
        // nunca grava o corpo (pode ter dados do auto): só o motivo
        file_put_contents($registro . '.recusas', json_encode(['motivo' => $r['motivo'], 'em' => time()]) . "\n", FILE_APPEND | LOCK_EX);
        $resp(401, ['ok' => false, 'motivo' => $r['motivo']]);
        return;
    }
    $eventoId = (string) ($_SERVER['HTTP_X_DFP_EVENTO_ID'] ?? '');
    $novo = dfp_registrar_evento($registro, $eventoId, [
        'evento' => (string) ($_SERVER['HTTP_X_DFP_EVENTO'] ?? ''),
        'id' => (string) ($_SERVER['HTTP_X_DFP_ID'] ?? ''),
        'versao' => (string) ($_SERVER['HTTP_X_DFP_VERSAO'] ?? ''),
        'segredo' => $r['indice'] === 0 ? 'atual' : 'anterior',
        'corpo_sha256' => hash('sha256', $corpo),
    ]);
    if (!$novo) {
        $resp(409, ['ok' => true, 'motivo' => 'JA_RECEBIDO']);
        return;
    }
    $resp(200, ['ok' => true, 'motivo' => 'OK']);
    return;
}

// ------------------------------------------------------------------------------------------------ linha de comando
$modo = $argv[1] ?? '--vetor';
if ($modo === '--verificar') {
    $seg = dfp_segredo_do_ambiente('DFP_PUSH_SEGREDO');
    $corpo = (string) stream_get_contents(STDIN);
    $agora = getenv('DFP_PUSH_AGORA');
    $r = dfp_verificar_push([$seg, dfp_segredo_do_ambiente('DFP_PUSH_SEGREDO_ANTERIOR')], getenv('DFP_PUSH_CABECALHO') ?: null, $corpo,
        is_string($agora) && $agora !== '' ? (int) $agora : time());
    echo json_encode($r), "\n";
    exit($r['ok'] ? 0 : 1);
}
if ($modo !== '--vetor') {
    fwrite(STDERR, "uso: php verificar_hmac.php --vetor | --verificar\n");
    exit(2);
}

// vetor de referência (RETAGUARDA-2.14 §6.7; tests/integracao_edge/assinatura_test.ts)
$SEG = 'segredo-ficticio-vetor-0001';
$T = 1764633600;
$CORPO = '{"id":1,"evento":"documento.emitido"}';
$ESPERADO = 'bbbbad34d35066eaee56079398ddf486f9079ffed4d7bb159390bca8dbe2f66b';
$CAB = "t={$T},v1={$ESPERADO}";
$falhas = 0;
$n = 0;
$confere = function (bool $cond, string $nome) use (&$falhas, &$n): void {
    $n++;
    if ($cond) {
        echo "ok - {$nome}\n";
    } else {
        $falhas++;
        echo "FALHA - {$nome}\n";
    }
};
$confere(hash_hmac('sha256', "{$T}.{$CORPO}", $SEG) === $ESPERADO, 'HMAC-SHA256 do vetor = ' . $ESPERADO);
$confere(dfp_verificar_push([$SEG], $CAB, $CORPO, $T + 10)['ok'] === true, 'push do vetor aceito (10 s depois)');
$confere(dfp_verificar_push([$SEG], $CAB, $CORPO, $T - 300)['ok'] === true, 'limite da janela: 300 s antes ainda vale');
$confere(dfp_verificar_push([$SEG], $CAB, $CORPO, $T + 301)['motivo'] === 'JANELA', 'fora da janela (301 s) recusado');
$confere(dfp_verificar_push(['outro-segredo'], $CAB, $CORPO, $T)['motivo'] === 'ASSINATURA', 'segredo errado recusado');
$confere(dfp_verificar_push([$SEG], $CAB, '{"id":1,"evento":"documento.emitido" }', $T)['motivo'] === 'ASSINATURA', 'corpo alterado (1 byte) recusado');
$confere(dfp_verificar_push([$SEG], "t=" . ($T + 1) . ",v1={$ESPERADO}", $CORPO, $T)['motivo'] === 'ASSINATURA', 'carimbo de tempo trocado recusado');
$confere(dfp_verificar_push([$SEG], "t={$T},v1=" . strtoupper($ESPERADO), $CORPO, $T)['ok'] === true, 'hex maiúsculo aceito (como o DFP)');
$confere(dfp_verificar_push(['segredo-novo-0002', $SEG], "t={$T},v1=" . str_repeat('a', 64) . ",v1={$ESPERADO}", $CORPO, $T) === ['ok' => true, 'motivo' => 'OK', 'indice' => 1],
    'rotação: dois v1 no cabeçalho e o segredo anterior confere (índice 1)');
foreach (['', 'v1=' . $ESPERADO, "t={$T}", "t=abc,v1={$ESPERADO}", "t={$T},v1=" . substr($ESPERADO, 1), "t={$T},t={$T},v1={$ESPERADO}",
    "t={$T}," . implode(',', array_fill(0, 5, "v1={$ESPERADO}"))] as $ruim) {
    $confere(dfp_verificar_push([$SEG], $ruim, $CORPO, $T)['motivo'] === 'FORMATO', 'cabeçalho malformado recusado: ' . ($ruim === '' ? '(vazio)' : substr($ruim, 0, 24)));
}
$reg = tempnam(sys_get_temp_dir(), 'dfp-push-');
$confere(dfp_registrar_evento($reg, 'f3615528-87ca-5ea4-9092-10087f16872a', []) === true
    && dfp_registrar_evento($reg, 'f3615528-87ca-5ea4-9092-10087f16872a', []) === false, 'replay: o mesmo X-DFP-Evento-Id é recusado na 2ª vez');
@unlink($reg);
echo $falhas === 0 ? "APROVADO: {$n} verificações\n" : "REPROVADO: {$falhas} de {$n}\n";
exit($falhas === 0 ? 0 : 1);
