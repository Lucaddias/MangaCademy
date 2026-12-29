# 09 — Build e performance: o que foi aplicado

Aplica BYTES-01, 02, 03 e 05 de `03-Bytes.md` e PERF-05 e PERF-11 (em parte) de `02-Performance.md`. Branch `nbr/7-opus-build`, a partir de `c4658c4`. Medido em 2026-12-20 com Xcode 27.2 (27B52). "Antes" é um build limpo do próprio `c4658c4`, por isso os números diferem um pouco dos do scan, que mediu outra árvore.

## Resultado

**Archive de device (arm64, o que vai para o TestFlight)**

| | Antes | Depois | Diferença |
|---|---:|---:|---:|
| Binário | 6.694.744 B | 5.634.696 B | −1.060.048 B (−15,8%) |
| `__text` | 4.861.832 B | 3.838.760 B | −21,0% |
| `.app` | 11.280.465 B | 10.100.472 B | −1.179.993 B (−10,5%) |
| `.app` em zip (`zip -9`, aproxima o download) | 7.161.184 B | 6.911.141 B | −250.043 B (−3,5%) |

O archive já saía sem cobertura e sem símbolos. O ganho nele vem do `-Osize` e do catálogo comprimido. O ganho no download é bem menor que no espaço instalado.

**`xcodebuild build -configuration Release` (simulador, arm64 + x86_64)**

| | Antes | Depois | Diferença |
|---|---:|---:|---:|
| Binário | 48.989.736 B | 11.543.576 B | −76,4% |
| Fatia arm64 | 24.495.656 B | 5.579.800 B | −77,2% |
| `__LINKEDIT` (arm64) | 17.040.936 B | 500.760 B | −97,1% |
| Símbolos (arm64) | 172.667 | 2.461 | |
| Seções de cobertura | 9 | 0 | |
| `.app` | 53.587.012 B | 16.020.907 B | −70,1% |

Esse ganho é só local e de CI: o app distribuído nunca teve essa gordura.

## Build (BYTES-01/02/03)

Mudanças no `project.pbxproj`, só na configuração Release:

- `ENABLE_CODE_COVERAGE = NO` (projeto).
- `DEPLOYMENT_POSTPROCESSING = YES` (só no target do app). Liga o strip também no `build`, como o archive já fazia.
- `SWIFT_OPTIMIZATION_LEVEL = "-Osize"` (projeto).

`STRIP_INSTALLED_PRODUCT`, `STRIP_STYLE = all` e `dwarf-with-dsym` já valiam e não foram repetidos. `CLANG_COVERAGE_MAPPING` e `GCC_OPTIMIZATION_LEVEL = z` ficaram de fora porque o app não tem C/Objective-C.

Depuração e distribuição, verificado:

- Debug não muda.
- O dSYM é gerado antes do strip. Os UUIDs batem com os do binário no archive e no `build`, e o `atos` resolve `HTMLDocument.evaluate` para arquivo e linha.
- Archive com assinatura de desenvolvimento: conclui, e `codesign --verify --strict --deep` aprova.
- Testes em Release (`ENABLE_TESTABILITY=YES`) continuam ligando e rodando.

`tools/app_size.sh <app> [limite]` refaz estas medições. Com o limite da fatia arm64 (sugestão: `7000000`), falha também se sobrar cobertura ou símbolos. O repositório não tem CI, então nada o chama sozinho.

### Custo de CPU do `-Osize`

Código real do app compilado para macOS arm64. Milissegundos de CPU da thread, menor valor de 5 rodadas intercaladas; a máquina estava carregada, então diferenças de poucos por cento são ruído.

| Caso | `-O` antes | `-O` + XPath novo | `-Osize` + XPath novo (aplicado) |
|---|---:|---:|---:|
| Lista MangaThemesia, 40 cards | 3,53 | 2,88 | 2,98 |
| HTML com 300 capítulos | 7,24 | 4,96 | 5,33 |
| Montar o índice de busca (uma vez, em segundo plano) | 220,9 | 213,6 | 237,5 |
| Sugestão "one" | 8,66 | 8,89 | 9,80 |
| Sugestão com erro ("kimetsu no yaiva") | 36,0 | 36,0 | 35,7 |
| Decodificar o catálogo de fontes | 1,52 | 1,51 | 1,55 |

O pior caso foi montar o índice (+11% contra o mesmo código em `-O`). O HTML fica mais rápido que antes mesmo com `-Osize`. Rolagem e abertura em aparelho real não foram medidas.

## Recursos

- **`sources_catalog.json` (BYTES-05): aplicado.** 133.573 → 13.628 B no app. O JSON segue legível no repositório; a fase "Comprimir catálogo de fontes" gera `sources_catalog.json.lzma` com `/usr/bin/compression_tool`. Usa LZMA e não gzip: é menor (13,6 contra 16,0 KB) e o índice de busca já depende do mesmo decodificador. Descomprimir custa ~0,3 ms. Se o arquivo sumisse, o app cairia calado para as fontes nativas embutidas; um teste cobre isso.
- **`search_index.bin` (BYTES-04): não aplicado.** Já é LZMA. Os melhores filtros testados poupam 5.904 B (0,16%); separar em colunas poupa 70 KB (1,9%), mas exige trocar o formato e o leitor.
- **`Assets.car` (BYTES-06): não aplicado.** As duas cópias do ícone são as versões iPhone e iPad, não claro/escuro, e o thinning da App Store entrega só a do aparelho. O `actool` recomprime os pixels em lzfse, então otimizar o PNG sem perda não muda o resultado; com perda mudaria o ícone.

## Performance

**XPath (PERF-05).** `HTMLDocument` passa a manter um contexto e as expressões compiladas por documento, e `first` cria só o primeiro elemento. Ganho de 18% na lista e 31% nos capítulos (em `-O`). O cache fica no documento, não global como o scan sugeria: cobre a repetição por card, não cresce sem limite e não divide expressões entre threads. Um lock mantém seguro consultar o mesmo documento de várias threads. Se uma avaliação falha, o contexto é descartado.

**SwiftData (PERF-11, em parte).** Banco em disco com 500 obras e 20 mil capítulos, simulador, Release, mediana de 7:

- Detalhe da obra: sai a `@Query` que carregava todos os favoritos a cada abertura (~12 ms de CPU). A busca por duplicata lê o banco só ao tocar em adicionar.
- Estatísticas: só materializa capítulos com progresso. 373 → 104 ms de CPU. O cálculo saiu da tela para `LibraryStats`.

## Testes

- Debug: 292 de 292. Release com `-Osize`: 292 de 292. Simulador iOS 27.0, sem paralelismo.
- Novos: `HTMLDocumentTests` (6), `BundledResourcesTests` (2) e `LibraryStatsTests` (3).

## Riscos e o que falta

- Não testado em aparelho real, no iOS 17/18 (não há runtime instalado) nem no Xcode Cloud. Nada foi enviado ao TestFlight; a exportação para a App Store não foi feita.
- A fase de compressão depende de `/usr/bin/compression_tool`, que vem com o macOS. Se faltar, o build falha em vez de gerar um app sem catálogo.
- `WorkDetailViewModel.duplicate(in:)` virou `duplicate(context:)`; outra branch que a use vai conflitar.
- Para voltar ao `-O`, basta a linha `SWIFT_OPTIMIZATION_LEVEL`; o resto é independente.
- Restam de PERF-11: Limpeza, Armazenamento, Categorias e Novidades. Os demais achados de performance não foram tocados, pelo limite de duas mudanças ou por estarem em arquivos reservados.
- `tools/CatalogInventory/build.sh` já não compila em `c4658c4`: a lista de arquivos não inclui `HTTPResponseCache.swift`, entre outros. Não foi alterado.
