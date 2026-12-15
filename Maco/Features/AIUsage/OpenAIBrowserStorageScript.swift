import Foundation

enum OpenAIBrowserStorageScript {
    static func source(_ payload: OpenAIBrowserStorage, id: String, handler: String) throws -> String {
        try payload.validate()
        let encoded = try JSONEncoder().encode(payload.entries).base64EncodedString()
        let quotedID = String(data: try JSONEncoder().encode(id), encoding: .utf8)!
        let quotedHandler = String(data: try JSONEncoder().encode(handler), encoding: .utf8)!
        return #"""
        (() => {
          if (location.origin !== 'https://platform.openai.com' || window.top !== window) return;
          const id = \#(quotedID), marker = 'maco-import-' + id;
          const report = result => { try { window.webkit.messageHandlers[\#(quotedHandler)].postMessage({id, ...result}); } catch {} };
          try {
            if (sessionStorage.getItem(marker) === 'done') { report({ok:true}); return; }
            const incoming = JSON.parse(new TextDecoder('utf-8').decode(Uint8Array.from(atob('\#(encoded)'), c => c.charCodeAt(0))));
            const previous = new Map();
            for (let i=0; i<localStorage.length; i++) { const key=localStorage.key(i); previous.set(key, localStorage.getItem(key)); }
            try {
              localStorage.clear();
              for (const [key, value] of Object.entries(incoming)) localStorage.setItem(key, value);
            } catch {
              let restored = true;
              try { localStorage.clear(); for (const [key,value] of previous) localStorage.setItem(key,value); } catch { restored = false; }
              report({ok:false, restored}); return;
            }
            try { sessionStorage.setItem(marker, 'done'); } catch {}
            report({ok:true});
          } catch { report({ok:false, restored:true}); }
        })();
        """#
    }
}
