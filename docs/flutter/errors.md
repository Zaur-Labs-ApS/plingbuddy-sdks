# Errors

Nothing throws, so the SDK can't crash your app. Every call returns, and every error goes to `FlutterError.onError` with `library == 'plingbuddy'`, as a `PlingBuddyError` with a `code`, a `message`, the `field` it concerns if any, and `transient`.

Transient errors are reported as `silent`, so by default they're only printed in debug builds. Everything else is reported normally.

--8<-- "docs/snippets/error-codes.md"

On web and desktop, the plugin itself reports `unsupported_platform` for every call.

## Acting on errors

To act on the errors yourself, wrap the handler that is already set, so a crash reporter that installed its own still gets every report. Set this after the crash reporter's setup:

```dart title="Dart"
final previousOnError = FlutterError.onError;
FlutterError.onError = (details) {
  if (details.library == 'plingbuddy' && !details.silent) {
    final error = details.exception;
    // E.g. error is PlingBuddyError && error.code == 'invalid_application'.
  }
  previousOnError?.call(details);
};
```
