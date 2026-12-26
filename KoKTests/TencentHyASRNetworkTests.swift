//
//  TencentHyASRNetworkTests.swift
//  KoKTests
//
//  混元 ASR 只对境内出口开放：会话必须显式清空系统代理，否则开着 VPN 的用户
//  会拿到 4001「Not support [engine_model_type: Hy-ASR]」，语音输入整体不可用。
//

import XCTest

final class TencentHyASRNetworkTests: XCTestCase {

    func testASRSessionDoesNotFollowSystemProxy() {
        let configuration = TencentHyASRNetwork.session.configuration
        let proxies = configuration.connectionProxyDictionary ?? [:]
        XCTAssertTrue(proxies.isEmpty, "腾讯云 ASR 会话必须清空代理字典，否则会走系统代理的境外出口")
    }

    func testASRSessionIsNotTheSharedSession() {
        // 共享会话跟随系统代理；专用会话不能退化成它。
        XCTAssertFalse(TencentHyASRNetwork.session === URLSession.shared)
    }

    func testLegacyEngineNameIsAvailableForRetry() {
        XCTAssertEqual(TencentHyASRSigner.engineModel, "Hy-ASR")
        XCTAssertEqual(TencentHyASRSigner.legacyEngineModel, "Hy-ASR-3.0-preview")
    }

    func testEngineRejectionMessageExplainsTheRealCause() {
        let message = TencentHyASRError.handshakeMessage(
            code: 4001,
            message: "参数不合法(Not support [engine_model_type: Hy-ASR])"
        )
        XCTAssertTrue(message.contains("代理") || message.contains("VPN"), "必须提示用户关掉代理 / 改直连")
        XCTAssertTrue(message.contains("系统（本机）"), "必须给出可行动的替代方案")
        XCTAssertFalse(message.contains("参数不合法：参数不合法"), "不要把腾讯云原文再套一层「参数不合法」")
    }
}
