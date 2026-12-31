import SwiftUI
import WebKit
import CoreBluetooth

@main
struct RCB_EV10K_iOSApp: App {
    var body: some Scene { WindowGroup { ContentView() } }
}

struct ContentView: View {
    var body: some View { RCBWebView().ignoresSafeArea() }
}

struct RCBWebView: UIViewRepresentable {
    func makeUIView(context: Context) -> WKWebView {
        let controller = WKUserContentController()
        let config = WKWebViewConfiguration(); config.userContentController = controller
        let web = WKWebView(frame: .zero, configuration: config)
        let bridge = BLEBridge()
        controller.add(bridge, name: "rcbBLE")
        bridge.webViewController = controller
        bridge.webView = web
        let script = WKUserScript(source: BLEBridge.javascript, injectionTime: .atDocumentStart, forMainFrameOnly: true)
        controller.addUserScript(script)
        web.scrollView.contentInsetAdjustmentBehavior = .never
        web.isInspectable = true
        if let url = Bundle.main.url(forResource: "index", withExtension: "html", subdirectory: "web") {
            web.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        } else { web.loadHTMLString("<h2>App-Dateien fehlen</h2>", baseURL: nil) }
        return web
    }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

final class BLEBridge: NSObject, WKScriptMessageHandler, CBCentralManagerDelegate, CBPeripheralDelegate {
    weak var webViewController: WKUserContentController?
    weak var webView: WKWebView?
    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    private var writeChar: CBCharacteristic?
    private var notifyChar: CBCharacteristic?
    private var pendingScan: String?
    private var pendingConnect: String?
    private var pendingService: String?
    private var pendingWrite: [String: String] = [:]
    private let serviceUUID = CBUUID(string: "FD50")
    private let writeUUID = CBUUID(string: "00000001-0000-1001-8001-00805F9B07D0")
    private let notifyUUID = CBUUID(string: "00000002-0000-1001-8001-00805F9B07D0")

    static let javascript = #"
    (() => {
      const callbacks = new Map(); let seq=0, deviceObj=null, serverObj=null, serviceObj=null, writeObj=null, notifyObj=null;
      function call(action, data={}) { return new Promise((resolve,reject)=>{ const id=String(++seq); callbacks.set(id,{resolve,reject}); window.webkit.messageHandlers.rcbBLE.postMessage({id,action,...data}); }); }
      window.__rcbReply = (id, ok, value) => { const c=callbacks.get(String(id)); if(!c)return; callbacks.delete(String(id)); ok?c.resolve(value):c.reject(new Error(value||'Bluetooth-Fehler')); };
      class Char extends EventTarget { constructor(uuid){super();this.uuid=uuid;this.value=null;} async startNotifications(){await call('notify');return this;} async writeValueWithoutResponse(v){return call('write',{bytes:Array.from(new Uint8Array(v.buffer||v,v.byteOffset||0,v.byteLength))});} async writeValue(v){return this.writeValueWithoutResponse(v);} }
      class Device extends EventTarget { constructor(name){super();this.name=name;this.gatt={connected:false,connect:async()=>{await call('connect');this.gatt.connected=true;return serverObj;},disconnect:()=>{call('disconnect');this.gatt.connected=false;this.dispatchEvent(new Event('gattserverdisconnected'));}};} }
      serverObj={getPrimaryService:async()=>serviceObj}; serviceObj={getCharacteristic:async uuid=>uuid.toLowerCase().includes('00000001')?writeObj:notifyObj};
      writeObj=new Char('00000001-0000-1001-8001-00805f9b07d0'); notifyObj=new Char('00000002-0000-1001-8001-00805f9b07d0');
      window.__rcbNotify = bytes => { const arr=Uint8Array.from(bytes); notifyObj.value=new DataView(arr.buffer); notifyObj.dispatchEvent(new Event('characteristicvaluechanged')); };
      Object.defineProperty(navigator,'bluetooth',{value:{requestDevice:async()=>{const d=await call('scan');deviceObj=new Device(d.name||'RCB');return deviceObj;}}});
    })();
    "#

    override init() { super.init(); central = CBCentralManager(delegate: self, queue: .main) }
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let d = message.body as? [String: Any], let id = d["id"] as? String, let action = d["action"] as? String else { return }
        switch action {
        case "scan":
            guard central.state == .poweredOn else { reply(id, false, "Bluetooth ist nicht eingeschaltet oder noch nicht bereit."); return }
            pendingScan = id; central.scanForPeripherals(withServices: [serviceUUID], options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        case "connect":
            guard let p = peripheral else { reply(id,false,"Kein Roller gefunden."); return }; pendingConnect=id; p.delegate=self; central.stopScan(); central.connect(p)
        case "notify":
            guard let p=peripheral, let c=notifyChar else { reply(id,false,"Notify-Kanal fehlt."); return }; pendingService=id; p.setNotifyValue(true, for:c)
        case "write":
            guard let p=peripheral, let c=writeChar, let bytes=d["bytes"] as? [NSNumber] else { reply(id,false,"Schreibkanal fehlt."); return }
            p.writeValue(Data(bytes.map{$0.uint8Value}), for:c, type:.withoutResponse); reply(id,true,NSNull())
        case "disconnect": if let p=peripheral { central.cancelPeripheralConnection(p) }; reply(id,true,NSNull())
        default: reply(id,false,"Unbekannte Aktion")
        }
    }
    func centralManagerDidUpdateState(_ central: CBCentralManager) {}
    func centralManager(_ central: CBCentralManager, didDiscover p: CBPeripheral, advertisementData: [String : Any], rssi RSSI: NSNumber) {
        peripheral=p; central.stopScan(); if let id=pendingScan { pendingScan=nil; reply(id,true,["name":p.name ?? "RCB"] ) }
    }
    func centralManager(_ central: CBCentralManager, didConnect p: CBPeripheral) { p.discoverServices([serviceUUID]) }
    func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) { guard error == nil, let s=p.services?.first(where:{$0.uuid==serviceUUID}) else { return }; p.discoverCharacteristics([writeUUID,notifyUUID], for:s) }
    func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) { guard error == nil else{return}; for c in service.characteristics ?? [] { if c.uuid==writeUUID {writeChar=c}; if c.uuid==notifyUUID {notifyChar=c} }; if let id=pendingConnect { pendingConnect=nil; reply(id,true,NSNull()) } }
    func peripheral(_ p: CBPeripheral, didUpdateNotificationStateFor c: CBCharacteristic, error: Error?) { if let id=pendingService { pendingService=nil; reply(id,error == nil,error == nil ? NSNull() : error!.localizedDescription as Any) } }
    func peripheral(_ p: CBPeripheral, didUpdateValueFor c: CBCharacteristic, error: Error?) { guard error == nil, let data=c.value else{return}; eval("window.__rcbNotify && window.__rcbNotify([\(data.map{String($0)}.joined(separator:","))]);") }
    private func reply(_ id:String,_ ok:Bool,_ value:Any) { let js="window.__rcbReply && window.__rcbReply('\(id)', \(ok ? "true":"false"), \(json(value)));"; eval(js) }
    private func json(_ value:Any)->String { if let data=try? JSONSerialization.data(withJSONObject:value is NSNull ? NSNull() : value, options:[.fragmentsAllowed]), let s=String(data:data,encoding:.utf8){return s}; return "null" }
    private func eval(_ js:String) { DispatchQueue.main.async { self.webView?.evaluateJavaScript(js, completionHandler:nil) } }
}
