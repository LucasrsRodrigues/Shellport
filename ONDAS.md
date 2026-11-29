# Fase 1 (MVP) em ondas

Cada onda termina com o app abrindo e algo novo funcionando de ponta a ponta. Telas de referência: Figma "SSH Client macOS — MVP", seção MVP (01–11, 08a–d).

| Onda | Entrega | Telas do Figma | Critério de pronto |
|---|---|---|---|
| **1. Fundação** ✅ | Pacotes (Core, SSHKit, Storage, DesignSystem, AppUI) + app via XcodeGen; tokens do Figma em código; modelos SwiftData; cofre no Keychain; importação do `~/.ssh/config`; tela de Hosts em grade com busca | 01, 10a, 10b | Abre, importa o `~/.ssh/config` e mostra os hosts em cards agrupados; busca filtra |
| **2. Conectar** ✅ | TerminalKit (SwiftTerm), SessionManager (um actor por sessão), terminal em abas, diálogos de known_hosts (06a/06b), senha e passphrase, senha no Keychain com Touch ID, último acesso, abas nativas | 04, 06a, 06b | Duplo clique no card abre o terminal numa aba; host novo pede confirmação; chave alterada bloqueia |
| **3. Editar e achar** ✅ | Editor de host no inspector (salva sozinho), novo host ⌘N, busca rápida ⌘K, visualização em lista, favoritos e recentes | 02, 03, 09 | Cadastrar, editar e achar host sem mouse |
| **4. Terminal completo + SFTP** ✅ | Divisão de painéis ⌘D, temas e fonte, painel SFTP com arrastar do Finder e progresso | 04, 05 | Abrir SFTP ao lado da sessão e enviar arquivo arrastando do Finder |
| **5. Cofre e ajustes** ✅ | Tela de chaves (importar do `~/.ssh`), Ajustes (Geral, Terminal, Segurança, Atalhos), exportar `~/.ssh/config`, bloqueio do app | 07, 08a–d, 11 | Todas as telas do MVP no Figma existem no app |

Critério de saída da Fase 1 (do descritivo): uso diário — cadastrar, achar e conectar em servidores, com SFTP.

**Status (28/11/2026):** as cinco ondas estão no código, com 55 testes e 3 testes de ponta a ponta (sessão, SFTP e chave do Keychain do app) contra um OpenSSH real. Para fechar a Fase 1 falta o uso diário de verdade: conectar nos seus servidores, usar por alguns dias e anotar o que incomoda.

## Decisões de ambiente (28/11/2026)

- **Projeto Xcode via XcodeGen** (`project.yml` → `SSHClient.xcodeproj`, gerado, não versionar). O alvo do app só tem o `@main`; telas, dados e SSH vivem no pacote Swift (`Sources/`).
- **Sem identidade de assinatura:** o app é assinado ad-hoc ("Sign to Run Locally"). Com uma conta de desenvolvedor: `DEVELOPMENT_TEAM` no `project.yml`, notarização e Sparkle.
- **Touch ID:** o Keychain com ACL biométrica (`SecAccessControl` + `.biometryCurrentSet`) exige o keychain de proteção de dados, que exige entitlements de uma equipe. Até lá, `KeychainVault` usa o keychain de login e pede Touch ID com `LAContext` antes de ler o segredo. A troca fica isolada atrás do protocolo `SecretVault`.
- **Plugin do SwiftTerm:** o SwiftTerm traz um plugin de build (`SwiftTermBuildInfoPlugin`) que só roda `git` no próprio pacote para gravar branch/commit e gera uma tabela de terminfo. Na primeira compilação o Xcode pede "Trust & Enable"; sem isso, o `xcodebuild` falha em "Validate plug-in". O `swift build` não pede.
- **Onda 5, chaves:** importar do ~/.ssh copia a chave privada para o Keychain (o arquivo continua lá); o banco guarda só nome, tipo, fingerprint e chave pública. Chave com passphrase é inspecionada sem pedir a senha (a parte pública do container é aberta). O host aponta para a chave com `keychain:<id>`; na conexão ela é lida com Touch ID e carregada só em memória. No modo "Chave", só ela é oferecida (sem agent nem ~/.ssh/id_*). Gerar chave fica para a v1 (o gerador RSA do Citadel não serve; ver Vendor/FORK.md).
- **Onda 5, segurança:** Touch ID "a cada conexão" (padrão) ou "uma vez por sessão do app" (guarda só a autorização, não o segredo; bloquear esquece). Bloqueio por inatividade (padrão 15 min), junto com a tela do Mac, ou ⌃⌘L; bloqueado, o conteúdo das janelas some (não é só desfocado) e o teclado sai dos terminais; as sessões continuam conectadas.
- **Onda 5, ~/.ssh/config:** exportar gera um arquivo à parte (padrão `~/.ssh/config-sshclient`, permissão 600) para incluir com `Include`; o app nunca altera o ~/.ssh/config. O texto exportado é relido pelo nosso parser nos testes.
- **Onda 4, atalhos:** ⌘D divide lado a lado, ⇧⌘D empilhado (até 4 painéis, cada um com sua sessão), ⌥⌘W fecha o painel, ⇧⌘F abre o SFTP, ⌘+ / ⌘− / ⌘0 fonte do terminal; tema do terminal (Automático, Claro, Escuro, Alto contraste) em Visualizar.
- **Onda 4, SFTP:** um canal SFTP por sessão, reaproveitado. Arrastar arquivos e pastas do Finder envia (pastas de forma recursiva); download com "Baixar…" ou "Baixar para Downloads" (não sobrescreve: "arquivo 2"); edição rápida abre no editor padrão e reenvia a cada salvamento; renomear, nova pasta, apagar com confirmação; ocultos sob demanda. Ficou para depois: arrastar do painel para o Finder (precisa de file promise), baixar pasta inteira, permissões (chmod).
- **Onda 3, atalhos:** ⌘N novo host, ⌘K busca rápida (⌘1…⌘9 conectam), ⌘↩ conectar seleção, ⌘I editor, ⌥⌘F favoritar, ⌘⌫ apagar, ⌘T nova sessão no host atual (na aba da sessão). Grade/lista lembra a escolha.
- **Onda 3, decisões:** o inspector edita o registro direto (sem botão OK); um host com pendências (nome vazio, porta inválida…) fica salvo como rascunho e o botão Conectar fica desligado. Modo "Chave" = IdentitiesOnly. Hosts importados com IdentityFile entram no modo Chave.
- **Onda 2, o que ficou de fora:** o botão "Remover chave antiga…" do 06b (por ora, `ssh-keygen -R`), status online/latência por ping (v1; o card mostra só sessões abertas) (⌘T entrou na Onda 3).
- **macOS 15** como mínimo (achado da Fase 0).
- **Nome provisório:** "SSH Client", bundle id `app.sshclient.dev`.
