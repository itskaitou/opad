import CoreGraphics
import Foundation

/// Lifecycle state for OPad's native on-iPad H.264 screen recorder.
enum ScreenRecorderState: Equatable, Sendable {
    case idle
    case recording(startedAt: Date)
    case finalizing

    var isRecording: Bool {
        if case .recording = self { return true }
        return false
    }

    var startedAt: Date? {
        if case .recording(let date) = self { return date }
        return nil
    }
}

/// Pure Foundation policy, filename, resolution scaling, and safety limits for OPad's native
/// in-app screen recorder (`AVAssetWriter` H.264 faststart `.mp4`).
enum ScreenRecorderPolicy {
    static let actionName = "capture-record"
    static let maxLongEdge: Int = 1920
    static let targetFPS: Int = 30
    static let targetBitrate: Int = 8_000_000
    static let maxDurationSeconds: TimeInterval = 600
    static let minFreeDiskBytes: Int64 = 100 * 1024 * 1024

    /// Computes H.264-safe even output pixel dimensions capped at `maxLongEdge`.
    static func outputDimensions(
        sourceWidth: CGFloat,
        sourceHeight: CGFloat,
        scale: CGFloat = 1,
        maxLongEdge: Int = maxLongEdge
    ) -> (width: Int, height: Int) {
        let safeScale = max(1, scale)
        let rawW = max(2, Double(sourceWidth) * Double(safeScale))
        let rawH = max(2, Double(sourceHeight) * Double(safeScale))
        let cap = max(2, Double(maxLongEdge))
        let longEdge = max(rawW, rawH)
        let factor = longEdge > cap ? (cap / longEdge) : 1.0
        let w = max(2, (Int((rawW * factor).rounded()) / 2) * 2)
        let h = max(2, (Int((rawH * factor).rounded()) / 2) * 2)
        return (w, h)
    }

    /// Formats elapsed recording seconds as zero-padded `MM:SS` (`00:12`, `01:05`).
    static func formatElapsed(_ seconds: TimeInterval) -> String {
        let whole = max(0, Int(seconds))
        return String(format: "%02d:%02d", whole / 60, whole % 60)
    }

    /// UTC timestamped MP4 filename (`recording-YYYYMMDD-HHMMSS.mp4`).
    static func fileName(at date: Date = Date()) -> String {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.timeZone = TimeZone(secondsFromGMT: 0)
        fmt.dateFormat = "yyyyMMdd-HHmmss"
        return "recording-\(fmt.string(from: date)).mp4"
    }

    /// `Documents/Captures/` destination folder (automatically visible in Folio Files).
    static func capturesDirectory(in documents: URL) -> URL {
        documents.appendingPathComponent("Captures", isDirectory: true)
    }

    /// Returns `false` only when the destination volume reports strictly less free space than `minimumBytes`.
    static func hasSufficientDiskSpace(at url: URL, minimumBytes: Int64 = minFreeDiskBytes) -> Bool {
        let target = FileManager.default.fileExists(atPath: url.path) ? url : url.deletingLastPathComponent()
        guard let values = try? target.resourceValues(forKeys: [
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey
        ]) else {
            return true
        }
        if let important = values.volumeAvailableCapacityForImportantUsage, important > 0 {
            return important >= minimumBytes
        }
        if let available = values.volumeAvailableCapacity, available > 0 {
            return Int64(available) >= minimumBytes
        }
        return true
    }
}


/// Zero-dialog in-WebView `MediaRecorder` bridge for Guided Access screen recording.
///
/// iPadOS Guided Access suppresses Apple's ReplayKit permission sheet (`RPRecordingErrorUserDeclined -5801`).
/// When Guided Access is active and the focused tile is a `WKWebView` playing a WebRTC `<video>` stream
/// (GeForce NOW, Xbox Cloud Gaming) or a live `<canvas>` (Game Vibes WebGL), `MediaRecorder` captures the
/// hardware-decoded video + stereo audio tracks directly into native H.264/AAC `.mp4` chunks with zero
/// system prompts.
enum WebMediaRecorder {
    static let handlerName = "opadWebMediaRec"

    enum Event: Equatable, Sendable {
        case started(id: String, mimeType: String, width: Int, height: Int, hasAudio: Bool)
        case unavailable(id: String, reason: String)
        case chunk(id: String, data: Data)
        case done(id: String, width: Int, height: Int)
        case error(id: String, message: String)
    }

    static func parse(_ body: Any) -> Event? {
        guard let dict = body as? [String: Any],
              let event = dict["event"] as? String,
              let id = dict["id"] as? String, !id.isEmpty else {
            return nil
        }
        switch event {
        case "started":
            let mime = (dict["mime"] as? String) ?? "video/mp4"
            let w = (dict["width"] as? NSNumber)?.intValue ?? 0
            let h = (dict["height"] as? NSNumber)?.intValue ?? 0
            let audio = (dict["hasAudio"] as? Bool) ?? false
            return .started(id: id, mimeType: mime, width: w, height: h, hasAudio: audio)
        case "unavailable":
            let reason = (dict["reason"] as? String) ?? "no-stream"
            return .unavailable(id: id, reason: reason)
        case "chunk":
            guard let b64 = dict["b64"] as? String, let data = Data(base64Encoded: b64), !data.isEmpty else {
                return nil
            }
            return .chunk(id: id, data: data)
        case "done":
            let w = (dict["width"] as? NSNumber)?.intValue ?? 0
            let h = (dict["height"] as? NSNumber)?.intValue ?? 0
            return .done(id: id, width: w, height: h)
        case "error":
            let msg = (dict["message"] as? String) ?? "MediaRecorder error"
            return .error(id: id, message: msg)
        default:
            return nil
        }
    }

    static func startJS(sessionID: String, bitrate: Int = ScreenRecorderPolicy.targetBitrate) -> String {
        "window.__opadMediaRec&&window.__opadMediaRec.start(\(jsQuote(sessionID)),\(max(1_000_000, bitrate)));"
    }

    static func stopJS(sessionID: String) -> String {
        "window.__opadMediaRec&&window.__opadMediaRec.stop(\(jsQuote(sessionID)));"
    }

    private static func jsQuote(_ s: String) -> String {
        let escaped = s.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "'", with: "\\'")
        return "'\(escaped)'"
    }

    /// Page-world script injected at `.atDocumentStart` into browser tiles; stays completely dormant until
    /// `window.__opadMediaRec.start(id, bitrate)` is explicitly invoked by `ScreenRecorderController`.
    static let pageScript = """
    (() => {
      try {
        if (window.__opadMediaRec) return;
        const post = (payload) => {
          try {
            const h = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.opadWebMediaRec;
            if (h && typeof h.postMessage === 'function') h.postMessage(payload);
          } catch (_) {}
        };

        let activeRec = null;
        let activeId = null;
        let activeAudioCtx = null;
        let activeWidth = 0;
        let activeHeight = 0;
        let chain = Promise.resolve();

        const closeAudioCtx = () => {
          if (activeAudioCtx) {
            try { activeAudioCtx.close(); } catch (_) {}
            activeAudioCtx = null;
          }
        };

        // Route remote WebRTC audio tracks through WebAudio so iPadOS WebKit MediaRecorder receives
        // continuous 48 kHz stereo PCM rather than zero-padded 10ms-in-20ms libwebrtc frames.
        const normalizeAudioTracks = (aTracks) => {
          if (!aTracks || aTracks.length === 0) return [];
          const Ctx = window.AudioContext || window.webkitAudioContext;
          if (typeof Ctx !== 'function') return aTracks;
          try {
            closeAudioCtx();
            const ctx = new Ctx({ sampleRate: 48000 });
            const src = ctx.createMediaStreamSource(new MediaStream(aTracks));
            const dst = ctx.createMediaStreamDestination();
            src.connect(dst);
            if (ctx.state === 'suspended' && typeof ctx.resume === 'function') {
              ctx.resume().catch(() => {});
            }
            const clean = dst.stream.getAudioTracks();
            if (clean && clean.length > 0) {
              activeAudioCtx = ctx;
              return clean;
            }
            try { ctx.close(); } catch (_) {}
          } catch (_) {}
          return aTracks;
        };

        const sendBlob = (id, blob) => {
          if (!blob || blob.size === 0) return;
          chain = chain.then(() => blob.arrayBuffer()).then((buf) => {
            const bytes = new Uint8Array(buf);
            const SLICE = 384 * 1024;
            for (let off = 0; off < bytes.length; off += SLICE) {
              const sub = bytes.subarray(off, Math.min(bytes.length, off + SLICE));
              let bin = '';
              for (let i = 0; i < sub.length; i += 8192) {
                bin += String.fromCharCode.apply(null, sub.subarray(i, Math.min(sub.length, i + 8192)));
              }
              post({ event: 'chunk', id, b64: btoa(bin) });
            }
          }).catch((err) => {
            post({ event: 'error', id, message: String(err && err.message ? err.message : err) });
          });
        };

        const collectStream = () => {
          const vTracks = [];
          const aTracks = [];
          const seen = new Set();
          let width = 0;
          let height = 0;

          const videos = Array.prototype.slice.call(document.querySelectorAll('video'));
          for (let i = 0; i < videos.length; i++) {
            const v = videos[i];
            const s = v && v.srcObject;
            if (!s || typeof s.getTracks !== 'function') continue;
            const vts = typeof s.getVideoTracks === 'function' ? s.getVideoTracks() : [];
            const ats = typeof s.getAudioTracks === 'function' ? s.getAudioTracks() : [];
            for (let j = 0; j < vts.length; j++) {
              const t = vts[j];
              if (t && t.readyState === 'live' && !seen.has(t.id)) {
                seen.add(t.id);
                vTracks.push(t);
                if (v.videoWidth > width) { width = v.videoWidth; height = v.videoHeight; }
              }
            }
            for (let j = 0; j < ats.length; j++) {
              const t = ats[j];
              if (t && t.readyState === 'live' && !seen.has(t.id)) {
                seen.add(t.id);
                aTracks.push(t);
              }
            }
          }

          const audios = Array.prototype.slice.call(document.querySelectorAll('audio'));
          for (let i = 0; i < audios.length; i++) {
            const a = audios[i];
            const s = a && a.srcObject;
            if (!s || typeof s.getAudioTracks !== 'function') continue;
            const ats = s.getAudioTracks();
            for (let j = 0; j < ats.length; j++) {
              const t = ats[j];
              if (t && t.readyState === 'live' && !seen.has(t.id)) {
                seen.add(t.id);
                aTracks.push(t);
              }
            }
          }

          if (vTracks.length > 0) {
            const cleanAudio = normalizeAudioTracks(aTracks);
            return { stream: new MediaStream(vTracks.concat(cleanAudio)), width, height, hasAudio: cleanAudio.length > 0 };
          }

          // Fallback for live WebGL / Game Vibes <canvas> when no WebRTC <video> is present.
          const canvases = Array.prototype.slice.call(document.querySelectorAll('canvas'));
          let bestCanvas = null;
          let bestArea = 0;
          for (let i = 0; i < canvases.length; i++) {
            const c = canvases[i];
            if (!c || typeof c.captureStream !== 'function') continue;
            const area = (c.width || 0) * (c.height || 0);
            if (c.width >= 300 && c.height >= 200 && area > bestArea) {
              bestCanvas = c;
              bestArea = area;
            }
          }
          if (bestCanvas) {
            try {
              const cs = bestCanvas.captureStream(60);
              const tracks = cs.getVideoTracks().concat(aTracks);
              if (tracks.length > 0) {
                return { stream: new MediaStream(tracks), width: bestCanvas.width, height: bestCanvas.height, hasAudio: aTracks.length > 0 };
              }
            } catch (_) {}
          }
          return null;
        };

        const start = (id, bitrate) => {
          if (typeof MediaRecorder !== 'function') {
            post({ event: 'unavailable', id, reason: 'mediarecorder-unsupported' });
            return;
          }
          if (activeRec && activeRec.state !== 'inactive') {
            try { activeRec.stop(); } catch (_) {}
          }
          const found = collectStream();
          if (!found) {
            post({ event: 'unavailable', id, reason: 'no-stream' });
            return;
          }

          const candidates = [
            'video/mp4;codecs=avc1,mp4a.40.2',
            'video/mp4;codecs=avc1',
            'video/mp4',
            ''
          ];
          let chosenMime = '';
          for (let i = 0; i < candidates.length; i++) {
            const c = candidates[i];
            if (!c || (typeof MediaRecorder.isTypeSupported === 'function' && MediaRecorder.isTypeSupported(c))) {
              chosenMime = c;
              break;
            }
          }

          let rec = null;
          try {
            const opts = {};
            if (chosenMime) opts.mimeType = chosenMime;
            if (bitrate && bitrate > 0) opts.videoBitsPerSecond = bitrate;
            rec = new MediaRecorder(found.stream, opts);
          } catch (_) {
            try {
              rec = new MediaRecorder(found.stream);
            } catch (err2) {
              post({ event: 'unavailable', id, reason: String(err2 && err2.message ? err2.message : err2) });
              return;
            }
          }

          activeRec = rec;
          activeId = id;
          activeWidth = found.width || window.innerWidth || 1280;
          activeHeight = found.height || window.innerHeight || 720;
          chain = Promise.resolve();

          rec.ondataavailable = (ev) => {
            if (ev && ev.data && ev.data.size > 0) sendBlob(id, ev.data);
          };
          rec.onerror = (ev) => {
            const msg = (ev && ev.error && ev.error.message) ? ev.error.message : 'MediaRecorder runtime error';
            post({ event: 'error', id, message: msg });
          };
          rec.onstop = () => {
            const w = activeWidth;
            const h = activeHeight;
            if (activeRec === rec) {
              activeRec = null;
              activeId = null;
              closeAudioCtx();
            }
            chain = chain.then(() => {
              post({ event: 'done', id, width: w, height: h });
            });
          };

          try {
            rec.start(1000);
            post({
              event: 'started',
              id,
              mime: rec.mimeType || chosenMime || 'video/mp4',
              width: activeWidth,
              height: activeHeight,
              hasAudio: found.hasAudio
            });
          } catch (err) {
            activeRec = null;
            activeId = null;
            post({ event: 'unavailable', id, reason: String(err && err.message ? err.message : err) });
          }
        };

        const stop = (id) => {
          if (!activeRec || (id && activeId && activeId !== id)) {
            post({ event: 'done', id: id || activeId || '', width: activeWidth, height: activeHeight });
            return;
          }
          try {
            if (activeRec.state !== 'inactive') {
              activeRec.stop();
            } else {
              const doneId = activeId || id || '';
              activeRec = null;
              activeId = null;
              chain = chain.then(() => post({ event: 'done', id: doneId, width: activeWidth, height: activeHeight }));
            }
          } catch (err) {
            post({ event: 'error', id: activeId || id || '', message: String(err && err.message ? err.message : err) });
          }
        };

        Object.defineProperty(window, '__opadMediaRec', {
          value: Object.freeze({ start, stop }),
          configurable: false,
          enumerable: false,
          writable: false
        });
      } catch (_) {}
    })();
    """
}
