import Foundation

/// Reads a payment out of the words of a picture or a message. No database, no guessing from a number alone.
public enum PaymentParser {
    /// Words after a bare number that show it counts something else than money.
    private static let countedThing = Pattern(
        #"^ ?(?:مره|مرات|يوم|ايام|شهر|شهور|اسبوع|ساعه|دقيقه|كيلو|جرام|جم|متر|صور|صوره|ملف|فيديو|قطع|قطعه|علب|علبه|حصه|حصص|days?|times|pics?|photos?|files?|months?|weeks?|hours?|sessions?|pcs|kg|gm?)(?![\p{L}])"#)
    /// Without a written currency, smaller numbers are usually counts.
    private static let smallestBareAmount: Decimal = 20

    /// `nil` when the text shows no payment. `evidence` says whether the words were read from a picture.
    public static func parse(_ text: String, from evidence: PaymentEvidence, timeZone: TimeZone = .current) -> ParsedPayment? {
        let prepared = PaymentText(text)
        guard prepared.folded.contains(where: \.isNumber), !PaymentWording.notAPayment.matches(prepared.folded) else {
            return nil
        }
        return switch evidence {
        case .screenshot: receipt(prepared, timeZone: timeZone)
        case .claimed: claim(prepared, timeZone: timeZone)
        }
    }

    /// Whether a picture tells of a finished transfer, but its amount cannot be made out, as after a poor photo.
    /// Somebody has to look at it: leaving it out without a word would make the totals look complete.
    static func isUnclear(_ text: String) -> Bool {
        let prepared = PaymentText(text), words = prepared.folded
        let isDone = PaymentWording.done.matches(words), moves = PaymentWording.transfer.matches(words)
        let hasProvider = PaymentWording.provider(words) != .other
        // "Workout completed" is no receipt, and neither is a price list that names InstaPay.
        let isReceipt = isDone
            ? hasProvider || moves || PaymentWording.money.matches(words)
            : hasProvider && moves && !PaymentWording.offer.matches(words)
        return isReceipt && !PaymentWording.notAPayment.matches(words)
            && !PaymentAmounts.find(prepared.lines.map(\.folded)).contains { $0.score > 0 }
    }

    private static func receipt(_ text: PaymentText, timeZone: TimeZone) -> ParsedPayment? {
        let provider = PaymentWording.provider(text.folded)
        let isDone = PaymentWording.done.matches(text.folded)
        guard provider != .other || isDone || PaymentWording.transfer.matches(text.folded) else { return nil }
        let candidates = PaymentAmounts.find(text.lines.map(\.folded)).filter { $0.score > 0 }
        guard let best = candidates.max(by: { ($0.score, -$0.line) < ($1.score, -$1.line) }) else { return nil }
        let reference = PaymentDetails.reference(text.lines)
        if !isDone {
            let prices = Set(candidates.filter { $0.currency != nil }.map(\.value))
            if PaymentWording.offer.matches(text.folded) || (reference == nil && prices.count > 1) { return nil }
        }
        var payment = ParsedPayment(
            amount: best.value, currency: best.currency ?? "EGP", provider: provider, reference: reference,
            paidAt: PaymentDetails.date(text.lines, timeZone: timeZone),
            sender: PaymentDetails.sender(text.lines), receiver: PaymentDetails.receiver(text.lines))
        judge(&payment, isDone: isDone, hasCurrency: best.currency != nil)
        return payment
    }

    private static func judge(_ payment: inout ParsedPayment, isDone: Bool, hasCurrency: Bool) {
        let known = payment.provider != .other
        let parties = payment.sender != nil || payment.receiver != nil
        var reasons: [String] = []
        if isDone { reasons.append("says the transfer went through") }
        if known { reasons.append("names \(payment.provider.title)") }
        if payment.reference != nil { reasons.append("has a reference number") }
        if parties { reasons.append("shows who sent or received") }
        if !hasCurrency { reasons.append("no currency written; EGP assumed") }
        if isDone, known, payment.reference != nil, hasCurrency {
            payment.confidence = .high
        } else if (isDone && (known || parties || payment.reference != nil)) || (known && payment.reference != nil) {
            payment.confidence = .medium
        } else {
            payment.confidence = .low
            reasons.append("few signs of a finished receipt")
        }
        payment.reasons = reasons
    }

    private static func claim(_ text: PaymentText, timeZone: TimeZone) -> ParsedPayment? {
        guard let claim = PaymentClaim.find(text.folded) else { return nil }
        let provider = PaymentWording.provider(text.folded)
        let inSentence = PaymentAmounts.find([claim.sentence])
        let written = inSentence.first { $0.currency != nil }
            ?? PaymentAmounts.find(text.lines.map(\.folded)).first { $0.currency != nil }
        let bare = inSentence.first { isBareAmount($0, claim: claim, provider: provider) }
        guard let best = written ?? bare else { return nil }
        let reference = PaymentDetails.reference(text.lines)
        var reasons = ["written in a message, with no receipt"]
        if provider != .other { reasons.append("names \(provider.title)") }
        if reference != nil { reasons.append("has a reference number") }
        if best.currency == nil { reasons.append("no currency written; EGP assumed") }
        return ParsedPayment(
            amount: best.value, currency: best.currency ?? "EGP", provider: provider, reference: reference,
            paidAt: PaymentDetails.date(text.lines, timeZone: timeZone),
            confidence: provider != .other && reference != nil ? .medium : .low, reasons: reasons)
    }

    /// A number with no currency counts only right after wording about money.
    private static func isBareAmount(
        _ candidate: PaymentAmounts.Candidate, claim: PaymentClaim.Claim, provider: PaymentProvider
    ) -> Bool {
        guard claim.isAboutMoney || provider != .other, candidate.value >= smallestBareAmount else { return false }
        // A year is not an amount.
        if candidate.value >= 2_020, candidate.value <= 2_035 { return false }
        let tail = String(candidate.context[candidate.range.upperBound...])
        return !countedThing.matches(tail)
    }
}
