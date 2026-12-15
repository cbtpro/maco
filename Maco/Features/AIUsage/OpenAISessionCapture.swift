import Foundation

/// Capture only the successful balance request in the app-owned official Dashboard page.
enum OpenAISessionCapture {
    static let billingURL = AIUsageKind.openAIAPI.website
    static let balanceURL = "https://api.openai.com/v1/dashboard/billing/credit_grants"

    static func allowsNavigation(_ url: URL?, mainFrame: Bool, popup: Bool) -> Bool {
        guard let url else { return false }
        if !mainFrame { return ["https", "data", "blob"].contains(url.scheme ?? "") || url.absoluteString == "about:blank" }
        if popup && url.absoluteString == "about:blank" { return true }
        return url.scheme == "https" && url.host != nil && url.user == nil && url.password == nil
    }

    static func credential(body: Any, frameURL: URL?, originScheme: String, originHost: String,
                           originPort: Int, mainFrame: Bool) -> AIUsageCredential? {
        guard isPlatformFrame(frameURL: frameURL, scheme: originScheme, host: originHost, port: originPort, main: mainFrame),
              let body = body as? [String: Any], body["url"] as? String == balanceURL,
              let token = body["token"] as? String else { return nil }
        let organization = (body["organization"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let credential = AIUsageCredential(token: token, organization: organization)
        return (try? credential.validate(for: .openAIAPI)) != nil ? credential : nil
    }

    static func isPlatformFrame(frameURL: URL?, scheme: String, host: String, port: Int, main: Bool) -> Bool {
        main && scheme == "https" && host == "platform.openai.com" && [0, 443].contains(port)
            && frameURL?.scheme == "https" && frameURL?.host == "platform.openai.com"
            && frameURL?.user == nil && frameURL?.password == nil && (frameURL?.port == nil || frameURL?.port == 443)
    }

    static func script(handler: String) -> String {
        let quoted = String(data: try! JSONEncoder().encode(handler), encoding: .utf8)!
        return #"""
        (() => {
          if (location.origin !== 'https://platform.openai.com' || window.top !== window) return;
          const endpoint = 'https://api.openai.com/v1/dashboard/billing/credit_grants';
          const matches = raw => { try { return new URL(raw, location.href).href === endpoint; } catch { return false; } };
          const report = headers => {
            try {
              const auth = headers.get('authorization') || '';
              const match = /^Bearer (sess-[A-Za-z0-9_.-]+)$/.exec(auth);
              if (!match || match[1].length > 4096) return;
              window.webkit.messageHandlers[\#(quoted)].postMessage({url: endpoint, token: match[1], organization: headers.get('openai-organization') || ''});
            } catch {}
          };
          const originalFetch = window.fetch;
          window.fetch = function(input, init) {
            let headers = null;
            try {
              const url = typeof input === 'string' || input instanceof URL ? String(input) : input.url;
              const method = String(init?.method || input?.method || 'GET').toUpperCase();
              if (method === 'GET' && matches(url)) headers = new Headers(init?.headers !== undefined ? init.headers : input?.headers);
            } catch {}
            return originalFetch.apply(this, arguments).then(response => {
              if (headers && response.status === 200 && matches(response.url)) report(headers);
              return response;
            });
          };
          const metadata = new WeakMap();
          const proto = XMLHttpRequest.prototype, open = proto.open, setHeader = proto.setRequestHeader, send = proto.send;
          proto.open = function(method, url) {
            metadata.delete(this);
            if (String(method).toUpperCase() === 'GET' && matches(url)) metadata.set(this, new Headers());
            return open.apply(this, arguments);
          };
          proto.setRequestHeader = function(name, value) {
            const headers = metadata.get(this), lower = String(name).toLowerCase();
            if (headers && (lower === 'authorization' || lower === 'openai-organization')) headers.append(name, value);
            return setHeader.apply(this, arguments);
          };
          proto.send = function() {
            const headers = metadata.get(this);
            if (headers) this.addEventListener('load', () => {
              if (this.status === 200 && matches(this.responseURL)) report(headers);
            }, {once: true});
            return send.apply(this, arguments);
          };
        })();
        """#
    }
}
