import Foundation

/// 用户在登录页勾选“记住账号和密码”后保存在本机凭证库中的登录信息。
/// 仅用于当前站点的登录页自动填入与自动提交，不上传到任何其他地方。
struct RememberedLogin: Codable, Equatable {
    var username: String
    var password: String
}
