# Performance Web 3D

- `playcanvas` é carregado somente no cliente e apenas na rota de missão.
- A cena usa primitivas e materiais compartilhados; cidade e outras missões não são carregadas juntas.
- O canvas acompanha o container e pausa o loop quando sai da viewport.
- Perfis Automático, Alto, Equilibrado e Economia controlam pixel ratio, antialias e luz adicional.
- Movimento reduzido remove oscilações decorativas.
- Falha de WebGL ou perda de contexto ativa o Modo Essencial e registra telemetria categórica.
- Checkpoint é persistido após cada ação, portanto refresh ou retomada não exige reiniciar.

Assets finais deverão usar GLB compactado, texturas dimensionadas para mobile e manifestos versionados. O greybox atual evita custo de rede enquanto esses arquivos não existem.
