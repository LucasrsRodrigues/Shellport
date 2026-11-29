# Fase 0 — teste da pilha SSH e do terminal

App de teste sem interface caprichada. Serve para decidir, **antes de qualquer tela**, se Citadel (SSH/SFTP) e SwiftTerm (terminal) aguentam o uso real, ou se a troca de biblioteca acontece agora, enquanto é barata.

Critério de saída da Fase 0 (do descritivo): conecta em **todos** os servidores reais, abre SFTP e o terminal aguenta saídas pesadas (cat de log grande, htop, vim).

## Estrutura

| Alvo | O que é |
|---|---|
| `SSHKit` | Núcleo: `SSHTransport` (protocolo), `CitadelTransport`, parser do `~/.ssh/config`, `known_hosts`, leitura de chaves. A UI só conhece o protocolo; o plano B (libssh2) seria outra implementação. |
| `probe` | CLI que testa cada servidor: chave do host, autenticação, comando, SFTP (envio/download com hash) e vazão do canal. |
| `TermLab` | App com SwiftTerm ligado a um PTY via SSH, com benchmarks locais e remotos e medidor de memória. `--bench` roda sem janela. |
| `SSHKitTests` | 12 testes (ssh_config, known_hosts com hash/revogação/porta, chaves Ed25519/ECDSA/RSA/passphrase/PEM). |

## Como rodar

Xcode está instalado, mas não selecionado (`xcode-select` aponta para as Command Line Tools). Sem precisar de sudo:

```bash
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
```

Testes:

```bash
swift test
```

Seus servidores (lê `~/.ssh/config` e `~/.ssh/known_hosts`; só aceita hosts já conhecidos):

```bash
swift run -c release probe --all --json fase0.json 2>/dev/null
```

Um host que não está no config, aceitando chave nova (não grava no known_hosts):

```bash
swift run -c release probe --accept-new -i ~/.ssh/id_ed25519 deploy@10.0.0.5:22
```

Terminal com janela (digite um alias e Return; menu **Remoto** roda `seq`, `cat` grande, `htop`, `vim`):

```bash
swift run -c release TermLab
```

Benchmark sem janela, local e num host:

```bash
swift run -c release TermLab --bench meu-alias 2>/dev/null
```

## Resultados (servidor OpenSSH local, 28/11/2026)

Testado contra um `sshd` do próprio macOS em `127.0.0.1:2222` (sem root, chaves descartáveis). **Ainda falta rodar nos servidores reais.**

### Compatibilidade

| Caso | Resultado |
|---|---|
| Chave Ed25519 | ✅ |
| Chave Ed25519 com passphrase | ✅ (teste unitário; a GUI pede a passphrase) |
| Chave ECDSA P-256 | ✅ com parser próprio (o Citadel não lê ECDSA) |
| Chave RSA | ✅ com o fork: `rsa-sha2-512` (no Citadel original: ❌, assina com `ssh-rsa`/SHA-1, desligado no OpenSSH ≥ 8.8) |
| Chave PEM antiga | ❌ não suportada; o probe explica como converter (`ssh-keygen -p`) |
| Várias IdentityFile / chave recusada → próxima | ✅ no mesmo handshake (fork) |
| ProxyJump | ✅ |
| known_hosts: host conhecido / desconhecido / chave mudou | ✅ / ✅ pede confirmação / ✅ bloqueia |
| known_hosts com hash (`HashKnownHosts`) e `@revoked` | ✅ |
| ssh-agent (`ssh-add`) | ✅ com o fork: Ed25519, ECDSA, RSA→rsa-sha2-512; 1Password/Secretive ainda não testados |

### Desempenho

| Medida | Citadel | OpenSSH (referência) |
|---|---|---|
| Conectar (handshake + auth) | 19–31 ms | — |
| Conectar via jump host | 41 ms | — |
| Canal exec, 50 MB | ~540 MB/s | — |
| SFTP 8 MB envio / download | ~95 / ~275 MB/s | — |
| PTY `seq 1 3000000` (32 MB, muitas escritas pequenas) | 4,2 MB/s | 6,4 MB/s |
| PTY base64 de 28 MB | 36 MB/s | ~117 MB/s |

SwiftTerm, parser síncrono (sem janela):

| Carga | Vazão | Memória |
|---|---|---|
| Texto puro 100 MB | ~1.800 MB/s | +1 MB |
| Log colorido (ANSI) 50 MB | ~530 MB/s | estável |
| Redesenho tipo htop 20 MB | ~375 MB/s | estável |

Com o parser ligado, a vazão do PTY não muda (4,2 e 36 MB/s): **o gargalo é o SSH, não o terminal.** O app com janela abriu com o renderizador Metal sem erros.

## Forks (Citadel + swift-nio-ssh)

Os achados 3, 4 e 5 abaixo estão resolvidos nos forks locais em `../Vendor` (ver [`../Vendor/FORK.md`](../Vendor/FORK.md)). O Phase0 já usa os forks. O probe ganhou `--no-agent` e `--identities-only`.

## Achados e decisões

1. **macOS mínimo: 15.** No Citadel, `withPTY` (terminal interativo) é `@available(macOS 15.0)`. Isso fecha a decisão em aberto "14 ou 15".
2. **Dependência de fork pessoal.** O Citadel 0.12 usa `github.com/Wellz26/swift-nio-ssh` no lugar do repositório da Apple. Para uma biblioteca de criptografia, é risco de cadeia de suprimentos. Antes do MVP: fixar a revisão no `Package.resolved`, revisar o diff contra `apple/swift-nio-ssh` e manter nosso próprio fork.
3. **RSA não autentica em servidor moderno.** O Citadel só implementa `ssh-rsa` (SHA-1). É preciso implementar `rsa-sha2-256/512`, via PR ou no nosso fork. Até lá, recomendar Ed25519.
4. **Sem ssh-agent.** Bloqueia quem guarda chaves no 1Password, no Secretive ou no `ssh-add`. A API de chave customizada do NIOSSH exige prefixo único, então não dá para assinar `ssh-ed25519` pelo agent sem mexer no swift-nio-ssh. Isso entra no mesmo fork do item 2. Prioridade alta se você usa agent hoje (há um socket em `~/.ssh/agent`).
5. **Uma credencial por handshake.** O `SSHAuthenticationMethod` do Citadel descarta o delegate depois da primeira oferta. Contornado com um handshake por chave (+20–30 ms por chave recusada). Corrigir no fork.
6. **ECDSA com passphrase** ainda não suportado (a sem passphrase já funciona).
7. **Secure Enclave (v2) é viável.** O NIOSSH aceita `NIOSSHPrivateKey(secureEnclaveP256Key:)` nativamente.
8. **PTY ~3× mais lento que o OpenSSH** em saída massiva (36 contra 117 MB/s). Ainda está muito acima do que um terminal precisa mostrar, mas vale perfilar (tamanho de janela do canal, cópias por chunk) antes da v1.
9. **SwiftTerm aprovado.** O parser está longe de ser gargalo e o `TerminalView.feed` já é assíncrono (não trava a UI). Não há motivo para trocar por libghostty agora.
10. **Bug pego pelo teste:** `fnmatch` tratava `[host]:porta` do known_hosts como classe de caracteres. Trocado por um matcher no estilo do OpenSSH (só `*` e `?`).

## O que falta para fechar a Fase 0

- [ ] Rodar `probe --all` nos servidores reais (inclusive servidores antigos e via jump host) e anexar o `fase0.json`.
- [ ] Abrir `htop`, `vim` e um `cat` de log grande no TermLab, em servidores reais, e avaliar a sensação (latência de tecla, rolagem).
- [ ] Decidir o caminho dos itens 2–5: um fork próprio de Citadel + swift-nio-ssh, ou o plano B (libssh2). Recomendação: fork. Os ajustes são pontuais e o resto da pilha funcionou bem.
- [ ] Testar autenticação keyboard-interactive (2FA), que não foi coberta.
