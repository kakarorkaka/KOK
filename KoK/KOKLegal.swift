//
//  KOKLegal.swift
//  KoK
//
//  备案与官网信息：只在 Info.plist 里配置，代码不写死具体号码。
//
//  网站底部展示 ICP 备案号是法规要求；App 里同步展示是给国内用户的信任信号。
//  号码放在 Info.plist 的 `KOKICPNumber`，留空时设置页不显示这一行，
//  这样换主体 / 换域名时只需要改一处，不用动代码。
//

import Foundation

enum KOKLegal {
    /// ICP 备案号，例如「粤ICP备00000000号-1」；未配置时为空。
    static var icpNumber: String {
        let value = Bundle.main.object(forInfoDictionaryKey: "KOKICPNumber") as? String ?? ""
        return value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 官网地址。
    static let website = URL(string: "https://openvoice.top")!
}
