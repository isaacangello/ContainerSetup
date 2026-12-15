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
3. instala/atualiza Podman, inicia a máquina e valida o `win-sshproxy.exe` e o named pipe `podman-machine-default`;
4. se o socket local do Podman ficou obsoleto, para a máquina, remove somente esse socket temporário e recria o API forwarding;
5. instala a build corrigida temporária enquanto a issue `#292` estiver aberta; após o encerramento da issue, só volta à oficial quando existir uma release oficial posterior à `7.2.1`;
6. fecha o Container Desktop, configura a área **Registries** e reabre o app;
7. atualiza `registries.conf` no Podman machine por *read-modify-write*, preservando as demais opções e criando backup;
8. testa busca qualificada e não qualificada no Docker/Podman e o acesso real ao GHCR.

## Recuperação do API forwarding do Podman

Uma atualização do Podman pode encerrar o `win-sshproxy.exe` enquanto a máquina continua marcada como `running`. Nesse estado, o CLI funciona por SSH, mas o Container Desktop mostra `Connection timed out` porque o named pipe `podman-machine-default` não existe.

O script detecta essa condição e recupera o endpoint com segurança:

1. para a máquina Podman;
2. remove somente o socket local obsoleto `podman-machine-default-api.sock` dentro de `%TEMP%\podman` — esse arquivo é um reparse point AF_UNIX temporário, não contém imagens nem dados da VM;
3. inicia a máquina novamente;
4. exige que o processo `win-sshproxy.exe` e o named pipe estejam ativos.

A ação `Status` também mostra o estado do API forwarding. A correção pode ser executada isoladamente com:

```powershell
.\ContainerSetup.ps1 -Action Podman
```

## Recuperação do Docker CLI

Se o `winget` mostrar `Docker.DockerCLI` como instalado, mas `docker.exe` ou `dockerd.exe` estiverem ausentes, o pacote portable está incompleto. Repare-o em um PowerShell **não administrativo**; o `winget` rejeita reinstalar pacotes de usuário a partir de um processo administrativo:

```powershell
winget install --exact --id Docker.DockerCLI --force --accept-package-agreements --accept-source-agreements
```

Depois execute novamente a ação desejada do `ContainerSetup.ps1`. A instalação do Container Desktop não é removida nem modificada por esse reparo.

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
ghcr.io
```

Registries já existentes, como `docker_reg`, são preservados, assim como as propriedades dos JSONs que não são alteradas por esta ação. O nome incorreto `ghrc.io`, usado em uma configuração anterior, é removido durante a migração para `ghcr.io`.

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
5. Escolha `docker.io` ou `quay.io` para pesquisar no catálogo;
6. Digite a imagem e clique em `Search`.

O `ghcr.io` fica configurado para acesso e pull de imagens conhecidas, mas não deve ser usado como origem da busca de catálogo: o GHCR não expõe esse endpoint publicamente.

Observação: o script não cria mais conexões duplicadas `Docker Engine` e `Podman Engine`, porque elas podem esgotar as instâncias do named pipe e travar a interface.

A lista de registries usada pelo Podman é:

```text
docker.io
ghcr.io
quay.io
```

O Podman machine recebe `~/.config/containers/registries.conf` com:

```toml
unqualified-search-registries = ["docker.io", "ghcr.io", "quay.io"]
```

O `ghcr.io` é o endereço oficial do GitHub Container Registry. O acesso para consultar e puxar imagens funciona, mas o GHCR não oferece um catálogo público compatível com `podman search`; por isso, a busca na interface pode não listar imagens do GHCR. Essa limitação gera somente um aviso e não invalida Docker Hub ou Quay.io.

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

O script faz backup `.bak-AAAAMMDD-HHMMSS` antes de alterar esses JSON e restaura os arquivos anteriores se alguma etapa falhar. No Podman machine, o arquivo anterior fica preservado como:

```text
~/.config/containers/registries.conf.bak-AAAAMMDD-HHMMSS
```

A alteração do `registries.conf` é atômica e modifica somente `unqualified-search-registries`. Tabelas `[[registry]]`, mirrors, aliases, policies, credential helpers e outras opções existentes são preservadas.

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

A release é uma **prerelease** temporária e pode ser movida pelo mantenedor do fork. O executável é um binário de teste local e não está assinado digitalmente; a confiança no artefato é baseada nos hashes fixados abaixo e no commit exato do código:

```text
Base upstream: tag 7.2.1 (commit 829e932)
Commit do patch: 6cf90e9d4ab59bf42cab0f5aca8e664ad6dc7524
```

A instalação valida o SHA256 do ZIP e do executável:

```text
ZIP:     6596fcb4474d52b2fa4bb9243b384953a81b780c044e19bb66e76de2c8017c6a
EXE:     77882f23e449b0b9182c8bfa07d5017aee32f3704250e5ae7c1b89af119970d7
```

A pasta ativa fica identificada como build local corrigida:

```text
tools/container-desktop/versions/7.2.1-patched
```

O download é extraído em uma pasta de staging, validado e só então substitui a versão ativa; `current.txt` é atualizado depois da troca. Uma falha de download, extração ou hash mantém a versão anterior funcional.

A 7.2.1 oficial não é mantida lado a lado. Quando a issue `#292` for encerrada como concluída **e** existir uma release oficial posterior à `7.2.1`, a próxima execução do script instala essa release e remove a build temporária. Se a issue for encerrada sem uma nova release corrigida, a build temporária é mantida para não reintroduzir o defeito. Em ARM64, não existe build corrigida temporária; o script usa a release oficial e registra esse limite no log.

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