import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';

const serviceUuid = "0000ffe0-0000-1000-8000-00805f9b34fb";
const characteristicUuid = "0000ffe1-0000-1000-8000-00805f9b34fb";
const serviceUuidAlt = "0000fff0-0000-1000-8000-00805f9b34fb";
const characteristicUuidAlt = "0000fff1-0000-1000-8000-00805f9b34fb";

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const VevorApp());
}

class VevorApp extends StatelessWidget {
  const VevorApp({super.key});

  @override
  Widget build(BuildContext context) {
    final baseTheme = ThemeData(
      colorScheme: const ColorScheme.light(
        primary: Color(0xFF0C2239),
        secondary: Color(0xFFEF6C4D),
        surface: Color(0xFFF6F2EE),
      ),
      useMaterial3: true,
    );

    return MaterialApp(
      title: "Diesel Control",
      theme: baseTheme.copyWith(
        textTheme: GoogleFonts.spaceGroteskTextTheme(baseTheme.textTheme),
        scaffoldBackgroundColor: const Color(0xFFF6F2EE),
      ),
      home: const HeaterHomePage(),
    );
  }
}

class HeaterHomePage extends StatefulWidget {
  const HeaterHomePage({super.key});

  @override
  State<HeaterHomePage> createState() => _HeaterHomePageState();
}

class _HeaterHomePageState extends State<HeaterHomePage> {
  final List<ScanResult> _scanResults = [];
  StreamSubscription<List<ScanResult>>? _scanSub;
  StreamSubscription<BluetoothConnectionState>? _connectionSub;
  StreamSubscription<List<int>>? _notifySub;

  BluetoothDevice? _device;
  BluetoothCharacteristic? _characteristic;

  HeaterStatus? _status;
  String? _error;

  String? _storedDeviceId;
  bool _autoConnectAttempted = false;
  bool _autoConnecting = false;

  bool _scanning = false;
  bool _busy = false;

  int _mode = 1;
  int _targetLevel = 5;
  int _targetTemp = 22;

  Completer<List<int>>? _pendingResponse;

  @override
  void dispose() {
    _scanSub?.cancel();
    _connectionSub?.cancel();
    _notifySub?.cancel();
    _disconnect();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    _loadStoredDevice();
  }

  Future<void> _loadStoredDevice() async {
    final prefs = await SharedPreferences.getInstance();
    final stored = prefs.getString("last_device_id");
    if (!mounted) {
      return;
    }
    setState(() {
      _storedDeviceId = stored;
    });
    if (stored != null) {
      await _tryAutoConnect(stored);
    }
  }

  Future<void> _tryAutoConnect(String deviceId) async {
    setState(() {
      _autoConnecting = true;
      _error = null;
    });

    try {
      await _ensurePermissions();
      final device = BluetoothDevice.fromId(deviceId);
      final result = ScanResult(
        device: device,
        advertisementData: AdvertisementData(
          advName: "",
          connectable: true,
          txPowerLevel: null,
          appearance: null,
          manufacturerData: const {},
          serviceData: const {},
          serviceUuids: const [],
        ),
        rssi: 0,
        timeStamp: DateTime.now(),
      );
      await _connect(result);
    } catch (_) {
      await _startScan();
    } finally {
      if (mounted) {
        setState(() {
          _autoConnecting = false;
        });
      }
    }
  }

  Future<void> _ensurePermissions() async {
    final status = await [
      Permission.bluetoothScan,
      Permission.bluetoothConnect,
      Permission.locationWhenInUse,
    ].request();

    final denied = status.values.any((s) => !s.isGranted);
    if (denied) {
      setState(() {
        _error = "Bluetooth permissions missing.";
      });
    }
  }

  Future<void> _startScan() async {
    await _ensurePermissions();

    setState(() {
      _error = null;
      _scanResults.clear();
      _scanning = true;
    });

    await FlutterBluePlus.stopScan();
    _scanSub?.cancel();
    _scanSub = FlutterBluePlus.scanResults.listen((results) {
      setState(() {
        _scanResults
          ..clear()
          ..addAll(results);
      });

      if (_storedDeviceId != null && !_autoConnectAttempted) {
        final match = results.firstWhere(
          (result) => result.device.remoteId.str == _storedDeviceId,
          orElse: () => results.first,
        );
        if (match.device.remoteId.str == _storedDeviceId) {
          _autoConnectAttempted = true;
          _connect(match);
        }
      }
    });

    await FlutterBluePlus.startScan(
      timeout: const Duration(seconds: 8),
    );

    setState(() {
      _scanning = false;
    });
  }

  Future<void> _connect(ScanResult result) async {
    setState(() {
      _error = null;
      _busy = true;
    });

    try {
      await _disconnect();
      _device = result.device;
      await _device!.connect(timeout: const Duration(seconds: 12));

      _connectionSub = _device!.connectionState.listen((state) {
        if (state == BluetoothConnectionState.disconnected) {
          _disconnect(notify: true);
        }
      });

      final services = await _device!.discoverServices();
      _characteristic = _findCharacteristic(services);

      if (_characteristic == null) {
        setState(() {
          _error = _buildCharacteristicError(services);
        });
        return;
      }

      await _characteristic!.setNotifyValue(true);
      _notifySub?.cancel();
      _notifySub = _characteristic!.lastValueStream.listen(_handleNotification);

      final prefs = await SharedPreferences.getInstance();
      await prefs.setString("last_device_id", result.device.remoteId.str);
      setState(() {
        _storedDeviceId = result.device.remoteId.str;
      });

      await _refreshStatus();
    } catch (err) {
      setState(() {
        _error = "Connection failed: $err";
      });
    } finally {
      setState(() {
        _busy = false;
      });
    }
  }

  Future<void> _disconnect({bool notify = false}) async {
    _notifySub?.cancel();
    _notifySub = null;
    _connectionSub?.cancel();
    _connectionSub = null;

    final device = _device;
    _device = null;
    _characteristic = null;

    if (device != null) {
      try {
        await device.disconnect();
      } catch (_) {
        // Ignore disconnect errors.
      }
    }

    if (notify && mounted) {
      setState(() {});
    }
  }

  Future<void> _forgetDevice() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove("last_device_id");
    if (!mounted) {
      return;
    }
    setState(() {
      _storedDeviceId = null;
      _autoConnectAttempted = false;
      _autoConnecting = false;
    });
  }

  BluetoothCharacteristic? _findCharacteristic(
    List<BluetoothService> services,
  ) {
    BluetoothCharacteristic? fallback;

    for (final service in services) {
      for (final characteristic in service.characteristics) {
        final uuid = characteristic.uuid.toString().toLowerCase();
        if (uuid == characteristicUuid || uuid == characteristicUuidAlt) {
          return characteristic;
        }

        final props = characteristic.properties;
        final canWrite = props.write || props.writeWithoutResponse;
        final canNotify = props.notify || props.indicate;
        if (fallback == null && canWrite && canNotify) {
          fallback = characteristic;
        }
      }
    }

    return fallback;
  }

  Future<void> _refreshStatus() async {
    final response = await _sendCommand(1, 0, 85);
    if (response == null) {
      setState(() {
        _error = "No status response received.";
      });
      return;
    }
  }

  String _buildCharacteristicError(List<BluetoothService> services) {
    final buffer = StringBuffer("BLE characteristic not found. Services: ");
    final serviceIds = services
        .map((service) => service.uuid.toString().toLowerCase())
        .toList();
    buffer.write(serviceIds.join(", "));
    return buffer.toString();
  }

  Future<void> _startHeater() async {
    await _sendCommand(3, 1, 85);
  }

  Future<void> _stopHeater() async {
    await _sendCommand(3, 0, 85);
  }

  Future<void> _setMode(int mode) async {
    await _sendCommand(2, mode, 85);
  }

  Future<void> _setLevel(int level) async {
    await _sendCommand(4, level, 85);
  }

  Future<void> _setTemperature(int temp) async {
    await _sendCommand(4, temp, 85);
  }

  Future<List<int>?> _sendCommand(int command, int argument, int n) async {
    if (_characteristic == null) {
      setState(() {
        _error = "Not connected.";
      });
      return null;
    }

    final packet = Protocol.buildCommand(
      command: command,
      argument: argument,
      passkey: 1234,
      n: n,
    );

    _pendingResponse = Completer<List<int>>();
    await _characteristic!.write(packet, withoutResponse: false);

    try {
      return await _pendingResponse!.future
          .timeout(const Duration(seconds: 2));
    } on TimeoutException {
      return null;
    } finally {
      _pendingResponse = null;
    }
  }

  void _handleNotification(List<int> data) {
    if (_pendingResponse != null && !_pendingResponse!.isCompleted) {
      _pendingResponse!.complete(data);
    }

    final status = Protocol.parseResponse(Uint8List.fromList(data));
    if (status != null) {
      setState(() {
        _status = status;
        _mode = status.runningMode;
        _targetLevel = status.setLevel ?? _targetLevel;
        _targetTemp = status.setTemp ?? _targetTemp;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final connected = _device != null && _characteristic != null;
    final appBarColor = connected ? const Color(0xFF0B111B) : null;
    final appBarFg = connected ? Colors.white : null;

    return Scaffold(
      appBar: AppBar(
        title: const Text("Diesel Control"),
        backgroundColor: appBarColor,
        foregroundColor: appBarFg,
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh),
            onPressed: connected ? _refreshStatus : null,
          ),
        ],
      ),
      body: connected
          ? _buildConnectedView()
          : (_autoConnecting ? _buildConnectingView() : _buildDisconnectedView()),
    );
  }

  Widget _buildConnectingView() {
    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          colors: [Color(0xFF0B111B), Color(0xFF0F1724)],
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
        ),
      ),
      child: Stack(
        children: [
          Positioned(
            top: -120,
            right: -60,
            child: Container(
              width: 240,
              height: 240,
              decoration: const BoxDecoration(
                shape: BoxShape.circle,
                color: Color(0x1A2B67F6),
              ),
            ),
          ),
          Positioned(
            bottom: -80,
            left: -40,
            child: Container(
              width: 180,
              height: 180,
              decoration: const BoxDecoration(
                shape: BoxShape.circle,
                color: Color(0x142E3D56),
              ),
            ),
          ),
          Center(
            child: Card(
              elevation: 0,
              color: const Color(0xFF162132),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 24,
                  vertical: 20,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: const [
                    Icon(
                      Icons.bluetooth_searching,
                      color: Color(0xFF2B67F6),
                      size: 36,
                    ),
                    SizedBox(height: 12),
                    CircularProgressIndicator(
                      color: Color(0xFF2B67F6),
                      strokeWidth: 3,
                    ),
                    SizedBox(height: 12),
                    Text(
                      "Connecting to saved device",
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    SizedBox(height: 6),
                    Text(
                      "This usually takes a few seconds",
                      style: TextStyle(color: Colors.white70),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildConnectedView() {
    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          colors: [Color(0xFF0B111B), Color(0xFF0F1724)],
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
        ),
      ),
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          _StatusCard(
            status: _status,
            connected: true,
            error: _error,
            dark: true,
          ),
          const SizedBox(height: 16),
          _buildControls(dark: true),
          const SizedBox(height: 16),
          Row(
            children: [
              OutlinedButton(
                onPressed: () async {
                  await _disconnect(notify: true);
                },
                style: OutlinedButton.styleFrom(
                  foregroundColor: Colors.white70,
                  side: const BorderSide(color: Color(0xFF2E3D56)),
                ),
                child: const Text("Disconnect"),
              ),
              const SizedBox(width: 12),
              TextButton(
                onPressed: _forgetDevice,
                style: TextButton.styleFrom(
                  foregroundColor: const Color(0xFF8FA3C6),
                ),
                child: const Text("Forget device"),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildDisconnectedView() {
    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          colors: [Color(0xFF0B111B), Color(0xFF0F1724)],
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
        ),
      ),
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          _StatusCard(
            status: _status,
            connected: false,
            error: _error,
            dark: true,
          ),
          const SizedBox(height: 16),
          _buildScanSection(dark: true),
        ],
      ),
    );
  }

  Widget _buildScanSection({bool dark = false}) {
    final titleColor = dark ? Colors.white : Colors.black87;
    final mutedColor = dark ? Colors.white70 : Colors.black54;
    return Card(
      elevation: 0,
      color: dark ? const Color(0xFF162132) : Colors.white,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text(
                  "Devices",
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w600,
                    color: titleColor,
                  ),
                ),
                const Spacer(),
                FilledButton.icon(
                  onPressed: _scanning ? null : _startScan,
                  style: FilledButton.styleFrom(
                    backgroundColor:
                        dark ? const Color(0xFF2B67F6) : null,
                    foregroundColor: Colors.white,
                  ),
                  icon: _scanning
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.radar),
                  label: Text(_scanning ? "Scanning" : "Scan"),
                ),
              ],
            ),
            const SizedBox(height: 12),
            if (_scanResults.isEmpty)
              Text(
                "No BLE devices yet.",
                style: TextStyle(color: mutedColor),
              ),
            for (final result in _scanResults.take(8))
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(result.device.name.isEmpty
                    ? "Unknown"
                    : result.device.name,
                    style: TextStyle(color: titleColor),
                ),
                subtitle: Text(
                  _deviceSubtitle(result),
                  style: TextStyle(color: mutedColor),
                ),
                trailing: FilledButton(
                  onPressed: _busy ? null : () => _connect(result),
                  style: FilledButton.styleFrom(
                    backgroundColor:
                        dark ? const Color(0xFF2B67F6) : null,
                    foregroundColor: Colors.white,
                  ),
                  child: const Text("Connect"),
                ),
              ),
          ],
        ),
      ),
    );
  }

  String _deviceSubtitle(ScanResult result) {
    final services = result.advertisementData.serviceUuids
      .map((uuid) => uuid.toString().toLowerCase())
      .toList();
    final hasVevor = services.contains(serviceUuid) ||
        services.contains(serviceUuidAlt) ||
        services.contains(characteristicUuid) ||
        services.contains(characteristicUuidAlt);
    final hint = hasVevor ? "Vevor service" : "Unknown service";
    return "${result.device.remoteId.str} - $hint";
  }

  Widget _buildControls({bool dark = false}) {
    final titleColor = dark ? Colors.white : Colors.black87;
    final mutedColor = dark ? Colors.white70 : Colors.black54;
    return Card(
      elevation: 0,
      color: dark ? const Color(0xFF162132) : Colors.white,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              "Controls",
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w600,
                color: titleColor,
              ),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                FilledButton(
                  onPressed: _startHeater,
                  style: FilledButton.styleFrom(
                    backgroundColor:
                        dark ? const Color(0xFF2B67F6) : null,
                    foregroundColor: Colors.white,
                  ),
                  child: const Text("Start"),
                ),
                const SizedBox(width: 12),
                OutlinedButton(
                  onPressed: _stopHeater,
                  style: OutlinedButton.styleFrom(
                    foregroundColor: dark ? Colors.white70 : null,
                    side: BorderSide(
                      color: dark ? const Color(0xFF2E3D56) : Colors.black26,
                    ),
                  ),
                  child: const Text("Stop"),
                ),
              ],
            ),
            const SizedBox(height: 20),
            Text(
              "Mode",
              style: Theme.of(context)
                  .textTheme
                  .titleMedium
                  ?.copyWith(color: titleColor),
            ),
            const SizedBox(height: 8),
            ToggleButtons(
              isSelected: [_mode == 0, _mode == 1, _mode == 2],
              onPressed: (index) {
                setState(() {
                  _mode = index;
                });
                _setMode(index);
              },
              color: mutedColor,
              selectedColor: Colors.white,
              fillColor: dark ? const Color(0xFF2B67F6) : null,
              borderColor: dark ? const Color(0xFF2E3D56) : Colors.black26,
              selectedBorderColor:
                  dark ? const Color(0xFF2B67F6) : null,
              children: const [
                Padding(
                  padding: EdgeInsets.symmetric(horizontal: 12),
                  child: Text("Manual"),
                ),
                Padding(
                  padding: EdgeInsets.symmetric(horizontal: 12),
                  child: Text("Level"),
                ),
                Padding(
                  padding: EdgeInsets.symmetric(horizontal: 12),
                  child: Text("Temp"),
                ),
              ],
            ),
            const SizedBox(height: 20),
            Text(
              "Power Level: $_targetLevel",
              style: Theme.of(context)
                  .textTheme
                  .titleMedium
                  ?.copyWith(color: titleColor),
            ),
            SliderTheme(
              data: SliderTheme.of(context).copyWith(
                activeTrackColor:
                    dark ? const Color(0xFF2B67F6) : null,
                inactiveTrackColor:
                    dark ? const Color(0xFF2A354A) : null,
                thumbColor: dark ? const Color(0xFF2B67F6) : null,
                overlayColor:
                    dark ? const Color(0x332B67F6) : null,
                valueIndicatorColor:
                    dark ? const Color(0xFF2B67F6) : null,
                valueIndicatorTextStyle:
                    const TextStyle(color: Colors.white),
              ),
              child: Slider(
                value: _targetLevel.toDouble(),
                min: 1,
                max: 10,
                divisions: 9,
                label: _targetLevel.toString(),
                onChanged: (value) {
                  setState(() {
                    _targetLevel = value.round();
                  });
                },
                onChangeEnd: (value) => _setLevel(value.round()),
              ),
            ),
            const SizedBox(height: 12),
            Text(
              "Temperature: $_targetTemp C",
              style: Theme.of(context)
                  .textTheme
                  .titleMedium
                  ?.copyWith(color: titleColor),
            ),
            SliderTheme(
              data: SliderTheme.of(context).copyWith(
                activeTrackColor:
                    dark ? const Color(0xFF2B67F6) : null,
                inactiveTrackColor:
                    dark ? const Color(0xFF2A354A) : null,
                thumbColor: dark ? const Color(0xFF2B67F6) : null,
                overlayColor:
                    dark ? const Color(0x332B67F6) : null,
                valueIndicatorColor:
                    dark ? const Color(0xFF2B67F6) : null,
                valueIndicatorTextStyle:
                    const TextStyle(color: Colors.white),
              ),
              child: Slider(
                value: _targetTemp.toDouble(),
                min: 8,
                max: 36,
                divisions: 28,
                label: _targetTemp.toString(),
                onChanged: (value) {
                  setState(() {
                    _targetTemp = value.round();
                  });
                },
                onChangeEnd: (value) => _setTemperature(value.round()),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _StatusCard extends StatelessWidget {
  const _StatusCard({
    required this.status,
    required this.connected,
    required this.error,
    this.dark = false,
  });

  final HeaterStatus? status;
  final bool connected;
  final String? error;
  final bool dark;

  @override
  Widget build(BuildContext context) {
    final titleColor = dark ? Colors.white : Colors.black87;
    final mutedColor = dark ? Colors.white70 : Colors.black54;

    return Card(
      elevation: 0,
      color: dark ? const Color(0xFF162132) : Colors.white,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  connected ? Icons.bluetooth_connected : Icons.bluetooth_disabled,
                  color: connected ? Colors.green : Colors.grey,
                ),
                const SizedBox(width: 8),
                Text(
                  connected ? "Connected" : "Not connected",
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                    color: titleColor,
                  ),
                ),
              ],
            ),
            if (error != null) ...[
              const SizedBox(height: 8),
              Text(
                error!,
                style: const TextStyle(color: Colors.redAccent),
              ),
            ],
            const SizedBox(height: 12),
            if (status == null)
              Text(
                "No status yet.",
                style: TextStyle(color: mutedColor),
              )
            else
              Wrap(
                spacing: 16,
                runSpacing: 8,
                children: [
                  _InfoPill(
                    label: "Mode",
                    value: status!.runningModeName,
                    dark: dark,
                  ),
                  _InfoPill(
                    label: "State",
                    value: status!.runningStepName,
                    dark: dark,
                  ),
                  _InfoPill(
                    label: "Cabin",
                    value: "${status!.cabTemperature?.toStringAsFixed(1) ?? "--"} C",
                    dark: dark,
                  ),
                  _InfoPill(
                    label: "Voltage",
                    value: "${status!.supplyVoltage?.toStringAsFixed(1) ?? "--"}V",
                    dark: dark,
                  ),
                  _InfoPill(
                    label: "Error",
                    value: status!.errorCode.toString(),
                    dark: dark,
                  ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}

class _InfoPill extends StatelessWidget {
  const _InfoPill({
    required this.label,
    required this.value,
    this.dark = false,
  });

  final String label;
  final String value;
  final bool dark;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: dark ? const Color(0xFF232F45) : const Color(0xFFF0EAE3),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: TextStyle(
              fontSize: 12,
              color: dark ? Colors.white70 : Colors.black54,
            ),
          ),
          Text(
            value,
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: dark ? Colors.white : Colors.black87,
            ),
          ),
        ],
      ),
    );
  }
}

class HeaterStatus {
  HeaterStatus({
    required this.runningState,
    required this.errorCode,
    required this.runningStep,
    required this.altitude,
    required this.runningMode,
    this.setLevel,
    this.setTemp,
    this.supplyVoltage,
    this.caseTemperature,
    this.cabTemperature,
    required this.protocol,
  });

  final int runningState;
  final int errorCode;
  final int runningStep;
  final double altitude;
  final int runningMode;
  final int? setLevel;
  final int? setTemp;
  final double? supplyVoltage;
  final double? caseTemperature;
  final double? cabTemperature;
  final String protocol;

  String get runningModeName {
    switch (runningMode) {
      case 0:
        return "Manual";
      case 1:
        return "Level";
      case 2:
        return "Temp";
      default:
        return "Mode $runningMode";
    }
  }

  String get runningStepName {
    switch (runningStep) {
      case 0:
        return "Standby";
      case 1:
        return "Self-test";
      case 2:
        return "Ignition";
      case 3:
        return "Running";
      case 4:
        return "Cooldown";
      default:
        return "Step $runningStep";
    }
  }
}

class Protocol {
  static Uint8List buildCommand({
    required int command,
    required int argument,
    required int passkey,
    required int n,
  }) {
    final packet = List<int>.filled(8, 0);
    packet[0] = 0xAA;
    packet[1] = n % 256;
    if (n == 136) {
      packet[2] = Random().nextInt(256);
      packet[3] = Random().nextInt(256);
    } else {
      packet[2] = passkey ~/ 100;
      packet[3] = passkey % 100;
    }
    packet[4] = command % 256;
    packet[5] = argument % 256;
    packet[6] = argument ~/ 256;
    packet[7] = (packet[2] + packet[3] + packet[4] + packet[5] + packet[6]) % 256;
    return Uint8List.fromList(packet);
  }

  static HeaterStatus? parseResponse(Uint8List data) {
    if (data.length < 17) {
      return null;
    }

    final header = (data[0] << 8) | data[1];

    if (data.length == 20 && header == 0xAA55) {
      return _parseAa55(data);
    }
    if (data.length == 20 && header == 0xAA66) {
      return _parseAa66(data);
    }
    if (data.length == 48) {
      final decrypted = _decrypt(data);
      final decHeader = (decrypted[0] << 8) | decrypted[1];
      if (decHeader == 0xAA55) {
        return _parseAa55Encrypted(decrypted);
      }
      if (decHeader == 0xAA66) {
        return _parseAa66Encrypted(decrypted);
      }
    }

    return null;
  }

  static HeaterStatus _parseAa55(Uint8List data) {
    final runningMode = data[8];
    int? setLevel;
    int? setTemp;

    if (runningMode == 1) {
      setLevel = data[9];
    } else if (runningMode == 2) {
      setTemp = data[9];
    }

    if (runningMode == 0 || runningMode == 1) {
      setLevel = data[10] + 1;
    }

    final supplyVoltage = (256 * data[12] + data[11]) / 10.0;
    final caseTemperature = _unsignToSign(256 * data[14] + data[13]);
    final cabTemperature = _unsignToSign(256 * data[16] + data[15]);

    return HeaterStatus(
      runningState: data[3],
      errorCode: data[4],
      runningStep: data[5],
      altitude: data[6] + 256 * data[7].toDouble(),
      runningMode: runningMode,
      setLevel: setLevel,
      setTemp: setTemp,
      supplyVoltage: supplyVoltage,
      caseTemperature: caseTemperature,
      cabTemperature: cabTemperature,
      protocol: "aa55",
    );
  }

  static HeaterStatus _parseAa66(Uint8List data) {
    final runningMode = data[8];
    int? setLevel;
    int? setTemp;

    if (runningMode == 1) {
      setLevel = data[9].clamp(1, 10);
    } else if (runningMode == 2) {
      setTemp = data[9].clamp(8, 36);
    }

    final voltageRaw = data[11] | (data[12] << 8);
    final supplyVoltage = voltageRaw / 10.0;
    final caseRaw = data[13] | (data[14] << 8);
    final caseTemperature = caseRaw / 10.0;
    final cabTemperature = data[15].toDouble();

    return HeaterStatus(
      runningState: data[3],
      errorCode: data[4],
      runningStep: data[5],
      altitude: data[6].toDouble(),
      runningMode: runningMode,
      setLevel: setLevel,
      setTemp: setTemp,
      supplyVoltage: supplyVoltage,
      caseTemperature: caseTemperature,
      cabTemperature: cabTemperature,
      protocol: "aa66",
    );
  }

  static HeaterStatus _parseAa55Encrypted(Uint8List data) {
    return HeaterStatus(
      runningState: data[3],
      errorCode: data[4],
      runningStep: data[5],
      altitude: (data[7] + 256 * data[6]) / 10.0,
      runningMode: data[8],
      setLevel: data[10].clamp(1, 10),
      setTemp: data[9].clamp(8, 36),
      supplyVoltage: (256 * data[11] + data[12]) / 10.0,
      caseTemperature: _unsignToSign(256 * data[13] + data[14]),
      cabTemperature: _unsignToSign(256 * data[32] + data[33]) / 10.0,
      protocol: "aa55-encrypted",
    );
  }

  static HeaterStatus _parseAa66Encrypted(Uint8List data) {
    return HeaterStatus(
      runningState: data[3],
      errorCode: data[35],
      runningStep: data[5],
      altitude: (data[7] + 256 * data[6]) / 10.0,
      runningMode: data[8],
      setLevel: data[10].clamp(1, 10),
      setTemp: data[9].clamp(8, 36),
      supplyVoltage: (256 * data[11] + data[12]) / 10.0,
      caseTemperature: _unsignToSign(256 * data[13] + data[14]),
      cabTemperature: _unsignToSign(256 * data[32] + data[33]) / 10.0,
      protocol: "aa66-encrypted",
    );
  }

  static double _unsignToSign(int value) {
    if (value > 32767) {
      value = value | -65536;
    }
    return value.toDouble();
  }

  static Uint8List _decrypt(Uint8List data) {
    const key = [112, 97, 115, 115, 119, 111, 114, 100];
    final decrypted = Uint8List.fromList(data);
    for (var block = 0; block < 6; block++) {
      final base = 8 * block;
      for (var i = 0; i < 8; i++) {
        final idx = base + i;
        if (idx < decrypted.length) {
          decrypted[idx] = key[i] ^ decrypted[idx];
        }
      }
    }
    return decrypted;
  }
}
