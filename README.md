<p align="center"><img src="Resources/icone-1024.png" width="160" alt="Ícone do ARTT Cue"></p>

<h1 align="center">ARTT Cue</h1>

<p align="center">Player nativo para macOS que toca as músicas de um espetáculo numa timeline, com troca de pista estilo mesa de DJ.</p>

<p align="center"><a href="#english">English summary below</a></p>

![ARTT Cue com a sessão de demonstração](docs/screenshot.png)

## Por que existe

Quem opera o som de um espetáculo (balé, teatro, apresentação de escola) costuma montar tudo na timeline de um editor de áudio, como o Adobe Audition, e operar o show dali mesmo. O editor não foi feito para isso: um clique errado na timeline muda a música no meio da cena.

O ARTT Cue separa as coisas. **A barra de espaço toca e pausa, só a régua de cima move a reprodução, e o resto da tela é livre para olhar, rolar e preparar a próxima entrada sem risco.**

O nome vem de *cue*, a deixa do teatro: o sinal combinado para a próxima música entrar.

## O que faz

- **Timeline com ondas**, músicas coloridas e nomeadas, em sequência ou em trilhas empilhadas.
- **Transições entre músicas:** corte seco, crossfade (potência constante e outras curvas) e pausa temporizada.
- **Volume no tempo:** pontos de volume por clipe, ganho base e fades de entrada e saída.
- **Agulha A e agulha B:** a régua move a reprodução (A); clicar nas faixas, ou ⌥→ / ⌥←, prepara a agulha B na próxima música sem mexer no som. O botão **Tocar B** corta a música atual na hora (rampa de 5 ms, sem estalo) e toca só a música de B.
- **Fila ao vivo ("Tocar a seguir", ⌥⌘F):** durante o espetáculo, a música escolhida entra logo depois da que está tocando, como uma nova referência ao mesmo arquivo (nada é copiado); as seguintes andam para frente na timeline e a reprodução segue para frente, sem corte. Marcada ↻ FILA; dá para tirar da fila ou voltar à ordem desenhada. Ao salvar, o app pergunta se grava a ordem desenhada ou a ordem que tocou.
- **Chave Espetáculo ⇄ Ambiente (canal secundário):** como o crossfader de uma mesa de DJ. O espetáculo é o canal principal; a música ambiente de fora (navegador com YouTube ou Spotify, ou qualquer programa) é o canal secundário. O botão na barra de cima (ou **⌥⌘A**) troca de um para o outro com transição suave, de 1 a 12 s. Ao chegar no ambiente, o espetáculo pausa; na volta, ele sempre toca, recuando o tempo da transição, para repetir subindo o trecho que tocou descendo (e o Spotify pausa). Em **Reprodução › Canais…** escolhe-se a fonte: uma **entrada de áudio** (um cabo virtual como o [BlackHole](https://existential.audio/blackhole/), instalado à parte, por onde o som do Mac entra no app; o botão "Mandar o som do Mac para…" faz o roteamento e o app devolve ao fechar), o **Spotify aplicativo** (o app comanda o volume e o tocar/pausar) ou o **volume de outra saída**. A saída do espetáculo fica fixa na escolhida, mesmo quando a saída de som do Mac muda. A entrada de áudio pede a permissão de Microfone do macOS.
- **Música da agulha em destaque na lista:** a música onde a agulha está (tocando ou parada) fica marcada com uma barrinha na cor da agulha na lista Sequência.
- **Arrastar música para a timeline:** arraste uma música da lista Sequência e solte na timeline; ela entra ali (marca amarela mostra onde: na 1ª metade de uma música, antes dela; na 2ª, depois) e as seguintes andam para frente. Botão direito no clipe › **Remover da timeline** tira a música (o arquivo não é apagado). Tocando, só vale depois da música atual.
- **Retrato da execução** (Arquivo › Salvar execução…, ⌥⌘S): grava a timeline como tocou e, ao lado, um `.txt` (abre em planilha) com a hora de cada música, o trecho tocado, como entrou (ordem, fila, salto) e por que parou, sem mexer no projeto aberto.
- **Painel de andamento** (barra da direita, liga e desliga com ⌥⌘P): música atual com anel de porcentagem, decorrido e quanto falta, barra até a metade e o fim; contagem até a próxima música com a transição; o espetáculo inteiro em barra colorida por música, com quanto falta para terminar e a hora prevista do fim. Cada quadro pode ser ligado ou desligado.
- **Roteiro do espetáculo** (faixa embaixo das trilhas, ⌥⌘R): anotações no tempo que seguem a timeline como legenda — a atual e a próxima com contagem, também no painel. Cada anotação tem uma **situação** (42 prontas, como Deixa, Posiciona a música, Música direto, Fecha a cortina, Blecaute, 3º sinal; ou as criadas para o espetáculo) e um texto livre, e acompanha a música em que cai. As marcadas com ⏸ (Deixa, Fecha a cortina, Intervalo…) **param a música ali e esperam o operador** — espaço continua; cada anotação pode mudar isso, e Roteiro › Respeitar as paradas liga ou desliga todas. Cria com o botão direito na faixa, duplo clique ou ⌥⌘N, ajusta arrastando, e o roteiro inteiro entra e sai como texto (menu Roteiro).
- **Controle de navegação externo** (botão giratório Bluetooth): a roda comum anda a timeline na horizontal quando as trilhas cabem na tela; ⌃← / ⌃→ dão zoom; o aperto (⌘ sozinho ou ⌘Espaço) mostra a timeline inteira. Enquanto o app está na frente, o atalho do Spotlight fica desligado e volta ao sair. Pelo Bluetooth, controles como o MINI_KEYBOARD não têm mouse e o giro de fábrica (roda de mouse) não chega ao Mac: reprogramado no próprio controle para **⌃⌥⌘← / ⌃⌥⌘→**, ele anda a timeline com a mesma aceleração da roda, pelo cabo e pelo Bluetooth. Sem reprogramar, **Reprodução › Roda do controle pelo Bluetooth (apertar e girar)** usa o apertar e girar, que manda teclas de volume (pede a permissão Monitoramento de Entrada do macOS e, com o app na frente, não deixa o volume mudar). Para descobrir o que outro controle manda: `--registrar-entrada <arquivo>`.
- **Projeto levado para outro Mac:** o projeto guarda o caminho de cada música; se ele não existir, o app procura a música pelo nome (e pelo mesmo tamanho) na pasta do projeto e nas subpastas. Basta levar o `.espetaculo` com uma pasta de músicas ao lado e salvar depois de abrir.
- **Navegação que nunca mexe no som:** rolar, dar zoom (teclas + e −, como no Audition), vista geral e "Acompanhar" (a vista segue a agulha, ligado ou desligado só por você).
- **Importa sessões multitrack do Audition (`.sesx`)** e atualiza o projeto quando a sessão é editada de novo, com relatório do que foi transformado ou não é suportado. Veja a [matriz de compatibilidade](docs/SESX-compatibilidade.md).
- **Escolha da saída de áudio** (interface, fone, HDMI), com aviso se ela desconectar.
- **Leve:** áudio em `AVAudioEngine` com mixer próprio em tempo real; relógio e medidores em camadas do Core Animation. Tocando, o app usa cerca de 3–8% de CPU num Mac com Apple Silicon.

A interface está em português do Brasil.

## Baixar

Baixe o app pronto na página de [releases](https://github.com/Guilhermeartt/artt-cue/releases/latest): `macOS-arm64` para Mac com Apple Silicon e macOS 15 ou mais novo; `macOS13-universal` para macOS 13 (Ventura) ou mais novo, Intel ou Apple Silicon. Na primeira vez, clique com o botão direito no app e escolha **Abrir** (no macOS 15, Ajustes do Sistema › Privacidade e Segurança › Abrir Mesmo Assim): ele é assinado com um certificado próprio, sem notarização da Apple.

## Requisitos

- macOS 15 ou mais recente (macOS 13 ou 14 com `./build_app.sh macos13`).
- Toolchain do Swift 6 (as **Command Line Tools** bastam; o Xcode é opcional).

## Compilar e abrir

```bash
git clone https://github.com/Guilhermeartt/artt-cue.git
cd artt-cue
./build_app.sh                 # gera dist/ARTT Cue.app (macOS 15 ou mais novo)
open "dist/ARTT Cue.app"
```

Para Macs com macOS 13 (Ventura) ou 14, `./build_app.sh macos13` gera `dist-macos13/ARTT Cue.app`, para Intel e Apple Silicon. É o mesmo app; só o motor de áudio troca o `Atomic` do macOS 15 por um equivalente próprio, e duas telas usam a forma antiga de recursos do macOS 14.

Sem certificado, o app sai com assinatura ad hoc, e o macOS trata cada compilação como um app novo: permissões como Monitoramento de Entrada precisam ser dadas de novo. Com um certificado de assinatura de código no Keychain (pode ser próprio, criado no Acesso às Chaves) chamado "ARTT Cue (assinatura local)", ou outro nome em `ARTT_CUE_ASSINATURA`, o `build_app.sh` assina com ele e as permissões passam de uma versão para a outra.

O `Package.swift` também abre direto no Xcode.

Ao abrir uma sessão guardada num disco externo pela primeira vez, o macOS pede permissão para o app ler aquele volume.

## Experimentar com a demonstração

```bash
swift run -c release PlayerChecks --demo ~/Desktop/demo-cue
open "dist/ARTT Cue.app" --args ~/Desktop/demo-cue/Demonstração.espetaculo
```

A demonstração cria quatro músicas sintéticas (Abertura, Valsa, Solo e Final) com corte, crossfade e pausa entre elas.

## Verificações

O toolchain sem Xcode não traz XCTest, então as verificações ficam num executável:

```bash
swift run -c release PlayerChecks                                # núcleo: tempo, ganho, mixer, SESX, troca de pista
swift run -c release PlayerChecks --engine <projeto.espetaculo>  # motor real comparado ao mixer de referência
swift run -c release PlayerChecks --relocar <projeto.espetaculo> # abre como o app (achando as músicas ao lado) e confere cada uma
```

## Atalhos principais

| Tecla | Ação |
| --- | --- |
| Espaço | Tocar / pausar |
| Clique na régua | Move a reprodução (agulha A), ao soltar; ⌥ desliga o ímã |
| Clique nas faixas | Prepara a agulha B (não mexe no som) |
| ⌥→ / ⌥← (ou ⌘) | Agulha B na próxima / anterior música |
| Botão **Tocar B** | Troca para a música da agulha B (só pela tela, de propósito) |
| Esc | Limpa a agulha B ou a seleção |
| ← → ↑ ↓, roda, pinça | Navegam a vista, nunca a reprodução |
| + / − (ou ⌘= / ⌘−) | Aproximam / afastam a vista, como no Audition |
| ⌃⌥⌘← / ⌃⌥⌘→ | Andam a vista como a roda (giro de um controle reprogramado) |
| ⌘L | Leva a vista até a agulha |
| ⌥⌘F | Tocar a seguir: põe a música selecionada na fila, depois da que toca |
| ⌥⌘↑ / ⌥⌘↓ | Move a música selecionada uma posição na ordem |
| ⌥⌘S | Salvar execução (timeline como tocou + registro com as horas) |
| ⌥⌘P | Mostra / oculta o painel de andamento |
| ⌥⌘N / ⌥⌘R | Nova anotação do roteiro na agulha / mostra ou oculta a faixa do roteiro |
| ⌘I / ⇧⌘U | Importar / atualizar do Audition |
| ⌘/ | Lista completa de atalhos |

## Estrutura

| Caminho | Conteúdo |
| --- | --- |
| `Sources/PlayerCore/` | Núcleo sem interface: modelo, tempo, ganho, sequência, mixer, motor de áudio, importação e atualização SESX, armazenamento |
| `Sources/PlayerDeEspetaculo/` | App macOS: SwiftUI, timeline em AppKit, saídas de áudio |
| `Sources/PlayerChecks/` | Verificações automáticas e gerador da demonstração |
| `tools/icone.swift` | Desenha o ícone (`swift tools/icone.swift Resources/icone-1024.png`) |
| `build_app.sh` | Monta o `.app` sem Xcode |

## Estado

Versão 0.5, em uso de ensaio. Ainda não suporta pan, automação de volume de trilha, time stretch, efeitos e mídia com mais de dois canais. Na importação, esses itens são avisados e ignorados.

Sugestões e correções são bem-vindas: abra uma *issue* ou um *pull request*.

## Licença

[MIT](LICENSE).

---

<a id="english"></a>
## English summary

**ARTT Cue** is a native macOS player for running the music of a live show (ballet, theatre, school recitals) from a timeline. The space bar plays and pauses, and only the top ruler moves the playhead. Everything else is free for scrolling, zooming and preparing the next cue without touching the sound.

- Waveform timeline with coloured, named songs; cuts, crossfades and timed pauses; per-clip volume points and fades.
- **DJ-style A/B needles:** park needle B on the next song (click the tracks or press ⌥→), then hit **Tocar B** ("Play B") to cut to it instantly. Only B's song is heard.
- **Live queue ("play next", ⌥⌘F):** mid-show, a song is slotted right after the one playing as a new reference to the same file; later songs move forward and playback keeps going with no cut. **Save performance** (⌥⌘S) writes the timeline as played plus a `.txt` log with times.
- **Drag a song from the list onto the timeline** to add it there; right-click › Remove from timeline.
- Optional **progress panel** (⌥⌘P): current song ring and progress bar, countdown to the next cue, and the whole show as a coloured bar with time left and estimated end.
- **Show script lane:** timed cues under the tracks (42 built-in situations such as standby, curtain, blackout, plus your own) that follow the timeline like subtitles; cues marked ⏸ stop the music right there and wait for the operator.
- Imports and re-syncs **Adobe Audition multitrack sessions (`.sesx`)**, with a compatibility report.
- **Portable projects:** when a song is not at its saved path (project copied to another Mac), it is found by name and size next to the project.
- **+ / − keys zoom the timeline** around the playhead, as in Audition; never touches playback.
- **External knob controllers:** wheel scrolls, ⌃←/⌃→ zoom, ⌃⌥⌘←/→ scroll like the wheel (for knobs reprogrammed to send them, since Bluetooth knobs such as the MINI_KEYBOARD have no mouse).
- Lightweight: `AVAudioEngine` with a custom real-time mixer; about 3–8% CPU while playing on Apple Silicon.

Download the app from [Releases](https://github.com/Guilhermeartt/artt-cue/releases/latest) (Apple Silicon on macOS 15+, or the universal build for macOS 13+; right-click › Open the first time), or build with `./build_app.sh` (Swift 6 Command Line Tools are enough; Xcode optional) on macOS 15+, `./build_app.sh macos13` for macOS 13–14. The UI is in Brazilian Portuguese. Licensed under MIT.
