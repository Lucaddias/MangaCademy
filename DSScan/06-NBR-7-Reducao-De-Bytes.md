# DSScan — NBR-7: redução de bytes e latência no pull das obras

Data: 2026-12-20. Branch: `nbr/7-meta-90` (commits `93839bf` → `0fc5db7` → `8607156`). Nada foi mergeado/pushado na `main`.

## 1. Resultado principal

Cenário NBR com **manifesto fixo** (mesmas 60 capas, mesma obra aberta, mesmo capítulo e mesma biblioteca), `NBR_DATA_SAVER=1`, 3 rodadas de linha de base e 6 do candidato. Todas as combinações comparáveis passaram no teste de equivalência do `tools/nbr_compare.py` (distância 0,38; Jaccard do Explorar 0,88; biblioteca 1,00; L1 de fontes 0,13) — 15 pares estritamente equivalentes.

| Métrica (mediana) | Linha de base `8245bec` | Candidato `8607156` | Delta |
|---|---:|---:|---:|
| Total bruto | 30,02 MiB (31.475.111 B) | 18,52 MiB (19.421.519 B) | **−38,3%** |
| Duração total das 7 fases | 32.706 ms | 25.382 ms | **−22,4%** |
| Requisições | 200 | 189 | −5,5% |
| Taxa média (bytes/s) | 962.809 | 765.242 | −20,5% |
| Categoria `page` | 11,19 MiB | 1,07 MiB | **−90,4%** |
| Categoria `catalog` | 3,84 MiB | 2,33 MiB | −39,4% |
| Categoria `cover` | 14,99 MiB | 15,13 MiB | +0,9% |

Por fase (mediana em fase):

| Fase | Base | Candidato | Delta |
|---|---:|---:|---:|
| 1-explorar | 12,73 MiB / 4.576 ms | 12,91 MiB / 4.431 ms | +1,4% / −3,2% |
| 2-buscar | 3,32 MiB / 14.562 ms | 3,26 MiB / 11.748 ms | −1,8% / −19,3% |
| 3-abrir-obra | 38,4 KiB / 2.205 ms | 38,4 KiB / 2.158 ms | ~0 / −2,1% |
| 4-ler-capitulo | 11,19 MiB / 3.000 ms | 1,07 MiB / 2.203 ms | **−90,4%** / −26,6% |
| 5-atualizar-biblioteca | 1,30 MiB / 3.570 ms | 1,18 MiB / 2.985 ms | −9,0% / −16,4% |
| 6-reabrir-explorar | 159,1 KiB / 1.566 ms | 28,8 KiB / 1.555 ms | −81,9% / −0,7% |
| 7-atualizar-biblioteca-de-novo | 1,29 MiB / 2.834 ms | 43,1 KiB / 1.780 ms | **−96,7%** / −37,2% |

Evidências brutas: `/tmp/nbr-results/baseline-pinned-saver{,-2,-3,-4}.json` e `/tmp/nbr-results/candidate-pinned-saver{,-2,-3,-4,-5,-6}.json`; comparação em `/tmp/nbr-results/` via `tools/nbr_compare.py`. Manifesto: `/tmp/nbr-results/manifest.json`.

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

## 4. Validação

- `xcodebuild test` completo em `/tmp/mihon-nbr7`, `-parallel-testing-enabled NO`: **281 testes em 44 suítes passaram**, `** TEST SUCCEEDED **` (`/tmp/nbr7-tests-full.log`).
- Testes direcionados após integração das capas: `CoverURLOptimizerTests`, `CoverCacheTests`, `ReaderPreloadTests` — todos passaram (`/tmp/nbr7-tests-capas.log`).
- Benchmark final: 6 rodadas do candidato após os dois commits, 15 pares equivalentes contra 3 da base; mediana estável em 18,52 MiB e −38,3%.

## 5. Retrospectivo

- A variabilidade do catálogo ao vivo foi o maior risco de falsa medição. Sem manifesto e sem o comparador de equivalência, uma rodada sugeria "piora de 60%" (50,5 MB) e outra "melhora de 28%" — ambas eram só composição diferente de fontes.
- O swarm não entregou relatórios (os quatro agentes atingiram o limite de uso do provedor), mas dois worktrees tinham alterações úteis não commitadas; foram revisadas, aplicadas e testadas aqui (capas) ou registradas como proposta (`PageDataSaver`).
- A meta de 90% é atingida na categoria de páginas (−90,4%) e na atualização quente (−96,7%), mas não no total: as capas da NexusToons respondem por ~80% do tráfego restante. Próximo passo com maior alavanca seria negociar/implementar uma variante de miniatura no servidor da NexusToons; sem isso, o piso teórico do cenário é ~16–18 MiB.
- Experimento não adotado: subir a concorrência do catálogo de 8 para 12 (`nbr/7-concorrencia`, `/tmp/mihon-concorrencia`) passou nos testes, mas em duas rodadas a mediana de tempo caiu só ~4% (25,4 → 24,3 s) e uma das amostras ficou fora de equivalência por trocar o mix de fontes. Sem ganho claro, a branch de teste não foi integrada.
- Nenhuma mudança foi aplicada na árvore principal do usuário nem na `main`; os commits estão apenas em `nbr/7-meta-90`.
