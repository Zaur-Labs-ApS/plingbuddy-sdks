---
description: "How the PlingBuddy Flutter plugin reports errors without throwing, through FlutterError.onError, and every error code with what to do about it."
---

# Errors

Nothing throws, so the SDK can't crash your app. Every call returns, and every error goes to `FlutterError.onError` with `library == 'plingbuddy'`, as a `PlingBuddyError` with a `code`, a `message`, the `field` it concerns if any, and `transient`.

Transient errors are reported as `silent`, so by default they're only printed in debug builds. Everything else is reported normally.

--8<-- "docs/snippets/error-codes.md"

On web and desktop, the plugin itself reports `unsupported_platform` for every call.

A few failures that aren't the SDK's arrive with `library == 'plingbuddy'` as other exception types: a `PlatformException` when the native side refuses a call (`not_implemented`, `malformed_arguments`, for example after updating the plugin without rebuilding the app), or a `MissingPluginException` when the plugin isn't registered. Check `is PlingBuddyError` before reading `code`, as the example below does.

## Acting on errors

To act on the errors yourself, wrap the handler that is already set, so a crash reporter that installed its own still gets every report. Set this after the crash reporter's setup and before `PlingBuddy.initialize`: an error goes to the handler set when it's reported.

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
