# NV Laptop-Desktop Patcher

App pra Windows que instala o driver oficial da NVIDIA em **placas "chinesas" que usam chip de notebook numa placa PCI-e de desktop**, tipo a RTX 3060 Laptop GPU vendida como "RTX 3060 12GB" no AliExpress, **sem precisar desligar a verificação de assinatura de driver do Windows**.

Você escolhe o `.exe` do driver baixado do site da NVIDIA, clica em **Avançar**, e ele faz o resto.

<p align="center">
  <img src="docs/img/tela-inicial.png" width="32%" alt="Tela inicial: placa detectada e escolha do driver">
  <img src="docs/img/preparando.png" width="32%" alt="Preparando o driver: lista de etapas com progresso">
  <img src="docs/img/pronto.png" width="32%" alt="Pronto: driver preparado e assinado">
</p>

## O problema

Essas placas aparecem no Windows com um ID como este:

```
PCI\VEN_10DE&DEV_2520&SUBSYS_000010DE
          │        │        └─ quem fez a placa (000010DE = "genérico", ninguém registrou)
          │        └────────── o chip (2520 = RTX 3060 Laptop GPU)
          └─────────────────── NVIDIA
```

O driver da NVIDIA só instala se esse ID exato estiver listado num dos arquivos `.inf` do pacote. Os INFs de notebook têm o chip 2520, mas cada um com o `SUBSYS` de um fabricante de notebook (ASUS, Lenovo, Dell...). O `SUBSYS_000010DE` dessas placas adaptadas não está em nenhum. Resultado: *"O driver gráfico da NVIDIA não é compatível com esta versão do Windows / não encontrou hardware compatível"*.

O jeito manual era:

1. extrair o driver;
2. abrir um INF de notebook (por exemplo o `nvami.inf`) e copiar a linha da tua placa trocando o `SUBSYS`;
3. reiniciar o PC com **F7 (desativar imposição de assinatura de driver)**, porque mexer no INF invalida a assinatura digital do pacote;
4. instalar.

Toda atualização de driver, tudo de novo.

## O que o app faz

1. **Extrai** o driver (usa o 7-Zip).
2. **Adiciona tua placa no INF**, do mesmo jeito que se faz na mão.
3. **Gera um catálogo novo** (o arquivo `.cat` com os hashes do pacote) e **assina com um certificado criado no teu PC**, que o Windows passa a considerar confiável.
4. **Registra o catálogo original da NVIDIA/Microsoft** no Windows, pra que os drivers do kernel (`.sys`, que não foram tocados) continuem com a assinatura oficial.
5. **Abre o instalador da NVIDIA**, e você instala normalmente, como numa placa de desktop qualquer.

A parte interessante, de **por que isso dispensa o F7**, está explicada passo a passo em **[docs/COMO-FUNCIONA.md](docs/COMO-FUNCIONA.md)**. Se você quer fazer algo parecido pra outra placa, ou só entender como a assinatura de drivers funciona no Windows, comece por lá.

## Como usar

**Precisa de:** Windows 10 ou 11 64-bit e o [7-Zip](https://www.7-zip.org/) instalado.

1. Baixe o `NV-Laptop-Desktop-Patcher.exe` na página de [Releases](../../releases/latest). O .exe não tem assinatura digital, então o SmartScreen pode avisar na primeira vez: "Mais informações" → "Executar assim mesmo". Se preferir, [compile você mesmo](#compilar).
2. Baixe o driver no [site da NVIDIA](https://www.nvidia.com/pt-br/drivers/). Tanto faz a versão desktop ou notebook: hoje o pacote é praticamente o mesmo.
3. Abra o app. Ele pede permissão de administrador, porque precisa mexer nos certificados do Windows.
4. Confira se a placa foi detectada, escolha o `.exe` do driver e clique em **Avançar**.
5. Quando abrir o instalador da NVIDIA, siga normalmente.

A extração fica numa pasta `<nome-do-driver>_patcher` ao lado do `.exe` baixado (uns 3 GB). Depois de instalar, pode apagar.

### Se o Windows recusar mesmo assim

No menu **Ferramentas → Plano B**, o app reinicia o PC direto no menu de inicialização. Lá você aperta **7** pra desligar a verificação de assinatura só naquele boot. É o jeito antigo, só que mais rápido. Depois, abra o app de novo e escolha o mesmo driver: ele reaproveita a pasta já preparada.

## Outras placas

O app não é só pra 3060. Ele funciona com qualquer placa NVIDIA cujo **chip** apareça em algum INF do driver, que é o caso de praticamente todo chip de notebook.

1. **Descubra o ID da tua placa:** Gerenciador de Dispositivos → tua placa → Propriedades → Detalhes → *IDs de hardware*. Use a linha no formato `PCI\VEN_10DE&DEV_xxxx&SUBSYS_xxxxxxxx`. O app tenta descobrir sozinho.
2. **Em Opções avançadas**, confira o *Hardware ID* e, se quiser, o *INF alvo*. Se o INF escolhido não tiver o teu chip, o app procura outro que tenha.

O que **não** dá pra resolver assim: chip que não existe em nenhum INF (engenharia, versões de mineração com ID próprio etc.). Aí não é só questão de ID: o driver simplesmente não conhece o chip.

## Desfazer

**Ferramentas → Remover certificado e catálogos** tira do Windows tudo que o app colocou: o certificado, a chave privada e os catálogos registrados. O driver já instalado continua funcionando.

## Segurança: o que esse certificado significa

O app cria um certificado de assinatura de código e coloca ele como **confiável na máquina**. Na prática, qualquer coisa assinada com ele seria aceita pelo Windows como "de fornecedor confiável". Por isso:

- a chave privada é criada como **não exportável** e fica no repositório de certificados da máquina, que só o administrador acessa;
- o certificado só serve pra **assinatura de código**;
- dá pra remover tudo com um clique (veja acima).

Quem já é administrador no teu PC poderia fazer coisa pior de qualquer jeito, então o risco extra é pequeno. Mas é bom saber que ele existe. Detalhes em [docs/COMO-FUNCIONA.md](docs/COMO-FUNCIONA.md#o-certificado-e-a-seguran%C3%A7a).

## Status

- [x] Patch do INF, geração e assinatura do catálogo testados com o driver 610.88 (RTX 3060 Laptop, `SUBSYS_000010DE`).
- [x] Conferido com `signtool`: o catálogo novo cobre o INF modificado e os `.sys`, e o catálogo original rejeita o INF modificado.
- [ ] Instalação de ponta a ponta com Secure Boot ligado e sem F7. **Ainda não confirmado.** Se você testar, abre uma issue contando como foi!

## Compilar

Não precisa de Visual Studio: o compilador C# vem junto com o Windows.

```powershell
powershell -ExecutionPolicy Bypass -File build.ps1
```

| Arquivo | O que é |
|---|---|
| `NvLaptopDesktopPatcher.ps1` | Todo o trabalho: extrair, mexer no INF, catálogo, assinatura. Roda sozinho também. |
| `src/App.cs` | A janela (WPF). Roda o script acima em segundo plano e mostra o progresso. |
| `src/MainWindow.xaml` | O layout da janela. |
| `build.ps1` | Desenha o ícone e compila tudo num `.exe` só. |

O script funciona sem a interface:

```powershell
powershell -ExecutionPolicy Bypass -File NvLaptopDesktopPatcher.ps1 -DriverPath "C:\Downloads\610.88-desktop-win10-win11-64bit-international-dch-whql.exe" -Install
```

## Aviso

Projeto pessoal, sem nenhuma ligação com a NVIDIA ou a Microsoft. "NVIDIA" e "GeForce" são marcas da NVIDIA Corporation. O app não distribui nenhum arquivo da NVIDIA: ele modifica, no teu PC, o driver que você mesmo baixou. Use por tua conta e risco.

Licença: [MIT](LICENSE).
