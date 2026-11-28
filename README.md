# Reels Cut (Cortador Reels) — fatias 1 e 1.1

App nativo para macOS 14+ (Apple Silicon) que corta um vídeo MP4/MOV em clipes
verticais 4K (2160 × 3840) prontos para o Instagram Reels. Tudo roda localmente:
sem rede, sem conta, sem servidor. Especificação: `IDEIA.md` v8.

> O projeto foi criado originalmente sem toolchain Swift no Windows. A compilação
> local e os testes rápidos são executados no Mac; eventuais limitações ou
> incertezas remanescentes estão marcadas no código e documentadas abaixo.

**Fatia 1** = entrada e validação (6.1), modo automático (6.2), corte central,
corte à esquerda, fundo desfocado e composição com webcam quadrada/circular,
reposicionável, redimensionável e com borda opcional (6.3), pipelines de vídeo e áudio (5.1, 5.2), processamento (6.4), saída (6.5)
e preferências (6.6). Critérios 1–9 e 11–26.

**Fatia 1.1** = robustez para arquivos grandes e resoluções variadas (6.7):
720p a 8K, retrato, quadrado, dimensões ímpares, PAR não quadrado, HEVC 10 bits,
23,976 a 120 fps e VFR; memória constante; paralelismo adaptativo; sem App Nap
nem repouso durante a fila; espaço rechecado antes de cada clipe; disco
desconectado sem travar; tempo restante estimado; executável `.app`/`.dmg`
local. Critérios 27–37 e observações N1–N3 da Qualidade.

A seleção manual é uma alternativa às sugestões: o usuário reproduz ou avança a
prévia, marca o início e o fim de cada corte e adiciona quantos cortes quiser.
Nesse modo, somente os cortes escolhidos manualmente são exportados. A análise
completa de fala é opcional e roda localmente. A janela se adapta a larguras
menores e permite rolagem vertical. A prévia do primeiro quadro é usada para
posicionar e dimensionar o recorte da webcam.

## Melhores trechos

Em **Sugestões por fala**, o app pode analisar a fala em português no próprio
Mac e sugerir trechos com atividade de fala. Como a transcrição completa pode
demorar em vídeos longos, ela é opcional: o usuário pode ajustar e exportar
trechos manualmente sem aguardar. A sugestão é baseada em densidade, confiança e
pausas da fala; não é uma interpretação semântica do conteúdo. A análise não
envia o vídeo à rede.

Legendas automáticas estão planejadas para a versão 2. O usuário define quantos
Reels quer criar e a duração de cada um em segundos ou minutos. O app verifica a
duração total solicitada contra a duração do vídeo e bloqueia a exportação quando
não couber. A análise de fala solicita a permissão de reconhecimento do macOS e
requer suporte de reconhecimento local em português neste Mac.

## Requisitos no Mac

- macOS 14 (Sonoma) ou superior, Apple Silicon
- Xcode 15 ou superior (inclui o Swift 5.9+). As Command Line Tools sozinhas
  não bastam para o app; se preciso: `sudo xcode-select -s /Applications/Xcode.app/Contents/Developer`
- Homebrew, para instalar o XcodeGen: `brew install xcodegen`
- Espaço livre em `$TMPDIR` para os testes (centenas de MB; o de estresse ~1 GB)

## Executável (.app e .dmg)

```bash
cd CortadorReels
bash scripts/build-app.sh             # dist/Reels Cut.app
bash scripts/build-app.sh --dmg       # dist/Reels Cut.app + dist/Reels Cut.dmg
open "dist/Reels Cut.app"
```

O script (`set -euo pipefail`):

1. verifica macOS, Xcode 15+ e XcodeGen (sem XcodeGen, termina com erro e
   instrui `brew install xcodegen`);
2. roda `xcodegen generate`;
3. compila em Release com `-derivedDataPath ./build`;
4. copia `CortadorReels.app` para `./dist`;
5. assina ad hoc: `codesign --force --deep -s - --entitlements App/CortadorReels.entitlements`;
6. verifica com `codesign --verify --deep --strict` e confere que os
   entitlements assinados são exatamente as 3 chaves de 6.5 (critério 37);
7. com `--dmg`, gera `dist/CortadorReels.dmg` com `hdiutil create` (com atalho
   para /Applications) e o verifica com `hdiutil verify`.

A assinatura é **ad hoc** (`-`): nenhum time, certificado ou Apple ID é usado
ou versionado. O app roda no Mac em que foi gerado; em outro Mac, o Gatekeeper
pode bloquear (não há notarização — fora de escopo, seção 7 da especificação).
`build/` e `dist/` estão no `.gitignore`.

## Makefile

| Alvo | O que faz |
|---|---|
| `make build` | `xcodegen generate` + build Debug do app em `./build` |
| `make test` | `scripts/test-all.sh`: rápidos e depois com mídia |
| `make test-fast` | só os testes rápidos, sem mídia |
| `make app` | `scripts/build-app.sh` |
| `make dmg` | `scripts/build-app.sh --dmg` |
| `make clean` | apaga `build/`, `dist/`, o `.xcodeproj` gerado e `CortadorReelsCore/.build` |

Os scripts são chamados com `bash`, sem depender do bit de execução (que se
perde quando os arquivos vêm do Windows/OneDrive).

## Build e testes manuais

```bash
# 1. Gerar o projeto Xcode (o .xcodeproj não é versionado)
cd CortadorReels
xcodegen generate

# 2. Abrir e compilar no Xcode 15+ (esquema CortadorReels, Product > Run)
open CortadorReels.xcodeproj
#    ou pela linha de comando:
xcodebuild -project CortadorReels.xcodeproj -scheme CortadorReels -configuration Debug build

# 3. Testes do pacote (XCTest) — o pacote fica em CortadorReelsCore/
cd CortadorReelsCore
swift build
swift test

#    Só os testes rápidos, sem mídia:
swift test --filter 'PureLogicTests|RobustnessTests'

# 4. Desempenho da seção 9 (separado; pulado sem a variável)
CORTADOR_PERF=1 swift test -c release --filter PerformanceTests

# 5. Estresse de memória, critério 28 (opcional; 30 min de vídeo sintético)
CORTADOR_STRESS=1 swift test -c release --filter StressTests

#    Tudo em etapas:
bash scripts/test-all.sh [--fast] [--perf] [--stress]    # a partir da raiz
```

Se o Xcode pedir um time, escolha "None" / "Sign to Run Locally".

### Duração e espaço dos testes

Os testes geram vídeos sintéticos em `$TMPDIR/CortadorReelsTests/<UUID>` e os
apagam ao terminar. Os de segmentação (5 e 6 min de 1080p), o de alta entropia e
o de resoluções (4K) podem levar alguns minutos e ocupar centenas de MB. O de
estresse (opcional) gera ~30 min de 720p. Nenhum vídeo real é usado nem deve
ser adicionado ao repositório.

### Mapa de testes da fatia 1.1

| Critério | Teste |
|---|---|
| 15 (N2, pelo view model) | `InputValidationTests.testCriterio15_…` (`assertViewModelRejects`) |
| 3 (N3, empates) | `OutputProfileTests.testCriterio3_…` (`acceptableSourceIndices`) |
| 27 | `ResolutionTests` (4K, retrato, quadrado, 1281 × 721, PAR 4:3, 120 fps, HEVC 10 bits com `XCTSkip` se não houver encoder) |
| 28 | `StressTests` (`CORTADOR_STRESS=1`) |
| 29–33, 35, 36 | `RobustnessTests` (sem mídia) |
| 32 (acesso durante a fila, pelo view model) | `ViewModelAccessTests` (vídeo sintético de 3 s) |
| 34 | `InputValidationTests.testCriterio34_…` |
| 37 | `scripts/build-app.sh` (código de saída 0) |

## Estrutura

```
project.yml              Spec do XcodeGen (app macOS 14+, depende do pacote em CortadorReelsCore/)
Makefile                 build, test, test-fast, app, dmg, clean
scripts/
  build-app.sh           .app Release assinado ad hoc em ./dist (+ .dmg com --dmg)
  test-all.sh            testes rápidos → mídia → desempenho/estresse opcionais
App/                     @main, bootstrap, pontes AppKit (NSOpenPanel, Finder), Info.plist, entitlements
Views/                   SwiftUI: arrastar/escolher, configuração, progresso (com tempo restante)
CortadorReelsCore/       Pacote SwiftPM local
  Package.swift          Bibliotecas CortadorReelsCore (Core/) e CortadorReelsViewModels (ViewModels/)
  ViewModels/            ExportViewModel (sem AppKit), testável pelo XCTest
  Core/
    ExportProfile.swift        todos os parâmetros do Reels (seção 5) e de robustez (6.7)
    Segmenter.swift            trechos no grid de quadros (6.2) — lógica pura
    Reframer.swift             geometria (6.3), orientação e PAR — lógica pura
    ReframerRendering.swift    parte Core Image do reenquadramento (fundo na escala da saída)
    OrientationPolicy.swift    quem aplica o preferredTransform (a confirmar: critério 14)
    ToneMappingPolicy.swift    tone mapping padrão ou explícito (a confirmar: critérios 19/19b)
    InputValidator.swift       regras e InputError (6.1, inclusive resolucaoNaoSuportada)
    AssetInspector.swift       extração de metadados com AVFoundation
    OutputNaming.swift         nomes, sufixos, parciais e estimativa de espaço — lógica pura
    Robustness.swift           paralelismo adaptativo, tempo restante, clipe completo, disco cheio — lógica pura
    SystemAbstractions.swift   renamex_np, volumes, atividade, estado térmico, acessibilidade (injetáveis)
    Preferences.swift          UserDefaults (6.6), suíte injetável
    DestinationAccess.swift    security-scoped bookmark da pasta e acesso à origem durante a fila
    PartialRegistry.swift      parciais órfãos (registro, abertura, varredura)
    ClipExporting.swift        protocolo do exportador
    ExportQueue.swift          actor: paralelismo adaptativo, estados, parciais, finalização exclusiva
    ClipExporter.swift         exportador real (AVAssetReader/Writer + AVVideoComposition)
    AudioPipeline.swift        áudio 48 kHz estéreo, silêncio, preenchimento e corte
  CortadorReelsTests/
    Fixtures/                  geradores sintéticos (marcadores, contador, PAR, HDR/HEVC 10 bits, áudio, rejeição)
    Support/                   dublês (fila, view model, acessibilidade, térmico, atividade), sondas, SHA-256
```

## Pontos a confirmar no Mac

1. **OrientationPolicy** (`CortadorReelsCore/Core/OrientationPolicy.swift`).
   Padrão inicial: `.composicaoJaAplica`. Rode
   `swift test --filter ReframingTests/testCaracterizacaoOrientacaoDoSourceImage`.
   Se falhar, a mensagem indica o valor certo: troque `current`.
2. **ToneMappingPolicy** (`CortadorReelsCore/Core/ToneMappingPolicy.swift`).
   Padrão: `.padraoDaComposicao`. Se `testCriterio19_escadaHLGComprimeRealces`
   falhar por realces recortados, troque para `.explicito`. Se o 19b falhar, a
   conversão de gamut da composição não está ocorrendo; investigue as chaves de cor.
3. **APIs escritas sem compilador** (marcadas `INCERTEZA`):
   - `AVMutableVideoComposition.videoComposition(with:applyingCIFiltersWithHandler:)` (variante async);
   - `renamex_np(src, dst, UInt32(RENAME_EXCL))` via `import Darwin`;
   - `CIColorKernel(source:)` (obsoleto, gera aviso; só no ramo `.explicito`);
   - inicialização do `@StateObject` com `@MainActor` no `App`;
   - carimbo dos quadros (`ClipExporter.swift`, `VideoFrameFeeder`): o PTS
     gravado é o da composição menos o início da janela; confirmar a grade de
     tempos da composição quando `timeRange.start` não é múltiplo de 1/30 s;
   - `cancelWriting` chamado fora da fila do input (`WriteControl`), para não
     esperar o próprio bloco de `requestMediaDataWhenReady`;
   - formato do magic cookie AAC (conteúdo do `esds`, átomo `esds` completo ou
     AudioSpecificConfig cru) no teste do critério 1;
   - **fatia 1.1**: conformidade retroativa `extension AVAssetReaderOutput: VideoSampleSource {}`
     e `extension AVAssetWriterInputPixelBufferAdaptor: PixelBufferSink {}`
     (assinaturas `copyNextSampleBuffer()` e `append(_:withPresentationTime:)`);
   - **fatia 1.1**: código de `AVError.diskFull` (-11807) em `IOErrorClassifier`;
   - **fatia 1.1**: `CIContextOption.cacheIntermediates` com `false` em `CIContextBox.shared`
     (injetado em `ClipExporter.renderContext` e usado por todas as composições).

   No teste do critério 1, chroma_format_idc e bit depth são lidos do SPS
   (exp-Golomb); a extensão High do `avcC` é só fallback.
4. **Fixtures da fatia 1.1** (pré-condições verificadas pelos próprios testes):
   - 1281 × 721 em H.264: se o encoder recusar dimensões ímpares, o
     `testCriterio27_resolucoesVariadasNosDoisModos` falha na geração do fixture
     (não é pulado); se o encoder aceitar mas arredondar a dimensão, o caso
     falha com "FIXTURE inválido" (exibição lida × esperada) e as asserções de
     clipe desse caso não são executadas. Em qualquer dos dois casos, gere o
     fixture ímpar de outra forma (ex.: dimensão de exibição por clean
     aperture/`tkhd`, registrando a mudança no critério 27 do IDEIA.md) antes
     de avaliar o critério;
   - PAR 4:3 via `AVVideoPixelAspectRatioKey`: o teste confere o `pasp` lido
     pelo `AssetInspector` antes de avaliar o critério;
   - HEVC Main10 SDR: se o encoder não aceitar a configuração, o caso vira `XCTSkip`.
5. **Estresse de memória** (critério 28): os limites (pico ≤ base + 1 GB;
   crescimento ≤ 100 MB entre o início e o fim) são verificáveis só no Mac;
   se o pico da primeira fase incluir o aquecimento do Metal, isso já está
   na linha de base de comparação ("início").
6. **`xcodebuild -destination "generic/platform=macOS"`** no script: gera o app
   para "Any Mac". Se o Xcode instalado reclamar do destino, remova a opção.

## Decisões de implementação

- **Pacote numa subpasta (fatia 1.1)**: `Package.swift`, `Core/`,
  `CortadorReelsTests/` e `ViewModels/` foram movidos para
  `CortadorReelsCore/`, e o `project.yml` passou a usar `path: CortadorReelsCore`.
  Motivos: (1) um `Package.swift` na mesma pasta do `.xcodeproj` faz o Xcode e o
  `xed .` tratarem a raiz como pacote e o próprio projeto como conteúdo do pacote,
  o que é a fonte mais comum de "package already opened"/"cannot be accessed";
  (2) o `swift build` da raiz deixava `.build/` ao lado do projeto; (3) a N2
  exige que o `ExportViewModel` esteja num alvo SwiftPM testável, e alvos SwiftPM
  só podem apontar para pastas dentro da raiz do pacote. O design não muda.
- **ExportViewModel no pacote (N2)**: alvo `CortadorReelsViewModels`, sem
  AppKit. Os protocolos `FinderOpening` e `VideoFilePicking` ficaram públicos;
  as implementações AppKit continuam em `App/AppKitBridges.swift`.
- **Sem ícone**: um `AppIcon` exige binários (PNG) e um asset catalog. Não há
  referência a `ASSETCATALOG_COMPILER_APPICON_NAME` no `project.yml`, para não
  arriscar quebrar o build; o app usa o ícone genérico.
- **Esquema compartilhado explícito** (`schemes:` no `project.yml`), para que
  `xcodebuild -scheme CortadorReels` funcione num projeto recém-gerado.
- **Clipe completo (N1)**: antes de `finishWriting`, `ClipCompletion.verify`
  exige `written == frameCount` e o áudio completo (`frameCount × 1600`
  amostras); senão `clipeIncompleto`, `cancelWriting` e a `ExportQueue` apaga o
  parcial. O `VideoFrameFeeder` não pede quadros depois do limite e, com as
  duas bombas terminadas, o `WriteControl.finishReading()` chama
  `cancelReading` uma única vez — e nenhuma parada chama `cancelReading` antes
  de `startReading` (`markReadingStarted`).
- **Memória constante (6.7)**: `autoreleasepool` em cada iteração das bombas de
  vídeo e áudio (e na cópia de cada buffer de áudio de origem); `CIContextBox.shared`
  único, com `cacheIntermediates = false`; o fundo desfocado é calculado direto
  em 540 × 960 (`blurredBackground`), amostrando a origem já na escala reduzida.
- **Paralelismo adaptativo (6.7)**: `ConcurrencyPolicy.maxConcurrentClips`
  (pura). A fila a reavalia antes de iniciar cada clipe, com a área codificada
  da origem (`ExportRequest.sourcePixelArea`) e o `thermalState` injetável.
- **Recheck de espaço (6.7)**: antes de cada clipe, compara o espaço livre à
  estimativa do clipe somada ao restante dos clipes em andamento. Disco cheio
  na gravação (`IOErrorClassifier.isOutOfSpace`) também vira `espacoInsuficiente`.
- **Origem/destino indisponíveis (6.7)**: verificados antes de cada clipe e ao
  classificar qualquer erro de clipe (`ResourceAvailability`, injetável), o que
  dá `origemIndisponivel`/`destinoIndisponivel` em vez de um código genérico.
- **Acesso durante toda a fila**: `DestinationAccess.withExportAccess(folder:source:)`
  abre o escopo da pasta (obrigatório) e do arquivo de origem (se for um URL com
  escopo) uma vez antes da fila e fecha ao fim, inclusive em erro/cancelamento.
- **Tempo restante**: `RemainingTimeEstimator` (média móvel de 20 s, mínimo de
  2 s de amostras), alimentado pelo view model a cada snapshot com o trabalho em
  quadros (`QueueSnapshot.doneFrames`/`remainingFrames`).
- **Reenquadramento (6.3)**: o render usa os retângulos ARREDONDADOS PARA PAR
  da geometria (`keptSourceRect` no corte central, `foregroundRect` no
  primeiro plano do fundo desfocado), não a escala exata. A diferença entre as
  escalas horizontal e vertical é só o arredondamento da dimensão fracionária
  (< 1 px na dimensão inteira; ex.: 607,5 → 608). O fundo desfocado usa a
  escala exata (é recortado e desfocado; não tem borda visível).
- **Tentar de novo (6.4/6.5)**: é tratado como início de exportação — checa o
  espaço do clipe reenviado (se insuficiente, ele continua `falhou` e o app
  mostra necessário/disponível) e varre os parciais órfãos da pasta.
- **Volume do parcial (6.4)**: o registro sempre grava o volume. Se o sistema
  não o determinar, usa o deduzido do caminho (`/Volumes/<nome>` ou `/`).
- **Parada da gravação**: no cancelamento ou no primeiro erro de uma das
  bombas (vídeo/áudio), o `WriteControl` cancela leitura e gravação uma única
  vez e retoma as duas continuações, para que nenhuma fique pendurada.

## Homologação manual (10.8, uma vez por versão)

`swift test` roda sem sandbox: o security-scoped bookmark real só é exercitado aqui.

- [ ] Exportar para a pasta do vídeo original (via painel) e para um disco externo
- [ ] Reabrir o app e exportar de novo sem novo pedido de pasta
- [ ] Usar "Alterar pasta…"
- [ ] Desconectar o disco e confirmar que o app pede a pasta de novo
- [ ] Publicar um clipe de cada modo no Instagram Reels, sem aviso de formato
- [ ] Exportar um vídeo HDR de iPhone: sem realces estourados nem cores lavadas
- [ ] Fatia 1.1: exportar um vídeo real > 4 GB a partir de um disco externo
- [ ] Fatia 1.1: desconectar o disco de origem no meio; clipes restantes em `falhou`
      com "O vídeo de origem ficou indisponível…", sem travar
- [ ] Fatia 1.1: exportar um 4K HEVC 10 bits de iPhone e um vídeo retrato
- [ ] Fatia 1.1: abrir `dist/CortadorReels.app` fora do Xcode e exportar um vídeo

## Privacidade

- Entitlements: só `app-sandbox`, `files.user-selected.read-write` e
  `files.bookmarks.app-scope`. Nenhum entitlement de rede (o `build-app.sh`
  recusa o app se houver qualquer outra chave).
- Logs (`os.Logger`) só registram estados e códigos de erro: nunca caminhos,
  nomes de arquivo ou conteúdo. As mensagens novas (6.7) também não citam caminhos.
- O vídeo original nunca é modificado nem apagado (critério 26).
