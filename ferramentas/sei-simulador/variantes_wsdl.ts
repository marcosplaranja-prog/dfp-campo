// Variantes do WSDL do SEI para o teste de contrato (S08/S1): a instância "real" com o contrato alterado.
//   referencia                 WSDL de referência (SEI 5.x)
//   ordem_trocada              incluirDocumento com IdUnidade e Documento trocados de posição (RPC é posicional!)
//   sem_operacao               sem a operação consultarDocumento
//   campo_obrigatorio_novo     Documento com campo obrigatório novo (CodigoNovo, minOccurs=1, não nulo)
//   campo_opcional_novo        Documento com SinAssinado opcional (SEI 5.1, cliente ANPD) — tolerado (só aviso)
//   campo_removido             Documento sem IdHipoteseLegal (o DFP preenche este campo) — divergência
//   soap_action                SOAPAction diferente em gerarProcedimento
//   document_literal           binding document/literal (outro estilo de mensagem)
//   endereco_diferente         só o soap:address muda (a impressão digital NÃO muda)
//   operacao_extra_nao_usada   operação nova que o DFP não usa (a impressão digital das usadas não muda)
export type VarianteWsdl =
  | "referencia" | "ordem_trocada" | "sem_operacao" | "campo_obrigatorio_novo" | "campo_opcional_novo" | "campo_removido" | "soap_action"
  | "document_literal" | "endereco_diferente" | "operacao_extra_nao_usada";

function trocar(xml: string, de: string | RegExp, para: string): string {
  const r = xml.replace(de, para);
  if (r === xml) throw new Error(`variante do WSDL: trecho não encontrado (${String(de).slice(0, 80)})`);
  return r;
}

export function aplicarVariante(xml: string, v: VarianteWsdl): string {
  switch (v) {
    case "referencia":
      return xml;
    case "ordem_trocada":
      return trocar(xml,
        /(<wsdl:message name="incluirDocumentoRequest">[\s\S]*?)(<wsdl:part name="IdUnidade" type="xsd:string"\/>)(\s*)(<wsdl:part name="Documento" type="tns:Documento"\/>)/,
        "$1$4$3$2");
    case "sem_operacao":
      return trocar(trocar(xml, /<wsdl:operation name="consultarDocumento">[\s\S]*?<\/wsdl:operation>/, ""),
        /<wsdl:operation name="consultarDocumento">[\s\S]*?<\/wsdl:operation>/, "");
    case "campo_obrigatorio_novo":
      return trocar(xml, /(<xsd:complexType name="Documento">\s*<xsd:all>)/, '$1\n          <xsd:element name="CodigoNovo" type="xsd:string"/>');
    case "campo_opcional_novo":
      return trocar(xml, /(<xsd:complexType name="Documento">\s*<xsd:all>)/, '$1\n          <xsd:element name="SinAssinado" type="xsd:string" minOccurs="0" nillable="true" />');
    case "campo_removido":
      return trocar(xml, /(<xsd:complexType name="Documento">[\s\S]*?)<xsd:element name="IdHipoteseLegal"[^>]*\/>\s*/, "$1");
    case "soap_action":
      return trocar(xml, /(<wsdl:operation name="gerarProcedimento">\s*<soap:operation soapAction=")SeiAction(")/, "$1SeiAction2$2");
    case "document_literal":
      return trocar(xml, /<soap:binding style="rpc"/, '<soap:binding style="document"').replace(/use="encoded"/g, 'use="literal"');
    case "endereco_diferente":
      return trocar(xml, /(<soap:address\s+location=")[^"]*(")/, "$1https://outra-instancia.exemplo.test/sei/ws/SeiWS.php$2");
    case "operacao_extra_nao_usada":
      return trocar(trocar(trocar(xml,
        /(<wsdl:message name="incluirDocumentoRequest">)/,
        '<wsdl:message name="operacaoNovaRequest">\n    <wsdl:part name="SiglaSistema" type="xsd:string"/>\n  </wsdl:message>\n  <wsdl:message name="operacaoNovaResponse">\n    <wsdl:part name="parametros" type="xsd:string"/>\n  </wsdl:message>\n  $1'),
        /(<wsdl:portType name="SeiPortType">)/,
        '$1\n    <wsdl:operation name="operacaoNova">\n      <wsdl:input message="tns:operacaoNovaRequest"/>\n      <wsdl:output message="tns:operacaoNovaResponse"/>\n    </wsdl:operation>'),
        /(<wsdl:binding name="SeiBinding" type="tns:SeiPortType">\s*<soap:binding[^>]*\/>)/,
        '$1\n    <wsdl:operation name="operacaoNova">\n      <soap:operation soapAction="SeiAction" />\n      <wsdl:input><soap:body namespace="Sei" use="encoded" encodingStyle="http://schemas.xmlsoap.org/soap/encoding/"/></wsdl:input>\n      <wsdl:output><soap:body namespace="Sei" use="encoded" encodingStyle="http://schemas.xmlsoap.org/soap/encoding/"/></wsdl:output>\n    </wsdl:operation>');
  }
  throw new Error(`variante do WSDL desconhecida: ${v}`);
}
