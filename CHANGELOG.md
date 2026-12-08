## v0.1.0-alpha.10

- fix: avisar e pedir Acesso de Acessibilidade para o push-to-talk só com modificadores
- fix: avisar quando o macOS recusa um atalho
- fix: não abaixar o app da chamada enquanto você fala
- fix: substituir ou manter os dois quando o som importado já existe
- fix: agrupar helpers de Chrome, Discord e Electron no aplicativo dono
- fix: posicionar o painel do menu na tela do ícone, inclusive com outro monitor
- melhoria: ZIP universal e instalação da atualização conferida pelo SHA-256
- melhoria: excluir aplicativos do ducking, tom contínuo e corte de ruído
- melhoria: renomear sons, trocar a rota da voz sem desligar e testar no destino da chamada
- melhoria: mostrar aplicativos recentes e explicar saída sem volume geral
- feat: perfis, solo, atalho para abrir o mixer e grupos de sons

## v0.1.0-alpha.9

- fix: substituir o popover do menu por um painel nativo clicável e sem moldura dupla
- fix: serializar o observador de processos de áudio para evitar travamentos e encerramentos inesperados

## v0.1.0-alpha.8

- feat: adicionar nova logo e ícone do aplicativo para macOS

## v0.1.0-alpha.7

- fix: abrir o modificador de voz numa janela com o botão de fechar do macOS
- fix: manter o encerrar sempre visível no menu

## v0.1.0-alpha.6

- fix: manter o painel do menu no tamanho do conteúdo
- fix: liberar na abertura seguinte os taps e agregados deixados por um encerramento brusco
- fix: soltar o controle em 100% sem recriar o tap enquanto ele ainda está sendo arrastado
- fix: limitar a soma da voz com os sons para não estourar
- fix: reconhecer BlackHole pelo identificador, inclusive com o nome alterado
- fix: apagar o pacote baixado depois que o Instalador fecha
- melhoria: ouvir a própria voz nos fones enquanto a chamada recebe outra saída
- melhoria: escolher o microfone físico dentro do Fonia
- melhoria: lembrar preset, destino, monitor, microfone e volume de cada som
- melhoria: mostrar microfone aberto ou mutado, o nível de entrada e aviso quando amostras são descartadas
- melhoria: ajustar o volume geral também em saídas que só expõem canais
- melhoria: ícone do aplicativo e atualização da lista sem consulta periódica
- melhoria: tocar vários sons durante a chamada, com o painel fechado
- melhoria: presets com equalização, e gate de ruído na voz ao vivo
- feat: atalhos globais e push-to-talk
- feat: um mix só para a voz e os sons da chamada
- feat: saída por aplicativo
- feat: abaixar os outros apps enquanto há voz
- feat: identificador estável, assinatura visível e aviso de atualização que abre a release
- feat: aceitar outra interface virtual como destino da chamada

## v0.1.0-alpha.5

- feat: compactar mixer, lembrar volumes e testar o microfone
- fix: ajustar painel e detecção do volume geral

## v0.1.0-alpha.4

- feat: adicionar painel de sons com reprodução por clique

## v0.1.0-alpha.3

- feat: adicionar ajustes e opção de iniciar com o Mac

## v0.1.0-alpha.2

- fix: reconhecer o BlackHole instalado antes de reiniciar o Mac
- ci: generate prerelease notes from packaged macOS builds

## v0.1.0-alpha.1

- Mixer na barra de menus para volume da saída e de aplicativos no macOS 14.4+.
- Modificador de voz local com quatro presets e seleção de saída.
- Instalação e remoção opcionais do BlackHole 2ch com validação de integridade, editor e notarização.
