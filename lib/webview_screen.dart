import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'ppg_screen.dart';

/// PHP 포털을 그대로 WebView로 로드 — UI 절대 변경 없음
/// Flutter = 뼈와 혈관 (프레임워크만)
class WebViewScreen extends StatefulWidget {
  const WebViewScreen({super.key});

  @override
  State<WebViewScreen> createState() => _WebViewScreenState();
}

class _WebViewScreenState extends State<WebViewScreen> {
  InAppWebViewController? _webViewController;
  bool _isLoading = true;
  double _loadingProgress = 0;

  // PHP 포털 URL (프로덕션)
  static const String _portalUrl = 'https://health365.ams88.com/portal/index.php';

  // PPG 측정 페이지 경로 — Flutter 네이티브로 가로챔
  static const String _ppgPath = '/portal/pulse.php';

  final InAppWebViewSettings _settings = InAppWebViewSettings(
    // 모바일 최적화
    userAgent:
        'Mozilla/5.0 (Linux; Android 13; Health365App) AppleWebKit/537.36 '
        '(KHTML, like Gecko) Chrome/120.0.0.0 Mobile Safari/537.36',
    javaScriptEnabled: true,
    domStorageEnabled: true,
    databaseEnabled: true,
    // 미디어 자동재생 (PPG 카메라 스트림)
    mediaPlaybackRequiresUserGesture: false,
    // 혼합 콘텐츠 허용
    mixedContentMode: MixedContentMode.MIXED_CONTENT_ALWAYS_ALLOW,
    // 뷰포트 맞춤
    useWideViewPort: true,
    loadWithOverviewMode: true,
    // 텍스트 크기 기본값 유지 (UI 변경 금지)
    textZoom: 100,
    // 쿠키 (PHP 세션)
    thirdPartyCookiesEnabled: true,
    // 파일 접근
    allowFileAccessFromFileURLs: true,
    allowUniversalAccessFromFileURLs: true,
  );

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: Stack(
          children: [
            // ── PHP 포털 WebView (메인) ───────────────────────────
            InAppWebView(
              initialUrlRequest: URLRequest(
                url: WebUri(_portalUrl),
              ),
              initialSettings: _settings,
              onWebViewCreated: (controller) {
                _webViewController = controller;
                _registerJsHandlers(controller);
              },
              onLoadStart: (controller, url) {
                if (mounted) setState(() => _isLoading = true);
              },
              onProgressChanged: (controller, progress) {
                if (mounted) {
                  setState(() => _loadingProgress = progress / 100.0);
                }
              },
              onLoadStop: (controller, url) {
                if (mounted) setState(() => _isLoading = false);
                _injectMobileOptimizations(controller);
              },
              // ── PPG 페이지 가로채기 ───────────────────────────────
              shouldOverrideUrlLoading: (controller, navigationAction) async {
                final url = navigationAction.request.url?.toString() ?? '';
                if (url.contains(_ppgPath)) {
                  // PPG는 Flutter 네이티브 카메라로 처리
                  await _openPpgScreen();
                  return NavigationActionPolicy.CANCEL;
                }
                return NavigationActionPolicy.ALLOW;
              },
              onReceivedError: (controller, request, error) {
                debugPrint('WebView 에러: ${error.description}');
              },
            ),

            // ── 로딩 인디케이터 (얇은 상단 바) ───────────────────
            if (_isLoading)
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: LinearProgressIndicator(
                  value: _loadingProgress > 0 ? _loadingProgress : null,
                  minHeight: 2,
                  backgroundColor: Colors.transparent,
                  valueColor: const AlwaysStoppedAnimation<Color>(
                    Color(0xFF2E7D32),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// JavaScript → Flutter 채널 등록 (PPG 결과 수신 등)
  void _registerJsHandlers(InAppWebViewController controller) {
    // PPG 결과를 PHP API로 저장 후 WebView 새로고침
    controller.addJavaScriptHandler(
      handlerName: 'ppgResult',
      callback: (args) {
        debugPrint('PPG 결과 수신: $args');
        // WebView 새로고침 (PHP 포털 히스토리 반영)
        _webViewController?.reload();
      },
    );

    // PPG 측정 시작 요청
    controller.addJavaScriptHandler(
      handlerName: 'startPpg',
      callback: (args) async {
        await _openPpgScreen();
      },
    );
  }

  /// 모바일 최적화 JS 주입 — 레이아웃 변경 없음, 기능만
  void _injectMobileOptimizations(InAppWebViewController controller) {
    controller.evaluateJavascript(source: '''
      // PPG 버튼 클릭 → Flutter 네이티브 PPG 화면으로 연결
      (function() {
        var ppgLinks = document.querySelectorAll('a[href*="pulse.php"]');
        ppgLinks.forEach(function(link) {
          link.addEventListener('click', function(e) {
            e.preventDefault();
            window.flutter_inappwebview.callHandler('startPpg');
          });
        });
      })();
    ''');
  }

  /// PPG 네이티브 화면 열기
  Future<void> _openPpgScreen() async {
    final result = await Navigator.push<Map<String, dynamic>>(
      context,
      MaterialPageRoute(builder: (_) => const PpgScreen()),
    );

    if (result != null && result['success'] == true) {
      // PPG 결과 저장 후 WebView 히스토리 페이지로 이동
      _webViewController?.loadUrl(
        urlRequest: URLRequest(
          url: WebUri('https://health365.ams88.com/portal/history.php'),
        ),
      );
    }
  }
}
