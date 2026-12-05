# Errors

Nothing throws, so the SDK can't crash your app. Every call returns, and every error goes to the log under the tag `plingbuddy`, and to a listener:

```kotlin title="Kotlin"
PlingBuddy.setErrorListener { error -> Log.w("app", "PlingBuddy ${error.code}: ${error.message}") }
```

A `PlingBuddyError` has a `code`, a `message`, the `field` it concerns if any, and `transient`.

--8<-- "docs/snippets/error-codes.md"
