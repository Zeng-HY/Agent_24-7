/// What a part of the page showed last. While a finger holds something, or a page slides over this one or away from it, that part goes on
/// showing just that (design §3.9, §2.7), unless it stands for something else by now ([key]). Not observed: remembering draws nothing again.
final class Stood<Key: Equatable, Shown> {
    private var last: (key: Key, shown: Shown)?

    func shown(_ live: Shown, of key: Key, still: Bool) -> Shown {
        if still, let last, last.key == key { return last.shown }
        last = (key, live)
        return live
    }
}
