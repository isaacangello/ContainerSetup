# ContainerSetup

Ferramenta em PowerShell + WinForms para instalar, configurar, reiniciar e desinstalar:

- Docker Engine / Docker CLI nativo do Windows
- Podman no Windows
- Container Desktop a partir do GitHub Releases

Projeto para rodar no Windows, sem depender de Docker Desktop.

## Local

```text
C:\Codigos\ContainerSetup
```

## Uso

Execute:

```bat
ContainerSetup.bat
```

Ou direto pelo PowerShell:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\ContainerSetup.ps1 -Action Gui
```

Para console:

```powershell
.\ContainerSetup.ps1 -Action Help
.\ContainerSetup.ps1 -Action Check
.\ContainerSetup.ps1 -Action Docker
.\ContainerSetup.ps1 -Action Podman
.\ContainerSetup.ps1 -Action ContainerDesktop
.\ContainerSetup.ps1 -Action Registries
.\ContainerSetup.ps1 -Action Restart
.\ContainerSetup.ps1 -Action Uninstall -Target Docker,Podman
```

## Ação Registries

A ação `Registries` faz o fluxo completo:

1. instala/atualiza Docker CLI;
2. registra e inicia o serviço Docker;
3. instala/atualiza Podman e inicia a máquina Podman;
4. instala/atualiza Container Desktop pelo GitHub;
5. fecha o Container Desktop, configura a área **Registries** e reabre o app;
6. testa busca de imagens no Docker e no Podman.

## Área Registries

No Container Desktop atual, a busca de imagens fica na área:

```text
Registries
```

A gaveta chama:

```text
Search images
```

O script prepara as conexões e os registries padrão:

```text
docker.io
quay.io
```

Credenciais de registry não são salvas pelo script.

Na versão 7.2.1, o botão de busca fica em:

```text
Images → Search online
```

Passos:

1. Abra `Container Desktop`;
2. Conecte `System Docker` e `System Podman`;
3. Vá para `Images`;
4. Clique em `Search online`;
5. Escolha `docker.io` ou `quay.io`;
6. Digite `hello-world` e clique em `Search`.

Observação: o script não cria mais conexões duplicadas `Docker Engine` e `Podman Engine`, porque elas podem esgotar as instâncias do named pipe e travar a interface.

## Onde o script grava

Logs:

```text
C:\Codigos\ContainerSetup\logs\container-setup.log
```

Container Desktop baixado do GitHub:

```text
C:\Codigos\ContainerSetup\tools\container-desktop\versions\<versao>
C:\Codigos\ContainerSetup\tools\container-desktop\current.txt
```

A versão do GitHub também cria um registro de desinstalação para aparecer em:

```text
Painel de Controle > Programas e Recursos
Configurações > Aplicativos > Aplicativos e recursos
```

Nome exibido:

```text
Container Desktop (GitHub)
```

O desinstalador do ARP remove somente a versão do GitHub e o registro do ARP.

Para remover a versão da Microsoft Store sem apagar a do GitHub:

```powershell
.\ContainerSetup.ps1 -Action Uninstall -Target ContainerDesktopStore
```

Para remover as duas versões do Container Desktop:

```powershell
.\ContainerSetup.ps1 -Action Uninstall -Target ContainerDesktop
```

Configuração do Container Desktop:

```text
%APPDATA%\container-desktop\registries.json
%APPDATA%\container-desktop\user-settings.json
```

O script faz backup `.bak-AAAAMMDD-HHMMSS` antes de alterar esses JSON.

## Container Desktop

Fonte padrão:

```text
https://github.com/iongion/container-desktop/releases
```

Para usar a Microsoft Store:

```powershell
.\ContainerSetup.ps1 -Action ContainerDesktop -ContainerDesktopSource Store
```

## Segurança

- Nenhuma credencial é gravada pelo script.
- Nenhum endpoint TCP é aberto.
- O Docker usa o named pipe padrão do Windows.
- O grupo do pipe pode ser alterado com `-PipeGroup`.
- A desinstalação não apaga imagens, volumes ou dados de container.

## Branchs

- `main`: estável
- `develop`: trabalho em andamento