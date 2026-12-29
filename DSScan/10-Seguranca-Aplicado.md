# DSScan 10 — Segurança aplicada

Aplicação dos achados de `01-Seguranca.md` sobre `c4658c4`, na branch `nbr/7-opus-seguranca`. Cada achado foi conferido no código desta base antes de mudar: o scan foi feito em outra árvore (`d8b90a6` + mudanças locais), e parte dele já não valia.

## Resumo

| Achado | Situação | O que mudou |
|---|---|---|
| SEC-01 ATS/HTTP | Aplicado | Sem `NSAllowsArbitraryLoads`; HTTP vira HTTPS; host local recusado; redirecionamento não rebaixa |
| SEC-02 Importar backup | Aplicado | Limites, gzip validado, parser sem overflow, lista explícita de preferências, leitura fora da main |
| SEC-03 Keychain | Aplicado | `AfterFirstUnlockThisDeviceOnly`, atualização no lugar, migração |
| SEC-04 Backups em Documentos | Aplicado | `Application Support/Backups`, fora do iCloud, com migração; File Sharing desligado |
| SEC-05 WebView/cookies | Aplicado, com uma parte como proposta | Sessão em memória por abertura; só voltam cookies do site da fonte |
| SEC-06 App Lock/Spotlight | Aplicado | Janela própria acima de tudo; Spotlight vazio com conteúdo escondido |
| SEC-07 OrionCrypto | Não aplicado | Depende do servidor; fora do pedido |
| SEC-08 PrivacyInfo | Já resolvido na base | Arquivo presente e com os motivos certos |
| SEC-09 Deep links | Aplicado | Dois schemes, id validado, espera o desbloqueio |
| SEC-10 Override de domínio | Aplicado | Só HTTPS público; fora do catálogo exige confirmação |
| SEC-11 Sessões HTTP | Já resolvido em parte na base | Downloads já usavam sessão sem `URLCache`; cookies por fonte viram proposta |
| SEC-12 `print`/`try!` | Aplicado | `Logger` com dado privado; sem `try!` no banco |

## O que foi aplicado

### SEC-01 — Transporte
- `Resources/Info.plist`: sai `NSAllowsArbitraryLoads`.
- `Sources/Core/Networking/NetworkSecurity.swift` (novo): `secured(_:)` só devolve URL HTTPS de host público. Cobre loopback, redes privadas, link-local, CGNAT, multicast, IPv6 (inclusive IPv4 embutido e NAT64) e as formas `127.1`, `0x7f000001` e `2130706433`.
- `HTTPClient` passa toda URL por essa regra e lança `HTTPError.insecure` se ela não servir.
- Redirecionamentos: a regra fica no delegate do `NetworkUsageMeter`, por onde passam catálogo, capas, páginas e downloads. **Armadilha:** o delegate da tarefa tem prioridade sobre o da sessão, então implementar o método ali teria desligado em silêncio o `NoRedirects` da conta Nexus. Por isso a categoria `.service` recusa qualquer redirecionamento, e há teste para isso.
- Imagens: `CoverFingerprint.swift` estava fora do escopo, e capas `http://` já salvas na biblioteca seriam recusadas pelo ATS. `InsecureRequestUpgrader` (um `URLProtocol`) entra na `ImageDiskStore.session` ao abrir o app e promove o pedido. A chave do cache em disco não muda.

### SEC-02 — Backup
- `Sources/Services/Gzip.swift` (novo, separado do `BackupManager`): descompressão em fluxo com teto, CRC32 e ISIZE conferidos, FEXTRA corrigido, CRC do cabeçalho conferido, bits reservados e segundo membro recusados.
- Limites: 64 MB de arquivo, 256 MB descomprimido, 20 mil obras, 1 milhão de capítulos. São maiores que os 32/128 MB sugeridos no scan porque as capas personalizadas e bibliotecas grandes do próprio app passariam disso. Se uma exportação passar do limite, ela sai sem as capas em vez de gerar um arquivo que o app não lê.
- Protobuf: um comprimento acima de `Int.max` derrubava o app; agora é erro. As fatias não são mais copiadas.
- Preferências: `BackupPreferences.rules` lista cada chave com tipo e faixa. `security_*`, `incognito_mode`, domínios e estado interno (`library_recent_*`) não saem nem entram.
- Valores restaurados são limitados. **Defeito achado no caminho:** `String(Int(number))` derrubava o app com um número de capítulo enorme, toda vez que a obra aparecesse. Corrigido na restauração e nos três pontos de formatação, porque uma fonte também pode mandar esse número.
- A leitura do arquivo saiu da main.

### SEC-03 — Keychain
`SecItemUpdate` antes de `SecItemAdd`, com o código de erro registrado (nunca a chave nem o valor). Itens antigos trocam de acessibilidade no lugar, na primeira leitura. Ficou `AfterFirstUnlock` e não `WhenUnlocked` porque a sessão pode ser lida quando o iOS acorda o app com a tela bloqueada, e a conta pareceria desconectada.

### SEC-04 — Pasta dos backups
Na abertura, os `.mcbackup` de `Documentos/Backups` vão para `Application Support/Backups` (excluída do backup do iCloud, proteção `completeUntilFirstUserAuthentication`, o mínimo para o backup em segundo plano). Outros arquivos da pasta antiga ficam onde estão. Saem `UIFileSharingEnabled` e `LSSupportsOpeningDocumentsInPlace`: o app não guarda mais nada em Documentos. A tela de backup ganhou **Compartilhar** em cada backup automático, para o arquivo continuar alcançável. Exportações temporárias são apagadas na próxima exportação e na abertura.

### SEC-05 — WebView
Cada abertura usa um `WKWebsiteDataStore` em memória. Na volta, só passam para o app os cookies do site da fonte (e do endereço para onde ele redirecionou sozinho no primeiro carregamento). Só abre HTTPS; HTTP é promovido, e `file:`, `data:`, schemes de apps e rede local são recusados. O endereço real aparece abaixo do título. O armazenamento compartilhado antigo é apagado uma vez.

### SEC-06 — Bloqueio e Spotlight
A cobertura era um `overlay` na tela raiz, **que não cobre o leitor nem as folhas**, apresentados por cima dela. Agora é uma `UIWindow` opaca acima de tudo (`Sources/App/AppLock.swift`), mostrada em `sceneWillResignActive`, antes da foto do seletor. O prazo usa um relógio que não muda com o ajuste de data. Cancelar o Face ID não abre outro pedido sozinho. As outras janelas saem da acessibilidade enquanto ela aparece: na conferência no simulador, o conteúdo coberto ainda estava na árvore que o VoiceOver lê. Com bloqueio ou ocultação ligados, o índice do Spotlight é esvaziado, em fila, para uma indexação em andamento não repor os itens.

### SEC-09 — Links
Os dois schemes são aceitos. O id precisa ter a forma `<fonte>:<endereço>`, até 1.024 bytes, sem caracteres de controle nem `..`, e é decodificado uma vez só (antes eram duas). Com o app bloqueado, o destino espera o desbloqueio.

### SEC-10 — Domínio alternativo
Host do catálogo (ou subdomínio) salva direto. Outro host HTTPS público pede confirmação mostrando o destino em punycode, e `setBaseUrlOverride` só aceita o host confirmado. Overrides antigos em HTTP viram HTTPS; os da rede local são descartados.

### SEC-12 — Registros
O erro do banco traz o caminho do arquivo e agora vai para o `Logger` como `.private`. O `try!` virou `guard` com `fatalError` de mensagem fixa: sem banco nem em memória, nenhuma tela funcionaria. Os demais `try!` são expressões regulares constantes, sem dado do aparelho, e ficaram.

## Propostas (não aplicadas)

1. **Proibir de vez domínios fora do catálogo.** É a leitura mais estrita do pedido, mas acabaria com a fonte personalizável do catálogo (`ky-6351052922295965587`, que só funciona com endereço do usuário) e com a saída para quando um site muda de domínio. Para aplicar, basta recusar `.needsConfirmation`.
2. **Prender a WebView ao domínio da fonte.** Quebraria login por Google/Discord. Com a sessão isolada e os cookies filtrados, sair do domínio não expõe dados de outras fontes.
3. **Cookies por fonte no `HTTPClient`.** Exige passar a fonte por todos os motores. Hoje o `HTTPCookieStorage` já só envia cada cookie ao próprio domínio.
4. **SEC-07, OrionCrypto.** A chave fixa é ofuscação. Trocar por criptografia autenticada exige mudança no servidor.
5. **Notificações com o app bloqueado.** Os avisos de capítulo novo mostram títulos. Esconder muda o produto.
6. **Bloqueio em aparelho sem código.** Sem código no iPhone, a autenticação sempre falha e o app fica trancado. Já era assim; o ideal é não deixar ligar o bloqueio nesse caso.

## Riscos que ficam

- **ATS e TLS antigo.** O catálogo é 100% HTTPS, mas o ATS também exige TLS 1.2 com forward secrecy. Isso não foi conferido nos 434 sites nem nas CDNs de imagem, porque não houve teste de rede ao vivo. Uma fonte que só falhe depois desta mudança deve ser conferida com `nscurl --ats-diagnostics <url>`.
- **DNS.** A regra não resolve nomes: um domínio público que aponte para um IP privado passa, mas ainda precisa de certificado válido.
- **Backups antigos exportados** antes desta versão continuam com `security_*` no arquivo. Na restauração, essas chaves são ignoradas.
- **Espera do WebKit.** Duas rodadas da suíte em partida a frio, com a máquina muito disputada, levaram 105 s e 302 s para gravar o primeiro cookie numa WebView nova. A limpeza do armazenamento antigo foi descartada como causa (~0,4 s com e sem ela, 3 vezes cada, em instalação limpa). A causa exata não foi provada. O carregamento da página não espera mais por essa gravação.
- **`tools/CatalogInventory/build.sh`** já não compilava em `c4658c4` (faltam `HTTPResponseCache`, `CoverURLOptimizer`, `ImageDiskStore`...). Só o arquivo novo desta frente foi incluído na lista; o resto ficou como estava.

## Verificação

Simulador próprio (iPhone 18 Pro, iOS 27.0), `derivedDataPath` próprio, sem benchmark nem rede ao vivo nos testes novos.

| Rodada | Resultado |
|---|---|
| Base `c4658c4` | 281 testes, 44 suítes, todos passam |
| Esta branch | 324 testes, 48 suítes, todos passam |
| Build Release (simulador) | Compila; plist sem `NSAllowsArbitraryLoads` nem File Sharing |

Dois testes antigos mudaram porque a regra mudou: `SourceRouterTests` agora confirma o host fora do catálogo, e `BackupTests` usa uma chave de preferência que existe (`reader_default_mode`; `reader_mode` nunca existiu no app).

Conferido à mão no simulador:
- um `.mcbackup` em Documentos foi para a pasta privada na abertura;
- o cartão no seletor de apps aparece coberto;
- a tela de bloqueio cobre uma folha já aberta, e o conteúdo some da acessibilidade;
- um link `mangacademy://` recebido com o app bloqueado não passa da tela de bloqueio.

Não conferido: aparelho físico, Face ID de verdade, proteção de arquivos com a tela bloqueada (o simulador não aplica), verificação do Cloudflare e login em sites reais.
