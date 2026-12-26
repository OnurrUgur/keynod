import XCTest

/// Fixtures are fake, and assembled from pieces at run time so no literal in
/// this file looks like a live credential to a secret scanner.
private func key(_ parts: String...) -> String { parts.joined() }

final class KeyCatcherTests: XCTestCase {
    private let pem = [
        key("-----BEGIN ", "PRIVATE KEY-----"),
        "MIGHAgEAMBMGByqGSM49AgEGCCqGSM49AwEHBG0wawIBAQQgFakeKeyBytes",
        key("-----END ", "PRIVATE KEY-----"),
    ].joined(separator: "\n")

    static var aiSamples: [(String, String)] {
        [
            (key("sk-", "ant-", "api03-1234567890abcdefghij1234567890"), "Anthropic API Key"),
            (key("sk-", "or-v1-", "0123456789abcdef0123456789abcdef0123456789abcdef"), "OpenRouter API Key"),
            (key("sk-", "proj-", "1234567890abcdef1234567890"), "OpenAI API Key"),
            (key("12345678-1234-4abc-9def-0123456789ab", ":", "0123456789abcdef0123456789abcdef"), "fal.ai API Key"),
            (key("gsk", "_", "1234567890abcdefghijklmnop"), "Groq API Key"),
            (key("pplx", "-", "1234567890abcdefghijklmnopqrstuvwxyz"), "Perplexity API Key"),
            (key("r8", "_", "1234567890abcdefghijklmnop"), "Replicate API Token"),
            (key("hf", "_", "abcdefghijklmnopqrstuvwxyz123456"), "Hugging Face Token"),
            (key("sk", "_", "0123456789abcdef0123456789abcdef0123456789ab"), "ElevenLabs API Key"),
        ]
    }

    /// `ScanTests` uses the samples too: add one here for a new rule and both check it.
    static var cloudSamples: [(String, String)] {
        [
            (key("ghp", "_", "1234567890abcdefghijklmnopqrstuvwxyz"), "GitHub Token"),
            (key("github", "_pat_", "1234567890abcdefghijklmnop"), "GitHub Token"),
            (key("glpat", "-", "1234567890abcd_EFG-H"), "GitLab Access Token"),
            (key("glpat", "-", "1234567890abcdefghij_KLMNOP-Q", ".", "01", "2345abc"), "GitLab Access Token"),
            (key("glpat", "-", "1234567890abcdefghij_KLMNOP-Q", ".", "01", ".", "01", "2345abc"), "GitLab Access Token"),
            (key("AKIA", "IOSFODNN7EXAMPLE"), "AWS Access Key"),
            (key("sk", "_live_", "1234567890abcdef1234"), "Stripe Live Key"),
            (key("xoxb", "-", "1234567890-abcdefghij"), "Slack Token"),
            (key("AIza", "SyA1234567890abcdefghij1234567890ab"), "Google API Key"),
            (key("sbp", "_", "0123456789abcdef0123456789abcdef01234567"), "Supabase Token"),
            (key("sb", "_secret_", "1234567890", "abcd-EFGH_ij", "_", "0123ab-D"), "Supabase Secret API Key"),
            (key("re", "_", "1234567890abcdefghijklmnop"), "Resend API Key"),
            (key("lin", "_api_", "1234567890abcdefghijklmnop"), "Linear API Key"),
            (key("ntn", "_", "1234567890abcdefghijklmnopqrstuvwxyzABCDEFGHIJ"), "Notion API Token"),
            (key("dop", "_v1_", String(repeating: "0123456789abcdef", count: 4)), "DigitalOcean Token"),
            (key("cfut", "_", "1234567890abcdefghijklmnopqrstuvwxyzABCD", "0123abcd"), "Cloudflare User API Token"),
            (key("npm", "_", "1234567890abcdefghijklmnopqrstuvwxyz"), "npm Access Token"),
            (key("vcp", "_", "1234567890abcdefghijklmnopqrstuvwxyz-ABCDEFGHIJKLMNOPQ_R"), "Vercel Personal Access Token"),
            (key("pypi", "-", "1234567890abcdefghijklmnopqrstuvwxyz"), "PyPI API Token"),
            (key("figd", "_", "1234567890abcdefghijklmnop"), "Figma Access Token"),
            (key("sntrys", "_", "1234567890abcdefghijklmnop"), "Sentry Auth Token"),
            (key("phx", "_", "1234567890abcdefghijklmnop"), "PostHog API Key"),
            (key("dp.st.", "prd.", "1234567890abcdefghijklmnop"), "Doppler Token"),
            (key("123456789", ":AA", "HdqTcvCH1vGWJxfSeofSAs0K5PALDsaw1"), "Telegram Bot Token"),
            (key("eyJhbGciOiJIUzI1NiJ9", ".", "eyJzdWIiOiIxMjM0NTY3ODkwIn0", ".", "dozjgNryP4J3jVmNHl0w5N_XgL0n3I9PlFUP0THsR8U"),
             "JSON Web Token"),
        ]
    }

    func testDetectsModernAIKeys() {
        for (token, expectedKind) in Self.aiSamples {
            let finding = KeyCatcher.detect("export KEY=\(token)")
            XCTAssertEqual(finding?.kind, expectedKind, expectedKind)
            XCTAssertEqual(finding?.value, token, expectedKind)
            XCTAssertEqual(finding?.description, expectedKind, "description must never print secret value")
        }
    }

    func testDetectsCloudAndDevTokens() {
        for (token, expectedKind) in Self.cloudSamples {
            let finding = KeyCatcher.detect(token)
            XCTAssertEqual(finding?.kind, expectedKind, expectedKind)
            XCTAssertEqual(finding?.value, token, expectedKind)
        }
    }

    func testIgnoresTextThatIsNotAWholeVercelPersonalAccessToken() {
        let body = "1234567890abcdefghijklmnopqrstuvwxyz-ABCDEFGHIJKLMNOPQ_R"
        for family in ["vci", "vca", "vcr", "vck"] {
            XCTAssertNil(KeyCatcher.detect(key(family, "_", body)), "\(family) is another token family")
        }
        XCTAssertNil(KeyCatcher.detect(key("vcp", "_", String(body.dropLast()))), "too short")
        XCTAssertNil(KeyCatcher.detect(key("vcp", "_", body, "x")), "too long")
        XCTAssertNil(KeyCatcher.detect(key("vcp", "-", body)), "wrong separator")
        XCTAssertNil(KeyCatcher.detect(key("my_vcp", "_", body)), "inside a longer word")
    }

    func testIgnoresTextThatIsNotAWholeGitLabAccessToken() {
        let body = "1234567890abcd_EFG-H"
        for family in ["gldt", "glrt", "glptt", "glft"] {
            XCTAssertNil(KeyCatcher.detect(key(family, "-", body)), "\(family) is another token family")
        }
        XCTAssertNil(KeyCatcher.detect(key("glpat", "-", String(body.dropLast()))), "too short")
        XCTAssertNil(KeyCatcher.detect(key("glpat", "-", body, "x")), "too long")
        XCTAssertNil(KeyCatcher.detect(key("glpat", "_", body)), "wrong separator")
        XCTAssertNil(KeyCatcher.detect(key("acme-", "glpat", "-", body)), "a custom instance prefix")
        XCTAssertNil(KeyCatcher.detect(key("myglpat", "-", body)), "inside a longer word")
        let routable = "1234567890abcdefghij_KLMNOP-Q"
        XCTAssertNil(KeyCatcher.detect(key("glpat", "-", routable)), "a routable token without its ending")
        XCTAssertNil(KeyCatcher.detect(key("glpat", "-", routable, ".", "012345ab")), "ending too short")
        XCTAssertNil(KeyCatcher.detect(key("glpat", "-", routable, ".", "012345abcd")), "ending too long")
        XCTAssertNil(KeyCatcher.detect("glpat-prefixed tokens are documented"), "ordinary text")
    }

    func testDetectsPEMPrivateKey() {
        let finding = KeyCatcher.detect("prefix\n\(pem)\nsuffix")
        XCTAssertEqual(finding?.kind, "Private Key")
        XCTAssertEqual(finding?.value, pem)
    }

    func testIgnoresTextThatIsNotAWholeCloudflareUserAPIToken() {
        let body = "1234567890abcdefghijklmnopqrstuvwxyzABCD"
        let checksum = "0123abcd"
        for family in ["cfat", "cfk", "cfoat"] {
            XCTAssertNil(KeyCatcher.detect(key(family, "_", body, checksum)), "\(family) is another token family")
        }
        XCTAssertNil(KeyCatcher.detect(key(body, checksum)), "no prefix")
        XCTAssertNil(KeyCatcher.detect(key("cfut", "_", body)), "no checksum")
        XCTAssertNil(KeyCatcher.detect(key("cfut", "_", body, "0123abc")), "too short")
        XCTAssertNil(KeyCatcher.detect(key("cfut", "_", body, checksum, "0")), "too long")
        XCTAssertNil(KeyCatcher.detect(key("cfut", "_", body, "0123wxyz")), "a checksum that isn't hex")
        XCTAssertNil(KeyCatcher.detect(key("cfut", "-", body, checksum)), "wrong separator")
        XCTAssertNil(KeyCatcher.detect(key("my_cfut", "_", body, checksum)), "inside a longer word")
    }

    func testIgnoresPlainSlugsAndOrdinaryText() {
        XCTAssertNil(KeyCatcher.detect("sk-this-is-just-a-very-long-dashed-slug"))
        XCTAssertNil(KeyCatcher.detect("hello world 12345"))
        XCTAssertNil(KeyCatcher.detect("https://fal.ai/models/flux"))
    }

    func testIgnoresTextThatIsNotAWholeSupabaseSecretAPIKey() {
        let body = "1234567890abcd-EFGH_ij"
        let checksum = "0123ab-D"
        let publishable = key("sb", "_publishable_", body, "_", checksum)
        XCTAssertNil(KeyCatcher.detect(publishable), "publishable keys are public")
        XCTAssertEqual(KeyCatcher.redact("KEY=\(publishable)"), "KEY=\(publishable)")
        XCTAssertNil(KeyCatcher.detect(key("sb", "_secret_", body)), "no checksum")
        XCTAssertNil(KeyCatcher.detect(key("sb", "_secret_", body, "_", "0123ab-")), "too short")
        XCTAssertNil(KeyCatcher.detect(key("sb", "_secret_", body, "_", checksum, "x")), "too long")
        XCTAssertNil(KeyCatcher.detect(key("sb", "_secret_", body, "-", checksum)), "wrong separator")
        XCTAssertNil(KeyCatcher.detect(key("my_sb", "_secret_", body, "_", checksum)), "inside a longer word")
        XCTAssertNil(KeyCatcher.detect("sb_secret_key_from_the_dashboard"), "an ordinary name")
    }

    func testIgnoresTextThatIsNotAWholeNotionToken() {
        let body = "1234567890abcdefghijklmnopqrstuvwxyzABCDEFGHIJ"
        XCTAssertNil(KeyCatcher.detect(key("ntn", "_", "1234567890abcdefghi")), "too short")
        XCTAssertNil(KeyCatcher.detect(key("ntn", "-", body)), "wrong separator")
        XCTAssertNil(KeyCatcher.detect(key("my_ntn", "_", body)), "inside a longer word")
        XCTAssertNil(KeyCatcher.detect(key("secret", "_", body)), "the legacy format has no rule")
        XCTAssertNil(KeyCatcher.detect("ntn_database_page_identifier_property_name"), "an ordinary name")
    }

    // MARK: The rules file

    private func bundledRules() throws -> [KeyCatcher.Rule] {
        let url = try XCTUnwrap(KeyCatcher.rulesURL, "KeyCatcherRules.json must be a resource of the bundle")
        return try KeyCatcher.loadRules(from: Data(contentsOf: url))
    }

    func testBundledRulesLoad() throws {
        let rules = try bundledRules()
        XCTAssertFalse(rules.isEmpty)
        XCTAssertEqual(rules.map(\.kind), KeyCatcher.rules.map(\.kind))
    }

    /// Adding a provider is one entry in KeyCatcherRules.json plus a fixture above that it matches whole.
    func testEveryRuleMatchesAFixtureWhole() throws {
        let samples = Self.aiSamples + Self.cloudSamples
        for (index, rule) in try bundledRules().enumerated() {
            let covered = samples.contains { token, kind in
                let whole = NSRange(location: 0, length: (token as NSString).length)
                return kind == rule.kind && rule.regex.firstMatch(in: token, range: whole)?.range == whole
            }
            XCTAssertTrue(covered, "rule \(index + 1) (\(rule.kind)) needs a fixture in KeyCatcherTests that it matches whole")
        }
    }

    func testRulesFileIsReadStrictly() throws {
        let pattern = "(?<![A-Za-z0-9_])abc_[0-9]{8,}"
        func file(_ rule: String) -> String { #"{"rules": [\#(rule)]}"# }
        let refused: [(String, String)] = [
            ("[]", "isn't a JSON object"),
            (#"{"rules": []}"#, "non-empty \"rules\""),
            (#"{"rules": [{"kind": "X Key", "label": "Key", "pattern": "\#(pattern)"}], "more": 1}"#, "non-empty \"rules\""),
            (file(#""X Key""#), "rule 1 isn't an object"),
            (file(#"{"kind": "X Key", "label": "Key", "pattern": "\#(pattern)", "needDigit": true}"#), "unknown key \"needDigit\""),
            (file(#"{"kind": " ", "label": "Key", "pattern": "\#(pattern)"}"#), "non-empty \"kind\""),
            (file(#"{"kind": "X Key", "pattern": "\#(pattern)"}"#), "non-empty \"label\""),
            (file(#"{"kind": "X Key", "label": "Key"}"#), "non-empty \"pattern\""),
            (file(#"{"kind": "X Key", "label": "Key", "pattern": "abc_("}"#), "doesn't compile"),
            (file(#"{"kind": "X Key", "label": "Key", "pattern": "x*"}"#), "matches empty text"),
            (file(#"{"kind": "X Key", "label": "Key", "pattern": "\#(pattern)", "needsDigit": "yes"}"#), "true or false"),
            (file(#"{"kind": "X Key", "label": "Key", "pattern": "\#(pattern)", "needsDigit": 1}"#), "true or false"),
        ]
        for (json, expected) in refused {
            XCTAssertThrowsError(try KeyCatcher.loadRules(from: Data(json.utf8)), json) { error in
                XCTAssertTrue("\(error)".contains(expected), "\(json): \(error)")
            }
        }
        let one = try KeyCatcher.loadRules(from: Data(file(#"{"kind": "X Key", "label": "Key", "pattern": "\#(pattern)", "needsDigit": true}"#).utf8))
        XCTAssertEqual(one.map(\.kind), ["X Key"])
        XCTAssertEqual(one.first?.label, "Key")
        XCTAssertEqual(one.first?.needsDigit, true)
    }

    // MARK: Redaction

    func testRedactsEveryKnownShapeAndKeepsTheRest() {
        for (token, kind) in Self.aiSamples + Self.cloudSamples {
            let text = "curl -H \"Authorization: Bearer \(token)\" https://api.example.com/v1"
            let redacted = KeyCatcher.redact(text)
            XCTAssertFalse(redacted.contains(token), kind)
            XCTAssertTrue(redacted.contains("\u{2039}redacted \(kind)\u{203A}"), "\(kind): \(redacted.count) chars")
            XCTAssertTrue(redacted.hasPrefix("curl -H \"Authorization: Bearer "), kind)
            XCTAssertTrue(redacted.hasSuffix("\" https://api.example.com/v1"), kind)
        }
    }

    func testRedactsSeveralSecretsInOneText() {
        let openAI = key("sk-", "proj-", "1234567890abcdef1234567890")
        let github = key("ghp", "_", "1234567890abcdefghijklmnopqrstuvwxyz")
        let text = "OPENAI_API_KEY=\(openAI) GH=\(github) OPENAI_API_KEY=\(openAI) done"
        let redacted = KeyCatcher.redact(text)
        XCTAssertEqual(redacted, "OPENAI_API_KEY=\u{2039}redacted OpenAI API Key\u{203A} GH=\u{2039}redacted GitHub Token\u{203A} "
            + "OPENAI_API_KEY=\u{2039}redacted OpenAI API Key\u{203A} done")
    }

    func testRedactsPrivateKeyBlocksWholeEvenWithoutFooter() {
        XCTAssertEqual(KeyCatcher.redact("before\n\(pem)\nafter"), "before\n\u{2039}redacted Private Key\u{203A}\nafter")
        let cut = pem.components(separatedBy: "\n").dropLast().joined(separator: "\n")
        XCTAssertEqual(KeyCatcher.redact("cat <<EOF\n\(cut)"), "cat <<EOF\n\u{2039}redacted Private Key\u{203A}")
        let two = "\(pem)\nand\n\(pem)"
        XCTAssertEqual(KeyCatcher.redact(two), "\u{2039}redacted Private Key\u{203A}\nand\n\u{2039}redacted Private Key\u{203A}")
    }

    func testRedactLeavesOrdinaryTextAlone() {
        for text in ["", "git push origin main", "sk-this-is-just-a-very-long-dashed-slug",
                     "https://fal.ai/models/flux", "Done. All tests pass \u{1F389}"] {
            XCTAssertEqual(KeyCatcher.redact(text), text)
        }
    }
}
