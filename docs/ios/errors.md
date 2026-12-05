# Errors

Nothing throws, so the SDK can't crash your app. Every call returns, and every error goes to the log (subsystem `dk.zaur.plingbuddy`) and to a listener:

```swift title="Swift"
PlingBuddy.setErrorListener { error in
  print("PlingBuddy \(error.code): \(error.message)")
}
```

The listener is called on the main thread. Set it before `initialize`: errors reported before it's set aren't kept for it. `nil` removes it.

A `PlingBuddyError` has a `code`, a `message`, the `field` it concerns if any, and `transient`.

--8<-- "docs/snippets/error-codes.md"
