# Forks: Citadel + swift-nio-ssh

Forks locais usados pelo app (via `.package(path:)`). Branch nos dois: `ssh-client/agent-rsa-sha2`.

| Repositório | Base | Por que existe |
|---|---|---|
| `Citadel/` | `orlandos-nl/Citadel` tag `0.12.1` | ssh-agent, RSA com SHA-2, várias ofertas de autenticação por handshake |
| `swift-nio-ssh/` | `Wellz26/swift-nio-ssh` `d88989f` (o mesmo que o Citadel 0.12 usa) | RFC 8332: nome do algoritmo de autenticação separado do tipo da chave |

Status: os arquivos dos forks vão dentro do repositório Shellport (para quem clona, o projeto compila sem passos extras). O histórico git dos forks não vai junto: fica fora do repositório, em `../shellport-forks/<nome>.git`, com `core.worktree` apontando para `Vendor/<nome>`. Para ver ou continuar o histórico:

```bash
git --git-dir=../shellport-forks/Citadel.git log --oneline
```

| Repositório | Commit | Descrição |
|---|---|---|
| swift-nio-ssh | `aefad23` | RFC 8332: override do nome do algoritmo de autenticação |
| swift-nio-ssh | `9e3c6e8` | permite mandar EOF depois de receber o EOF do outro lado (túneis -R) |
| Citadel | `ad0c62f` | usa o fork local do swift-nio-ssh |
| Citadel | `9504ba6` | delegate customizado faz várias ofertas por handshake |
| Citadel | `b1c3278` | rsa-sha2-256/512 (RFC 8332) |
| Citadel | `70336d8` | autenticação via ssh-agent |

**Correção da onda 8 (commit `9e3c6e8`, 28/11/2026):** no swift-nio-ssh, `ChildChannelStateMachine.sendChannelEOF`. A máquina de estados aceitava mandar EOF duas vezes e recusava mandar o nosso EOF depois de receber o do outro lado, o que a RFC 4254 §5.3 permite. Isso derrubava o app com `Sent EOF out of sequence` nos túneis remotos (-R), em que o servidor manda o EOF primeiro. O bug existe no upstream desde 2020. Agora `halfClosedRemote` vai para `quiescent` e `halfClosedLocal` dá erro. Novo teste: `testEOFCanBeSentAfterReceivingEOF` (falha sem a correção); os 41 testes do multiplexer passam.

O `Package.resolved` do Citadel não foi commitado: o build local o reescreve (formato v3 e versões mais novas), e isso não tem relação com as mudanças.

## O que mudou

### swift-nio-ssh (+26 linhas)

- Novo protocolo público `NIOSSHPublicKeyAuthenticationAlgorithm` (`authenticationAlgorithmName`). Uma chave customizada que o adota envia esse nome no `SSH_MSG_USERAUTH_REQUEST` e no payload assinado, em vez do tipo do blob.
- É a única forma de fazer `rsa-sha2-256/512` (RFC 8332): o blob continua `ssh-rsa`, mas o algoritmo muda. Sem isso, o NIOSSH sempre manda o tipo do blob e força SHA-1.
- Opt-in: chaves que não adotam o protocolo se comportam exatamente como antes.

### Citadel

- **`Algorithms/RSASHA2.swift`**: `Insecure.RSA.SHA2PrivateKey<RSASHA512|RSASHA256>` assina PKCS#1 v1.5 com SHA-2 via BoringSSL. Inclui `SSHAuthenticationMethod.rsaSHA2(username:privateKey:hash:)`. O `.rsa` (SHA-1) continua existindo para servidores antigos.
- **`Agent/SSHAgent.swift`**: cliente do protocolo ssh-agent (listar identidades, `SIGN_REQUEST` com as flags SHA-2 para RSA) sobre o socket do `SSH_AUTH_SOCK`.
- **`Agent/SSHAgentKeys.swift`**: chaves "remotas" para o NIOSSH (Ed25519, ECDSA P-256/384/521, RSA→rsa-sha2-512). Quem assina é o agent. Também traz `SSHAgentAuthenticationDelegate` e `SSHAuthenticationMethod.agent(username:)`.
- **`SSHAuthenticationMethod.swift`**: um delegate `.custom` agora pode fazer várias ofertas no mesmo handshake (sai da fila quando devolve `nil`). Antes, ele era descartado depois da primeira oferta, o que obrigava a um handshake por chave. Também ganhou `SSHAuthenticationMethod.sequence([...])`.
- **`Package.swift`**: aponta para `../swift-nio-ssh`.

## Testado (servidor OpenSSH local + ssh-agent isolado)

| Cenário | Resultado |
|---|---|
| RSA em arquivo, sem agent | ✅ `rsa-sha2-512` (antes: recusado pelo servidor) |
| Só agent: chave não autorizada → RSA do agent | ✅ no mesmo handshake |
| Agent + `IdentityFile` ECDSA + `--identities-only` | ✅ só a ECDSA é oferecida |
| Agent sem a chave certa → arquivo | ✅ no mesmo handshake |
| `SSH_AUTH_SOCK` inválido | ✅ aviso e segue com as chaves em arquivo |
| Testes unitários do agent (assinatura Ed25519 conferida com CryptoKit; RSA devolve `rsa-sha2-512` e `rsa-sha2-256`) | ✅ |

Ainda não testado: 1Password, Secretive (Secure Enclave via agent) e servidor antigo que só aceita `ssh-rsa`.

## Limitações conhecidas

1. **Assinatura via agent bloqueia o event loop.** A API de assinatura do NIOSSH é síncrona. Se o agent pedir confirmação (Touch ID no 1Password ou Secretive), a thread do event loop daquela conexão fica parada até a resposta. Como o Citadel usa `MultiThreadedEventLoopGroup.singleton`, outras conexões no mesmo loop também esperam. Correção futura: tornar a assinatura assíncrona no swift-nio-ssh (`EventLoopFuture<NIOSSHSignature>`).
2. **Reserva SHA-1 para RSA em arquivo.** O SSHKit oferece `rsa-sha2-512` e depois `ssh-rsa`. Servidores modernos recusam a segunda sem custo; servidores antigos aceitam. Pelo agent, só SHA-2 é oferecido.
3. **Sem `server-sig-algs`** (RFC 8308). Não lemos a lista de algoritmos que o servidor anuncia; simplesmente tentamos SHA-2 primeiro.
4. **Tipos não suportados pelo agent:** chaves `sk-*` (FIDO), certificados e DSA são ignorados com aviso.

## Pendências antes de usar em produção

- [ ] **Auditar o fork `Wellz26/swift-nio-ssh`.** Ele se separou da Apple em abril de 2022 (merge-base `b0591e4`), tem 78 commits próprios e está **96 commits atrás** do `apple/swift-nio-ssh`. Verificar se correções de segurança da Apple ficaram de fora. Alternativa: rebasear as mudanças que o Citadel precisa em cima do upstream da Apple.
- [ ] **`Insecure.RSA.PrivateKey(bits:)` do Citadel não gera RSA de verdade.** Ele usa a aritmética do grupo DH14. Nunca usar no gerador de chaves; o app gera Ed25519.
- [ ] Assinatura assíncrona (limitação 1).
- [ ] Publicar os forks no GitHub (conta do projeto) e trocar `.package(path:)` por URL + revisão fixa.
- [ ] Abrir PRs upstream: o protocolo RFC 8332 no swift-nio-ssh, e rsa-sha2, agent e várias ofertas no Citadel.
