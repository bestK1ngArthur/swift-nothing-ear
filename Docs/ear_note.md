# Nothing Ear (note)

## Device Information

- **Model Code**: `B191`
- **Bluetooth Name**: `Nothing Ear Note`
- **Accepted Name Alias**: `Nothing Ear (note)`
- **Library Model**: `.earNote`
- **Support Status**: Model identification and audio command codecs. Direct connection is unavailable.

## Evidence from Nothing X 3.10.6

`assets/flutter_assets/assets/config/devices_info_list.json` identifies B191 as
`Ear Note`, with Bluetooth name `Nothing Ear Note`. It lists color IDs `02` and
`01`, with Fast Pair IDs `F5C1ED` and `3824DB` respectively. These are not serial
SKUs. The library does not infer a color or serial mapping from them.

`assets/flutter_assets/assets/config/ear_white_list.json` contains this entire
profile:

```json
{"id":"B191","brand":1,"configs":[{"isEssentialNote":true}]}
```

The Flutter code routes Essential Note devices out of Nothing X's normal
connection flow. Native `IOTDeviceManager.isEssentialNoteDevice` checks this
flag, and `XEarView.getViewController` returns without creating the normal
device controller. No B191 control capabilities, custom EQ specifications or
serial SKU mappings are supplied by this profile.

[Nothing's product FAQ](https://nothing.tech/products/ear-note) confirms that
Ear (note) is managed by the Essential app rather than Nothing X. Nothing X
contains a link to [Essential on Google Play](https://play.google.com/store/apps/details?id=com.nothing.napkin)
(`com.nothing.napkin`). This app routing does not establish whether the underlying
Bluetooth protocol differs from earlier models.

## Evidence from Essential 1.0.9

The installed Android package (`com.nothing.napkin`, version code `1001068`)
ships a B191 profile in `assets/flutter_assets/assets/config/ear_white_list.json`.
It enables ANC (`ancLevel: 63`), EQ (`eq: 31`, `advancedEq: 1`), static spatial
audio (`spatialAudio: 6`), wear detection and Find My. The simple EQ uses bands
at 140, 980 and 3500 Hz with Q values of 0.8, 0.7 and 1.0. The separate feature
list also enables gesture customization and low latency. `ultraBassType: 5`
alone does not establish compatibility with the package's Enhanced Bass commands.

The profile enables GATT over BR/EDR and names the iAP2 protocol
`com.napkin.protocol`. Essential's Android BLE connector uses the same `FD90`
service UUID as this package. Its newer firmware entries enable BLE
authentication starting at `1.0.1.39`. Essential's BLE path gates commands on
authentication and handles the charging case separately. The package needs a
verified connection path for B191 before it can send audio control commands.

## Implemented Audio Controls

The command IDs and these model differences were checked in Essential 1.0.9's
Flutter ARM64 code (`libapp.so`) and B191 profile. Command encoding and parsing
tests run locally without connecting to earbuds.

| Feature | Read / write | Ear (note) behavior |
|---------|--------------|---------------------|
| Battery | `0xC007` / — | Merges separate left, right and case updates in the current connection. |
| ANC | `0xC01E` / `0xF00F` | Reads with payload `03` and decodes the current mode separately from the retained ANC level. Supports off, transparency, low, mid, high and adaptive ANC. |
| EQ presets | `0xC01F` / `0xF010` | Uses a one-byte preset. |
| Advanced EQ mode | `0xC04C` / `0xF04F` | Uses a one-byte enable flag. |
| Custom EQ | `0xC044` / `0xF041` | Uses the B191 three-band profile in a 44-byte payload. |
| Wear detection | `0xC00E` / `0xF004` | Uses the existing wear detection setting. |
| Low latency | `0xC041` / `0xF040` | Writes one byte: `01` on or `02` off. |
| Spatial audio | `0xC04F` / `0xF052` | Static mode and off, each with a two-byte payload. |
| Find My Earbuds | `0xC002` / `0xF002` | Addresses the left bud as `02` and the right bud as `03`. Ring state is unverified. |
| Gestures | `0xC018` / `0xF003` | Bud controls include double press and hold. The case gesture API addresses the TALK button. |

The library does not implement recording, AI features, Essential-only gesture
actions or advanced EQ band editing. Enhanced Bass stays unavailable until the
B191-specific settings and write path are verified.

## Connection Status

- The capability flags expose B191's audio profile. `supportsBluetoothControl`
  is `false` because the library does not establish an Ear (note) control session.
- A connection attempt with a recognized Ear (note) name reports
  `onConnect(.failure(ConnectionError.unsupportedOperation))` before opening a
  session or sending a handshake. Existing connections are preserved.
- Automatic connection skips recognized Ear (note) devices.
- Selecting `.earNote` as a model override reports `.unsupportedOperation`.

To enable direct controls, the package needs to establish and verify a supported
connection path on physical Ear (note) hardware. Hardware response tests remain
skipped until captures are available. APK-derived frames and the packaged default
gesture payload are identified separately in `NothingEarNoteTests.swift`.
