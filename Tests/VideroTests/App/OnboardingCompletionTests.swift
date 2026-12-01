import Foundation
import Testing
@testable import Videro

@Suite("Onboarding completion")
struct OnboardingCompletionTests {
    @Test func showsUntilMarkedCompleted() throws {
        let suiteName = "OnboardingCompletionTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        #expect(!OnboardingCompletion.isCompleted(in: defaults))
        OnboardingCompletion.markCompleted(in: defaults)
        #expect(OnboardingCompletion.isCompleted(in: defaults))
        #expect(defaults.bool(forKey: OnboardingCompletion.defaultsKey))
    }

    @Test func onlyAnInstallWithAProjectRegistryCountsAsExisting() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("onboarding-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let registry = directory.appendingPathComponent(Project.registryFilename)

        #expect(await !OnboardingCompletion.isExistingInstall(registryURL: registry))
        try Data("[]".utf8).write(to: registry)
        #expect(await OnboardingCompletion.isExistingInstall(registryURL: registry))
    }
}
