public enum Onboarding {
    public static func introduction(seen: Bool, signedInBefore: Bool, preview: Bool) -> Bool {
        !seen && !signedInBefore && !preview
    }

    public static func notification(seen: Bool, notAsked: Bool, preview: Bool) -> Bool {
        !seen && notAsked && !preview
    }

    public static func bound(_ devices: [Computer]) -> Bool { !devices.isEmpty }

    public static func firstComputer(_ devices: [Computer], selectedBefore: Bool) -> Computer? {
        guard !selectedBefore, devices.count == 1, let only = devices.first, only.connectable else { return nil }
        return only
    }
}
