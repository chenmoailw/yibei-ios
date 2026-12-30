import AVFoundation
import AudioToolbox
import Foundation
import Speech
import UIKit
import WebKit

/// 医背 1.55 · 原生桥通用 JS 回调工具（JSON 序列化后注入主线程，避免字符串拼接引号注入）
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

// MARK: - 原生相机（yibeiCamera）——原生相机取景、权限引导、顶层 VC present

final class CameraBridge154: NSObject, WKScriptMessageHandler, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
    weak var webView: WKWebView?
    private weak var presenter: UIViewController?
    private var activeRequestId = ""
    private var isPresentingCamera = false
    private var captureToken = UUID()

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
            self?.requestCameraFlow()
        }
    }

    private func requestCameraFlow() {
        guard UIImagePickerController.isSourceTypeAvailable(.camera) else {
            emit(["ok": false, "cancelled": false, "message": "当前设备无可用摄像头"])
            return
        }
        guard !isPresentingCamera else { return }

        let status = AVCaptureDevice.authorizationStatus(for: .video)
        switch status {
        case .authorized:
            schedulePresentCamera()
        case .notDetermined:
            let token = UUID()
            captureToken = token
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                DispatchQueue.main.async {
                    guard let self = self, self.captureToken == token else { return }
                    if granted {
                        self.schedulePresentCamera()
                    } else {
                        self.emit(["ok": false, "cancelled": false, "denied": true, "message": "相机权限未开启，请在 iPhone「设置 → 医背」中允许相机权限"])
                    }
                }
            }
        default:
            emit(["ok": false, "cancelled": false, "denied": true, "message": "相机权限未开启，请在 iPhone「设置 → 医背」中允许相机权限"])
        }
    }

    private func schedulePresentCamera() {
        // 先收起软键盘，等待键盘收起与底部面板关闭动画落定后再 present，避免 UIKit 转场冲突
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) { [weak self] in
            self?.presentCameraNow(retry: 0)
        }
    }

    private func topPresenter() -> UIViewController? {
        var root: UIViewController? = nil
        if let windowScene = UIApplication.shared.connectedScenes.first(where: { $0.activationState == .foregroundActive || $0.activationState == .foregroundInactive }) as? UIWindowScene,
           let keyWin = windowScene.windows.first(where: { $0.isKeyWindow }) ?? windowScene.windows.first {
            root = keyWin.rootViewController
        }
        if root == nil {
            root = presenter?.view.window?.rootViewController ?? presenter
        }
        var top = root
        while let next = top?.presentedViewController, !next.isBeingDismissed {
            top = next
        }
        return top
    }

    private func presentCameraNow(retry: Int) {
        guard !isPresentingCamera else { return }
        guard let top = topPresenter() else {
            emit(["ok": false, "cancelled": false, "message": "当前窗口未就绪，请稍后再试"])
            return
        }
        if top.presentedViewController is UIImagePickerController {
            isPresentingCamera = true
            return
        }
        let busy = (top.presentedViewController != nil) || top.isBeingPresented || (top.view.window == nil)
        if busy {
            if retry < 4 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
                    self?.presentCameraNow(retry: retry + 1)
                }
                return
            }
            emit(["ok": false, "cancelled": false, "message": "当前有其它页面正在展示，请关闭后再拍照"])
            return
        }
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.mediaTypes = ["public.image"]
        picker.cameraCaptureMode = .photo
        picker.allowsEditing = false
        picker.modalPresentationStyle = .fullScreen
        picker.delegate = self
        isPresentingCamera = true
        top.present(picker, animated: true, completion: nil)
    }

    private func emit(_ payload: [String: Any]) {
        var full = payload
        full["event"] = "photo"
        full["reqId"] = activeRequestId
        YBNativeEventEmitter.emit(webView: webView, functionName: "window.__ybNativeCameraEvent", payload: full)
    }

    func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
        let image = info[.originalImage] as? UIImage
        picker.dismiss(animated: true) { [weak self] in
            self?.isPresentingCamera = false
        }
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
        picker.dismiss(animated: true) { [weak self] in
            self?.isPresentingCamera = false
        }
        emit(["ok": false, "cancelled": true])
    }
}

// MARK: - 原生录音（yibeiAudio）——AAC m4a 录音并回调 base64 dataURL（防重入/防孤儿录音）

final class AudioBridge154: NSObject, WKScriptMessageHandler, AVAudioRecorderDelegate {
    weak var webView: WKWebView?
    private var recorder: AVAudioRecorder?
    private var recordStartAt: Date?
    private var cancelled = false
    private var lastDuration: TimeInterval = 0
    private var isStarting = false
    private var startToken: UUID? = nil
    private var ignoredFileNames: Set<String> = []
    private var pendingStopURL: URL? = nil
    private var pendingStopToken: UUID? = nil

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
              AVAudioSession.InterruptionType(rawValue: typeRaw) == .began else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            if self.recorder != nil { self.finishRecording(userCancelled: true) }
            else if self.isStarting {
                self.startToken = nil
                self.isStarting = false
            }
        }
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "yibeiAudio", let body = message.body as? [String: Any] else { return }
        let action = body["action"] as? String ?? ""
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            switch action {
            case "start":
                self.startRecording()
            case "stop":
                self.finishRecording(userCancelled: false)
            case "cancel":
                self.finishRecording(userCancelled: true)
            default:
                break
            }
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
        // 仅清理 1 小时前的历史遗留临时录音，绝不误删当前正在录制的文件
        let cutoff = Date().addingTimeInterval(-3600)
        if let files = try? FileManager.default.contentsOfDirectory(at: base, includingPropertiesForKeys: [.contentModificationDateKey]) {
            for f in files {
                if let vals = try? f.resourceValues(forKeys: [.contentModificationDateKey]),
                   let mtime = vals.contentModificationDate, mtime < cutoff {
                    try? FileManager.default.removeItem(at: f)
                }
            }
        }
        return base
    }

    private func startRecording() {
        guard recorder == nil, !isStarting else { return }
        isStarting = true
        let token = UUID()
        startToken = token
        let session = AVAudioSession.sharedInstance()
        switch session.recordPermission {
        case .granted:
            beginRecordAfterPermission(session: session, granted: true, token: token)
        case .denied:
            isStarting = false
            startToken = nil
            emitAudio(["event": "recordStart", "ok": false, "denied": true, "message": "麦克风权限未开启，请在系统设置中允许医背使用麦克风"])
        default:
            session.requestRecordPermission { [weak self] granted in
                DispatchQueue.main.async {
                    guard let self = self else { return }
                    guard self.startToken == token else { return } // 权限弹窗期间被取消则作废
                    self.beginRecordAfterPermission(session: session, granted: granted, token: token)
                }
            }
        }
    }

    private func beginRecordAfterPermission(session: AVAudioSession, granted: Bool, token: UUID) {
        isStarting = false
        startToken = nil
        guard granted else {
            emitAudio(["event": "recordStart", "ok": false, "denied": true, "message": "麦克风权限未开启，请在系统设置中允许医背使用麦克风"])
            return
        }
        guard recorder == nil else { return }
        do {
            try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker])
            try session.setActive(true, options: [])
            let url = audioDir().appendingPathComponent("rec-\(UUID().uuidString.prefix(8)).m4a")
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
                rec.stop()
                try? FileManager.default.removeItem(at: url)
                try? session.setActive(false, options: [.notifyOthersOnDeactivation])
                emitAudio(["event": "recordStart", "ok": false, "message": "无法启动录音，请重试"])
                return
            }
            self.recorder = rec
            self.cancelled = false
            self.recordStartAt = Date()
            self.lastDuration = 0
            emitAudio(["event": "recordStart", "ok": true])
        } catch {
            try? session.setActive(false, options: [.notifyOthersOnDeactivation])
            emitAudio(["event": "recordStart", "ok": false, "message": "录音初始化失败：" + error.localizedDescription])
        }
    }

    private func finishRecording(userCancelled: Bool) {
        guard let rec = recorder else {
            if isStarting {
                startToken = nil
                isStarting = false
                if userCancelled { emitAudio(["event": "recordStop", "ok": false, "cancelled": true]) }
            }
            return
        }
        lastDuration = rec.currentTime
        if let start = recordStartAt {
            lastDuration = max(lastDuration, Date().timeIntervalSince(start))
        }
        cancelled = userCancelled
        recorder = nil
        let url = rec.url
        let fileName = url.lastPathComponent
        if userCancelled {
            ignoredFileNames.insert(fileName)
            pendingStopToken = nil
            pendingStopURL = nil
            rec.stop()
            try? FileManager.default.removeItem(at: url)
            try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
            emitAudio(["event": "recordStop", "ok": false, "cancelled": true])
        } else {
            pendingStopURL = url
            let token = UUID()
            pendingStopToken = token
            rec.stop()
            // 兜底：若 0.9 秒内系统未回调 didFinish，主动读取已落盘文件并回调，绝不让前端卡在「正在保存」
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in
                guard let self = self, self.pendingStopToken == token, self.pendingStopURL == url else { return }
                self.pendingStopToken = nil
                self.pendingStopURL = nil
                self.completeRecordingFile(url: url, flag: true)
            }
        }
    }

    private func completeRecordingFile(url: URL, flag: Bool) {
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

    func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) {
        let url = recorder.url
        let name = url.lastPathComponent
        if ignoredFileNames.contains(name) {
            ignoredFileNames.remove(name)
            return
        }
        let isPending = (pendingStopURL == url)
        pendingStopToken = nil
        pendingStopURL = nil
        if isPending {
            completeRecordingFile(url: url, flag: flag)
            return
        }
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
        recorder.stop()
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
        if self.recorder === recorder { self.recorder = nil }
        emitAudio(["event": "recordStop", "ok": false, "message": error?.localizedDescription ?? "录音编码失败"])
    }
}

// MARK: - 语音识别（yibeiSpeech）——实时听写转文字 + 语音文件转文字（防任务裂变/超时兜底）

final class SpeechBridge154: NSObject, WKScriptMessageHandler {
    weak var webView: WKWebView?
    private var audioEngine: AVAudioEngine?
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var isListening = false
    private var startingLive = false
    private var sessionGeneration = 0
    private var currentTaskId = 0
    private var liveStartToken: UUID? = nil
    private var errorCycleCount = 0
    private var lastErrorAt: Date = .distantPast

    private struct FileTaskEntry {
        var token: UUID
        var task: SFSpeechRecognitionTask?
        var timer: DispatchWorkItem?
        var tempURL: URL
    }
    private var fileTasks: [String: FileTaskEntry] = [:]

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
            DispatchQueue.main.async { [weak self] in
                self?.transcribeDataUrl(dataUrl, mediaId: mediaId)
            }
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

    /// 仅请求语音识别权限（语音文件转写不需要麦克风权限）
    private func withSpeechOnlyPermission(_ completion: @escaping (Bool, String?, Bool) -> Void) {
        let finishOnMain: (Bool, String?, Bool) -> Void = { ok, msg, denied in
            DispatchQueue.main.async { completion(ok, msg, denied) }
        }
        let status = SFSpeechRecognizer.authorizationStatus()
        if status == .authorized {
            finishOnMain(true, nil, false)
            return
        }
        if status == .denied || status == .restricted {
            finishOnMain(false, "语音识别权限未开启，请在 iPhone「设置 → 医背」中允许语音识别", true)
            return
        }
        SFSpeechRecognizer.requestAuthorization { newStatus in
            if newStatus == .authorized {
                finishOnMain(true, nil, false)
            } else {
                finishOnMain(false, "语音识别权限未开启，请在 iPhone「设置 → 医背」中允许语音识别", true)
            }
        }
    }

    /// 实时听写需要：语音识别权限 + 麦克风权限
    private func withLivePermissions(_ completion: @escaping (Bool, String?, Bool) -> Void) {
        withSpeechOnlyPermission { [weak self] ok, message, denied in
            guard let self = self else { return }
            guard ok else { completion(false, message, denied); return }
            let session = AVAudioSession.sharedInstance()
            switch session.recordPermission {
            case .granted:
                completion(true, nil, false)
            case .denied:
                completion(false, "麦克风权限未开启，请在 iPhone「设置 → 医背」中允许麦克风权限", true)
            default:
                session.requestRecordPermission { granted in
                    DispatchQueue.main.async {
                        if granted {
                            completion(true, nil, false)
                        } else {
                            completion(false, "麦克风权限未开启，请在 iPhone「设置 → 医背」中允许麦克风权限", true)
                        }
                    }
                }
            }
        }
    }

    // MARK: 实时听写

    private func startLive() {
        guard !isListening, !startingLive else { return }
        startingLive = true
        let token = UUID()
        liveStartToken = token
        withLivePermissions { [weak self] ok, message, denied in
            guard let self = self else { return }
            // 权限等待期间若收到 stopLive 或重复请求，令牌不匹配直接丢弃本次回调
            guard self.startingLive, self.liveStartToken == token, !self.isListening else { return }
            self.startingLive = false
            self.liveStartToken = nil
            guard ok, let recognizer = self.makeRecognizer() else {
                self.emitSpeech(["event": "dictationStart", "ok": false, "denied": denied, "message": message ?? "当前设备不支持中文语音识别"])
                return
            }
            // 清理所有残留引擎与任务后再建全新实例
            self.stopEngineResources()
            self.isListening = true
            self.sessionGeneration += 1
            self.errorCycleCount = 0
            let gen = self.sessionGeneration
            do {
                let session = AVAudioSession.sharedInstance()
                try session.setCategory(.record, mode: .measurement, options: [.duckOthers])
                try session.setActive(true, options: .notifyOthersOnDeactivation)

                let engine = AVAudioEngine()
                let inputNode = engine.inputNode
                let format = inputNode.outputFormat(forBus: 0)
                guard format.sampleRate > 0 && format.channelCount > 0 else {
                    self.stopLive(emitStopEvent: false)
                    self.emitSpeech(["event": "dictationStart", "ok": false, "message": "当前设备麦克风输入不可用"])
                    return
                }

                let req = SFSpeechAudioBufferRecognitionRequest()
                req.shouldReportPartialResults = true
                self.recognitionRequest = req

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

    /// 开启一轮识别任务；myTaskId 严格匹配当前 currentTaskId，任何被取消任务的迟到回调一律丢弃，杜绝任务裂变。
    private func startTaskCycle(recognizer: SFSpeechRecognizer, gen: Int) {
        guard isListening, gen == sessionGeneration, let req = recognitionRequest else { return }
        currentTaskId += 1
        let myTaskId = currentTaskId
        let task = recognizer.recognitionTask(with: req) { [weak self] result, error in
            DispatchQueue.main.async {
                guard let self = self,
                      myTaskId == self.currentTaskId,
                      self.isListening,
                      gen == self.sessionGeneration else { return }
                if let result = result {
                    let text = result.bestTranscription.formattedString
                    let isFinal = result.isFinal
                    if !text.isEmpty { self.errorCycleCount = 0 }
                    self.emitSpeech(["event": "partial", "text": text, "final": isFinal, "isFinal": isFinal])
                    if isFinal {
                        self.rotateRecognitionCycle(recognizer: recognizer, gen: gen)
                        return
                    }
                }
                if let error = error {
                    self.rotateRecognitionCycle(recognizer: recognizer, gen: gen, afterError: error)
                }
            }
        }
        self.recognitionTask = task
    }

    private func cancelCurrentTaskOnly() {
        currentTaskId += 1
        let oldTask = recognitionTask
        recognitionTask = nil
        oldTask?.cancel()
    }

    private func rotateRecognitionCycle(recognizer: SFSpeechRecognizer, gen: Int, afterError: Error? = nil) {
        guard isListening, gen == sessionGeneration else { return }
        // 立即作废旧任务，防止延迟轮换期间旧任务的取消回调再触发新一轮 rotate
        cancelCurrentTaskOnly()

        var delay: TimeInterval = 0
        if let err = afterError as NSError? {
            let now = Date()
            if now.timeIntervalSince(lastErrorAt) < 2.0 {
                errorCycleCount += 1
            } else {
                errorCycleCount = 0
            }
            lastErrorAt = now
            if errorCycleCount >= 4 {
                stopLive(emitStopEvent: false)
                emitSpeech(["event": "dictationStop", "ok": false, "message": "语音识别暂时中断：" + err.localizedDescription + "（可检查网络后重试）"])
                return
            }
            delay = 0.25
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self = self, self.isListening, gen == self.sessionGeneration else { return }
            self.newCycleRequest(recognizer: recognizer, gen: gen)
        }
    }

    private func newCycleRequest(recognizer: SFSpeechRecognizer, gen: Int) {
        guard isListening, gen == sessionGeneration else { return }
        cancelCurrentTaskOnly()
        let newReq = SFSpeechAudioBufferRecognitionRequest()
        newReq.shouldReportPartialResults = true
        recognitionRequest = newReq
        startTaskCycle(recognizer: recognizer, gen: gen)
    }

    private func stopLive(emitStopEvent: Bool) {
        startingLive = false
        liveStartToken = nil
        isListening = false
        sessionGeneration += 1
        currentTaskId += 1
        stopEngineResources()
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
        if emitStopEvent {
            emitSpeech(["event": "dictationStop", "ok": true])
        }
    }

    private func stopEngineResources() {
        isListening = false
        currentTaskId += 1
        if let engine = audioEngine {
            audioEngine = nil
            // 必须先 stop 再 removeTap，避免运行中移除 tap 触发引擎异常
            engine.stop()
            engine.inputNode.removeTap(onBus: 0)
        }
        recognitionRequest?.endAudio()
        recognitionRequest = nil
        let oldTask = recognitionTask
        recognitionTask = nil
        oldTask?.cancel()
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

        withSpeechOnlyPermission { [weak self] ok, message, denied in
            guard let self = self else { return }
            guard ok, let recognizer = self.makeRecognizer() else {
                try? FileManager.default.removeItem(at: tempURL)
                self.emitSpeech(["event": "transcribe", "ok": false, "mediaId": mediaId, "denied": denied, "message": message ?? "当前设备不支持语音识别"])
                return
            }
            self.beginFileTask(recognizer: recognizer, tempURL: tempURL, mediaId: mediaId, useOnDevice: false)
        }
    }

    private func cleanupFileTask(mediaId: String, token: UUID? = nil, deleteFile: Bool) {
        guard let entry = fileTasks[mediaId] else { return }
        if let token = token, entry.token != token { return }
        entry.timer?.cancel()
        entry.task?.cancel()
        fileTasks.removeValue(forKey: mediaId)
        if deleteFile {
            try? FileManager.default.removeItem(at: entry.tempURL)
        }
    }

    private func beginFileTask(recognizer: SFSpeechRecognizer, tempURL: URL, mediaId: String, useOnDevice: Bool) {
        // 先清理同 mediaId 的旧任务（保留临时文件供本次继续使用）
        cleanupFileTask(mediaId: mediaId, token: nil, deleteFile: false)

        let tid = UUID()
        // 关键修复：在创建 recognitionTask 之前先把占位 entry 写入字典，避免极快回调因查不到字典项被丢弃
        fileTasks[mediaId] = FileTaskEntry(token: tid, task: nil, timer: nil, tempURL: tempURL)

        let req = SFSpeechURLRecognitionRequest(url: tempURL)
        req.shouldReportPartialResults = false
        req.requiresOnDeviceRecognition = (useOnDevice && recognizer.supportsOnDeviceRecognition)

        let task = recognizer.recognitionTask(with: req) { [weak self] result, error in
            DispatchQueue.main.async {
                guard let self = self,
                      let cur = self.fileTasks[mediaId],
                      cur.token == tid else { return }
                if let result = result, result.isFinal {
                    let text = result.bestTranscription.formattedString
                    self.cleanupFileTask(mediaId: mediaId, token: tid, deleteFile: true)
                    self.emitSpeech(["event": "transcribe", "ok": !text.isEmpty, "mediaId": mediaId, "text": text,
                                     "message": text.isEmpty ? "这条语音未识别出清晰文字" : ""])
                    return
                }
                if let error = error {
                    let partialText = result?.bestTranscription.formattedString ?? ""
                    if !partialText.isEmpty {
                        self.cleanupFileTask(mediaId: mediaId, token: tid, deleteFile: true)
                        self.emitSpeech(["event": "transcribe", "ok": true, "mediaId": mediaId, "text": partialText])
                        return
                    }
                    // 在线识别失败时，若设备支持端侧离线识别且本次未尝试离线，自动以离线模式重试一次
                    if !useOnDevice && recognizer.supportsOnDeviceRecognition {
                        self.beginFileTask(recognizer: recognizer, tempURL: tempURL, mediaId: mediaId, useOnDevice: true)
                        return
                    }
                    self.cleanupFileTask(mediaId: mediaId, token: tid, deleteFile: true)
                    self.emitSpeech(["event": "transcribe", "ok": false, "mediaId": mediaId, "text": "",
                                     "message": "未识别到清晰语音：" + error.localizedDescription])
                }
            }
        }

        if var cur = fileTasks[mediaId], cur.token == tid {
            cur.task = task
            let timeout = DispatchWorkItem { [weak self] in
                guard let self = self, let entry = self.fileTasks[mediaId], entry.token == tid else { return }
                self.cleanupFileTask(mediaId: mediaId, token: tid, deleteFile: true)
                self.emitSpeech(["event": "transcribe", "ok": false, "mediaId": mediaId, "message": "语音识别超时，请检查网络后重试"])
            }
            cur.timer = timeout
            fileTasks[mediaId] = cur
            DispatchQueue.main.asyncAfter(deadline: .now() + 24, execute: timeout)
        }
    }
}
