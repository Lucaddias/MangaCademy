# DSScan — Biblioteca fria: viabilidade e implementação

Data: 2026-12-20. Branch: `nbr/7-opus-biblioteca`, a partir de `c4658c4`. Nada foi mergeado nem enviado para a `main`. O benchmark ao vivo **não** foi rodado: os bytes do app abaixo são estimativas, e estão marcados assim.

## 1. Conclusão

É viável, e está implementado. Detectar capítulo novo e preencher a lista inicial passaram a ser passos separados:

| Passo | Quando | Custo na NexusToons |
|---|---|---|
| **Detectar** | Atualização pedida (puxar, categoria, obra recém-adicionada) de obra sem nenhum capítulo salvo | 1 busca, ~7 KiB |
| **Preencher** | Ao abrir a obra, continuar lendo, marcar como lida, baixar não lidos, sair capítulo novo ou na reconciliação de 7 dias | Detalhes completos, ~201 KiB em média |

Entre os dois passos, a biblioteca mostra o **total declarado pela fonte** (`chapterCount`) e nenhum capítulo é gravado. Uma lista parcial nunca vira a lista inicial.

## 2. O que tornou isso possível

Uma consulta manual a `/api/mangas` (3 obras) mostrou dois fatos que o relatório 06 não tinha:

- Cada item traz `chapterCount`, além dos 3 últimos capítulos. Exemplos: `pico-marcial` 3862, `a-lenda-do-general-estelar` 423, `rei-do-gado` 529.
- A listagem responde `cache-control: no-store`, então o cache HTTP não a guarda. Se os detalhes fizerem o mesmo (não conferido), adicionar uma obra e abri-la em seguida baixava a lista cifrada **duas vezes**.

## 3. Regra para adiar

A lista só é adiada quando **todas** as condições valem. Na dúvida, baixa tudo, como antes.

1. A atualização foi pedida e não veio de "Recentes", de uma nova tentativa ou da reconciliação. "Atualizar dados da obra" está desligado.
2. O banco não tem nenhum registro de capítulo da obra, nem progresso avulso.
3. Não há scans ou fontes escondidas na obra, porque o total não as descontaria.
4. A fonte tem um só idioma, compatível com o da obra, e informa total e data.
5. O envio mais novo é anterior à entrada da obra na biblioteca. Se algo saiu depois, precisa aparecer em Novidades, então a lista inteira é baixada.
6. Nenhuma fonte consultada antes, na mesma obra, já devolveu capítulos.

## 4. Mudanças

- `MangaSource.fetchChapterSummary` / `supportsChapterSummary` (padrão: não suportado), encaminhados pelo `SourceRouter`. Só a NexusToons implementa.
- `LibraryChapterRefresh`: `Request.deferListSince` e a regra acima. Os detalhes passaram a ser compartilhados na rodada **por referência**, e não por referência + idioma.
- `LibraryUpdater`: `chapterListStates` (nenhum registro / só progresso / sincronizada), `fetchScope` e `loadMissingChapterLists`, que preenche sob demanda. O sinal visto ao adiar é guardado, para "Recentes" não disparar a lista completa pelo mesmo capítulo.
- `ChapterStore`: `markListPending` grava só os totais; recalcular contadores não os zera enquanto a lista estiver pendente.
- `LibraryViewModel` / `LibraryView`: continuar lendo, marcar como lida e baixar não lidos esperam a lista. Se ela não vier, um alerta diz quais obras falharam.
- Não há mudança de schema no SwiftData.

### Defeito anterior corrigido
Numa obra **sem lista salva**, um sinal de "Recentes" vindo de uma fonte secundária consultava só essa fonte, e os capítulos dela viravam a lista da obra, escondendo os da principal. Agora a consulta restrita exige lista salva; sem ela, a principal também é consultada. Nesse caso raro, gasta-se mais rede do que antes.

## 5. Custo estimado

| Cenário (6 obras NexusToons, sem histórico) | Antes | Depois |
|---|---:|---:|
| Fase 5, atualizar | 1,18 MiB (medido) | ~43 KiB (**estimado**, ~−96%) |
| Abrir cada obra depois | +~201 KiB/obra | +~201 KiB/obra (igual) |
| Adicionar e abrir 1 obra | ~402 KiB, se os detalhes não forem cacheados | ~208 KiB (**estimado**, ~−48%) |

A estimativa usa como referência os 43,1 KiB medidos na fase 7, que faz a mesma busca por obra.

- **O ganho é adiado, não eliminado:** a obra acaba custando os ~201 KiB quando for aberta, quando sair capítulo novo ou na reconciliação (até 4 obras por rodada, após 7 dias). A economia definitiva é o download repetido e as obras removidas antes disso.
- **A fase 5 do benchmark não vai mudar sozinha:** o `NBRLiveBenchmark` monta o `Request` direto e não passa `deferListSince`. Para medir, é preciso passar esse campo e tratar a contagem de capítulos da fase 5, que passa a zero, no comparador de equivalência.
- **Custo extra:** quando a sondagem não permite adiar, gasta-se uma busca (~7 KiB) além da lista completa.

## 6. Testes

- `Tests/LibraryColdListTests.swift` (15 testes): custo da detecção; cada condição que obriga a lista completa; obra adulta; falha da fonte; total preservado no banco; preenchimento com os 500 capítulos exatos; "continuar" começando do capítulo 1; lançamento posterior avisando só o novo; progresso avulso; sinal de fonte secundária.
- Suíte completa, sem paralelismo: **296 testes em 45 suítes passaram** (antes: 281 em 44).
- Quatro defeitos introduzidos de propósito (ignorar lançamento posterior, adiar com outra fonte já carregada, zerar o total pendente, consultar só a fonte sinalizada sem lista salva) foram todos detectados pelos testes.
- Não verificado: tráfego real e a interface rodando no simulador (alerta e espera ao tocar em "continuar").

## 7. Riscos

- **Sem internet:** uma obra adiada não mostra a lista offline até ser aberta uma vez com rede. Antes, a atualização já a deixava salva.
- **Total aproximado:** `chapterCount` pode contar capítulos repetidos (423 declarados, com o mais novo sendo o 415). O número pode mudar um pouco quando a lista entra.
- **Espera na primeira ação:** "continuar" e "marcar como lida" aguardam o download e hoje não mostram indicador de progresso.
- **Backup:** uma obra adiada vai para o backup sem capítulos. Na restauração, o total volta na próxima atualização.
- **Contrato da API:** se `chapterCount` sumir, o app volta sozinho à lista completa.

## 8. Propostas não aplicadas

- **Usar os 3 recentes como lista inicial:** rejeitado, porque esconde capítulos.
- **Detecção sem rede ao adicionar do catálogo:** a listagem do Explorar já traz `chapterCount` e a data. Levá-los até `LibraryActions.add` zeraria o custo, mas exige mudar `SourceMangaItem` e `UnifiedWork`.
- **Adiar também nas rodadas automáticas** (hoje até 4 obras sem lista por rodada baixam tudo): mantido, porque completa a biblioteca aos poucos e por padrão só roda em Wi-Fi.
- **Comparar `chapterCount` com o total salvo** para achar capítulos antigos inseridos depois: exige guardar o total declarado, já que repetidos criariam diferença permanente e downloads à toa.
- **Outras fontes:** o MangaDex poderia informar o total pelo `total` do feed; não avaliado.
- **Limite mínimo de capítulos para adiar:** em obras curtas a lista é pequena e o ganho é baixo; falta medir a distribuição.
