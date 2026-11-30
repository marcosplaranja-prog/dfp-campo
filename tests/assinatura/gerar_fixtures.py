#!/usr/bin/env python3
"""Gera PDFs assinados de TESTE (CA fictícia, nada de certificado real) para o verificador de assinaturas.
   python3 tests/assinatura/gerar_fixtures.py <pasta_saida>
Cria: raiz.pem, outra_raiz.pem, original.pdf, assinado_ok.pdf, adulterado.pdf, alterado_depois.pdf,
      assinante_errado.pdf, outro_documento.pdf, sem_assinatura.pdf, raiz_desconhecida.pdf
v2.11 (nível da assinatura, campos ICP-Brasil — tudo fictício):
      icp_raiz.pem (família ICP), govbr_raiz.pem (família GOVBR), govbr_final.pem (intermediária "AC Final do Governo Federal
      do Brasil v1"), ecpf.pem/.key (e-CPF: otherName 2.16.76.1.3.1 + política 2.16.76.1.2.3.1), ecnpj.pem/.key (e-CNPJ:
      2.16.76.1.3.3 CNPJ + 2.16.76.1.3.4 CPF do responsável + política 2.16.76.1.2.1.1), cidadao_govbr.pem/.key (gov.br),
      icp_ecpf.pdf, icp_ecnpj.pdf, govbr.pdf, icp_sem_politica.pdf
v2.11 (F0 — forjamento da cadeia; tudo fictício): forjado.pem/.key e forjado_ecnpj.pem/.key são AUTOASSINADOS, com CN de
      "vítima", CPF/CNPJ no otherName e política ICP-Brasil; forjado_ecpf.pdf (anexa o e-CPF ecpf.pem de terceiro),
      forjado_govbr.pdf (anexa a intermediária govbr_final.pem), forjado_ecnpj.pdf (anexa ecnpj.pem), forjado_raiz.pdf (só a raiz).
      Todos têm de sair INVALIDA e sem nível.
v2.11 (F1 — validade na hora do servidor): ecpf_vencido.pem/.key (e-CPF da raiz ICP, válido só de 26/10 a 25/11/2025).
A assinatura segue o formato PAdES (CMS destacado com atributos assinados, /ByteRange + /Contents)."""
import os, subprocess, sys

OUT = sys.argv[1] if len(sys.argv) > 1 else "fixtures"
os.makedirs(OUT, exist_ok=True)
P = lambda n: os.path.join(OUT, n)

def sh(*args):
    subprocess.run(args, check=True, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)

def ca(nome, cn):
    sh("openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout", P(nome + ".key"), "-out", P(nome + ".pem"),
       "-days", "3650", "-subj", f"/C=BR/O=Teste DFP/CN={cn}",
       "-addext", "basicConstraints=critical,CA:TRUE", "-addext", "keyUsage=critical,keyCertSign,cRLSign")

def cert(nome, cn, ca_nome, extra="", eh_ca=False):
    sh("openssl", "req", "-newkey", "rsa:2048", "-nodes", "-keyout", P(nome + ".key"), "-out", P(nome + ".csr"),
       "-subj", f"/C=BR/O=Teste DFP/CN={cn}")
    ext = P(nome + ".ext")
    base = ("basicConstraints=critical,CA:TRUE\nkeyUsage=critical,keyCertSign,cRLSign\n" if eh_ca
            else "basicConstraints=CA:FALSE\nkeyUsage=critical,digitalSignature,nonRepudiation\n")
    open(ext, "w").write(base + extra)
    sh("openssl", "x509", "-req", "-in", P(nome + ".csr"), "-CA", P(ca_nome + ".pem"), "-CAkey", P(ca_nome + ".key"),
       "-CAcreateserial", "-out", P(nome + ".pem"), "-days", "825", "-extfile", ext)

def pdf_original(texto):
    objs = [b"<< /Type /Catalog /Pages 2 0 R >>", b"<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] /Contents 4 0 R >>"]
    stream = f"BT /F1 12 Tf 72 760 Td ({texto}) Tj ET".encode()
    objs.append(b"<< /Length %d >>\nstream\n" % len(stream) + stream + b"\nendstream")
    out = bytearray(b"%PDF-1.4\n%\xe2\xe3\xcf\xd3\n")
    offs = []
    for i, o in enumerate(objs, 1):
        offs.append(len(out)); out += b"%d 0 obj\n" % i + o + b"\nendobj\n"
    x = len(out)
    out += b"xref\n0 %d\n0000000000 65535 f \n" % (len(objs) + 1)
    for o in offs: out += b"%010d 00000 n \n" % o
    out += b"trailer\n<< /Size %d /Root 1 0 R >>\nstartxref\n%d\n%%%%EOF\n" % (len(objs) + 1, x)
    return bytes(out)

def assinar(base, signer, extra_ca, dados_extra=b""):
    """Acrescenta uma atualização incremental com o dicionário de assinatura e assina os bytes cobertos."""
    N = 16384
    sig = (b"\n5 0 obj\n<< /Type /Sig /Filter /Adobe.PPKLite /SubFilter /ETSI.CAdES.detached "
           b"/ByteRange [0 ########## ########## ##########] /Contents <" + b"0" * N + b"> /M (D:20261129120000-03'00') >>\nendobj\n%%EOF\n")
    doc = bytearray(base + sig)
    ini = doc.index(b"/Contents <") + len(b"/Contents ")
    fim = ini + N + 2
    br = f"[0 {ini:<10} {fim:<10} {len(doc) - fim:<10}]".encode()
    j = doc.index(b"[0 ##########")
    doc[j:j + len(br)] = br
    cobertos = bytes(doc[:ini]) + bytes(doc[fim:])
    open(P("_dados.bin"), "wb").write(cobertos)
    sh("openssl", "cms", "-sign", "-binary", "-in", P("_dados.bin"), "-signer", P(signer + ".pem"), "-inkey", P(signer + ".key"),
       "-certfile", P(extra_ca + ".pem"), "-outform", "DER", "-out", P("_sig.der"), "-md", "sha256", "-nosmimecap")
    der = open(P("_sig.der"), "rb").read().hex().encode()
    assert len(der) <= N
    doc[ini + 1:ini + 1 + len(der)] = der
    return bytes(doc) + dados_extra

ca("raiz", "AC RAIZ TESTE DFP")
ca("outra_raiz", "AC DESCONHECIDA")
cert("fiscal", "FISCAL DEMONSTRACAO DA SILVA:12345678909", "raiz")
cert("intruso", "OUTRA PESSOA QUALQUER:98765432100", "raiz")
cert("estranho", "FISCAL DEMONSTRACAO DA SILVA:12345678909", "outra_raiz")

orig = pdf_original("INTIMACAO INT-2026-0001 - documento de teste")
open(P("original.pdf"), "wb").write(orig)
open(P("sem_assinatura.pdf"), "wb").write(orig)
ok = assinar(orig, "fiscal", "raiz")
open(P("assinado_ok.pdf"), "wb").write(ok)
adult = bytearray(ok); k = adult.index(b"INT-2026-0001"); adult[k + 12:k + 13] = b"9"
open(P("adulterado.pdf"), "wb").write(bytes(adult))
open(P("alterado_depois.pdf"), "wb").write(ok + b"\n% texto acrescentado depois da assinatura\n%%EOF\n")
open(P("assinante_errado.pdf"), "wb").write(assinar(orig, "intruso", "raiz"))
open(P("outro_documento.pdf"), "wb").write(assinar(pdf_original("OUTRO DOCUMENTO QUALQUER"), "fiscal", "raiz"))
open(P("raiz_desconhecida.pdf"), "wb").write(assinar(orig, "estranho", "outra_raiz"))
# v2.11 — certificados no padrão ICP-Brasil (DOC-ICP-04): CPF/CNPJ no subjectAltName (otherName) e política 2.16.76.1.2.*
NASC_CPF = "01011980" + "52998224725" + "0" * 11 + "0" * 15 + "SSPRJ0"   # nascimento + CPF + NIS + RG + órgão (fictícios)
ca("icp_raiz", "AC RAIZ ICP TESTE DFP")
ca("govbr_raiz", "AC Raiz do Governo Federal do Brasil v1 TESTE DFP")
cert("govbr_final", "AC Final do Governo Federal do Brasil v1", "govbr_raiz", eh_ca=True)
cert("ecpf", "JOAO DA SILVA TESTE", "icp_raiz",
     f"subjectAltName=otherName:2.16.76.1.3.1;OCTETSTRING:{NASC_CPF}\ncertificatePolicies=2.16.76.1.2.3.1\n")
cert("ecnpj", "EMPRESA FICTICIA DEMO LTDA:11444777000161", "icp_raiz",
     "subjectAltName=otherName:2.16.76.1.3.3;PRINTABLESTRING:11444777000161,"
     "otherName:2.16.76.1.3.2;PRINTABLESTRING:MARIA DEMONSTRACAO SOUZA,"
     f"otherName:2.16.76.1.3.4;OCTETSTRING:{NASC_CPF}\ncertificatePolicies=2.16.76.1.2.1.1\n")
cert("icp_sem_politica", "PESSOA SEM POLITICA:52998224725", "icp_raiz")
cert("cidadao_govbr", "CIDADAO FICTICIO DA SILVA", "govbr_final",
     f"subjectAltName=otherName:2.16.76.1.3.1;OCTETSTRING:{NASC_CPF}\n")
open(P("icp_ecpf.pdf"), "wb").write(assinar(orig, "ecpf", "icp_raiz"))
open(P("icp_ecnpj.pdf"), "wb").write(assinar(orig, "ecnpj", "icp_raiz"))
open(P("icp_sem_politica.pdf"), "wb").write(assinar(orig, "icp_sem_politica", "icp_raiz"))
open(P("govbr.pdf"), "wb").write(assinar(orig, "cidadao_govbr", "govbr_final"))

# F0 — atacante: certificado AUTOASSINADO com CN de vítima, CPF fictício no otherName e política ICP; anexa ao CMS
# certificados públicos (de terceiro ou de AC) cuja cadeia vai até a raiz confiável. Nunca pode virar VALIDA/Q3/A2.
def autoassinado(nome, cn, extra):
    args = ["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout", P(nome + ".key"), "-out", P(nome + ".pem"),
            "-days", "365", "-subj", f"/C=BR/O=ICP-Brasil/CN={cn}",
            "-addext", "basicConstraints=CA:FALSE", "-addext", "keyUsage=critical,digitalSignature,nonRepudiation"]
    for x in extra: args += ["-addext", x]
    sh(*args)

CPF_VITIMA = "01011980" + "11144477735" + "0" * 11 + "0" * 15 + "SSPRJ0"   # CPF fictício (dígitos válidos)
autoassinado("forjado", "VITIMA FICTICIA DE TAL:11144477735",
             [f"subjectAltName=otherName:2.16.76.1.3.1;OCTETSTRING:{CPF_VITIMA}", "certificatePolicies=2.16.76.1.2.3.1"])
autoassinado("forjado_ecnpj", "EMPRESA FICTICIA DEMO LTDA:11444777000161",
             ["subjectAltName=otherName:2.16.76.1.3.3;PRINTABLESTRING:11444777000161,"
              f"otherName:2.16.76.1.3.4;OCTETSTRING:{CPF_VITIMA}", "certificatePolicies=2.16.76.1.2.1.1"])
open(P("forjado_ecpf.pdf"), "wb").write(assinar(orig, "forjado", "ecpf"))
open(P("forjado_govbr.pdf"), "wb").write(assinar(orig, "forjado", "govbr_final"))
open(P("forjado_ecnpj.pdf"), "wb").write(assinar(orig, "forjado_ecnpj", "ecnpj"))
open(P("forjado_raiz.pdf"), "wb").write(assinar(orig, "forjado", "icp_raiz"))

# F1 — e-CPF VENCIDO (emitido pela raiz ICP de teste, válido só de 26/10 a 25/11/2025): o teste assina com signingTime
# dentro da validade; conferido na hora do servidor, tem de sair fora da validade.
def ecpf_vencido():
    import datetime
    from cryptography import x509
    from cryptography.hazmat.primitives import hashes, serialization
    from cryptography.hazmat.primitives.asymmetric import rsa
    from cryptography.x509.oid import NameOID
    ca_cert = x509.load_pem_x509_certificate(open(P("icp_raiz.pem"), "rb").read())
    ca_key = serialization.load_pem_private_key(open(P("icp_raiz.key"), "rb").read(), None)
    chave = rsa.generate_private_key(public_exponent=65537, key_size=2048)
    cpf = CPF_VITIMA.replace("11144477735", "52998224725").encode()
    other = x509.OtherName(x509.ObjectIdentifier("2.16.76.1.3.1"), b"\x04" + bytes([len(cpf)]) + cpf)
    c = (x509.CertificateBuilder()
         .subject_name(x509.Name([x509.NameAttribute(NameOID.COUNTRY_NAME, "BR"), x509.NameAttribute(NameOID.ORGANIZATION_NAME, "Teste DFP"),
                                  x509.NameAttribute(NameOID.COMMON_NAME, "JOAO DA SILVA TESTE")]))
         .issuer_name(ca_cert.subject).public_key(chave.public_key()).serial_number(x509.random_serial_number())
         .not_valid_before(datetime.datetime(2025, 10, 26, tzinfo=datetime.timezone.utc))
         .not_valid_after(datetime.datetime(2025, 11, 25, tzinfo=datetime.timezone.utc))
         .add_extension(x509.BasicConstraints(ca=False, path_length=None), critical=False)
         .add_extension(x509.KeyUsage(True, True, False, False, False, False, False, False, False), critical=True)
         .add_extension(x509.SubjectAlternativeName([other]), critical=False)
         .add_extension(x509.CertificatePolicies([x509.PolicyInformation(x509.ObjectIdentifier("2.16.76.1.2.3.1"), None)]), critical=False)
         .sign(ca_key, hashes.SHA256()))
    open(P("ecpf_vencido.pem"), "wb").write(c.public_bytes(serialization.Encoding.PEM))
    open(P("ecpf_vencido.key"), "wb").write(chave.private_bytes(serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8,
                                                                serialization.NoEncryption()))
ecpf_vencido()

for f in os.listdir(OUT):
    if f.startswith("_") or f.endswith((".csr", ".ext", ".srl")): os.remove(P(f))
print("ok:", OUT)
