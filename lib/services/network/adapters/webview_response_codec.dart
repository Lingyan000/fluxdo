import 'dart:convert';
import 'dart:typed_data';

/// WebView 下载响应的数据编码，不改变 fetch、Cookie 或响应头处理。
abstract final class WebViewResponseCodec {
  /// 每条字符串消息最多携带 24 KiB 原始数据（Base64 为 32 KiB）。
  static const chunkSize = 24 * 1024;

  /// 返回实际注入页面的发送函数，供适配器与协议回归测试共同使用。
  static String buildSenderScript({required bool useBase64}) {
    if (!useBase64) {
      return '''
          const sendBuffer = function(buffer) {
            if (!buffer || buffer.byteLength === 0) return;
            try {
              responsePort.postMessage(buffer, [buffer]);
            } catch (_) {
              responsePort.postMessage(buffer);
            }
          };
''';
    }

    // 不对整张图片展开参数或编码，避免大图触发调用栈/消息尺寸限制。
    return '''
          const sendBuffer = function(buffer) {
            if (!buffer || buffer.byteLength === 0) return;
            const bytes = new Uint8Array(buffer);
            for (let offset = 0; offset < bytes.length; offset += $chunkSize) {
              const end = Math.min(offset + $chunkSize, bytes.length);
              const part = bytes.subarray(offset, end);
              let data;
              if (typeof part.toBase64 === 'function') {
                data = part.toBase64();
              } else {
                let binary = '';
                for (let i = 0; i < part.length; i++) {
                  binary += String.fromCharCode(part[i]);
                }
                data = btoa(binary);
              }
              responsePort.postMessage(JSON.stringify({
                kind: 'chunk',
                requestId: requestId,
                encoding: 'base64',
                data: data
              }));
            }
          };
''';
  }

  /// 非数据控制消息返回 null；损坏的数据消息交给请求错误处理，不能静默丢块。
  static Uint8List? decodeChunk(Map<dynamic, dynamic> message) {
    if (message['kind'] != 'chunk') return null;
    if (message['encoding'] != 'base64' || message['data'] is! String) {
      throw const FormatException('无效的 WebView 响应数据块');
    }
    final encoded = message['data'] as String;
    if (encoded.length > chunkSize ~/ 3 * 4) {
      throw const FormatException('WebView 响应数据块超出大小限制');
    }
    return base64Decode(encoded);
  }
}
