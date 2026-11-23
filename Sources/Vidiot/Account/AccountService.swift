import Foundation
@preconcurrency import ConvexMobile

/// Vidiot has no accounts and no backend, so every cloud feature that needed one reports unavailable.
// ponytail: constant "no account" state keeps the cloud call sites compiling; delete this with the
// cloud features (generation, cloud captions, hosted agent) or replace it when a backend exists.
@MainActor @Observable
final class AccountService {
    static let shared = AccountService()

    /// No backend is configured, and none can be.
    let isMisconfigured = true
    let isSignedIn = false
    let aiAllowed = false
    let isPaid = false
    let hasCredits = false
    let spentCredits = 0
    let remainingCredits = 0
    let budgetCredits: Int? = nil
    let convex: ConvexClientWithAuth<String>? = nil

    private init() {}
}
