import SwiftUI
import TeleplyModel
import TeleplyState

private func rename(_ row: DeskRow, _ state: HomeState) -> HoldAction {
    HoldAction(id: "rename", title: L("改名"), symbol: "pencil") {
        state.name = row.name
        state.naming = row
    }
}

func homeActions(for thing: HomeThing, model: AppModel, state: HomeState, opening: MadeOpening) -> [HoldAction] {
    let row = thing.row
    var actions: [HoldAction] = []
    for (index, made) in thing.made.enumerated() {
        let source = thing.count > 1 ? " · " + made.source(in: model) : ""
        actions.append(HoldAction(id: "file\(index)", title: made.file.name + source, symbol: "doc") {
            opening.open(made, in: model)
        })
    }
    actions.append(HoldAction(id: "pin", title: row.pinned ? L("取消置顶") : L("置顶"), symbol: row.pinned ? "pin.slash" : "pin") {
        model.onDesk { await $0.pin(row.id, !row.pinned) }
    })
    actions.append(rename(row, state))
    if row.items.count == 1, let item = row.items.first, item.kind.isEmpty {
        actions.append(HoldAction(id: "group", title: L("移到分组…"), symbol: "folder") {
            if model.shownLayout == nil { model.refreshLayout(force: true) }
            state.moving = model.chat(of: item)
        })
    }
    actions.append(HoldAction(id: "away", title: L("收起来"), symbol: "archivebox") { model.putAway(row) })
    return actions
}

func homeActions(for going: HomeGoing, model: AppModel, state: HomeState) -> [HoldAction] {
    var actions: [HoldAction] = []
    if let item = going.item, let record = model.desk.record(item.key), record.active, record.canStop, !record.stopping {
        let owner = model.desk.bindingID
        actions.append(HoldAction(id: "stop", title: L("停下"), symbol: "stop.fill", danger: true) {
            model.deskAction(owner) { await $0.stop(item.key, turn: record.turn) }
        })
    }
    if let row = going.row { actions.append(rename(row, state)) }
    return actions
}

func homeActions(for ask: HomeAsk, state: HomeState) -> [HoldAction] {
    [rename(ask.row, state)]
}

func homeTarget(_ thing: HomeThing, _ model: AppModel, _ state: HomeState, _ opening: MadeOpening) -> HoldTarget {
    HoldTarget(id: thing.row.place, what: .chat(thing.top, quote: ""), name: thing.name,
               actions: homeActions(for: thing, model: model, state: state, opening: opening))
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

/// A held row, wherever it stands: a suggestion of the main page, a line of the list, a search result.
func homeTarget(_ topic: HomeTopic, _ model: AppModel, _ state: HomeState, _ opening: MadeOpening) -> HoldTarget {
    var target = HoldTarget(id: topic.id, what: .chat(topic.item, quote: ""), name: topic.title)
    if let ask = state.directory.asks.first(where: { $0.id == topic.id }) {
        target = homeTarget(ask, state)
    } else if topic.status == .running {
        let going = HomeGoing(id: topic.id, app: topic.item.app, name: topic.title, row: topic.row, item: topic.item)
        if let work = homeTarget(going, model, state) { target = work }
    } else if let row = topic.row {
        let made = (topic.record?.made ?? []).filter { !$0.rest }.map { HomeMade(item: topic.item, file: $0) }
        let thing = HomeThing(row: row, top: topic.item, record: topic.record, name: topic.title, line: topic.line,
                              fresh: topic.unread, at: topic.at, made: made)
        target = homeTarget(thing, model, state, opening)
    }
    if let row = topic.row, row.count > 1 && !row.id.hasPrefix("thread:") {
        // On a grouped legacy server these three requests affect the whole object.
        target.actions = target.actions.map { action in
            guard ["away", "pin", "rename"].contains(action.id) else { return action }
            return HoldAction(id: action.id, title: action.title + " · " + LF("%lld 个对话", row.count),
                              symbol: action.symbol, danger: action.danger, run: action.run)
        }
    }
    if topic.status == .quiet && topic.item.kind.isEmpty && model.catalog.can(topic.item.app, { $0.archive }) {
        target.actions.append(HoldAction(id: "archive", title: L("归档"), symbol: "archivebox") {
            model.archive(model.chat(of: topic.item))
        })
    }
    return target
}
