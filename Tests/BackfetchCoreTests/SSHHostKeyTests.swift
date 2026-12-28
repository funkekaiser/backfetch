import Testing

@testable import BackfetchCore

struct SSHHostKeyTests {
    // Made for these tests. The private halves are gone.
    static let ed25519 =
        "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAo2jAnjRJejrEkBfyIJuTvNvlWpFM6Xj9jJd8jrTRQW"
    private static let fingerprint = "SHA256:vuB9jsnZc08xp4/n8p8uA6THKgAaPuItwp/OR7etvpY"
    private static let rsa = """
        ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABAQDEdPRh0L5JxVwUW4ywxxFGjvCpbbiL1eOE5o7TGoqB\
        hAvnqNljpKsWedxHNIU64ZroDLLKk+QVZslc3fx9KL2pQICqpbuDa+bNFVCS76nHL8FjQFUQ1obVYQaN\
        j77RQPTd87xyvgA7yNYqSwfWlEfC0i9Vcvwcs/jTij0p9M/FUPbXhybJiPPjapZhZqZYilZGQc20Nv6C\
        jyTOdrennbyxWKMp48rKjoTWnaSsgz8paGysPLbBTbDuBlUPKZDQ2nVjCERxMLz9cGBIBjYEBAfjh/S0\
        wWULNLk6PhMKVQx/pEJkRIxmPUID4basA6Ps8giVqNyHS0QjQR02xe7qFE9h
        """

    @Test func hasTheFingerprintThatSSHShows() {
        #expect(SSHHostKey(rawValue: Self.ed25519)?.fingerprint == Self.fingerprint)
    }

    @Test func refusesAnythingButOneKey() {
        #expect(SSHHostKey(rawValue: Self.rsa) != nil)
        let bad = [
            "", "ssh-ed25519", "ssh-ed25519 AAAA", "ssh-ed25519 not-base64",
            Self.ed25519 + "\n", Self.ed25519 + " comment", Self.ed25519 + "\n" + Self.rsa,
            "example.com " + Self.ed25519,
            // The type in front must be the type of the key.
            Self.ed25519.replacing("ssh-ed25519", with: "ssh-rsa"),
        ]
        for text in bad { #expect(SSHHostKey(rawValue: text) == nil, "\(text)") }
    }

    @Test func picksTheBestKeyFromAScan() {
        let scan = """
            # example.com:22 SSH-2.0-OpenSSH_10.0
            example.com \(Self.rsa)
            [example.com]:2222 \(Self.ed25519)
            example.com ssh-new AAAA
            """
        #expect(SSHHostKey.best(inScan: scan)?.rawValue == Self.ed25519)
        #expect(SSHHostKey.best(inScan: "# nothing") == nil)
    }
}
