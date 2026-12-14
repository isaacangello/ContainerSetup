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
4. instala a build corrigida temporária enquanto a issue `#292` estiver aberta, ou a release oficial depois que ela for encerrada;
5. fecha o Container Desktop, configura a área **Registries** e reabre o app;
6. grava `registries.conf` no Podman machine, fazendo backup do arquivo anterior;
7. testa busca de imagens no Docker e no Podman.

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
ghrc.io
```

Registries já existentes, como `docker_reg`, são preservados, assim como as propriedades dos JSONs que não são alteradas por esta ação.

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
5. Escolha `docker.io`, `quay.io` ou `ghrc.io`;
6. Digite a imagem e clique em `Search`.

Observação: o script não cria mais conexões duplicadas `Docker Engine` e `Podman Engine`, porque elas podem esgotar as instâncias do named pipe e travar a interface.

A lista de registries replica a configuração do CachyOS:

```text
docker.io
ghrc.io
quay.io
```

O Podman machine recebe `~/.config/containers/registries.conf` com:

```toml
unqualified-search-registries = ["docker.io", "ghrc.io", "quay.io"]
```

Observação: `ghrc.io` é mantido exatamente como no CachyOS. A grafia oficial do registry do GitHub é `ghcr.io`; por isso, a consulta a `ghrc.io` pode retornar `404`. Essa falha gera somente um aviso e não invalida os demais registries.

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

O script faz backup `.bak-AAAAMMDD-HHMMSS` antes de alterar esses JSON. No Podman machine, o arquivo anterior fica preservado como:

```text
~/.config/containers/registries.conf.bak-AAAAMMDD-HHMMSS
```

## Container Desktop

Fonte padrão:

```text
https://github.com/iongion/container-desktop/releases
```

Para usar a Microsoft Store:

```powershell
.\ContainerSetup.ps1 -Action ContainerDesktop -ContainerDesktopSource Store
```

## Build corrigida temporária do 7.2.1

A 7.2.1 oficial possui um defeito na tela **Images → Search online**: a busca perde a conexão proprietária do registry e o host do engine. O problema foi reportado em:

- <https://github.com/iongion/container-desktop/issues/292>

A correção mantém a associação entre registry e `connectionId`, resolve o host antes da busca e inclui testes de regressão. O patch está em:

```text
patches/container-desktop-7.2.1-registry-search.patch
```

Enquanto a issue upstream estiver **aberta**, o script instala automaticamente esta build x64 corrigida, publicada temporariamente em:

- <https://github.com/isaacangello/container-desktop/releases/tag/registry-search-fix-7.2.1>

A instalação valida o SHA256 do ZIP e do executável:

```text
ZIP:     6596fcb4474d52b2fa4bb9243b384953a81b780c044e19bb66e76de2c8017c6a
EXE:     77882f23e449b0b9182c8bfa07d5017aee32f3704250e5ae7c1b89af119970d7
```

A pasta ativa fica identificada como build local corrigida:

```text
tools/container-desktop/versions/7.2.1-patched
```

A 7.2.1 oficial não é mantida lado a lado. Quando a issue `#292` for encerrada pelo mantenedor, a próxima execução do script passa a instalar a release oficial mais recente e remove a build temporária automaticamente.

Para casos de teste, o comportamento pode ser forçado por variável de ambiente:

```powershell
$env:CONTAINER_DESKTOP_FORCE_PATCHED = '1'  # sempre usar a build corrigida
$env:CONTAINER_DESKTOP_FORCE_OFFICIAL = '1' # sempre usar a release oficial
```

A build corrigida foi validada manualmente: `docker.io` retorna resultados pela conexão Docker e `quay.io` pela conexão Podman.

## Segurança

- Nenhuma credencial é gravada pelo script.
- Nenhum endpoint TCP é aberto.
- O Docker usa o named pipe padrão do Windows.
- O grupo do pipe pode ser alterado com `-PipeGroup`.
- A desinstalação não apaga imagens, volumes ou dados de container.

## Branchs

- `main`: estável
- `develop`: trabalho em andamento