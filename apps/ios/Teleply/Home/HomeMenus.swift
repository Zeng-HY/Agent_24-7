import SwiftUI
import TeleplyModel
import TeleplyState

private func rename(_ row: DeskRow, _ state: HomeState) -> HoldAction {
    HoldAction(id: "rename", title: L("改名"), symbol: "pencil") {
        state.name = row.name
        state.naming = row
    }
}

func homeActions(for thing: HomeThing, model: AppModel, state: HomeState, moving: Binding<Chat?>) -> [HoldAction] {
    let row = thing.row
    var actions: [HoldAction] = []
    for (index, made) in thing.made.prefix(3).enumerated() {
        actions.append(HoldAction(id: "file\(index)", title: made.file.name, symbol: "doc") { model.openMade(made) })
    }
    actions.append(HoldAction(id: "pin", title: row.pinned ? L("取消置顶") : L("置顶"), symbol: row.pinned ? "pin.slash" : "pin") {
        model.onDesk { await $0.pin(row.id, !row.pinned) }
    })
    actions.append(rename(row, state))
    if row.items.count == 1, let item = row.items.first, item.kind.isEmpty {
        actions.append(HoldAction(id: "group", title: L("移到分组…"), symbol: "folder") {
            if model.shownLayout == nil { model.refreshLayout(force: true) }
            moving.wrappedValue = model.chat(of: item)
        })
    }
    actions.append(HoldAction(id: "away", title: L("收起来"), symbol: "archivebox") { model.putAway(row) })
    return actions
}

func homeActions(for going: HomeGoing, model: AppModel, state: HomeState) -> [HoldAction] {
    var actions: [HoldAction] = []
    if let item = going.item, let record = model.desk.record(item.key), record.canStop && !record.stopping {
        actions.append(HoldAction(id: "stop", title: L("停下"), symbol: "stop.fill", danger: true) { model.stop(going) })
    }
    if let row = going.row { actions.append(rename(row, state)) }
    return actions
}

func homeActions(for ask: HomeAsk, state: HomeState) -> [HoldAction] {
    [rename(ask.row, state)]
}

func homeTarget(_ thing: HomeThing, _ model: AppModel, _ state: HomeState, _ moving: Binding<Chat?>) -> HoldTarget {
    HoldTarget(id: thing.row.place, what: .chat(thing.top, quote: ""), name: thing.name,
               actions: homeActions(for: thing, model: model, state: state, moving: moving))
}

func homeTarget(_ going: HomeGoing, _ model: AppModel, _ state: HomeState) -> HoldTarget? {
    guard let item = going.item else { return nil }
    return HoldTarget(id: "going|" + going.id, what: .chat(item, quote: ""), name: going.name,
                      actions: homeActions(for: going, model: model, state: state), radius: 24)
}

func homeTarget(_ ask: HomeAsk, _ state: HomeState) -> HoldTarget {
    let what: SayTarget
    if let card = ask.record.cards.first, card.takesWords {
        what = .answer(ask.item, qid: card.qid)
    } else {
        what = .chat(ask.item, quote: "")
    }
    return HoldTarget(id: "ask|" + ask.id, what: what, name: ask.name, actions: homeActions(for: ask, state: state))
}
