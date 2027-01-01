import SwiftUI

enum ProductLinks {
    static let privacy = URL(string: "https://github.com/Alex-cloud0413/lifeos-app/blob/main/docs/privacy.md")!
    static let support = URL(string: "https://github.com/Alex-cloud0413/lifeos-app/blob/main/docs/support.md")!
}

struct PrivacyView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("你的设备与 iCloud") {
                    Text("清单、任务、正文、图片、账目、复盘、对话与操作历史保存在设备上；开启 iCloud 时，由 Apple CloudKit 同步至当前 Apple Account 的私有数据库。多台设备需要登录同一账号，并为 Life · OS 开启 iCloud。")
                    Text("开发者不接收这些内容，也没有用于存储任务的服务器。App 没有广告、行为分析 SDK 或自建账号。iCloud 服务由 Apple 提供，使用你的 iCloud 存储空间。")
                }
                Section("同步、备份与删除") {
                    Text("离线时可以继续记录，联网后由系统同步。同步会传播修改和删除，不是独立备份；请按需在设置中导出备份，保存位置由你选择。")
                    Text("删除后可在设置中恢复最近 30 天删除的任务。历史记录和备份可能保留旧内容。")
                    Text("iCloud 数据可在系统的 iCloud 储存管理中删除。设备上的副本、其他设备和已导出的备份需分别处理；仍保留副本的设备可能再次上传数据。卸载 App 不等于删除 iCloud 数据。")
                }
                Section("复盘与对话") {
                    Text("授权后，相关任务文字与日期、账目、财务资料、对话、原则和偏好可以发往选定的模型服务。默认不发送任务图片。密钥通过 iCloud 钥匙串同步。关闭授权可停止后续请求。")
                    Text("删除对话会同步删除聊天记录。已记住的偏好和原则保留在「复盘 → 关于我」，可单独删除。")
                }
                Section("外币汇率") {
                    Text("查询汇率时，应用按币种向 fxapi.app 或 api.frankfurter.dev 发送请求，可能包含汇率日期。不会发送金额、分类或备注。")
                }
                Section("主动分享") {
                    #if os(macOS)
                    Text("Mac 的本地 Agent 连接默认关闭。启用后，同一 Mac 登录用户下的本地程序可通过接口读取和修改任务与账目。你可以随时关闭连接。")
                    #endif
                    Text("导出备份或主动提交反馈时，请先核对内容及接收方。")
                    Link("完整隐私政策", destination: ProductLinks.privacy)
                }
            }
            .formStyle(.grouped).paperSurface().navigationTitle("隐私与数据")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }.frame(idealWidth: 600, idealHeight: 700)
    }
}
