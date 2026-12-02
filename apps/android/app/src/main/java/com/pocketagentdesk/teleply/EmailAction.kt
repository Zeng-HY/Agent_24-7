package com.pocketagentdesk.teleply

import org.json.JSONObject

enum class EmailAction(val route: String) {
    Register("register"), Forgot("forgot"), Verify("verify"), Reset("reset"), Resend("resend");

    fun fields(address: String, password: String, pin: String): JSONObject {
        val email = address.trim()
        require(email.codePointCount(0, email.length) <= 254 && Regex("[^@<>\\s]+@[^@<>\\s]+\\.[^@<>\\s]+").matches(email)) { "请输入有效的邮箱地址" }
        return JSONObject().put("email", email).apply {
            if (this@EmailAction in listOf(Register, Reset)) {
                require(password.codePointCount(0, password.length) in 12..256) { "密码须为 12 至 256 个字符" }
                put("password", password)
            }
            if (this@EmailAction in listOf(Verify, Reset)) {
                require(pin.matches(Regex("[0-9]{6}"))) { "请输入邮件里的 6 位验证码。" }
                put("pin", pin)
            }
        }
    }
}
