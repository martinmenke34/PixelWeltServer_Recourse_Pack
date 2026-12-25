# RCB Control – Tuya BLE frame diagnostics

This project adds a read-only Tuya BLE v4 first-fragment framing summary to the existing CoreBluetooth diagnostic app. It does NOT send pairing, unlock, speed, or motor-control commands.

For the observed notification `00 31 40 05 ...`, the likely framing is:
- `00`: first fragment number
- `31`: total encrypted frame length (varint; 49)
- `40`: protocol version 4 in the high nibble, sequence 0 in the low nibble
- `05`: security/encryption mode flag
- next 16 bytes: IV
- remaining bytes: encrypted payload

The observed packet matches the public Tuya BLE framing example documented at https://revspace.nl/BT785. This is strong evidence for Tuya BLE framing, not proof that the scooter uses the exact same firmware/protocol revision.

Decrypting and pairing still require the device-specific credentials/keys and the correct pairing/reconnect exchange. An RCB app account login does not by itself reveal those keys. Do not share your password, session token, QR login code, or account export.

Open `RCBControl.xcodeproj` in Xcode and build to a real iPhone. A free Apple ID can generally install a development build from Xcode with a limited signing period; a paid Apple Developer membership is not required for local personal-device testing, although some distribution/build services require paid signing.
