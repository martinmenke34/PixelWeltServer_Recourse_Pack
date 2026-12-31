import SwiftUI
import WebKit
import CoreBluetooth
import UIKit

@main
struct RCB_EV10K_iOSApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}

struct ContentView: View {
    var body: some View {
        RCBWebView().ignoresSafeArea()
    }
}

struct RCBWebView: UIViewRepresentable {
    func makeUIView(context: Context) -> WKWebView {
        let controller = WKUserContentController()
        let configuration = WKWebViewConfiguration()
        configuration.userContentController = controller

        let webView = WKWebView(frame: .zero, configuration: configuration)
        let bridge = BLEBridge()
        controller.add(bridge, name: "rcbBLE")
        bridge.webView = webView

        let bridgeScript = WKUserScript(
            source: BLEBridge.javascript,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        )
        controller.addUserScript(bridgeScript)

        webView.scrollView.contentInsetAdjustmentBehavior = .never
        if #available(iOS 16.4, *) {
            webView.isInspectable = true
        }

        if let pageURL = Bundle.main.url(
            forResource: "index",
            withExtension: "html",
            subdirectory: "web"
        ) {
            webView.loadFileURL(pageURL, allowingReadAccessTo: pageURL.deletingLastPathComponent())
        } else {
            webView.loadHTMLString(
                "<html><body style='font-family:-apple-system;padding:24px'><h2>App-Dateien fehlen</h2><p>Die Web-Dateien wurden beim Build nicht in die App übernommen.</p></body></html>",
                baseURL: nil
            )
        }
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

/// Native CoreBluetooth adapter for the Web Bluetooth calls used by index.html.
/// The app scans only for the scooter's FD50 service and does not keep a scan running in the background.
final class BLEBridge: NSObject, WKScriptMessageHandler, CBCentralManagerDelegate, CBPeripheralDelegate {
    weak var webView: WKWebView?

    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    private var writeCharacteristic: CBCharacteristic?
    private var notifyCharacteristic: CBCharacteristic?

    private var pendingScanID: String?
    private var pendingConnectID: String?
    private var pendingNotifyID: String?
    private var scanTimeout: DispatchWorkItem?

    private let serviceUUID = CBUUID(string: "0000FD50-0000-1000-8000-00805F9B34FB")
    private let writeUUID = CBUUID(string: "00000001-0000-1001-8001-00805F9B07D0")
    private let notifyUUID = CBUUID(string: "00000002-0000-1001-8001-00805F9B07D0")

    static let javascript = #"""
    (() => {
      const callbacks = new Map();
      let sequence = 0;
      let currentDevice = null;
      let serviceObject = null;
      let writeObject = null;
      let notifyObject = null;

      function nativeCall(action, data = {}) {
        return new Promise((resolve, reject) => {
          const id = String(++sequence);
          callbacks.set(id, { resolve, reject });
          try {
            window.webkit.messageHandlers.rcbBLE.postMessage({ id, action, ...data });
          } catch (error) {
            callbacks.delete(id);
            reject(error);
          }
        });
      }

      window.__rcbReply = (id, success, value) => {
        const callback = callbacks.get(String(id));
        if (!callback) return;
        callbacks.delete(String(id));
        if (success) callback.resolve(value);
        else callback.reject(new Error(String(value || 'Bluetooth-Fehler')));
      };

      class RCBCharacteristic extends EventTarget {
        constructor(uuid) {
          super();
          this.uuid = uuid;
          this.value = null;
        }
        async startNotifications() {
          await nativeCall('notify');
          return this;
        }
        async writeValueWithoutResponse(value) {
          const view = ArrayBuffer.isView(value)
            ? new Uint8Array(value.buffer, value.byteOffset, value.byteLength)
            : new Uint8Array(value);
          return nativeCall('write', { bytes: Array.from(view) });
        }
        async writeValue(value) {
          return this.writeValueWithoutResponse(value);
        }
      }

      class RCBDevice extends EventTarget {
        constructor(name) {
          super();
          this.name = name;
          this.gatt = {
            connected: false,
            connect: async () => {
              await nativeCall('connect');
              this.gatt.connected = true;
              return serverObject;
            },
            disconnect: () => {
              nativeCall('disconnect').catch(() => {});
              this.gatt.connected = false;
              this.dispatchEvent(new Event('gattserverdisconnected'));
            }
          };
        }
      }

      const serverObject = {
        getPrimaryService: async () => serviceObject
      };
      serviceObject = {
        getCharacteristic: async (uuid) =>
          String(uuid).toLowerCase().includes('00000001') ? writeObject : notifyObject
      };
      writeObject = new RCBCharacteristic('00000001-0000-1001-8001-00805f9b07d0');
      notifyObject = new RCBCharacteristic('00000002-0000-1001-8001-00805f9b07d0');

      window.__rcbNotify = (bytes) => {
        const array = Uint8Array.from(bytes);
        notifyObject.value = new DataView(array.buffer);
        notifyObject.dispatchEvent(new Event('characteristicvaluechanged'));
      };
      window.__rcbDisconnected = () => {
        if (currentDevice) {
          currentDevice.gatt.connected = false;
          currentDevice.dispatchEvent(new Event('gattserverdisconnected'));
        }
      };

      Object.defineProperty(navigator, 'bluetooth', {
        configurable: true,
        value: {
          requestDevice: async () => {
            const deviceInfo = await nativeCall('scan');
            currentDevice = new RCBDevice(deviceInfo.name || 'RCB');
            return currentDevice;
          }
        }
      });
    })();
    """#

    override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: .main)
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame,
              let body = message.body as? [String: Any],
              let requestID = body["id"] as? String,
              let action = body["action"] as? String else {
            return
        }

        switch action {
        case "scan":
            guard central.state == .poweredOn else {
                reply(requestID, success: false, value: bluetoothStateMessage())
                return
            }
            pendingScanID = requestID
            scanTimeout?.cancel()
            let timeout = DispatchWorkItem { [weak self] in
                guard let self, self.pendingScanID == requestID else { return }
                self.pendingScanID = nil
                self.central.stopScan()
                self.reply(requestID, success: false, value: "Kein Gerät mit dem FD50-Dienst gefunden. Roller einschalten und erneut versuchen.")
            }
            scanTimeout = timeout
            DispatchQueue.main.asyncAfter(deadline: .now() + 15, execute: timeout)
            central.scanForPeripherals(withServices: [serviceUUID], options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])

        case "connect":
            guard let foundPeripheral = peripheral else {
                reply(requestID, success: false, value: "Kein Roller gefunden. Bitte erneut suchen.")
                return
            }
            pendingConnectID = requestID
            foundPeripheral.delegate = self
            central.stopScan()
            central.connect(foundPeripheral, options: nil)

        case "notify":
            guard let foundPeripheral = peripheral, let characteristic = notifyCharacteristic else {
                reply(requestID, success: false, value: "Notify-Kanal wurde nicht gefunden.")
                return
            }
            pendingNotifyID = requestID
            foundPeripheral.setNotifyValue(true, for: characteristic)

        case "write":
            guard let foundPeripheral = peripheral,
                  let characteristic = writeCharacteristic,
                  let numbers = body["bytes"] as? [NSNumber] else {
                reply(requestID, success: false, value: "Schreibkanal oder Daten fehlen.")
                return
            }
            guard characteristic.properties.contains(.writeWithoutResponse) else {
                reply(requestID, success: false, value: "Der FD50-Schreibkanal unterstützt Write Without Response nicht.")
                return
            }
            let data = Data(numbers.map { $0.uint8Value })
            foundPeripheral.writeValue(data, for: characteristic, type: .withoutResponse)
            reply(requestID, success: true, value: NSNull())

        case "disconnect":
            if let foundPeripheral = peripheral {
                central.cancelPeripheralConnection(foundPeripheral)
            }
            reply(requestID, success: true, value: NSNull())

        default:
            reply(requestID, success: false, value: "Unbekannte Bluetooth-Aktion.")
        }
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard central.state != .poweredOn, let requestID = pendingScanID else { return }
        pendingScanID = nil
        scanTimeout?.cancel()
        central.stopScan()
        reply(requestID, success: false, value: bluetoothStateMessage())
    }

    func centralManager(_ central: CBCentralManager, didDiscover foundPeripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard let requestID = pendingScanID else { return }
        pendingScanID = nil
        scanTimeout?.cancel()
        central.stopScan()
        peripheral = foundPeripheral
        let advertisedName = advertisementData[CBAdvertisementDataLocalNameKey] as? String
        reply(requestID, success: true, value: ["name": foundPeripheral.name ?? advertisedName ?? "RCB"])
    }

    func centralManager(_ central: CBCentralManager, didConnect connectedPeripheral: CBPeripheral) {
        connectedPeripheral.discoverServices([serviceUUID])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect failedPeripheral: CBPeripheral, error: Error?) {
        if let requestID = pendingConnectID {
            pendingConnectID = nil
            reply(requestID, success: false, value: error?.localizedDescription ?? "Bluetooth-Verbindung fehlgeschlagen.")
        }
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral disconnectedPeripheral: CBPeripheral, error: Error?) {
        if let requestID = pendingConnectID {
            pendingConnectID = nil
            reply(requestID, success: false, value: error?.localizedDescription ?? "Verbindung getrennt.")
        }
        writeCharacteristic = nil
        notifyCharacteristic = nil
        eval("window.__rcbDisconnected && window.__rcbDisconnected();")
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        if let error {
            failPendingConnect(error.localizedDescription)
            return
        }
        guard let service = peripheral.services?.first(where: { $0.uuid == serviceUUID }) else {
            failPendingConnect("FD50-Dienst wurde am Roller nicht gefunden.")
            return
        }
        peripheral.discoverCharacteristics([writeUUID, notifyUUID], for: service)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        if let error {
            failPendingConnect(error.localizedDescription)
            return
        }
        for characteristic in service.characteristics ?? [] {
            if characteristic.uuid == writeUUID { writeCharacteristic = characteristic }
            if characteristic.uuid == notifyUUID { notifyCharacteristic = characteristic }
        }
        guard writeCharacteristic != nil, notifyCharacteristic != nil else {
            failPendingConnect("Die benötigten FD50-Merkmale wurden nicht vollständig gefunden.")
            return
        }
        if let requestID = pendingConnectID {
            pendingConnectID = nil
            reply(requestID, success: true, value: NSNull())
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard let requestID = pendingNotifyID else { return }
        pendingNotifyID = nil
        if let error {
            reply(requestID, success: false, value: error.localizedDescription)
        } else {
            reply(requestID, success: true, value: NSNull())
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard error == nil, characteristic.uuid == notifyUUID, let data = characteristic.value else { return }
        let byteList = data.map { String($0) }.joined(separator: ",")
        eval("window.__rcbNotify && window.__rcbNotify([\(byteList)]);")
    }

    private func failPendingConnect(_ message: String) {
        if let requestID = pendingConnectID {
            pendingConnectID = nil
            reply(requestID, success: false, value: message)
        }
    }

    private func bluetoothStateMessage() -> String {
        switch central.state {
        case .poweredOff: return "Bluetooth ist ausgeschaltet. Bitte in den iPhone-Einstellungen einschalten."
        case .unauthorized: return "Bluetooth-Zugriff ist für diese App nicht erlaubt. Bitte iPhone-Einstellungen prüfen."
        case .unsupported: return "Dieses iPhone unterstützt Bluetooth LE nicht."
        case .resetting, .unknown: return "Bluetooth wird gerade gestartet. Bitte kurz warten und erneut versuchen."
        case .poweredOn: return "Bluetooth ist bereit."
        @unknown default: return "Bluetooth-Status ist unbekannt."
        }
    }

    private func reply(_ id: String, success: Bool, value: Any) {
        let javascript = "window.__rcbReply && window.__rcbReply('\(id)', \(success ? "true" : "false"), \(json(value)));"
        eval(javascript)
    }

    private func json(_ value: Any) -> String {
        let safeValue = value is NSNull ? NSNull() : value
        guard let data = try? JSONSerialization.data(withJSONObject: safeValue, options: [.fragmentsAllowed]),
              let string = String(data: data, encoding: .utf8) else {
            return "null"
        }
        return string
    }

    private func eval(_ javascript: String) {
        DispatchQueue.main.async { [weak self] in
            self?.webView?.evaluateJavaScript(javascript, completionHandler: nil)
        }
    }
}
