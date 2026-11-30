import Foundation
import StoreKit

// MARK: - Subscription Manager

/// Manages DUMPSTER Pro auto-renewing subscription.
/// Pro grants a monthly credit pool (server-side) and unlocks Pro-only buttons.
@MainActor
final class SubscriptionManager: ObservableObject {

    // MARK: - Singleton
    static let shared = SubscriptionManager()

    // MARK: - Published State
    #if DEBUG
    /// DEBUG ONLY — pass the `-debugForcePro` launch argument to force-unlock Pro
    /// for local testing; ignored in release builds.
    @Published private(set) var isPro: Bool = ProcessInfo.processInfo.arguments.contains("-debugForcePro")
    #else
    @Published private(set) var isPro: Bool = false
    #endif
    @Published private(set) var products: [Product] = []
    @Published private(set) var activeProductID: String?
    @Published var isPurchasing = false
    @Published var purchaseError: String?

    // MARK: - Plans
    struct Plan: Identifiable, Equatable {
        let id: String              // StoreKit product ID
        let title: String           // "Monthly", "Yearly"
        let displayPrice: String    // Fallback if StoreKit not loaded
        let perPeriod: String       // "/month", "/year"
        let badge: String?
        let savings: String?

        // Matches web SUBSCRIPTION_PLANS and server/appleIAP.ts.
        static let all: [Plan] = [
            Plan(
                id: "com.dumpster.pro.monthly",
                title: "Monthly",
                displayPrice: "$5.99",
                perPeriod: "/month",
                badge: nil,
                savings: nil
            ),
            Plan(
                id: "com.dumpster.pro.yearly",
                title: "Yearly",
                displayPrice: "$34.99",
                perPeriod: "/year",
                badge: "Save 51%",
                savings: nil
            ),
        ]
    }

    nonisolated static let productIDs: Set<String> = ["com.dumpster.pro.monthly", "com.dumpster.pro.yearly"]

    // MARK: - Init
    private var updateListenerTask: Task<Void, Never>?

    private init() {
        updateListenerTask = listenForTransactions()
        Task {
            await fetchProducts()
            await refreshEntitlement()
        }
    }

    deinit { updateListenerTask?.cancel() }

    // MARK: - Products

    func fetchProducts() async {
        let ids = Plan.all.map { $0.id }
        do {
            let fetched = try await Product.products(for: ids)
            // Sort by price ascending
            products = fetched.sorted { $0.price < $1.price }
        } catch {
            print("[SubscriptionManager] Failed to fetch products: \(error)")
        }
    }

    // MARK: - Entitlement

    /// Walks current entitlements and updates `isPro`.
    func refreshEntitlement() async {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-debugForcePro") { isPro = true; return }
        #endif
        var active = false
        var activeID: String?
        for await result in Transaction.currentEntitlements {
            guard case .verified(let tx) = result else { continue }
            if Plan.all.contains(where: { $0.id == tx.productID }),
               tx.revocationDate == nil,
               !(tx.isUpgraded) {
                active = true
                activeID = tx.productID
            }
        }
        isPro = active
        activeProductID = activeID
    }

    /// Listens for renewals/refunds while the app is running.
    private func listenForTransactions() -> Task<Void, Never> {
        Task.detached { [weak self] in
            for await result in Transaction.updates {
                guard let self else { return }
                // CreditManager reports each purchase to the server and finishes it there.
                if case .verified = result {
                    await self.refreshEntitlement()
                }
            }
        }
    }

    // MARK: - Purchase

    func purchase(_ plan: Plan) async {
        guard let product = products.first(where: { $0.id == plan.id }) else {
            purchaseError = "Plan not available right now. Try again in a moment."
            return
        }
        isPurchasing = true
        purchaseError = nil
        defer { isPurchasing = false }

        do {
            let result = try await product.purchase()
            switch result {
            case .success(let verification):
                switch verification {
                case .verified(let tx):
                    // The server grants the credits. Finish only once it confirms (200);
                    // otherwise it stays unfinished and is re-reported later.
                    if await CreditManager.shared.reportPurchaseToServer(jws: verification.jwsRepresentation) {
                        await tx.finish()
                        CreditManager.shared.refreshSoonAndLater()
                    } else {
                        purchaseError = "Your purchase is pending and will be credited automatically."
                    }
                    await refreshEntitlement()
                case .unverified:
                    purchaseError = "Purchase could not be verified. Please contact support."
                }
            case .pending:
                purchaseError = "Purchase is pending approval."
            case .userCancelled:
                break
            @unknown default:
                break
            }
        } catch {
            purchaseError = "Purchase failed: \(error.localizedDescription)"
            CrashReporter.shared.capture(error, tags: ["op": "subscription_purchase", "plan": plan.id])
        }
    }

    func restorePurchases() async {
        do {
            try await AppStore.sync()
            await refreshEntitlement()
        } catch {
            purchaseError = "Restore failed: \(error.localizedDescription)"
            CrashReporter.shared.capture(error, tags: ["op": "subscription_restore"])
        }
    }

    // MARK: - Display Helpers

    /// Returns the localized price string for a plan, falling back to hardcoded.
    func price(for plan: Plan) -> String {
        products.first(where: { $0.id == plan.id })?.displayPrice ?? plan.displayPrice
    }
}
