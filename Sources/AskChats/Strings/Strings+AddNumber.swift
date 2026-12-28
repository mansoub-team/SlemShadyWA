extension Strings {
    /// The sidebar button and the sheet that adds a number found on this Mac.
    enum AddNumber {
        static let button = "Add Number…"
        static let title = "Add a Number"
        static let add = "Add"
        static let setUp = "Set Up…"
        static let back = "Back"
        static let lookAgain = "Look Again"
        static let looking = "Looking on this Mac…"
        static let noneFound = "No other numbers on this Mac."
        static let missingHelp = "Missing a number? Open web.whatsapp.com in Chrome, Safari or Firefox, "
            + "then link the number from your phone: Settings > Linked devices. Then press Look Again."
        static let emptyTitle = "No numbers yet"
        static let emptyHelp = "Add a number from this Mac to keep its chats here."

        /// The last four digits, which is all the screen shows of a number that is not added yet.
        static func ending(_ digits: String) -> String { "•••• \(digits)" }
        static func spoken(_ digits: String) -> String { "number ending in \(digits)" }
        static func addLabel(_ digits: String) -> String { "Add number ending in \(digits)" }
        static func setUpLabel(_ place: String) -> String { "Set up \(place)" }
    }
}
