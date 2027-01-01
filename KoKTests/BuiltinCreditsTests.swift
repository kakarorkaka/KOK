//
//  BuiltinCreditsTests.swift
//  KoKTests
//
//  阶段三：Pro 的「本月额度」在客户端的读法。
//
//  新服务端会多返回 plan / month / credits / proUntil；老服务端没有这些字段，
//  所以解码必须向后兼容——不然升级了服务端、旧客户端就全挂。
//

import XCTest

final class BuiltinCreditsTests: XCTestCase {

    private let baseJSON = """
    "day":"2026-12-28","model":"kok-flash",
    "install":{"limit":50,"used":3,"remaining":47},
    "ip":{"limit":150,"used":4,"remaining":146},
    "global":{"limit":2000,"used":10,"remaining":1990}
    """

    func testDecodesOldUsageWithoutCreditsFields() throws {
        let json = "{\"day\":\"2026-12-28\",\"model\":\"kok-flash\",\"install\":{\"limit\":50,\"used\":3,\"remaining\":47},\"ip\":{\"limit\":150,\"used\":4,\"remaining\":146},\"global\":{\"limit\":2000,\"used\":10,\"remaining\":1990}}"
        let usage = try JSONDecoder().decode(BuiltinServiceUsage.self, from: Data(json.utf8))

        XCTAssertFalse(usage.isPro, "老服务端没有 plan 字段，按免费算")
        XCTAssertNil(usage.credits)
        XCTAssertEqual(usage.voiceQuota, .unavailable)
        XCTAssertFalse(usage.voiceQuota.isEmpty)
        XCTAssertEqual(usage.install.remaining, 47)
    }

    func testDailyQuotaDoesNotReuseChatNumbers() throws {
        let json = "{\(baseJSON),\"asrInstall\":{\"limit\":12,\"used\":12,\"remaining\":0}}"
        let usage = try JSONDecoder().decode(BuiltinServiceUsage.self, from: Data(json.utf8))
        XCTAssertEqual(usage.textQuota, .count(remaining: 47, limit: 50))
        XCTAssertTrue(usage.voiceQuota.isEmpty)
        XCTAssertEqual(QuotaReading(daily: .init(limit: 0, used: 1, remaining: nil)), .unlimited)
        XCTAssertEqual(QuotaReading(credit: .init(limit: 0, remaining: 0)), .count(remaining: 0, limit: 0))
    }

    func testVoiceRecoveryOnlyForKnownVoiceErrorsAndPreservesPreferences() throws {
        let name = "KoK-QuotaTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(false, forKey: "voice_typing_polish")
        XCTAssertTrue(VoiceQuotaRecovery.isExhausted("本月的内置语音识别额度已用完"))
        XCTAssertTrue(VoiceQuotaRecovery.isExhausted("内置语音识别今日总用量已用完"))
        XCTAssertFalse(VoiceQuotaRecovery.isExhausted("内置语音识别连不上"))
        XCTAssertFalse(VoiceQuotaRecovery.isExhausted("今日内置额度已用完"))
        VoiceQuotaRecovery.selectSystem(defaults: defaults)
        XCTAssertEqual(defaults.string(forKey: VoiceRecognitionSettings.backendKey), VoiceRecognitionBackend.system.rawValue)
        XCTAssertFalse(defaults.bool(forKey: "voice_typing_polish"))
    }

    func testDecodesProUsageWithMonthlyCredits() throws {
        let json = "{\"day\":\"2026-12-28\",\"model\":\"kok-flash\",\"month\":\"2026-12\",\"plan\":\"pro\",\"proUntil\":\"2027-01-27\",\"credits\":{\"chat\":{\"limit\":3000,\"remaining\":2990},\"asr\":{\"limit\":600,\"remaining\":599}},\(baseJSON)}"
        let usage = try JSONDecoder().decode(BuiltinServiceUsage.self, from: Data(json.utf8))

        XCTAssertTrue(usage.isPro)
        XCTAssertEqual(usage.proUntil, "2027-01-27")
        XCTAssertEqual(usage.credits?.chat.remaining, 2990)
        XCTAssertEqual(usage.credits?.asr.limit, 600)
        XCTAssertEqual(usage.textQuota, .count(remaining: 2990, limit: 3000))
        XCTAssertEqual(usage.voiceQuota, .count(remaining: 599, limit: 600))
    }

    func testDecodesRedeemResult() throws {
        let json = "{\"ok\":true,\"plan\":\"pro\",\"proUntil\":\"2027-01-27\",\"label\":\"内测 01\",\"credits\":{\"chat\":{\"limit\":3000,\"remaining\":3000},\"asr\":{\"limit\":600,\"remaining\":600}}}"
        let result = try JSONDecoder().decode(BuiltinRedeemResult.self, from: Data(json.utf8))

        XCTAssertTrue(result.ok)
        XCTAssertEqual(result.plan, "pro")
        XCTAssertEqual(result.label, "内测 01")
        XCTAssertEqual(result.credits?.chat.remaining, 3000)
    }

    func testRedeemEndpointDerivesFromChatEndpoint() {
        XCTAssertTrue(KOKBuiltinService.redeemEndpoint.hasSuffix("/v1/redeem"))
        XCTAssertTrue(KOKBuiltinService.usageEndpoint.hasSuffix("/v1/usage"))
        XCTAssertTrue(KOKBuiltinService.asrSignEndpoint.hasSuffix("/v1/asr/hy/sign"))
    }

    func testMonthlyQuotaExhaustionIsNotDescribedAsDaily() {
        let monthly = APIProblem(detail: "{\"error\":{\"code\":\"kok_quota_exceeded\",\"message\":\"本月的内置额度已用完！下个月 1 日会重置；也可以添加自己的服务商继续使用。\"}}")
        let daily = APIProblem(detail: "{\"error\":{\"code\":\"kok_quota_exceeded\",\"message\":\"今日内置额度已用完\"}}")

        if case .builtinCreditsExceeded = monthly {} else {
            XCTFail("月度额度用完应归为 builtinCreditsExceeded")
        }
        if case .builtinQuotaExceeded = daily {} else {
            XCTFail("每日额度用完应归为 builtinQuotaExceeded")
        }
        XCTAssertTrue(monthly.hint?.contains("本月") == true)
        XCTAssertTrue(monthly.hint?.contains("下个月") == true)
        XCTAssertFalse(monthly.hint?.contains("明天") == true, "月度额度不能再说成明天恢复")
        XCTAssertTrue(monthly.needsEngineSettings)
    }

    func testQuotaLevelClassifiesMonthlyCredits() {
        XCTAssertEqual(BuiltinQuotaLevel.classify(remaining: 3000, limit: 3000), .healthy)
        XCTAssertEqual(BuiltinQuotaLevel.classify(remaining: 100, limit: 3000), .low)
        XCTAssertEqual(BuiltinQuotaLevel.classify(remaining: 0, limit: 3000), .exhausted)
    }
}
