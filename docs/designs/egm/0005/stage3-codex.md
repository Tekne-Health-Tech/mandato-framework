<!-- Codex (codex exec, read-only sandbox) final check of design 0005 v3, saved as relayed. Only change: absolute local paths rewritten to repo-relative. -->

## Situação dos itens do stage 2

| Item | Fechado? |
|---|---|
| Open 5 — snapshot de mídia | Sim |
| Open 8 — gate IA end-to-end | Sim |
| Open 9 — grants/RLS | **Não** |
| Open 11 — check vigente | Sim |
| Open 12 — matriz de testes | Sim |
| New B1 — protocolo de override | **Não** |
| New B2 — storage de configurações | **Não** |
| New B3 — contrato das novas tabelas | **Não** |
| New B4 — backfill | Sim |
| New B5 — `unaccent` | Sim |
| New B6 — `ai_generated` | Sim |
| New S1 — erro TOTP | Sim |
| New S2 — ID de `content_create` | Sim |
| New S3 — rollout projection v2 | Sim |
| New S4 — testes de figuras | Sim |

## Blockers restantes

1. **Persistência do check bloqueado ainda sem contrato transacional executável.**

   §13.2 diz que `content_submit` “commits” o check e retorna `422`. Função PostgreSQL não pode fazer `COMMIT`; se sinalizar erro, `withRequest` desfaz transação inteira, conforme contrato de [0002 §7](<docs/designs/0002-staff-auth.md:90>). Falta declarar retorno normal da função e conversão posterior para HTTP.

   Correção mínima: `content_submit` retorna resultado estruturado, por exemplo `(accepted, check_id)`, sem exception quando houver block. `withRequest` confirma transação; handler então responde `422 institutional_block`.

2. **Contrato SQL/security das novas estruturas continua incompleto.**

   §13.4 promete contrato completo, mas fornece só classe e políticas genéricas para cinco tabelas. Faltam tipos, nullability, defaults, PKs, FKs, delete actions e constraints exigidos pelo contrato de [0001 §4.2](<docs/designs/0001-core-contracts.md:65>).

   Além disso, `content_setting`, criada em [§13.3](<docs/designs/0005-content-editorial-flow.md:221>), é sexta tabela e ficou fora da matriz de [§13.4](<docs/designs/0005-content-editorial-flow.md:239>). Não recebe explicitamente:

   - `owner_all`, necessário com forced RLS;
   - audit trigger;
   - política/grants exatos de escrita por `migrator`;
   - catalog test;
   - tipos, defaults e constraints das colunas.

   Mesmo problema cobre colunas novas em tabelas existentes e detalhes incompletos de `institutional_rule`, `content_check`, `content_override` e tabelas versionadas.

## Verify at implementation review

- Imutabilidade real dos objetos de mídia content-addressed e validação de hash.
- Cardinalidade do backfill para múltiplas versões e itens já withdrawn.
- Remoção das policies `edit_*` residuais de `media_asset`.
- Catalog tests cobrindo seis tabelas, colunas novas, grants, comments, triggers e RLS.
- Hash de regras e `fold_text` determinísticos sob sync concorrente.

Não verificado: implementação, pois `0006_core.sql` ainda não existe. Risco atual está no design, não apenas em testes futuros.

**Not accept.**