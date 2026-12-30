import Foundation
import GSS

/// The logins for servers that macOS keeps for all programs of this user, for example while a share is open in Finder. We
/// only look at their names, and never change or remove one.
enum StoredLogins {
    /// User and server of each. Nil if macOS does not say.
    static func names() -> Set<String>? {
        var names: Set<String> = []
        var code: OM_uint32 = 0
        let result = gss_iter_creds(&code, 0, nil) { _, login in
            guard let login else { return }
            var name: gss_name_t?
            var code: OM_uint32 = 0
            guard gss_inquire_cred(&code, login, &name, nil, nil, nil) == 0, let name else {
                return
            }
            if let text = GSSNameCreateDisplayString(name)?.takeRetainedValue() {
                names.insert(text as String)
            }
            var ours: gss_name_t? = name
            gss_release_name(&code, &ours)
        }
        return result == 0 ? names : nil
    }
}
