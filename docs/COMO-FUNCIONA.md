# Como funciona (e como fazer pra outra placa)

Este guia explica o que o app faz por baixo dos panos, principalmente **como instalar um driver com o INF modificado sem desligar a verificação de assinatura**. A ideia é que dê pra entender e repetir com outra placa, até na mão, sem o app.

- [1. Como o Windows escolhe um driver](#1-como-o-windows-escolhe-um-driver)
- [2. O pacote da NVIDIA por dentro](#2-o-pacote-da-nvidia-por-dentro)
- [3. Colocando a placa no INF](#3-colocando-a-placa-no-inf)
- [4. Por que isso quebra a assinatura](#4-por-que-isso-quebra-a-assinatura)
- [5. As duas verificações de assinatura](#5-as-duas-verificações-de-assinatura)
- [6. A solução, passo a passo](#6-a-solução-passo-a-passo)
- [7. O certificado e a segurança](#o-certificado-e-a-segurança)
- [8. Fazendo na mão](#8-fazendo-na-mão)
- [9. Plano B: F7 e modo de teste](#9-plano-b-f7-e-modo-de-teste)
- [10. Problemas comuns](#10-problemas-comuns)

---

## 1. Como o Windows escolhe um driver

Todo dispositivo PCI se apresenta com uma lista de **IDs de hardware**, do mais específico pro mais genérico. A minha placa, por exemplo:

```
PCI\VEN_10DE&DEV_2520&SUBSYS_000010DE&REV_A1   <- mais específico
PCI\VEN_10DE&DEV_2520&SUBSYS_000010DE
PCI\VEN_10DE&DEV_2520&CC_030000
PCI\VEN_10DE&DEV_2520&CC_0300                   <- mais genérico
```

- `VEN_10DE`: fabricante do chip (NVIDIA).
- `DEV_2520`: qual chip (RTX 3060 Laptop GPU, o GA106 de notebook).
- `SUBSYS_000010DE`: quem fabricou a **placa**. Notebooks têm o ID do fabricante (ASUS é `xxxx1043`, por exemplo). Essas placas adaptadas vêm com o "genérico" `0000` + `10DE`.

O Windows procura nos arquivos `.inf` de todos os drivers disponíveis uma linha que aceite algum desses IDs. A NVIDIA só lista IDs completos, com `SUBSYS`, pros chips de notebook. Então, sem a linha exata, nada combina.

> **Dica:** pra ver os IDs da tua placa, vá em Gerenciador de Dispositivos → placa → Propriedades → Detalhes → "IDs de hardware". Ou rode no PowerShell:
> ```powershell
> Get-PnpDevice -Class Display | % { $_.FriendlyName; (Get-PnpDeviceProperty -InstanceId $_.InstanceId DEVPKEY_Device_HardwareIds).Data }
> ```

## 2. O pacote da NVIDIA por dentro

O `.exe` que se baixa no site é só um arquivo **7-Zip auto-extraível**. Extraindo (`7z x driver.exe -opasta`), o que importa fica em `Display.Driver\`:

```
Display.Driver\
  nv_dispi.inf     <- placas de desktop
  nvami.inf        <- um INF por grupo de fabricantes de notebook
  nvxii.inf        <-   (no nvami, por exemplo, estão os notebooks ASUS)
  ...              <-   vários outros
  NV_DISP.CAT      <- UM catálogo para todos os INFs e arquivos
  nvlddmkm.sys     <- o driver de kernel de verdade
  ... centenas de DLLs
```

Os INFs são só "listas de quem pode usar o driver e com que configuração". Os binários são os mesmos pra todos.

## 3. Colocando a placa no INF

Dentro de cada INF, as placas suportadas ficam em seções de modelos, uma por versão de Windows:

```ini
[NVIDIA_Devices.NTamd64.10.0...17134]
...
%NVIDIA_DEV.2520.101C.1043% = Section097, PCI\VEN_10DE&DEV_2520&SUBSYS_101C1043
%NVIDIA_DEV.2520.104C.1043% = Section097, PCI\VEN_10DE&DEV_2520&SUBSYS_104C1043
```

Lendo a linha:

- `%NVIDIA_DEV.2520.101C.1043%`: o nome que vai aparecer no Windows, definido lá embaixo em `[Strings]` como `"NVIDIA GeForce RTX 3060 Laptop GPU"`;
- `Section097`: qual "receita" de instalação usar (arquivos, registro, configurações);
- `PCI\VEN_10DE&DEV_2520&SUBSYS_101C1043`: o ID que essa linha aceita.

O truque é **copiar uma linha do mesmo chip e trocar só o SUBSYS**, em todas as seções onde o chip aparece:

```diff
 [NVIDIA_Devices.NTamd64.10.0...17134]
+%NVIDIA_DEV.2520.101C.1043% = Section097, PCI\VEN_10DE&DEV_2520&SUBSYS_000010DE
 %NVIDIA_DEV.2520.101C.1043% = Section097, PCI\VEN_10DE&DEV_2520&SUBSYS_101C1043
```

Assim a placa adaptada recebe exatamente a mesma configuração de uma 3060 Laptop de verdade. No código, isso é a função `Add-HwidToInf` em [`NvLaptopDesktopPatcher.ps1`](../NvLaptopDesktopPatcher.ps1).

> **Por que um INF de notebook e não o de desktop (`nv_dispi.inf`)?** Porque o chip é de notebook (`DEV_2520`). As "receitas" de desktop são pensadas pra outros chips (a 3060 desktop é `DEV_2503`/`2504`). Usar a seção de um notebook com o mesmo chip é o mais próximo do que a NVIDIA testou.

## 4. Por que isso quebra a assinatura

Driver no Windows não é assinado arquivo por arquivo. Quem é assinado é o **catálogo** (`NV_DISP.CAT`): uma lista com o hash de cada arquivo do pacote, INFs inclusive, e uma assinatura digital da Microsoft (WHQL) em cima dessa lista.

Mudou uma vírgula no INF, o hash dele muda e não bate mais com o catálogo. O Windows recusa o pacote com:

> *O hash deste arquivo não está presente no catálogo especificado. O arquivo provavelmente está corrompido ou foi adulterado.*

Não dá pra "consertar" o catálogo original, porque só a Microsoft consegue assiná-lo. Daí vinha a necessidade do F7.

## 5. As duas verificações de assinatura

Este é o pulo do gato. O Windows confere assinatura em **dois momentos diferentes, com regras diferentes**:

| | **Instalação** (PnP) | **Carregamento no kernel** (Code Integrity) |
|---|---|---|
| Quando | ao instalar o pacote do driver | toda vez que o `.sys` é carregado |
| O que confere | todos os arquivos do pacote contra o catálogo | só os binários de kernel (`.sys`) |
| Quem pode assinar | **qualquer certificado em que a máquina confie** (Raiz Confiável + Fornecedor Confiável) | **só a Microsoft** (no Windows 10 1607+ com Secure Boot) |

O F7 desliga as duas de uma vez. Mas olha o detalhe: **a gente só mudou o INF**, que só importa na primeira verificação. O `nvlddmkm.sys` e os outros binários continuam idênticos aos que a Microsoft assinou.

Então dá pra resolver cada verificação do seu jeito:

- **Instalação:** gerar um catálogo novo (com o hash do INF modificado) e assinar com um certificado nosso, marcado como confiável na máquina.
- **Kernel:** não precisa fazer nada, porque os `.sys` são os originais. Por garantia, o app também registra o catálogo original da Microsoft no banco de catálogos do Windows (`C:\Windows\System32\CatRoot`), assim o kernel com certeza acha a assinatura Microsoft pros hashes dos `.sys`. (O `nvlddmkm.sys` ainda tem uma assinatura embutida no próprio arquivo.)

## 6. A solução, passo a passo

O que o app faz, em ordem (função `Invoke-Patch`):

1. **Extrai** o `.exe` com o 7-Zip.
2. **Guarda uma cópia** do INF e do `NV_DISP.CAT` originais em `_patcher_backup\`. Assim, se rodar de novo, ele começa do zero.
3. **Modifica o INF** como na seção 3.
4. **Gera um catálogo novo** com o hash de todos os arquivos de `Display.Driver\`. Normalmente isso se faz com o `makecat.exe` ou o `inf2cat.exe`, que vêm no Windows SDK/WDK (vários GB). Mas o `makecat` é só uma casca em volta de funções do `wintrust.dll`, que já existe em todo Windows. O script escreve o mesmo arquivo de definição (`.cdf`) e chama essas funções direto:
   ```ini
   [CatalogHeader]
   Name=NV_DISP.CAT
   CatalogVersion=2
   HashAlgorithms=SHA256
   CATATTR1=0x10010001:OSAttr:2:10.0
   [CatalogFiles]
   <hash>nvami.inf=C:\...\Display.Driver\nvami.inf
   <hash>nvlddmkm.sys=C:\...\Display.Driver\nvlddmkm.sys
   ...
   ```
5. **Cria um certificado** (só na primeira vez), coloca a parte pública em *Autoridades de Certificação Raiz Confiáveis* e *Fornecedores Confiáveis* da máquina, e **assina o catálogo** com `Set-AuthenticodeSignature`.
6. **Confere**: tirando o INF, todo hash do catálogo novo tem que existir no catálogo original da Microsoft. Se não bater, alguma coisa no pacote não é original, e o app avisa.
7. **Registra o catálogo original** no Windows (`CryptCATAdminAddCatalog`) com o nome `nvldp_<versão>.cat`.
8. **Abre o `setup.exe`** da NVIDIA. O instalador encontra a placa no INF e o Windows aceita o pacote porque confia no certificado.

## O certificado e a segurança

Colocar um certificado em "Raiz Confiável" + "Fornecedor Confiável" significa: **qualquer driver ou programa assinado com essa chave vai ser aceito como confiável neste PC**. É por isso que o app:

- cria a chave como **não exportável** (`-KeyExportPolicy NonExportable`), dentro do repositório de certificados da **máquina**, que só o administrador usa;
- cria o certificado só pra **assinatura de código**;
- usa sempre o mesmo certificado, em vez de encher o Windows de certificados novos a cada atualização;
- tem um botão pra **remover tudo** (Ferramentas → Remover certificado e catálogos), ou na linha de comando:
  ```powershell
  .\NvLaptopDesktopPatcher.ps1 -RemoveTrust
  ```

Pra conferir o que existe, abra `certlm.msc` e procure por *NV Laptop-Desktop Patcher* em *Pessoal*, *Autoridades de Certificação Raiz Confiáveis* e *Fornecedores Confiáveis*.

Quem já tem acesso de administrador ao PC conseguiria fazer o mesmo (ou pior) de qualquer jeito, então o risco extra é pequeno. Mas é uma troca que você deve fazer sabendo.

## 8. Fazendo na mão

Sem o app, só com o PowerShell (como administrador) e o Windows SDK (`makecat`/`signtool`) instalado:

```powershell
# 1. extrair
7z x 610.88-desktop-win10-win11-64bit-international-dch-whql.exe -oC:\nv

# 2. editar C:\nv\Display.Driver\nvami.inf (seção 3 deste guia)

# 3. certificado confiável (uma vez só)
$cert = New-SelfSignedCertificate -Type CodeSigningCert -Subject "CN=Meu driver local" `
          -CertStoreLocation Cert:\LocalMachine\My -KeyExportPolicy NonExportable
foreach ($loja in 'Root','TrustedPublisher') {
    $s = New-Object Security.Cryptography.X509Certificates.X509Store($loja,'LocalMachine')
    $s.Open('ReadWrite'); $s.Add([Security.Cryptography.X509Certificates.X509Certificate2]::new($cert.RawData)); $s.Close()
}

# 4. guardar o catálogo original e gerar um novo (o inf2cat do WDK faz isso a partir do INF)
Copy-Item C:\nv\Display.Driver\NV_DISP.CAT C:\nv\NV_DISP.original.cat
inf2cat /driver:C:\nv\Display.Driver /os:10_X64      # ou makecat com um .cdf como na seção 6

# 5. assinar
Set-AuthenticodeSignature C:\nv\Display.Driver\NV_DISP.CAT -Certificate $cert -HashAlgorithm SHA256

# 6. instalar
C:\nv\setup.exe
```

O script [`NvLaptopDesktopPatcher.ps1`](../NvLaptopDesktopPatcher.ps1) faz tudo isso sem precisar do SDK. Ele é bem comentado, então dá pra ler como receita.

## 9. Plano B: F7 e modo de teste

Se por algum motivo o Windows não aceitar:

- **F7 (um boot só):** Configurações → Sistema → Recuperação → Inicialização avançada → Solução de problemas → Opções avançadas → Configurações de inicialização → Reiniciar → **7**. O app faz o atalho disso com `bcdedit /set {current} onetimeadvancedoptions on` + reinício. Vale só até o próximo reinício, mas o driver instalado continua funcionando depois.
- **Modo de teste (`bcdedit /set testsigning on`):** liga de vez, mas exige **Secure Boot desligado** e deixa uma marca d'água na tela. Não recomendo.

## 10. Problemas comuns

| Sintoma | O que significa |
|---|---|
| "Nenhum INF desse driver tem entradas para PCI\VEN_10DE&DEV_xxxx" | O chip da tua placa não existe nesse driver. Confira o ID, ou tente outra versão do driver. |
| Aviso "N hashes diferem do catálogo original" | Algum arquivo além do INF não é o original. Baixe o driver de novo, do site da NVIDIA. |
| "Catálogo assinado mas o Windows não confia" | O certificado não entrou em Raiz/Fornecedor Confiável. Rode o app como administrador. |
| O instalador da NVIDIA diz que não achou hardware compatível | Confira em *Opções avançadas* se o Hardware ID é mesmo o da tua placa. |
| Instalou, mas o Gerenciador de Dispositivos mostra erro (Código 52) | O kernel recusou a assinatura de algum `.sys`. Use o Plano B e **abra uma issue** com o log. |

O log completo fica em `C:\ProgramData\NvLaptopDesktopPatcher\patcher.log`.
