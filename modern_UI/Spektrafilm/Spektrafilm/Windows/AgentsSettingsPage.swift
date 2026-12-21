// SPDX-FileCopyrightText: 2026 LittleSixNine
// SPDX-License-Identifier: GPL-3.0-or-later
// Applies only to FrameMatter contributions; upstream notices are retained. See COPYRIGHT.txt.

//  AgentsSettingsPage.swift — Settings ▸ Agents (RFC-026 §6).
//
//  Three groups: the switch (off by default, and the only thing standing
//  between another program and the person's frames), the `framematter`
//  command, and the lines that add the MCP server to an agent. Everything an
//  agent could be told to type is shown here with a Copy button, because a
//  configuration line retyped from a screenshot is how a path with a space in
//  it breaks.

import AppKit
import SwiftUI

struct AgentsSettingsPage: View {
    @AppStorage(AgentAccess.key) private var enabled = false
    @AppStorage(AgentAccess.denyEdits) private var denyEdits = false
    @AppStorage(AgentAccess.denyExports) private var denyExports = false
    @State private var install = AgentAccess.installState
    @State private var installError: String?
    @State private var copied: String?

    var body: some View {
        SettingsGroup(L(.setAgentsAccess)) {
            Group {
                VStack(alignment: .leading, spacing: 4) {
                    SettingsToggle(label: L(.setAgentsToggle), isOn: $enabled)
                    caption(L("Allows local tools to read and preview photos. Turning off blocks connected clients too.", zh: "开启后允许本机工具读取与预览照片。关闭后，已连接的工具也会失去访问权限。"))
                    SettingsToggle(label: L("Allow editing and processing", zh: "允许编辑和显影"), isOn: Binding(get: { !denyEdits }, set: { denyEdits = !$0 })).disabled(!enabled)
                    SettingsToggle(label: L("Allow exporting and saving previews", zh: "允许导出和另存预览"), isOn: Binding(get: { !denyExports }, set: { denyExports = !$0 })).disabled(!enabled)
                }
            }
        }
        SettingsGroup(L(.setAgentsCommandLine)) {
            Group {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 10) {
                        Text(statusText).font(.system(size: 13)).foregroundStyle(Theme.text)
                        Spacer(minLength: 0)
                        if install != .absent {
                            action(L(.setAgentsUninstall)) { run(AgentAccess.uninstall) }
                        }
                        action(install == .absent ? L(.setAgentsInstall) : L(.setAgentsReinstall)) {
                            run(AgentAccess.install)
                        }
                    }
                    code(AgentAccess.installURL.path.replacingOccurrences(
                        of: FileManager.default.homeDirectoryForCurrentUser.path, with: "~"))
                    caption(L(.setAgentsInstallCaption))
                    if let installError { caption(installError).foregroundStyle(Theme.accent) }
                }
            }
        }
        SettingsGroup(L(.setAgentsMCP)) {
            Group {
                VStack(alignment: .leading, spacing: 6) {
                    caption(L("Use a client with local stdio support. No network address is needed.", zh: "适用于支持本地 stdio 的客户端，无需填写网络地址。"))
                    snippet(L(.setAgentsGenericConfig), AgentAccess.genericMCPConfig)
                    snippet(L(.setAgentsCodex), AgentAccess.codexCommand)
                    snippet(L(.setAgentsClaudeCode), AgentAccess.claudeCodeCommand)
                }
            }
        }
        DisclosureGroup(L(.setAgentsTools)) {
            Group {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(AgentTools.all, id: \.name) { t in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(t.name).font(.system(size: 12, design: .monospaced))
                                .foregroundStyle(Theme.text)
                                .frame(width: 155, alignment: .leading)
                            Text(firstSentence(t.summary)).font(.system(size: 13)).foregroundStyle(Theme.secondaryText)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
        }
    }



    private var statusText: String {
        switch install {
        case .absent: L(.setAgentsNotInstalled)
        case .current: L(.setAgentsInstalled)
        case .other: L(.setAgentsInstalledOther)
        }
    }

    private func run(_ f: () throws -> Void) {
        do { try f(); installError = nil } catch { installError = "\(error)" }
        install = AgentAccess.installState
    }

    private func action(_ title: String, _ act: @escaping () -> Void) -> some View {
        Button(title, action: act)
            .buttonStyle(.bordered).font(.system(size: 13))
    }

    private func snippet(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(title).font(.system(size: 14)).foregroundStyle(Theme.text)
                Spacer(minLength: 0)
                action(copied == title ? L(.setAgentsCopied) : L(.setAgentsCopy)) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                    copied = title
                }
            }
            DisclosureGroup(L("Show configuration", zh: "查看配置")) { code(text) }
                .task(id: copied) {
                    guard copied == title else { return }
                    try? await Task.sleep(for: .seconds(2))
                    if !Task.isCancelled { copied = nil }
                }
        }
    }

    private func code(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12, design: .monospaced))
            .foregroundStyle(Theme.secondaryText)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 8).padding(.vertical, 6)
            .background(Theme.plot, in: RoundedRectangle(cornerRadius: 4))
    }

    private func caption(_ text: String) -> Text {
        Text(text).font(.system(size: 13)).foregroundStyle(Theme.secondaryText)
    }

    private func firstSentence(_ s: String) -> String {
        guard let r = s.range(of: ". ") else { return s }
        return String(s[..<r.lowerBound]) + "."
    }
}
