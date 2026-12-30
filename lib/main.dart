import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      systemNavigationBarColor: Colors.transparent,
    ),
  );
  runApp(const GlassAiApp());
}

// -----------------------------------------------------------------------------
// МОДЕЛИ И НАСТРОЙКИ
// -----------------------------------------------------------------------------

enum AiProvider { openAiCompatible, geminiNative }

enum AppMode { chat, agent, device }

class AppConfig {
  AiProvider provider;
  String apiKey;
  String baseUrl;
  String model;
  String systemPrompt;
  double glassIntensity; // 0.0 (Ultra Clear) -> 1.0 (Tinted)
  bool darkMode;

  AppConfig({
    this.provider = AiProvider.openAiCompatible,
    this.apiKey = '',
    this.baseUrl = 'https://api.openai.com/v1',
    this.model = 'gpt-4o-mini',
    this.systemPrompt = 'Ты — умный, лаконичный и дружелюбный AI-ассистент. Отвечай на русском языке.',
    this.glassIntensity = 0.45,
    this.darkMode = true,
  });

  static Future<AppConfig> load() async {
    final prefs = await SharedPreferences.getInstance();
    final providerIndex = prefs.getInt('provider') ?? 0;
    return AppConfig(
      provider: AiProvider.values[providerIndex.clamp(0, AiProvider.values.length - 1)],
      apiKey: prefs.getString('api_key') ?? '',
      baseUrl: prefs.getString('base_url') ?? 'https://api.openai.com/v1',
      model: prefs.getString('model') ?? 'gpt-4o-mini',
      systemPrompt: prefs.getString('system_prompt') ??
          'Ты — умный, лаконичный и дружелюбный AI-ассистент. Отвечай на русском языке.',
      glassIntensity: prefs.getDouble('glass_intensity') ?? 0.45,
      darkMode: prefs.getBool('dark_mode') ?? true,
    );
  }

  Future<void> save() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt('provider', provider.index);
    await prefs.setString('api_key', apiKey.trim());
    await prefs.setString('base_url', baseUrl.trim());
    await prefs.setString('model', model.trim());
    await prefs.setString('system_prompt', systemPrompt.trim());
    await prefs.setDouble('glass_intensity', glassIntensity);
    await prefs.setBool('dark_mode', darkMode);
  }
}

class ToolStep {
  final String toolName;
  final Map<String, dynamic> args;
  final String result;
  final bool isDeviceAction;

  ToolStep({
    required this.toolName,
    required this.args,
    required this.result,
    this.isDeviceAction = false,
  });
}

class ChatMessage {
  final String id;
  final String role; // 'user', 'assistant', 'system'
  final String text;
  final AppMode mode;
  final List<ToolStep> steps;
  final DateTime timestamp;
  final bool isError;

  ChatMessage({
    String? id,
    required this.role,
    required this.text,
    required this.mode,
    this.steps = const [],
    DateTime? timestamp,
    this.isError = false,
  })  : id = id ?? DateTime.now().microsecondsSinceEpoch.toString(),
        timestamp = timestamp ?? DateTime.now();
}

// -----------------------------------------------------------------------------
// МОСТ УПРАВЛЕНИЯ ANDROID (JAVA METHOD CHANNEL)
// -----------------------------------------------------------------------------

class DeviceBridge {
  static const MethodChannel _channel = MethodChannel('com.ios27.ai/device');

  static Future<String> execute(String action, Map<String, dynamic> args) async {
    try {
      switch (action) {
        case 'get_battery':
          final map = await _channel.invokeMethod<Map>('getBattery');
          final level = map?['level'] ?? -1;
          final charging = map?['charging'] == true ? 'заряжается' : 'не заряжается';
          return 'Заряд батареи: $level% ($charging)';

        case 'toggle_torch':
          final res = await _channel.invokeMethod<String>('toggleTorch', {
            'enabled': args['enabled'],
          });
          return res ?? 'Состояние фонарика изменено';

        case 'open_settings':
          final res = await _channel.invokeMethod<String>('openSettings', {
            'section': args['section'] ?? 'general',
          });
          return res ?? 'Настройки открыты';

        case 'open_app':
          final res = await _channel.invokeMethod<String>('openApp', {
            'packageName': args['package_name'],
            'url': args['url'],
          });
          return res ?? 'Приложение запущено';

        case 'set_alarm':
          final res = await _channel.invokeMethod<String>('setAlarm', {
            'hour': (args['hour'] as num?)?.toInt() ?? 8,
            'minute': (args['minute'] as num?)?.toInt() ?? 0,
            'label': args['label']?.toString() ?? 'stillA proj',
          });
          return res ?? 'Будильник установлен';

        case 'dial_number':
          final res = await _channel.invokeMethod<String>('dialNumber', {
            'phone': args['phone']?.toString() ?? '',
          });
          return res ?? 'Открыт набор номера';

        case 'compose_sms':
          final res = await _channel.invokeMethod<String>('composeSms', {
            'phone': args['phone']?.toString() ?? '',
            'message': args['message']?.toString() ?? '',
          });
          return res ?? 'Открыт черновик SMS';

        case 'get_volume':
          final map = await _channel.invokeMethod<Map>('getVolume');
          final pct = map?['percent'] ?? 0;
          return 'Текущая громкость медиа: $pct%';

        case 'set_volume':
          final res = await _channel.invokeMethod<String>('setVolume', {
            'percent': (args['percent'] as num?)?.toInt() ?? 50,
          });
          return res ?? 'Громкость обновлена';

        case 'copy_clipboard':
          final res = await _channel.invokeMethod<String>('copyClipboard', {
            'text': args['text']?.toString() ?? '',
          });
          return res ?? 'Скопировано в буфер обмена';

        default:
          return 'Неизвестная команда устройства: $action';
      }
    } on PlatformException catch (e) {
      return 'Ошибка Android (${e.code}): ${e.message}';
    } on MissingPluginException {
      return 'Симуляция Use Device (нативный канал доступен только на Android): $action($args)';
    }
  }

  static bool requiresConfirmation(String action) {
    return const {'dial_number', 'compose_sms', 'open_app', 'set_alarm'}.contains(action);
  }
}

// -----------------------------------------------------------------------------
// ИНСТРУМЕНТЫ ДЛЯ АГЕНТНОГО РЕЖИМА И USE DEVICE
// -----------------------------------------------------------------------------

class ToolRegistry {
  static final List<String> _notes = [];

  static List<Map<String, dynamic>> openAiToolsForMode(AppMode mode) {
    if (mode == AppMode.agent) {
      return [
        _fnTool('calculate', 'Безопасный калькулятор для арифметических выражений (+, -, *, /, ^).', {
          'expression': {'type': 'string', 'description': 'Математическое выражение, например (15*8)+42'},
        }, ['expression']),
        _fnTool('get_current_time', 'Возвращает текущие дату и время на устройстве.', {}, []),
        _fnTool('save_note', 'Сохраняет короткую заметку в память агента.', {
          'text': {'type': 'string', 'description': 'Текст заметки'},
        }, ['text']),
        _fnTool('list_notes', 'Показывает все сохранённые заметки текущей сессии.', {}, []),
        _fnTool('http_get', 'Выполняет GET-запрос к публичному URL (JSON/текст).', {
          'url': {'type': 'string', 'description': 'Полный URL, начинающийся с https://'},
        }, ['url']),
      ];
    }

    if (mode == AppMode.device) {
      return [
        _fnTool('get_battery', 'Узнать уровень заряда батареи и статус зарядки Android.', {}, []),
        _fnTool('toggle_torch', 'Включить или выключить фонарик.', {
          'enabled': {'type': 'boolean', 'description': 'true — включить, false — выключить'},
        }, ['enabled']),
        _fnTool('get_volume', 'Узнать текущую громкость медиа.', {}, []),
        _fnTool('set_volume', 'Установить громкость медиа в процентах (0-100).', {
          'percent': {'type': 'integer', 'description': 'Уровень громкости от 0 до 100'},
        }, ['percent']),
        _fnTool('open_settings', 'Открыть нужный раздел настроек Android.', {
          'section': {
            'type': 'string',
            'description': 'Раздел: general, wifi, bluetooth, display, sound, battery, location'
          },
        }, ['section']),
        _fnTool('open_app', 'Запустить приложение по package_name или открыть URL в браузере.', {
          'package_name': {
            'type': 'string',
            'description': 'Например com.google.android.youtube или com.android.chrome'
          },
          'url': {'type': 'string', 'description': 'URL для открытия в браузере (если package_name не найден)'},
        }, []),
        _fnTool('set_alarm', 'Установить будильник на Android.', {
          'hour': {'type': 'integer', 'description': 'Час (0-23)'},
          'minute': {'type': 'integer', 'description': 'Минуты (0-59)'},
          'label': {'type': 'string', 'description': 'Подпись будильника'},
        }, ['hour', 'minute']),
        _fnTool('dial_number', 'Открыть экран набора телефонного номера.', {
          'phone': {'type': 'string', 'description': 'Номер телефона'},
        }, ['phone']),
        _fnTool('compose_sms', 'Открыть черновик SMS с текстом.', {
          'phone': {'type': 'string', 'description': 'Номер получателя'},
          'message': {'type': 'string', 'description': 'Текст сообщения'},
        }, ['message']),
        _fnTool('copy_clipboard', 'Скопировать текст в буфер обмена.', {
          'text': {'type': 'string', 'description': 'Текст для копирования'},
        }, ['text']),
      ];
    }
    return [];
  }

  static Map<String, dynamic> _fnTool(
    String name,
    String description,
    Map<String, dynamic> properties,
    List<String> required,
  ) {
    return {
      'type': 'function',
      'function': {
        'name': name,
        'description': description,
        'parameters': {
          'type': 'object',
          'properties': properties,
          'required': required,
        },
      },
    };
  }

  static Future<String> executeAgentTool(String name, Map<String, dynamic> args) async {
    switch (name) {
      case 'calculate':
        final expr = (args['expression'] ?? '').toString();
        try {
          final val = _SimpleMathParser(expr).parse();
          return 'Результат ($expr) = ${val == val.roundToDouble() ? val.toInt() : val}';
        } catch (e) {
          return 'Не удалось вычислить "$expr": $e';
        }
      case 'get_current_time':
        return 'Текущее локальное время: ${DateTime.now().toIso8601String()}';
      case 'save_note':
        final text = (args['text'] ?? '').toString().trim();
        if (text.isEmpty) return 'Пустая заметка не сохранена.';
        _notes.add(text);
        return 'Заметка сохранена (#${_notes.length}): "$text"';
      case 'list_notes':
        if (_notes.isEmpty) return 'Заметок пока нет.';
        return _notes.asMap().entries.map((e) => '${e.key + 1}. ${e.value}').join('\n');
      case 'http_get':
        final url = (args['url'] ?? '').toString().trim();
        if (!url.startsWith('http://') && !url.startsWith('https://')) {
          return 'Ошибка: URL должен начинаться с http:// или https://';
        }
        try {
          final resp = await http.get(Uri.parse(url)).timeout(const Duration(seconds: 10));
          final body = utf8.decode(resp.bodyBytes, allowMalformed: true);
          final preview = body.length > 1500 ? '${body.substring(0, 1500)}...(обрезано)' : body;
          return 'HTTP ${resp.statusCode}:\n$preview';
        } catch (e) {
          return 'Ошибка HTTP-запроса: $e';
        }
      default:
        return 'Неизвестный инструмент агента: $name';
    }
  }
}

/// Минималистичный безопасный парсер арифметики для инструмента calculate.
class _SimpleMathParser {
  final String input;
  int _pos = 0;

  _SimpleMathParser(String raw) : input = raw.replaceAll(' ', '').replaceAll(',', '.');

  double parse() {
    final result = _parseExpression();
    if (_pos < input.length) {
      throw FormatException('Лишний символ: ${input[_pos]}');
    }
    return result;
  }

  double _parseExpression() {
    var x = _parseTerm();
    while (_pos < input.length) {
      final ch = input[_pos];
      if (ch == '+') {
        _pos++;
        x += _parseTerm();
      } else if (ch == '-') {
        _pos++;
        x -= _parseTerm();
      } else {
        break;
      }
    }
    return x;
  }

  double _parseTerm() {
    var x = _parsePower();
    while (_pos < input.length) {
      final ch = input[_pos];
      if (ch == '*') {
        _pos++;
        x *= _parsePower();
      } else if (ch == '/') {
        _pos++;
        final d = _parsePower();
        if (d == 0) throw const FormatException('Деление на ноль');
        x /= d;
      } else {
        break;
      }
    }
    return x;
  }

  double _parsePower() {
    var x = _parseFactor();
    if (_pos < input.length && input[_pos] == '^') {
      _pos++;
      x = math.pow(x, _parsePower()).toDouble();
    }
    return x;
  }

  double _parseFactor() {
    if (_pos < input.length && input[_pos] == '+') {
      _pos++;
      return _parseFactor();
    }
    if (_pos < input.length && input[_pos] == '-') {
      _pos++;
      return -_parseFactor();
    }
    if (_pos < input.length && input[_pos] == '(') {
      _pos++;
      final x = _parseExpression();
      if (_pos >= input.length || input[_pos] != ')') {
        throw const FormatException('Ожидалась ")"');
      }
      _pos++;
      return x;
    }
    final start = _pos;
    while (_pos < input.length && ((input[_pos].codeUnitAt(0) >= 48 && input[_pos].codeUnitAt(0) <= 57) || input[_pos] == '.')) {
      _pos++;
    }
    if (start == _pos) throw const FormatException('Ожидалось число');
    return double.parse(input.substring(start, _pos));
  }
}

// -----------------------------------------------------------------------------
// AI-СЕРВИС (OPENAI-СОВМЕСТИМЫЙ + GEMINI NATIVE)
// -----------------------------------------------------------------------------

class AiResponse {
  final String text;
  final List<ToolStep> steps;
  AiResponse({required this.text, this.steps = const []});
}

class AiService {
  static Future<AiResponse> send({
    required AppConfig config,
    required AppMode mode,
    required List<ChatMessage> history,
    required Future<bool> Function(String action, Map<String, dynamic> args) confirmDeviceAction,
  }) async {
    if (config.apiKey.trim().isEmpty) {
      throw Exception('Сначала вставьте API-ключ в настройках (иконка ключа справа вверху).');
    }

    if (config.provider == AiProvider.geminiNative) {
      return _sendGeminiNative(config: config, mode: mode, history: history);
    }

    return _sendOpenAiCompatible(
      config: config,
      mode: mode,
      history: history,
      confirmDeviceAction: confirmDeviceAction,
    );
  }

  static Future<AiResponse> _sendGeminiNative({
    required AppConfig config,
    required AppMode mode,
    required List<ChatMessage> history,
  }) async {
    final model = config.model.trim().isEmpty ? 'gemini-2.5-flash' : config.model.trim();
    final uri = Uri.parse(
      'https://generativelanguage.googleapis.com/v1beta/models/$model:generateContent?key=${config.apiKey.trim()}',
    );

    final contents = history
        .where((m) => m.role == 'user' || m.role == 'assistant')
        .map((m) => {
              'role': m.role == 'user' ? 'user' : 'model',
              'parts': [
                {'text': m.text}
              ],
            })
        .toList();

    final modeHint = _systemPromptForMode(config.systemPrompt, mode);
    final payload = {
      'systemInstruction': {
        'parts': [
          {'text': modeHint}
        ]
      },
      'contents': contents,
    };

    final resp = await http
        .post(
          uri,
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode(payload),
        )
        .timeout(const Duration(seconds: 60));

    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      throw Exception('Gemini HTTP ${resp.statusCode}: ${utf8.decode(resp.bodyBytes)}');
    }

    final data = jsonDecode(utf8.decode(resp.bodyBytes)) as Map<String, dynamic>;
    final candidates = data['candidates'] as List?;
    if (candidates == null || candidates.isEmpty) {
      throw Exception('Пустой ответ от Gemini API.');
    }
    final parts = (candidates.first['content']?['parts'] as List?) ?? [];
    final text = parts.map((p) => p['text']?.toString() ?? '').join('\n').trim();
    return AiResponse(text: text.isEmpty ? 'Нет текста в ответе.' : text);
  }

  static Future<AiResponse> _sendOpenAiCompatible({
    required AppConfig config,
    required AppMode mode,
    required List<ChatMessage> history,
    required Future<bool> Function(String action, Map<String, dynamic> args) confirmDeviceAction,
  }) async {
    final cleanBase = config.baseUrl.trim().replaceAll(RegExp(r'/+$'), '');
    final uri = Uri.parse('$cleanBase/chat/completions');

    final messages = <Map<String, dynamic>>[
      {'role': 'system', 'content': _systemPromptForMode(config.systemPrompt, mode)},
      ...history
          .where((m) => m.role == 'user' || m.role == 'assistant')
          .map((m) => {'role': m.role, 'content': m.text}),
    ];

    final tools = ToolRegistry.openAiToolsForMode(mode);
    final steps = <ToolStep>[];

    // Цикл до 5 шагов для Агентного режима и Use Device
    for (int step = 0; step < 5; step++) {
      final body = <String, dynamic>{
        'model': config.model.trim().isEmpty ? 'gpt-4o-mini' : config.model.trim(),
        'messages': messages,
      };
      if (tools.isNotEmpty) {
        body['tools'] = tools;
        body['tool_choice'] = 'auto';
      }

      final resp = await http
          .post(
            uri,
            headers: {
              'Content-Type': 'application/json',
              'Authorization': 'Bearer ${config.apiKey.trim()}',
            },
            body: jsonEncode(body),
          )
          .timeout(const Duration(seconds: 60));

      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        throw Exception('API HTTP ${resp.statusCode}: ${utf8.decode(resp.bodyBytes)}');
      }

      final data = jsonDecode(utf8.decode(resp.bodyBytes)) as Map<String, dynamic>;
      final choice = (data['choices'] as List?)?.first as Map<String, dynamic>?;
      final assistantMsg = choice?['message'] as Map<String, dynamic>?;
      if (assistantMsg == null) {
        throw Exception('Некорректный формат ответа API.');
      }

      final toolCalls = assistantMsg['tool_calls'] as List?;
      if (toolCalls == null || toolCalls.isEmpty || mode == AppMode.chat) {
        final content = (assistantMsg['content'] ?? '').toString().trim();
        return AiResponse(
          text: content.isEmpty ? 'Готово.' : content,
          steps: steps,
        );
      }

      // Добавляем сообщение ассистента с вызовами инструментов в контекст
      messages.add({
        'role': 'assistant',
        'content': assistantMsg['content'],
        'tool_calls': toolCalls,
      });

      for (final rawCall in toolCalls) {
        final fn = rawCall['function'] as Map<String, dynamic>;
        final name = (fn['name'] ?? '').toString();
        final rawArgs = fn['arguments']?.toString() ?? '{}';
        Map<String, dynamic> parsedArgs = {};
        try {
          parsedArgs = (jsonDecode(rawArgs) as Map).cast<String, dynamic>();
        } catch (_) {}

        String result;
        if (mode == AppMode.device) {
          if (DeviceBridge.requiresConfirmation(name)) {
            final allowed = await confirmDeviceAction(name, parsedArgs);
            if (!allowed) {
              result = 'Пользователь отменил действие "$name".';
            } else {
              result = await DeviceBridge.execute(name, parsedArgs);
            }
          } else {
            result = await DeviceBridge.execute(name, parsedArgs);
          }
          steps.add(ToolStep(
            toolName: name,
            args: parsedArgs,
            result: result,
            isDeviceAction: true,
          ));
        } else {
          result = await ToolRegistry.executeAgentTool(name, parsedArgs);
          steps.add(ToolStep(
            toolName: name,
            args: parsedArgs,
            result: result,
            isDeviceAction: false,
          ));
        }

        messages.add({
          'role': 'tool',
          'tool_call_id': rawCall['id'],
          'content': result,
        });
      }
    }

    return AiResponse(
      text: 'Достигнут лимит шагов агента (5). Ниже показаны выполненные действия.',
      steps: steps,
    );
  }

  static String _systemPromptForMode(String basePrompt, AppMode mode) {
    switch (mode) {
      case AppMode.chat:
        return basePrompt;
      case AppMode.agent:
        return '$basePrompt\n\nТы работаешь в АГЕНТНОМ РЕЖИМЕ. Разбивай сложные задачи на шаги и используй доступные инструменты (calculate, get_current_time, save_note, list_notes, http_get), когда это помогает дать точный ответ.';
      case AppMode.device:
        return '$basePrompt\n\nТы работаешь в режиме USE DEVICE на Android. Используй доступные инструменты (get_battery, toggle_torch, get_volume, set_volume, open_settings, open_app, set_alarm, dial_number, compose_sms, copy_clipboard) для реального управления устройством по просьбе пользователя. После выполнения кратко подтверди результат.';
    }
  }
}

// -----------------------------------------------------------------------------
// ДИЗАЙН-СИСТЕМА iOS 27 LIQUID GLASS
// -----------------------------------------------------------------------------

class LiquidGlass extends StatelessWidget {
  final Widget child;
  final double intensity; // 0.0 (Ultra Clear) -> 1.0 (Tinted)
  final bool darkMode;
  final BorderRadius borderRadius;
  final EdgeInsetsGeometry? padding;
  final Color? tintColor;
  final double? width;
  final double? height;

  const LiquidGlass({
    super.key,
    required this.child,
    required this.intensity,
    required this.darkMode,
    this.borderRadius = const BorderRadius.all(Radius.circular(24)),
    this.padding,
    this.tintColor,
    this.width,
    this.height,
  });

  @override
  Widget build(BuildContext context) {
    // Регулируемый слайдер iOS 27: от ультра-прозрачного до насыщенного матового стекла
    final blurSigma = 8.0 + (intensity * 18.0);
    final baseAlpha = darkMode
        ? (0.14 + intensity * 0.44)
        : (0.28 + intensity * 0.50);

    final fillColor = (tintColor ?? (darkMode ? const Color(0xFF1C1F2E) : Colors.white))
        .withValues(alpha: baseAlpha);

    final specularTop = Colors.white.withValues(alpha: darkMode ? (0.30 - intensity * 0.08) : 0.78);
    final specularBottom = darkMode
        ? Colors.white.withValues(alpha: 0.06)
        : Colors.black.withValues(alpha: 0.08);

    return ClipRRect(
      borderRadius: borderRadius,
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: blurSigma, sigmaY: blurSigma),
        child: Container(
          width: width,
          height: height,
          padding: padding,
          decoration: BoxDecoration(
            borderRadius: borderRadius,
            color: fillColor,
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [
                (darkMode ? Colors.white : Colors.white).withValues(alpha: darkMode ? 0.14 : 0.45),
                fillColor,
                (darkMode ? Colors.black : const Color(0xFFE9EEFA)).withValues(alpha: darkMode ? 0.22 : 0.28),
              ],
            ),
            border: Border.all(
              width: 1.0,
              color: Colors.transparent,
            ),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: darkMode ? 0.30 : 0.09),
                blurRadius: 24,
                offset: const Offset(0, 10),
              ),
            ],
          ),
          foregroundDecoration: BoxDecoration(
            borderRadius: borderRadius,
            border: Border(
              top: BorderSide(color: specularTop, width: 1.15),
              left: BorderSide(color: specularTop.withValues(alpha: specularTop.a * 0.75), width: 0.9),
              right: BorderSide(color: specularBottom, width: 0.7),
              bottom: BorderSide(color: specularBottom, width: 0.9),
            ),
          ),
          child: child,
        ),
      ),
    );
  }
}

class GlassAiApp extends StatelessWidget {
  const GlassAiApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'stillA proj',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        fontFamily: 'Roboto',
        colorSchemeSeed: const Color(0xFF0A84FF),
        brightness: Brightness.dark,
      ),
      home: const MainGlassScreen(),
    );
  }
}

// -----------------------------------------------------------------------------
// ГЛАВНЫЙ ЭКРАН ПРИЛОЖЕНИЯ
// -----------------------------------------------------------------------------

class MainGlassScreen extends StatefulWidget {
  const MainGlassScreen({super.key});

  @override
  State<MainGlassScreen> createState() => _MainGlassScreenState();
}

class _MainGlassScreenState extends State<MainGlassScreen> {
  AppConfig _config = AppConfig();
  AppMode _mode = AppMode.chat;
  final Map<AppMode, List<ChatMessage>> _histories = {
    AppMode.chat: [],
    AppMode.agent: [],
    AppMode.device: [],
  };

  final TextEditingController _inputController = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  bool _isLoading = false;
  bool _configLoaded = false;

  @override
  void initState() {
    super.initState();
    _initConfig();
  }

  Future<void> _initConfig() async {
    final loaded = await AppConfig.load();
    if (mounted) {
      setState(() {
        _config = loaded;
        _configLoaded = true;
      });
    }
  }

  List<ChatMessage> get _currentMessages => _histories[_mode]!;

  Color get _textColor => _config.darkMode ? Colors.white : const Color(0xFF10131A);
  Color get _subTextColor =>
      _config.darkMode ? Colors.white.withValues(alpha: 0.68) : const Color(0xFF475066);

  Future<void> _sendMessage([String? presetText]) async {
    final text = (presetText ?? _inputController.text).trim();
    if (text.isEmpty || _isLoading) return;

    if (presetText == null) _inputController.clear();

    HapticFeedback.lightImpact();
    setState(() {
      _currentMessages.add(ChatMessage(role: 'user', text: text, mode: _mode));
      _isLoading = true;
    });
    _scrollToBottom();

    try {
      final response = await AiService.send(
        config: _config,
        mode: _mode,
        history: List.of(_currentMessages),
        confirmDeviceAction: _showDeviceConfirmSheet,
      );

      if (!mounted) return;
      setState(() {
        _currentMessages.add(
          ChatMessage(
            role: 'assistant',
            text: response.text,
            mode: _mode,
            steps: response.steps,
          ),
        );
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _currentMessages.add(
          ChatMessage(
            role: 'assistant',
            text: e.toString().replaceFirst('Exception: ', ''),
            mode: _mode,
            isError: true,
          ),
        );
      });
    } finally {
      if (mounted) {
        setState(() => _isLoading = false);
        _scrollToBottom();
      }
    }
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollController.hasClients) {
        _scrollController.animateTo(
          _scrollController.position.maxScrollExtent + 120,
          duration: const Duration(milliseconds: 280),
          curve: Curves.easeOutCubic,
        );
      }
    });
  }

  Future<bool> _showDeviceConfirmSheet(String action, Map<String, dynamic> args) async {
    final titleMap = {
      'dial_number': 'Набор номера',
      'compose_sms': 'Черновик SMS',
      'open_app': 'Запуск приложения',
      'set_alarm': 'Установка будильника',
    };
    final result = await showModalBottomSheet<bool>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (ctx) {
        return Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 28),
          child: LiquidGlass(
            intensity: _config.glassIntensity.clamp(0.4, 1.0),
            darkMode: _config.darkMode,
            borderRadius: BorderRadius.circular(30),
            padding: const EdgeInsets.all(22),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: const Color(0xFF0A84FF).withValues(alpha: 0.22),
                        shape: BoxShape.circle,
                      ),
                      child: const Icon(CupertinoIcons.device_phone_portrait, color: Color(0xFF0A84FF), size: 22),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        titleMap[action] ?? 'Действие на устройстве',
                        style: TextStyle(color: _textColor, fontSize: 18, fontWeight: FontWeight.w600),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                Text(
                  'AI хочет выполнить команду на вашем Android:',
                  style: TextStyle(color: _subTextColor, fontSize: 14),
                ),
                const SizedBox(height: 8),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: _config.darkMode ? 0.28 : 0.06),
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: Text(
                    '$action\n${const JsonEncoder.withIndent('  ').convert(args)}',
                    style: TextStyle(
                      color: _textColor,
                      fontSize: 13,
                      fontFamily: 'monospace',
                    ),
                  ),
                ),
                const SizedBox(height: 18),
                Row(
                  children: [
                    Expanded(
                      child: CupertinoButton(
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        color: _config.darkMode
                            ? Colors.white.withValues(alpha: 0.14)
                            : Colors.black.withValues(alpha: 0.08),
                        borderRadius: BorderRadius.circular(20),
                        onPressed: () => Navigator.of(ctx).pop(false),
                        child: Text('Отмена', style: TextStyle(color: _textColor, fontWeight: FontWeight.w600)),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: CupertinoButton(
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        color: const Color(0xFF0A84FF),
                        borderRadius: BorderRadius.circular(20),
                        onPressed: () => Navigator.of(ctx).pop(true),
                        child: const Text('Выполнить', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w600)),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
    return result == true;
  }

  void _openSettingsSheet() {
    HapticFeedback.selectionClick();
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => _SettingsGlassSheet(
        config: _config,
        onSaved: (updated) async {
          await updated.save();
          setState(() => _config = updated);
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!_configLoaded) {
      return const Scaffold(
        backgroundColor: Color(0xFF080A12),
        body: Center(child: CupertinoActivityIndicator(color: Colors.white)),
      );
    }

    final topPadding = MediaQuery.of(context).padding.top;
    final bottomPadding = MediaQuery.of(context).padding.bottom;

    return Scaffold(
      extendBodyBehindAppBar: true,
      backgroundColor: _config.darkMode ? const Color(0xFF070911) : const Color(0xFFEAF0FA),
      body: Stack(
        children: [
          // Фоновый слой контента с мягким iOS 27 градиентом и световыми сферами
          _AmbientBackdrop(darkMode: _config.darkMode, mode: _mode),

          // Основная лента сообщений
          Positioned.fill(
            child: _currentMessages.isEmpty
                ? _EmptyState(
                    mode: _mode,
                    hasApiKey: _config.apiKey.trim().isNotEmpty,
                    darkMode: _config.darkMode,
                    glassIntensity: _config.glassIntensity,
                    onQuickPrompt: _sendMessage,
                    onOpenSettings: _openSettingsSheet,
                  )
                : ListView.builder(
                    controller: _scrollController,
                    padding: EdgeInsets.fromLTRB(16, topPadding + 128, 16, bottomPadding + 104),
                    itemCount: _currentMessages.length + (_isLoading ? 1 : 0),
                    itemBuilder: (ctx, i) {
                      if (i == _currentMessages.length) {
                        return _TypingBubble(
                          darkMode: _config.darkMode,
                          glassIntensity: _config.glassIntensity,
                          mode: _mode,
                        );
                      }
                      return _MessageBubble(
                        message: _currentMessages[i],
                        darkMode: _config.darkMode,
                        glassIntensity: _config.glassIntensity,
                      );
                    },
                  ),
          ),

          // Верхний парящий Liquid Glass бар + переключатель 3 режимов
          Positioned(
            top: topPadding + 10,
            left: 16,
            right: 16,
            child: Column(
              children: [
                _TopGlassBar(
                  config: _config,
                  onClear: () {
                    HapticFeedback.lightImpact();
                    setState(() => _currentMessages.clear());
                  },
                  onSettings: _openSettingsSheet,
                ),
                const SizedBox(height: 10),
                _ModePillSwitcher(
                  currentMode: _mode,
                  darkMode: _config.darkMode,
                  glassIntensity: _config.glassIntensity,
                  onChanged: (m) {
                    HapticFeedback.selectionClick();
                    setState(() => _mode = m);
                  },
                ),
              ],
            ),
          ),

          // Нижняя парящая капсула ввода
          Positioned(
            left: 16,
            right: 16,
            bottom: math.max(bottomPadding, 12) + 8,
            child: _GlassInputBar(
              controller: _inputController,
              mode: _mode,
              isLoading: _isLoading,
              darkMode: _config.darkMode,
              glassIntensity: _config.glassIntensity,
              onSend: () => _sendMessage(),
            ),
          ),
        ],
      ),
    );
  }
}

// -----------------------------------------------------------------------------
// КОМПОНЕНТЫ ИНТЕРФЕЙСА
// -----------------------------------------------------------------------------

class _AmbientBackdrop extends StatelessWidget {
  final bool darkMode;
  final AppMode mode;

  const _AmbientBackdrop({required this.darkMode, required this.mode});

  @override
  Widget build(BuildContext context) {
    final accent = switch (mode) {
      AppMode.chat => const Color(0xFF0A84FF),
      AppMode.agent => const Color(0xFF9B5CFF),
      AppMode.device => const Color(0xFF14C9A3),
    };

    return Positioned.fill(
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: darkMode
                ? [const Color(0xFF070B16), const Color(0xFF0E1324), const Color(0xFF090C15)]
                : [const Color(0xFFEAF2FF), const Color(0xFFF6F8FC), const Color(0xFFE6EEFB)],
          ),
        ),
        child: Stack(
          children: [
            AnimatedPositioned(
              duration: const Duration(milliseconds: 550),
              curve: Curves.easeOutCubic,
              top: mode == AppMode.chat ? -80 : (mode == AppMode.agent ? -30 : -110),
              left: mode == AppMode.device ? 80 : -60,
              child: Container(
                width: 300,
                height: 300,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: RadialGradient(
                    colors: [
                      accent.withValues(alpha: darkMode ? 0.34 : 0.24),
                      accent.withValues(alpha: 0.0),
                    ],
                  ),
                ),
              ),
            ),
            Positioned(
              bottom: 40,
              right: -80,
              child: Container(
                width: 280,
                height: 280,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: RadialGradient(
                    colors: [
                      const Color(0xFFFF5CA8).withValues(alpha: darkMode ? 0.16 : 0.12),
                      Colors.transparent,
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _TopGlassBar extends StatelessWidget {
  final AppConfig config;
  final VoidCallback onClear;
  final VoidCallback onSettings;

  const _TopGlassBar({
    required this.config,
    required this.onClear,
    required this.onSettings,
  });

  @override
  Widget build(BuildContext context) {
    final textColor = config.darkMode ? Colors.white : const Color(0xFF10131A);
    final hasKey = config.apiKey.trim().isNotEmpty;

    return Row(
      children: [
        Expanded(
          child: LiquidGlass(
            intensity: config.glassIntensity,
            darkMode: config.darkMode,
            borderRadius: BorderRadius.circular(28),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            child: Row(
              children: [
                Container(
                  width: 10,
                  height: 10,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: hasKey ? const Color(0xFF30D158) : const Color(0xFFFF9F0A),
                    boxShadow: [
                      BoxShadow(
                        color: (hasKey ? const Color(0xFF30D158) : const Color(0xFFFF9F0A))
                            .withValues(alpha: 0.55),
                        blurRadius: 8,
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        'stillA proj',
                        style: TextStyle(color: textColor, fontSize: 16, fontWeight: FontWeight.w700),
                      ),
                      Text(
                        hasKey ? config.model : 'Вставьте API-ключ',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: textColor.withValues(alpha: 0.62),
                          fontSize: 11.5,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(width: 8),
        GestureDetector(
          onTap: onClear,
          child: LiquidGlass(
            intensity: config.glassIntensity,
            darkMode: config.darkMode,
            width: 48,
            height: 48,
            borderRadius: BorderRadius.circular(24),
            child: Icon(CupertinoIcons.trash, color: textColor, size: 20),
          ),
        ),
        const SizedBox(width: 8),
        GestureDetector(
          onTap: onSettings,
          child: LiquidGlass(
            intensity: config.glassIntensity,
            darkMode: config.darkMode,
            width: 48,
            height: 48,
            borderRadius: BorderRadius.circular(24),
            child: Icon(
              hasKey ? CupertinoIcons.slider_horizontal_3 : CupertinoIcons.lock_shield,
              color: hasKey ? textColor : const Color(0xFFFF9F0A),
              size: 21,
            ),
          ),
        ),
      ],
    );
  }
}

class _ModePillSwitcher extends StatelessWidget {
  final AppMode currentMode;
  final bool darkMode;
  final double glassIntensity;
  final ValueChanged<AppMode> onChanged;

  const _ModePillSwitcher({
    required this.currentMode,
    required this.darkMode,
    required this.glassIntensity,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    return LiquidGlass(
      intensity: glassIntensity,
      darkMode: darkMode,
      borderRadius: BorderRadius.circular(26),
      padding: const EdgeInsets.all(4),
      child: Row(
        children: [
          _buildSegment(AppMode.chat, 'Чат', CupertinoIcons.bubble_left_bubble_right_fill),
          _buildSegment(AppMode.agent, 'Агент', CupertinoIcons.sparkles),
          _buildSegment(AppMode.device, 'Use Device', CupertinoIcons.device_phone_portrait),
        ],
      ),
    );
  }

  Widget _buildSegment(AppMode mode, String label, IconData icon) {
    final selected = currentMode == mode;
    final activeColor = switch (mode) {
      AppMode.chat => const Color(0xFF0A84FF),
      AppMode.agent => const Color(0xFF9B5CFF),
      AppMode.device => const Color(0xFF14C9A3),
    };
    final textColor = darkMode ? Colors.white : const Color(0xFF10131A);

    return Expanded(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => onChanged(mode),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 240),
          curve: Curves.easeOutCubic,
          padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 6),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(22),
            color: selected ? activeColor.withValues(alpha: darkMode ? 0.34 : 0.22) : Colors.transparent,
            border: selected
                ? Border.all(color: activeColor.withValues(alpha: 0.65), width: 0.9)
                : null,
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                icon,
                size: 15,
                color: selected ? (darkMode ? Colors.white : activeColor) : textColor.withValues(alpha: 0.60),
              ),
              const SizedBox(width: 5),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                    color: selected ? (darkMode ? Colors.white : activeColor) : textColor.withValues(alpha: 0.68),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _EmptyState extends StatelessWidget {
  final AppMode mode;
  final bool hasApiKey;
  final bool darkMode;
  final double glassIntensity;
  final ValueChanged<String> onQuickPrompt;
  final VoidCallback onOpenSettings;

  const _EmptyState({
    required this.mode,
    required this.hasApiKey,
    required this.darkMode,
    required this.glassIntensity,
    required this.onQuickPrompt,
    required this.onOpenSettings,
  });

  @override
  Widget build(BuildContext context) {
    final textColor = darkMode ? Colors.white : const Color(0xFF10131A);
    final (title, subtitle, chips) = switch (mode) {
      AppMode.chat => (
          'Обычный чат',
          'Общайтесь с любой OpenAI-совместимой моделью или Gemini через ваш API-ключ.',
          ['Объясни квантовую запутанность просто', 'Составь план тренировки на неделю', 'Помоги улучшить текст'],
        ),
      AppMode.agent => (
          'Агентный режим',
          'Многошаговые задачи с инструментами: калькулятор, время, заметки и HTTP GET.',
          ['Посчитай (128 * 45) + 19% и сохрани в заметки', 'Какое сейчас время?', 'Покажи все заметки'],
        ),
      AppMode.device => (
          'Use Device',
          'Управление Android через Java MethodChannel: батарея, фонарик, громкость, настройки, будильник.',
          ['Проверь заряд батареи', 'Включи фонарик', 'Открой настройки Wi-Fi'],
        ),
    };

    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(24, 150, 24, 130),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            LiquidGlass(
              intensity: glassIntensity,
              darkMode: darkMode,
              borderRadius: BorderRadius.circular(28),
              padding: const EdgeInsets.all(22),
              child: Column(
                children: [
                  Text(
                    title,
                    style: TextStyle(color: textColor, fontSize: 22, fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    subtitle,
                    textAlign: TextAlign.center,
                    style: TextStyle(color: textColor.withValues(alpha: 0.72), fontSize: 14, height: 1.4),
                  ),
                  if (!hasApiKey) ...[
                    const SizedBox(height: 16),
                    CupertinoButton(
                      color: const Color(0xFF0A84FF),
                      borderRadius: BorderRadius.circular(20),
                      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                      onPressed: onOpenSettings,
                      child: const Text('Вставить API-ключ', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w600)),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 18),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              alignment: WrapAlignment.center,
              children: chips
                  .map(
                    (c) => GestureDetector(
                      onTap: () => onQuickPrompt(c),
                      child: LiquidGlass(
                        intensity: glassIntensity,
                        darkMode: darkMode,
                        borderRadius: BorderRadius.circular(18),
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                        child: Text(
                          c,
                          style: TextStyle(color: textColor.withValues(alpha: 0.88), fontSize: 13),
                        ),
                      ),
                    ),
                  )
                  .toList(),
            ),
          ],
        ),
      ),
    );
  }
}

class _MessageBubble extends StatelessWidget {
  final ChatMessage message;
  final bool darkMode;
  final double glassIntensity;

  const _MessageBubble({
    required this.message,
    required this.darkMode,
    required this.glassIntensity,
  });

  @override
  Widget build(BuildContext context) {
    final isUser = message.role == 'user';
    final textColor = isUser ? Colors.white : (darkMode ? Colors.white : const Color(0xFF10131A));

    return Align(
      alignment: isUser ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        constraints: BoxConstraints(maxWidth: MediaQuery.of(context).size.width * 0.84),
        margin: const EdgeInsets.only(bottom: 12),
        child: Column(
          crossAxisAlignment: isUser ? CrossAxisAlignment.end : CrossAxisAlignment.start,
          children: [
            if (message.steps.isNotEmpty) ...[
              ...message.steps.map((s) => _ToolStepCard(
                    step: s,
                    darkMode: darkMode,
                    glassIntensity: glassIntensity,
                  )),
              const SizedBox(height: 6),
            ],
            if (isUser)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                decoration: BoxDecoration(
                  borderRadius: const BorderRadius.only(
                    topLeft: Radius.circular(22),
                    topRight: Radius.circular(22),
                    bottomLeft: Radius.circular(22),
                    bottomRight: Radius.circular(6),
                  ),
                  gradient: const LinearGradient(
                    colors: [Color(0xFF0A84FF), Color(0xFF2E6BFF)],
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: const Color(0xFF0A84FF).withValues(alpha: 0.30),
                      blurRadius: 14,
                      offset: const Offset(0, 6),
                    ),
                  ],
                ),
                child: SelectableText(
                  message.text,
                  style: const TextStyle(color: Colors.white, fontSize: 15.5, height: 1.4),
                ),
              )
            else
              LiquidGlass(
                intensity: glassIntensity,
                darkMode: darkMode,
                tintColor: message.isError ? const Color(0xFFFF453A) : null,
                borderRadius: const BorderRadius.only(
                  topLeft: Radius.circular(22),
                  topRight: Radius.circular(22),
                  bottomRight: Radius.circular(22),
                  bottomLeft: Radius.circular(6),
                ),
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                child: SelectableText(
                  message.text,
                  style: TextStyle(color: textColor, fontSize: 15.5, height: 1.45),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _ToolStepCard extends StatefulWidget {
  final ToolStep step;
  final bool darkMode;
  final double glassIntensity;

  const _ToolStepCard({
    required this.step,
    required this.darkMode,
    required this.glassIntensity,
  });

  @override
  State<_ToolStepCard> createState() => _ToolStepCardState();
}

class _ToolStepCardState extends State<_ToolStepCard> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final accent = widget.step.isDeviceAction ? const Color(0xFF14C9A3) : const Color(0xFF9B5CFF);
    final textColor = widget.darkMode ? Colors.white : const Color(0xFF10131A);

    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: GestureDetector(
        onTap: () => setState(() => _expanded = !_expanded),
        child: LiquidGlass(
          intensity: widget.glassIntensity,
          darkMode: widget.darkMode,
          tintColor: accent,
          borderRadius: BorderRadius.circular(16),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    widget.step.isDeviceAction ? CupertinoIcons.device_phone_portrait : CupertinoIcons.wrench_fill,
                    size: 14,
                    color: accent,
                  ),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      widget.step.toolName,
                      style: TextStyle(color: textColor, fontSize: 12.5, fontWeight: FontWeight.w600),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Icon(
                    _expanded ? CupertinoIcons.chevron_up : CupertinoIcons.chevron_down,
                    size: 13,
                    color: textColor.withValues(alpha: 0.6),
                  ),
                ],
              ),
              if (_expanded) ...[
                const SizedBox(height: 6),
                Text(
                  'Аргументы: ${jsonEncode(widget.step.args)}',
                  style: TextStyle(color: textColor.withValues(alpha: 0.72), fontSize: 11.5, fontFamily: 'monospace'),
                ),
                const SizedBox(height: 4),
                Text(
                  widget.step.result,
                  style: TextStyle(color: textColor.withValues(alpha: 0.90), fontSize: 12),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _TypingBubble extends StatelessWidget {
  final bool darkMode;
  final double glassIntensity;
  final AppMode mode;

  const _TypingBubble({
    required this.darkMode,
    required this.glassIntensity,
    required this.mode,
  });

  @override
  Widget build(BuildContext context) {
    final label = switch (mode) {
      AppMode.chat => 'Думает...',
      AppMode.agent => 'Агент выполняет шаги...',
      AppMode.device => 'Выполняет на устройстве...',
    };
    return Align(
      alignment: Alignment.centerLeft,
      child: LiquidGlass(
        intensity: glassIntensity,
        darkMode: darkMode,
        borderRadius: BorderRadius.circular(20),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            CupertinoActivityIndicator(color: darkMode ? Colors.white : const Color(0xFF10131A), radius: 8),
            const SizedBox(width: 10),
            Text(
              label,
              style: TextStyle(
                color: darkMode ? Colors.white70 : Colors.black54,
                fontSize: 14,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _GlassInputBar extends StatelessWidget {
  final TextEditingController controller;
  final AppMode mode;
  final bool isLoading;
  final bool darkMode;
  final double glassIntensity;
  final VoidCallback onSend;

  const _GlassInputBar({
    required this.controller,
    required this.mode,
    required this.isLoading,
    required this.darkMode,
    required this.glassIntensity,
    required this.onSend,
  });

  @override
  Widget build(BuildContext context) {
    final textColor = darkMode ? Colors.white : const Color(0xFF10131A);
    final hint = switch (mode) {
      AppMode.chat => 'Сообщение...',
      AppMode.agent => 'Задача для агента...',
      AppMode.device => 'Команда для Android...',
    };

    return LiquidGlass(
      intensity: glassIntensity,
      darkMode: darkMode,
      borderRadius: BorderRadius.circular(30),
      padding: const EdgeInsets.fromLTRB(18, 6, 6, 6),
      child: Row(
        children: [
          Expanded(
            child: TextField(
              controller: controller,
              minLines: 1,
              maxLines: 4,
              textInputAction: TextInputAction.send,
              onSubmitted: (_) => onSend(),
              style: TextStyle(color: textColor, fontSize: 15.5),
              decoration: InputDecoration(
                hintText: hint,
                hintStyle: TextStyle(color: textColor.withValues(alpha: 0.48)),
                border: InputBorder.none,
              ),
            ),
          ),
          const SizedBox(width: 6),
          GestureDetector(
            onTap: isLoading ? null : onSend,
            child: Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: isLoading ? const Color(0xFF636366) : const Color(0xFF0A84FF),
              ),
              child: const Icon(CupertinoIcons.arrow_up, color: Colors.white, size: 22),
            ),
          ),
        ],
      ),
    );
  }
}

// -----------------------------------------------------------------------------
// НАСТРОЙКИ (API-КЛЮЧ + iOS 27 LIQUID GLASS SLIDER)
// -----------------------------------------------------------------------------

class _SettingsGlassSheet extends StatefulWidget {
  final AppConfig config;
  final Future<void> Function(AppConfig) onSaved;

  const _SettingsGlassSheet({required this.config, required this.onSaved});

  @override
  State<_SettingsGlassSheet> createState() => _SettingsGlassSheetState();
}

class _SettingsGlassSheetState extends State<_SettingsGlassSheet> {
  late AiProvider _provider;
  late TextEditingController _apiKeyCtrl;
  late TextEditingController _baseUrlCtrl;
  late TextEditingController _modelCtrl;
  late TextEditingController _sysPromptCtrl;
  late double _glassIntensity;
  late bool _darkMode;
  bool _obscureKey = true;

  @override
  void initState() {
    super.initState();
    _provider = widget.config.provider;
    _apiKeyCtrl = TextEditingController(text: widget.config.apiKey);
    _baseUrlCtrl = TextEditingController(text: widget.config.baseUrl);
    _modelCtrl = TextEditingController(text: widget.config.model);
    _sysPromptCtrl = TextEditingController(text: widget.config.systemPrompt);
    _glassIntensity = widget.config.glassIntensity;
    _darkMode = widget.config.darkMode;
  }

  @override
  void dispose() {
    _apiKeyCtrl.dispose();
    _baseUrlCtrl.dispose();
    _modelCtrl.dispose();
    _sysPromptCtrl.dispose();
    super.dispose();
  }

  void _applyPreset(String name) {
    setState(() {
      if (name == 'OpenAI') {
        _provider = AiProvider.openAiCompatible;
        _baseUrlCtrl.text = 'https://api.openai.com/v1';
        _modelCtrl.text = 'gpt-4o-mini';
      } else if (name == 'OpenRouter') {
        _provider = AiProvider.openAiCompatible;
        _baseUrlCtrl.text = 'https://openrouter.ai/api/v1';
        _modelCtrl.text = 'openai/gpt-4o-mini';
      } else if (name == 'DeepSeek') {
        _provider = AiProvider.openAiCompatible;
        _baseUrlCtrl.text = 'https://api.deepseek.com/v1';
        _modelCtrl.text = 'deepseek-chat';
      } else if (name == 'Gemini') {
        _provider = AiProvider.geminiNative;
        _baseUrlCtrl.text = 'https://generativelanguage.googleapis.com/v1beta';
        _modelCtrl.text = 'gemini-2.5-flash';
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final textColor = _darkMode ? Colors.white : const Color(0xFF10131A);
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;

    return Padding(
      padding: EdgeInsets.fromLTRB(12, 60, 12, bottomInset + 14),
      child: LiquidGlass(
        intensity: _glassIntensity.clamp(0.35, 1.0),
        darkMode: _darkMode,
        borderRadius: BorderRadius.circular(32),
        padding: const EdgeInsets.all(20),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 38,
                  height: 4.5,
                  decoration: BoxDecoration(
                    color: textColor.withValues(alpha: 0.28),
                    borderRadius: BorderRadius.circular(3),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Text(
                'Настройки и Liquid Glass',
                style: TextStyle(color: textColor, fontSize: 20, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 14),

              // Пресеты провайдеров
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: ['OpenAI', 'OpenRouter', 'DeepSeek', 'Gemini']
                    .map(
                      (p) => GestureDetector(
                        onTap: () => _applyPreset(p),
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(14),
                            color: const Color(0xFF0A84FF).withValues(alpha: 0.20),
                            border: Border.all(color: const Color(0xFF0A84FF).withValues(alpha: 0.45)),
                          ),
                          child: Text(p, style: TextStyle(color: textColor, fontSize: 12.5, fontWeight: FontWeight.w600)),
                        ),
                      ),
                    )
                    .toList(),
              ),
              const SizedBox(height: 14),

              _fieldLabel('API-ключ', textColor),
              _glassTextField(
                controller: _apiKeyCtrl,
                hint: 'sk-... или AIza...',
                obscure: _obscureKey,
                textColor: textColor,
                suffix: IconButton(
                  icon: Icon(
                    _obscureKey ? CupertinoIcons.eye : CupertinoIcons.eye_slash,
                    color: textColor.withValues(alpha: 0.65),
                    size: 19,
                  ),
                  onPressed: () => setState(() => _obscureKey = !_obscureKey),
                ),
              ),
              const SizedBox(height: 10),

              if (_provider == AiProvider.openAiCompatible) ...[
                _fieldLabel('Base URL', textColor),
                _glassTextField(
                  controller: _baseUrlCtrl,
                  hint: 'https://api.openai.com/v1',
                  textColor: textColor,
                ),
                const SizedBox(height: 10),
              ],

              _fieldLabel('Модель', textColor),
              _glassTextField(
                controller: _modelCtrl,
                hint: _provider == AiProvider.geminiNative ? 'gemini-2.5-flash' : 'gpt-4o-mini',
                textColor: textColor,
              ),
              const SizedBox(height: 10),

              _fieldLabel('Системный промпт', textColor),
              _glassTextField(
                controller: _sysPromptCtrl,
                hint: 'Инструкция для AI...',
                maxLines: 2,
                textColor: textColor,
              ),
              const SizedBox(height: 16),

              // Слайдер интенсивности Liquid Glass (ключевая фишка iOS 27)
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    'Liquid Glass',
                    style: TextStyle(color: textColor, fontSize: 14, fontWeight: FontWeight.w600),
                  ),
                  Text(
                    _glassIntensity < 0.3
                        ? 'Прозрачное'
                        : (_glassIntensity > 0.7 ? 'Тонированное' : 'Баланс'),
                    style: TextStyle(color: textColor.withValues(alpha: 0.65), fontSize: 12.5),
                  ),
                ],
              ),
              Slider(
                value: _glassIntensity,
                min: 0.0,
                max: 1.0,
                activeColor: const Color(0xFF0A84FF),
                onChanged: (v) => setState(() => _glassIntensity = v),
              ),

              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text('Тёмная тема', style: TextStyle(color: textColor, fontSize: 14, fontWeight: FontWeight.w600)),
                  CupertinoSwitch(
                    value: _darkMode,
                    onChanged: (v) => setState(() => _darkMode = v),
                  ),
                ],
              ),
              const SizedBox(height: 18),

              SizedBox(
                width: double.infinity,
                child: CupertinoButton(
                  color: const Color(0xFF0A84FF),
                  borderRadius: BorderRadius.circular(20),
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  onPressed: () async {
                    final updated = AppConfig(
                      provider: _provider,
                      apiKey: _apiKeyCtrl.text,
                      baseUrl: _baseUrlCtrl.text,
                      model: _modelCtrl.text,
                      systemPrompt: _sysPromptCtrl.text,
                      glassIntensity: _glassIntensity,
                      darkMode: _darkMode,
                    );
                    await widget.onSaved(updated);
                    if (context.mounted) Navigator.of(context).pop();
                  },
                  child: const Text('Сохранить', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w600)),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _fieldLabel(String label, Color textColor) => Padding(
        padding: const EdgeInsets.only(bottom: 5, left: 4),
        child: Text(label, style: TextStyle(color: textColor.withValues(alpha: 0.72), fontSize: 12.5)),
      );

  Widget _glassTextField({
    required TextEditingController controller,
    required String hint,
    required Color textColor,
    bool obscure = false,
    int maxLines = 1,
    Widget? suffix,
  }) {
    return Container(
      decoration: BoxDecoration(
        color: _darkMode ? Colors.black.withValues(alpha: 0.25) : Colors.black.withValues(alpha: 0.05),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: textColor.withValues(alpha: 0.12)),
      ),
      child: TextField(
        controller: controller,
        obscureText: obscure,
        maxLines: maxLines,
        style: TextStyle(color: textColor, fontSize: 14.5),
        decoration: InputDecoration(
          hintText: hint,
          hintStyle: TextStyle(color: textColor.withValues(alpha: 0.4)),
          contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          border: InputBorder.none,
          suffixIcon: suffix,
        ),
      ),
    );
  }
}
