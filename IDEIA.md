# Cortador Reels — Ideia de Projeto

> Versão 8 — app nativo para macOS, de uso pessoal. Acrescenta a fatia 1.1 (robustez para arquivos grandes e resoluções variadas, executável local) e resolve as observações N1–N3 da revisão de Qualidade da fatia 1 (rodada 2). A v7 incorporou os apontamentos da revisão da v6.

## 1. Problema

Gravo vídeos em formatos variados (geralmente horizontais) e longos, mas o Instagram Reels exige formato vertical (9:16) e duração curta. Fazer esses cortes num editor de vídeo é lento e repetitivo.

## 2. Objetivo

App nativo para Mac em que eu escolho um vídeo MP4 ou MOV e recebo, numa pasta à minha escolha, um ou mais clipes prontos para publicar no Instagram Reels, sem abrir editor de vídeo.

## 3. Contexto de uso

- Uso exclusivamente pessoal, num único Mac.
- Tudo roda localmente: nenhum arquivo sai do computador, sem servidor, sem conta, sem internet.
- Não será distribuído na App Store; o build é feito localmente no Xcode.

## 4. Plataforma e tecnologia

| Item | Escolha |
|---|---|
| Sistema | macOS 14 (Sonoma) ou superior, Apple Silicon |
| Linguagem / UI | Swift 5.9+ e SwiftUI |
| Vídeo | AVFoundation (`AVAssetReader` / `AVAssetWriter` / `AVVideoComposition`) |
| Efeitos de imagem | Core Image |
| Testes | XCTest |
| Dependências externas | nenhuma |

## 5. Perfil de exportação (Instagram Reels)

Todos os parâmetros ficam numa única estrutura (`ExportProfile`).

| Parâmetro | Valor |
|---|---|
| Contêiner | MP4, `shouldOptimizeForNetworkUse = true` (átomo `moov` antes de `mdat`) |
| Resolução | 2160 × 3840 px (4K vertical), pixels quadrados (sem `pasp` ou `pasp` 1:1) |
| Vídeo | H.264 perfil High (`AVVideoProfileLevelH264HighAutoLevel`), 8 bits 4:2:0 |
| Cor | SDR BT.709: primárias, transferência e matriz ITU-R 709 |
| Taxa de quadros | 30 fps constante |
| Intervalo entre quadros-chave | máximo 60 quadros (`AVVideoMaxKeyFrameIntervalKey = 60`) |
| Taxa de bits de vídeo | alvo médio 40 Mbps (`AVVideoAverageBitRateKey`); para estimativa de espaço, reservar até 80 Mbps em conteúdo de alta complexidade |
| Áudio | AAC-LC, 48 kHz, estéreo, 128 kbps |
| Duração por clipe | padrão 60 s; mínimo 3 s; máximo 180 s (limite do Reels verificado em 2025-01 — revisar periodicamente) |

### 5.1 Pipeline de vídeo

1. **Composição**: `AVMutableVideoComposition` criada com `AVMutableVideoComposition.videoComposition(with:applyingCIFiltersWithHandler:)` (variante assíncrona), com:
   - `renderSize = 2160 × 3840`;
   - `frameDuration = 1/30 s` e `sourceTrackIDForFrameTiming` no padrão. Isso faz o `AVAssetReaderVideoCompositionOutput` entregar exatamente um quadro a cada 1/30 s, convertendo taxa variável, 24, 25, 50 ou 60 fps em **30 fps constantes**;
   - `colorPrimaries`, `colorTransferFunction` e `colorYCbCrMatrix` em ITU-R 709. Com isso, a composição converte fontes HDR (PQ/HLG) para o espaço SDR de saída.
2. **Tone mapping de HDR**: não está documentado se a conversão da composição comprime os realces (tone mapping) ou apenas os recorta. A decisão fica para o critério 19:
   - se o pipeline padrão passar no critério, fica como está;
   - se não passar, o handler aplica tone mapping explícito: lê a imagem em espaço linear estendido e aplica uma curva de compressão de realces antes da conversão para SDR.
   - A escolha fica isolada num único ponto do código (`ToneMappingPolicy`).
3. **Espaço de cor do Core Image**: espaço de trabalho **linear** (`extendedLinearSRGB`, que usa as primárias BT.709), para que escala e desfoque sejam feitos em luz linear. A conversão para a saída fica a cargo da composição.
4. **Leitura**: `AVAssetReaderVideoCompositionOutput` com formato de pixel `kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange` (8 bits).
5. **Gravação**: `AVAssetWriter` com os parâmetros da tabela e `AVVideoColorPropertiesKey` em ITU-R 709.
6. **Orientação e proporção de pixel**:
   - **Quem aplica a orientação**: um teste de caracterização (critério 14), escrito antes do reenquadramento, verifica se o `request.sourceImage` do handler já chega com o `preferredTransform` aplicado.
     - Se chegar, o `Reframer` não aplica nada.
     - Se não chegar, o `Reframer` aplica a transformação (90°, 180°, 270°, espelhamento).
     - A decisão fica num único ponto (`OrientationPolicy`), evitando rotação dupla.
   - **Proporção de pixel**: a correção de `PixelAspectRatio` diferente de 1:1 é sempre aplicada no handler, pelo `Reframer`, como escala horizontal antes do reenquadramento.
   - A classificação de proporção usa a dimensão de exibição já orientada e corrigida.
7. **Entrelaçado**: fora de escopo; fontes entrelaçadas são aceitas sem desentrelaçamento.

### 5.2 Pipeline de áudio

- Leitura com `AVAssetReaderAudioMixOutput` sobre a **primeira faixa de áudio habilitada**, com saída PCM linear 48 kHz, **2 canais**. O conversor faz o downmix de 5.1 (incluindo o canal central em L e R) e a duplicação de mono para estéreo.
- **Sem faixa de áudio habilitada**: o app gera buffers PCM zerados de 48 kHz estéreo pela duração exata do clipe.
- **Áudio mais curto que o vídeo** no trecho: completado com silêncio. **Mais longo**: cortado na duração do vídeo.
- A duração do áudio de cada clipe é igual à do vídeo (diferença máxima de 1 quadro, 1/30 s).

## 6. Funcionalidades

### 6.1 Entrada

- Escolha do vídeo arrastando o arquivo para a janela ou pelo seletor de arquivos.
- Validação, na ordem abaixo; a primeira regra violada gera o erro (`InputError`), com mensagem em português na interface:

| Regra | Erro |
|---|---|
| Tipo do arquivo (UTType) conforma a `.mpeg4Movie` ou `.quickTimeMovie` **e não conforma a `.audio`** (exclui `.m4a`, que pertence à hierarquia MPEG-4) | `conteinerNaoSuportado` |
| Arquivo abre como `AVAsset` e tem ao menos uma faixa de vídeo legível | `semFaixaDeVideo` |
| Codec de vídeo é H.264 ou HEVC | `codecNaoSuportado` |
| Largura e altura, codificadas e de exibição, ≤ 8192 px (8192 é aceito) — ver 6.7 | `resolucaoNaoSuportada` |
| Altura de exibição ≥ 720 px (720 é aceito) | `alturaInsuficiente` |
| Duração de referência ≥ 3,0 s (3,0 é aceito) | `duracaoInsuficiente` |

- **Duração de referência**: duração do `timeRange` da faixa de vídeo após edit lists. O **instante 0** de toda a segmentação é o `timeRange.start` dessa faixa, não o zero do arquivo; o áudio é alinhado a ele.
- Não há limite de tamanho ou de duração além do espaço livre em disco (6.5).

### 6.2 Corte temporal

- Todo corte passa pela decodificação e recodificação da seção 5.1; nunca se copiam amostras. A precisão é de **1 quadro (1/30 s)**.
- **Regra de duração**: a duração de um clipe nunca ultrapassa N nem 180 s e é sempre um número inteiro de quadros: N × 30, ou o restante no último clipe.
- **Arredondamento do restante**: o número de quadros do último clipe é o **piso** de (duração de referência restante × 30). Isso vale também para fontes de 29,97 ou 25 fps.
- **Clipes consecutivos são contíguos**: no modo automático, o primeiro quadro do clipe k+1 é o quadro seguinte ao último quadro do clipe k, sem sobreposição nem lacuna.

**Modo automático por duração fixa (fatia 1)**
- Escolho N inteiro entre 3 e 180 s (padrão 60 s; 3 e 180 são aceitos).
- O vídeo é dividido em clipes consecutivos de N segundos a partir do instante 0.
- O último clipe fica com o restante; se o restante for menor que 3,0 s, é descartado.
- Vídeo com duração de referência menor ou igual a N gera um único clipe com a duração total.

**Modo manual (fatia 2)**
- Trechos marcados numa linha do tempo com pré-visualização (`AVPlayer`). Limite de 20 trechos; a criação do 21º é recusada.
- Cada trecho precisa ter início < fim, estar dentro da duração de referência e ter entre 3,0 e 180,0 s (limites aceitos). Os tempos são arredondados para o quadro mais próximo no grid de 30 fps.
- Trechos podem se sobrepor; cada um gera um clipe independente.
- A regra fica no view model (`podeExportar` e lista de erros por trecho); a interface só reflete esse estado.
- Numeração dos clipes por instante de início (empate: ordem de criação).

### 6.3 Reenquadramento

Toda escala é **uniforme** (nunca deforma). Dimensões fracionárias são arredondadas para o par mais próximo (ex.: 16:9 → 608 px de largura mantida na origem).

- **Dentro de ±2% de 9:16** ("já vertical"): aplica-se o corte sem barras; a posição horizontal só altera o quadro quando existe área excedente para deslocar.
- **Qualquer outra proporção**: aplica-se o modo escolhido:
  - **Corte central**: escala até cobrir 2160 × 3840 e recorta o excesso, centralizado.
  - **Corte à esquerda**: usa o mesmo preenchimento, alinhando o corte à borda esquerda da origem para manter visível conteúdo como webcam nessa lateral.
  - **Webcam centralizada**: mantém o corte principal central e sobrepõe uma área da origem no Reel. Após validar o vídeo, a interface captura o primeiro quadro para que o usuário posicione e dimensione a seleção; pode escolher recorte quadrado ou circular, arrastar a sobreposição para qualquer posição da saída e ativar uma borda branca opcional. A forma e o mesmo recorte são aplicados em todos os quadros exportados e a configuração fica salva para os próximos vídeos.
  - **Fundo desfocado**:
    - Primeiro plano: o quadro original escalado para **caber** em 2160 × 3840, centralizado.
    - Fundo: o mesmo quadro escalado para **cobrir** 2160 × 3840, reduzido a 1/4, com `CIGaussianBlur` (raio 40 na escala reduzida) sobre a imagem com `clampedToExtent`, reampliado e recortado em 2160 × 3840.

Geometria esperada (usada nos critérios):

| Entrada | Corte central: área da origem mantida | Fundo desfocado: primeiro plano no clipe |
|---|---|---|
| 1920 × 1080 (16:9) | x 656–1264, altura inteira (escala 3,556) | 2160 × 1216, y 1312–2528 |
| 1440 × 1080 (4:3) | x 416–1024, altura inteira (escala 3,556) | 2160 × 1620, y 1110–2730 |
| 1080 × 1080 (1:1) | x 236–844, altura inteira (escala 3,556) | 2160 × 2160, y 840–3000 |
| 1080 × 2340 | y 210–2130, largura inteira (escala 2,0) | 1772 × 3840, x 194–1966 |

### 6.4 Processamento

- A exportação roda em segundo plano (Swift Concurrency), com até 2 clipes em paralelo (paralelismo adaptativo em 6.7) e barra de progresso por clipe e geral, com tempo restante estimado.
- O exportador de clipes é acessado pelo protocolo `ClipExporting`, para que os testes injetem um exportador falso que falha ou espera de forma controlada.
- A `ExportQueue` é um `actor`. Ela é dona do ciclo de vida dos arquivos: registra, finaliza e apaga os parciais. O exportador só escreve no caminho que recebe.

**Estados de cada clipe**

```
na_fila ──> processando ──> pronto
   │             │
   │             ├──> falhou ──(tentar de novo)──> na_fila
   │             │
   └─────────────┴──> cancelado
```

- **Cancelar**: clipes `na_fila` e `processando` vão para `cancelado`; a gravação em andamento é interrompida (`cancelWriting`) e a `ExportQueue` apaga os parciais. Clipes `pronto` permanecem.
- **Falha**: a `ExportQueue` apaga o parcial e o erro aparece no clipe; os demais continuam. Clipe `falhou` pode ser reenviado com "tentar de novo".
- **Parciais órfãos** (app fechado ou travado):
  - O caminho do parcial é registrado em `UserDefaults` **antes** de o arquivo ser criado, junto com o bookmark da pasta de destino. O registro é removido depois da finalização ou da exclusão.
  - Na abertura do app, cada registro é tratado:
    - pasta acessível: o parcial é apagado e o registro removido;
    - volume da pasta não montado (ex.: disco desconectado): o registro é mantido para a próxima abertura;
    - volume montado, mas a pasta não existe mais: o registro é descartado;
    - em qualquer caso, um registro que sobreviva a 10 aberturas é descartado.
  - Além disso, no início de cada exportação, a pasta de destino é varrida e os arquivos `.*.partial.mp4` que não estejam em andamento são apagados.

### 6.5 Saída

**Pasta de destino e sandbox**
- Entitlements: `com.apple.security.app-sandbox`, `com.apple.security.files.user-selected.read-write` e `com.apple.security.files.bookmarks.app-scope`.
- Escolher um vídeo libera só aquele arquivo, não a pasta dele. Por isso a pasta de destino é sempre autorizada explicitamente:
  - Na primeira exportação, ou quando a autorização não for válida, o app abre um `NSOpenPanel` de seleção de **pasta**, já apontando para a pasta do vídeo atual.
  - A autorização é guardada como **security-scoped bookmark**, criado com `.withSecurityScope`. Os dados do bookmark ficam em `UserDefaults`, não o caminho.
  - Se o bookmark estiver obsoleto (`isStale`), for inválido ou a pasta não existir mais, o app pede a pasta de novo.
  - Toda exportação envolve o acesso em `startAccessingSecurityScopedResource()` / `stopAccessingSecurityScopedResource()`.
- A tela de exportação mostra a pasta de destino atual e tem a ação **"Alterar pasta…"**, que abre o painel de pasta a qualquer momento.
- A pasta de destino **não acompanha** o vídeo novo: continua sendo a última escolhida até eu alterá-la.

**Arquivos temporários**
- Cada clipe é gravado na própria pasta de destino, como `.<nome-final>.partial.mp4` (oculto), e renomeado ao terminar. Origem e destino no mesmo volume.

**Nomes**
- Formato: `<nome-original>_reel_<n>.mp4`. `<n>` tem zeros à esquerda com largura igual ao número de dígitos do total de clipes, mínimo 2 (10 clipes → `01`…`10`; 180 → `001`…`180`).
- **Finalização exclusiva**: a escolha do nome final e a renomeação acontecem dentro do `actor ExportQueue`, uma por vez.
  - A renomeação usa `renamex_np(origem, destino, RENAME_EXCL)`, que falha de forma atômica com `EEXIST` se o destino existir.
  - **Volume sem suporte** (`ENOTSUP`, ex.: exFAT, FAT, rede): verifica se o destino existe e, se não existir, usa `FileManager.moveItem`. Isso é seguro porque a finalização já é serializada no actor.
  - Só `EEXIST` (ou destino existente no fallback) leva a tentar `_reel_<n> (1).mp4`, `(2)`, e assim por diante; qualquer outro erro leva o clipe a `falhou`. Nada é sobrescrito.

**Espaço em disco**
- Estimativa: `(80 Mbps + 128 kbps) × soma das durações dos clipes × 1,10`, convertida em bytes. Usa uma margem conservadora para conteúdo de alta complexidade, não apenas o alvo de 40 Mbps. Trechos sobrepostos contam integralmente.
- É comparada ao espaço livre do volume da pasta de destino (`volumeAvailableCapacityForImportantUsage`). Se for insuficiente, a exportação **não começa** e o app mostra o espaço necessário e o disponível.
- Durante a exportação, o espaço é verificado de novo antes de cada clipe, e o disco cheio durante a gravação vira erro claro no clipe (6.7).

**Outros**
- Ao terminar, botão para abrir a pasta de destino no Finder.
- O vídeo original nunca é modificado nem apagado.

### 6.6 Preferências

Guardadas em `UserDefaults`: bookmark da pasta de destino, registros de parciais em andamento, duração padrão do clipe, modo de reenquadramento padrão.

### 6.7 Robustez para arquivos grandes e resoluções variadas (fatia 1.1)

**Entradas suportadas**
- Qualquer resolução de 720 px de altura de exibição até 8192 px de largura ou altura (codificadas e de exibição): 720p, 1080p, 4K, 5K, 8K, retrato, quadrado, dimensões ímpares e PAR não quadrado.
- H.264 ou HEVC 8 ou 10 bits; 23,976, 25, 29,97, 30, 50, 59,94, 60 e 120 fps, e taxa variável. A saída é sempre a da seção 5 (30 fps, 8 bits, BT.709).
- Nenhum limite de duração nem de tamanho de arquivo (inclusive > 4 GB e em disco externo); o único limite é o espaço livre (6.5).
- Acima de 8192 px a entrada é recusada com `resolucaoNaoSuportada` (6.1), regra aplicada logo depois do codec.

**Memória constante**
- Cada iteração dos laços de cópia de vídeo e de áudio roda dentro de um `autoreleasepool`; nenhum buffer é acumulado entre iterações.
- Um único `CIContext` é compartilhado por todas as exportações da sessão, criado com `cacheIntermediates = false` (sem cache de intermediários que cresça com a duração).
- O fundo desfocado é calculado numa imagem do tamanho da **saída** reduzida (2160 × 3840 / 4 = 540 × 960), independente da resolução de entrada.

**Paralelismo adaptativo**
- Padrão: 2 clipes em paralelo.
- 1 clipe por vez quando a área codificada da entrada for maior que 3840 × 2160 (8.294.400 px) ou quando `ProcessInfo.thermalState` for `.serious` ou `.critical`.
- A regra é reavaliada antes de iniciar cada clipe (o estado térmico pode mudar durante a fila). É uma função pura de (área, estado térmico).

**Exportações longas**
- Durante a fila, o app mantém uma atividade `ProcessInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled])`, sem App Nap nem repouso do sistema por inatividade. A atividade é encerrada ao fim, no cancelamento e em erro (sempre uma `endActivity` para cada `beginActivity`).

**Espaço em disco durante a exportação**
- Além da checagem inicial (6.5), antes de cada clipe o espaço livre é comparado à estimativa do clipe somada à parte restante dos clipes em andamento. Se faltar, o clipe vai para `falhou` com `espacoInsuficiente` (necessário e disponível) sem criar parcial.
- Disco cheio durante a gravação (`ENOSPC`, `EDQUOT`, `NSFileWriteOutOfSpaceError` ou `AVError.diskFull`, inclusive como erro subjacente) leva o clipe a `falhou` com `espacoInsuficiente`; o parcial é apagado.

**Acesso à origem e ao destino**
- O acesso security-scoped ao arquivo de entrada e à pasta de destino fica aberto durante toda a fila e é fechado ao fim.
- Antes de cada clipe, e ao classificar um erro, o app verifica se a origem e a pasta de destino continuam acessíveis. Volume desmontado no meio: o clipe em andamento e os restantes vão para `falhou` com `origemIndisponivel` ou `destinoIndisponivel`, sem travar a fila.

**Clipe completo**
- Antes de `finishWriting`, o exportador confere que gravou exatamente o número de quadros do trecho e todas as amostras de áudio (`quadros × 1600`). Se não, o clipe falha com `clipeIncompleto` e o parcial nunca é promovido.
- Ao atingir o número de quadros, a leitura é encerrada (`cancelReading`, somente se `startReading` tiver ocorrido).

**Progresso e tempo restante**
- A tela de progresso mostra o progresso geral e o tempo restante estimado, calculado por média móvel da taxa de quadros processados (janela de 20 s), a partir de 2 s de amostras. Cancelar continua imediato.

**Erros novos** (mensagens em português, sem caminho completo em log nem na interface)

| Erro | Quando |
|---|---|
| `resolucaoNaoSuportada` | entrada acima de 8192 px (6.1) |
| `clipeIncompleto` | quadros ou áudio gravados diferentes do trecho |
| `espacoInsuficiente` | recheck antes do clipe ou disco cheio na gravação |
| `origemIndisponivel` | arquivo de origem inacessível (ex.: disco desconectado) |
| `destinoIndisponivel` | pasta de destino inacessível |

**Executável local**
- `scripts/build-app.sh` gera `dist/CortadorReels.app` em Release, assinado ad hoc com os entitlements de 6.5 e verificado com `codesign --verify --deep --strict`; com `--dmg`, também `dist/CortadorReels.dmg`. Um `Makefile` expõe `build`, `test`, `test-fast`, `app`, `dmg` e `clean`.

## 7. Fora de escopo

- Versão para Windows, iPhone ou iPad; distribuição na App Store ou para outras pessoas.
- Publicação direta no Instagram.
- Reenquadramento inteligente e detecção automática de cenas.
- Legendas, textos, música ou efeitos.
- Contêineres além de MP4/MOV, codecs além de H.264/HEVC, desentrelaçamento.

## 8. Estrutura proposta

```
CortadorReels/
  App/            CortadorReelsApp.swift, janela principal
  Views/          Seleção de arquivo, configuração, linha do tempo, progresso
  project.yml     projeto Xcode (XcodeGen)
  Makefile        build, test, test-fast, app, dmg, clean (fatia 1.1)
  scripts/        build-app.sh, test-all.sh (fatia 1.1)
  CortadorReelsCore/        pacote SwiftPM, numa subpasta (fatia 1.1)
    Package.swift
    ViewModels/   ExportViewModel (podeExportar, estados), SegmentEditorViewModel
    Core/
      ExportProfile.swift      parâmetros do Reels
      InputValidator.swift     regras e InputError (6.1)
      Segmenter.swift          trechos no grid de quadros (6.2) — lógica pura
      Reframer.swift           geometria (6.3) — pura — e handler Core Image
      OrientationPolicy.swift  quem aplica o preferredTransform (5.1 item 6)
      ToneMappingPolicy.swift  tone mapping padrão ou explícito (5.1 item 2)
      ClipExporter.swift       implementação de ClipExporting (5.1, 5.2)
      ExportQueue.swift        actor: paralelismo, estados, parciais, finalização exclusiva (6.4, 6.5, 6.7)
      OutputNaming.swift       nomes, sufixos, estimativa de espaço (6.5) — lógica pura
      DestinationAccess.swift  bookmark e acesso security-scoped (6.5, 6.7)
      Robustness.swift         paralelismo adaptativo, tempo restante, classificação de erros (6.7) — lógica pura
    CortadorReelsTests/
      Fixtures/   geradores de vídeos sintéticos
```

O view model fica no pacote (e não só no alvo do app) para que os testes XCTest o exercitem diretamente (critério 15).

## 9. Requisitos não funcionais

- **Desempenho**: num Mac Apple Silicon (M1 ou superior), um vídeo de referência de 10 min, 1920 × 1080, 30 fps, H.264, exportado em 4K vertical no modo automático de 60 s com fundo desfocado, gera os 10 clipes em até 5 min. Medido em teste separado dos critérios funcionais.
- **Privacidade**: nenhum acesso à rede (sem entitlement de rede); o app não registra conteúdo nem caminho completo dos vídeos em log.
- **Memória** (fatia 1.1): o uso de memória não cresce com a duração do vídeo nem com o número de clipes (critério 28). Medido em teste separado, opcional.

## 10. Critérios de aceite

### 10.1 Fixtures

Gerados pelos próprios testes com `AVAssetWriter`, salvo indicação.
- **Padrão de marcadores**: fundo cinza médio (luma ≈ 128). Quadrados de 64 px, de cores distintas e luma ≥ 180, encostados em cada uma das 4 bordas, centralizados ao longo delas, e no centro.
- **Contador de quadros**: centralizado na horizontal, com a borda superior 16 px abaixo da borda inferior do marcador central (no 1920 × 1080: marcador central em y 508–572, contador em x 680–1240, y 588–628), para não se fundir com o marcador nas medições de forma. Fica dentro da faixa que o corte central mantém. É um bloco horizontal de **14 células** pretas/brancas de 40 × 40 px na origem (560 px, cabe nos 607,5 px mantidos), com o índice do quadro em binário. Representa até 16.383 quadros, acima dos 10.800 do fixture mais longo (6 min). Após a menor escala usada (0,5625, no fundo desfocado 16:9), cada célula fica com 22,5 px e é lida pela média do seu centro.
- **GOP longo**: quadro-chave a cada 10 s, para que uma implementação que copie amostras não consiga cortar no ponto exato.
- **Alta entropia**: ruído aleatório diferente em cada quadro, 1920 × 1080, 30 fps, para medir a taxa de bits real.
- **Escada HLG**: HEVC Main10 HLG BT.2020, 1920 × 1080, 5 s, fundo cinza HLG 50%.
  - Grade 2 × 2 centralizada de patches neutros de 200 × 200 px (bloco de 400 × 400 px, x 760–1160, y 340–740), em sinal HLG de 50%, 75%, 90% e 100%, em ordem de leitura (superior esquerdo, superior direito, inferior esquerdo, inferior direito). 75% é o branco de referência (BT.2408); 90% e 100% ficam acima dele.
  - Exportada no modo **corte central**: escala 3,556, a grade ocupa 1422 × 1422 px centralizada no clipe. Os centros dos patches ficam em x ≈ 724 e 1436, y ≈ 1564 e 2276, lidos pela média de 32 × 32 px.
- **Patch de gamut HLG**: mesmo formato e duração (5 s), com o quadro inteiro preenchido com a **primária verde BT.709 expressa em BT.2020**: RGB linear BT.2020 = (0,329; 0,920; 0,088) × k, com k escolhido para sinal HLG de cerca de 50%. É uma cor dentro do gamut 709, mas não é primária pura de 2020. Por isso, só a matriz de conversão de gamut a leva de volta a um verde puro.
- **Áudio**: tom de 1 kHz em -12 dBFS em cada variação — só no canal central (5.1), mono, e faixa de áudio mais longa e mais curta que o vídeo.
- **Variações de imagem**: 16:9 (1920 × 1080), 4:3 (1440 × 1080), 1:1 (1080 × 1080), 1080 × 2340; 30 fps, 60 fps e taxa variável; rotação de 0°, 90°, 180°, 270° e espelhada.
- **Início deslocado**: a primeira amostra de vídeo é gravada 0,5 s depois do `startSession(atSourceTime: .zero)`, criando um edit vazio, com o contador começando em 0.
  - O teste **verifica como pré-condição** que o `timeRange.start` da faixa resultante é 0,5 s (±1 quadro).
  - Se o AVFoundation não produzir isso, o fixture deve ser montado de outra forma (ex.: `AVMutableComposition` com `insertEmptyTimeRange`) antes de o critério 9 ser avaliado. O critério nunca é avaliado sobre uma pré-condição falsa.
- **Rejeição**: arquivo de texto renomeado para `.mp4`, `.m4a`, `.avi`, ProRes, 1280 × 718, 2,9 s.

Leituras de pixel são feitas no quadro decodificado, nas posições esperadas, com tolerância de ±4 px, nunca por busca da cor em qualquer ponto da imagem.

**Posições esperadas**:
- São calculadas por uma função pura do próprio teste, independente do `Reframer`: posição no clipe = posição na origem × escala + deslocamento. O deslocamento depende do modo:
  - **Fundo desfocado**: deslocamento = canto do primeiro plano no clipe (tabela de 6.3). Ex.: 16:9 → escala 1,125, deslocamento (0; 1312).
  - **Corte central**: deslocamento = −(início da área mantida na origem) × escala. Ex.: 16:9 → escala 3,556, deslocamento x = −656,25 × 3,556 = −2333,3, y = 0. Ex.: 1080 × 2340 → escala 2,0, deslocamento (0; −420).
- Exemplo (16:9, fundo desfocado): o marcador superior da origem (x 928–992, y 0–64) fica no clipe em x 1044–1116, y 1312–1384.

**Quadrado**: um marcador é considerado quadrado quando |largura − altura| ≤ 2 px. A tolerância é em pixels, e não em proporção, porque um marcador de 36 px tem erro de medição de ~1 px. Qualquer distorção real (ex.: 16:9 esticado para 9:16) muda a forma em dezenas de pixels.

### 10.2 Perfil de saída

1. Todo clipe atende ao perfil completo da seção 5:
   - H.264 perfil High (profile_idc 100), 8 bits 4:2:0, 2160 × 3840;
   - sem `pasp` ou `pasp` 1:1;
   - primárias, transferência e matriz ITU-R 709 na `CMFormatDescription`;
   - todos os intervalos entre timestamps consecutivos iguais a 1/30 s (±1 tick do timescale);
   - nenhum intervalo entre quadros-chave maior que 60 quadros;
   - `moov` antes de `mdat` (átomos de topo lidos do arquivo);
   - taxa de bits média de vídeo ≤ 80 Mbps;
   - AAC-LC 48 kHz, 2 canais;
   - duração ≤ 180 s.
2. Fixture de alta entropia → taxa de bits média de vídeo abaixo da margem de 80 Mbps.
3. Entradas de 60 fps e de taxa variável → todos os intervalos entre timestamps iguais a 1/30 s.

### 10.3 Segmentação

Fixture de marcadores 16:9 com GOP longo, modo **corte central**. Pontos de corte verificados pelo contador do primeiro e do último quadro de cada clipe.

4. Entrada de 5 min, automático de 60 s → 5 clipes de exatamente 1800 quadros; o primeiro quadro do clipe k+1 é o último do clipe k + 1.
5. Entrada de 2 min 10 s, automático de 60 s → 3 clipes de 1800, 1800 e 300 quadros, contíguos.
6. Entrada de 2 min 2 s, automático de 60 s → 2 clipes de 1800 quadros (restante de 2 s descartado).
7. Entrada de 40 s, automático de 60 s → 1 clipe de 1200 quadros, começando no quadro 0.
8. Entrada de 6 min, automático de 180 s → 2 clipes de exatamente 5400 quadros, contíguos.
9. Fixture de início deslocado → o primeiro clipe começa com o contador em 0 (primeiro quadro exibível), sem quadros pretos ou repetidos no início.
10. Modo manual (testado no view model e na exportação):
    - trecho válido gera clipe com primeiro e último quadro a ±1 quadro do marcado;
    - trechos de exatamente 3,0 s e 180,0 s são aceitos;
    - trecho com início ≥ fim, fora do vídeo, menor que 3 s ou maior que 180 s aparece como inválido e `podeExportar == false`;
    - o 21º trecho é recusado.

### 10.4 Reenquadramento

Posições e dimensões conforme a tabela de 6.3.

11. Corte central, entradas 16:9, 4:3 e 1:1:
    - as faixas de 16 px junto a cada borda do clipe têm luma média > 40;
    - o marcador central está no centro do clipe (±4 px), com lado de 228 px (±4) e quadrado.
12. Fundo desfocado, entradas 16:9, 4:3 e 1:1:
    - os 4 marcadores de borda estão nas posições esperadas do primeiro plano;
    - o marcador central é quadrado;
    - as faixas acima e abaixo do primeiro plano têm luma média > 40.
13. Entrada 1080 × 2340:
    - **Fundo desfocado**: primeiro plano em x 194–1966 (±4 px), com os 4 marcadores de borda nas posições esperadas; as faixas laterais têm luma média > 40.
    - **Corte central**: mantém y 210–2130 da origem; os marcadores esquerdo e direito aparecem em x 0–128 e 2032–2160, y 1856–1984; os marcadores superior e inferior foram cortados (não aparecem); as faixas de 16 px junto às bordas têm luma média > 40.
14. Orientação (teste de caracterização + critério): entrada 9:16 gravada com rotação de 0°, 90°, 180°, 270° e espelhada → sai em pé, com o marcador de cada borda do lado correto, sem barras e com o marcador central quadrado.

### 10.5 Entrada

15. Cada regra de 6.1 gera o `InputError` correspondente, com um fixture por caso, e nenhum clipe é gerado (a regra `resolucaoNaoSuportada`, acrescentada na v8, é verificada por metadados no critério 34, sem gerar vídeo acima de 8192 px):

| Fixture | Erro esperado |
|---|---|
| `.m4a` | `conteinerNaoSuportado` |
| `.avi` | `conteinerNaoSuportado` |
| texto renomeado para `.mp4` | `semFaixaDeVideo` |
| ProRes em `.mov` | `codecNaoSuportado` |
| 1280 × 718 | `alturaInsuficiente` |
| 2,9 s | `duracaoInsuficiente` |

16. Valores de fronteira são aceitos: altura exatamente 720 px e duração exatamente 3,0 s.

### 10.6 Áudio e cor

17. Entrada sem áudio → faixa AAC estéreo, pico abaixo de -90 dBFS, duração igual à do vídeo (±1 quadro).
18. Downmix e duração do áudio:
    - 5.1 com tom só no canal central → o tom aparece em L e em R acima de -30 dBFS;
    - mono → L e R com nível igual (±0,5 dB);
    - áudio mais curto que o vídeo → completado com silêncio até a duração do vídeo (±1 quadro);
    - áudio mais longo → cortado na duração do vídeo (±1 quadro).
19. Escada HLG → clipe atende ao critério 1 e, no centro de cada patch:
    - o luma (Y') cresce estritamente de um patch para o seguinte, com diferença mínima de 8 (prova que os realces foram comprimidos, não recortados);
    - o luma de todos os patches é ≤ 230 (nada satura no branco, com margem para a compressão);
    - Cb e Cr são 128 ± 4 (neutros continuam neutros).
19b. Patch de gamut HLG → o clipe atende ao critério 1 e a saída, decodificada com a matriz BT.709 para R'G'B' normalizado (0–1), tem **R' ≤ 0,05, B' ≤ 0,05 e G' ≥ 0,3**. O resultado não depende da curva de tone mapping:
    - com a conversão de gamut, a cor volta a ser verde puro 709 (R' e B' próximos de 0);
    - sem ela, a razão linear R/G é 0,358, e qualquer curva côncava mantém R'/G' ≥ 0,358. Com G' ≥ 0,3, isso dá R' ≥ 0,107 > 0,05, e o critério reprova.

### 10.7 Processamento e saída

20. Exportador falso que **cria o parcial e depois falha** no 2º de 3 clipes:
    - o 2º fica `falhou` e os demais `pronto`;
    - nenhum `.partial.mp4` resta na pasta, apagado pela `ExportQueue`;
    - "tentar de novo" com o exportador real deixa o 2º `pronto`.
21. Exportador falso que **conclui o 1º clipe** (cria o parcial com conteúdo e retorna sucesso, e a `ExportQueue` o finaliza) e, **no 2º e no 3º, cria o parcial e espera** até ser cancelado. O cancelamento é disparado quando o 1º está `pronto` e o 2º `processando`:
    - o 1º permanece;
    - o 2º e o 3º (que pode estar `na_fila` ou `processando`) ficam `cancelado`;
    - nenhum `.partial.mp4` resta na pasta.
22. Parciais órfãos:
    - um parcial registrado numa sessão anterior, com a pasta acessível, é apagado na abertura e seu registro removido;
    - com o volume não montado, o registro é mantido; com o volume montado e a pasta inexistente, é descartado; após 10 aberturas, é descartado;
    - um `.x.partial.mp4` não registrado na pasta de destino é apagado no início da exportação seguinte.
23. Finalização exclusiva: 8 chamadas simultâneas da finalização para o mesmo nome final, com um arquivo já existente nesse nome:
    - geram 8 arquivos com sufixos distintos;
    - o arquivo existente fica intacto (mesmo hash SHA-256);
    - com `renamex_np` simulado retornando `ENOTSUP`, o fallback produz o mesmo resultado; com outro erro simulado, o clipe fica `falhou`.
24. `OutputNaming`: 10 clipes → `_reel_01`…`_reel_10`; 180 clipes → `_reel_001`…`_reel_180`.
25. Estimativa de espaço (função pura): 10 clipes de 60 s → `(80_000_000 + 128_000) / 8 × 600 × 1,10` = 10.016.000 × 600 × 1,10 = **6.610.560.000 bytes**; com espaço livre menor, a exportação não começa.
26. O vídeo original tem o mesmo hash SHA-256 antes e depois da exportação.

### 10.8 Homologação manual

Fora dos testes automatizados, executada uma vez por versão:
- **Pasta de destino**:
  - exportar para a pasta do vídeo original (via painel de confirmação) e para um disco externo;
  - reabrir o app e exportar de novo sem novo pedido de pasta;
  - usar "Alterar pasta…";
  - desconectar o disco e confirmar que o app pede a pasta de novo.
- **Instagram**: publicar um clipe de cada modo de reenquadramento no Instagram Reels e confirmar que não há aviso de formato.
- **HDR real**: exportar um vídeo HDR de iPhone e conferir visualmente que não há realces estourados nem cores lavadas.
- **Arquivos grandes (fatia 1.1)**:
  - exportar um vídeo real com mais de 4 GB a partir de um disco externo;
  - desconectar o disco de origem no meio da exportação e confirmar que os clipes restantes vão para `falhou` com a mensagem de origem indisponível, sem travar o app;
  - exportar um vídeo 4K HEVC 10 bits de iPhone e um vídeo retrato;
  - abrir `dist/CortadorReels.app` (gerado por `scripts/build-app.sh`) fora do Xcode e exportar um vídeo.

### 10.9 Robustez e executável (fatia 1.1)

**Fixtures adicionais** (gerados pelos testes em diretório temporário, como em 10.1):
- **Variações de resolução**: padrão de marcadores em 3840 × 2160 (4K), 1080 × 1920 (retrato), 1080 × 1080 (quadrado), 1281 × 721 (dimensões ímpares) e 1440 × 1080 com PAR 4:3 (exibição 1920 × 1080); 3 s, 30 fps, H.264.
- **120 fps**: padrão de marcadores 1920 × 1080 com contador, 5 s a 120 fps.
- **HEVC 10 bits**: HEVC Main10 BT.709, 1920 × 1080, 3 s, cinza uniforme (luma 10 bits 512, equivalente a 8 bits 128).
- **Longo (estresse)**: 1280 × 720, 30 min, 30 fps, sem contador.

27. Resoluções e taxas variadas, nos dois modos de reenquadramento:
    - cada variação de resolução e o fixture de 120 fps geram clipe que atende ao critério 1;
    - número de quadros = piso(duração de referência × 30) (90 nas variações, 150 no 120 fps);
    - o marcador central fica no centro do clipe (540; 960) ±4 px, é quadrado (|largura − altura| ≤ 2 px) e tem lado 64 × escala ±4 px, com a escala da tabela de 6.3 calculada sobre a dimensão de exibição (PAR corrigido);
    - 120 fps: contadores do primeiro, segundo e último quadro iguais aos índices de origem 0, 4 e 596, com tolerância de meio quadro de saída (critério 3);
    - HEVC 10 bits: atende ao critério 1 e o luma médio do centro (64 × 64 px) é 128 ± 6. Se o sistema não tiver encoder HEVC Main10 para gerar o fixture, o caso é pulado (`XCTSkip`), nunca aprovado.
28. Memória constante (teste opcional, `CORTADOR_STRESS=1`): fixture longo, automático de 180 s, fundo desfocado (10 clipes):
    - todos os 10 clipes ficam `pronto`;
    - a memória residente amostrada a cada 100 ms durante a exportação tem pico ≤ memória antes da exportação + 1 GB;
    - o pico enquanto os 3 últimos clipes são processados excede o pico enquanto os 3 primeiros são processados em no máximo 100 MB.
29. Paralelismo adaptativo:
    - função pura: área 3840 × 2160 com estado `.nominal` ou `.fair` → 2; área 3840 × 2160 + 1 → 1; 7680 × 4320 → 1; qualquer área com `.serious` ou `.critical` → 1;
    - exportador falso que conta clipes simultâneos, 4 clipes: entrada 1920 × 1080 com estado nominal → máximo observado 2; entrada 7680 × 4320 → máximo 1;
    - estado térmico que passa a `.serious` ao fim da gravação do 1º clipe (enquanto o 2º ainda roda) → antes disso, 2 clipes simultâneos; nenhum clipe iniciado depois disso roda em paralelo com outro.
30. Atividade do sistema:
    - a implementação real usa as opções `[.userInitiated, .idleSystemSleepDisabled]`;
    - numa rodada que termina normalmente, numa cancelada e numa com clipe que falha, a atividade é iniciada 1 vez e encerrada 1 vez, depois do fim da rodada; durante cada clipe ela está aberta (contadores de um dublê).
31. Espaço em disco durante a exportação:
    - volume falso com espaço suficiente para o início que cai para 1 byte ao fim da gravação do 1º clipe (3 clipes, paralelismo 1) → 1º `pronto`; 2º e 3º `falhou` com mensagem contendo "Espaço insuficiente", sem o exportador ser chamado para eles e sem `.partial.mp4` na pasta;
    - exportador falso que cria o parcial e lança `POSIXError(.ENOSPC)` → `falhou` com mensagem contendo "Espaço insuficiente", nenhum `.partial.mp4` nem arquivo final; o mesmo para `NSError` de domínio `AVFoundationErrorDomain` código -11807 e para `NSCocoaErrorDomain` código 640, inclusive como `NSUnderlyingErrorKey`.
32. Origem e destino indisponíveis (dublê de acessibilidade):
    - origem que fica inacessível ao fim da gravação do 1º clipe (3 clipes, paralelismo 1) → 1º `pronto`; 2º e 3º `falhou` com a mensagem de `origemIndisponivel`; o mesmo para a pasta de destino com `destinoIndisponivel`;
    - exportador falso que espera até a origem ficar inacessível e então lança erro → o clipe vai para `falhou` com `origemIndisponivel`, e `run` retorna em até 10 s (não trava);
    - pelo `ExportViewModel`: durante o clipe, o acesso security-scoped à origem e ao destino está aberto (1 acesso cada); a origem é aberta uma única vez; ao fim, os dois estão fechados (contadores do dublê de bookmarks).
33. Clipe incompleto (N1):
    - o alimentador de vídeo com uma fonte falsa que entrega N − 5 quadros grava N − 5, e a verificação antes de `finishWriting` lança `clipeIncompleto`;
    - com uma fonte de N + 10 quadros, grava N e pede exatamente N quadros à origem; a verificação com áudio completo não lança e com áudio incompleto lança;
    - sem faixa de áudio, o alimentador de áudio entrega exatamente N × 1600 amostras;
    - `cancelReading` nunca é chamado antes de `startReading`, e no fim normal é chamado uma única vez;
    - exportador falso que cria o parcial e lança `clipeIncompleto` → `falhou` com a mensagem do erro, nenhum `.partial.mp4` nem arquivo final.
34. Resolução não suportada (metadados, sem gerar vídeo gigante):
    - largura ou altura (codificada ou de exibição) 8193 → `resolucaoNaoSuportada`; 8192 → aceito;
    - codec inválido com 9000 px → `codecNaoSuportado` (ordem da tabela); 9000 px com altura de exibição 700 → `resolucaoNaoSuportada`;
    - duração de referência de 100 h é aceita (sem limite de duração);
    - a mensagem está em português e cita 8192.
35. Tempo restante (função pura):
    - sem amostras ou com menos de 2 s de amostras → sem estimativa;
    - taxa constante de 30 quadros/s com 900 quadros restantes → 30 s ±1 s;
    - taxa que muda de 30 para 60 quadros/s → depois de uma janela inteira (20 s) na nova taxa, a estimativa usa 60 quadros/s ±5%;
    - progresso que volta a zero (nova rodada) reinicia a estimativa;
    - formatação: 42 s → "42 s"; 75 s → "1 min 15 s"; 3725 s → "1 h 2 min".
36. Desfoque em escala da saída e contexto compartilhado (sem renderizar):
    - a imagem desfocada do fundo, antes da reampliação, tem extent 540 × 960 para entradas 1920 × 1080 e 7680 × 4320 (igual nas duas);
    - duas exportações obtêm o mesmo `CIContext` (mesma instância), criado com `cacheIntermediates = false`.
37. Executável (verificado pelo próprio script, código de saída 0):
    - `scripts/build-app.sh` gera `dist/CortadorReels.app`, que passa em `codesign --verify --deep --strict`, e cujos entitlements assinados são exatamente as 3 chaves de 6.5;
    - com `--dmg`, gera `dist/CortadorReels.dmg`, que passa em `hdiutil verify`;
    - sem Xcode ou sem XcodeGen, o script termina com código diferente de 0 e mensagem que indica o que instalar (`brew install xcodegen`).

## 11. Riscos

| Risco | Mitigação |
|---|---|
| Instagram muda as especificações do Reels | `ExportProfile` centralizado; data da última verificação registrada |
| Composição padrão recorta HDR em vez de comprimir | Critério 19 detecta; `ToneMappingPolicy` permite trocar por tone mapping explícito |
| Comportamento de orientação do handler não documentado | Teste de caracterização (critério 14) e `OrientationPolicy` num único ponto |
| Corte central corta o assunto principal | Modo fundo desfocado como alternativa |
| Fundo desfocado lento em vídeos longos | Desfoque em 1/4 da resolução; até 2 clipes em paralelo |
| Permissão de pasta negada ou perdida | Bookmark com verificação de obsoleto, novo pedido e "Alterar pasta…" |
| Disco cheio ou app fechado durante exportação | Estimativa antes de começar e antes de cada clipe; disco cheio vira `espacoInsuficiente`; parciais registrados antes de criados e limpos depois |
| Entrada 4K/8K esgota memória ou aquece o Mac | Memória constante (`autoreleasepool`, `CIContext` único sem cache), desfoque na escala da saída, paralelismo 1 acima de 4K ou com estado térmico sério |
| Disco externo desconectado no meio | Acesso verificado antes de cada clipe; `origemIndisponivel`/`destinoIndisponivel` sem travar |
| Clipe sai mais curto em silêncio | Contagem de quadros e de amostras conferida antes de `finishWriting` (`clipeIncompleto`) |
| Mac dorme no meio de uma fila longa | `beginActivity` com `.idleSystemSleepDisabled` durante a fila |

## 12. Entrega em fatias

- **Fatia 1**: entrada, modo automático, corte central, corte à esquerda, fundo desfocado, composição com webcam, processamento e saída. Critérios 1–9 e 11–26.
- A composição com webcam permite selecionar uma região quadrada ou circular na prévia do primeiro quadro, preservar o corte central do vídeo, escolher a posição e o tamanho da sobreposição e ativar uma borda opcional.
- **Fatia 1.1**: robustez para arquivos grandes e resoluções variadas (6.7), regra `resolucaoNaoSuportada` (6.1), executável local (`scripts/build-app.sh`, `Makefile`), pacote SwiftPM numa subpasta e as observações N1–N3 da revisão da fatia 1:
  - N1: verificação de quadros e áudio antes de `finishWriting` (`clipeIncompleto`) — critério 33;
  - N2: critério 15 exercitado pelo `ExportViewModel`, com dublês;
  - N3: teste do critério 3 robusto a empates exatos de tempo (tolerância de meio quadro de saída).
  Critérios 27–37 (o 28 é opcional, `CORTADOR_STRESS=1`; o 37 é verificado pelo script de build). Os critérios 1–9 e 11–26 continuam valendo.
- **Fatia 2**: modo manual com linha do tempo e pré-visualização. Critério 10.

## 13. Evolução

- Reenquadramento inteligente com Vision (detecção de rosto e de pessoa).
- Detecção automática de cenas para sugerir cortes.
- Legendas automáticas com o reconhecimento de fala do macOS.
- Outros perfis verticais (TikTok, YouTube Shorts).
