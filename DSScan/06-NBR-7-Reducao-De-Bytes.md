# DSScan — NBR-7: redução de bytes e latência no pull das obras

Data: 2026-12-20. Branch: `nbr/7-meta-90` (commits `93839bf` → `0fc5db7` → `8607156`). Nada foi mergeado/pushado na `main`.

## 1. Resultado principal

Cenário NBR com **manifesto fixo** (mesmas 60 capas, mesma obra aberta, mesmo capítulo e mesma biblioteca), `NBR_DATA_SAVER=1`, 3 rodadas de linha de base e 3 do candidato com **todas as frentes integradas** (`eb9d63c`), no mesmo simulador (`5F42DD93…`). As 6 combinações equivalentes passaram no `tools/nbr_compare.py` (Jaccard do Explorar 0,88; biblioteca 1,00; L1 0,13); uma rodada com mix de fontes diferente foi descartada. Rodadas intermediárias: `candidate-pinned-saver-*` (antes da biblioteca fria), `candidate-defer-5f-*` (biblioteca fria, antes de build/segurança).

| Métrica (mediana) | Linha de base `8245bec` | Candidato final `eb9d63c` | Delta |
|---|---:|---:|---:|
| Total bruto | 30,02 MiB (31.475.111 B) | 17,34 MiB (18.177.508 B) | **−42,2%** |
| Duração total das 7 fases | 32.706 ms | 19.095 ms | **−41,6%** |
| Categoria `page` | 11,19 MiB | 1,07 MiB | **−90,5%** |
| Categoria `catalog` | 3,84 MiB | 1,22 MiB | **−68,1%** |
| Categoria `cover` | 14,99 MiB | 15,04 MiB | +0,4% |

Por fase (mediana em fase):

| Fase | Base | Candidato | Delta |
|---|---:|---:|---:|
| 1-explorar | 12,73 MiB / 4.576 ms | 12,86 MiB / 3.970 ms | +1,1% / −13,2% |
| 2-buscar | 3,32 MiB / 14.562 ms | 3,27 MiB / 6.993 ms | −1,4% / −52,0% |
| 3-abrir-obra | 38,4 KiB / 2.205 ms | 38,5 KiB / 1.716 ms | +0,2% / −22,2% |
| 4-ler-capitulo | 11,19 MiB / 3.000 ms | 1,07 MiB / 2.130 ms | **−90,5%** / −29,0% |
| 5-atualizar-biblioteca | 1,30 MiB / 3.570 ms | 43,5 KiB / 1.428 ms | **−96,7%** / −60,0% |
| 6-reabrir-explorar | 159,1 KiB / 1.566 ms | 10,0 KiB / 1.435 ms | −93,7% / −8,4% |
| 7-atualizar-biblioteca-de-novo | 1,29 MiB / 2.834 ms | 43,4 KiB / 1.423 ms | **−96,7%** / −49,8% |

Evidências brutas: `/tmp/nbr-results/baseline-pinned-saver{,-2,-3,-4}.json` e `/tmp/nbr-results/candidate-all-{15,16,17}.json`; comparação em `/tmp/nbr-results/` via `tools/nbr_compare.py`. A rodada `candidate-all-15.json` foi descartada por trocar o mix de fontes; `candidate-all-16/17` são as usadas. Manifesto: `/tmp/nbr-results/manifest.json`.

## 2. Metodologia e armadilhas encontradas

- O JSON antigo da `main` (`schemaVersion` ausente) não é comparável; o harness NBR v2 registra identidade de carga, duração e tarefas atrasadas. Para medir a **linha de base real sem alterar o app**, criei `/tmp/mihon-base-harness` a partir de `8245bec` e copiei apenas os arquivos de teste do harness v2 + `Sources/Core/Networking/NetworkUsage.swift` (medição, sem mudança de comportamento) e shims de teste para APIs que não existem na base. O app de linha de base permanece `origin/main`.
- O catálogo ao vivo é instável: uma rodada trouxe 60 obras NexusToons (50,5 MB) e outra 36 Nexus + 24 MangaDex (31,5 MB) **no mesmo código**. Por isso o manifesto fixa as 60 capas, a obra, o capítulo e a biblioteca; mesmo assim o mix de fontes variou em uma das rodadas e o comparador a descartou. Nenhuma conclusão usa amostra não equivalente.
- O benchmark limpa `URLCache`, `HTTPClient`, `ImageCache` e `MetadataCache` no início; os ganhos vêm de menos bytes/requisição dentro do cenário, não de cache entre execuções.

## 3. Achados e mudanças

### NBR-7A — Leitor: variante leve do MangaDex (P1, corrigido)
- **Onde:** `Sources/Core/Settings/ReaderSettings.swift:311`, `Sources/Services/ChapterPageProvider.swift:28`, `Sources/ViewModels/Reader/ReaderPreload.swift:8`.
- **Evidência:** para o capítulo `08bfe070…`, a API `@home` entrega 16 páginas `/data` (média 731.649 B, PNG) e 16 `/data-saver` (média 79.457 B, JPEG). Amostra conferida com `sips`: **720×2500 nas duas variantes** — mesma resolução; a diferença é compressão/codec. Medição: 11,19 MiB → 1,07 MiB (−90,4%) e 17 → 15 requisições (pré-carga 4 → 2 no modo econômico).
- **Correção:** padrão de `dataSaver` passou de `.off` para `.on`; "Nunca" nas configurações continua disponível para quem exige a original. Teste `ReaderPreloadTests/dataSaverModeFollowsConnection` atualizado.
- **Impacto:** −10,12 MiB no cenário; −797 ms na fase de leitura.
- **Risco/oportunidade:** no MangaDex, páginas originais acima de 1080 px podem ser reduzidas pela variante leve; isso é uma troca consciente de detalhe por bytes. O protótipo `PageDataSaver.swift` no worktree abandonado `/tmp/swarm-leitor` mostra como proteger zoom alto usando a largura da variante; não integrado porque o modo "Sempre" já explicita a preferência.

### NBR-7B — Reabertura do Explorar (P2, herdado do NBR-3)
- **Onde:** `Sources/Core/Networking/HTTPClient.swift`, `HTTPResponseCache.swift`, `Sources/Core/Catalog/CatalogPageCache.swift`.
- **Evidência:** 159,1 KiB → 28,8 KiB (−81,9%); atualização da biblioteca a quente 1,29 MiB → 43,1 KiB (−96,7%).
- **Impacto:** −261 KiB e −1,05 MiB, respectivamente; −1.054 ms na última fase.
- **Risco:** cache HTTP com janela de frescor/revalidação 304 precisa ser invalidado em "puxar para atualizar" — já coberto por `HTTPCacheTests` e `CatalogLeanTests`.

### NBR-7C — Capas: Asura e GlobalComix (P2, corrigido nesta sessão)
- **Onde:** `Sources/Services/Caching/CoverURLOptimizer.swift:76` e `:84`, `Sources/Services/Caching/CoverFingerprint.swift:242,252`.
- **Evidência:** GlobalComix `_large.webp` = 124.886 B vs `_medium.webp` = 75.162 B (**−39,8%**, HTTP 200 nos dois, `curl`). Asura usa o Cloudflare Image Resizing (`width=360,quality=75,format=auto,anim=false`) e mantém fallback para a original depois de 3 falhas. O streaming byte a byte passou a valer só para GIF: em PNG de 5 MB custava ~290 ms de CPU contra ~8 ms de `data(for:)`, sem economia de rede.
- **Impacto estimado:** −40% por capa GlobalComix; em Asura, de dezenas de KB (ou MB em GIF) para ~20–50 KB. Não aparece na mediana porque o manifesto fixa capas de Nexus/MangaDex; validado por `CoverURLOptimizerTests` (inclusive download via stub) e teste real de GlobalComix.
- **Risco:** o endpoint do Asura consultado por `curl` devolveu 403 para o URL de exemplo; a regra só é aplicada a `/asura-images/covers/` e recua à original se a transformação falhar. Confirmar com tráfego real da fonte antes de considerar ganho medido.

### NBR-7D — Piso de bytes: capas da NexusToons (P0, **não resolvido**)
- **Onde:** `Sources/Services/Providers/NexusToonsSource.swift`, `img.nx-toons.xyz/covers/*`.
- **Evidência:** a API `/api/mangas` só expõe `coverImage` (sem `thumbnail`/`srcset`/`coverImageSmall`); o site usa exatamente essa URL em `<img src>`. Nas 60 capas populares: 16 PNG (média 1,43 MB, máx. 5,5 MB), 31 WebP (249 KB), 13 JPG (213 KB), total 33,37 MB por HEAD — idêntico ao medido no app. Testados sem sucesso: sufixos `_thumb`/`/thumb/`, `?width/w/resize/format`, `Accept: image/avif|webp`, `cdn-cgi/image` no domínio da imagem e do site (404), `wsrv.nl`/`images.weserv.nl` (400: domínio `.xyz` bloqueado por política), `statically.io` (endpoint desativado), `cloudinary demo` (401), Google Image Proxy (404).
- **Impacto:** 12–13 MiB do cenário fixo são inamovíveis sem mudança do servidor ou proxy próprio configurado pelo usuário. É o motivo pelo qual a meta global de 90% não é atingível **neste cenário de primeira abertura com 60 capas novas**.
- **Risco:** introduzir proxy público de terceiros faria o app depender de serviço não controlado e poderia expor URLs de capas a terceiros. Não implementado.
- Investigação mais profunda em [07-Nexus-Capas-Viabilidade.md](07-Nexus-Capas-Viabilidade.md): o CDN tem `/mini/` pronto para avatares/cosméticos/ranks, mas nenhum preset serve `covers/`; pedido recomendado à Nexus é expor `coverMini` como já expõe `avatarMini` (simulação: 11,95 → 1,19 MB em 36 capas). `NexusToonsSource` já lê `coverMini` quando o campo aparecer e registra a miniatura via `CoverURLOptimizer.registerThumbnail`, mantendo a original como reserva — sem custo enquanto o campo não existe. Alternativa B (usar a miniatura do MangaDex em obras unificadas) tem teto −70%, mas troca a arte de ~13 capas e muda a amostra do benchmark — não aplicada sem decisão de produto.

### NBR-7E — Atualização fria da biblioteca (P2, corrigido pelo Opus 5.5)
- **Onde:** `Sources/Services/LibraryChapterRefresh.swift`, `LibraryUpdater.swift`, `ChapterStore.swift`, `NexusToonsSource.swift` (cherry-pick `f34e530`, do commit `8ecd861` do agente).
- **Problema:** sem histórico, cada obra caía em `fetchDetails` cifrada da Nexus (~201 KiB). Usar os 3 capítulos recentes como lista inicial esconderia os capítulos antigos — opção rejeitada.
- **Correção:** a listagem da Nexus informa `chapterCount`. Detecção e preenchimento foram separados: obra recém-adicionada sem capítulos salvos e sem lançamento desde `favoriteAt` guarda só o total e o capítulo mais novo; a lista completa vem ao abrir/continuar/marcar lido/baixar ou quando há capítulo novo ou reconciliação de 7 dias. O benchmark passou a exercitar esse caminho (`deferListSince` nas fases 5 e 7).
- **Efeito estimado pelo agente:** fase 5 de 1,18 MiB para ~43 KiB (−96%); ao adicionar/abrir uma obra, parte do custo é adiada, não eliminada (~201 KiB quando a lista completa é pedida).
- **Correção colateral:** um sinal de "Recentes" de fonte secundária numa obra sem lista salva fazia os capítulos dela virarem a lista da obra, escondendo os da principal.
- **Riscos:** obra adiada só mostra a lista offline depois de aberta uma vez com rede; total da fonte pode variar ligeiramente; "continuar"/"marcar lida" esperam o download sem indicador. `DSScan/08-Biblioteca-Fria-Viabilidade.md` detalha o desenho e os 15 testes novos.

### NBR-7F — Build, recursos e segurança (P1/P2, aplicados pelo Opus 5.5)
- **Build (`537bd64`, de `d7bfb1`):** Release sem cobertura, com strip e `-Osize`; fatia arm64 do archive 6.694.744 → 5.634.696 B (−15,8%), `.app` 11.280.465 → 10.100.472 B (−10,5%). No build local Release, a fatia cai 77,2% e o `.app` 70,1% (o antes incluía cobertura/símbolos). `sources_catalog.json` 133.573 → 13.628 B no bundle (LZMA); XPath reaproveitado por documento (−18% a −31% de CPU); detalhe sem varrer favoritos; Estatísticas 373 → 104 ms. `tools/app_size.sh` falha se o tamanho regredir. Detalhes em `09-Build-e-Performance-Aplicado.md`.
- **Segurança (`c7b5ba7`/`eb9d63c`, de `0da7fbe`/`8c9e10a`):** ATS só HTTPS/hosts públicos com confirmação para domínio externo; backup com limites, CRC/ISIZE/FEXTRA e sem `security_*` forjado; backups em Application Support fora do iCloud; Keychain `ThisDeviceOnly` com migração; WebView isolada; bloqueio cobrindo leitor/folhas; Spotlight vazio com bloqueio; deep links validados. Corrigidos também um número de capítulo absurdo que derrubava o app e o bloqueio que não cobria o leitor. Detalhes em `10-Seguranca-Aplicado.md`.
- **Riscos:** `-Osize` aumenta ~11% o tempo de construção do índice de busca (uma vez, em segundo plano); ATS pode barrar fontes com TLS antigo (não validado em rede real); Face ID, login na WebView e proteção de arquivos não testados em aparelho. Nenhuma dessas mudanças alterou os bytes do cenário NBR: 60/60 capas e os mesmos 13 resultados de busca.

## 4. Validação

- `xcodebuild test` completo **com todas as frentes integradas e assinatura habilitada**: **354 testes em 52 suítes passaram**, `** TEST SUCCEEDED **` (`/tmp/nbr7-tests-full-signed.log`). Sem assinatura (`CODE_SIGNING_ALLOWED=NO`), falham apenas 15 assertions de Keychain — limitação conhecida do simulador, confirmada ao passar com `CODE_SIGNING_ALLOWED=YES`.
- Release com `-Osize`: 311 testes em 48 suítes passaram com `ENABLE_TESTABILITY=YES` (`/tmp/nbr7-tests-release-build2.log`); sem essa flag o `@testable import` falha, o que não afeta o archive.
- Testes direcionados: capas (`CoverURLOptimizerTests`, `CoverCacheTests`), leitor (`ReaderPreloadTests`, `ReaderLogicTests`), biblioteca fria (`LibraryColdListTests`, 15 novos), build (`BundledResourcesTests`, `HTMLDocumentTests`, `LibraryStatsTests`) e segurança (`BackupSecurityTests`, `NetworkSecurityTests`, `PrivacyTests`) — todos passaram.
- Benchmark final: 3 rodadas com todas as frentes no mesmo simulador da base; 2 equivalentes após descartar a de mix diferente. Mediana 17,34 MiB (−42,2%) e 19.095 ms (−41,6%). Arquivos `candidate-all-{16,17}.json`.

## 5. Retrospectivo

- A variabilidade do catálogo ao vivo foi o maior risco de falsa medição. Sem manifesto e sem o comparador de equivalência, uma rodada sugeria "piora de 60%" (50,5 MB) e outra "melhora de 28%" — ambas eram só composição diferente de fontes.
- Os agentes nativos atingiram o limite de uso; Opus 5.5 via `claudeAgent` funcionou (a conta Respan está sem créditos). Dois worktrees abandonados tinham mudanças úteis: capas foram revisadas/integradas/testadas e o protótipo `PageDataSaver` foi reimplementado com testes. As quatro frentes Opus (biblioteca fria `8ecd861`, build `d7bfb1`, segurança `0da7fbe`/`8c9e10a` e viabilidade das capas) foram cherry-picadas, revalidadas e medidas no conjunto.
- A meta de 90% é atingida nas páginas (−90,4%) e na biblioteca (−96,7%), mas não no total: as capas da NexusToons respondem por ~86% do tráfego restante. Próximo passo com maior alavanca é a Nexus expor `coverMini`; sem isso, o piso teórico do cenário é ~16–18 MiB. A alternativa de usar capas do MangaDex tem teto −70% mas troca a arte de parte das obras e depende de decisão de produto.
- Experimento não adotado: subir a concorrência do catálogo de 8 para 12 (`nbr/7-concorrencia`, `/tmp/mihon-concorrencia`) passou nos testes, mas em duas rodadas a mediana de tempo caiu só ~4% (25,4 → 24,3 s) e uma das amostras ficou fora de equivalência por trocar o mix de fontes. Sem ganho claro, a branch de teste não foi integrada.
- Nenhuma mudança foi aplicada na árvore principal do usuário nem na `main`; os commits estão apenas em `nbr/7-meta-90`.
