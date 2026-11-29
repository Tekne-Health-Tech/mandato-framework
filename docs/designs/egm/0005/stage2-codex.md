<!-- Codex (codex exec, read-only sandbox) re-check of design 0005 v2, saved as relayed. Only change: absolute local paths rewritten to repo-relative. -->

Veredito: **v2 ainda não aceitável**. Findings 1–14: **9 fechados, 5 ainda abertos**. Além disso, v2 introduz **6 blockers novos** e **4 should-fix novos**.

## Findings 1–14

1. **Fechado — owner/ACL de `SECURITY DEFINER`.**  
   §5.1 define `core_owner`, `search_path`, `REVOKE ... FROM PUBLIC`, grants por assinatura e inspeção de catálogo/testes por papel. Compatível com contrato de 0001. [0005 §5.1](docs/designs/0005-content-editorial-flow.md:81)

2. **Fechado — `api_rt` não forja resultado.**  
   Checker agora roda dentro do banco; `content_check_run` não recebe grant direto; API não fornece `ok` ou findings. [0005 §4.1](docs/designs/0005-content-editorial-flow.md:62)

3. **Fechado — check posterior à aprovação.**  
   `approved_at`, `approved_check_id` e novo check síncrono dentro de `content_publish`; comparação usa mesmo `content_sha256`. [0005 funções](docs/designs/0005-content-editorial-flow.md:40)

4. **Fechado — serialização.**  
   Toda transição começa com `SELECT ... FOR UPDATE`, revalida estado/versão/identidade/TOTP/check na mesma transação; matriz concorrente incluída. [0005 §3.1](docs/designs/0005-content-editorial-flow.md:36)

5. **Ainda aberto — snapshot público incompleto.**  
   Causas e vínculos de mídia viram versionados, tipo fica imutável. Porém dados projetados da mídia continuam vindo de `media_asset`, tabela mutável: `sha256`, dimensões, `deleted_at` e outros campos podem mudar e alterar bundle antigo. Pior: v2 não revoga DML de `media_asset`. Projeção atual demonstra essa leitura indireta. [0005 §3.2](docs/designs/0005-content-editorial-flow.md:52), [0001 migration](packages/db/migrations/0001_core.sql:647)

6. **Fechado — withdraw após reopen.**  
   `content_withdraw` aceita qualquer estado com `published_version`, limpa snapshot e enfileira publicação; archive exige withdraw prévio. [0005 funções](docs/designs/0005-content-editorial-flow.md:48)

7. **Fechado — motivo de override fora da auditoria.**  
   Motivo fica em registro C1 insert-only; auditoria guarda ID. Compatível com `audit.details_ok`, que aceita IDs, não texto livre. [0005 §4.1](docs/designs/0005-content-editorial-flow.md:68), [audit contract](packages/db/migrations/0001_core.sql:473)

8. **Ainda aberto — gate de aviso IA não fecha end-to-end.**  
   Readiness flag melhora desenho, mas `media_asset.ai_generated` não existe nem aparece nas mudanças de schema. Aprovação jurídica do texto também não bloqueia ativação; existe somente default e pergunta futura ao advogado. Gate descrito não pode ser implementado integralmente. [0005 §4.2](docs/designs/0005-content-editorial-flow.md:71), [media atual](packages/db/migrations/0001_core.sql:308)

9. **Ainda aberto — grants/RLS incompletos.**  
   Lista de revokes omite `media_asset`, que hoje possui `INSERT, UPDATE` e policies editoriais. Novas tabelas também não recebem matriz completa de owner, forced RLS, owner policy, worker reads e auditoria. [0005 §5.2](docs/designs/0005-content-editorial-flow.md:92), [grants atuais](packages/db/migrations/0001_core.sql:708)

10. **Fechado — projection bump.**  
    Define `projection_version: 2`, Appendix B, schema, fixture assinada e teste de reopen. [0005 §3.2](docs/designs/0005-content-editorial-flow.md:58)

11. **Ainda aberto — check vigente continua ambíguo.**  
    Shape, limites e `ok` gerado foram resolvidos. Porém “mais novo por `created_at`” não desempata timestamps iguais e não cria identidade única de check vigente. Falta ordem total, por exemplo `(created_at, id)`, ou referência explícita persistida por estado. [0005 §4.1](docs/designs/0005-content-editorial-flow.md:65)

12. **Ainda aberto — matriz de segurança parcial.**  
    Cobre ACL, papéis, DML, identidade e concorrência. Ainda faltam testes explícitos para:

    - inserção/chamada direta de `content_check_run`;
    - checks empatados/conflitantes;
    - `rules_sha256` stale;
    - check de versão errada;
    - update/delete de override;
    - mutação de `media_asset` após publicação.

    [0005 §8](docs/designs/0005-content-editorial-flow.md:135)

13. **Fechado — vocabulário de auditoria.**  
    Novas actions listadas; distinção entre evento semântico e row-trigger explicitada. [0005 §5.3](docs/designs/0005-content-editorial-flow.md:98)

14. **Fechado — `published_at`.**  
    Preserva primeira publicação; `last_published_at` registra correções; teste exige estabilidade da partição mensal. [0005 §3.2](docs/designs/0005-content-editorial-flow.md:57)

## Novos Blockers

1. **§3.1/§4.1 — override impossível de completar**

   **Falha:** `content_submit` cria check; se houver block, exige override. Mas override precisa do `check_id`. Se submit falhar, transação normalmente reverte check. Se não falhar, item já muda para `in_review`. Em publish, novo check recebe novo ID e override antigo não o cobre.

   **Mudança obrigatória:** definir protocolo transacional completo. Menor opção: submit com block persiste check, mantém `draft` e retorna ID; override vincula `(content_sha256, rules_sha256)`; segundo submit e publish aceitam esse override somente enquanto ambos hashes continuam iguais.

2. **§4.1/§4.2/§5.3 — configurações usadas pelo banco não têm armazenamento**

   **Falha:** checker precisa de `content.institutional`; publish precisa de `content.ai_label_channels_ready`. `core.instance` guarda apenas metadados/versionamento, sem esses campos. Nenhuma nova tabela/coluna ou sync policy foi definida. [instance atual](packages/db/migrations/0001_core.sql:119)

   **Mudança obrigatória:** definir storage C0/C1, colunas exatas, owner, escrita pelo `migrator`, sync de `tenant.yaml`, leitura por funções e comportamento quando configuração estiver ausente.

3. **§5.2/§5.3 — contrato de segurança das novas tabelas incompleto**

   **Falha:** `content_version_cause`, `content_version_media` e `institutional_rule` não recebem explicitamente owner, class comments, forced RLS, `owner_all`, staff/worker reads, triggers de auditoria e grants mínimos. Projeção pode ficar sem acesso; tabelas podem nascer fora do contrato congelado de 0001.

   **Mudança obrigatória:** listar DDL completo e testes de catálogo/grants para cada tabela nova.

4. **§3.2/§5.3 — migração forward-only perde dados existentes**

   **Falha:** itens publicados existentes recebem `last_published_at = null`; projeção v2 usa esse campo como `updated_at`, violando schema. Novas tabelas versionadas também ficam vazias, removendo causas e mídias dos bundles atuais.

   **Mudança obrigatória:** backfill transacional antes da troca de projeção:

   - `last_published_at = published_at` para itens já publicados;
   - copiar relações existentes para versões aplicáveis;
   - validar contagens e abortar migration em divergência;
   - testar item publicado pré-0006.

5. **§4.1 — `unaccent` não provisionado**

   **Falha:** migrations 0001–0005 não instalam extensão `unaccent`. Checker pode falhar na criação ou execução em banco limpo.

   **Mudança obrigatória:** provisionar extensão em schema conhecido e qualificar chamada, ou substituir por normalização sem extensão. Adicionar bootstrap test limpo.

6. **§4.2 — `ai_generated` inexistente**

   **Falha:** publish gate consulta atributo ausente em `media_asset`; implementação não compila ou sempre ignora imagens IA.

   **Mudança obrigatória:** adicionar `ai_generated boolean not null default false`, definir quem o grava, torná-lo imutável após criação e incluir classificação, auditoria, backfill e testes.

## Novos Should-fix

1. **§6 — erro TOTP incompatível com 0002**

   **Falha:** v2 define `401 recent_totp_required`; contrato aceito define `403 urn:mandato:error:reauth_required`. Cliente pode tratar como sessão inválida em vez de pedir TOTP.

   **Mudança:** reutilizar status e problem type de 0002. [0002 §3](docs/designs/0002-staff-auth.md:23)

2. **§3.1 — `content_create` não recebe ID**

   **Falha:** contrato 0001 exige UUID gerado pela aplicação. Assinatura atual sugere geração no banco.

   **Mudança:** `content_create(id, type, fields…)`, validando ID não nulo e usando-o para item/version joins.

3. **§3.2/§9 — rollout da projection v2 não trata apps antigos**

   **Falha:** bundle muda para projection v2 e adiciona `ai_label_text`, mas design não exige bump de `min_app_version`. Cliente antigo pode recusar ou interpretar incorretamente registros.

   **Mudança:** declarar versão mínima compatível e teste de manifest/update gate antes de emitir bundles v2.

4. **§2/§8 — teste de figuras cobre só `source_url`**

   **Falha:** regra exige `source_id`, `source_url` e `reference_date`; DoD testa apenas ausência de URL.

   **Mudança:** testar cada campo ausente, vazio, tipo inválido e array malformado.

Nenhum arquivo alterado. Não verificado: implementação `0006_core.sql`, ainda inexistente. Risco jurídico do wording IA continua dependente de validação humana.