import Foundation

/// Classifies `codesign --verify` failures for the health auditor.
///
/// Strict deep verification rejects many app bundles that are perfectly fine
/// to run: auto-updater metadata (resource forks, unsigned subcomponents
/// like Spotify.sig), locally generated applets (Steam shortcuts, URL
/// handlers), and apps whose publishers ship unusual bundle layouts
/// (DBeaver, AutoFirma, Fortinet uninstallers). Flagging every one of those
/// as a *critical* security issue turns the health dashboard into noise.
///
/// The classifier separates three outcomes:
/// - `benignKnownIssue`: verification quirk with no security meaning.
/// - `needsReview`: unverifiable signature worth a look (unsigned bundles,
///   post-update resource drift) but not evidence of tampering.
/// - `potentiallyCompromised`: unambiguous signature failures such as
///   expired/revoked certificates or corrupted signature envelopes.
public struct CodeSignatureAssessment: Equatable {
    public enum Outcome: Equatable {
        case valid
        case benignKnownIssue
        case needsReview
        case potentiallyCompromised
    }

    public let outcome: Outcome
    public let explanation: String

    init(outcome: Outcome, explanation: String) {
        self.outcome = outcome
        self.explanation = explanation
    }

    static func valid() -> CodeSignatureAssessment {
        CodeSignatureAssessment(outcome: .valid, explanation: "")
    }

    /// Decides what a failed (or successful) `codesign --verify` run means.
    ///
    /// - Parameters:
    ///   - bundlePath: path of the app bundle that was checked.
    ///   - verifyOutput: combined stdout/stderr of codesign.
    ///   - verifyExitCode: codesign exit status (0 = accepted).
    ///   - gatekeeperAccepted: result of `spctl --assess` for the same bundle,
    ///     or nil when Gatekeeper could not be consulted.
    static func classify(
        bundlePath: String,
        verifyOutput: String,
        verifyExitCode: Int32,
        gatekeeperAccepted: Bool?
    ) -> CodeSignatureAssessment {
        if verifyExitCode == 0 {
            return valid()
        }

        let output = verifyOutput

        // Auto-updater metadata (LaunchServices/Finder extended attributes)
        // trips strict verification without touching the signature itself.
        if matches("resource fork, Finder information, or similar detritus", in: output) {
            return CodeSignatureAssessment(
                outcome: .benignKnownIssue,
                explanation: "Extended-attribute metadata left by an auto-updater (resource forks or Finder information) trips strict verification, but the cryptographic signature itself is unaffected."
            )
        }

        // Nested subcomponents fail on their own; the main bundle signature
        // is what Gatekeeper and the kernel validate at launch.
        if matches("code object is not signed at all[\\s\\S]*In subcomponent:", in: output) {
            return CodeSignatureAssessment(
                outcome: .benignKnownIssue,
                explanation: "A nested subcomponent lacks its own signature (common for updater metadata such as Spotify.sig). The main bundle signature is what matters at launch."
            )
        }

        if matches("a sealed resource is missing or invalid[\\s\\S]*In subcomponent:", in: output) {
            return CodeSignatureAssessment(
                outcome: .benignKnownIssue,
                explanation: "A nested subcomponent fails resource validation, which typically happens after an in-place app update. The main bundle signature remains intact."
            )
        }

        // Locally generated applets are signed with metadata that expects
        // resources which are simply absent.
        if matches("code has no resources but signature indicates they must be present", in: output) {
            return CodeSignatureAssessment(
                outcome: .benignKnownIssue,
                explanation: "Signature metadata expects resources that are absent, a common artifact of locally generated applet bundles (Steam shortcuts, URL handlers)."
            )
        }

        // Non-standard packaging confuses strict verification. When
        // Gatekeeper accepts the bundle it has been notarized by Apple,
        // which rules out tampering of the distributed build.
        if matches("invalid Info\\.plist|bundle format unrecognized|have been modified|invalid resource directory", in: output) {
            if gatekeeperAccepted == true {
                return CodeSignatureAssessment(
                    outcome: .benignKnownIssue,
                    explanation: "The bundle uses non-standard packaging that trips strict verification, but Gatekeeper accepts it as notarized."
                )
            }
            return CodeSignatureAssessment(
                outcome: .needsReview,
                explanation: "The bundle layout or plist confuses strict verification and Gatekeeper does not accept it either. Confirm the app was installed from its official source."
            )
        }

        // Unsigned bundles are common (local applets, some FOSS builds,
        // system utilities) but deserve a look rather than a scare.
        if matches("code object is not signed at all", in: output) {
            if isSystemUtilityLocation(bundlePath) {
                return CodeSignatureAssessment(
                    outcome: .needsReview,
                    explanation: "Unsigned bundle in a system utility location. The OS and package managers ship many small unsigned helper binaries there."
                )
            }
            return CodeSignatureAssessment(
                outcome: .needsReview,
                explanation: "This bundle is not code signed at all, so its publisher cannot be verified. Some tools legitimately ship unsigned (locally generated launchers, ad-hoc builds); confirm it comes from a source you trust."
            )
        }

        // Resource drift on the main bundle: frequent after in-place
        // updates, but it is also what tampering looks like.
        if matches("a sealed resource is missing or invalid", in: output) {
            return CodeSignatureAssessment(
                outcome: .needsReview,
                explanation: "Resource validation failed on the main bundle. This often happens after an in-place update, but can also indicate tampering. Verify the app updates through its official channel."
            )
        }

        if matches("unsealed contents present in the bundle root", in: output) {
            return CodeSignatureAssessment(
                outcome: .needsReview,
                explanation: "The bundle contains files at its root that are not covered by the signature, common after updates that drop files next to the executable. Confirm the app updated through its official channel."
            )
        }

        // Unambiguous signature failures.
        if matches("expired|revoked", in: output) {
            return CodeSignatureAssessment(
                outcome: .potentiallyCompromised,
                explanation: "The signing certificate is expired or revoked: the app was signed in the past but the signature is no longer valid, which can indicate the bundle was modified after signing."
            )
        }

        if matches("resource envelope is bad", in: output) {
            return CodeSignatureAssessment(
                outcome: .potentiallyCompromised,
                explanation: "The code signature resource envelope is corrupted, which can indicate the bundle was modified after signing."
            )
        }

        return CodeSignatureAssessment(
            outcome: .potentiallyCompromised,
            explanation: "codesign rejected the bundle."
        )
    }

    private static let systemUtilityPrefixes = [
        "/usr/sbin/",
        "/usr/libexec/",
        "/usr/lib/",
        "/sbin/",
        "/bin/",
        "/usr/local/",
        "/opt/homebrew/"
    ]

    private static func isSystemUtilityLocation(_ path: String) -> Bool {
        systemUtilityPrefixes.contains { path.hasPrefix($0) }
    }

    private static func matches(_ pattern: String, in text: String) -> Bool {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return false }
        let range = NSRange(text.startIndex..., in: text)
        return regex.firstMatch(in: text, range: range) != nil
    }
}
