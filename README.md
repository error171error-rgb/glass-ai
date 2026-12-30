# stillA proj — Flutter (Dart) + Android Java в стиле iOS 27 Liquid Glass

Приложение для Android с вводом своего API-ключа и тремя режимами:
1. **Обычный чат** — OpenAI-совместимые API (OpenAI, OpenRouter, DeepSeek, Groq, локальный Ollama) и нативный Gemini API.
2. **Агентный режим** — многошаговое выполнение задач с инструментами (`calculate`, `get_current_time`, `save_note`, `list_notes`, `http_get`) и раскрывающимися карточками шагов.
3. **Use Device** — управление Android через нативный Java-мост `MethodChannel('com.ios27.ai/device')`: батарея, фонарик, громкость, разделы настроек, запуск приложений/URL, будильник, набор номера, черновик SMS и буфер обмена (чувствительные команды запрашивают подтверждение).

## Быстрый запуск на Android

```bash
flutter create --org com.ios27 --project-name ios27_ai_glass glass_ai_app
cd glass_ai_app
```

Скопируйте файлы из этого архива поверх созданного проекта:
- `pubspec.yaml`
- `lib/main.dart`
- `android/app/src/main/AndroidManifest.xml`
- `android/app/src/main/java/com/ios27/ai/MainActivity.java`

Если в созданном проекте есть `android/app/src/main/kotlin/.../MainActivity.kt`, удалите его, чтобы Android использовал `MainActivity.java`.

Затем выполните:
```bash
flutter pub get
flutter run
```
