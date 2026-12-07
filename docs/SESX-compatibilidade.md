# Compatibilidade com sessões do Adobe Audition (.sesx)

O que o importador (`Sources/PlayerCore/SESX.swift`) lê, transforma ou não suporta. Ao importar, o app mostra um relatório com cada item que foi transformado ou ignorado.

| Recurso no `.sesx` | Tratamento | Situação |
| --- | --- | --- |
| Trilhas de áudio (nome, ordem, ID) | Lidas como trilhas do player, com ID de origem | Fiel |
| Clipes: `startPoint`, `endPoint`, `sourceInPoint` | Amostras na taxa da sessão; entrada convertida para quadros da mídia | Fiel |
| Nome e ID do clipe | Guardados como origem para a atualização | Fiel |
| `hue` do clipe/trilha | Aproximado para a paleta nomeada (Vermelho … Rosa) | Transformado |
| `static gain` e volume sem automação | Linear → dB | Fiel |
| Keyframes de volume do clipe | `sampleOffset − sourceInPoint`; valor do fader → dB por dB ≈ 45,7·log10(v) + 5,98 | Transformado (aproximado; medir) |
| Fades (`fadeIn`/`fadeOut`) | Duração fiel; `type` log/linear/cosseno → curva; `shape` não lido | Transformado |
| Taxa da mídia ≠ sessão | Conversão na leitura (AVAudioConverter, fase alinhada) | Transformado |
| Mídia mono | Igual nos dois lados | Transformado |
| Mute e solo de trilha/clipe | Respeitados | Fiel |
| Fader do master | Somado ao ganho | Fiel |
| Pan ≠ centro | Ignorado e avisado | Sem suporte |
| Automação de volume de trilha | Ignorada e avisada | Sem suporte |
| Time stretch (`clipStretch`) | Toca sem stretch e avisa | Sem suporte |
| Essential Sound / ajustes básicos | Avisado | Sem suporte |
| Efeitos (componentes ligados) | Listados e avisados | Sem suporte |
| Buses, vídeo, roteamento | Ignorados e avisados | Sem suporte |
| Mídia não encontrada / offline | Relocalização obrigatória antes de tocar | Ausente |
| Mídia com mais de 2 canais | Só os dois primeiros | Sem suporte |

Caminho recomendado para o espetáculo: consolidar no Audition o que for “Sem suporte” (mixdown por música ou stems), manter fades e volumes simples, e usar “Atualizar do Audition”.
