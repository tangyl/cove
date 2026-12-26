import Foundation

// An explicit save request is independent of the existing fill/prepare flow.
// Nothing in the reply to Edge may disclose the saved password.
struct BrowserSubmission {
    let account: String
    let password: String

    static func validAccount(_ name: String) -> Bool {
        !name.isEmpty && name.utf8.count <= 512 && name == name.trimmingCharacters(in: .whitespacesAndNewlines) &&
        !name.uppercased().contains("{REF:") &&
        !name.unicodeScalars.contains {
            CharacterSet.controlCharacters.contains($0) ||
            $0.properties.generalCategory == .format ||
            $0.properties.generalCategory == .lineSeparator ||
            $0.properties.generalCategory == .paragraphSeparator
        }
    }

    init?(_ message: Msg) {
        guard message["action"] == "save", let origin = message["origin"],
              origin.utf8.count < 270, httpsOrigin(origin) == origin,
              let account = message["account"], let password = message["password"],
              account.isEmpty || Self.validAccount(account),
              !password.isEmpty, password.utf8.count <= 4096,
              !password.uppercased().contains("{REF:"),
              !password.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
        else { return nil }
        self.account = account
        self.password = password
    }

    static func matches(_ rows: [Row], origin: String, account: String) -> [Row] {
        rows.filter {
            BrowserPolicy.matches($0, origin, prepare: true) &&
            BrowserPolicy.account($0, rows)?.utf8.elementsEqual(account.utf8) == true
        }
    }
}
