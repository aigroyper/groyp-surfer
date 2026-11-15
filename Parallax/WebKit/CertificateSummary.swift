import Security
import WebKit

/// Who a page's TLS certificate was issued to and by, read from WebKit's server trust.
struct CertificateSummary: Equatable {
    var issuedTo: String
    var issuedBy: String?

    @MainActor
    static func of(_ webView: WKWebView) -> CertificateSummary? {
        guard let trust = webView.serverTrust,
              let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
              let leaf = chain.first,
              let subject = SecCertificateCopySubjectSummary(leaf) as String? else { return nil }
        let issuer = chain.count > 1 ? SecCertificateCopySubjectSummary(chain[1]) as String? : nil
        return CertificateSummary(issuedTo: subject, issuedBy: issuer)
    }
}
