import Foundation

public struct ModelPricingRate: Codable, Sendable, Equatable {
    public let inputPer1M: Double
    public let cacheReadPer1M: Double
    public let cacheWritePer1M: Double
    public let outputPer1M: Double

    public init(inputPer1M: Double, cacheReadPer1M: Double, cacheWritePer1M: Double, outputPer1M: Double) {
        self.inputPer1M = inputPer1M
        self.cacheReadPer1M = cacheReadPer1M
        self.cacheWritePer1M = cacheWritePer1M
        self.outputPer1M = outputPer1M
    }
}

public struct TokenCostResult: Sendable, Equatable {
    public let inputUSD: Double
    public let cacheReadUSD: Double
    public let cacheWriteUSD: Double
    public let outputUSD: Double
    public let cacheSavingsUSD: Double

    public var totalUSD: Double {
        inputUSD + cacheReadUSD + cacheWriteUSD + outputUSD
    }
}

/// API-equivalent model pricing catalog (matching T3 Code's API estimate methodology) with optional JSON override.
public struct ModelPricingCatalog: @unchecked Sendable {
    private let overrides: [String: ModelPricingRate]

    public init(overrideFileURL: URL? = UsageInfoPaths.customPricingFile) {
        if let url = overrideFileURL,
           let data = try? Data(contentsOf: url),
           let decoded = try? JSONDecoder().decode([String: ModelPricingRate].self, from: data) {
            var lower: [String: ModelPricingRate] = [:]
            for (k, v) in decoded { lower[k.lowercased()] = v }
            self.overrides = lower
        } else {
            self.overrides = [:]
        }
    }

    public init(overrides: [String: ModelPricingRate]) {
        var lower: [String: ModelPricingRate] = [:]
        for (k, v) in overrides { lower[k.lowercased()] = v }
        self.overrides = lower
    }

    public func rate(for modelName: String, provider: ProviderID) -> ModelPricingRate {
        let m = modelName.lowercased()

        if let exact = overrides[m] { return exact }
        for (prefix, rate) in overrides where m.hasPrefix(prefix) {
            return rate
        }

        // Claude family
        if m.contains("opus-5-5") || m.contains("opus-5.5") || m.contains("opus-5") {
            return ModelPricingRate(inputPer1M: 4.00, cacheReadPer1M: 0.20, cacheWritePer1M: 8.00, outputPer1M: 20.00)
        }
        if m.contains("opus") {
            return ModelPricingRate(inputPer1M: 15.00, cacheReadPer1M: 1.50, cacheWritePer1M: 18.75, outputPer1M: 75.00)
        }
        if m.contains("sonnet-5") || m.contains("fable") {
            return ModelPricingRate(inputPer1M: 2.00, cacheReadPer1M: 0.10, cacheWritePer1M: 4.00, outputPer1M: 10.00)
        }
        if m.contains("sonnet") {
            return ModelPricingRate(inputPer1M: 3.00, cacheReadPer1M: 0.30, cacheWritePer1M: 3.75, outputPer1M: 15.00)
        }
        if m.contains("haiku") {
            return ModelPricingRate(inputPer1M: 0.80, cacheReadPer1M: 0.08, cacheWritePer1M: 1.00, outputPer1M: 4.00)
        }

        // Gemini / Antigravity family
        if m.contains("flash") {
            return ModelPricingRate(inputPer1M: 0.15, cacheReadPer1M: 0.03, cacheWritePer1M: 0.15, outputPer1M: 0.60)
        }
        if m.contains("gemini") || m.contains("neon") || m.contains("hydrogen") || m.contains("carbon") || m.contains("argon") {
            return ModelPricingRate(inputPer1M: 1.25, cacheReadPer1M: 0.125, cacheWritePer1M: 1.25, outputPer1M: 5.00)
        }

        // OpenAI / Codex family
        if m.contains("mini") || m.contains("nano") {
            return ModelPricingRate(inputPer1M: 0.40, cacheReadPer1M: 0.10, cacheWritePer1M: 0.40, outputPer1M: 1.60)
        }
        if m.contains("gpt") || m.contains("codex") || m.contains("o3") || m.contains("o4") || m.contains("o1") {
            return ModelPricingRate(inputPer1M: 2.00, cacheReadPer1M: 0.25, cacheWritePer1M: 2.00, outputPer1M: 8.00)
        }

        // Provider defaults
        switch provider {
        case .claude:
            return ModelPricingRate(inputPer1M: 3.00, cacheReadPer1M: 0.20, cacheWritePer1M: 4.00, outputPer1M: 15.00)
        case .antigravity, .geminiCLI:
            return ModelPricingRate(inputPer1M: 1.00, cacheReadPer1M: 0.10, cacheWritePer1M: 1.00, outputPer1M: 4.00)
        default:
            return ModelPricingRate(inputPer1M: 2.00, cacheReadPer1M: 0.25, cacheWritePer1M: 2.00, outputPer1M: 8.00)
        }
    }

    public func cost(
        model: String,
        provider: ProviderID,
        inputTokens: Int,
        cacheReadTokens: Int,
        cacheWriteTokens: Int,
        outputTokens: Int
    ) -> TokenCostResult {
        let r = rate(for: model, provider: provider)
        let inpUSD = (Double(max(0, inputTokens)) / 1_000_000.0) * r.inputPer1M
        let crUSD = (Double(max(0, cacheReadTokens)) / 1_000_000.0) * r.cacheReadPer1M
        let cwUSD = (Double(max(0, cacheWriteTokens)) / 1_000_000.0) * r.cacheWritePer1M
        let outUSD = (Double(max(0, outputTokens)) / 1_000_000.0) * r.outputPer1M
        let savingsUSD = (Double(max(0, cacheReadTokens)) / 1_000_000.0) * max(0, r.inputPer1M - r.cacheReadPer1M)
        return TokenCostResult(
            inputUSD: inpUSD,
            cacheReadUSD: crUSD,
            cacheWriteUSD: cwUSD,
            outputUSD: outUSD,
            cacheSavingsUSD: savingsUSD
        )
    }
}
