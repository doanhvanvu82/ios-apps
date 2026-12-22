import Foundation

/// Patch cho Unity WebGL: inject script vào index.html để xử lý các lỗi phổ biến
/// khi chạy trên iOS / WebKit (kể cả harness Linux).
enum UnityWebGLPatch {
    
    /// Áp dụng patch: thêm script vào index.html, inject init script cho WebView.
    static func apply(to root: GameResourceRoot, gameDir: URL, title: String) {
        guard var html = root.customIndexHTML ?? readIndexHTML(from: root, gameDir: gameDir) else {
            AppLog.warn("UnityWebGL: không đọc được index.html để inject patch")
            return
        }
        
        // 1. Thêm meta COOP/COEP cho SharedArrayBuffer (nếu chưa có)
        if !html.contains("Cross-Origin-Opener-Policy") {
            html = injectCOOPCOEP(into: html)
        }
        
        // 2. Inject script fix trước </head>
        let patchScript = generatePatchScript(gameDir: gameDir, title: title)
        if let headEnd = html.range(of: "</head>", options: .caseInsensitive) {
            html.insert(contentsOf: patchScript, at: headEnd.lowerBound)
        } else if let bodyStart = html.range(of: "<body", options: .caseInsensitive) {
            html.insert(contentsOf: patchScript, at: bodyStart.lowerBound)
        }
        
        root.customIndexHTML = html
    }
    
    private static func readIndexHTML(from root: GameResourceRoot, gameDir: URL) -> String? {
        if let source = root.source(for: "index.html") {
            return try? String(data: Data(reading: source), encoding: .utf8)
        }
        let indexPath = gameDir.appendingPathComponent("index.html")
        return try? String(contentsOf: indexPath, encoding: .utf8)
    }
    
    private static func injectCOOPCOEP(into html: String) -> String {
        let metaTags = """
        <meta http-equiv="Cross-Origin-Opener-Policy" content="same-origin">
        <meta http-equiv="Cross-Origin-Embedder-Policy" content="require-corp">
        """
        if let headEnd = html.range(of: "</head>", options: .caseInsensitive) {
            var result = html
            result.insert(contentsOf: metaTags, at: headEnd.lowerBound)
            return result
        }
        return html
    }
    
    /// Tạo script patch xử lý:
    /// - Steamworks.NET: chặn SteamAPI_Init() để không crash
    /// - Addressables sync loading: override WaitForCompletion
    /// - Caching.IsVersionCached missing: shim
    /// - Cursor lock: disable requestPointerLock
    /// - Loader bypass: ẩn #unity-loading-bar khi trang ready
    /// - Memory: cảnh báo nếu TOTAL_MEMORY quá thấp
    /// - UnityEngine namespace guard: wait for Module/UnityEngine to be ready
    private static func generatePatchScript(gameDir: URL, title: String) -> String {
        return """
        <script>
        (function() {
            'use strict';
            
            // 1. Steamworks.NET shim — chặn mọi gọi SteamAPI để không throw
            if (typeof window.Steamworks === 'undefined') {
                window.Steamworks = {
                    SteamAPI_Init: function() { return false; },
                    SteamAPI_RestartAppIfNecessary: function() { return false; },
                    SteamAPI_Shutdown: function() {},
                    SteamUserStats: function() { return { RequestCurrentStats: function(cb) { cb && cb(false); } }; },
                    SteamUser: function() { return { GetSteamID: function() { return { GetAccountID: function() { return 0; } }; } }; },
                    SteamFriends: function() { return { GetPersonaName: function() { return 'Player'; } }; },
                    SteamUtils: function() { return { GetAppID: function() { return { m_AppId: 0 }; } }; }
                };
            }
            
            // 2. UnityEngine.Caching.IsVersionCached shim (Unity 2022+ WebGL thiếu method này)
            // Wait for UnityEngine to be available
            function installCachingShim() {
                if (typeof UnityEngine !== 'undefined' && UnityEngine.Caching && !UnityEngine.Caching.IsVersionCached) {
                    UnityEngine.Caching.IsVersionCached = function() { return false; };
                    console.log('[GameHub] Caching.IsVersionCached shim installed');
                    return true;
                }
                return false;
            }
            if (!installCachingShim()) {
                // Retry when UnityEngine loads
                var checkCount = 0;
                var checkInterval = setInterval(function() {
                    checkCount++;
                    if (installCachingShim() || checkCount > 200) { // 100 seconds max
                        clearInterval(checkInterval);
                    }
                }, 500);
            }
            
            // 3. Addressables sync loading override — WebGL không hỗ trợ WaitForCompletion
            function installAddressablesShim() {
                var ns = UnityEngine?.ResourceManagement?.AsyncOperations?.AsyncOperationBase?.prototype;
                if (ns && ns.WaitForCompletion && !ns.__gamehubPatched) {
                    ns.__gamehubPatched = true;
                    var orig = ns.WaitForCompletion;
                    ns.WaitForCompletion = function() {
                        console.warn('[GameHub] Addressables WaitForCompletion called on WebGL — returning incomplete operation');
                        return this;
                    };
                    console.log('[GameHub] Addressables WaitForCompletion patched');
                    return true;
                }
                return false;
            }
            if (!installAddressablesShim()) {
                var checkCount = 0;
                var checkInterval = setInterval(function() {
                    checkCount++;
                    if (installAddressablesShim() || checkCount > 200) {
                        clearInterval(checkInterval);
                    }
                }, 500);
            }
            
            // 4. Cursor lock disable — iOS/WebKit không hỗ trợ pointer lock
            var origRequestPointerLock = Element.prototype.requestPointerLock;
            if (origRequestPointerLock) {
                Element.prototype.requestPointerLock = function() {
                    console.warn('[GameHub] requestPointerLock disabled on iOS');
                    return Promise.reject(new Error('Pointer lock not supported'));
                };
            }
            
            // 5. Loader bypass: auto-hide #unity-loading-bar khi game ready
            var loaderHidden = false;
            function tryHideLoader() {
                if (loaderHidden) return;
                var loader = document.getElementById('unity-loading-bar') ||
                            document.getElementById('unity-progress-bar-empty') ||
                            document.querySelector('.unity-loading-bar');
                if (loader) {
                    var canvas = document.querySelector('canvas');
                    var unityLoaded = canvas && canvas.width > 0 && canvas.height > 0;
                    if (unityLoaded || document.readyState === 'complete') {
                        loader.style.display = 'none';
                        loaderHidden = true;
                        console.log('[GameHub] Unity loader hidden');
                    }
                }
            }
            
            // Check định kỳ
            var loaderCheck = setInterval(tryHideLoader, 500);
            window.addEventListener('load', function() {
                clearInterval(loaderCheck);
                tryHideLoader();
            });
            
            // 6. Memory heap warning & limit
            if (typeof Module !== 'undefined' && Module.TOTAL_MEMORY) {
                var memMB = Module.TOTAL_MEMORY / (1024 * 1024);
                if (memMB < 256) {
                    console.warn('[GameHub] Unity TOTAL_MEMORY = ' + memMB + 'MB — có thể OOM, khuyến nghị ≥ 512MB');
                }
                if (memMB > 2048) {
                    console.warn('[GameHub] Unity TOTAL_MEMORY = ' + memMB + 'MB — quá lớn, có thể crash iOS, khuyến nghị ≤ 1024MB');
                }
            }
            
            // 7. Error handler: catch IL2CPP signature mismatch & missing UnityEngine
            window.addEventListener('error', function(e) {
                if (e.message) {
                    if (e.message.includes('call_indirect')) {
                        console.error('[GameHub] IL2CPP signature mismatch — game này có thể build sai target (IL2CPP thay vì WebGL)');
                    }
                    if (e.message.includes("Can't find variable: UnityEngine")) {
                        console.error('[GameHub] UnityEngine not loaded yet — game may have loader issues');
                    }
                }
            });
            
            // 8. Override console.log to catch WebGL init errors early
            var origConsoleError = console.error;
            console.error = function() {
                var args = Array.prototype.slice.call(arguments);
                if (args.some(function(a) { return typeof a === 'string' && a.includes('Unable to find type'); })) {
                    console.warn('[GameHub] Missing Unity type — game may be built with newer Unity version');
                }
                origConsoleError.apply(console, arguments);
            };
            
            console.log('[GameHub] Unity WebGL patch applied for: ' + document.title);
        })();
        </script>
        """
    }
}

// Helper để đọc Data từ GameFileSource
extension Data {
    init(reading source: GameFileSource) throws {
        if let data = source.read(offset: 0, count: source.fileSize) {
            self = data
        } else {
            throw NSError(domain: "GameHub", code: -1, userInfo: [NSLocalizedDescriptionKey: "Cannot read source"])
        }
    }
}
