//
//  BugReportTests.swift
//  BocchiPlayerTests
//
//  Help ▸ Report an Issue… opens the repository's bug report template with a filled-in body.
//

import Foundation
import KitaCore
import Testing
@testable import BocchiPlayer

struct BugReportTests {
    private let details = IssueDetails(appName: "BocchiPlayer", appVersion: "1.2.3 (build 4, Release)",
                                       macOS: "27.2.1 (26B131)", macModel: "Mac14,9", chip: "Apple M2 Pro",
                                       upscaler: "ArtCNN Fast")

    @Test func theBodyFillsInTheEnvironment() {
        let body = BocchiDiagnostics.bugReportBody(details)
        #expect(body.contains("- **BocchiPlayer version:** 1.2.3 (build 4, Release)"))
        #expect(body.contains("- **macOS version:** 27.2.1 (26B131)"))
        #expect(body.contains("- **Mac model / chip:** Mac14,9 / Apple M2 Pro"))
        #expect(body.contains("- **Upscaler setting:** ArtCNN Fast"))
        #expect(body.contains("Help ▸ Export Diagnostics…"))
    }

    /// The body stands in for the template's text, so it keeps the template's sections in order.
    @Test func theBodyKeepsTheTemplatesSections() throws {
        let template = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(".github/ISSUE_TEMPLATE/bug_report.md")
        let headings = { (text: String) in text.split(separator: "\n").filter { $0.hasPrefix("## ") }.map(String.init) }
        let expected = headings(try String(contentsOf: template, encoding: .utf8))
        #expect(!expected.isEmpty)
        #expect(headings(BocchiDiagnostics.bugReportBody(details)) == expected)
        #expect(BocchiDiagnostics.issueReporter.template == template.lastPathComponent)
    }
}
