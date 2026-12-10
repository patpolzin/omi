import 'package:flutter_test/flutter_test.dart';

import 'package:omi/backend/schema/bt_device/bt_device.dart';
import 'package:omi/services/devices/connectors/bee_connection.dart';
import 'package:omi/services/devices/transports/device_transport.dart';

class _Transport extends DeviceTransport {
  @override
  String get deviceId => 'bee';
  @override
  Future<void> connect() async {}
  @override
  Future<void> disconnect() async {}
  @override
  Future<bool> isConnected() async => true;
  @override
  Future<bool> ping() async => true;
  @override
  Stream<List<int>> getCharacteristicStream(String s, String c) => const Stream.empty();
  @override
  Future<List<int>> readCharacteristic(String s, String c) async => [];
  @override
  Future<void> writeCharacteristic(String s, String c, List<int> d) async {}
  @override
  Stream<DeviceTransportState> get connectionStateStream => const Stream.empty();
  @override
  Future<void> dispose() async {}
}

/// An ADTS frame of [length] bytes: sync word, then the length in bytes 3 to 5.
List<int> _frame(int length) => [
      0xFF,
      0xF1,
      0x60,
      0x40 | (length >> 11),
      (length >> 3) & 0xFF,
      ((length & 7) << 5) | 0x1F,
      0xFC,
      ...List.filled(length - 7, 1),
    ];

/// The pendant prefixes every packet with two bytes that are not audio.
List<int> _packet(List<int> audio) => [0, 0, ...audio];

void main() {
  late BeeDeviceConnection bee;

  setUp(
      () => bee = BeeDeviceConnection(BtDevice(id: 'bee', name: 'Bee', type: DeviceType.bee, rssi: -40), _Transport()));

  test('a frame split across packets comes out whole', () {
    final frame = _frame(40);

    expect(bee.processAudioPacket(_packet(frame.sublist(0, 25))), isNull);
    expect(bee.processAudioPacket(_packet(frame.sublist(25))), frame);
  });

  test('a sync word that is not a header does not stall the stream', () {
    final frame = _frame(40);
    // Looks like a header claiming a zero-byte frame; no real frame is shorter than its header.
    final falseSync = [0xFF, 0xF1, 0x60, 0x00, 0x00, 0x00, 0x00];

    expect(bee.processAudioPacket(_packet([...falseSync, ...frame])), frame);
  });

  test('a packet that completes several frames yields them all, so no backlog builds', () {
    final first = _frame(40), second = _frame(52), third = _frame(33);

    expect(bee.audioFramesIn(_packet([...first, ...second, ...third.sublist(0, 10)])), [first, second]);
    expect(bee.audioFramesIn(_packet(third.sublist(10))), [third]);
  });

  test('a sync word with a reserved layer is not a header', () {
    final frame = _frame(40);
    // ADTS always sets the two layer bits to zero; the clock and the decoder refuse anything else.
    final reservedLayer = [0xFF, 0xF7, 0x60, 0x40, 0x05, 0x1F, 0xFC];

    expect(bee.audioFramesIn(_packet([...reservedLayer, ...frame])), [frame]);
  });
}
