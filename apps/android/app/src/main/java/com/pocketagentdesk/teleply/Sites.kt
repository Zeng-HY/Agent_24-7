package com.pocketagentdesk.teleply

/**
 * 服务所在地 (12-07): two Teleply services, each with accounts of its own. One account lives on one site and the phone
 * uses the same one as the computer; changing site is signing out here and signing in there. An empty saved address
 * still means [DefaultOrigin], so 中国大陆.
 */
enum class TeleplySite(val id: String, val label: String, val origin: String, val switchedNote: String) {
    China("cn", "中国大陆", DefaultOrigin, "你的账号在中国大陆站，已经切换过去"),
    Global("global", "海外", GlobalOrigin, "你的账号在海外站，已经切换过去");

    /** Where a sign-in refused here is tried once more (contract 7). */
    val other: TeleplySite get() = if (this == China) Global else China
}

/** The site [origin] is: empty (the built-in default) is 中国大陆; an address that is neither site is null. */
fun siteOf(origin: String): TeleplySite? =
    if (origin.isBlank()) TeleplySite.China else TeleplySite.entries.firstOrNull { sameService(origin, it.origin) }

/** A fresh install's site (contract 5): 中国大陆 when the phone's first language is Chinese ("zh"), 海外 otherwise. */
fun firstSite(language: String): TeleplySite = if (language == "zh") TeleplySite.China else TeleplySite.Global

/** How 服务所在地 names an address that is neither site: its host, or the text itself when it is no address. */
fun customHost(origin: String): String = runCatching { serviceOrigin(origin).host }.getOrDefault(origin)

/** The line under the title of 输入验证码 and 重置密码: 「服务所在地：海外」, or the host of an address set by hand. */
fun siteLine(origin: String): String = "服务所在地：" + (siteOf(origin)?.label ?: ("自定义地址 " + customHost(origin)))

/** 「账号或密码错误」 (contract 7): the relay's code bad_login, or HTTP 400 with those words (the 中国大陆 relay before its update). */
fun isBadLogin(e: ServiceFailure): Boolean = e.code == "bad_login" || (e.status == 400 && e.detail == "账号或密码错误")

/** How long the sign-in on the other site may take before only the first site's error shows (contract 7). */
const val OtherSiteSignInMillis = 8_000L

/**
 * Once, as the app starts, before [moveService] (MainActivity): a phone that has never kept a setting saves the site of
 * its first language, so it starts there. A phone that has kept anything, an empty address included, keeps it and stays
 * where it was (contract 4). [language] is `LocaleList.getDefault()[0].language` on the phone; tests pass their own.
 */
suspend fun chooseFirstSite(store: ReaderStore, language: String) {
    if (!store.untouched()) return
    store.setOrigin(firstSite(language).origin)
}
