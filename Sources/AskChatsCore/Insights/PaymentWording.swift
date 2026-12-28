import Foundation

/// The words that show a payment, or show that there is none. All in folded spelling (see `SearchText`).
enum PaymentWording {
    /// Receipts that did not go through, and requests to pay.
    static let notAPayment = Pattern(
        #"\b(?:(?<!\bif transaction )(?<!\bif payment )(?<!\bif transfer )(?<!\bif it )failed|failure|declined|unsuccessful|not successful|rejected|pending|processing(?! fee)|in progress|insufficient|cancell?ed|reversed|refunded|expired|on hold|awaiting (?:payment|bank transfer|transfer)|unpaid|amount due|payment due|please pay|not completed|could not|couldn't|unable to)\b"#
        + #"|\b(?:money request|payment request|collect request|request money|request to pay|is requesting|requested money|requests? you to)\b"#
        + #"|فشل|مرفوض|تم رفض|لم تتم|لم يتم(?! (?:خصم|تحصيل|فرض) رسوم)|لم تنجح|غير ناجح|قيد التنفيذ|قيد المعالجه|قيد الانتظار|قيد المراجعه"#
        + #"|جاري (?:التنفيذ|المعالجه|التحويل)|معلقه|(?:تحويل|العمليه|المعامله) معلق|ملغي|ملغاه|تم الغاء|الغاء التحويل|تم استرداد|استرداد المبلغ"#
        + #"|بانتظار الدفع|في انتظار الدفع|فاتوره مستحقه|مستحق الدفع|رصيدك غير كاف|رصيد غير كاف|تعذر"#
        + #"|طلب (?:تحويل|دفع|تحصيل|اموال|استلام اموال|سحب)|(?:يطلب|بيطلب|طلب) منك"#)

    /// A receipt saying the money moved.
    static let done = Pattern(
        #"(?<!\bnot )successful|\bsuccess\b|\bcompleted\b|money sent|payment sent|\byou(?:'ve| have)? (?:sent|received|paid|transferred)\b|\bsent successfully\b"#
        + #"|بنجاح|ت ?م (?:التحويل|تحويل|الارسال|ارسال|استلام|الدفع|خصم|ايداع)"#)

    /// Any mention of money moving.
    static let transfer = Pattern(
        #"transfer|\bsent\b|\breceived\b|\bpaid\b|تحويل|حولت|استلام|استلمت|ارسال|\b[7h]aw+[ae]*lt"#)

    /// A sum is meant, even when its digits are not readable.
    static let money = Pattern(#"\b(?:egp|usd|sar|aed|eur|amount)\b|جنيه|ريال|درهم|دولار|المبلغ"#)

    /// Words of price lists and of instructions on how to pay; not receipts.
    static let offer = Pattern(
        #"\b(?:prices?|offers?|discount|package|per month|monthly|pay (?:via|by|using|with)|send (?:to|on)|payment methods?)\b"#
        + #"|السعر|الاسعار|اسعار|اشتراك|العرض|عرض خاص|خصم \d|باقه|باقات|شهريا|طرق الدفع|طريقه الدفع|الدفع عن طريق|للدفع|للحجز|حول علي|ابعت علي"#)

    private static let providers: [(PaymentProvider, Pattern)] = [
        (.instaPay, Pattern(#"insta ?p ?a ?y|انستا ?با ?ي|انستا ?pay|\bipn\b"#)),
        (.vodafoneCash, Pattern(#"vodafone ?cash|\bvf[ -]?cash|فودافون ?كاش|فودا ?كاش|vodafone[^\n]{0,20}wallet|محفظه فودافون"#)),
        (.orangeCash, Pattern(#"orange ?(?:cash|money)|[او]رنج ?(?:كاش|موني)"#)),
        (.etisalatCash, Pattern(#"etisalat ?cash|e& ?(?:cash|money)|اتصالات ?كاش|اي اند ?كاش"#)),
        (.bankTransfer, Pattern(
            #"bank ?transfer|\biban\b|\bswift\b|account (?:number|no)|تحويل بنكي|حساب بنكي|رقم الحساب"#
            + #"|\bcib\b|\bqnb\b|\bhsbc\b|\bnbe\b|banque misr|alex ?bank|البنك الاهلي|بنك مصر|بنك القاهره"#)),
    ]

    static func provider(_ folded: String) -> PaymentProvider {
        providers.first { $0.1.matches(folded) }?.0 ?? .other
    }
}
