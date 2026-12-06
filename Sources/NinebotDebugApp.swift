//
//  NinebotDebugApp.swift
//  NinebotDebug
//
//  入口：无场景状态，纯 SwiftUI 单窗口。
//

import SwiftUI

@main
struct NinebotDebugApp: App {

    var body: some Scene {
        WindowGroup {
            RootView()
                .statusBarHidden(false)
        }
    }
}
