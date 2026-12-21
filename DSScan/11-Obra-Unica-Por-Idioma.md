# 11 — Obra única por idioma (grafo do inventário)

Branch `feat/obra-unica-por-idioma` (base `nbr/7-meta-90`), sem push e sem merge na `main`.

## O que mudou
- **Grafo obra→fontes** (`Resources/work_graph.bin`, 1,83 MB, gerado por `tools/WorkGraph/build_work_graph.py` a partir de `catalog_works.json`): 45.389 obras com 2+ fontes, 224.621 referências, idioma e último capítulo por referência. Leitor `WorkGraph.swift` (busca binária por hash, ~13 MB na memória, carrega em ~2 s em segundo plano na abertura do app).
- **Busca/Explorar: um cartão por obra.** Causa dos ~10 cartões "Overgeared": `WorkMerger` guardava um grupo por título; quando a guarda de identidade recusava esse grupo, toda fonte seguinte virava cartão próprio. Agora há vários candidatos por título, a chave do grafo (`gw:<n>`) também funde, e a guarda só recusa quando duas identidades têm progresso próprio (com uma só, ela vira o id da obra e o progresso continua).
- **Detalhe: fonte principal por idioma + fallback.** As referências são completadas pelo grafo; em cada idioma só a fonte com mais capítulos é consultada; se falhar, for bloqueada ou vier vazia, entra a próxima do mesmo idioma. Sem busca extra no MangaDex quando a obra está no grafo. Cabeçalho mostra "Fonte · N reservas".
- **Biblioteca:** atualização ordena pela contagem do grafo (fallback e biblioteca fria inalterados).

## Números
- Overgeared: inglês passa de MangaDex (1 cap.) para Asura Scans (352). Consultas no detalhe: 35 refs conhecidas → 12 (uma por idioma) + reservas só quando necessário.
- Grafo inteiro: 224.621 → 117.729 consultas se todos os idiomas fossem abertos (−47,6%); obras com 10+ fontes: 67.604 → 30.710.
- Testes: 384 em 56 suítes passaram com assinatura.

## Próximos passos
- Carregar só o idioma selecionado e os outros ao tocar na aba (estimativa do grafo já existe em `languageStatus`).
- Busca: pular enriquecimento/fontes já cobertas pelo grafo (medir antes).
- Validar a UI no aparelho; a lista "Fontes desta obra" pode ficar longa (35 no Overgeared).
