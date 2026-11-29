import Foundation
import TeleplyModel

/// 登录's 创建账号 and 忘记密码 (GET /account/config; design 11-29): asked again when the page comes up with no answer
/// yet, when the last answer is ten minutes old, after a 登录 that failed, and on 重新检查是否开放注册. Every read is
/// quiet: at most one at a time, no message while it runs, and a failed one keeps whatever was known.
extension AppModel {
    /// How long an answer counts (design 11-29 §2.2): ten minutes.
    static let signupAnswerLife: TimeInterval = 10 * 60

    /// The 登录 page is on screen (LoginView.onAppear, and back to the front while it is): asks only when nothing is
    /// known yet, or the last answer is ten minutes old.
    public func signupPageShown() {
        guard !fixture else { return }
        if signupFlag == .unknown || signupStale { readSignupFlag() }
    }

    /// 重新检查是否开放注册: one read now, whatever is known.
    public func recheckSignup() {
        guard !fixture else { return }
        readSignupFlag()
    }

    /// A 登录 that failed (the password or the connection): a good moment to ask again, while 注册 is still unknown.
    func signupAfterFailedLogin() {
        guard !fixture, signupFlag == .unknown else { return }
        readSignupFlag()
    }

    /// The last answer is ten minutes old (or there was none): 登录 asks again when it comes up.
    var signupStale: Bool {
        guard let at = signupAnsweredAt else { return true }
        return clock().timeIntervalSince(at) >= Self.signupAnswerLife
    }

    /// The relay's answer, kept with the time it came (the launch read and every quiet read).
    func noteSignup(_ config: AccountConfig) {
        signupFlag = config.emailEnabled ? .enabled : .disabled
        signupAnsweredAt = clock()
    }

    /// Another service address, or the local demo: what the old one said no longer counts, and a read still under
    /// way is dropped (its answer must not land on the new one).
    func forgetSignup() {
        signupReads += 1
        signupTask?.cancel()
        signupTask = nil
        signupReading = false
        signupFlag = .unknown
        signupAnsweredAt = nil
    }

    /// One read of /account/config at a time. A failure changes nothing and says nothing.
    func readSignupFlag() {
        guard !fixture, signupTask == nil else { return }
        let client = self.client
        let origin = self.origin
        signupReads += 1
        let read = signupReads
        signupReading = true
        signupTask = Task { [weak self] in
            let config: AccountConfig?
            do { config = try await client.accountConfig() } catch { config = nil }
            // A newer read started, or the address changed meanwhile: this answer is for an address no longer in use.
            guard let self, self.signupReads == read, self.origin == origin else { return }
            self.signupTask = nil
            self.signupReading = false
            guard let config, !self.fixture else { return }
            self.noteSignup(config)
            // The relay has answered now, so the launch's 连不上服务器 line is no longer true; 登录's own failures stay.
            self.clearLaunchOffline()
        }
    }

    /// The launch read failed and 登录 still says 连不上服务器; a read that succeeded means it is back. Only that line,
    /// and only while nobody is signed in: 账号或密码错误 and the rest are the person's own business.
    func clearLaunchOffline() {
        guard account == nil, let said = error, said.hasPrefix("连不上服务器") else { return }
        error = nil
    }
}
