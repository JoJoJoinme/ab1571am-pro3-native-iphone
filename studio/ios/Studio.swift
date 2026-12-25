import SwiftUI
import UIKit
@preconcurrency import WebKit

final class LicenseEndpoint: NSObject, URLSessionTaskDelegate, Sendable {
    static let shared = LicenseEndpoint()
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
    func request(_ payload: [String:String]) async throws -> Data {
        var request = URLRequest(url: URL(string: "https://www.helious.xyz/pro3/api/cdk")!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(payload)
        request.timeoutInterval = 15
        let session = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, [200,403,409].contains(http.statusCode),
              data.count < 2048 else { throw URLError(.badServerResponse) }
        return data
    }
}

#if !EARBUDBUILD
@main
struct HeliousStudioApp: App {
    var body: some Scene {
        WindowGroup { Container().preferredColorScheme(.dark) }
    }
}
#endif
struct Container: UIViewControllerRepresentable {
    var openUpdater: (() -> Void)? = nil
    func makeUIViewController(context:Context)->StudioView {
        let controller = StudioView()
        controller.openUpdater = openUpdater
        return controller
    }
    static func dismantleUIViewController(_ controller: StudioView, coordinator: ()) {
        let scripts = controller.page?.configuration.userContentController
        scripts?.removeScriptMessageHandler(forName: "studioBLE", contentWorld: .page)
        scripts?.removeScriptMessageHandler(forName: "studioLock", contentWorld: .page)
        controller.radio.stop()
    }
    func updateUIViewController(_ controller:StudioView,context:Context) {}
}

@MainActor final class StudioView:UIViewController, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandlerWithReply {
    var page: WKWebView!
    let radio = StudioRadio()
    var site: LocalSite?
    var origin: URL?
    var locked = false
    var openUpdater: (() -> Void)?
    @objc private func switchToUpdater() {
        guard !locked, radio.idle else {
            let alert = UIAlertController(title: "请先断开 Studio 连接", message: "请等待当前操作结束，在 Studio 内断开耳机，再进入 Pro 3 原生升级。", preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "好", style: .default))
            present(alert, animated: true)
            return
        }
        openUpdater?()
    }
    private let launch = UILabel()
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor=UIColor(white:0.08,alpha:1)
        let configuration = WKWebViewConfiguration()
        configuration.allowsInlineMediaPlayback=true
        let js=configuration.userContentController
        guard let path=Bundle.main.url(forResource:"Bridge",withExtension:"js"),
              let source=try? String(contentsOf:path,encoding:.utf8),
              let web=Bundle.main.resourceURL?.appendingPathComponent("Site") else{fatalError("Missing app resources")}
        js.addScriptMessageHandler(self,contentWorld:.page,name:"studioBLE")
        js.addScriptMessageHandler(self,contentWorld:.page,name:"studioLock")
        js.addUserScript(WKUserScript(source:source,injectionTime:.atDocumentStart,forMainFrameOnly:true))
        page=WKWebView(frame:.zero,configuration:configuration)
        page.navigationDelegate=self
        page.uiDelegate=self
        page.isOpaque=false
        page.backgroundColor=view.backgroundColor
        page.scrollView.contentInsetAdjustmentBehavior = .never
        page.allowsBackForwardNavigationGestures=false
        page.translatesAutoresizingMaskIntoConstraints=false
        view.addSubview(page)
        launch.text="Helious · AirReps Studio"
        launch.textColor = .white
        launch.numberOfLines=0
        launch.textAlignment = .center
        launch.translatesAutoresizingMaskIntoConstraints=false
        view.addSubview(launch)
        let safe=view.safeAreaLayoutGuide
        var top = safe.topAnchor
        if openUpdater != nil {
            let update = UIButton(type: .system)
            update.setTitle("Pro 3 弹窗版 R1 · 原生升级", for: .normal)
            update.setImage(UIImage(systemName: "arrow.down.circle"), for: .normal)
            update.accessibilityIdentifier = "native-pro3-update"
            update.backgroundColor = .secondarySystemBackground
            update.translatesAutoresizingMaskIntoConstraints = false
            update.addTarget(self, action: #selector(switchToUpdater), for: .touchUpInside)
            view.addSubview(update)
            NSLayoutConstraint.activate([
                update.topAnchor.constraint(equalTo: safe.topAnchor),
                update.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
                update.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
                update.heightAnchor.constraint(equalToConstant: 46)
            ])
            top = update.bottomAnchor
        }
        NSLayoutConstraint.activate([
            page.leadingAnchor.constraint(equalTo:safe.leadingAnchor),page.trailingAnchor.constraint(equalTo:safe.trailingAnchor),
            page.topAnchor.constraint(equalTo:top),page.bottomAnchor.constraint(equalTo:safe.bottomAnchor),
            launch.centerYAnchor.constraint(equalTo:safe.centerYAnchor),launch.centerXAnchor.constraint(equalTo:safe.centerXAnchor),
            launch.widthAnchor.constraint(lessThanOrEqualTo:safe.widthAnchor,constant:-40)
        ])
        radio.presenter=self
        radio.notify={ [weak self] token,key,payload in
            guard let self, self.owns(self.page.url) else{return}
            self.page.callAsyncJavaScript("window.heliousNotify(token,key,payload);",arguments:["token":token,"key":key,"payload":payload],in:nil,in:.page,completionHandler:nil)
        }
        let server=LocalSite(root:web)
        site=server
        do {
            try server.start { [weak self] base in
                guard let self, let base else{self?.fail("无法打开应用资源");return}
                self.origin=base
                var url=base
                #if DEBUG
                if ProcessInfo.processInfo.arguments.contains("--smoke-demo"){url=URL(string:base.absoluteString+"?demo=tb")!}
                #endif
                self.page.load(URLRequest(url:url))
            }
        }catch{fail("无法启动本机服务")}
    }
    func fail(_ reason:String){launch.text=reason;launch.isHidden=false}
    func owns(_ url:URL?)->Bool{
        guard let url,let origin else{return false}
        return url.scheme=="http" && url.host=="127.0.0.1" && url.port==origin.port && url.path==origin.path
    }
    func userContentController(_ controller: WKUserContentController, didReceive message:WKScriptMessage,replyHandler:@escaping (Any?,String?)->Void){
        guard message.frameInfo.isMainFrame, owns(message.frameInfo.request.url), owns(page.url) else {
            replyHandler(nil,"Untrusted page");return
        }
        if message.name=="studioLock",let on=message.body as? Bool {
            locked=on
            UIApplication.shared.isIdleTimerDisabled=on
            replyHandler(true,nil);return
        }
        guard message.name=="studioBLE",let body=message.body as? [String:Any] else {
            replyHandler(nil,"Invalid message");return
        }
        if body["op"] as? String == "ping" {replyHandler("native",nil);return}
        if body["op"] as? String == "cdk" {
            guard let payload = body["payload"] as? [String:String],
                  let action = payload["action"], ["reserve","confirm"].contains(action)
            else { replyHandler(nil,"Invalid license action"); return }
            Task { @MainActor in
                do {
                    let data = try await LicenseEndpoint.shared.request(payload)
                    let result = try JSONSerialization.jsonObject(with: data)
                    replyHandler(result, nil)
                } catch { replyHandler(nil, "Authorization unavailable") }
            }
            return
        }
        if body["op"] as? String == "share" {
            guard !locked,let name=body["name"] as? String,
                  name.range(of:#"^[^/\\]{1,144}\.(json|txt|png|bin|csv|wav)$"#,options:.regularExpression) != nil,
                  let text=body["bytes"] as? String,text.count<29_000_000,let bytes=Data(base64Encoded:text)
            else{replyHandler(nil,"Invalid file");return}
            let folder=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let file=folder.appendingPathComponent(name)
            do {
                try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
                try bytes.write(to:file,options:[.atomic,.completeFileProtection])
                let share=UIActivityViewController(activityItems:[file],applicationActivities:nil)
                share.popoverPresentationController?.sourceView=view
                share.popoverPresentationController?.sourceRect=CGRect(x:view.bounds.midX,y:view.bounds.midY,width:1,height:1)
                share.completionWithItemsHandler={_,_,_,_ in try? FileManager.default.removeItem(at:folder)}
                present(share,animated:true)
                replyHandler(true,nil)
            }catch{replyHandler(nil,"Unable to export")}
            return
        }
        radio.receive(body,reply:replyHandler)
    }
    func webView(_ webView:WKWebView,decidePolicyFor navigationAction:WKNavigationAction,decisionHandler:@escaping (WKNavigationActionPolicy)->Void){
        let url=navigationAction.request.url
        if owns(url) && navigationAction.targetFrame?.isMainFrame == true && !locked {
            decisionHandler(.allow);return
        }
        decisionHandler(.cancel)
        if !locked, let url,url.scheme=="https",let host=url.host,
           ["github.com","www.helious.xyz","studio.airpodsreplicas.com","apps.apple.com"].contains(host),
           navigationAction.navigationType == .linkActivated || navigationAction.targetFrame==nil {
            UIApplication.shared.open(url)
        }
    }
    func webViewWebContentProcessDidTerminate(_ webView:WKWebView){
        radio.stop(); UIApplication.shared.isIdleTimerDisabled=false
        if locked {fail("连接已中断，请勿重复提交。请先复核耳机状态。")} else {webView.reload()}
    }
    func webView(_ webView:WKWebView,didFailProvisionalNavigation navigation:WKNavigation!,withError error:Error){
        if (error as NSError).code != NSURLErrorCancelled {fail("载入失败 · "+error.localizedDescription)}
    }
    func webView(_ webView:WKWebView,runJavaScriptAlertPanelWithMessage message:String,initiatedByFrame frame:WKFrameInfo,completionHandler:@escaping ()->Void){
        let a=UIAlertController(title:"Helious",message:message,preferredStyle:.alert)
        a.addAction(UIAlertAction(title:"好",style:.default){_ in completionHandler()})
        present(a,animated:true)
    }
    func webView(_ webView:WKWebView,runJavaScriptConfirmPanelWithMessage message:String,initiatedByFrame frame:WKFrameInfo,completionHandler:@escaping (Bool)->Void){
        let a=UIAlertController(title:"Helious",message:message,preferredStyle:.alert)
        a.addAction(UIAlertAction(title:"取消",style:.cancel){_ in completionHandler(false)})
        a.addAction(UIAlertAction(title:"确认",style:.default){_ in completionHandler(true)})
        present(a,animated:true)
    }
    func webView(_ webView:WKWebView,didFinish navigation:WKNavigation!) {
        launch.isHidden=true
        #if DEBUG
        guard ProcessInfo.processInfo.arguments.contains("--smoke-demo") else{return}
        let script = """
        const wait = ms=>new Promise(r=>setTimeout(r,ms));
        for(let i=0;i<100 && !document.querySelector('#tab-firmware');i++)await wait(200);
        const main=document.body.innerText;
        document.querySelector('#tab-firmware')?.click();
        await wait(1000);
        let text=document.body.innerText;
        const ping=await window.webkit.messageHandlers.studioBLE.postMessage({op:'ping'});
        const r=await fetch('./firmware/V310.1.865.10_popup_patched_fota.bin');
        const bytes=await r.arrayBuffer();
        const sum=Array.from(new Uint8Array(await crypto.subtle.digest('SHA-256',bytes)),b=>b.toString(16).padStart(2,'0')).join('');
        const table=await (await fetch('./official/index.json')).json();
        return JSON.stringify({native:window.heliousNative===true,noStore:!document.querySelector("#hel-contact"),secure:isSecureContext,bridge:ping,ble:typeof navigator.bluetooth?.requestDevice==='function',
        hardware:false,identity:main.includes("A3065"),project:text.includes("S865"),
        patch:text.includes("865.10.PATCH"),size:bytes.byteLength,sha256:sum,targets:table.length});
        """
        webView.callAsyncJavaScript(script,arguments:[:],in:nil,in:.page){result in
            let str:String
            switch result{
            case .success(let s):str=(s as? String) ?? "no result"
            case .failure(let error):str=error.localizedDescription
            }
            let path=FileManager.default.urls(for:.documentDirectory,in:.userDomainMask)[0].appendingPathComponent("smoke.json")
            try? str.write(to:path,atomically:true,encoding:.utf8)
        }
        #endif
    }
}
