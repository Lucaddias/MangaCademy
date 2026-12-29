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
- Testes: 386 em 56 suítes passaram com assinatura após o carregamento por idioma (`5381053`).

## Um idioma por vez (commit `5381053`)
- O detalhe consulta só a fonte principal do idioma inicial. Os outros idiomas aparecem como abas com a estimativa do grafo (chip apagado) e vão à rede ao tocar. Se o idioma inicial esgotar as fontes, o próximo entra sozinho.
- Overgeared: 1 consulta ao abrir (antes 35 + busca no MangaDex), +1 por aba tocada.

## Verificado no simulador (iPhone 18 Pro, iOS 27)
- Busca "Overgeared": um cartão com 31 fontes e 16 idiomas (antes ~10 cartões). O segundo cartão "Overgeared" EN que sobra é **outra obra**: a versão original de 2016 (arte de Yun Jun), "rebooted under the same name" pelo Team Argo. Separação correta. Ela aparece com 0 capítulos porque a única fonte (Zinmanga.net) responde 404.
- Detalhe: "32 fontes"; Português (Brasil) 354 pela NexusToons · 2 reservas; abas Árabe 352/Inglês 352 só com estimativa; tocar Inglês carrega Asura Scans · 354 capítulos · 10 reservas.

## Revisão independente (swarm)
Revisor (senior-code-reviewer) aprovou: sem corrida entre `load()`/`loadLanguage()`, sem perda de progresso/histórico/downloads. Cinco achados menores corrigidos: não gravar a raiz "pt" de aba pendente em `preferredLanguage`; escolha determinística entre "pt-BR"/"pt-PT"; capa escolhida não reverte ao carregar outro idioma; consultas em voo voltam à fila se a carga for cancelada; fontes sem idioma conhecido ("all") carregam junto com o idioma inicial. Suíte final: 388 testes em 56 suítes com assinatura.

## Para todas as obras (2026-12-20, noite)
Nada é específico do Overgeared: vale para as 45.389 obras do grafo (224.621 de 289.046 referências do inventário, 78%) e, sem o grafo, para qualquer obra unificada pela busca.
- **Busca (`27477cb`):** item que o grafo liga a uma obra já verificada de outra fonte entra direto, sem abrir a página da obra nem baixar a capa (`CatalogFeed.graphShortcuts`).
- **Obras fora do grafo (`9e2b484`):** cada referência guarda o último capítulo da listagem (`WorkSourceRef.latestChapter`, opcional e compatível com JSON salvo); a ordem por idioma usa esse número quando o grafo não sabe.
- **Fonte fraca (`2a1a1f2`):** fonte que entrega menos da metade do estimado no idioma não encerra o idioma; a próxima reserva também é consultada e os capítulos se juntam (dedupe fica com a fonte mais completa). Sem contagem, a fonte dedicada ao idioma vem antes da multi-idioma no detalhe.
- **Simulador:** "Solo Leveling" = 1 cartão (33 fontes, 33 idiomas); spin-offs separados; "Ascendência" e "Ragnarok" unidos. Em pt-BR a Manga Ball (200) deu 403 no simulador e a NexusToons não tem capítulos dessa obra, então fica o MangaDex (4) — melhor disponível.
- Testes: 394 em 56 suítes com assinatura.

## Próximos passos
- Busca: pular enriquecimento/fontes já cobertas pelo grafo (medir antes).
- Validar a UI no aparelho; a lista "Fontes desta obra" pode ficar longa (35 no Overgeared).
