/// Curingas no estilo do OpenSSH (match_pattern): só `*` e `?`.
/// Colchetes são literais — "[host]:2222" no known_hosts não é classe de caracteres.
enum SSHPattern {
    static func matches(_ pattern: String, _ text: String) -> Bool {
        let p = Array(pattern.lowercased()), t = Array(text.lowercased())
        var pi = 0, ti = 0, star = -1, mark = 0
        while ti < t.count {
            if pi < p.count, p[pi] == "?" || p[pi] == t[ti] {
                pi += 1; ti += 1
            } else if pi < p.count, p[pi] == "*" {
                star = pi; mark = ti; pi += 1
            } else if star >= 0 {
                pi = star + 1; mark += 1; ti = mark
            } else {
                return false
            }
        }
        while pi < p.count, p[pi] == "*" { pi += 1 }
        return pi == p.count
    }

    /// Lista com negação: qualquer `!padrão` que casar exclui; senão, basta um positivo casar.
    static func matchesList(_ patterns: [String], _ text: String) -> Bool {
        var matched = false
        for p in patterns {
            if p.hasPrefix("!") {
                if matches(String(p.dropFirst()), text) { return false }
            } else if matches(p, text) {
                matched = true
            }
        }
        return matched
    }
}
