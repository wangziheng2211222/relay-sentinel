import SwiftUI
import AppKit

struct RootView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        ZStack {
            Theme.background.ignoresSafeArea()

            if model.shouldShowWelcome {
                WelcomeView()
                    .transition(.opacity)
            } else {
                HStack(spacing: 0) {
                    SidebarView()
                    mainColumn
                }
                .transition(.opacity)
            }

            if let toast = model.toastMessage {
                VStack {
                    Spacer()
                    ToastView(message: toast)
                        .padding(.bottom, 24)
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .allowsHitTesting(false)
            }
        }
        .animation(.easeOut(duration: 0.2), value: model.toastMessage)
        .animation(.easeOut(duration: 0.22), value: model.shouldShowWelcome)
        .sheet(item: $model.loginSheetSite) { site in
            LoginSheetView(site: site)
        }
        .sheet(isPresented: $model.showAddSiteSheet) {
            AddSiteSheet()
        }
        .onAppear {
            AppDelegate.openMainHandler = {
                openWindow(id: "main")
                NSApp.activate(ignoringOtherApps: true)
            }
        }
    }

    private var mainColumn: some View {
        VStack(spacing: 0) {
            if model.activeNeedsLogin && model.activeSnapshot != nil {
                SessionBanner()
            } else if let error = model.activeError {
                ErrorBanner(message: error)
            }
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private var content: some View {
        switch model.selectedSection {
        case .overview:
            DashboardView()
        case .models:
            ModelsView()
        case .verify:
            VerificationView()
        case .compare:
            CompareView()
        case .orders:
            OrdersView()
        case .settings:
            SettingsView()
        }
    }
}

struct SessionBanner: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.orange)
            VStack(alignment: .leading, spacing: 1) {
                Text("登录已过期，当前显示上次数据")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
            }
            Spacer(minLength: 10)
            Button("重新登录") {
                model.startLogin(for: model.activeSite)
            }
            .buttonStyle(PrimaryButtonStyle(compact: true))
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 9)
        .background(Theme.orange.opacity(0.10))
        .overlay(alignment: .bottom) {
            Rectangle().fill(Theme.orange.opacity(0.22)).frame(height: 1)
        }
    }
}

struct ErrorBanner: View {
    @EnvironmentObject private var model: AppModel
    let message: String

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "wifi.exclamationmark")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.red)
            Text(message)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.textPrimary)
                .lineLimit(2)
            Spacer(minLength: 10)
            if model.activeSnapshot != nil {
                Text("显示的是上次缓存")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.textSecondary)
            }
            Button("重试") {
                model.refresh(manual: true)
            }
            .buttonStyle(SecondaryButtonStyle(compact: true))
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 9)
        .background(Theme.red.opacity(0.08))
        .overlay(alignment: .bottom) {
            Rectangle().fill(Theme.red.opacity(0.18)).frame(height: 1)
        }
    }
}

struct LoadingStateView: View {
    let title: String

    var body: some View {
        VStack(spacing: 12) {
            ProgressView()
                .controlSize(.small)
            Text(title)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(Theme.textSecondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}