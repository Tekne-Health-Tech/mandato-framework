<!-- Codex (codex exec, read-only sandbox) review of design 0005 v1, saved as relayed. Only change: absolute local paths rewritten to repo-relative. -->

Recomendação: **não aceitar v1**. Oito blockers. Design acerta intenção, mas ainda permite bypass, estados impossíveis e publicação sem garantia legal.

## Blockers

1. **`SECURITY DEFINER` sem proprietário e ACL completos** — §3 e §5 ([0005:33](docs/designs/0005-content-editorial-flow.md:33), [0005:60](docs/designs/0005-content-editorial-flow.md:60))

   - **Cenário:** migração cria funções como superuser. Sem `ALTER FUNCTION ... OWNER TO core_owner`, elas executam com poder de superuser e ignoram RLS. Sem `REVOKE ALL ... FROM PUBLIC`, `worker_c1`, que possui `USAGE` em `core`, pode chamar `content_record_check` pela permissão `PUBLIC` padrão.
   - **Mudança obrigatória:** especificar, para cada assinatura: proprietário `core_owner`; `REVOKE ALL FROM PUBLIC`; `EXECUTE` somente para papel necessário; verificação explícita de `session_user` quando autoridade depende do papel. Manter `search_path = ''` somente com todas as relações, funções, operadores e tipos qualificados; alternativamente seguir contrato congelado `pg_catalog, core, pg_temp`. Adicionar inspeção de `pg_proc.proowner`, `proacl`, `proconfig` e teste por cada papel runtime.

2. **`api_rt` pode forjar resultado institucional** — §4 ([0005:49](docs/designs/0005-content-editorial-flow.md:49))

   - **Cenário:** bug de handler, SQL injection ou rota montada incorretamente chama `content_record_check(..., ok=true, findings='[]')`. Editor passa por `submit`; publisher passa por `publish`. Isso viola regra de 0002: API verifica, banco reforça novamente ([0002:15](docs/designs/0002-staff-auth.md:15)). Rechecagem posterior pelo worker protege CDN, mas banco e auditoria já afirmam falsamente `published`.
   - **Mudança obrigatória:** remover `EXECUTE` de `api_rt`. Executar checker em processo isolado com papel próprio, sem credencial disponível ao API; registrar atestado ligado a `content_id`, `n`, hash canônico do conteúdo, versão do checker e regras. Transições validam esse atestado. Alternativa menor: checker determinístico dentro da fronteira confiável do banco.

3. **Regra “check posterior à aprovação” não pode ser implementada** — §3 e §5 ([0005:40](docs/designs/0005-content-editorial-flow.md:40), [0005:57](docs/designs/0005-content-editorial-flow.md:57))

   - **Cenário:** schema atual não possui `approved_at`; mudanças propostas também não adicionam. `content_publish` não tem valor confiável contra o qual comparar `content_check.created_at`.
   - **Mudança obrigatória:** adicionar `approved_at`, preenchido junto com `approver_id` e limpo em save/reopen, ou guardar referência imutável ao check usado pela aprovação. Publicação deve exigir check posterior e referente ao mesmo hash/version.

4. **Transições não exigem serialização por item** — §3

   - **Cenário:** `content_save` e `content_approve` leem simultaneamente versão `n`. Save grava `n+1/draft`; approve usa leitura antiga e pode terminar com `current_version=n+1`, estado `approved` e aprovação referente a `n`.
   - **Mudança obrigatória:** toda transição começa com `SELECT ... FOR UPDATE` sobre `content_item`, então revalida estado, `current_version`, identidade, TOTP e check dentro da mesma transação. Adicionar testes concorrentes save/approve, approve/publish, reopen/publish e dois saves.

5. **Reopen não preserva snapshot público** — §3 Corrections ([0005:45](docs/designs/0005-content-editorial-flow.md:45))

   - **Cenário:** texto vem de `published_version`, mas `type`, causas e mídias vêm de estruturas não versionadas: `content_item.type`, `content_cause` e `content_media` ([content.json:16](packages/core-publish/projections/content.json:16), [content.json:40](packages/core-publish/projections/content.json:40)). Correção em draft troca causa, imagem ou tipo imediatamente no bundle antigo, antes de nova aprovação.
   - **Mudança obrigatória:** versionar todo dado projetado, incluindo tipo, causas e mídias, ou criar snapshot publicado imutável. Projeção deve ler exclusivamente snapshot/version `published_version`. Não usar `content_item.updated_at`, pois reopen/save expõe atividade editorial e altera bundle sem mudança publicada.

6. **Conteúdo reaberto não pode sofrer retirada urgente** — §3

   - **Cenário:** após reopen, estado é `draft`, mas versão antiga continua pública. `content_withdraw` aceita somente `published`; `archive` aceita `draft`, porém não enfileira `core.publish`. Conteúdo juridicamente problemático pode continuar no CDN indefinidamente.
   - **Mudança obrigatória:** permitir withdraw sempre que `published_version is not null`, qualquer que seja estado editorial, e sempre gerar publicação/takedown. Archive de item previamente publicado deve retirar e enfileirar geração, ou exigir withdraw antes.

7. **Override “com motivo na auditoria” contradiz contrato de auditoria** — §2, §5 e §8 ([0005:16](docs/designs/0005-content-editorial-flow.md:16), [0005:75](docs/designs/0005-content-editorial-flow.md:75))

   - **Cenário:** `audit.write` recusa texto livre para impedir PII; testes existentes comprovam isso ([run.sh:105](packages/db/test/run.sh:105)). Teste proposto exige motivo literal na auditoria, portanto implementação segura não pode passar.
   - **Mudança obrigatória:** guardar motivo em registro C1 imutável de override; auditoria registra somente ID desse registro, ator e transição. Proibir update/delete direto desse registro. Reescrever teste para validar referência, não texto em `audit.event.details`.

8. **AI label não possui gate end-to-end de conformidade** — §4, §8 e §9

   - **Cenário:** bundle carrega apenas booleano; portal/app, imagem, watermark e export social ficam em missões posteriores, sem dependência que bloqueie publicação. Conteúdo assistido pode entrar no ar antes de algum renderer mostrar aviso. Testes verificam booleano, não aviso visual.
   - **Mudança obrigatória:** tornar renderização em todos os canais condição de release/publicação; testar texto visível como primeira linha, imagem/social e conteúdo gerado fora do gateway. Validar wording com responsável jurídico. Resolução exige aviso destacado e explícito para todo conteúdo produzido ou assistido por IA ([ALECE, Resolução 792/2026, art. 5º §3º](https://www.al.ce.gov.br/legislativo/leis-e-normativos-internos/1914/visualizar)).

## Should-fix

9. **Privilégios residuais e RLS incompletos** — §5

   - **Cenário:** design derruba policies, mas deixa grants de `INSERT, UPDATE` existentes em quatro tabelas ([0001_core.sql:716](packages/db/migrations/0001_core.sql:716)). Hoje forced RLS bloqueia; futura policy genérica ressuscita bypass. `content_check` não define forced RLS, owner policy nem leitura usada por `GET /content/:id`.
   - **Mudança obrigatória:** revogar DML direto em `content_item`, `content_version`, `content_cause`, `content_media`; declarar RLS completo de `content_check`; testar grants reais e DML direto em todas as tabelas, não só update de `state`.

10. **Contrato de projeção não especifica bump e migração de fixture** — Corrections e §8

   - **Cenário:** sem bump, `projection_version: 1` passa a ter semântica diferente. Teste atual exige somente estado `published`, então falhará ou será alterado sem provar snapshot de reopen ([demo-published.test.js:44](tests/demo-published.test.js:44)).
   - **Mudança obrigatória:** definir `content` projection version 2; atualizar Appendix B, JSON, fixture assinada e testes. Cobrir reopened com versão antiga, causas/mídias/tipo antigos e republish.

11. **`content_check` aceita JSON arbitrário e resultados conflitantes** — §5

   - **Cenário:** duas rows do mesmo `(content_id,n)` dizem `ok=true` e `ok=false`; seleção fica ambígua. `findings` pode conter payload enorme, shape inválido ou texto pessoal, contrariando “60-character excerpt”.
   - **Mudança obrigatória:** definir schema fechado, limite de quantidade/tamanho, severidades permitidas, coerência derivada entre `ok` e findings e regra inequívoca para check vigente. Preferível registro imutável identificado por UUID/hash.

12. **Matriz de testes de segurança insuficiente** — §8

   - **Cenário:** funções passam testes funcionais, mas continuam chamáveis por `PUBLIC`, worker, usuário sem JWT, `aal1`, suspenso ou papel errado.
   - **Mudança obrigatória:** adicionar testes para:
     - ACL/proprietário/`search_path` de cada função;
     - todos os papéis runtime e JWT ausente;
     - direct insert/update/delete em todas as tabelas;
     - suspended/removed, stale/future TOTP para approve e publish;
     - matriz completa de transições inválidas;
     - check forjado, conflitante, stale, hash errado e versão errada;
     - retirada de item reopened;
     - correção sem vazamento de tipo/causas/mídias;
     - renderer real exibindo AI label.

13. **Ações de auditoria não foram registradas** — §3

   - **Cenário:** `audit.write('submit',...)`, `approve`, `reopen` ou `archive` falha porque vocabulário atual não contém esses termos ([0001_core.sql:783](packages/db/migrations/0001_core.sql:783)).
   - **Mudança obrigatória:** listar e semear todas as novas actions. Clarificar “exatamente um evento”: um evento semântico por transição, além dos row-trigger events inevitáveis.

14. **Semântica de `published_at` contraditória** — §3

   - **Cenário:** tabela diz “sets `published_at = now()`” e logo diz “kept on republish”. Se mudar, correção migra entre partições mensais; se mantiver, ordenação por publicação não mostra data da correção.
   - **Mudança obrigatória:** escolher regra. Menor mudança: preservar `published_at` original e adicionar `last_published_at` se produto precisar ordenar correções. Testar partição após republish.

## Notes

15. **Four-eyes está conceitualmente mais forte que 0001.** Bloquear autor original e criador da versão é correto. Precisa permanecer dentro da função, usando `auth.uid()`, nunca IDs recebidos do cliente.

16. **`search_path = ''` pode ser melhor que incluir `pg_temp`.** Não é falha por si. Falha atual: design não exige qualificação completa nem testa catálogo resultante.

17. **Projeção por `published_version` continua boa base.** Problema não está no join da versão textual; está nos campos projetados fora dela e no gatilho de retirada.

Veredito: corrigir blockers 1–8 antes de EGM seguinte. Nenhum arquivo alterado.

Não verificado: `0006_core.sql` ainda não existe; revisão cobre design e contratos atuais, não implementação. Risco restante: wording jurídico final do aviso de IA exige validação humana especializada.