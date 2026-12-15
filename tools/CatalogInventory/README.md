# CatalogInventory

Inventário das obras visíveis nas fontes do catálogo (`Resources/sources_catalog.json`).
Reaproveita os mesmos motores de fonte do app (`Sources/Services/Providers`) num
executável macOS, então o que ele lê é exatamente o que o app lê.

## Uso

```sh
tools/CatalogInventory/build.sh          # compila em .build/inventory
tools/CatalogInventory/.build/inventory   # coleta (retomável) e monta o JSON final
```

Opções principais:

| opção | padrão | descrição |
| --- | --- | --- |
| `--pages <n>` | `5` | páginas por modo (Populares e Recentes) por fonte. `0` = sem limite, com teto de 200. |
| `--concurrency <n>` | `6` | fontes coletadas em paralelo. |
| `--max-attempts <n>` | `4` | tentativas por fonte. Depois disso ela fica marcada como falha. |
| `--modes popular,latest` | os dois | listas coletadas. |
| `--source <ids>` | todas | só estas fontes (para testar). |
| `--cookie-file <arq>` | — | cookies no formato Netscape (`cookies.txt`) para fontes com Cloudflare/login. |
| `--assemble-only` | — | não acessa a rede; só remonta o JSON final dos checkpoints. |
| `--out <pasta>` | `tools/CatalogInventory/out` | onde ficam os checkpoints e o JSON final. |

Rodar de novo continua de onde parou: cada fonte guarda a próxima página de cada
modo. Aumentar `--pages` numa segunda execução continua a coleta a partir da página
salva. Fontes que falharam são tentadas de novo até `--max-attempts` vezes.

## Saída

- `out/sources/<fonte>.json`: checkpoint de uma fonte (status, tentativas, erro e obras).
- `out/catalog_works.json`: JSON final.

```jsonc
{
  "generatedAt": "2026-12-14T09:00:00Z",
  "settings": { "pages": "10", "modes": "popular,latest" },
  "sources": [
    { "id": "mangadex", "name": "MangaDex", "lang": "all", "engine": "mangadex",
      "status": "ok", "attempts": 1, "works": 167 }
  ],
  "works": [
    {
      "title": "Solo Leveling",
      "altTitles": ["..."],
      "genres": ["Action", "Fantasy"],
      "latestChapter": "Cap. 200",
      "latestChapterNumber": 200,
      "latestChapterAt": "2026-01-02T10:00:00Z",
      "chapterCount": null,
      "cover": "https://...",
      "languages": ["en", "pt-BR", "es"],
      "isAdult": false,
      "sources": [
        { "sourceId": "mangadex", "sourceName": "MangaDex",
          "remoteUrl": "https://...", "title": "...", "language": "en",
          "latestChapter": "Cap. 200" }
      ]
    }
  ]
}
```

`works` já vem unificado: a mesma obra em várias fontes/idiomas aparece uma vez,
com as fontes em `sources` e os idiomas em `languages` (a chave é o título
normalizado, a mesma regra do `TitleKey` do app). `chapterCount` só é preenchido
quando a fonte informa; `latestChapterNumber` é extraído do nome do último capítulo.
