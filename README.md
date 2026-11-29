<p align="center">
  <img src="docs/images/banner.png" alt="Shellport, cliente SSH nativo para macOS" width="100%">
</p>

<p align="center">
  <a href="https://github.com/LucasrsRodrigues/Shellport/releases/latest"><b>Baixar o .dmg</b></a> ·
  macOS 15 ou mais novo · Apple silicon e Intel · GPL-3.0
</p>

O **Shellport** é um cliente SSH para macOS escrito em Swift e SwiftUI. Ele junta o jeito de organizar servidores de apps como o Termius com a leveza de um app nativo: abre na hora, usa pouca memória e se integra ao Keychain, ao Touch ID e ao Secure Enclave do Mac.

<p align="center">
  <img src="docs/images/hosts.png" alt="Hosts em cards, agrupados, com status e latência" width="100%">
</p>

## O que ele faz

- **Hosts em cards:** grupos, tags, cores e favoritos, com status online/offline e latência. Busca instantânea com ⌘K. Importa o seu `~/.ssh/config` (incluindo `ProxyJump`) sem nunca alterar o arquivo.
- **Terminal de verdade:** SwiftTerm desenhado na GPU, abas nativas e painéis divididos (⌘D, ⇧⌘D), temas claro e escuro.
- **SFTP ao lado do terminal:** navegar, enviar arrastando do Finder, baixar, renomear, apagar e editar um arquivo remoto no seu editor.
- **Snippets:** comandos salvos com variáveis `{{nome}}`, inseridos na sessão (⇧⌘S) ou executados em vários hosts de uma vez, com a saída de cada um. Hosts de produção pedem confirmação.
- **Túneis:** port forwarding local (`-L`), remoto (`-R`) e SOCKS5 (`-D`), salvos por host e ligados junto com a sessão.
- **Chaves:** importa as do `~/.ssh` para o Keychain, gera Ed25519, ECDSA, RSA 4096 ou **Secure Enclave** (a chave nasce no chip e nunca sai dele) e instala a chave pública nos servidores, como o `ssh-copy-id`.
- **De qualquer app:** ícone na barra de menus com sessões, favoritos e túneis; **⌃⌥Espaço** abre uma busca flutuante; **⌃⌥1…9** conectam nos favoritos.
- **Compatível com o seu setup:** ssh-agent (1Password, Secretive), `known_hosts` do OpenSSH, chaves RSA com `rsa-sha2-256/512`.

| Terminal com painéis | SFTP |
|---|---|
| ![Terminal dividido](docs/images/terminal.png) | ![Painel SFTP](docs/images/sftp.png) |

| Túneis | Snippet em vários hosts |
|---|---|
| ![Túneis](docs/images/tunnels.png) | ![Snippet executado em vários hosts](docs/images/snippets-batch.png) |

| ⌃⌥Espaço de qualquer app | Barra de menus |
|---|---|
| ![Busca flutuante](docs/images/launcher.png) | ![Barra de menus](docs/images/menubar.png) |

## Instalação

1. Baixe o `Shellport-<versão>.dmg` na página de [Releases](https://github.com/LucasrsRodrigues/Shellport/releases/latest).
2. Abra o `.dmg` e arraste o **Shellport** para **Aplicativos**.
3. Na primeira vez, o macOS bloqueia a abertura (veja abaixo).

### Por que o macOS avisa na primeira vez

O Shellport ainda não é assinado com um certificado Developer ID nem notarizado pela Apple (isso exige a conta paga do Apple Developer Program). O app é assinado localmente ("ad-hoc"), então o Gatekeeper mostra que não consegue verificá-lo. Para liberar:

1. Abra o Shellport uma vez e feche o aviso.
2. Vá em **Ajustes do Sistema → Privacidade e Segurança**, role até o aviso sobre o Shellport e clique em **Abrir Mesmo Assim**.

Ou, pelo Terminal:

```bash
xattr -dr com.apple.quarantine /Applications/Shellport.app
```

Confira o arquivo baixado com o `.sha256` publicado junto:

```bash
shasum -a 256 -c Shellport-0.1.1.dmg.sha256
```

## Segurança

- **Segredos só no Keychain do macOS.** Senhas e chaves privadas nunca vão para o banco do app nem para o disco em texto. O banco guarda apenas nomes, tipos e fingerprints.
- **Touch ID** antes de usar uma chave ou senha salva (a cada conexão ou uma vez por sessão do app), e bloqueio do app por inatividade ou junto com a tela do Mac.
- **Secure Enclave:** a chave privada é criada no chip e não pode ser copiada nem exportada; cada uso pede Touch ID. Só funciona no Mac em que foi criada.
- **Fingerprint conferido** como o OpenSSH faz: host desconhecido pede confirmação, chave alterada bloqueia a conexão. O `known_hosts` é o mesmo do OpenSSH.
- **Nada de servidor do app.** O Shellport não envia nada para lugar nenhum além dos seus servidores SSH. A verificação de status abre só uma conexão TCP e lê a identificação do servidor, sem login (dá para desligar por host ou geral).

## Atalhos

| Onde | Ação | Atalho |
|---|---|---|
| De qualquer app | Busca flutuante | ⌃⌥Espaço |
| De qualquer app | Conectar no favorito 1…9 | ⌃⌥1…9 |
| Hosts | Busca rápida · Novo host · Conectar | ⌘K · ⌘N · ⌘↩ |
| Sessão | Nova sessão no host · Dividir · Fechar painel | ⌘T · ⌘D / ⇧⌘D · ⌥⌘W |
| Sessão | Arquivos (SFTP) · Snippets · Salvar seleção como snippet | ⇧⌘F · ⇧⌘S · ⌥⌘S |
| App | Bloquear agora · Verificar status · Ajustes | ⌃⌘L · ⌥⌘R · ⌘, |

## Compilar a partir do código

Requisitos: macOS 15 ou mais novo, Xcode 16 ou mais novo e [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).

```bash
git clone https://github.com/LucasrsRodrigues/Shellport.git
```

```bash
cd Shellport && xcodegen generate && open Shellport.xcodeproj
```

Na primeira compilação, o Xcode pede para confiar no plugin de build do SwiftTerm ("Trust & Enable"). Se o `xcode-select` apontar para as Command Line Tools, exporte `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer` antes dos comandos.

### Testes

```bash
swift test
```

Os testes de ponta a ponta rodam contra um servidor OpenSSH de verdade e só são ativados com estas variáveis (use um sshd descartável: um deles escreve em `E2E_AUTHORIZED_KEYS`):

```bash
E2E_SSH=usuario@127.0.0.1:2222 E2E_KEY=caminho/da/chave E2E_KNOWN_HOSTS=caminho/known_hosts E2E_AUTHORIZED_KEYS=caminho/authorized_keys swift test
```

### Gerar o .dmg

```bash
scripts/release.sh
```

Compila em modo Release para Apple silicon e Intel e cria `dist/Shellport-<versão>.dmg` e o `.sha256`. A versão vem de `CFBundleShortVersionString` em `project.yml`.

### Ferramentas de desenvolvimento

```bash
swift run Snapshots ~/Desktop/shots
```

Renderiza as telas em PNG (claro e escuro) para comparar com o design no Figma.

```bash
swift run Brand
```

Regera o ícone do app (`App/Assets.xcassets`) e as imagens do README a partir das views da marca em `Sources/DesignSystem/Brand.swift`.

## Estrutura

| Caminho | O que é |
|---|---|
| `App/` | Alvo do app (só o `@main`, ícone e Info.plist). Projeto gerado pelo XcodeGen a partir de `project.yml`. |
| `Sources/AppUI` | Telas SwiftUI, barra de menus, busca flutuante e atalhos globais |
| `Sources/Core` | Regras do app: sessões, túneis, snippets em lote, importação do `~/.ssh/config`, busca (sem SwiftUI) |
| `Sources/SSHKit` | SSH: transporte Citadel, `ssh_config`, `known_hosts`, chaves, gerador, Secure Enclave, ssh-agent, port forwarding |
| `Sources/Storage` | SwiftData (hosts, grupos, tags, chaves, snippets, túneis) e cofre no Keychain |
| `Sources/TerminalKit` | SwiftTerm com o tema do app |
| `Sources/DesignSystem` | Cores, espaçamentos, componentes e a marca |
| `Sources/Snapshots`, `Sources/Brand` | Ferramentas de desenvolvimento (capturas de tela, ícone e banner) |
| `Vendor/` | Forks do Citadel e do swift-nio-ssh com ssh-agent, `rsa-sha2` e correções ([FORK.md](Vendor/FORK.md)) |
| `Phase0/` | Testes de viabilidade da pilha SSH e do terminal |

Planos e decisões de cada fase: [ONDAS.md](ONDAS.md) (MVP), [V1.md](V1.md) e [V2.md](V2.md).

## Roadmap

- [x] MVP: hosts, terminal, SFTP, chaves no Keychain, Touch ID, importação do `~/.ssh/config`
- [x] v1: status dos hosts, snippets, túneis, gerador de chaves
- [x] v2: Secure Enclave, barra de menus, atalho global
- [ ] Sync entre Macs pelo iCloud (depende da conta do Apple Developer Program)
- [ ] Assinatura Developer ID e notarização
- [ ] App para iPhone e iPad

## Licença

[GPL-3.0](LICENSE). Usa [Citadel](https://github.com/orlandos-nl/Citadel) (MIT), [SwiftNIO SSH](https://github.com/apple/swift-nio-ssh) (Apache-2.0), [SwiftNIO](https://github.com/apple/swift-nio) (Apache-2.0), [Swift Crypto](https://github.com/apple/swift-crypto) (Apache-2.0) e [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) (MIT).
