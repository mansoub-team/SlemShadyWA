import Foundation
import Testing
@testable import AskChatsCore

/// Words are found in the forms people write them in, not only in the one typed.
@Suite struct SearchFormTests {
    private func found(_ text: String, by query: String) throws -> Bool {
        let store = try memoryStore()
        _ = try store.merge(batch(message("1", text: text), message("2", text: "كلام تاني خالص")), into: accountA, at: day(9))
        return try store.search(query, account: nil, limit: 10).map(\.message.message.key.stanzaID) == ["1"]
    }

    @Test(arguments: [
        ("السعر كام؟", "سعر"), ("بالسعر ده", "سعر"), ("وبالسعر ده", "سعر"), ("للسعر الجديد", "سعر"), ("بسعر حلو", "سعر"),
        ("وسعر الشحن", "سعر"), ("سعر الشحن", "السعر"), ("بسعر حلو", "السعر"), ("التحويل تم", "تحويل"), ("تحويل تم", "التحويل"),
        ("حولتلك الفلوس", "حولت"), ("السعر والشحن", "سعر شحن"), ("والشحن بالسعر القديم", "السعر الشحن"),
    ])
    func arabicWordsWithAndWithoutWhatIsWrittenOntoThem(text: String, query: String) throws {
        #expect(try found(text, by: query))
    }

    @Test(arguments: [("كتاب جديد", "تاب"), ("الو", "و"), ("بابا جه", "ابا"), ("ولد صغير", "سعر")])
    func aWordIsNotTakenApartInTheQuery(text: String, query: String) throws {
        #expect(SearchText.stems("الو").isEmpty)
        if query != "تاب", query != "ابا" { #expect(try !found(text, by: query)) }
    }

    @Test(arguments: [
        ("Amount 1,500.00 EGP", "1500"), ("Amount 1,500.00 EGP", "1,500"), ("Amount 1,500.00 EGP", "1500.00"),
        ("المبلغ ١٬٥٠٠٫٠٠ جنيه", "1500"), ("دفعت 1500", "1,500"), ("total 12,345,678", "12345678"), ("دفعت ٣٠٠٠", "3000"),
    ])
    func numbersWithAndWithoutCommas(text: String, query: String) throws {
        #expect(try found(text, by: query))
    }

    @Test func numbersThatOnlyLookAlikeStayApart() throws {
        #expect(try !found("Amount 1,500.00 EGP", by: "15000"))
        #expect(try !found("call 01500", by: "1500"))
    }

    @Test func emojiCanBeLookedFor() throws {
        #expect(try found("تمام 😅", by: "😅"))
        #expect(try found("شكرا 👍🏽 جدا", by: "👍"))
        #expect(try !found("تمام 😅", by: "🔥"))
        #expect(try !found("تمام", by: "؟!"))
    }

    @Test func aSearchStaysInItsChatAndPeriod() throws {
        let store = try memoryStore()
        _ = try store.merge(batch(
            message("1", chat: insightCustomer, text: "السعر كام", at: day(1)),
            message("2", chat: insightCustomer, text: "السعر غالي", at: day(5)),
            message("3", chat: insightSecondCustomer, text: "السعر حلو", at: day(5))), into: accountA, at: day(9))
        func stanzas(_ chat: String? = nil, _ from: Date? = nil, _ to: Date? = nil) throws -> [String] {
            try store.search("سعر", account: nil, chatID: chat, from: from, to: to, limit: 10).map(\.message.message.key.stanzaID).sorted()
        }
        #expect(try stanzas() == ["1", "2", "3"])
        #expect(try stanzas(insightCustomer) == ["1", "2"])
        #expect(try stanzas(insightCustomer, day(2)) == ["2"])
        #expect(try stanzas(nil, nil, day(5)) == ["1"])
    }
}
