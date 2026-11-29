import Core
import DesignSystem
import SwiftUI

/// Primeira conexão (Figma 06a) e chave alterada (06b).
struct HostKeyDialog: View {
    let session: Session
    let onCancel: () -> Void
    @State private var save = true

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            switch session.state {
            case .needsTrust(let obs):
                Image(systemName: "checkmark.shield").font(.system(size: 36)).foregroundStyle(DS.accent)
                Text("Primeira conexão com \(session.spec.alias)").font(.title3.weight(.semibold))
                Text("A autenticidade de \(obs.host)\(obs.port == 22 ? "" : ":\(obs.port)") ainda não foi verificada. Confira se o fingerprint abaixo é o mesmo do servidor (ssh-keygen -lf /etc/ssh/ssh_host_*_key.pub).")
                    .foregroundStyle(DS.Label.secondary).fixedSize(horizontal: false, vertical: true)
                FingerprintBox(title: "Fingerprint", type: obs.keyType, fingerprint: obs.fingerprint, highlight: false)
                Toggle("Salvar em ~/.ssh/known_hosts", isOn: $save)
                HStack {
                    Spacer()
                    Button("Cancelar", role: .cancel, action: onCancel).keyboardShortcut(.cancelAction)
                    Button("Confiar e conectar") { session.trust(save: save) }
                        .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                }
            case .hostKeyChanged(let obs, let expected):
                Image(systemName: "exclamationmark.shield").font(.system(size: 36)).foregroundStyle(DS.Status.offline)
                Text("A identificação de \(session.spec.alias) mudou").font(.title3.weight(.semibold))
                Text("A chave apresentada por \(obs.host) não confere com a salva em ~/.ssh/known_hosts. Pode ser uma reinstalação legítima ou alguém interceptando a conexão (man-in-the-middle).")
                    .foregroundStyle(DS.Label.secondary).fixedSize(horizontal: false, vertical: true)
                Text("A conexão foi bloqueada. Só atualize a chave se confirmou a mudança com quem administra o servidor.")
                    .foregroundStyle(DS.Label.secondary).fixedSize(horizontal: false, vertical: true)
                ForEach(expected, id: \.self) { fp in
                    FingerprintBox(title: "Esperado", type: obs.keyType, fingerprint: fp, highlight: false)
                }
                FingerprintBox(title: "Recebido", type: obs.keyType, fingerprint: obs.fingerprint, highlight: true)
                HStack {
                    Button("Remover chave antiga…") {}
                        .disabled(true)
                        .help("Por enquanto, remova com: ssh-keygen -R \(obs.port == 22 ? obs.host : "[\(obs.host)]:\(obs.port)")")
                    Spacer()
                    Button("Desconectar", action: onCancel).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                }
            default:
                EmptyView()
            }
        }
        .padding(DS.Space.xxxl)
        .frame(width: 500)
    }
}

struct FingerprintBox: View {
    let title: String
    let type: String
    let fingerprint: String
    let highlight: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.xs) {
            HStack(spacing: DS.Space.s) {
                Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(highlight ? AnyShapeStyle(DS.Status.offline) : AnyShapeStyle(DS.Label.secondary))
                Text(type).font(.subheadline).foregroundStyle(DS.Label.tertiary)
            }
            Text(fingerprint).font(DS.Mono.small.weight(.medium)).textSelection(.enabled)
        }
        .padding(.horizontal, DS.Space.l).padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DS.Fill.control, in: RoundedRectangle(cornerRadius: DS.Radius.md))
        .overlay { if highlight { RoundedRectangle(cornerRadius: DS.Radius.md).strokeBorder(DS.Status.offline) } }
    }
}

/// Nenhuma chave serviu: pedir senha (e opcionalmente guardar no Keychain com Touch ID).
struct PasswordDialog: View {
    let session: Session
    let onCancel: () -> Void
    @State private var password = ""
    @State private var save = true

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Image(systemName: "key.horizontal").font(.system(size: 30)).foregroundStyle(DS.accent)
            Text("Senha de \(session.spec.target.user)@\(session.spec.target.hostname)").font(.title3.weight(.semibold))
            if case .needsPassword(let reason) = session.state {
                Text(reason).foregroundStyle(DS.Label.secondary)
            }
            SecureField("Senha", text: $password)
                .textFieldStyle(.roundedBorder)
                .onSubmit(submit)
            Toggle("Guardar no Keychain (pede Touch ID para usar)", isOn: $save)
            HStack {
                Spacer()
                Button("Cancelar", role: .cancel, action: onCancel).keyboardShortcut(.cancelAction)
                Button("Conectar", action: submit).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(password.isEmpty)
            }
        }
        .padding(DS.Space.xxxl)
        .frame(width: 420)
    }

    private func submit() {
        let pw = password
        password = ""
        session.retry(password: pw, save: save)
    }
}
