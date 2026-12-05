# ElevenLabs — autoridade central da EVA

## Decisão congelada

ElevenLabs é uma integração da plataforma EVA. Existe uma única credencial
server-side, identificada por `ELEVENLABS_API_KEY`, administrada no runtime da
EVA. Empresa, unidade e franquia não possuem, não cadastram, não selecionam e
não recebem uma credencial ElevenLabs própria.

`empresa_id` e `device_id` continuam obrigatórios no fluxo de voz exclusivamente
para isolamento fechado da mensagem, conversa, agente e dispositivo. Eles não
transformam a integração central em integração por tenant ou franquia.

## Limites deste incremento

- a credencial não é aceita em payload, browser, banco ou configuração de franquia;
- o worker interno resolve somente o nome do segredo central da EVA;
- a autorização `empresa/device/job` permite no máximo um uso revogável da
  integração central para aquela mensagem;
- cross-empresa e cross-device falham fechados;
- human takeover permanece superior ao processamento de IA;
- a transcrição converge para a fila canônica existente;
- nenhum envio, resposta automática ou efeito externo é habilitado por este contrato;
- os gates de rede/provider continuam default-off até deploy e canário autorizados separadamente.

## Tradução operacional

Franquia é contexto de dados e operação dentro da EVA, não uma instalação da
ElevenLabs. A EVA entende o áudio usando sua integração central e preserva o
isolamento da origem até a mensagem canônica.
