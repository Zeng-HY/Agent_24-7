/// 注册开没开 (GET /account/config `email_enabled`; design 11-29 §2.1): three answers, because a read that failed
/// must not pass for the relay's "no". [unknown]: never answered; [enabled]: the relay says true; [disabled]: the relay
/// says false.
public enum SignupFlag: Equatable, Sendable {
    case unknown
    case enabled
    case disabled
}

/// What 登录 shows under its button in place of 忘记密码？ and 创建账号 (design 11-29 §2.3).
public enum SignupNotice: Equatable, Sendable {
    /// 忘记密码？ and 创建账号.
    case forms
    /// 暂未开放注册.
    case closed
    /// 正在确认是否开放注册… (a read is under way and nothing is known yet).
    case checking
    /// 重新检查是否开放注册 (a text button: one more read).
    case recheck

    /// The words shown instead of the two links; nil for [forms].
    public var text: String? {
        switch self {
        case .forms: return nil
        case .closed: return "暂未开放注册"
        case .checking: return "正在确认是否开放注册…"
        case .recheck: return "重新检查是否开放注册"
        }
    }
}

/// 登录's links line: a known answer decides by itself; only "not known yet" looks at whether a read is under way.
public func signupNotice(_ flag: SignupFlag, reading: Bool) -> SignupNotice {
    switch flag {
    case .enabled: return .forms
    case .disabled: return .closed
    case .unknown: return reading ? .checking : .recheck
    }
}
