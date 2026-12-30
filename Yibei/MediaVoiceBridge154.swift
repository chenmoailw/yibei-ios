import AVFoundation
import AudioToolbox
import Foundation
import Speech
import UIKit
import WebKit

/// 医背 1.54 · 原生桥通用 JS 回调工具（JSON 序列化后注入主线程，避免字符串拼接引号注入）
private enum YBNativeEventEmitter {
    static func emit(webView: WKWebView?, functionName: String, payload: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: []),
              let json = String(data: data, encoding: .utf8) else { return }
        let js = "\(functionName)(\(json));"
        let block: () -> Void = {
            webView?.evaluateJavaScript(js, completionHandler: nil)
        }
        if Thread.isMainThread { block() } else { DispatchQueue.main.async(execute: block) }
    }
}

// MARK: - 原生相机（yibeiCamera）——直接拍照返回压缩 JPEG，不走相册选择器

final class CameraBridge154: NSObject, WKScriptMessageHandler, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
    weak var webView: WKWebView?
    private weak var presenter: UIViewController?
    private var activeRequestId = ""

    init(presenter: UIViewController) {
        self.presenter = presenter
        super.init()
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "yibeiCamera",
              let body = message.body as? [String: Any],
              (body["action"] as? String) == "capture" else { return }
        activeRequestId = (body["reqId"] as? String) ?? ""
        DispatchQueue.main.async { [weak self] in
            self?.presentCamera()
        }
    }

    private func presentCamera() {
        guard UIImagePickerController.isSourceTypeAvailable(.camera) else {
            emit(["ok": false, "cancelled": false, "message": "当前设备无可用摄像头"])
            return
        }
        AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
            DispatchQueue.main.async {
                guard let self = self else { return }
                guard granted else {
                    self.emit(["ok": false, "cancelled": false, "message": "相机权限未开启，请在 iPhone「设置 → 医背」中允许相机权限"])
                    return
                }
                guard let presenter = self.presenter else { return }
                let picker = UIImagePickerController()
                picker.sourceType = .camera
                picker.mediaTypes = ["public.image"]
                picker.cameraCaptureMode = .photo
                picker.allowsEditing = false
                picker.modalPresentationStyle = .fullScreen
                picker.delegate = self
                presenter.present(picker, animated: true, completion: nil)
            }
        }
    }

    private func emit(_ payload: [String: Any]) {
        var full = payload
        full["event"] = "photo"
        full["reqId"] = activeRequestId
        YBNativeEventEmitter.emit(webView: webView, functionName: "window.__ybNativeCameraEvent", payload: full)
    }

    func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
        let image = info[.originalImage] as? UIImage
        picker.dismiss(animated: true, completion: nil)
        guard let image = image else {
            emit(["ok": false, "cancelled": false, "message": "拍照结果为空"])
            return
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            let maxSide: CGFloat = 1600
            let longest = max(image.size.width, image.size.height)
            let scale = longest > maxSide ? maxSide / longest : 1.0
            let targetSize = CGSize(width: max(1, round(image.size.width * scale)),
                                    height: max(1, round(image.size.height * scale)))
            let renderer = UIGraphicsImageRenderer(size: targetSize)
            let resized = renderer.image { _ in
                image.draw(in: CGRect(origin: .zero, size: targetSize))
            }
            guard let data = resized.jpegData(compressionQuality: 0.80) else {
                self.emit(["ok": false, "cancelled": false, "message": "图片编码失败"])
                return
            }
            let dataUrl = "data:image/jpeg;base64," + data.base64EncodedString()
            self.emit(["ok": true, "dataUrl": dataUrl, "mime": "image/jpeg"])
        }
    }

    func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
        picker.dismiss(animated: true, completion: nil)
        emit(["ok": false, "cancelled": true])
    }
}

// MARK: - 原生录音（yibeiAudio）——AAC m4a 录音并回调 base64 dataURL

final class AudioBridge154: NSObject, WKScriptMessageHandler, AVAudioRecorderDelegate {
    weak var webView: WKWebView?
    private var recorder: AVAudioRecorder?
    private var recordStartAt: Date?
    private var cancelled = false
    private var lastDuration: TimeInterval = 0

    override init() {
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(handleInterruption(_:)), name: AVAudioSession.interruptionNotification, object: nil)
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    @objc private func handleInterruption(_ note: Notification) {
        guard let info = note.userInfo,
              let typeRaw = info[AVAudioSessionInterruptionTypeKey] as? UInt,
              AVAudioSession.InterruptionType(rawValue: typeRaw) == .began,
              recorder != nil else { return }
        finishRecording(userCancelled: true)
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "yibeiAudio", let body = message.body as? [String: Any] else { return }
        let action = body["action"] as? String ?? ""
        switch action {
        case "start":
            DispatchQueue.main.async { [weak self] in self?.startRecording() }
        case "stop":
            DispatchQueue.main.async { [weak self] in self?.finishRecording(userCancelled: false) }
        case "cancel":
            DispatchQueue.main.async { [weak self] in self?.finishRecording(userCancelled: true) }
        default:
            break
        }
    }

    private func emitAudio(_ payload: [String: Any]) {
        YBNativeEventEmitter.emit(webView: webView, functionName: "window.__ybNativeAudioEvent", payload: payload)
    }

    private func audioDir() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("YibeiTempAudio", isDirectory: true)
        if !FileManager.default.fileExists(atPath: base.path) {
            try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        }
        // 清理历史遗留临时录音，只保留当前正在录的文件
        if let files = try? FileManager.default.contentsOfDirectory(at: base, includingPropertiesForKeys: nil) {
            for f in files { try? FileManager.default.removeItem(at: f) }
        }
        return base
    }

    private func startRecording() {
        guard recorder == nil else { return }
        let session = AVAudioSession.sharedInstance()
        session.requestRecordPermission { [weak self] granted in
            DispatchQueue.main.async {
                guard let self = self else { return }
                guard granted else {
                    self.emitAudio(["event": "recordStart", "ok": false, "message": "麦克风权限未开启，请在系统设置中允许医背使用麦克风"])
                    return
                }
                do {
                    try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker])
                    try session.setActive(true, options: [])
                    let url = self.audioDir().appendingPathComponent("rec-\(UUID().uuidString.prefix(8)).m4a")
                    let settings: [String: Any] = [
                        AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
                        AVSampleRateKey: 44100,
                        AVNumberOfChannelsKey: 1,
                        AVEncoderAudioQualityKey: AVAudioQuality.medium.rawValue
                    ]
                    let rec = try AVAudioRecorder(url: url, settings: settings)
                    rec.delegate = self
                    rec.isMeteringEnabled = false
                    guard rec.record() else {
                        self.recorder = nil
                        try? session.setActive(false, options: [.notifyOthersOnDeactivation])
                        self.emitAudio(["event": "recordStart", "ok": false, "message": "无法启动录音"])
                        return
                    }
                    self.recorder = rec
                    self.cancelled = false
                    self.recordStartAt = Date()
                    self.lastDuration = 0
                    self.emitAudio(["event": "recordStart", "ok": true])
                } catch {
                    self.recorder = nil
                    try? session.setActive(false, options: [.notifyOthersOnDeactivation])
                    self.emitAudio(["event": "recordStart", "ok": false, "message": "录音初始化失败：" + error.localizedDescription])
                }
            }
        }
    }

    private func finishRecording(userCancelled: Bool) {
        guard let rec = recorder else { return }
        lastDuration = rec.currentTime
        if let start = recordStartAt {
            lastDuration = max(lastDuration, Date().timeIntervalSince(start))
        }
        cancelled = userCancelled
        recorder = nil
        if userCancelled {
            let url = rec.url
            rec.stop()
            try? FileManager.default.removeItem(at: url)
            try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
            emitAudio(["event": "recordStop", "ok": false, "cancelled": true])
        } else {
            rec.stop()
        }
    }

    func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) {
        let url = recorder.url
        defer {
            try? FileManager.default.removeItem(at: url)
            try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
        }
        if cancelled || !flag {
            emitAudio(["event": "recordStop", "ok": false, "cancelled": true])
            return
        }
        guard let data = try? Data(contentsOf: url), data.count > 0 else {
            emitAudio(["event": "recordStop", "ok": false, "message": "录音文件为空"])
            return
        }
        let dur = max(1, Int(round(lastDuration)))
        emitAudio([
            "event": "recordStop",
            "ok": true,
            "duration": dur,
            "dataUrl": "data:audio/mp4;base64," + data.base64EncodedString()
        ])
    }

    func audioRecorderEncodeErrorDidOccur(_ recorder: AVAudioRecorder, error: Error?) {
        emitAudio(["event": "recordStop", "ok": false, "message": error?.localizedDescription ?? "录音编码失败"])
    }
}

// MARK: - 语音识别（yibeiSpeech）——实时听写转文字 + 语音文件转文字

final class SpeechBridge154: NSObject, WKScriptMessageHandler {
    weak var webView: WKWebView?
    private var audioEngine: AVAudioEngine?
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var isListening = false
    private var sessionGeneration = 0

    override init() {
        super.init()
    }

    deinit {
        stopEngineResources()
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "yibeiSpeech", let body = message.body as? [String: Any] else { return }
        let action = body["action"] as? String ?? ""
        switch action {
        case "startLive":
            DispatchQueue.main.async { [weak self] in self?.startLive() }
        case "stopLive":
            DispatchQueue.main.async { [weak self] in self?.stopLive(emitStopEvent: true) }
        case "transcribeAudio":
            guard let dataUrl = body["dataUrl"] as? String,
                  let mediaId = body["mediaId"] as? String else { return }
            transcribeDataUrl(dataUrl, mediaId: mediaId)
        default:
            break
        }
    }

    private func emitSpeech(_ payload: [String: Any]) {
        YBNativeEventEmitter.emit(webView: webView, functionName: "window.__ybNativeSpeechEvent", payload: payload)
    }

    private func makeRecognizer() -> SFSpeechRecognizer? {
        if let r = SFSpeechRecognizer(locale: Locale(identifier: "zh-CN")), r.isAvailable { return r }
        return SFSpeechRecognizer(locale: Locale(identifier: "zh-Hans")) ?? SFSpeechRecognizer()
    }

    private func withPermissions(_ completion: @escaping (Bool, String?) -> Void) {
        SFSpeechRecognizer.requestAuthorization { status in
            guard status == .authorized else {
                DispatchQueue.main.async { completion(false, "语音识别权限未开启，请在 iPhone「设置 → 医背」中允许语音识别") }
                return
            }
            AVAudioSession.sharedInstance().requestRecordPermission { micGranted in
                DispatchQueue.main.async {
                    if micGranted {
                        completion(true, nil)
                    } else {
                        completion(false, "麦克风权限未开启，请在 iPhone「设置 → 医背」中允许麦克风权限")
                    }
                }
            }
        }
    }

    // MARK: 实时听写

    private func startLive() {
        guard !isListening else { return }
        withPermissions { [weak self] ok, message in
            guard let self = self else { return }
            guard ok, let recognizer = self.makeRecognizer() else {
                self.emitSpeech(["event": "dictationStart", "ok": false, "message": message ?? "当前设备不支持中文语音识别"])
                return
            }
            self.isListening = true
            self.sessionGeneration += 1
            let gen = self.sessionGeneration
            do {
                let session = AVAudioSession.sharedInstance()
                try session.setCategory(.record, mode: .measurement, options: [.duckOthers])
                try session.setActive(true, options: .notifyOthersOnDeactivation)

                let engine = AVAudioEngine()
                let inputNode = engine.inputNode
                let format = inputNode.outputFormat(forBus: 0)
                guard format.sampleRate > 0 else {
                    self.stopLive(emitStopEvent: false)
                    self.emitSpeech(["event": "dictationStart", "ok": false, "message": "当前设备麦克风输入不可用"])
                    return
                }

                self.recognitionRequest = SFSpeechAudioBufferRecognitionRequest()
                self.recognitionRequest?.shouldReportPartialResults = true

                inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
                    self?.recognitionRequest?.append(buffer)
                }
                engine.prepare()
                try engine.start()
                self.audioEngine = engine

                self.emitSpeech(["event": "dictationStart", "ok": true])
                self.startTaskCycle(recognizer: recognizer, gen: gen)
            } catch {
                self.stopLive(emitStopEvent: false)
                self.emitSpeech(["event": "dictationStart", "ok": false, "message": "启动听写失败：" + error.localizedDescription])
            }
        }
    }

    /// 开启一轮识别任务；一句话 final 后自动开启下一轮，保持长按/持续听写体验连贯。
    private func startTaskCycle(recognizer: SFSpeechRecognizer, gen: Int) {
        guard isListening, gen == sessionGeneration, let req = recognitionRequest else { return }
        let task = recognizer.recognitionTask(with: req) { [weak self] result, error in
            guard let self = self else { return }
            DispatchQueue.main.async {
                guard self.isListening, gen == self.sessionGeneration else { return }
                if let result = result {
                    let text = result.bestTranscription.formattedString
                    let isFinal = result.isFinal
                    self.emitSpeech(["event": "partial", "text": text, "final": isFinal, "isFinal": isFinal])
                    if isFinal && self.isListening {
                        self.rotateRecognitionCycle(recognizer: recognizer, gen: gen)
                        return
                    }
                }
                if let error = error, self.isListening {
                    // 静音超时或服务暂时不可用时自动续一轮，不打断用户输入；若错误立即连续发生 3 次以上则交由 on-device 限制兜底。
                    self.rotateRecognitionCycle(recognizer: recognizer, gen: gen, afterError: error)
                }
            }
        }
        self.recognitionTask = task
    }

    private var errorCycleCount = 0
    private var fileTranscribeTasks: [String: SFSpeechRecognitionTask] = [:]
    private var lastErrorAt: Date = .distantPast

    private func rotateRecognitionCycle(recognizer: SFSpeechRecognizer, gen: Int, afterError: Error? = nil) {
        guard isListening, gen == sessionGeneration else { return }
        if let err = afterError as NSError? {
            let now = Date()
            if now.timeIntervalSince(lastErrorAt) < 2.0 {
                errorCycleCount += 1
            } else {
                errorCycleCount = 0
            }
            lastErrorAt = now
            if errorCycleCount >= 4 {
                // 连续报错（如无网络且不支持端侧识别）停止，给用户明确提示
                stopLive(emitStopEvent: false)
                emitSpeech(["event": "error", "message": "语音识别暂时中断：" + err.localizedDescription + "（可检查网络后重试）"])
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                guard let self = self, self.isListening, gen == self.sessionGeneration else { return }
                self.newCycleRequest(recognizer: recognizer, gen: gen)
            }
        } else {
            newCycleRequest(recognizer: recognizer, gen: gen)
        }
    }

    private func newCycleRequest(recognizer: SFSpeechRecognizer, gen: Int) {
        guard isListening, gen == sessionGeneration else { return }
        recognitionTask?.cancel()
        recognitionTask = nil
        let newReq = SFSpeechAudioBufferRecognitionRequest()
        newReq.shouldReportPartialResults = true
        recognitionRequest = newReq
        startTaskCycle(recognizer: recognizer, gen: gen)
    }

    private func stopLive(emitStopEvent: Bool) {
        if isListening || audioEngine != nil {
            isListening = false
            sessionGeneration += 1
            stopEngineResources()
            try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
            if emitStopEvent {
                emitSpeech(["event": "dictationStop", "ok": true])
            }
        }
    }

    private func stopEngineResources() {
        isListening = false
        audioEngine?.inputNode.removeTap(onBus: 0)
        audioEngine?.stop()
        audioEngine = nil
        recognitionRequest?.endAudio()
        recognitionRequest = nil
        recognitionTask?.cancel()
        recognitionTask = nil
    }

    // MARK: 语音文件转文字

    private func transcribeDataUrl(_ dataUrl: String, mediaId: String) {
        var base64 = dataUrl
        if let range = base64.range(of: "base64,") {
            base64 = String(base64[range.upperBound...])
        }
        guard let data = Data(base64Encoded: base64, options: .ignoreUnknownCharacters) else {
            emitSpeech(["event": "transcribe", "ok": false, "mediaId": mediaId, "message": "语音数据解码失败"])
            return
        }
        let tempURL = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("yb-transcribe-\(UUID().uuidString.prefix(8)).m4a")
        do {
            try data.write(to: tempURL, options: [.atomic])
        } catch {
            emitSpeech(["event": "transcribe", "ok": false, "mediaId": mediaId, "message": "语音临时文件写入失败"])
            return
        }

        withPermissions { [weak self] ok, message in
            guard let self = self else { return }
            guard ok, let recognizer = self.makeRecognizer() else {
                try? FileManager.default.removeItem(at: tempURL)
                self.emitSpeech(["event": "transcribe", "ok": false, "mediaId": mediaId, "message": message ?? "当前设备不支持语音识别"])
                return
            }
            // 听写进行中时临时切回 .record 不影响已有会话；转写完成后恢复 ambient
            let req = SFSpeechURLRecognitionRequest(url: tempURL)
            req.shouldReportPartialResults = false
            if recognizer.supportsOnDeviceRecognition {
                req.requiresOnDeviceRecognition = true
            }
            let task = recognizer.recognitionTask(with: req) { [weak self] result, error in
                guard let self = self else { return }
                DispatchQueue.main.async {
                    guard self.fileTranscribeTasks[mediaId] != nil else { return }
                    if let result = result, result.isFinal {
                        self.fileTranscribeTasks.removeValue(forKey: mediaId)
                        let text = result.bestTranscription.formattedString
                        try? FileManager.default.removeItem(at: tempURL)
                        self.emitSpeech(["event": "transcribe", "ok": true, "mediaId": mediaId, "text": text])
                    } else if error != nil {
                        self.fileTranscribeTasks.removeValue(forKey: mediaId)
                        let text = result?.bestTranscription.formattedString ?? ""
                        let okFlag = !text.isEmpty
                        try? FileManager.default.removeItem(at: tempURL)
                        self.emitSpeech(["event": "transcribe", "ok": okFlag, "mediaId": mediaId, "text": text,
                                         "message": okFlag ? "" : (error?.localizedDescription ?? "未识别到语音内容")])
                    }
                }
            }
            DispatchQueue.main.async { self.fileTranscribeTasks[mediaId] = task }
        }
    }
}
