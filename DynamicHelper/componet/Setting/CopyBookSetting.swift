//
//  CopyBookSetting.swift
//  DynamicHelper
//
//  Created by 吳佳昇 on 2025/9/24.
//

import SwiftUI

struct CopyBookSetting: View {
    @ObservedObject private var clipboard = ClipboardManager.shared
    @State private var shouldSaveCopyBook_: Bool = shouldSaveCopyBook
    @State private var autoRecord_: Bool = autoRecordCopyBook
    @State private var ignoreConcealed_: Bool = ignoreConcealedCopyBook
    @State private var showCopyToast_: Bool = showCopyToastWhenHidden
    @State private var maxItems_: Int = copyBookMaxItems

    private let maxItemOptions = [10, 20, 30, 50]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("自動記錄剪貼簿")
                    Text("複製文字、連結、色碼、圖片或檔案時自動保存")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Toggle("", isOn: $autoRecord_)
                    .labelsHidden()
                    .toggleStyle(.switch)
            }

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("忽略密碼與隱私內容")
                    Text("自動略過密碼管理器或標記為隱私/暫存的剪貼簿內容")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Toggle("", isOn: $ignoreConcealed_)
                    .labelsHidden()
                    .toggleStyle(.switch)
            }

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("未展開時顯示「已複製」提示")
                    Text("動態島處於隱藏、音樂或遊戲小窗時複製內容，於瀏海兩側短暫彈出提示")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Toggle("", isOn: $showCopyToast_)
                    .labelsHidden()
                    .toggleStyle(.switch)
            }

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("保留筆數上限")
                    Text("已釘選的項目不計入上限，不會被自動清除")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Picker("", selection: $maxItems_) {
                    ForEach(maxItemOptions, id: \.self) { count in
                        Text("\(count) 筆").tag(count)
                    }
                }
                .labelsHidden()
                .frame(width: 110)
            }

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("結束時保留剪貼簿紀錄")
                    Text("開啟後下次啟動仍會保留目前的文字、圖片與檔案紀錄")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Toggle("", isOn: $shouldSaveCopyBook_)
                    .labelsHidden()
                    .toggleStyle(.switch)
            }

            Divider()

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("剪貼簿紀錄管理")
                    Text("目前共 \(clipboard.entries.count) 筆（已釘選 \(clipboard.pinnedCount) 筆）")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if clipboard.pinnedCount > 0 && clipboard.pinnedCount < clipboard.entries.count {
                    Button("清除未釘選") {
                        clipboard.clearAll(keepPinned: true)
                        saveSettings()
                    }
                }
                Button("全部清除", role: .destructive) {
                    clipboard.clearAll(keepPinned: false)
                    saveSettings()
                }
                .disabled(clipboard.entries.isEmpty)
            }

            Spacer()
        }
        .onAppear {
            shouldSaveCopyBook_ = shouldSaveCopyBook
            autoRecord_ = clipboard.isAutoRecordEnabled
            ignoreConcealed_ = clipboard.ignoreConcealedItems
            showCopyToast_ = clipboard.showCopyToastWhenHidden
            maxItems_ = maxItemOptions.contains(copyBookMaxItems) ? copyBookMaxItems : 20
        }
        .onChange(of: clipboard.isAutoRecordEnabled) { _, newValue in
            if autoRecord_ != newValue {
                autoRecord_ = newValue
            }
        }
        .onChange(of: autoRecord_) { _, newValue in
            guard clipboard.isAutoRecordEnabled != newValue else { return }
            clipboard.setAutoRecordEnabled(newValue)
        }
        .onChange(of: ignoreConcealed_) { _, newValue in
            guard ignoreConcealedCopyBook != newValue else { return }
            ignoreConcealedCopyBook = newValue
            clipboard.ignoreConcealedItems = newValue
            saveSettings()
        }
        .onChange(of: showCopyToast_) { _, newValue in
            guard showCopyToastWhenHidden != newValue else { return }
            showCopyToastWhenHidden = newValue
            clipboard.showCopyToastWhenHidden = newValue
            saveSettings()
        }
        .onChange(of: maxItems_) { _, newValue in
            guard copyBookMaxItems != newValue else { return }
            copyBookMaxItems = newValue
            clipboard.updateMaxUnpinnedItems(newValue)
            saveSettings()
        }
        .onChange(of: shouldSaveCopyBook_) { _, newValue in
            guard shouldSaveCopyBook != newValue else { return }
            shouldSaveCopyBook = newValue
            saveSettings()
        }
        .navigationTitle("剪貼簿設定")
    }
}
