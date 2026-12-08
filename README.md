# Fonia

Mixer nativo para macOS 14.4 ou superior. Na barra de menus, abra o ícone e ajuste a saída do Mac ou o volume de um aplicativo. Cada aplicativo pode ir para outra saída; a opção **Saída do Mac** acompanha a saída padrão. O volume geral usa o controle principal do dispositivo e, quando ele não existe, o mesmo nível em cada canal. Saídas sem nenhum controle continuam fixas.

## Executar

Com o toolchain da Apple e SDK do macOS 14.4 ou posterior:

```sh
make check
open build/Fonia.app
```

O build é local, para a arquitetura do Mac em uso, com assinatura ad hoc. Essa assinatura muda a cada compilação: o macOS pode pedir de novo o microfone, a captura de áudio e o item de início. Um ZIP notarizado com Developer ID, gerado por `make release`, mantém essas permissões. O identificador do app passou a ser `com.github.lucaswilliameufrasio.fonia`. Quem já usava o build anterior autoriza de novo; os volumes lembrados são copiados na primeira abertura, se o app novo ainda não tiver essa preferência.

Na primeira alteração de volume de um app, autorize o acesso ao áudio do sistema, se solicitado. O mixer não precisa do microfone. O modificador de voz pede essa permissão separadamente na primeira ativação.

## Modificador de voz

A engrenagem no rodapé do mixer abre **Ajustes**. Em **Geral**, ative **Iniciar com o Mac** para abrir o Fonia ao iniciar a sessão. A captura do microfone continua manual.

1. Na barra de menus, abra **Fonia → Modificador de voz**. Isso abre uma janela comum, com o botão de fechar do macOS. O ícone de energia no menu encerra o Fonia. Escolha o microfone físico em **Microfone**. A entrada padrão do Mac continua disponível. Um dispositivo BlackHole não é aceito como microfone. O macOS pede o microfone ao ativar a voz, e a captura de áudio ao mudar o volume de um aplicativo. Abrir o Fonia não mostra esses pedidos.
2. Escolha Natural, Grave, Aguda ou Rádio. O primeiro uso começa em Grave. Os presets alteram o tom e o timbre; o controle de tom soma cents ao preset, e o corte de ruído fecha o microfone no silêncio. A voz e os sons passam por um limitador para não estourar quando os dois tocam juntos. Microfone, destino e monitor podem ser trocados com a voz ligada.
3. Em **Enviar para**, escolha a interface da chamada. Qualquer saída virtual ou agregada serve. Se houver BlackHole, o Fonia sugere primeiro o de 2 canais, depois o de 16 e então outro BlackHole, mesmo que o nome tenha sido alterado no Configurador de Áudio MIDI. O instalador oferecido continua sendo só o BlackHole 2ch oficial.
4. **Ouvir nos fones** vem ligado na primeira abertura, no volume 70%, e envia uma cópia para o monitor enquanto a chamada recebe o destino. O painel mostra o nome desse dispositivo. Se ele for o mesmo da chamada, a cópia não é duplicada. Alto-falantes no monitor podem realimentar o microfone.
5. Para instalar o BlackHole 2ch, abra **Ajustes → Microfone para chamadas → Instalar interface para chamadas…**. O Fonia baixa o pacote oficial, verifica o SHA-256 e abre o Instalador do macOS. O pacote é apagado quando o Instalador fecha. Se a saída não aparecer, reinicie o Mac. No Discord, Zoom ou OBS, escolha essa interface como **microfone** e deixe a saída da chamada nos fones.
6. Clique em **Ativar microfone**. O ícone da barra fica de microfone enquanto a captura está aberta: preenchido ao transmitir e cortado quando a voz está mutada. O ponto laranja e o texto **Microfone aberto** permanecem até **Desativar microfone**. Fechar o menu não encerra a captura. **Ouvir teste de 5 segundos** usa a saída padrão do Mac. **Ouvir teste no destino da chamada** envia o sinal para a interface escolhida em **Enviar para**. Os dois param sozinhos; use fones.

O efeito roda localmente, sem gravar. O Fonia não troca a entrada nem a saída padrão do macOS. Em **Ajustes → Atalhos**, **Push-to-talk** vem desligado. Sem ele, Control+Option+M muta ou liga a voz. Com ele, segurar Control+Option fala e soltar muta a voz sem fechar o microfone. Esse atalho só de modificadores pede Acesso de Acessibilidade; sem a permissão, ele só funciona com o Fonia em foco. Control+Option+F abre o mixer. Se o macOS recusar um atalho, os Ajustes dizem qual. Os sons continuam tocando com a voz mutada.

`make check` renderiza os presets e o limitador offline e inicia o grafo de reprodução nas saídas disponíveis, sem capturar o microfone. Para validar a rota completa, use o teste de microfone do app de chamada, alterne entre Natural e Grave e confirme que o sinal cessa ao desativar o microfone.

## Funcionamento

### Painel de sons

No menu do Fonia, abra **Painel de sons → Importar sons…** e selecione arquivos de áudio locais mono ou estéreo. Cada clipe ganha um botão, um volume, um grupo e um atalho opcional, e fica copiado na biblioteca do Fonia. Se o nome já existir, escolha substituir ou manter os dois. A busca filtra por nome ou grupo. Vários clipes tocam ao mesmo tempo; clicar de novo reinicia só aquele clipe. Sem uma chamada ativa, a prévia sai no monitor ou na saída padrão, mesmo sem BlackHole. Com o microfone ativo, os sons entram no mesmo mix da voz e seguem o destino escolhido em **Enviar para**. Fechar o painel não interrompe os clipes. O menu de contexto remove a cópia da biblioteca, preservando o original, renomeia, define o grupo e também define ou tira o atalho. Um atalho repetido é recusado. Esc cancela a gravação do atalho.

Com BlackHole 2ch ativo no sistema, **Ajustes → Microfone para chamadas → Remover BlackHole 2ch…** abre o desinstalador oficial após confirmação. Isso remove a interface de todos os aplicativos e pode interromper áudio em andamento. Instalação e remoção verificam SHA-256, assinatura do editor e notarização/Gatekeeper antes de abrir o pacote. Consulte [distribuição e revisão de versões](release/README.md).

`Fonia.swift` apresenta os controles SwiftUI. `Audio.m` observa a lista de dispositivos, a saída padrão e os processos em reprodução, e usa taps privados do Core Audio. Ao reduzir um aplicativo, o Fonia silencia o caminho original e reproduz as amostras estéreo com o ganho escolhido na saída daquele app. Não salva amostras. Soltar o controle em 100% libera o tap; enquanto o controle ainda está sendo arrastado em 100%, o tap permanece. O botão de alto-falante silencia o app e, no segundo clique, restaura o volume anterior. O menu de cada linha escolhe a saída; se o dispositivo sumir, a reprodução volta para a saída do Mac e a escolha fica guardada. Em **Ajustes → Geral**, **Lembrar volume por aplicativo** reaplica os níveis quando os apps voltam a tocar. Desativar a opção apaga os níveis salvos. **Abaixar outros apps enquanto você fala** vem ligado e só reduz os outros apps enquanto há voz no microfone, não apenas porque o microfone está aberto. O app da chamada e os aplicativos marcados em **Não abaixar** ficam no volume escolhido. O volume guardado é o que você escolheu, antes dessa redução.

Se o Fonia encerrar com apps ainda atenuados, a abertura seguinte remove apenas os taps e agregados criados por ele. O ajuste geral altera a saída do sistema. Uma saída que não declara volume geral mostra o nome do dispositivo e deixa o controle no próprio aparelho. Aplicativos recentes continuam na lista sem áudio, com o volume guardado. **Solo** deixa só aquele aplicativo no volume escolhido, sem alterar o valor guardado dos outros. Em **Ajustes → Geral**, escolha o app da chamada e quem mais não deve abaixar. **Ajustes → Perfis** guarda rotas, volumes, voz, tom e essas exclusões. Em **Ajustes → Atualização**, **Procurar atualização** consulta o GitHub. **Baixar e instalar** confere o SHA-256 e substitui a cópia em Aplicativos. Uma instalação notarizada não é trocada por um ZIP ad hoc.

## Verificação

Para investigar um painel deslocado ou uma saída sem ajuste de volume, rode `make diagnostics` no Mac afetado com a saída selecionada. Para capturar também a posição do painel, execute `sleep 5 && build/mixer-diagnostics` e abra o menu do Fonia dentro desses cinco segundos. O diagnóstico informa a escala e a posição das telas, as janelas visíveis do Fonia e quais controles de volume a saída declara ajustáveis; não muda o volume. Compare com uma captura que inclua tanto o ícone da barra quanto o painel.

`make check` compila o app, verifica o bundle e testa a atenuação e o silêncio com amostras conhecidas, usando o mesmo callback do app. Para validar áudio no hardware:

1. Reproduza sons diferentes em dois apps. Abra o mixer e confirme as duas fontes.
2. Reduza uma a zero. A outra deve continuar tocando. Volte a 50% e depois a 100%.
3. Ajuste o controle geral em uma saída compatível. Confira a mudança no controle de volume do macOS.
4. Com um app atenuado, troque a saída padrão e confira a reprodução na nova saída. Pelo menu da linha, envie um app para outra saída e volte para **Saída do Mac**. Encerre o Fonia e confirme que o volume individual volta ao original.
5. Ative a voz com o monitor em um dispositivo diferente do destino da chamada e confira o nome desse dispositivo no painel. Fale e confirme que os outros apps abaixam e voltam depois do silêncio. Toque dois sons com a voz ativa, feche o painel de sons e confirme que os clipes continuam.
