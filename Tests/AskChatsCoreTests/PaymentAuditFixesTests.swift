import Foundation
import Testing
@testable import AskChatsCore

@Suite struct PaymentAuditFixesTests {
    private let cairo = TimeZone(identifier: "Africa/Cairo")!

    @Test func rejectsFailedCancelledReversedPendingRefundedAndUnpaid() {
        let cases = [
            "InstaPay\nTransfer not successful\nAmount: 500 EGP\nRef: 111122223344",
            "انستاباي\nتحويل معلق\nالمبلغ 500 جنيه\nرقم مرجعي 222233334455",
            "انستاباي\nتم إلغاء التحويل\nالمبلغ 800 جنيه\nرقم مرجعي 333344445566",
            "فودافون كاش\nالعملية ملغاة\n400 جنيه",
            "CIB\nStatus: Reversed\nAmount: 1,500 EGP\nRef: FT26REV12345",
            "CIB\nTransaction on hold for review\nAmount: 2,000 EGP\nRef: HOLD123456",
            "Bank Transfer\nAwaiting payment\nAmount: 950 EGP\nRef: WAIT123456",
            "InstaPay\nPayment Expired\nAmount: 300 EGP\nRef: EXP1234567",
            "فودافون كاش\nتم استرداد المبلغ\n500 جنيه\nرقم مرجعي 445566778800",
            "INVOICE\nBank Transfer\nReference: INV20261201\nAmount Due: 5,000.00 EGP\nPlease pay within 7 days",
            "Store Order #884422\nBank Transfer\nRef: ORD884422\nTotal: 1,250.00 EGP\nStatus: Awaiting bank transfer",
        ]
        for text in cases {
            #expect(PaymentParser.parse(text, from: .screenshot, timeZone: cairo) == nil, "Should reject: \(text)")
        }
    }

    @Test func readsArabicCommaSpaceThousandsAndBrokenOcr() {
        let r03 = PaymentParser.parse("انستاباي\nتم التحويل بنجاح\nالمبلغ ١،٥٠٠ جنيه\nرقم مرجعي 551122334455", from: .screenshot, timeZone: cairo)
        #expect(r03?.amount == 1500)
        #expect(r03?.provider == .instaPay)

        let r04 = PaymentParser.parse("InstaPay\nTransaction Successful\n1 500.00 EGP\nReference 667788990011", from: .screenshot, timeZone: cairo)
        #expect(r04?.amount == 1500)

        let r06 = PaymentParser.parse("انستا با ي\nت م التحويل بنجاح\n400 جنيه\nرقم مرجعي 223344556677", from: .screenshot, timeZone: cairo)
        #expect(r06?.amount == 400)
        #expect(r06?.provider == .instaPay)
        #expect(r06?.confidence == .high)

        let r52 = PaymentParser.parse("انستاباي\nتم التحويل بنجاح\nالرقم المرجعي\n900111222333\n750.00\nجنيه مصري", from: .screenshot, timeZone: cairo)
        #expect(r52?.amount == 750)
        #expect(r52?.currency == "EGP")
        #expect(r52?.confidence == .high)
    }

    @Test func keepsValidReceiptsWithDisclaimersAndIgnoresFeesVatAndBalance() {
        let r07 = PaymentParser.parse(
            "InstaPay\nTransaction Successful\nAmount 1,200 EGP\nRef: 123456789012\nIf transaction failed to reflect, contact your bank.",
            from: .screenshot, timeZone: cairo)
        #expect(r07?.amount == 1200)

        let r08 = PaymentParser.parse(
            "انستاباي\nتم التحويل بنجاح\nالمبلغ 650 جنيه\nلم يتم خصم رسوم\nرقم مرجعي 123456789012",
            from: .screenshot, timeZone: cairo)
        #expect(r08?.amount == 650)

        let r15 = PaymentParser.parse(
            "Vodafone Cash\nTransfer Successful\n18,200.00 EGP\nAvailable balance\nAmount: 500.00 EGP",
            from: .screenshot, timeZone: cairo)
        #expect(r15?.amount == 500)

        let r20 = PaymentParser.parse(
            "اورنج كاش\nتم التحويل بنجاح\nضريبة القيمة المضافة 14 جنيه\nالمبلغ 1000 جنيه",
            from: .screenshot, timeZone: cairo)
        #expect(r20?.amount == 1000)

        let r27 = PaymentParser.parse(
            "QNB\nTransfer Successful\nTotal: 505.00 EGP\nFees: 5.00 EGP\nAmount: 500.00 EGP\nRef: QNB123456789",
            from: .screenshot, timeZone: cairo)
        #expect(r27?.amount == 500)

        let r50 = PaymentParser.parse(
            "InstaPay\nTransaction Successful\nFees\nEGP 10.00\n900.00 EGP\nReference 556677889900",
            from: .screenshot, timeZone: cairo)
        #expect(r50?.amount == 900)
    }

    @Test func readsHyphenatedSpacedRefsAndFlexibleDates() {
        let r23 = PaymentParser.parse("CIB\nTransfer Successful\nAmount 12,000 EGP\nReference: FT26-360-ABCDE", from: .screenshot, timeZone: cairo)
        #expect(r23?.reference == "FT26-360-ABCDE")
        #expect(r23?.confidence == .high)

        let r31 = PaymentParser.parse("CIB\nTransfer Successful\nAmount 2,000 EGP\nRef No: 4122 3344 5566", from: .screenshot, timeZone: cairo)
        #expect(r31?.reference == "4122 3344 5566")

        let usDate = PaymentParser.parse("InstaPay\nTransaction Successful\n05/20/2026\n500 EGP\nRef: 1234567890", from: .screenshot, timeZone: cairo)
        #expect(usDate?.paidAt != nil)

        let shortYear = PaymentParser.parse("InstaPay\nTransaction Successful\n26/12/26 10:15 PM\n500 EGP\nRef: 1234567890", from: .screenshot, timeZone: cairo)
        #expect(shortYear?.paidAt != nil)
    }

    @Test func normalizesPhonesAndPreventsDoublePlusInExportCell() {
        #expect(PeopleDirectory.normalizePhone("01000000021") == "201000000021")
        #expect(PeopleDirectory.normalizePhone("00201000000022") == "201000000022")
        #expect(PeopleDirectory.normalizePhone("+201000000021") == "201000000021")
        #expect(ExportCell.optional(phone: "+201000000021") == .phone("+201000000021"))
        #expect(ExportCell.optional(phone: "201000000021") == .phone("+201000000021"))
    }
}
