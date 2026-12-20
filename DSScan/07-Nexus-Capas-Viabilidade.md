# DSScan 07: dá para reduzir os bytes das capas da NexusToons?

Data: 2026-12-20. Base: `c4658c4` (worktree `/tmp/opus2-nexus`). Pesquisa somente de leitura: nenhum código do app mudou e nenhum benchmark live foi rodado.

## Conclusão

1. **Não há variante menor das capas no servidor da Nexus hoje.** Nenhum endpoint público, parte do bundle, service worker ou regra do CDN testado oferece uma.
2. **A Nexus já tem miniaturas prontas, mas não para capas.** O CDN serve `/mini/<preset>/<pasta>/<arquivo>.webp` para avatares, cosméticos e ranks. É a evidência mais útil para um pedido a eles: estender isso a `covers/` levaria as 36 capas de 11,95 MB para cerca de 1,2 MB (−90%).
3. **Há uma alavanca parcial no app, sem proxy:** quando a obra já está unificada com o MangaDex, mostrar a capa do MangaDex (`.256.jpg`, que o app já usa). Teto na amostra: 11,95 → 3,55 MB (−70%). O ganho real é menor e não foi medido, e a troca muda a arte de parte das capas. É decisão de produto.

## Amostra

As 36 obras mais vistas em `/api/mangas?page=1&limit=36&sortBy=views&sortOrder=desc`, baixadas inteiras com `GET`.

| Formato | Capas | Bytes |
|---|---:|---:|
| PNG | 11 | 6.318.235 |
| WebP | 18 | 4.368.538 |
| JPEG | 7 | 1.263.316 |
| **Total** | **36** | **11.950.089 (11,40 MiB)** |

- As 6 maiores somam 6.612.863 B, 55% do total. A maior é um PNG RGB de 1086×1448 com 1.963.086 B.
- Cabeçalhos iguais nas 36: `server: cloudflare`, `cf-cache-status: HIT`, `cache-control: max-age=604800`, `accept-ranges: bytes`. Nenhuma tem `cf-polished`, ou seja, não há sinal do Cloudflare Polish.

## O que foi investigado

### Bundle JS
Baixados o `index-BvqMxTAq.js` e os 188 chunks listados nele e no `sw.js` (todos 200).

- As capas usam `coverImage` direto em `<img src>`. Não há `srcset`, `thumb` nem parâmetro de tamanho para elas.
- O chunk `ImgLeve-DNJYHy7t.js` tem um componente `({mini, src})` que tenta a versão `mini` e volta para `src` no erro. Só recebe `user.bannerMini` e `user.rank.iconMini`; `avatarMini` e `avatarFrameMini` são usados por outros componentes. **Não existe `coverMini`.**

### Miniaturas `/mini/`
Os campos `*Mini` aparecem nos comentários de uma obra (resposta cifrada, lida com o mesmo algoritmo do `OrionCrypto` do app).

| Caminho em `img.nx-toons.xyz` | Status | Tipo | Bytes |
|---|---:|---|---:|
| `avatars/user_1797_….png` (original) | 200 | image/png | 94.734 |
| `mini/a128/avatars/user_1797_….webp` | 200 | image/webp | 3.372 |
| `cosmetics/b4095d79….webp` (original) | 200 | image/webp | 389.874 |
| `mini/b480/cosmetics/b4095d79….webp` | 200 | image/webp | 292.530 |
| `mini/r48/ranks/9786bc3d….webp` | 200 | image/webp | 1.152 |
| `mini/a256/avatars/user_1797_….webp` (outro tamanho) | 404 | text/html | 27.150 |
| `mini/b480/avatars/user_1797_….webp` (outro preset) | 404 | text/html | 27.150 |
| `mini/b480/banners/93470cb8….webp` | 404 | text/html | 27.150 |
| `mini/{a128,b480,f128,r48}/covers/….webp` | 404 | text/html | 27.150 |
| `mini/{c128…c640, m240…m480, p320, p480, k320, k480, t320, w320…w480, cover, covers}/covers/….webp` | 404 | text/html | 27.150 |

Trocar tamanho ou preset numa imagem que tem miniatura também dá 404. Isso indica arquivos gerados antes, e não redimensionamento sob demanda. Um preset de capas com nome fora da lista não pode ser descartado, mas nenhuma resposta da API o anuncia.

### API

| Endpoint | Status | Resultado |
|---|---:|---|
| `/api/mangas` (por views e por `lastChapterAt`), `/mangas/trending`, `/mangas/weekly`, `/ranking/mangas`, `/manga/{slug}` | 200 | Só `coverImage`; nenhum campo `*Mini` ou `thumb` |
| `/api/manga/{id}/covers` | 200 | `[]` nos 3 ids decifrados (68, 69, 18640). Outros 4 (1, 70, 100, 893) deram o mesmo corpo de 24 B. É galeria de capas, não de tamanhos |
| `/api/img` (citado no `sw.js` com `vip=1`) | 400 | `{"error":"Parametros invalidos"}`, também com `url=`, `u=` e `src=&w=300` |
| `/api/v1/catalogo/obras` | 401 | Exige `client_id`/`client_secret`. A documentação do site mostra um único campo `capa` e proíbe pôr o segredo em apps |
| `/api/v1/conn/manga/by-external-id?source=anilist&id=116353` | 200 | Público. Devolve id, slug e título, sem capa |

### Service worker e Cloudflare
- `sw.js` (Workbox) usa `CacheFirst` para imagens, com 200 entradas e 30 dias. Não reescreve URL.
- Com a capa de 1.963.086 B: `?width=360`, `?w=360&format=webp&quality=75` e `Accept: image/avif,image/webp` devolvem **200 image/png com os mesmos 1.963.086 B**.
- `.webp`, `.jpg`, `_thumb.png` e `/thumb/`: 404 (27.150 B). `cdn-cgi/image` nos dois domínios: 404 (151 B).

### HTTP
- `If-None-Match` devolve **304 com 0 B**. Ajuda na revalidação, não na primeira abertura.
- `Range` devolve 206, mas baixar só o começo não serve: os 11 PNGs não são entrelaçados e só 3 das 36 capas são JPEG progressivo.

## Opções

| Opção | 36 capas | Redução | Situação |
|---|---:|---:|---|
| Hoje | 11.950.089 B | — | — |
| A. Nexus gera miniatura de capa (WebP q75, até 360 px) | 1.185.110 B | −90,1% | Depende deles. Valor simulado recomprimindo as 36 capas localmente |
| B. Capa do MangaDex em obra já unificada | 3.547.003 B (teto) | −70,3% (teto) | Viável no app, com ressalvas |
| C. Capa do AniList | 12 obras: 4.531.412 → 764.859 B | −83,1% nessas 12 | Não recomendada |

### A. Pedir à Nexus (recomendada)
Pedido sugerido: gerar `/mini/c360/covers/<arquivo>.webp` e expor `coverMini` em `/api/mangas`, como já fazem com `avatarMini`. Melhora também o próprio site. No app, bastaria ler o campo e chamar `CoverURLOptimizer.registerThumbnail`, que já mantém a capa original como reserva.

Não vale pôr a regra no app antes de o caminho existir: cada tentativa custaria um 404 de 27 KB.

### B. Preferir a capa do MangaDex
Busquei as 36 obras na API do MangaDex e casei por título normalizado, incluindo alternativos:

- **29 de 36 casaram**: 9.713.797 → 1.310.711 B. As 7 restantes (2.236.292 B) continuam iguais.
- Em 10 das 29, o id do AniList nos dois lados confere; nenhuma diverge. As outras 19 só foram conferidas por título e visualmente.
- Comparando as capas lado a lado, cerca de 16 usam a mesma arte-base e cerca de 13 usam arte diferente. Em muitas, o título em português some.

Hoje `UnifiedWork.merge` (`Sources/Core/Catalog/UnifiedWork.swift:82`) mantém a capa da primeira fonte. A mudança seria preferir, entre as `refs`, uma capa com miniatura conhecida.

Riscos:
- **−70% é teto.** Só vale quando a obra já está unificada antes de a capa ser pedida. Buscar no MangaDex só para isso somaria requisições.
- **Download duplo.** Se a Nexus chega antes, a capa grande já pode ter começado a baixar. A troca não deve afetar capas já exibidas.
- **Hash de capa.** `CatalogFeed.coverJobs` (`Sources/Core/Catalog/CatalogFeed.swift:591`) também baixa capas para decidir fusões; esses bytes podem continuar.
- **Nitidez.** A miniatura tem 256 px de largura, abaixo dos 360 px do `CoverURLOptimizer`. O app já aceita isso para o MangaDex.
- **Fusão errada** passaria a mostrar a capa de outra obra.
- **Benchmark.** Trocar a fonte das capas muda a amostra fixa do NBR. O resultado não pode ser comparado como se fossem as mesmas 60 capas.

### C. AniList
Em 12 das 36 obras, o `bannerImage` traz o id do AniList. O app não usa AniList hoje: seria mais um serviço externo e uma consulta extra, para cobrir um terço da amostra. Dessas 12, só 2 não casaram no MangaDex.

### Descartadas
- **Proxy público de terceiros:** fora do escopo, e expõe a terceiros quais capas são vistas.
- **`/api/img`:** adivinhar os parâmetros seria forçar um endpoint interno, aparentemente ligado a páginas VIP.

## Recomendação

1. Enviar o pedido A à Nexus. É a única opção que chega perto de −90% sem mudar as capas.
2. Só fazer B se a troca de arte for aceitável. Antes, medir quantas obras da Nexus já estão unificadas com o MangaDex quando a capa é pedida.
3. Até lá, manter a conclusão do relatório 06: sem mudança no servidor, as capas da Nexus são o piso de bytes do cenário fixo.

## Comandos principais

```sh
R='Referer: https://nexustoons.com/'; CDN=https://img.nx-toons.xyz
F=covers/5fac8a1a5e185896_1797556643570794304
W='%{http_code} %{content_type} %{size_download}\n'

# amostra
curl -sS --compressed -H "$R" 'https://nexustoons.com/api/mangas?page=1&limit=36&sortBy=views&sortOrder=desc' -o list.json
# bundle e service worker
curl -sS --compressed https://nexustoons.com/sw.js | grep -oE 'assets/[A-Za-z0-9_.-]+\.js' | sort -u
grep -ohE '[A-Za-z]*[a-z]Mini\b' chunks/*.js | sort | uniq -c
# miniatura que existe e a mesma ideia para capas
curl -sS -o /dev/null -w "$W" "$CDN/mini/a128/avatars/user_1797_b5f18de98fd293f6.webp"   # 200 image/webp 3372
curl -sS -o /dev/null -w "$W" "$CDN/mini/b480/$F.webp"                                  # 404 text/html 27150
# transformação e negociação de formato
curl -sS -o /dev/null -w "$W" "$CDN/$F.png?width=360"                                   # 200 image/png 1963086
curl -sS -o /dev/null -w "$W" -H 'Accept: image/avif,image/webp,*/*' "$CDN/$F.png"      # 200 image/png 1963086
curl -sS -o /dev/null -w "$W" "$CDN/cdn-cgi/image/width=360,format=auto/$F.png"         # 404 text/html 151
# simulação da opção A (capas WebP passam antes por dwebp; não amplia as menores que 360 px)
cwebp -quiet -q 75 -resize 360 0 capa.png -o capa.webp
# opção B: busca por título e depois a miniatura
curl -sS --globoff 'https://api.mangadex.org/manga?limit=10&includes[]=cover_art&title=<título>'
curl -sS -o /dev/null -w "$W" 'https://uploads.mangadex.org/covers/<id>/<arquivo>.256.jpg'
```

## Limites

- Uma amostra, um dia, um ponto do Cloudflare (GIG). O catálogo ao vivo muda.
- `wsrv.nl`, `statically.io`, Cloudinary e Google Image Proxy não foram retestados; os resultados vêm do levantamento anterior.
- Rotas que exigem login não foram testadas.
