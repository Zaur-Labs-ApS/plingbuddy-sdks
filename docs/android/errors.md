---
description: "How the PlingBuddy Android SDK reports errors without throwing: the log, the error listener, and every error code with what to do about it."
---

# Errors

Nothing throws, so the SDK can't crash your app. Every call returns, and every error goes to the log under the tag `plingbuddy`, and to a listener:

```kotlin title="Kotlin"
PlingBuddy.setErrorListener { error -> Log.w("app", "PlingBuddy ${error.code}: ${error.message}") }
```

The listener is called on the main thread. Set it before `initialize`: errors reported before it's set aren't kept for it. `null` removes it.

A `PlingBuddyError` has a `code`, a `message`, the `field` it concerns if any, and `transient`.

Nothing is logged when registering succeeds. To check that a device registered, see [Check that it works](setup.md#check-that-it-works).

--8<-- "docs/snippets/error-codes.md"
