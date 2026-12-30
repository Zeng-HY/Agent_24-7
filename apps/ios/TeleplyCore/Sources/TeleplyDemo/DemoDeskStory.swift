import Foundation
import TeleplyModel

/// A turn's result stays out of history until its last step is over.
struct DemoDeskTurn: Sendable {
    var steps: [String]
    var line: String
    var answer: String
    var file: String
    var matter: String

    init(_ steps: [String], _ line: String, _ answer: String = "", file: String = "", matter: String = "") {
        self.steps = steps
        self.line = line
        self.answer = answer.isEmpty ? line : answer
        self.file = file
        self.matter = matter
    }
}

struct DemoDeskStory: Sendable {
    let english: Bool

    // The two samples can be open in the same process, independently of the language of the test runner.
    func word(_ chinese: String, _ translation: String) -> String { english ? translation : chinese }

    static func date(_ day: Int, _ hour: Int, _ minute: Int) -> Int64 {
        var local = Calendar(identifier: .gregorian)
        local.timeZone = .current
        let parts = DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute, second: 0)
        return Int64((local.date(from: parts)?.timeIntervalSince1970 ?? 0) * 1_000)
    }

    /// -TeleplyDemoFolders: a project whose folder the computer has no more, and a folder that is gone when a first message comes
    /// for it. For the walks through those questions.
    static var folderCases: Bool {
        #if DEBUG
        return ProcessInfo.processInfo.arguments.contains("-TeleplyDemoFolders")
        #else
        return false
        #endif
    }

    var goneFolder: String { word("年会", "Party") }
    var leavingFolder: String { word("旅行照片", "Travel photos") }

    var chats: [DemoDeskChat] {
        let school = word("学校", "School"), work = word("工作", "Work"), family = word("家里", "Home"), trips = word("出门", "Out and about")
        var chats: [DemoDeskChat] = []
        func add(_ id: String, _ app: String, _ folder: String, _ name: String, _ matter: String, _ day: Int, _ hour: Int, _ minute: Int,
                 _ prompt: String, _ answer: String, _ line: String = "", file: String = "", row: String = "", program: Bool = false) {
            let at = Self.date(day, hour, minute)
            var chat = DemoDeskChat(id: id, app: app, name: name, matter: matter, folder: folder, at: at)
            chat.row = row.isEmpty ? "one:" + chat.key : row
            chat.program = program
            chat.seen = id != "paper"
            chat.latest = line.isEmpty ? answer : line
            chat.file = file
            chat.picks = defaults(app)
            if id == "trip" {
                chat.append("user", word("下个月要去日本玩七天，帮我排个行程，不要太赶", "Plan a relaxed week in Japan next month."), Self.date(20, 19, 0))
                chat.append("assistant", word("排好了：大阪 3 晚，京都 3 晚，每天最多两个地方。", "Three nights each in Osaka and Kyoto, with no more than two stops a day."), Self.date(20, 19, 3))
            }
            // The two ongoing samples have fixed start times below. Their progress
            // belongs to the running turn, not to the date of an older list entry.
            let ongoing = id == "cust" || id == "ppt"
            let reportAt = ongoing ? Self.date(27, 21, 11) : at
            chat.append("user", prompt, reportAt - 180_000)
            chat.append("assistant", answer, reportAt, file: file, mid: ongoing)
            switch id {
            case "trip", "gift":
                chat.question = card(chat, since: at)
                chat.state = "waiting"
                chat.latest = ""
            case "cust", "ppt":
                chat.state = "running"
                chat.latest = ""
                chat.started = Self.date(27, 21, 12) - (id == "cust" ? 252_000 : 581_000)
                chat.job = underway(id)
                chat.finished = id == "cust" ? 1 : 3
                chat.interval = id == "cust" ? 9_000 : 6_000
                chat.due = Self.date(27, 21, 12) + chat.interval
            default: break
            }
            chats.append(chat)
        }

        add("trip", "claude", trips, word("日本行程", "Japan trip"), word("第三天改奈良", "Nara on day three"), 27, 21, 4,
            word("日本那个行程，第三天改成去奈良吧", "Can we go to Nara on day three of the Japan trip?"),
            word("改了。早上 9 点从京都出发，下午 5 点前回大阪。", "Done. Leave Kyoto at 9 am and get back to Osaka by 5 pm."))
        add("gift", "deepseek", family, word("妈妈生日", "Mom’s birthday"), word("六十岁的礼物", "A gift for her 60th"), 27, 20, 57,
            word("我妈下周六六十岁生日，想几个礼物，预算一千左右", "Mom turns 60 next Saturday. Any gift ideas around ¥1,000?"),
            word("先挑了 4 样，按她平时用得上的排。第一样是颈部按摩仪，600 左右。", "I found four things she’d use regularly. Top pick is a neck massager for about ¥600."))
        add("cust", "codex", work, word("客户表", "Customer list"), word("去重、按城市分", "Remove duplicates and group by city"), 27, 21, 5,
            word("把这个 Excel 里重复的客户去掉，按城市分好", "Remove duplicate customers from this spreadsheet and sort by city."),
            word("一共 1,381 行，有姓名、电话、城市三列。先去重，再按城市分。", "There are 1,381 rows with names, phone numbers and cities. I’ll remove duplicates first, then group by city."))
        add("ppt", "antigravity", work, word("季度汇报", "Quarterly review"), word("第 5 页的图", "Chart on slide 5"), 27, 20, 59,
            word("季度汇报第 5 页的图换成柱子，颜色和前面统一", "Use a bar chart on slide 5 and match the colors to the earlier slides."),
            word("柱子画好了，正在把颜色换成和封面一样的蓝。", "The bars are in. I’m matching the blue on the cover."))
        let thesis = word("毕业论文", "Thesis")
        add("paper", "claude", school, thesis, word("参考文献 APA 格式", "APA references"), 27, 20, 47,
            word("帮我把第三章的参考文献格式改成 APA 的", "Put the references for chapter three in APA style."),
            word("47 条都改好了。\n\n有 3 条原来就缺页码，我标成了黄色，要你自己去查。", "I reformatted all 47 references.\n\nThree were missing page numbers. I highlighted them in yellow for you to look up."),
            word("47 条都改好了，有 3 条缺页码。", "All 47 updated. Three need page numbers."), file: "paper", row: "obj:paper")
        add("extension", "claude", school, thesis, word("第三章延期的邮件", "Extension request"), 26, 17, 0,
            word("给导师写封邮件，说我第三章要晚两天交", "Email my advisor asking for two extra days on chapter three."),
            word("写好了，三句话，没有找借口。", "Drafted in three sentences, with no excuses."), row: "obj:paper")
        add("figures", "claude", school, thesis, word("第二章图表编号", "Chapter two figures"), 18, 20, 10,
            word("第二章的图表编号乱了，帮我理一下", "Fix the figure numbers in chapter two."),
            word("理好了，正文里提到的地方也一起改了。", "I fixed the numbering and all the cross-references."), row: "obj:paper")
        add("rent", "deepseek", family, word("租房合同", "Lease"), word("有没有坑", "Anything to watch for?"), 26, 18, 40,
            word("这份租房合同你帮我看看有没有坑", "Anything I should watch out for in this lease?"),
            word("有 3 处要问房东：\n\n**押金什么时候退。**第 4 条只写「退租后退还」，没写几天之内。\n\n**提前搬走扣多少。**第 9 条写「扣除相应租金」，没写是几个月。\n\n**空调坏了谁修。**整份合同没有提到。\n\n租金、付款日和租期，前后都对得上。",
                 "I’d ask the landlord three things.\n\n**When do I get my deposit back?** Clause 4 says after move-out but gives no deadline.\n\n**What if I leave early?** Clause 9 mentions a rent deduction but doesn’t say how many months.\n\n**Who fixes the AC?** The lease doesn’t say.\n\nThe rent, due dates and lease term all match."),
            word("有 3 处要问房东：押金、提前搬走、空调。", "3 questions about the deposit, early move-out and AC."))
        add("eng", "claude", school, word("考研英语", "English exam"), word("作文润色", "Essay feedback"), 26, 21, 30,
            word("考研英语作文帮我改一下，严一点", "Grade my practice essay. Don’t go easy on me."),
            word("按 20 分打 13 分。主要是第二段没有回答题目。", "I’d give it 13 out of 20. The second paragraph misses the point."),
            word("13 分，第二段没答题目。", "13 points. Paragraph two is off topic."))
        add("disk", "codex", word("电脑", "Computer"), word("C 盘", "C drive"), word("什么占空间", "Storage use"), 25, 9, 14,
            word("C 盘满了，看看什么东西占地方，先别删", "My C drive is full. What’s taking up space? Don’t delete anything yet."),
            word("聊天文件占了 63 GB，最大。\n\n其次是两个旧游戏，41 GB。什么都没删。", "Chat files take up the most space at 63 GB.\n\nTwo old games take up another 41 GB. I haven’t deleted anything."),
            word("聊天文件占了 63 GB，什么都没删。", "63 GB of chat files. Nothing deleted."))
        add("cv", "claude", work, word("简历", "Résumé"), word("投运营岗", "Operations role"), 17, 20, 2,
            word("把简历改成投运营岗的", "Tailor my résumé to an operations role."),
            word("改好了，把社团拉赞助那段提到了最前面。", "I put your club sponsorship experience first."),
            word("社团拉赞助那段提到最前面了。", "Club sponsorships now come first."), file: "cv")
        add("menu", "claude", trips, word("菜单翻译", "Menu translation"), word("把这张菜单翻成中文", "Translate the menu"), 16, 20, 10,
            word("把这张菜单翻成中文", "Translate the menu"), word("译好了，一共 12 道。辣的标了红。", "I translated all 12 dishes and marked the spicy ones in red."),
            word("12 道菜都翻好了，辣的标了红。", "12 dishes translated. Spicy ones in red."), file: "menu")
        add("web", "antigravity", work, word("个人主页", "Portfolio"), word("简单的个人主页", "A simple homepage"), 15, 20, 10,
            word("帮我做个个人主页，简单点", "Build me a simple homepage."), word("首页做好了，三块：作品、经历、联系方式。", "Your homepage has three sections for work, experience and contact details."),
            word("首页做好了，手机上也能看。", "The homepage is ready for mobile."), file: "web")
        add("bill", "codex", work, word("报销单", "Expenses"), word("把这些发票填进报销单", "Enter receipts"), 14, 20, 10,
            word("把这些发票填进报销单", "Enter receipts"), word("填好了，23 张，一共 4,318 元。有 1 张抬头不对，没有算进去。", "I entered 23 receipts totaling ¥4,318. I left out one with the wrong billing name."),
            word("23 张发票，一共 4,318 元。", "23 receipts totaling ¥4,318."), file: "bill")
        add("sign", "codex", family, word("店铺招牌", "Shop sign"), word("小店招牌画几个样子", "Sketch a few signs"), 12, 20, 10,
            word("小店招牌画几个样子", "Sketch a few signs"), word("画了三个，橙色那个从马路对面也看得清。", "I made three designs. The orange one is easy to read from across the street."),
            word("三个样子，橙色那个最显眼。", "Orange stands out most of the three."), file: "sign")
        add("five", "deepseek", family, word("五公里", "First 5K"), word("五公里训练计划", "Training plan"), 10, 20, 10,
            word("想跑完五公里，给我排个计划", "Make a plan to get me through my first 5K."), word("排了 8 周，每周三次，从走三分钟跑一分钟开始。", "Eight weeks, three sessions a week. Start with three minutes walking and one running."),
            word("8 周，从走三分钟跑一分钟开始。", "8 weeks. Start with walk-run intervals."))
        add("photo", "antigravity", family, word("照片整理", "Photos"), word("手机照片按地点分一下", "Sort photos by location"), 8, 20, 10,
            word("手机照片按地点分一下", "Sort photos by location"), word("分好了，1,204 张，17 个地方。", "I sorted 1,204 photos into 17 places."),
            word("1,204 张按地点分好了。", "1,204 photos sorted by location."), file: "photo")
        add("toast", "claude", trips, word("婚礼致辞", "Wedding toast"), word("表姐婚礼上的致辞", "A toast for my cousin"), 5, 20, 10,
            word("表姐婚礼，帮我写段致辞", "Write a toast for my cousin’s wedding."), word("写好了，两分钟，念出来刚好。", "Your toast is ready. It takes two minutes to read aloud."),
            word("两分钟，念出来刚好。", "Just right at two minutes."), file: "toast")

        if Self.folderCases {
            add("party", "codex", goneFolder, word("年会抽奖名单", "Raffle list"), "", 26, 19, 0,
                word("把报名的人排成抽奖名单，不要重复", "Make a raffle list from the sign-ups, no duplicates."),
                word("排好了，86 个人，去掉 5 个重复的。", "Done. 86 people, 5 duplicates removed."))
        }
        // One thing with more conversations than a phone shows at once, and all four assistants at work on it.
        let moving = word("搬家", "Moving")
        func move(_ id: String, _ app: String, _ matter: String, _ day: Int, _ hour: Int, _ prompt: String, _ answer: String) {
            add(id, app, family, moving, matter, day, hour, 10, prompt, answer, row: "obj:move")
        }
        move("list", "codex", word("搬家清单", "Checklist"), 11, 20,
             word("列一张搬家清单，按日子排", "Make a moving checklist by date."), word("36 件事，从提前两周排到搬完第二天。", "36 things to do, from two weeks before to the day after."))
        move("keys", "claude", word("退房交接", "Move-out inspection"), 11, 12,
             word("退房那天要跟房东查哪些东西", "What should I check with the landlord on move-out day?"), word("列了 9 样。先拍照，再交钥匙。", "Nine things to check. Take photos before you hand over the keys."))
        move("movers", "deepseek", word("比三家搬家公司", "Compare movers"), 10, 21,
             word("三家搬家公司的报价帮我比一下", "Compare these three moving quotes."), word("第二家最划算，楼梯费已经算在里面。", "The second quote is the best deal, with stairs included."))
        move("net", "claude", word("宽带移机", "Internet transfer"), 10, 12,
             word("宽带怎么搬到新家", "How do I move my internet service?"), word("提前三天预约，路由器自己带走。", "Book it three days ahead and bring your own router."))
        move("bills", "codex", word("水电燃气过户", "Utilities"), 9, 21,
             word("水电燃气要怎么过户", "How do I transfer the utilities?"), word("三样都能在手机上办，要用新合同。", "You can do all three on your phone with the new lease."))
        move("sofa", "deepseek", word("旧沙发", "Old sofa"), 9, 12,
             word("旧沙发卖掉还是扔掉", "Should I sell the old sofa or throw it out?"), word("二手大约能卖 300，先挂一周试试。", "It could sell for about ¥300. Try listing it for a week."))
        move("fridge", "claude", word("冰箱怎么搬", "Moving the fridge"), 8, 21,
             word("冰箱搬之前要做什么", "What do I do with the fridge before the move?"), word("提前一天断电，到了先放两小时再插。", "Unplug it the day before. Let it stand for two hours before plugging it in."))
        move("books", "deepseek", word("书怎么装箱", "Packing books"), 8, 12,
             word("三百本书怎么装箱", "How should I pack 300 books?"), word("用小箱子，一箱不超过 15 公斤。", "Use small boxes and keep each under 15 kg."))
        move("rooms", "antigravity", word("新家摆放", "Furniture layout"), 7, 21,
             word("按这张户型图，看看原来的家具放不放得下", "Will my furniture fit this floor plan?"), word("书架放得下，卧室的柜子要换一个。", "The bookcase fits. You’ll need a smaller wardrobe."))
        move("leave", "claude", word("请假", "Day off"), 7, 12,
             word("写一条请假的消息，周五搬家", "Write a message asking for Friday off to move."), word("写好了，两句话。", "Done in two sentences."))
        move("address", "codex", word("改收货地址", "Change of address"), 6, 21,
             word("搬家以后哪些地方要改地址", "Where do I need to update my address?"), word("一共 11 处，银行卡排第一。", "11 places, starting with your bank."))
        move("note", "claude", word("跟邻居打招呼", "Note to neighbors"), 6, 12,
             word("写两句贴在电梯里，周五会有点吵", "Write a short elevator note saying Friday will be noisy."), word("写好了，留了填时间和电话的地方。", "Done. I left space for the time and your phone number."))
        move("budget", "deepseek", word("要花多少钱", "Budget"), 5, 21,
             word("搬一次家大概要花多少钱", "How much will the move cost?"), word("大概 2,600，押金不算在里面。", "About ¥2,600, not counting the deposit."))
        move("outlets", "antigravity", word("新家插座图", "Outlet map"), 5, 12,
             word("把新家的插座位置画成一张图", "Draw a map of the outlets in the new place."), word("画好了，厨房还差一个。", "The map is ready. The kitchen is one outlet short."))

        add("backup", "codex", family, word("相册备份", "Photo backup"), word("每日备份", "Daily backup"), 27, 20, 50,
            word("备份新照片", "Back up new photos"), word("备份了 8 张。", "Backed up 8 photos."), program: true)
        add("digest", "claude", school, word("阅读摘记", "Reading notes"), word("今天的笔记", "Today’s notes"), 27, 18, 0,
            word("整理今天的摘记", "Organize today’s notes"), word("整理了 5 条。", "Filed 5 notes."), program: true)
        add("sort", "deepseek", work, word("下载整理", "Downloads"), word("每晚分类", "Nightly sort"), 27, 17, 0,
            word("按类型整理下载", "Sort downloads by type"), word("分成了 4 类。", "Sorted into 4 categories."), program: true)
        return chats
    }

    func card(_ chat: DemoDeskChat, since: Int64) -> JSONValue {
        let title: String, options: [(String, String)]
        switch chat.id {
        case "trip":
            title = word("奈良和大阪城放在同一天，要走两万五千步。", "Nara and Osaka Castle in one day would mean 25,000 steps.")
            options = [("nara", word("只留奈良", "Just Nara")), ("both", word("都去", "Do both"))]
        case "gift":
            title = word("一千以内只挑得到 4 样。预算放到多少？", "Only four gifts fit under ¥1,000. What’s your limit?")
            options = [("1000", word("还是一千", "Keep it at ¥1,000")), ("1200", word("一千二", "¥1,200")), ("1500", word("一千五", "¥1,500"))]
        default:
            title = word("允许删除这两个旧游戏文件夹吗？", "Delete these two old game folders?")
            options = [("once", word("允许一次", "Allow once")), ("deny", word("不允许", "Don’t allow")), ("always", word("以后都允许", "Always allow"))]
        }
        let approval = chat.id == "disk"
        let choices: [JSONValue] = options.map { ["key": .string($0.0), "label": .string($0.1), "danger": .bool($0.0 == "always")] }
        let question: JSONValue = ["id": "choice", "text": .string(title), "options": .array(choices), "allow_free_text": .bool(!approval)]
        return ["id": .string("p_" + chat.id + "_\(chat.version)"), "qid": .string(chat.key + ":q\(chat.version)"),
                "kind": .string(approval ? "approval" : "question"), "title": .string(title), "body": .string(title),
                "detail": .string(approval ? "trash ./Games/MoonMaze ./Games/CloudRace" : ""),
                "since": .number(Double(since)), "again": false, "answerable": true, "questions": [question],
                "free_text_where": .string(approval ? "none" : "here")]
    }

    func after(_ id: String, _ choice: String) -> DemoDeskTurn {
        if id == "trip" {
            if choice == "nara" {
                return DemoDeskTurn([word("去掉大阪城", "Remove Osaka Castle"), word("重排第三天", "Rework day three"), word("更新行程表", "Update the itinerary")],
                    word("第三天只留奈良，5 点前回大阪。", "Just Nara on day three. Back in Osaka by 5."),
                    word("第三天只留奈良了：上午东大寺，下午春日大社，5 点前回大阪。", "Day three is all Nara. Visit Todai-ji in the morning and Kasuga Taisha in the afternoon, then return to Osaka by 5 pm."), file: "trip")
            }
            return DemoDeskTurn([word("两处都排进去", "Fit in both stops"), word("重算路上时间", "Check travel times"), word("更新行程表", "Update the itinerary")],
                word("两处都排进去了，早出发一小时。", "Both fit if you leave an hour earlier."),
                word("两处都排进去了：早上 8 点出发去奈良，下午 4 点到大阪城，晚上 8 点回酒店。这一天会比较累。", "Leave for Nara at 8 am, reach Osaka Castle by 4 pm and get back to the hotel at 8 pm. It’ll be a long day."), file: "trip")
        }
        let budget = choice == "1000" ? "1,000" : choice == "1200" ? "1,200" : "1,500"
        let steps = [word("按新预算再找", "Check prices again"), word("去掉她用不上的", "Keep the practical gifts"), word("排个先后", "Rank the shortlist")]
        if choice == "1000" {
            return DemoDeskTurn(steps, word("还是一千以内，首选颈部按摩仪。", "Under ¥1,000, I’d stick with the neck massager."),
                                word("一千以内还是这 4 样。颈部按摩仪最实用，六百左右就能买到。", "The same four fit the budget. The neck massager is the most useful and costs about ¥600."))
        }
        return DemoDeskTurn(steps, word("按 \(budget) 元重新挑了，第一样是按摩椅垫。", "At ¥\(budget), my top pick is a massage cushion."),
                            word("按 \(budget) 元重新挑了。第一样是按摩椅垫，放在她看电视的椅子上就能用。", "With a budget of ¥\(budget), I’d get a massage cushion. It fits on her favorite TV chair."))
    }

    func underway(_ id: String) -> DemoDeskTurn {
        if id == "cust" {
            return DemoDeskTurn([word("看一遍有哪些列", "Check the columns"), word("按电话找重复的", "Match phone numbers"),
                                 word("按城市分开", "Group by city"), word("再核对一遍总数", "Verify the total")],
                word("去掉 97 个重复的，按 23 个城市分好了。", "Removed 97 duplicates and grouped by 23 cities."),
                word("分好了：1,284 个客户，23 个城市，去掉 97 个重复的。", "That leaves 1,284 customers across 23 cities after removing 97 duplicates."), file: "cust")
        }
        return DemoDeskTurn([word("看原来的 PPT", "Review the slides"), word("算四个季度的数", "Calculate quarterly totals"),
                             word("重画第 5 页", "Redraw slide 5"), word("改配色", "Match the colors"), word("整份看一遍", "Review the deck")],
            word("第 5 页换成柱子了，颜色和封面一样。", "Slide 5 now uses bars in the cover colors."),
            word("第 5 页换成柱子了，颜色和封面一样。第四季度那根最高，我标成了深蓝。", "The bar chart on slide 5 matches the cover. Q4 is the highest, so I made it dark blue."), file: "ppt")
    }

    func next(_ id: String) -> DemoDeskTurn {
        switch id {
        case "trip":
            return DemoDeskTurn([word("找住处附近的店", "Find nearby restaurants"), word("看哪天休息", "Check opening days")],
                word("找了 3 家，都在住处附近。", "Found 3 places near your hotel."),
                word("找了 3 家，走路都不到 10 分钟。第一家周二休息，正好避开你们那天。", "All three are less than a ten-minute walk away. The first closes on Tuesdays, so you’re in luck."))
        case "gift":
            return DemoDeskTurn([word("查重量", "Look up weights"), word("比三款", "Compare three models")],
                word("最轻的一款 180 克。", "The lightest weighs 180 g."),
                word("最轻的一款 180 克，和手机差不多，价钱 520。", "The lightest weighs about as much as a phone at 180 g. It costs ¥520."))
        case "cust":
            return DemoDeskTurn([word("按城市建 23 张表", "Create 23 sheets"), word("核对每张的人数", "Check each headcount")],
                word("23 个城市，一个城市一张表。", "23 cities, one sheet each."),
                word("好了，23 个城市各一张表，人数加起来还是 1,284。", "Each city has its own sheet. The total is still 1,284."), file: id)
        case "ppt":
            return DemoDeskTurn([word("加上数字", "Add a data label"), word("整份看一遍", "Review the deck")],
                word("第四季度那根标上数了。", "Added a value to the Q4 bar."), word("标上了，字号和坐标轴一样大。", "Done. The label matches the axis font size."), file: id)
        case "paper":
            return DemoDeskTurn([word("找到那 3 条", "Find the three entries"), word("查期刊目录", "Check the indexes"), word("补上页码", "Add page numbers")],
                word("3 条页码都补上了。", "Added all 3 missing page ranges."),
                word("3 条都查到了，页码补好，黄色也去掉了。", "I found all three page ranges, added them and removed the highlights."), file: "revised", matter: word("补 3 条页码", "Missing page numbers"))
        case "rent":
            return DemoDeskTurn([word("把三处合成一段", "Combine the questions"), word("语气改客气", "Soften the wording")],
                word("写好了，三处合成了一段。", "All three questions in one message."),
                word("写好了：\n\n> 您好，合同我看过了，有三处想跟您确认：押金在退租后几天内退？提前搬走的话，扣几个月租金？空调坏了由谁来修？确认好我就签。", "Here’s a draft.\n\n> Hi, I’ve read the lease. How soon after move-out will I get my deposit back? How many months’ rent would I owe if I left early? Who handles AC repairs? Once we’ve cleared that up, I’m ready to sign."),
                matter: word("发给房东的话", "Message to the landlord"))
        case "eng":
            return DemoDeskTurn([word("重写第二段", "Rewrite paragraph two")], word("第二段重写好了。", "Rewrote the second paragraph."),
                                word("重写好了，先回答题目，再举一个例子，一共 6 句。", "The new paragraph answers the question and gives an example in six sentences."))
        case "disk":
            return DemoDeskTurn([word("确认两个旧游戏文件夹", "Check the two game folders"), word("移进回收站", "Move to the Recycle Bin")],
                word("腾出 41 GB，都在回收站里。", "41 GB moved to the Recycle Bin."),
                word("腾出 41 GB。两个都在回收站里，后悔了还能拿回来。", "Both folders are in the Recycle Bin. You can still restore all 41 GB."))
        case "cv":
            return DemoDeskTurn([word("删掉重复的", "Cut repetition"), word("调行距", "Adjust line spacing")],
                word("压成一页了。", "It fits on one page."), word("压成一页了，只删了两句重复的。", "It fits on one page after cutting just two repeated sentences."), file: id)
        case "menu", "web", "bill", "sign", "five", "photo", "toast":
            return DemoDeskTurn([word("重新看一遍", "Review it again"), word("改掉问题", "Fix any issues")], word("又看了一遍，没有问题。", "I checked again. It looks good."))
        default:
            return DemoDeskTurn([word("看一下", "Take a look"), word("改好", "Make the changes"), word("再检查一遍", "Double-check")],
                                word("好了，先做了一版。", "Here’s a first draft."))
        }
    }

    /// -TeleplyDemoLevels: open conversations offer levels as well, the way a connected computer does. For the simulated finger.
    private var levels: Bool { ProcessInfo.processInfo.arguments.contains("-TeleplyDemoLevels") }

    func choices(_ app: String) -> JSONValue {
        let pair: [String]
        switch app {
        case "claude": pair = ["Sonnet", "Opus"]
        case "codex": pair = ["Standard", "Mini"]
        case "deepseek": pair = ["Chat", "Reasoner"]
        case "antigravity": pair = ["Pro", "Flash"]
        default: return [:]
        }
        let models: [JSONValue] = pair.enumerated().map { index, name in
            var row: [String: JSONValue] = ["value": .string(name.lowercased()), "label": .string(name)]
            if levels, app == "antigravity" {
                // It names them from much to little, and in English.
                row["efforts"] = .array(["high", "medium", "low"].map { ["value": .string($0), "label": .string($0.capitalized)] })
                row["effort"] = "high"
            } else if levels {
                let all = [("low", "低"), ("medium", "中"), ("high", "高"), ("xhigh", "极高"), ("max", "最高"), ("ultra", "Ultra")]
                let count = app == "codex" && index == 0 ? 6 : app == "claude" && index == 1 ? 5 : 3
                row["efforts"] = .array(all.prefix(count).map { ["value": .string($0.0), "label": .string(word($0.1, $0.0.capitalized))] })
                row["effort"] = "medium"
            }
            return .object(row)
        }
        let permissions: [JSONValue] = [["value": "ask", "label": .string(word("先问我", "Ask first"))],
                                        ["value": "workspace", "label": .string(word("只改项目里的文件", "Edit project files"))]]
        return ["model": ["options": .array(models)], "permission": ["options": .array(permissions)],
                "when": ["model": "now", "permission": "now"]]
    }

    func defaults(_ app: String) -> [String: JSONValue] {
        let menu = choices(app)
        guard menu.has("model") else { return [:] }
        let model = menu["model"]["options"][0]
        var picks = ["model": model, "permission": menu["permission"]["options"][0]]
        if levels { picks["effort"] = model["efforts"][1] }
        return picks
    }
}
