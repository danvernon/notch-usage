import Foundation

/// Pay-as-you-go credit balance that sits alongside the subscription.
///
/// Hidden entirely from the UI when `isEnabled` is false — showing a £0 / 0%
/// credit meter to someone who has never opted in is noise, not information.
public struct ExtraUsage: Sendable, Equatable {
    public let isEnabled: Bool
    public let monthlyLimit: Int
    public let usedCredits: Int
    public let percent: Int
    public let currency: String
    public let decimalPlaces: Int
    public let disabledReason: String?

    public init(
        isEnabled: Bool,
        monthlyLimit: Int,
        usedCredits: Int,
        percent: Int,
        currency: String,
        decimalPlaces: Int,
        disabledReason: String?
    ) {
        self.isEnabled = isEnabled
        self.monthlyLimit = monthlyLimit
        self.usedCredits = usedCredits
        self.percent = percent
        self.currency = currency
        self.decimalPlaces = decimalPlaces
        self.disabledReason = disabledReason
    }

    /// Amounts arrive in minor units (pence/cents) with an explicit
    /// `decimalPlaces`, so never assume 100 — some currencies use 0 or 3.
    public var limitMajorUnits: Double {
        Double(monthlyLimit) / pow(10, Double(decimalPlaces))
    }

    public var usedMajorUnits: Double {
        Double(usedCredits) / pow(10, Double(decimalPlaces))
    }
}
