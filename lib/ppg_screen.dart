import 'dart:async';
import 'dart:math';
import 'package:flutter/material.dart';
import 'package:camera/camera.dart';
import 'package:permission_handler/permission_handler.dart';

/// PPG 맥박 측정 — Flutter 네이티브 카메라 (유일한 네이티브 화면)
/// PHP 포털의 pulse.php 대신 실제 카메라 DFT 알고리즘 사용
class PpgScreen extends StatefulWidget {
  const PpgScreen({super.key});

  @override
  State<PpgScreen> createState() => _PpgScreenState();
}

class _PpgScreenState extends State<PpgScreen> with WidgetsBindingObserver {
  CameraController? _cameraController;
  bool _isMeasuring = false;
  bool _isReady = false;
  bool _hasPermission = false;

  // 측정값
  int _heartRate = 0;
  double _hrvSdnn = 0;
  double _signalQuality = 0;
  int _countdown = 30; // 30초 측정

  // PPG 신호 버퍼
  final List<double> _redValues = [];
  Timer? _countdownTimer;
  Timer? _processingTimer;

  // 측정 상태
  String _statusMsg = '손가락을 카메라 렌즈 위에 올려주세요';
  String _statusMsgCn = '请将手指放在摄像头镜头上';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _checkPermissionAndInit();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _countdownTimer?.cancel();
    _processingTimer?.cancel();
    _cameraController?.dispose();
    super.dispose();
  }

  Future<void> _checkPermissionAndInit() async {
    final status = await Permission.camera.request();
    if (status.isGranted) {
      setState(() => _hasPermission = true);
      await _initCamera();
    } else {
      setState(() => _statusMsg = '카메라 권한이 필요합니다');
    }
  }

  Future<void> _initCamera() async {
    final cameras = await availableCameras();
    if (cameras.isEmpty) return;

    // 후면 카메라 선택 (PPG: 손가락 → 플래시)
    final backCamera = cameras.firstWhere(
      (c) => c.lensDirection == CameraLensDirection.back,
      orElse: () => cameras.first,
    );

    _cameraController = CameraController(
      backCamera,
      ResolutionPreset.low, // PPG는 저해상도로 충분
      enableAudio: false,
      imageFormatGroup: ImageFormatGroup.yuv420,
    );

    try {
      await _cameraController!.initialize();
      // 플래시 켜기 (PPG 필수)
      await _cameraController!.setFlashMode(FlashMode.torch);
      if (mounted) setState(() => _isReady = true);
    } catch (e) {
      debugPrint('카메라 초기화 실패: $e');
    }
  }

  void _startMeasurement() {
    if (!_isReady || _isMeasuring) return;

    setState(() {
      _isMeasuring = true;
      _countdown = 30;
      _redValues.clear();
      _heartRate = 0;
      _signalQuality = 0;
      _statusMsg = '측정 중... 손가락을 고정해주세요';
      _statusMsgCn = '测量中... 请保持手指不动';
    });

    // 카메라 스트림 시작
    _cameraController!.startImageStream(_processFrame);

    // 카운트다운 타이머
    _countdownTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) return;
      setState(() => _countdown--);
      if (_countdown <= 0) {
        timer.cancel();
        _stopMeasurement();
      }
    });
  }

  /// 카메라 프레임에서 RED 채널 추출 (PPG 신호)
  void _processFrame(CameraImage image) {
    if (!_isMeasuring) return;

    try {
      // YUV420 포맷: Y 평면의 평균값 = 밝기 (손가락 혈류)
      final yPlane = image.planes[0];
      final bytes = yPlane.bytes;
      double sum = 0;
      final sampleStep = (bytes.length / 500).ceil(); // 500개 샘플

      for (int i = 0; i < bytes.length; i += sampleStep) {
        sum += bytes[i];
      }
      final avg = sum / (bytes.length / sampleStep);

      _redValues.add(avg);

      // 실시간 신호 품질 (변동계수)
      if (_redValues.length > 10) {
        final recent = _redValues.sublist(_redValues.length - 10);
        final mean = recent.reduce((a, b) => a + b) / recent.length;
        final variance =
            recent.map((v) => pow(v - mean, 2)).reduce((a, b) => a + b) /
                recent.length;
        final cv = sqrt(variance) / mean;

        if (mounted) {
          setState(() {
            _signalQuality = (1 - cv.clamp(0, 1)) * 100;
            if (_signalQuality < 20) {
              _statusMsg = '손가락을 렌즈에 더 가까이 대주세요';
              _statusMsgCn = '请将手指靠近镜头';
            } else {
              _statusMsg = '측정 중... 손가락을 고정해주세요';
              _statusMsgCn = '测量中... 请保持手指不动';
            }
          });
        }
      }
    } catch (e) {
      debugPrint('프레임 처리 오류: $e');
    }
  }

  void _stopMeasurement() {
    _cameraController?.stopImageStream();
    setState(() => _isMeasuring = false);

    if (_redValues.length < 100) {
      setState(() {
        _statusMsg = '측정 데이터 부족. 다시 시도해주세요';
        _statusMsgCn = '数据不足，请重试';
      });
      return;
    }

    _calculateHeartRate();
  }

  /// DFT 기반 심박수 계산
  void _calculateHeartRate() {
    final n = _redValues.length;
    const fps = 30.0; // 카메라 프레임율
    const minBpm = 40;
    const maxBpm = 180;

    // DC 제거 (평균 빼기)
    final mean = _redValues.reduce((a, b) => a + b) / n;
    final signal = _redValues.map((v) => v - mean).toList();

    // DFT 계산 (FFT 간략 버전)
    double maxPower = 0;
    int peakFreqIdx = 0;

    final minIdx = (minBpm / 60 * n / fps).floor();
    final maxIdx = (maxBpm / 60 * n / fps).ceil().clamp(0, n ~/ 2);

    for (int k = minIdx; k <= maxIdx; k++) {
      double real = 0, imag = 0;
      for (int t = 0; t < n; t++) {
        final angle = 2 * pi * k * t / n;
        real += signal[t] * cos(angle);
        imag += signal[t] * sin(angle);
      }
      final power = real * real + imag * imag;
      if (power > maxPower) {
        maxPower = power;
        peakFreqIdx = k;
      }
    }

    final bpm = (peakFreqIdx * fps * 60 / n).round();
    final hrv = _calculateHrv(signal, fps);

    setState(() {
      _heartRate = bpm.clamp(40, 200);
      _hrvSdnn = hrv;
      _statusMsg = '측정 완료!';
      _statusMsgCn = '测量完成！';
    });
  }

  /// HRV SDNN 계산 (간이)
  double _calculateHrv(List<double> signal, double fps) {
    // 피크 간격(RR interval) 추정
    final List<double> rrIntervals = [];
    double prev = 0;
    for (int i = 1; i < signal.length; i++) {
      if (signal[i - 1] < 0 && signal[i] >= 0) {
        if (prev > 0) {
          rrIntervals.add((i - prev) / fps * 1000); // ms
        }
        prev = i.toDouble();
      }
    }

    if (rrIntervals.length < 3) return 0;

    final mean = rrIntervals.reduce((a, b) => a + b) / rrIntervals.length;
    final variance = rrIntervals
            .map((v) => pow(v - mean, 2))
            .reduce((a, b) => a + b) /
        rrIntervals.length;
    return sqrt(variance);
  }

  /// 결과를 PHP API에 저장하고 돌아가기
  Future<void> _saveAndReturn() async {
    Navigator.pop(context, {
      'success': true,
      'heart_rate': _heartRate,
      'hrv_sdnn': _hrvSdnn.toStringAsFixed(1),
      'signal_quality': _signalQuality.toStringAsFixed(1),
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        iconTheme: const IconThemeData(color: Colors.white),
        title: const Text(
          '맥박 측정 / 脉搏测量',
          style: TextStyle(color: Colors.white, fontSize: 16),
        ),
      ),
      body: Column(
        children: [
          // 카메라 미리보기
          Expanded(
            flex: 3,
            child: _buildCameraPreview(),
          ),

          // 결과 & 컨트롤
          Expanded(
            flex: 2,
            child: _buildControlPanel(),
          ),
        ],
      ),
    );
  }

  Widget _buildCameraPreview() {
    if (!_hasPermission) {
      return const Center(
        child: Text('카메라 권한 없음', style: TextStyle(color: Colors.white)),
      );
    }
    if (!_isReady || _cameraController == null) {
      return const Center(child: CircularProgressIndicator(color: Colors.green));
    }

    return Stack(
      alignment: Alignment.center,
      children: [
        // 카메라 뷰
        ClipRRect(
          borderRadius: BorderRadius.circular(12),
          child: CameraPreview(_cameraController!),
        ),

        // 손가락 위치 가이드 원
        Container(
          width: 120,
          height: 120,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(
              color: _isMeasuring ? Colors.red : Colors.green,
              width: 3,
            ),
          ),
        ),

        // 카운트다운
        if (_isMeasuring)
          Text(
            '$_countdown',
            style: const TextStyle(
              color: Colors.white,
              fontSize: 48,
              fontWeight: FontWeight.bold,
              shadows: [Shadow(color: Colors.black, blurRadius: 8)],
            ),
          ),
      ],
    );
  }

  Widget _buildControlPanel() {
    return Container(
      color: Colors.grey[900],
      padding: const EdgeInsets.all(20),
      child: Column(
        children: [
          // 상태 메시지
          Text(
            _statusMsg,
            style: const TextStyle(color: Colors.white, fontSize: 14),
            textAlign: TextAlign.center,
          ),
          Text(
            _statusMsgCn,
            style: TextStyle(color: Colors.grey[400], fontSize: 12),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 16),

          // 측정값 표시
          if (_heartRate > 0)
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                _buildResultCard('심박수', '$_heartRate', 'BPM', Colors.red),
                _buildResultCard(
                    'HRV', _hrvSdnn.toStringAsFixed(1), 'SDNN ms', Colors.blue),
                _buildResultCard('신호품질', '${_signalQuality.toInt()}', '%',
                    Colors.green),
              ],
            ),

          const SizedBox(height: 16),

          // 버튼
          Row(
            children: [
              if (!_isMeasuring && _heartRate == 0)
                Expanded(
                  child: ElevatedButton(
                    onPressed: _isReady ? _startMeasurement : null,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.green,
                      padding: const EdgeInsets.symmetric(vertical: 14),
                    ),
                    child: const Text(
                      '측정 시작 / 开始测量',
                      style: TextStyle(color: Colors.white),
                    ),
                  ),
                ),
              if (_isMeasuring)
                Expanded(
                  child: ElevatedButton(
                    onPressed: _stopMeasurement,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.red,
                      padding: const EdgeInsets.symmetric(vertical: 14),
                    ),
                    child: const Text(
                      '중단 / 停止',
                      style: TextStyle(color: Colors.white),
                    ),
                  ),
                ),
              if (_heartRate > 0) ...[
                Expanded(
                  child: ElevatedButton(
                    onPressed: _saveAndReturn,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.green,
                      padding: const EdgeInsets.symmetric(vertical: 14),
                    ),
                    child: const Text(
                      '저장 / 保存',
                      style: TextStyle(color: Colors.white),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: OutlinedButton(
                    onPressed: () {
                      setState(() {
                        _heartRate = 0;
                        _redValues.clear();
                        _statusMsg = '손가락을 카메라 렌즈 위에 올려주세요';
                        _statusMsgCn = '请将手指放在摄像头镜头上';
                      });
                    },
                    style: OutlinedButton.styleFrom(
                      side: const BorderSide(color: Colors.grey),
                      padding: const EdgeInsets.symmetric(vertical: 14),
                    ),
                    child: const Text(
                      '재측정 / 重测',
                      style: TextStyle(color: Colors.white),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildResultCard(String label, String value, String unit, Color color) {
    return Column(
      children: [
        Text(label, style: TextStyle(color: Colors.grey[400], fontSize: 11)),
        Text(
          value,
          style: TextStyle(
              color: color, fontSize: 28, fontWeight: FontWeight.bold),
        ),
        Text(unit, style: TextStyle(color: Colors.grey[400], fontSize: 10)),
      ],
    );
  }
}
