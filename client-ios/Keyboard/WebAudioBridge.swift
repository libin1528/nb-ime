import Foundation
import UIKit
import WebKit

/// 隐藏 WKWebView 麦克风采集桥（v0.5 · 热待机保活 + 120ms 环形预录缓冲）：
/// - 键盘打开即预热 MediaStream + AudioContext，按下说话仅切换内存开关（< 2ms 启动，彻底消除 400ms 冷启动等待）
/// - 内置 120ms 环形缓冲（仅 ~8 KB），按下瞬间自动回溯起音，实现和桌面端一样的「按下即说」
/// - 离开键盘或空闲超时（未说话 10 秒 / 说完后 15 秒）自动彻底释放麦克风硬件，保障隐私与省电
final class NBWebAudioBridge: NSObject, WKUIDelegate, WKNavigationDelegate {
    var onReady: (() -> Void)?
    var onWarmChanged: ((Bool) -> Void)?
    var onAudioChunk: ((_ samples: [Float], _ level: Float) -> Void)?
    var onCaptureStarted: (() -> Void)?
    var onCaptureStopped: (() -> Void)?
    var onError: ((String) -> Void)?

    private(set) var webView: WKWebView!
    private(set) var isReady = false
    private(set) var isWarm = false
    private(set) var isCapturing = false
    private var pendingWarm = false
    private var pendingStart = false
    private var heartbeatTimer: Timer?
    private var idleReleaseTimer: Timer?

    override init() {
        super.init()
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.websiteDataStore = .nonPersistent()

        let wv = WKWebView(frame: CGRect(x: 0, y: 0, width: 1, height: 1), configuration: config)
        wv.alpha = 0.01
        wv.isOpaque = false
        wv.isUserInteractionEnabled = false
        wv.accessibilityElementsHidden = true
        self.webView = wv

        config.userContentController.add(WeakMessageHandler(self), name: "nbAudio")
        wv.uiDelegate = self
        wv.navigationDelegate = self
    }

    func attach(to parentView: UIView) {
        guard webView.superview == nil else { return }
        webView.frame = CGRect(x: 0, y: 0, width: 1, height: 1)
        parentView.addSubview(webView)
        parentView.sendSubviewToBack(webView)
        loadCapturePage()
    }

    private func loadCapturePage() {
        webView.loadHTMLString(Self.captureHTML, baseURL: URL(string: "https://keyboard-dictation.invalid/")!)
    }

    /// 键盘出现时静默预热音频流，按下说话时 0ms 即刻收音；若 10 秒内未开口则自动释放硬件省电。
    func warmUp() {
        cancelIdleRelease()
        if !isReady {
            pendingWarm = true
            return
        }
        startHeartbeat()
        webView.evaluateJavaScript("window.nbWarmUp && window.nbWarmUp(); 0", completionHandler: nil)
        if !isCapturing {
            scheduleIdleRelease(after: 10.0)
        }
    }

    /// 0ms 开始采集（若已热待机，仅切换内存开关并立刻吐出 120ms 起音预缓冲）。
    func startCapture() {
        cancelIdleRelease()
        guard !isCapturing else { return }
        if !isReady {
            pendingStart = true
            return
        }
        isCapturing = true
        startHeartbeat()
        webView.evaluateJavaScript("window.nbStartCapture && window.nbStartCapture(); 0") { [weak self] _, err in
            if let err {
                self?.isCapturing = false
                self?.onError?("启动麦克风失败：\(err.localizedDescription)")
            }
        }
    }

    /// 结束本次采集（刷新尾音后保持热待机，15 秒无操作自动释放硬件）。
    func stopCapture() {
        pendingStart = false
        guard isCapturing else { return }
        isCapturing = false
        webView.evaluateJavaScript("window.nbStopCapture && window.nbStopCapture(); 0", completionHandler: nil)
        scheduleIdleRelease(after: 15.0)
    }

    /// 离开键盘或空闲超时：彻底关闭麦克风轨道与 AudioContext，熄灭系统橙色指示灯。
    func releaseAudio() {
        pendingWarm = false
        pendingStart = false
        isCapturing = false
        isWarm = false
        cancelIdleRelease()
        stopHeartbeat()
        webView.evaluateJavaScript("window.nbRelease && window.nbRelease(); 0", completionHandler: nil)
        onWarmChanged?(false)
    }

    func teardown() {
        releaseAudio()
        webView.stopLoading()
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "nbAudio")
        webView.removeFromSuperview()
    }

    private func startHeartbeat() {
        guard heartbeatTimer == nil else { return }
        // 每 3 秒发一次保活心跳（JS 侧 8 秒超时自毁），减少跨进程唤醒耗电
        heartbeatTimer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: true) { [weak self] _ in
            self?.webView.evaluateJavaScript("window.nbHeartbeat && window.nbHeartbeat(); 0", completionHandler: nil)
        }
    }

    private func stopHeartbeat() {
        heartbeatTimer?.invalidate()
        heartbeatTimer = nil
    }

    private func scheduleIdleRelease(after seconds: TimeInterval = 15.0) {
        cancelIdleRelease()
        idleReleaseTimer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in
            guard let self, !self.isCapturing else { return }
            self.releaseAudio()
        }
    }

    private func cancelIdleRelease() {
        idleReleaseTimer?.invalidate()
        idleReleaseTimer = nil
    }

    // MARK: - WKUIDelegate

    func webView(
        _ webView: WKWebView,
        requestMediaCapturePermissionFor origin: WKSecurityOrigin,
        initiatedByFrame frame: WKFrameInfo,
        type: WKMediaCaptureType,
        decisionHandler: @escaping (WKPermissionDecision) -> Void
    ) {
        decisionHandler(type == .microphone ? .grant : .deny)
    }

    // MARK: - WKNavigationDelegate

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        isReady = false
        isWarm = false
        stopHeartbeat()
        cancelIdleRelease()
        if isCapturing {
            isCapturing = false
            onError?("音频进程被回收，请重试")
        }
        onWarmChanged?(false)
        loadCapturePage()
    }

    // MARK: - 消息处理

    fileprivate func handleMessage(_ rawBody: Any) {
        guard let body = rawBody as? [String: Any],
              let type = body["type"] as? String else { return }

        switch type {
        case "ready":
            isReady = true
            onReady?()
            if pendingStart {
                pendingStart = false
                startCapture()
            } else if pendingWarm {
                pendingWarm = false
                warmUp()
            }
        case "warm":
            isWarm = true
            onWarmChanged?(true)
            if !isCapturing && idleReleaseTimer == nil {
                scheduleIdleRelease(after: 10.0)
            }
        case "released":
            isWarm = false
            onWarmChanged?(false)
        case "started":
            onCaptureStarted?()
        case "stopped":
            isCapturing = false
            onCaptureStopped?()
        case "error", "interrupted":
            isCapturing = false
            isWarm = false
            onWarmChanged?(false)
            let msg = body["message"] as? String ?? "麦克风采集已中断"
            onError?(msg)
        case "chunk":
            guard let b64 = body["b64"] as? String,
                  let data = Data(base64Encoded: b64) else { return }
            let count = data.count / MemoryLayout<Float>.size
            guard count > 0 else { return }
            var samples = [Float](repeating: 0, count: count)
            _ = samples.withUnsafeMutableBytes { dst in
                data.copyBytes(to: dst)
            }
            let level = (body["level"] as? Double).map { Float($0) } ?? NBAudioPreprocess.level(samples)
            onAudioChunk?(samples, level)
        default:
            break
        }
    }

    // MARK: - 内联热待机采集脚本（16 kHz 单声道 Float32 + 120ms 环形预录缓冲）

    private static let captureHTML = """
    <!doctype html>
    <html>
    <head><meta charset="utf-8"></head>
    <body>
    <script>
    (function() {
      const TARGET_RATE = 16000;
      const CHUNK_SAMPLES = 1600;     // 100ms 发送块
      const PREROLL_SAMPLES = 1920;   // 120ms 起音环形预缓冲（仅 ~7.6 KB）

      let stream = null, ctx = null, source = null, processor = null, sink = null, watchdog = null;
      let warming = null;
      let isRecording = false;
      let pending = [];
      let ring = new Float32Array(PREROLL_SAMPLES);
      let ringPos = 0;
      let ringFilled = 0;
      let lastHeartbeat = performance.now();
      let previousSessionType = 'auto';

      function post(obj) {
        try { window.webkit.messageHandlers.nbAudio.postMessage(obj); } catch (e) {}
      }

      function float32ToBase64(float32) {
        const bytes = new Uint8Array(float32.buffer, float32.byteOffset, float32.byteLength);
        let binary = '';
        const step = 0x4000;
        for (let i = 0; i < bytes.length; i += step) {
          binary += String.fromCharCode.apply(null, bytes.subarray(i, i + step));
        }
        return btoa(binary);
      }

      function pushRing(samples) {
        for (let i = 0; i < samples.length; i++) {
          ring[ringPos] = samples[i];
          ringPos = (ringPos + 1) % PREROLL_SAMPLES;
          if (ringFilled < PREROLL_SAMPLES) ringFilled++;
        }
      }

      function drainRing() {
        if (ringFilled === 0) return null;
        const out = new Float32Array(ringFilled);
        const start = (ringPos - ringFilled + PREROLL_SAMPLES) % PREROLL_SAMPLES;
        const firstPart = Math.min(ringFilled, PREROLL_SAMPLES - start);
        out.set(ring.subarray(start, start + firstPart), 0);
        if (firstPart < ringFilled) {
          out.set(ring.subarray(0, ringFilled - firstPart), firstPart);
        }
        ringFilled = 0;
        ringPos = 0;
        return out;
      }

      function emitChunk(merged) {
        if (!merged || merged.length === 0) return;
        let sum = 0;
        for (let i = 0; i < merged.length; i++) sum += merged[i] * merged[i];
        const rms = Math.sqrt(sum / merged.length);
        const db = rms > 1e-6 ? 20 * Math.log10(rms) : -100;
        const level = Math.min(1, Math.max(0, (db + 55) / 40));
        post({ type: 'chunk', b64: float32ToBase64(merged), level: level });
      }

      function flushPending(force) {
        if (pending.length === 0) return;
        let total = 0;
        for (const a of pending) total += a.length;
        if (!force && total < CHUNK_SAMPLES) return;
        const merged = new Float32Array(total);
        let offset = 0;
        for (const a of pending) { merged.set(a, offset); offset += a.length; }
        pending = [];
        emitChunk(merged);
      }

      function teardownPipeline(emitReleased) {
        isRecording = false;
        pending = [];
        ringFilled = 0;
        ringPos = 0;
        clearInterval(watchdog);
        watchdog = null;
        try { if (processor) { processor.onaudioprocess = null; processor.disconnect(); } } catch (e) {}
        try { if (source) source.disconnect(); } catch (e) {}
        try { if (sink) sink.disconnect(); } catch (e) {}
        try { if (stream) stream.getTracks().forEach(t => t.stop()); } catch (e) {}
        try { if (ctx) ctx.close().catch(() => {}); } catch (e) {}
        try { if (navigator.audioSession) navigator.audioSession.type = previousSessionType; } catch (e) {}
        processor = null; source = null; sink = null; stream = null; ctx = null;
        if (emitReleased) post({ type: 'released' });
      }

      async function ensureWarm() {
        if (stream && ctx && ctx.state === 'running') return;
        if (warming) return warming;

        warming = (async () => {
          try {
            const audioSession = navigator.audioSession;
            if (audioSession) {
              previousSessionType = audioSession.type || 'auto';
              try { audioSession.type = 'play-and-record'; } catch (e) {}
            }
            stream = await navigator.mediaDevices.getUserMedia({
              audio: { echoCancellation: true, noiseSuppression: true, autoGainControl: true },
              video: false
            });
            const track = stream.getAudioTracks()[0];
            if (track) {
              track.onended = () => {
                const wasRec = isRecording;
                teardownPipeline(true);
                if (wasRec) post({ type: 'interrupted', message: '麦克风被系统中断' });
              };
            }

            const AudioCtx = window.AudioContext || window.webkitAudioContext;
            ctx = new AudioCtx({ latencyHint: 'interactive' });
            await ctx.resume();

            processor = ctx.createScriptProcessor(1024, 1, 1);
            sink = ctx.createGain();
            sink.gain.value = 0;
            processor.connect(sink);
            sink.connect(ctx.destination);

            source = ctx.createMediaStreamSource(stream);
            source.connect(processor);

            const step = (ctx.sampleRate || 48000) / TARGET_RATE;
            let position = 0, acc = 0, cnt = 0;
            processor.onaudioprocess = function(ev) {
              const input = ev.inputBuffer.getChannelData(0);
              const out = new Float32Array(Math.ceil(input.length / step) + 1);
              let written = 0;
              for (let i = 0; i < input.length; i++) {
                acc += input[i]; cnt += 1; position += 1;
                if (position >= step) {
                  position -= step;
                  out[written++] = Math.max(-1, Math.min(1, acc / cnt));
                  acc = 0; cnt = 0;
                }
              }
              if (written <= 0) return;
              const slice = out.subarray(0, written);
              if (isRecording) {
                pending.push(slice);
                flushPending(false);
              } else {
                pushRing(slice);
              }
            };

            lastHeartbeat = performance.now();
            clearInterval(watchdog);
            watchdog = setInterval(() => {
              if (performance.now() - lastHeartbeat > 8000) {
                teardownPipeline(true);
              }
            }, 3000);

            post({ type: 'warm' });
          } catch (err) {
            teardownPipeline(false);
            throw err;
          } finally {
            warming = null;
          }
        })();

        return warming;
      }

      window.nbHeartbeat = function() { lastHeartbeat = performance.now(); };

      window.nbWarmUp = function() {
        ensureWarm().catch(() => {});
      };

      window.nbStartCapture = async function() {
        try {
          await ensureWarm();
          if (ctx && ctx.state === 'suspended') await ctx.resume();
          pending = [];
          isRecording = true;
          // 立刻把按下前 120ms 环形预录的起音送出，实现真正 0ms 开口不吞字
          const pre = drainRing();
          if (pre && pre.length > 0) emitChunk(pre);
          post({ type: 'started' });
        } catch (err) {
          isRecording = false;
          post({ type: 'error', message: (err && err.name ? err.name + ': ' : '') + (err && err.message ? err.message : String(err)) });
        }
      };

      window.nbStopCapture = function() {
        if (!isRecording) return;
        isRecording = false;
        flushPending(true);
        post({ type: 'stopped' });
      };

      window.nbRelease = function() {
        teardownPipeline(true);
      };

      post({ type: 'ready' });
    })();
    </script>
    </body>
    </html>
    """
}

private final class WeakMessageHandler: NSObject, WKScriptMessageHandler {
    weak var target: NBWebAudioBridge?
    init(_ target: NBWebAudioBridge) { self.target = target }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.handleMessage(message.body)
    }
}
