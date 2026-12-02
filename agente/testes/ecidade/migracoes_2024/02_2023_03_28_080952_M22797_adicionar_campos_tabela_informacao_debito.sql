-- GERADO por extrair_migracoes.py - NÃO EDITAR À MÃO.
-- Fonte: e-Cidade (github.com/DBSeller/ecidade), database/migrations/2023_03_28_080952_M22797_adicionar_campos_tabela_informacao_debito.php
-- Conteúdo: o SQL enviado ao banco pelo método up(), na ordem de execução.
-- Codificação original LATIN1, convertida para UTF-8.

-- ---- bloco 1 ----
        ALTER TABLE informacaodebito ADD k163_observacao varchar(500);
        ALTER TABLE informacaodebito ADD k163_manual boolean;

-- ---- bloco 2 ----
drop trigger  if exists tg_arrecad_informacaodebito on issqn.issvar;
drop trigger  if exists tg_arrecad_informacaodebito on caixa.arrecad;
drop trigger  if exists tg_arrecad_informacaodebito on issqn.issvarlev;
drop function if exists fc_arrecad_informacaodebito();

CREATE OR REPLACE FUNCTION public.fc_arrecad_informacaodebito()
RETURNS trigger
AS $$
declare 

  dDataOperacao date;
  sObservacao   varchar;
  bManual       boolean;
  iTipoDebito   integer;
  sTabela       varchar;
  iNumpre       integer;
  iNumpar       integer;
  
  crLevanta     refcursor;
  rLevanta      record;
  
begin
  
  
  sTabela       := lower(TG_TABLE_NAME);
  
  /**
   * Quando for um débito de issqn 
   * Levantamento, complementar ou variável
   */
  if sTabela = 'issvar' then 

      dDataOperacao := fc_getsession('DB_datausu');
      sObservacao   := 'Encerramento de competência';
      bManual       := false;

    /**
     * Verifica se a data do numpre ja se encontra registrada
     */
    perform * from informacaodebito where informacaodebito.k163_numpre = new.q05_numpre and informacaodebito.k163_numpar = new.q05_numpar;
    
    /**
     * Se sim, atualiza para a data informada
     */
    if found then 

      if lower(TG_OP) <> 'insert' then
        
        /**
         * Verifica se houve alguma alteração nos valores. Se sim, atualiza.
         */
        if ((new.q05_vlrinf <> old.q05_vlrinf) or (new.q05_valor <> old.q05_valor)) then
        
         update informacaodebito set k163_data = dDataOperacao, k163_observacao = sObservacao, k163_manual = bManual where k163_numpre = new.q05_numpre and k163_numpar = new.q05_numpar;
         
        end if;
      else 
        update informacaodebito set k163_data = dDataOperacao, k163_observacao = sObservacao, k163_manual = bManual where k163_numpre = new.q05_numpre and k163_numpar = new.q05_numpar;
      end if;
      
    /**
     * Se não, insere um novo registro armazenando a data de origem do numpre
     */  
    else
    
      insert into informacaodebito (k163_sequencial, k163_numpre, k163_numpar, k163_data, k163_observacao, k163_manual) values (nextval('informacaodebito_k163_sequencial_seq'), new.q05_numpre, new.q05_numpar, dDataOperacao, sObservacao, bManual);
      
    end if;
    
  /**
   * Movimentos na tabela arrecad
   */  
  elsif sTabela = 'arrecad' then
  
    /**
     * Verifica o tipo de débito
     */
    select k03_tipo into iTipoDebito from arretipo where k00_tipo = new.k00_tipo;
  
    /**
     * Divida ativa
     */
    if iTipoDebito = 5 then 
      
      /**
       * Verifica o numpre de origem da divida
       */   
      select informacaodebito.k163_data, informacaodebito.k163_observacao, informacaodebito.k163_manual
        into dDataOperacao, sObservacao, bManual
        from divida 
             inner join divold   
                     on divold.k10_coddiv  = divida.v01_coddiv
             inner join informacaodebito 
                     on divold.k10_numpre = informacaodebito.k163_numpre
                    and divold.k10_numpar = informacaodebito.k163_numpar
       where divida.v01_numpre = new.k00_numpre
         and divida.v01_numpar = new.k00_numpar;
   
      /**
       * Não permite inclusao de informação duplicada.
       */ 
      perform * 
         from informacaodebito
        where k163_numpre = new.k00_numpre
          and k163_numpar = new.k00_numpar;

      if not found and dDataOperacao is not null then
        insert into informacaodebito (k163_sequencial, k163_numpre, k163_numpar, k163_data, k163_observacao, k163_manual) values (nextval('informacaodebito_k163_sequencial_seq'), new.k00_numpre, new.k00_numpar, dDataOperacao, sObservacao, bManual);
      end if;

    elsif iTipoDebito = 13 then 
      
      /**
       * Verifica o numpre de origem cob. adm.
       */   
      select informacaodebito.k163_data, informacaodebito.k163_observacao, informacaodebito.k163_manual
        into dDataOperacao, sObservacao, bManual
        from diversos 
             inner join diverimportaold 
                     on diversos.dv05_coddiver      = diverimportaold.dv13_diversos
             inner join informacaodebito  
                     on diverimportaold.dv13_numpre = informacaodebito.k163_numpre
                    and diverimportaold.dv13_numpar = informacaodebito.k163_numpar
       where diverimportaold.dv13_numpre = new.k00_numpre
         and diverimportaold.dv13_numpar = new.k00_numpar;
   
      /**
       * Não permite inclusao de informação duplicada.
       */ 
      perform * 
         from informacaodebito
        where k163_numpre = new.k00_numpre
          and k163_numpar = new.k00_numpar;

      if not found and dDataOperacao is not null then
        insert into informacaodebito (k163_sequencial, k163_numpre, k163_numpar, k163_data, k163_observacao, k163_manual) values (nextval('informacaodebito_k163_sequencial_seq'), new.k00_numpre, new.k00_numpar, dDataOperacao, sObservacao, bManual);
      end if;

    end if;
  
  elsif sTabela = 'issvarlev' then

    /**
     * Verifica se é um registro de levantamento fiscal
     */
    select distinct y60_data, issvar.q05_numpre, issvar.q05_numpar
          into dDataOperacao, iNumpre, iNumpar
      from levanta
          inner join issvarlev on issvarlev.q18_codlev = levanta.y60_codlev
          inner join issvar    on issvar.q05_codigo    = issvarlev.q18_codigo
    where issvar.q05_codigo = new.q18_codigo limit 1;
    
    /**
     * Se nao for issqn variavel por levamentamento fiscal e complementar ou fixado 
     * é setada a data da sessao no momento em que usuario gera valor. 
     */ 
    if found then 

      sObservacao := 'Levantamento Fiscal';

      update informacaodebito set k163_data = dDataOperacao, k163_observacao = sObservacao where k163_numpre = iNumpre and k163_numpar = iNumpar;

    end if;

  end if;
  
  return new;
     
end;
$$
LANGUAGE 'plpgsql';

create trigger tg_arrecad_informacaodebito after insert on caixa.arrecad for each row execute             procedure fc_arrecad_informacaodebito();
create trigger tg_arrecad_informacaodebito after insert or update on issqn.issvar for each row execute    procedure fc_arrecad_informacaodebito();
create trigger tg_arrecad_informacaodebito after insert or update on issqn.issvarlev for each row execute procedure fc_arrecad_informacaodebito();

-- ---- bloco 3 ----
        insert into db_itensmenu( id_item ,descricao ,help ,funcao ,itemativo ,manutencao ,desctec ,libcliente ) values ( 228894 ,'Data de Lançamento' ,'Data de Lançamento' ,'web/tributario/arrecadacao/data-de-lancamento' ,'1' ,'1' ,'Rotina para registrar manualmente a data de lançamento de débitos.' ,'true' );
        insert into db_menu( id_item ,id_item_filho ,menusequencia ,modulo ) values ( 32 ,228894 ,1016 ,1985522 );

insert into public.migrations (migration, batch)
select '2023_03_28_080952_M22797_adicionar_campos_tabela_informacao_debito', coalesce(max(batch), 0) + 1 from public.migrations
 where not exists (select 1 from public.migrations where migration = '2023_03_28_080952_M22797_adicionar_campos_tabela_informacao_debito');
