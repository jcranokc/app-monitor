import XCTest
@testable import AppMonitorCore

final class CodeSignatureAssessmentTests: XCTestCase {
    // MARK: - Classifier (pure)

    func testValidVerificationIsValid() {
        let assessment = CodeSignatureAssessment.classify(
            bundlePath: "/Applications/App.app",
            verifyOutput: "",
            verifyExitCode: 0,
            gatekeeperAccepted: nil
        )
        XCTAssertEqual(assessment.outcome, .valid)
    }

    func testResourceForkDetritusIsBenign() {
        let assessment = CodeSignatureAssessment.classify(
            bundlePath: "/Applications/Google Chrome.app",
            verifyOutput: "/Applications/Google Chrome.app: resource fork, Finder information, or similar detritus not allowed",
            verifyExitCode: 1,
            gatekeeperAccepted: true
        )
        XCTAssertEqual(assessment.outcome, .benignKnownIssue)
    }

    func testUnsignedSubcomponentIsBenign() {
        let assessment = CodeSignatureAssessment.classify(
            bundlePath: "/Applications/Spotify.app",
            verifyOutput: "/Applications/Spotify.app: code object is not signed at all\nIn subcomponent: /Applications/Spotify.app/Contents/MacOS/Spotify.sig",
            verifyExitCode: 1,
            gatekeeperAccepted: false
        )
        XCTAssertEqual(assessment.outcome, .benignKnownIssue)
    }

    func testSealedResourceFailureInSubcomponentIsBenign() {
        let assessment = CodeSignatureAssessment.classify(
            bundlePath: "/Applications/DBeaver.app",
            verifyOutput: "/Applications/DBeaver.app: a sealed resource is missing or invalid\nIn subcomponent: /Applications/DBeaver.app/Contents/Eclipse/dbexchange.jar",
            verifyExitCode: 1,
            gatekeeperAccepted: false
        )
        XCTAssertEqual(assessment.outcome, .benignKnownIssue)
    }

    func testMissingResourcesWithSignatureIsBenign() {
        let assessment = CodeSignatureAssessment.classify(
            bundlePath: "/Users/dev/Applications/Claude Code URL Handler.app",
            verifyOutput: "code has no resources but signature indicates they must be present",
            verifyExitCode: 1,
            gatekeeperAccepted: false
        )
        XCTAssertEqual(assessment.outcome, .benignKnownIssue)
    }

    func testInvalidInfoPlistWithGatekeeperAcceptanceIsBenign() {
        let assessment = CodeSignatureAssessment.classify(
            bundlePath: "/Applications/Notarized.app",
            verifyOutput: "/Applications/Notarized.app: invalid Info.plist (plist or signature have been modified)",
            verifyExitCode: 1,
            gatekeeperAccepted: true
        )
        XCTAssertEqual(assessment.outcome, .benignKnownIssue)
    }

    func testInvalidInfoPlistWithoutGatekeeperAcceptanceNeedsReview() {
        let assessment = CodeSignatureAssessment.classify(
            bundlePath: "/Applications/Unknown.app",
            verifyOutput: "/Applications/Unknown.app: invalid Info.plist (plist or signature have been modified)",
            verifyExitCode: 1,
            gatekeeperAccepted: false
        )
        XCTAssertEqual(assessment.outcome, .needsReview)
    }

    func testBundleFormatUnrecognizedNeedsReviewWhenGatekeeperRejects() {
        let assessment = CodeSignatureAssessment.classify(
            bundlePath: "/Applications/Tool.app",
            verifyOutput: "/Applications/Tool.app: bundle format unrecognized, invalid, or unsuitable",
            verifyExitCode: 1,
            gatekeeperAccepted: nil
        )
        XCTAssertEqual(assessment.outcome, .needsReview)
    }

    func testPlainUnsignedBundleNeedsReview() {
        let assessment = CodeSignatureAssessment.classify(
            bundlePath: "/Users/dev/Applications/Steam Shortcut.app",
            verifyOutput: "/Users/dev/Applications/Steam Shortcut.app: code object is not signed at all",
            verifyExitCode: 1,
            gatekeeperAccepted: false
        )
        XCTAssertEqual(assessment.outcome, .needsReview)
    }

    func testPlainUnsignedBundleInSystemUtilityLocationNeedsReview() {
        let assessment = CodeSignatureAssessment.classify(
            bundlePath: "/opt/homebrew/bin/Some Tool.app",
            verifyOutput: "code object is not signed at all",
            verifyExitCode: 1,
            gatekeeperAccepted: false
        )
        XCTAssertEqual(assessment.outcome, .needsReview)
    }

    func testSealedResourceFailureOnMainBundleNeedsReview() {
        let assessment = CodeSignatureAssessment.classify(
            bundlePath: "/Applications/Tampered.app",
            verifyOutput: "/Applications/Tampered.app: a sealed resource is missing or invalid",
            verifyExitCode: 1,
            gatekeeperAccepted: false
        )
        XCTAssertEqual(assessment.outcome, .needsReview)
    }

    func testUnsealedContentsNeedReview() {
        let assessment = CodeSignatureAssessment.classify(
            bundlePath: "/Applications/Updated.app",
            verifyOutput: "unsealed contents present in the bundle root",
            verifyExitCode: 1,
            gatekeeperAccepted: false
        )
        XCTAssertEqual(assessment.outcome, .needsReview)
    }

    func testExpiredCertificateIsPotentiallyCompromised() {
        let assessment = CodeSignatureAssessment.classify(
            bundlePath: "/Applications/Old.app",
            verifyOutput: "certificate expired",
            verifyExitCode: 1,
            gatekeeperAccepted: false
        )
        XCTAssertEqual(assessment.outcome, .potentiallyCompromised)
    }

    func testBadResourceEnvelopeIsPotentiallyCompromised() {
        let assessment = CodeSignatureAssessment.classify(
            bundlePath: "/Applications/Broken.app",
            verifyOutput: "resource envelope is bad",
            verifyExitCode: 1,
            gatekeeperAccepted: false
        )
        XCTAssertEqual(assessment.outcome, .potentiallyCompromised)
    }

    func testUnknownFailureIsPotentiallyCompromised() {
        let assessment = CodeSignatureAssessment.classify(
            bundlePath: "/Applications/Mystery.app",
            verifyOutput: "some completely unknown codesign failure",
            verifyExitCode: 1,
            gatekeeperAccepted: false
        )
        XCTAssertEqual(assessment.outcome, .potentiallyCompromised)
    }

    // MARK: - Auditor integration (stubbed command runner)

    private func makeTemporaryBundle() throws -> String {
        let directory = NSTemporaryDirectory()
            .appending("AppMonitorHealthTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            atPath: directory,
            withIntermediateDirectories: true
        )
        addTeardownBlock {
            try? FileManager.default.removeItem(atPath: directory)
        }
        return directory
    }

    private func makeApp(path: String) -> MonitoredApp {
        MonitoredApp(
            id: "health-test-\(UUID().uuidString)",
            name: "HealthTestApp",
            bundleIdentifier: "com.example.healthtest",
            version: "1.0",
            path: path,
            isUserFacing: true
        )
    }

    private func stubRunner(
        deepVerify: CommandResult,
        plainVerify: CommandResult,
        spctl: CommandResult
    ) -> (String, [String]) -> CommandResult {
        return { executable, arguments in
            if executable.hasSuffix("codesign") {
                return arguments.contains("--deep") ? deepVerify : plainVerify
            }
            if executable.hasSuffix("spctl") {
                return spctl
            }
            return CommandResult(exitCode: 1, output: "unexpected command \(executable)")
        }
    }

    private func finding(_ findings: [AppHealthFinding], titled title: String) -> AppHealthFinding? {
        findings.first { $0.title == title }
    }

    func testDeepVerificationSuccessReportsValidSignature() throws {
        let path = try makeTemporaryBundle()
        let auditor = AppHealthAuditor(
            commandRunner: stubRunner(
                deepVerify: CommandResult(exitCode: 0, output: ""),
                plainVerify: CommandResult(exitCode: 0, output: ""),
                spctl: CommandResult(exitCode: 0, output: "accepted")
            )
        )

        let findings = auditor.audit(app: makeApp(path: path))
        let signature = try XCTUnwrap(finding(findings, titled: "Code Signature Valid"))
        XCTAssertEqual(signature.severity, .info)
        XCTAssertFalse(findings.contains { $0.severity == .critical })
    }

    func testUpdaterDetritusIsDowngradedToAdvisory() throws {
        let path = try makeTemporaryBundle()
        let auditor = AppHealthAuditor(
            commandRunner: stubRunner(
                deepVerify: CommandResult(
                    exitCode: 1,
                    output: "\(path): resource fork, Finder information, or similar detritus not allowed"
                ),
                plainVerify: CommandResult(exitCode: 1, output: "resource fork, Finder information, or similar detritus not allowed"),
                spctl: CommandResult(exitCode: 0, output: "accepted\nsource=Notarized Developer ID")
            )
        )

        let findings = auditor.audit(app: makeApp(path: path))
        let advisory = try XCTUnwrap(finding(findings, titled: "Code Signature Advisory"))
        XCTAssertEqual(advisory.severity, .info)
        XCTAssertFalse(findings.contains { $0.severity == .critical })
    }

    func testUnsignedSubcomponentIsNotCriticalEvenWhenGatekeeperRejects() throws {
        let path = try makeTemporaryBundle()
        let auditor = AppHealthAuditor(
            commandRunner: stubRunner(
                deepVerify: CommandResult(
                    exitCode: 1,
                    output: "\(path): code object is not signed at all\nIn subcomponent: \(path)/Contents/MacOS/App.sig"
                ),
                plainVerify: CommandResult(exitCode: 1, output: "code object is not signed at all"),
                spctl: CommandResult(exitCode: 3, output: "rejected")
            )
        )

        let findings = auditor.audit(app: makeApp(path: path))
        XCTAssertNotNil(finding(findings, titled: "Code Signature Advisory"))
        XCTAssertFalse(findings.contains { $0.severity == .critical })
    }

    func testNeedsReviewWithCleanPlainVerificationIsAdvisory() throws {
        let path = try makeTemporaryBundle()
        let auditor = AppHealthAuditor(
            commandRunner: stubRunner(
                deepVerify: CommandResult(
                    exitCode: 1,
                    output: "a sealed resource is missing or invalid"
                ),
                plainVerify: CommandResult(exitCode: 0, output: ""),
                spctl: CommandResult(exitCode: 0, output: "accepted")
            )
        )

        let findings = auditor.audit(app: makeApp(path: path))
        let advisory = try XCTUnwrap(finding(findings, titled: "Code Signature Advisory"))
        XCTAssertEqual(advisory.severity, .info)
        XCTAssertTrue(advisory.detail.contains("main bundle signature verifies cleanly"))
    }

    func testUnsignedBundleWithoutCleanPlainVerificationIsWarning() throws {
        let path = try makeTemporaryBundle()
        let auditor = AppHealthAuditor(
            commandRunner: stubRunner(
                deepVerify: CommandResult(
                    exitCode: 1,
                    output: "\(path): code object is not signed at all"
                ),
                plainVerify: CommandResult(exitCode: 1, output: "code object is not signed at all"),
                spctl: CommandResult(exitCode: 3, output: "rejected")
            )
        )

        let findings = auditor.audit(app: makeApp(path: path))
        let review = try XCTUnwrap(finding(findings, titled: "Code Signature Review Recommended"))
        XCTAssertEqual(review.severity, .warning)
        XCTAssertFalse(findings.contains { $0.severity == .critical })
    }

    func testBadEnvelopeStaysCritical() throws {
        let path = try makeTemporaryBundle()
        let auditor = AppHealthAuditor(
            commandRunner: stubRunner(
                deepVerify: CommandResult(exitCode: 1, output: "resource envelope is bad"),
                plainVerify: CommandResult(exitCode: 1, output: "resource envelope is bad"),
                spctl: CommandResult(exitCode: 3, output: "rejected")
            )
        )

        let findings = auditor.audit(app: makeApp(path: path))
        let critical = try XCTUnwrap(finding(findings, titled: "Code Signature Issue"))
        XCTAssertEqual(critical.severity, .critical)
    }

    func testAllInfoFindingsAppendNoLocalIssues() throws {
        let path = try makeTemporaryBundle()
        let auditor = AppHealthAuditor(
            commandRunner: stubRunner(
                deepVerify: CommandResult(exitCode: 0, output: ""),
                plainVerify: CommandResult(exitCode: 0, output: ""),
                spctl: CommandResult(exitCode: 0, output: "accepted")
            )
        )

        let findings = auditor.audit(app: makeApp(path: path))
        XCTAssertNotNil(finding(findings, titled: "No Local Issues Found"))
    }
}
