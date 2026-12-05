"""Writes the conformance scenarios, spec/conformance/*.json, which both native SDKs run.

This script is their source: change a scenario here, then run it and commit both.

    python3 spec/conformance/generate_scenarios.py           # rewrites the JSON files next to it
    python3 spec/conformance/generate_scenarios.py --check   # fails if they differ from what it writes

CI runs --check, so a JSON file edited by hand fails the build. The format is in
spec/conformance/README.md.
"""

import json
import pathlib
import sys
import tempfile

DIRECTORY = pathlib.Path(__file__).resolve().parent
APP = "app-1"
PRODUCTION = "https://app.plingbuddy.com/"
EARLIER = "2026-10-01T09:00:00.000Z"
NOTIFICATION_ID = "6f1c2b3a-4d5e-4f60-8a7b-9c0d1e2f3a4b"
LOCALE = {"language": "da-DK", "region": "DK", "timezone": "Europe/Copenhagen"}


def accepted_state(**fields):
    """A `given.state` for an installation the backend accepted: app-1 in production, revision 1, anonymous. `fields` override or add keys."""
    state = {
        "applicationId": APP,
        "baseUrl": PRODUCTION,
        "installationId": "<installation 1>",
        "installationSecret": "<secret 1>",
        "revision": 1,
        "accepted": True,
        "externalId": None,
    }
    state.update(fields)
    return state


def call(operation, **arguments):
    """A `when` step that calls the public API `operation` with the bridge's `arguments`; `initialize` gets app-1 unless one is given."""
    step = {"call": operation}
    if operation == "initialize":
        arguments = {"applicationId": APP, **arguments}
    if arguments:
        step["arguments"] = arguments
    return step


def put(revision=None, installation=1, absent=None, authorization="unchecked", url=None, **body):
    """An expected `PUT` in `then.puts`.

    installation: N for the `<installation N>` placeholder it must go to. revision: the expected revision, unchecked when None.
    body: top-level keys the body must have, each equal (a nested object such as recipient as a whole); other keys aren't checked.
    absent: top-level keys that must be missing.
    authorization: the expected identity token, None for no header; the default "unchecked" leaves the header unchecked.
    url: the full URL it must go to, unchecked when None.
    """
    entry = {"installation": f"<installation {installation}>"}
    if revision is not None:
        entry["revision"] = revision
    if body:
        entry["body"] = body
    if absent:
        entry["absent"] = absent
    if authorization != "unchecked":
        entry["authorization"] = authorization
    if url:
        entry["url"] = url
    return entry


def delete(installation=1, secret=None, authorization="unchecked"):
    """An expected `delete-recipient` request in `then.deletes`.

    installation: N for the `<installation N>` placeholder it must go to. secret: N for the `<secret N>` its body must carry, the same N
    as the installation when None; the body must be exactly app-1's application id and that secret.
    authorization: the expected identity token, None for no header; the default "unchecked" leaves the header unchecked.
    """
    entry = {
        "installation": f"<installation {installation}>",
        "body": {"application_id": APP, "installation_secret": f"<secret {secret or installation}>"},
    }
    if authorization != "unchecked":
        entry["authorization"] = authorization
    return entry


def answer(request, status=None, times=None, body=None, headers=None, error=None, hold=None):
    """A scripted backend answer in `given.backend.answers` or a `backend` step, for the next `times` (default 1) requests of kind `request` (`put`, `delete`, `notifications`, `devices`).

    status and body: the answer, or error: a transport failure such as "timeout" instead. headers: response headers, such as Retry-After.
    hold: the request waits unanswered until a `release` step. Without status or error, the fake backend's model answers.
    """
    entry = {"request": request}
    if status is not None:
        entry["status"] = status
    if error is not None:
        entry["error"] = error
    if body is not None:
        entry["body"] = body
    if headers is not None:
        entry["headers"] = headers
    if times is not None:
        entry["times"] = times
    if hold:
        entry["hold"] = True
    return entry


def device_event(event_type):
    """A device event body of `event_type`, as the SDK queues it, at a fixed earlier time."""
    return {"event_type": event_type, "occurred_at": EARLIER}


def notification_event():
    """A `received` notification event body for the fixed notification id, at a fixed earlier time."""
    return {"notification_id": NOTIFICATION_ID, "event_type": "received", "occurred_at": EARLIER}


def queued(endpoint, installation, event, repeat=None):
    """A `given.queue` entry: `event` waiting for `endpoint`, stamped with `installation` (a placeholder or None), `repeat` times."""
    entry = {"endpoint": endpoint, "installation": installation, "event": event}
    if repeat:
        entry["repeat"] = repeat
    return entry


def events(endpoint, installation=1, types=None, count=None):
    """An expected events request in `then.events` to `endpoint` for `<installation N>`: with these event `types` in order, or `count` events."""
    entry = {"endpoint": endpoint, "installation": f"<installation {installation}>"}
    if types is not None:
        entry["types"] = types
    if count is not None:
        entry["count"] = count
    return entry


def scenario(name, rule, when, then, given=None, platforms=None):
    """One scenario: its unique `name`, the business `rule` it states, the `given` starting point, the `when` steps and the `then` expectations. `platforms` limits it to `android` or `ios`."""
    entry = {"name": name, "rule": rule}
    if platforms:
        entry["platforms"] = platforms
    entry["given"] = given or {}
    entry["when"] = when
    entry["then"] = then
    return entry


ANONYMOUS_BODY = {"application_id": APP, "external_id": None, "provider_token": None, "is_subscribed": False}

files = {}

files["anonymous"] = [
    scenario(
        "anonymous-first-launch-sends-one-put",
        "A first launch without a user sends one PUT for a new installation, with a null external id and no push token without permission.",
        [call("initialize")],
        {
            "puts": [put(1, absent=["recipient"], **ANONYMOUS_BODY, installation_secret="<secret 1>", app_version="1.2.3", operating_system_version="15", device_properties={})],
            "state": {"installationId": "<installation 1>", "revision": 1, "accepted": True, "externalId": None},
            "errors": [],
        },
    ),
    scenario(
        "a-relaunch-keeps-the-installation",
        "A relaunch keeps the installation and its secret, and checks in with the next revision.",
        [call("initialize"), {"lifecycle": "relaunch"}, call("initialize")],
        {"puts": [put(1, installation_secret="<secret 1>"), put(2, absent=["recipient"], installation_secret="<secret 1>")]},
    ),
    scenario(
        "tags-set-before-logout-are-still-sent",
        "Tags an anonymous user set are sent, and logging out while anonymous sends nothing more.",
        [call("initialize"), call("setTags", tags={"plan": "pro"}), call("logout")],
        {"puts": [put(1), put(2, external_id=None, recipient={"tags": {"plan": "pro"}})], "state": {"externalId": None}},
    ),
    scenario(
        "login-from-anonymous-resends-the-record",
        "Signing in from anonymous sends the whole record again, because the device may move to a recipient that lacks it.",
        [call("initialize", recipientData={"email": "a@example.com"}), call("login", externalId="user-1")],
        {
            "puts": [
                put(1, external_id=None, recipient={"email": "a@example.com"}),
                put(2, external_id="user-1", recipient={"email": "a@example.com"}),
            ],
            "state": {"externalId": "user-1"},
        },
    ),
    scenario(
        "logout-while-anonymous-changes-nothing",
        "Logging out while anonymous changes nothing and sends nothing.",
        [call("initialize"), call("logout")],
        {"puts": [put(1)], "errors": []},
    ),
]

USER_Y = accepted_state(externalId="user-y", recipient={"email": "y@example.com", "tags": {"plan": "pro"}})

files["users"] = [
    scenario(
        "initialize-with-another-user-sends-only-the-new-users-data",
        "initialize with a user other than the stored one is a user switch: one PUT with the new user and their data, and none of the old user's.",
        [call("initialize", externalId="user-x", recipientData={"email": "x@example.com"})],
        {"puts": [put(2, external_id="user-x", recipient={"email": "x@example.com"})], "state": {"externalId": "user-x"}},
        given={"state": USER_Y},
    ),
    scenario(
        "a-user-switch-sends-none-of-the-old-users-data",
        "Logging in as another user clears the record, because it belonged to the previous user.",
        [call("initialize"), call("login", externalId="user-x")],
        {"puts": [put(2, external_id="user-y", absent=["recipient"]), put(3, external_id="user-x", absent=["recipient"])]},
        given={"state": USER_Y},
    ),
    scenario(
        "logout-from-a-user-sends-a-null-external-id",
        "Logging out from a signed-in user sends a null external id and none of the user's data.",
        [call("initialize"), call("logout")],
        {"puts": [put(2, external_id="user-y"), put(3, external_id=None, absent=["recipient"])], "state": {"externalId": None}},
        given={"state": USER_Y},
    ),
    scenario(
        "initialize-without-an-external-id-keeps-the-user",
        "initialize with a null external id keeps the stored user.",
        [call("initialize")],
        {"puts": [put(2, external_id="user-y", absent=["recipient"])], "state": {"externalId": "user-y"}},
        given={"state": USER_Y},
    ),
    scenario(
        "initialize-with-the-stored-user-and-data-sends-no-data",
        "initialize with the stored user and unchanged recipient data only checks in.",
        [call("initialize", externalId="user-y", recipientData={"email": "y@example.com"})],
        {"puts": [put(2, external_id="user-y", absent=["recipient"])]},
        given={"state": USER_Y},
    ),
    scenario(
        "login-as-the-stored-user-sends-nothing-new",
        "Logging in as the user who is already stored sends nothing more.",
        [call("initialize"), call("login", externalId="user-y")],
        {"puts": [put(2, external_id="user-y")]},
        given={"state": USER_Y},
    ),
    scenario(
        "a-login-back-after-an-unanswered-logout-is-sent",
        "A logout the backend stored but whose answers were lost may have moved the device to a new anonymous recipient, so logging back in as the last accepted user is still sent.",
        [
            call("initialize"),
            {"backend": {"answers": [answer("put", error="committed_then_network", times=3)]}},
            call("logout"),
            {"advance": 500},
            {"advance": 2000},
            call("login", externalId="user-x"),
        ],
        {
            "puts": [put(2, external_id="user-x"), put(3, external_id=None), put(3, external_id=None), put(3, external_id=None), put(4, external_id="user-x")],
            "state": {"externalId": "user-x"},
            "errors": [{"code": "unreachable"}],
        },
        given={"state": accepted_state(externalId="user-x")},
    ),
]

ANONYMOUS_WITH_TAGS = accepted_state(recipient={"tags": {"plan": "pro", "beta": "true"}, "email": "a@example.com"})

files["recipient-data"] = [
    scenario(
        "the-same-recipient-data-is-sent-once",
        "An app that passes the same recipient data at every launch sends it once.",
        [
            call("initialize", recipientData={"email": "a@example.com"}),
            {"lifecycle": "relaunch"},
            call("initialize", recipientData={"email": "a@example.com"}),
        ],
        {"puts": [put(1, recipient={"email": "a@example.com"}), put(2, absent=["recipient"])]},
    ),
    scenario(
        "set-tags-with-an-unchanged-value-is-sent",
        "setTags always sends its keys, even unchanged, because another device of the user may have changed them.",
        [call("initialize"), call("setTags", tags={"plan": "pro"})],
        {"puts": [put(2, absent=["recipient"]), put(3, recipient={"tags": {"plan": "pro"}})]},
        given={"state": ANONYMOUS_WITH_TAGS},
    ),
    scenario(
        "set-recipient-data-with-an-unchanged-value-is-sent",
        "setRecipientData always sends the fields it's given, even unchanged.",
        [call("initialize"), call("setRecipientData", email="a@example.com")],
        {"puts": [put(2, absent=["recipient"]), put(3, recipient={"email": "a@example.com"})]},
        given={"state": ANONYMOUS_WITH_TAGS},
    ),
    scenario(
        "an-app-set-country-beats-the-device-region",
        "With the locale switch on, the device fills in only the fields the app hasn't set.",
        [call("initialize", fetchLocaleAndTimezone=True, recipientData={"country": "se"})],
        {"puts": [put(1, recipient={"country": "SE", "language": "da-DK", "timezone": "Europe/Copenhagen"})]},
        given={"platform": {"locale": LOCALE}},
    ),
    scenario(
        "a-device-without-a-region-sends-no-country",
        "A value the device can't detect is left out, never sent as an empty string, which would clear it.",
        [call("initialize", fetchLocaleAndTimezone=True)],
        {"puts": [put(1, recipient={"language": "en", "timezone": "UTC"})]},
        given={"platform": {"locale": {"language": "en", "timezone": "UTC"}}},
    ),
    scenario(
        "a-blank-device-value-is-left-out",
        "A blank or whitespace language, region or time zone from the device counts as not detected, so it's left out rather than clearing the field.",
        [call("initialize", fetchLocaleAndTimezone=True)],
        {"puts": [put(1, absent=["recipient"])]},
        given={"platform": {"locale": {"language": " ", "region": "", "timezone": "  "}}},
    ),
    scenario(
        "the-device-locale-is-sent-on-every-put",
        "With the locale switch on, the device's language, region and time zone go with every PUT, a check-in included.",
        [
            call("initialize", fetchLocaleAndTimezone=True),
            {"lifecycle": "relaunch"},
            call("initialize", fetchLocaleAndTimezone=True),
        ],
        {
            "puts": [
                put(1, recipient={"country": "DK", "language": "da-DK", "timezone": "Europe/Copenhagen"}),
                put(2, recipient={"country": "DK", "language": "da-DK", "timezone": "Europe/Copenhagen"}),
            ]
        },
        given={"platform": {"locale": LOCALE}},
    ),
    scenario(
        "the-device-locale-is-not-sent-without-the-switch",
        "Without the locale switch, the device's language, region and time zone aren't sent.",
        [call("initialize")],
        {"puts": [put(1, absent=["recipient"])]},
        given={"platform": {"locale": LOCALE}},
    ),
    scenario(
        "a-removed-tag-is-sent-as-null",
        "removeTags sends the removed keys as null, and no others.",
        [call("initialize"), call("removeTags", keys=["beta"])],
        {"puts": [put(2), put(3, recipient={"tags": {"beta": None}})]},
        given={"state": ANONYMOUS_WITH_TAGS},
    ),
    scenario(
        "clearing-an-app-language-gives-it-back-to-the-device",
        "With the locale switch on, clearing a language the app set sends the device's language again.",
        [
            call("initialize", fetchLocaleAndTimezone=True, recipientData={"language": "en"}),
            call("setRecipientData", language=""),
        ],
        {
            "puts": [
                put(1, recipient={"country": "DK", "language": "en", "timezone": "Europe/Copenhagen"}),
                put(2, recipient={"country": "DK", "language": "da-DK", "timezone": "Europe/Copenhagen"}),
            ]
        },
        given={"platform": {"locale": LOCALE}},
    ),
    scenario(
        "an-empty-string-clears-a-field-once",
        "An empty string clears a field: it's sent once, and not again on later check-ins.",
        [call("initialize"), call("setRecipientData", email=""), {"lifecycle": "relaunch"}, call("initialize")],
        {"puts": [put(2), put(3, recipient={"email": ""}), put(4, absent=["recipient"])]},
        given={"state": ANONYMOUS_WITH_TAGS},
    ),
    scenario(
        "the-country-is-upper-cased",
        "A country is sent upper-cased, the only form the backend takes.",
        [call("initialize", recipientData={"country": "dk"})],
        {"puts": [put(1, recipient={"country": "DK"})]},
    ),
    scenario(
        "metadata-sends-only-the-changed-keys",
        "Metadata is sent as the keys that changed; the backend merges it.",
        [call("initialize", recipientData={"metadata": {"a": 1}}), call("setRecipientData", metadata={"b": 2})],
        {"puts": [put(1, recipient={"metadata": {"a": 1}}), put(2, recipient={"metadata": {"b": 2}})]},
    ),
    scenario(
        "device-properties-are-sent-in-full-on-every-put",
        "The device properties are stored and sent in full on every PUT, and setDeviceProperties replaces them.",
        [
            call("initialize", deviceProperties={"model": "Pixel 9"}),
            {"lifecycle": "relaunch"},
            call("initialize"),
            call("setDeviceProperties", properties={"model": "Pixel 10"}),
        ],
        {
            "puts": [
                put(1, device_properties={"model": "Pixel 9"}),
                put(2, device_properties={"model": "Pixel 9"}),
                put(3, device_properties={"model": "Pixel 10"}),
            ]
        },
    ),
]

ANONYMOUS_REQUIRED = accepted_state(recipient={"email": "a@example.com", "notification_preference": "required"})

files["notification-preference"] = [
    scenario(
        "the-notification-preference-is-sent-when-set",
        "setNotificationPreference and setRecipientData send the user's notification preference under recipient.",
        [
            call("initialize"),
            call("setNotificationPreference", preference="required"),
            call("setRecipientData", notificationPreference="all"),
        ],
        {
            "puts": [
                put(1, absent=["recipient"]),
                put(2, recipient={"notification_preference": "required"}),
                put(3, recipient={"notification_preference": "all"}),
            ],
            "errors": [],
        },
    ),
    scenario(
        "a-login-from-anonymous-never-sends-the-preference",
        "A login from anonymous resends the record without the notification preference, sent or not, so an existing user keeps the one the backend has for them.",
        [
            call("initialize"),
            {"together": [call("setNotificationPreference", preference="all"), call("login", externalId="user-1")]},
            {"lifecycle": "relaunch"},
            call("initialize"),
        ],
        {
            "puts": [
                put(2, absent=["recipient"]),
                put(3, external_id="user-1", recipient={"email": "a@example.com"}),
                put(4, external_id="user-1", absent=["recipient"]),
            ],
        },
        given={"state": ANONYMOUS_REQUIRED},
    ),
    scenario(
        "a-preference-set-with-or-after-the-login-is-sent-with-the-user",
        "A notification preference passed with the user to initialize, or set after login, goes with that user, and a logout doesn't send it again.",
        [
            call("initialize", externalId="user-1", recipientData={"notificationPreference": "required"}),
            call("logout"),
            {"together": [call("login", externalId="user-2"), call("setNotificationPreference", preference="all")]},
        ],
        {
            "puts": [
                put(1, external_id="user-1", recipient={"notification_preference": "required"}),
                put(2, external_id=None, absent=["recipient"]),
                put(3, external_id="user-2", recipient={"notification_preference": "all"}),
            ],
        },
    ),
    scenario(
        "initialize-sends-its-preference-again-after-a-login",
        "A notification preference passed to initialize is sent for whoever is signed in: after a login from anonymous dropped it, the next initialize that passes it sends it for the user.",
        [
            call("initialize", recipientData={"notificationPreference": "required"}),
            call("login", externalId="user-1"),
            {"lifecycle": "relaunch"},
            call("initialize", recipientData={"notificationPreference": "required"}),
        ],
        {
            "puts": [
                put(1, external_id=None, recipient={"notification_preference": "required"}),
                put(2, external_id="user-1", absent=["recipient"]),
                put(3, external_id="user-1", recipient={"notification_preference": "required"}),
            ],
        },
    ),
    scenario(
        "a-refused-preference-is-reported-by-its-api-name",
        "A 400 on notification_preference drops it, reports field_refused naming notificationPreference, and sends the rest again right away.",
        [call("initialize", recipientData={"email": "a@example.com", "notificationPreference": "required"})],
        {
            "puts": [
                put(1, recipient={"email": "a@example.com", "notification_preference": "required"}),
                put(2, recipient={"email": "a@example.com"}),
            ],
            "errors": [{"code": "field_refused", "field": "notificationPreference"}],
        },
        given={"backend": {"answers": [answer("put", 400, body={"recipient": {"notification_preference": ['"maybe" is not a valid choice.']}})]}},
    ),
    scenario(
        "a-recreated-installation-gets-the-preference-again",
        "A 201 for an installation accepted before sends the notification preference again with the rest of the record.",
        [call("initialize")],
        {"puts": [put(2, absent=["recipient"]), put(3, recipient={"email": "a@example.com", "notification_preference": "required"})]},
        given={"state": ANONYMOUS_REQUIRED, "backend": {"answers": [answer("put", 201)]}},
    ),
]

LONG_256 = "a" * 256
EMOJI = "\U0001F600"
too_many_tags = {f"tag-{index}": "x" for index in range(101)}
hundred_tags = {f"tag-{index}": "x" for index in range(100)}

files["validation"] = [
    scenario(
        "invalid-app-data-is-reported-and-never-stored",
        "Data that breaks a data rule is reported as invalid_argument naming the field, and nothing of that call is stored or sent.",
        [
            call("initialize"),
            call("setTags", tags={"": "x"}),
            call("setTags", tags={"plan": LONG_256}),
            call("setTags", tags={"k" * 65: "x"}),
            call("setTags", tags={"plan": "a\u0000b"}),
            call("setTags", tags={"big": 1000000000000000}),
            call("setTags", tags=too_many_tags),
            call("setRecipientData", email="not-an-email"),
            call("setRecipientData", email="a@example.com\n"),
            call("setRecipientData", email="a\u00a0b@example.com"),
            call("setRecipientData", country="DNK"),
            call("setRecipientData", email="a@example.com", metadata={"note": "a\u0000b"}),
            call("setDeviceProperties", properties={"nested": {"note": "a\u0000b"}}),
            call("login", externalId=" user-1"),
            call("login", externalId=""),
            call("login", externalId=LONG_256),
        ],
        {
            "puts": [put(1)],
            "errors": [
                {"code": "invalid_argument", "field": "tags"},
                {"code": "invalid_argument", "field": "tags"},
                {"code": "invalid_argument", "field": "tags"},
                {"code": "invalid_argument", "field": "tags"},
                {"code": "invalid_argument", "field": "tags"},
                {"code": "invalid_argument", "field": "tags"},
                {"code": "invalid_argument", "field": "email"},
                {"code": "invalid_argument", "field": "email"},
                {"code": "invalid_argument", "field": "email"},
                {"code": "invalid_argument", "field": "country"},
                {"code": "invalid_argument", "field": "metadata"},
                {"code": "invalid_argument", "field": "deviceProperties"},
                {"code": "invalid_argument", "field": "externalId"},
                {"code": "invalid_argument", "field": "externalId"},
                {"code": "invalid_argument", "field": "externalId"},
            ],
            "state": {"externalId": None},
        },
    ),
    scenario(
        "a-public-http-base-url-is-refused",
        "A base URL that would send credentials over cleartext to a public host is refused, and nothing is sent.",
        [call("initialize", baseUrl="http://example.com/")],
        {"puts": [], "errors": [{"code": "invalid_argument", "field": "baseUrl"}]},
    ),
    scenario(
        "lengths-are-counted-in-code-points",
        "Lengths are counted in Unicode code points, as the backend counts them, so emoji count once.",
        [
            call("initialize"),
            call("setTags", tags={EMOJI * 64: EMOJI * 255}),
            call("setTags", tags={"plan": EMOJI * 256}),
        ],
        {
            "puts": [put(1), put(2, recipient={"tags": {EMOJI * 64: EMOJI * 255}})],
            "errors": [{"code": "invalid_argument", "field": "tags"}],
        },
    ),
    scenario(
        "a-hundred-tags-are-accepted",
        "A record may hold 100 tags with a value.",
        [call("initialize"), call("setTags", tags=hundred_tags)],
        {"puts": [put(1), put(2, recipient={"tags": hundred_tags})], "errors": []},
    ),
    scenario(
        "numbers-and-bools-are-tag-values",
        "A tag value may be a string, a finite number below 10^15, or a bool.",
        [call("initialize"), call("setTags", tags={"level": 3, "ratio": 0.5, "big": 999999999999999, "beta": True})],
        {"puts": [put(1), put(2, recipient={"tags": {"level": 3, "ratio": 0.5, "big": 999999999999999, "beta": True}})], "errors": []},
    ),
    scenario(
        "operations-before-initialize-keep-nothing",
        "Before the first initialize every operation reports not_initialized, answers its default and keeps nothing.",
        [
            call("login", externalId="user-1"),
            call("askForPermission"),
            call("permissionStatus"),
            call("pushToken"),
            call("setTags", tags={"plan": "pro"}),
            call("initialize"),
        ],
        {
            "puts": [put(1, external_id=None, absent=["recipient"])],
            "results": {"1": False, "2": "notDetermined", "3": None},
            "errors": [
                {"code": "not_initialized"},
                {"code": "not_initialized"},
                {"code": "not_initialized"},
                {"code": "not_initialized"},
                {"code": "not_initialized"},
            ],
        },
    ),
]

files["refusals"] = [
    scenario(
        "a-refused-recipient-field-is-dropped",
        "A 400 on a recipient field the PUT carried drops that field, reports it, and sends the rest again right away.",
        [call("initialize", recipientData={"email": "a@example.com", "language": "da"})],
        {
            "puts": [
                put(1, recipient={"email": "a@example.com", "language": "da"}),
                put(2, recipient={"language": "da"}),
            ],
            "errors": [{"code": "field_refused", "field": "email"}],
            "state": {"accepted": True},
        },
        given={"backend": {"answers": [answer("put", 400, body={"recipient": {"email": ["Enter a valid email address."]}})]}},
    ),
    scenario(
        "refused-device-properties-are-dropped",
        "A 400 on device_properties drops the device properties, reports it, and sends the rest again right away.",
        [call("initialize", deviceProperties={"model": "Pixel 9"})],
        {
            "puts": [put(1, device_properties={"model": "Pixel 9"}), put(2, device_properties={})],
            "errors": [{"code": "field_refused", "field": "deviceProperties"}],
        },
        given={"backend": {"answers": [answer("put", 400, body={"device_properties": ["Invalid."]})]}},
    ),
    scenario(
        "a-recipient-refusal-naming-no-sent-field-stops-the-sync",
        "A 400 under recipient that names no field the PUT carried reports the carried fields as possibly wrong and stops until the next initialize.",
        [
            call("initialize", recipientData={"email": "a@example.com"}),
            {"advance": 3600000},
            {"expect": {"putCount": 1}},
            call("initialize"),
        ],
        {
            "puts": [put(1, recipient={"email": "a@example.com"}), put(2, recipient={"email": "a@example.com"})],
            "errors": [{"code": "field_refused", "field": "email"}, {"code": "request_refused"}],
        },
        given={"backend": {"answers": [answer("put", 400, body={"recipient": {"non_field_errors": ["Invalid."]}})]}},
    ),
    scenario(
        "a-refused-external-id-keeps-the-previous-user",
        "A 400 on external_id reverts to the last accepted user and clears what was set for the refused one, so none of it reaches the previous user's recipient.",
        [
            call("initialize"),
            {"backend": {"answers": [answer("put", 400, body={"external_id": ["Invalid."]})]}},
            {"together": [call("login", externalId="user-x"), call("setRecipientData", email="x@example.com")]},
            {"lifecycle": "background"},
            {"lifecycle": "foreground"},
        ],
        {
            "puts": [put(2, external_id="user-y"), put(3, external_id="user-x", recipient={"email": "x@example.com"})],
            "errors": [{"code": "external_id_refused", "field": "externalId"}],
            "state": {"externalId": "user-y"},
        },
        given={"state": USER_Y},
    ),
    scenario(
        "an-unknown-application-stops-the-sync-until-initialize",
        "A 400 on application_id is a configuration error: reported, not caught up, and tried again only at the next initialize.",
        [call("initialize"), {"advance": 3600000}, {"expect": {"putCount": 1}}, call("initialize")],
        {
            "puts": [put(1), put(2)],
            "errors": [{"code": "invalid_application"}],
            "state": {"accepted": True},
        },
        given={"backend": {"answers": [answer("put", 400, body={"application_id": ["Invalid pk."]})]}},
    ),
    scenario(
        "any-other-refusal-stops-the-sync-until-initialize",
        "Any other 400 is an SDK bug: reported, and the sync stops until the next initialize.",
        [call("initialize"), {"advance": 3600000}],
        {"puts": [put(1)], "errors": [{"code": "request_refused"}]},
        given={"backend": {"answers": [answer("put", 400, body={"provider": ["Invalid."]})]}},
    ),
    scenario(
        "a-redirect-is-refused-and-stops-the-sync",
        "A PUT is never sent on to another URL: a 3xx is reported as request_refused and the sync stops until the next initialize.",
        [call("initialize"), {"advance": 3600000}],
        {"puts": [put(1)], "errors": [{"code": "request_refused"}]},
        given={"backend": {"answers": [answer("put", 302, headers={"Location": "https://elsewhere.example.org/"})]}},
    ),
    scenario(
        "a-refusal-without-a-json-body-stops-the-sync",
        "A 400 whose body isn't JSON names no field, so it's handled like any other refusal.",
        [call("initialize"), {"advance": 3600000}],
        {"puts": [put(1)], "errors": [{"code": "request_refused"}]},
        given={"backend": {"answers": [answer("put", 400, body="<html>Bad Request</html>")]}},
    ),
]

files["refusals"] += [
    scenario(
        "a-refused-external-id-keeps-a-later-login",
        "A refusal only undoes what it refused: a login made while the refused request was in flight is kept and sent.",
        [
            call("initialize"),
            {"backend": {"answers": [answer("put", 400, body={"external_id": ["Invalid."]}, hold=True)]}},
            call("login", externalId="user-x"),
            call("login", externalId="user-z"),
            call("setTags", tags={"plan": "pro"}),
            {"release": True},
        ],
        {
            "puts": [put(2, external_id="user-y"), put(3, external_id="user-x"), put(4, external_id="user-z", recipient={"tags": {"plan": "pro"}})],
            "errors": [{"code": "external_id_refused", "field": "externalId"}],
            "state": {"externalId": "user-z"},
        },
        given={"state": USER_Y},
    ),
    scenario(
        "a-refused-field-keeps-a-value-set-again-since",
        "A refused field is dropped only if the app didn't set it again while the request was in flight.",
        [
            call("initialize"),
            {"backend": {"answers": [answer("put", 400, body={"recipient": {"email": ["Enter a valid email address."]}}, hold=True)]}},
            call("setRecipientData", email="a@example.com"),
            call("setRecipientData", email="b@example.com"),
            {"release": True},
        ],
        {
            "puts": [put(2), put(3, recipient={"email": "a@example.com"}), put(4, recipient={"email": "b@example.com"})],
            "errors": [{"code": "field_refused", "field": "email"}],
        },
        given={"state": accepted_state()},
    ),
    scenario(
        "an-unexpected-answer-is-caught-up",
        "An answer the spec doesn't name, such as a 418, is reported as server_error and sent again by the catch-up rather than stopping the sync.",
        [call("initialize"), {"advance": 30000}],
        {"puts": [put(1), put(2)], "errors": [{"code": "server_error"}], "state": {"accepted": True}},
        given={"backend": {"answers": [answer("put", 418, body="I'm a teapot")]}},
    ),
    scenario(
        "a-forbidden-answer-without-an-identity-error-is-access-denied",
        "A 401 or 403 without an identity error_code, such as a proxy's 403 page, is reported as a transient access_denied, not as a server error, and sent again by the catch-up.",
        [call("initialize"), {"advance": 30000}],
        {"puts": [put(1), put(2)], "errors": [{"code": "access_denied", "transient": True}], "state": {"accepted": True}},
        given={"backend": {"answers": [answer("put", 403, body="<html>Forbidden</html>")]}},
    ),
]

files["validation"] += [
    scenario(
        "an-identity-token-that-cant-be-a-header-is-refused",
        "An identity token must be printable ASCII without spaces, since it goes in a header; another is reported and not used.",
        [call("initialize"), call("login", externalId="user-1", identityToken="token\nwith a newline")],
        {
            "puts": [put(1)],
            "errors": [{"code": "invalid_argument", "field": "identityToken"}],
            "state": {"externalId": None},
        },
    ),
]

files["revisions"] = [
    scenario(
        "a-conflict-resends-above-the-stored-revision",
        "A 409 takes the revision the backend answered, and the next PUT sends that revision + 1.",
        [call("initialize")],
        {"puts": [put(6), put(10)], "state": {"revision": 10}},
        given={
            "state": accepted_state(revision=5),
            "backend": {"installations": [{"id": "<installation 1>", "secret": "<secret 1>", "revision": 9, "createdRevision": 1}]},
        },
    ),
    scenario(
        "a-recreated-installation-gets-the-record-again",
        "A 201 for an installation accepted before means the backend recreated it, so the whole record is sent again.",
        [call("initialize")],
        {"puts": [put(2, absent=["recipient"]), put(3, recipient={"email": "a@example.com", "tags": {"plan": "pro", "beta": "true"}})]},
        given={"state": ANONYMOUS_WITH_TAGS, "backend": {"answers": [answer("put", 201)]}},
    ),
    scenario(
        "a-transient-failure-is-retried-with-the-same-revision",
        "A transient failure is retried in the call with the same revision, after 0.5 s and then 2 s.",
        [call("initialize"), {"expect": {"putCount": 1}}, {"advance": 499}, {"expect": {"putCount": 1}}, {"advance": 1}, {"expect": {"putCount": 2}}, {"advance": 2000}],
        {"puts": [put(1), put(1), put(1)], "state": {"accepted": True}},
        given={"backend": {"answers": [answer("put", 503, times=2)]}},
    ),
    scenario(
        "a-request-that-never-answers-times-out-after-20-seconds",
        "Each attempt gives up after 20 s and is retried like a network error.",
        [call("initialize"), {"advance": 19999}, {"expect": {"putCount": 1}}, {"advance": 1}, {"advance": 500}],
        {"puts": [put(1), put(1)], "state": {"accepted": True}},
        given={"backend": {"answers": [answer("put", error="timeout")]}},
    ),
]

STOLEN = {"id": "<installation 1>", "secret": "<secret 9>", "revision": 3, "createdRevision": 1}

files["refusals"] += [
    scenario(
        "a-refusal-of-the-accepted-user-stops-the-sync",
        "A 400 on an external_id the backend accepted before can't be undone by reverting, so the sync stops until the next login, logout or initialize instead of sending the same request again.",
        [call("initialize"), {"advance": 3600000}, {"expect": {"putCount": 1}}, call("logout")],
        {
            "puts": [put(2, external_id="user-y"), put(3, external_id=None)],
            "errors": [{"code": "external_id_refused", "field": "externalId"}],
            "state": {"externalId": None},
        },
        given={"state": USER_Y, "backend": {"answers": [answer("put", 400, body={"external_id": ["Invalid."]})]}},
    ),
    scenario(
        "refused-empty-device-properties-stop-the-sync",
        "A 400 on device_properties that were already empty can't be undone by dropping them, so the sync stops until the next initialize instead of sending the same request again.",
        [call("initialize"), {"advance": 3600000}, {"expect": {"putCount": 1}}, call("initialize")],
        {
            "puts": [put(1, device_properties={}), put(2, device_properties={})],
            "errors": [{"code": "field_refused", "field": "deviceProperties"}],
        },
        given={"backend": {"answers": [answer("put", 400, body={"device_properties": ["Invalid."]})]}},
    ),
]

files["not-found"] = [
    scenario(
        "not-found-on-an-accepted-installation-starts-a-new-one",
        "A 404 starts a new installation that keeps the desired state, sends the whole record, and removes the events stamped with the old installation, while unstamped ones go under the new one.",
        [call("initialize")],
        {
            "puts": [
                put(4, installation=1),
                put(1, installation=2, installation_secret="<secret 2>", external_id="user-y", recipient={"email": "y@example.com", "tags": {"plan": "pro"}}),
            ],
            "state": {"installationId": "<installation 2>", "revision": 1, "accepted": True, "externalId": "user-y"},
            "events": [events("devices", installation=2, types=["permission_granted"])],
            "queue": [],
        },
        given={
            "state": accepted_state(revision=3, externalId="user-y", recipient={"email": "y@example.com", "tags": {"plan": "pro"}}),
            "backend": {"installations": [STOLEN]},
            "queue": [queued("devices", "<installation 1>", device_event("permission_denied")), queued("devices", None, device_event("permission_granted"))],
        },
    ),
    scenario(
        "not-found-on-a-first-put-starts-a-new-one",
        "A 404 on the very first PUT also starts a new installation, because someone may have created the id first.",
        [call("initialize")],
        {"puts": [put(1, installation=1), put(1, installation=2)], "state": {"installationId": "<installation 2>", "accepted": True}},
        given={"backend": {"answers": [answer("put", 404)]}},
    ),
    scenario(
        "a-second-not-found-stops-until-initialize",
        "A second 404 before the next initialize is a setup error: reported, and the sync stops until the next initialize allows one new installation again.",
        [call("initialize"), {"advance": 3600000}, {"expect": {"putCount": 2}}, call("initialize")],
        {
            "puts": [put(1, installation=1), put(1, installation=2), put(2, installation=2)],
            "errors": [{"code": "setup_error"}],
            "state": {"installationId": "<installation 2>", "accepted": True},
        },
        given={"backend": {"answers": [answer("put", 404, times=2)]}},
    ),
    scenario(
        "a-relaunch-allows-one-new-installation-again",
        "The bound on new installations lives in memory, so a relaunch's initialize allows one new installation again.",
        [call("initialize"), {"lifecycle": "relaunch"}, call("initialize")],
        {
            "puts": [put(1, installation=1), put(1, installation=2), put(2, installation=2), put(1, installation=3)],
            "errors": [{"code": "setup_error"}],
            "state": {"installationId": "<installation 3>", "accepted": True},
        },
        given={"backend": {"answers": [answer("put", 404, times=3)]}},
    ),
]

files["check-in"] = [
    scenario(
        "the-check-in-happens-once-per-process",
        "The device checks in once per process, at its first foreground, even when nothing changed.",
        [call("initialize"), {"lifecycle": "background"}, {"lifecycle": "foreground"}, {"expect": {"putCount": 1}}, {"lifecycle": "relaunch"}, call("initialize")],
        {"puts": [put(2, absent=["recipient"]), put(3, absent=["recipient"])]},
        given={"state": accepted_state()},
    ),
    scenario(
        "a-background-start-sends-no-check-in",
        "A process started in the background, such as by a push, doesn't check in until the app comes to the foreground.",
        [call("initialize"), {"expect": {"puts": []}}, {"lifecycle": "foreground"}],
        {"puts": [put(2)]},
        given={"state": accepted_state(), "platform": {"inForeground": False}},
    ),
    scenario(
        "a-background-start-still-sends-real-changes",
        "A process started in the background still sends real changes.",
        [call("initialize", recipientData={"email": "a@example.com"})],
        {"puts": [put(2, recipient={"email": "a@example.com"})]},
        given={"state": accepted_state(), "platform": {"inForeground": False}},
    ),
    scenario(
        "a-later-foreground-picks-up-a-permission-granted-in-settings",
        "Later foregrounds read the device facts again and send a change, such as a permission granted in the system Settings.",
        [
            call("initialize"),
            {"lifecycle": "background"},
            {"platform": {"permission": "granted"}},
            {"lifecycle": "foreground"},
        ],
        {
            "puts": [
                put(2, provider_token=None, is_subscribed=False),
                put(3, provider_token="push-token-1", is_subscribed=True),
            ]
        },
        given={"state": accepted_state()},
    ),
    scenario(
        "the-first-put-waits-for-the-token",
        "With permission already granted, the first PUT of a process waits for the push token.",
        [call("initialize"), {"expect": {"puts": []}}, {"advance": 3000}],
        {"puts": [put(1, provider_token="push-token-1", is_subscribed=True)]},
        given={"platform": {"permission": "granted", "tokenDelay": 3000}},
    ),
    scenario(
        "a-token-that-never-arrives-sends-the-last-accepted-one",
        "When the token source doesn't answer within 15 s, the last accepted token is sent rather than null, which would take the device's pushes away.",
        [call("initialize"), {"advance": 14999}, {"expect": {"puts": []}}, {"advance": 1}],
        {"puts": [put(2, provider_token="push-token-0", is_subscribed=True)]},
        given={"state": accepted_state(lastAcceptedToken="push-token-0", lastPermission="granted"), "platform": {"permission": "granted", "tokenDelay": "never"}},
    ),
    scenario(
        "a-denied-permission-sends-no-token",
        "Without permission the push token is null and the device is unsubscribed.",
        [call("initialize")],
        {"puts": [put(2, provider_token=None, is_subscribed=False)]},
        given={"state": accepted_state(lastAcceptedToken="push-token-0", lastPermission="granted"), "platform": {"permission": "denied"}},
    ),
]


def retry_after_scenario(name, header, wait_ms, rule):
    """A scenario where a 429 with the `Retry-After` header value `header` (None for none) makes the catch-up wait `wait_ms`."""
    headers = {} if header is None else {"Retry-After": header}
    return scenario(
        name,
        rule,
        [call("initialize"), {"advance": wait_ms - 1}, {"expect": {"putCount": 1}}, {"advance": 1}],
        {"putCount": 2, "errors": [{"code": "rate_limited"}]},
        given={"backend": {"answers": [answer("put", 429, headers=headers)]}},
    )


files["catch-up"] = [
    scenario(
        "offline-failures-wait-longer-each-time-up-to-15-minutes",
        "After a failure that isn't retried in the call, the catch-up waits 30 s, doubling with each failure in a row, up to 15 minutes.",
        [
            call("initialize"),
            {"advance": 29999},
            {"expect": {"putCount": 1}},
            {"advance": 1},
            {"expect": {"putCount": 2}},
            {"advance": 59999},
            {"expect": {"putCount": 2}},
            {"advance": 1},
            {"expect": {"putCount": 3}},
            {"advance": 120000},
            {"expect": {"putCount": 4}},
            {"advance": 240000},
            {"expect": {"putCount": 5}},
            {"advance": 480000},
            {"expect": {"putCount": 6}},
            {"advance": 899999},
            {"expect": {"putCount": 6}},
            {"advance": 1},
            {"expect": {"putCount": 7}},
            {"advance": 900000},
        ],
        {"putCount": 8},
        given={"backend": {"answers": [answer("put", 500, times=1000)]}},
    ),
    scenario(
        "an-accepted-put-resets-the-waiting",
        "An accepted PUT cancels the catch-up and resets the doubling, so the next failure waits 30 s again.",
        [
            call("initialize"),
            {"advance": 30000},
            {"advance": 60000},
            {"expect": {"putCount": 3, "state": {"accepted": True}}},
            {"backend": {"answers": [answer("put", 500)]}},
            call("setTags", tags={"plan": "pro"}),
            {"advance": 29999},
            {"expect": {"putCount": 4}},
            {"advance": 1},
        ],
        {"putCount": 5},
        given={"backend": {"answers": [answer("put", 500, times=2)]}},
    ),
    retry_after_scenario("a-rate-limited-put-waits-retry-after", "30", 30000, "A 429 waits the Retry-After seconds before the catch-up sends again."),
    retry_after_scenario("a-missing-retry-after-waits-a-minute", None, 60000, "A 429 without Retry-After waits 60 s."),
    retry_after_scenario("an-unreadable-retry-after-waits-a-minute", "soon", 60000, "A Retry-After that isn't whole seconds waits 60 s."),
    retry_after_scenario("a-negative-retry-after-waits-a-minute", "-5", 60000, "A negative Retry-After waits 60 s."),
    retry_after_scenario("a-fractional-retry-after-waits-a-minute", "1.5", 60000, "A fractional Retry-After waits 60 s."),
    retry_after_scenario("a-zero-retry-after-waits-a-second", "0", 1000, "A Retry-After below 1 s waits 1 s."),
    retry_after_scenario("a-long-retry-after-waits-an-hour", "86400", 3600000, "A Retry-After above an hour waits an hour."),
    scenario(
        "the-catch-up-sends-the-latest-state",
        "Changes made while rate limited aren't sent until the wait has passed, and then the latest state is sent.",
        [call("initialize"), call("setRecipientData", email="b@example.com"), {"expect": {"putCount": 1}}, {"advance": 30000}],
        {"putCount": 2, "puts": [put(1), put(None, recipient={"email": "b@example.com"})]},
        given={"backend": {"answers": [answer("put", 429, headers={"Retry-After": "30"})]}},
    ),
    scenario(
        "a-rate-limited-put-does-not-pause-events",
        "The PUT and the events have separate rate-limit budgets.",
        [call("initialize")],
        {"putCount": 1, "events": [events("devices", types=["permission_granted", "app_launched"])]},
        given={
            "state": accepted_state(),
            "queue": [queued("devices", "<installation 1>", device_event("permission_granted"))],
            "backend": {"answers": [answer("put", 429, headers={"Retry-After": "30"})]},
        },
    ),
]


def identity_answer(status, code, times=None):
    """A scripted identity refusal: a `PUT` answered `status` with the identity `error_code` `code`, `times` times."""
    return answer("put", status, times=times, body={"error": "Identity refused.", "error_code": code})


files["identity"] = [
    scenario(
        "a-login-token-is-sent-as-bearer",
        "The identity token given to login is sent as a bearer token with that user's PUTs.",
        [call("initialize"), call("login", externalId="user-1", identityToken="token-a")],
        {"puts": [put(1, authorization=None), put(2, external_id="user-1", authorization="token-a")]},
    ),
    scenario(
        "the-provider-is-asked-when-there-is-no-token",
        "Without a token for a signed-in user, the identity token provider is asked before the PUT.",
        [call("initialize", externalId="user-1", identityTokenProvider=["token-a"])],
        {"puts": [put(1, external_id="user-1", authorization="token-a")], "identityTokenRequests": ["user-1"]},
    ),
    scenario(
        "an-expired-token-asks-the-provider-once-and-resends",
        "identity_token_expired asks the provider for a new token once and sends the same snapshot again.",
        [call("initialize", externalId="user-1", identityTokenProvider=["token-a", "token-b"])],
        {
            "puts": [put(1, authorization="token-a"), put(1, authorization="token-b")],
            "identityTokenRequests": ["user-1", "user-1"],
            "state": {"accepted": True},
        },
        given={"backend": {"answers": [identity_answer(401, "identity_token_expired")]}},
    ),
    scenario(
        "a-second-identity-refusal-is-a-setup-error",
        "A second refusal after a new token is a setup error that stops the sync until the next login.",
        [
            call("initialize", externalId="user-1", identityTokenProvider=["token-a", "token-b"]),
            {"advance": 3600000},
            {"expect": {"putCount": 2}},
            call("login", externalId="user-1", identityToken="token-c"),
        ],
        {
            "puts": [put(1, authorization="token-a"), put(1, authorization="token-b"), put(None, authorization="token-c")],
            "errors": [{"code": "identity_setup_error"}],
            "state": {"accepted": True},
        },
        given={"backend": {"answers": [identity_answer(401, "identity_token_expired", times=2)]}},
    ),
    scenario(
        "a-required-token-without-a-provider-is-a-setup-error",
        "identity_token_required with no provider is reported as a setup error, because check-ins after a relaunch need one.",
        [call("initialize", externalId="user-1"), {"advance": 3600000}],
        {"puts": [put(1, authorization=None)], "errors": [{"code": "identity_setup_error"}]},
        given={"backend": {"answers": [identity_answer(401, "identity_token_required")]}},
    ),
    scenario(
        "an-invalid-token-twice-is-a-setup-error",
        "identity_token_invalid asks the provider once; a second identity_token_invalid is a setup error.",
        [call("initialize", externalId="user-1", identityTokenProvider=["token-a", "token-b"]), {"advance": 3600000}],
        {
            "puts": [put(1, authorization="token-a"), put(1, authorization="token-b")],
            "errors": [{"code": "identity_setup_error"}],
        },
        given={"backend": {"answers": [identity_answer(401, "identity_token_invalid", times=2)]}},
    ),
    scenario(
        "a-forbidden-answer-from-a-proxy-keeps-the-identity-token",
        "A 401 or 403 without an identity error_code isn't an identity refusal: the user's token is kept, so the catch-up's resend carries it.",
        [
            {"together": [call("initialize"), call("login", externalId="user-1", identityToken="token-a")]},
            {"advance": 30000},
        ],
        {
            "puts": [put(1, external_id="user-1", authorization="token-a"), put(2, external_id="user-1", authorization="token-a")],
            "errors": [{"code": "access_denied"}],
        },
        given={"backend": {"answers": [answer("put", 403, body="<html>Forbidden</html>")]}},
    ),
    scenario(
        "a-provider-with-no-token-after-a-refusal-is-a-setup-error",
        "When the provider has no token after an identity refusal, sending again without one would be refused too: it's a setup error at once, and the sync stops until the next login.",
        [call("initialize", externalId="user-1", identityTokenProvider=["token-a", None]), {"advance": 3600000}],
        {
            "puts": [put(1, authorization="token-a")],
            "errors": [{"code": "identity_setup_error"}],
            "identityTokenRequests": ["user-1", "user-1"],
        },
        given={"backend": {"answers": [identity_answer(401, "identity_token_expired")]}},
    ),
    scenario(
        "a-provider-that-fails-is-asked-again-later",
        "A provider that throws, say while the app's backend is down, isn't a setup error: the request goes without a token, the catch-up asks again after an identity refusal, and the report names only the error's type, never its message.",
        [
            call(
                "initialize",
                externalId="user-1",
                identityTokenProvider=[{"fails": "Authorization: Bearer app-session-secret"}, {"fails": "Authorization: Bearer app-session-secret"}, "token-b"],
            ),
            {"advance": 30000},
        ],
        {
            "puts": [put(1, authorization=None), put(2, authorization="token-b")],
            "errors": [{"code": "identity_setup_error"}, {"code": "identity_setup_error"}],
            "errorTextExcludes": ["app-session-secret"],
            "identityTokenRequests": ["user-1", "user-1", "user-1"],
        },
        given={"backend": {"answers": [identity_answer(401, "identity_token_required")]}},
    ),
    scenario(
        "a-provider-that-fails-to-refresh-a-refused-token-is-asked-again-later",
        "A held token expires and the provider fails to give a new one, say while the app's backend is down: the catch-up asks again and sends the new token, never the refused one.",
        [
            call("initialize", externalId="user-1", identityTokenProvider=["token-a", {"fails": "the app's backend is down"}, "token-b"]),
            {"advance": 30000},
        ],
        {
            "puts": [put(1, authorization="token-a"), put(2, authorization="token-b")],
            "errors": [{"code": "identity_setup_error"}],
            "identityTokenRequests": ["user-1", "user-1", "user-1"],
        },
        given={"backend": {"answers": [identity_answer(401, "identity_token_expired")]}},
    ),
    scenario(
        "an-identity-mismatch-is-not-retried",
        "identity_mismatch is the app's error: reported and not retried.",
        [call("initialize"), call("login", externalId="user-1", identityToken="token-a"), {"advance": 3600000}],
        {"putCount": 2, "errors": [{"code": "identity_mismatch"}]},
        given={"backend": {"answers": [answer("put", 201), identity_answer(403, "identity_mismatch")]}},
    ),
    scenario(
        "a-logout-restarts-a-sync-an-identity-refusal-stopped",
        "A logout needs no identity token, so it restarts a sync an identity setup error stopped, and the sign-out reaches the service.",
        [call("initialize", externalId="user-1"), {"advance": 3600000}, call("logout")],
        {
            "puts": [put(1, external_id="user-1", authorization=None), put(2, external_id=None, authorization=None)],
            "errors": [{"code": "identity_setup_error"}],
            "state": {"accepted": True},
        },
        given={"backend": {"answers": [identity_answer(401, "identity_token_required")]}},
    ),
    scenario(
        "a-logout-needs-no-token",
        "Leaving a user needs no identity token: a logout sends no Authorization header and doesn't ask the provider.",
        [call("initialize", identityTokenProvider=["token-a"]), call("logout")],
        {
            "puts": [put(2, external_id="user-y", authorization="token-a"), put(3, external_id=None, authorization=None)],
            "identityTokenRequests": ["user-y"],
        },
        given={"state": USER_Y},
    ),
    scenario(
        "reported-errors-carry-no-credentials",
        "No reported error contains the installation id, the secret or an identity token.",
        [call("initialize", externalId="user-1", identityTokenProvider=["token-a"])],
        {
            "puts": [put(1, installation_secret="<secret 1>", authorization="token-a")],
            "errors": [{"code": "identity_mismatch"}],
            "errorTextExcludes": ["<installation 1>", "<secret 1>", "token-a"],
        },
        given={"backend": {"answers": [identity_answer(403, "identity_mismatch")]}},
    ),
]

files["identity"].append(
    scenario(
        "a-network-error-reports-no-credentials",
        "An unreachable backend is reported without the URL, the installation id, the secret or the push token, which platform error messages carry.",
        [call("initialize"), {"advance": 500}, {"advance": 2000}],
        {
            "puts": [put(1, installation_secret="<secret 1>", provider_token="push-token-1")] * 3,
            "errors": [{"code": "unreachable"}],
            "errorTextExcludes": ["<installation 1>", "<secret 1>", "push-token-1", "plingbuddy.com"],
        },
        given={"platform": {"permission": "granted"}, "backend": {"answers": [answer("put", error="network", times=3)]}},
    )
)

files["identity"] += [
    scenario(
        "a-login-during-a-refused-request-is-not-stopped",
        "An identity refusal for a request sent before a login doesn't stop the sync: the login's token is sent next.",
        [
            call("initialize", externalId="user-1"),
            call("login", externalId="user-1", identityToken="token-a"),
            {"release": True},
        ],
        {"puts": [put(1, authorization=None), put(None, authorization="token-a")], "errors": [], "state": {"accepted": True}},
        given={"backend": {"answers": [identity_answer(401, "identity_token_required") | {"hold": True}]}},
    ),
]

files["events"] = [
    scenario(
        "events-wait-for-the-first-accepted-put",
        "Queued events wait until the installation has been accepted, then go under it.",
        [call("initialize"), {"expect": {"events": []}}, {"advance": 30000}],
        {"events": [events("devices", types=["permission_granted", "app_launched"])], "queue": []},
        given={"queue": [queued("devices", None, device_event("permission_granted"))], "backend": {"answers": [answer("put", 500)]}},
    ),
    scenario(
        "events-go-in-batches-of-100-notifications-first",
        "Events are sent per endpoint, notifications first, in batches of at most 100.",
        [call("initialize")],
        {
            "events": [
                events("notifications", count=100),
                events("notifications", count=50),
                events("devices", types=["permission_granted", "app_launched"]),
            ],
            "queue": [],
        },
        given={
            "state": accepted_state(),
            "queue": [
                queued("notifications", "<installation 1>", notification_event(), repeat=150),
                queued("devices", "<installation 1>", device_event("permission_granted")),
            ],
        },
    ),
    scenario(
        "a-refused-batch-is-dropped",
        "A 400 on an events batch drops it: the backend will never take it.",
        [call("initialize")],
        {"events": [events("devices", types=["permission_granted", "app_launched"])], "queue": []},
        given={
            "state": accepted_state(),
            "queue": [queued("devices", "<installation 1>", device_event("permission_granted"))],
            "backend": {"answers": [answer("devices", 400, body={"events": ["Invalid."]})]},
        },
    ),
    scenario(
        "a-server-error-keeps-the-batch-and-stops-only-that-endpoint",
        "A failed batch is kept and stops its endpoint for the round, while the other endpoint is still sent.",
        [call("initialize")],
        {
            "events": [events("notifications", count=1), events("devices", types=["permission_granted", "app_launched"])],
            "queue": [{"endpoint": "notifications", "installation": "<installation 1>", "type": "received"}],
        },
        given={
            "state": accepted_state(),
            "queue": [
                queued("notifications", "<installation 1>", notification_event()),
                queued("devices", "<installation 1>", device_event("permission_granted")),
            ],
            "backend": {"answers": [answer("notifications", 500)]},
        },
    ),
    scenario(
        "an-events-batch-is-retried-in-the-call-after-a-503",
        "Events get the same in-call retries as a PUT: a 503 is sent again after 0.5 s, and the batch is removed once it's accepted.",
        [call("initialize"), {"advance": 500}],
        {
            "events": [events("notifications", count=1), events("notifications", count=1), events("devices", types=["permission_granted", "app_launched"])],
            "queue": [],
        },
        given={
            "state": accepted_state(),
            "queue": [
                queued("notifications", "<installation 1>", notification_event()),
                queued("devices", "<installation 1>", device_event("permission_granted")),
            ],
            "backend": {"answers": [answer("notifications", 503)]},
        },
    ),
    scenario(
        "rate-limited-events-wait-and-are-never-dropped",
        "A 429 keeps every event and pauses both events endpoints until Retry-After has passed, then a round sends them.",
        [call("initialize"), {"advance": 29999}, {"expect": {"events": [events("notifications", count=1)]}}, {"advance": 1}],
        {
            "events": [
                events("notifications", count=1),
                events("notifications", count=1),
                events("devices", types=["permission_granted", "app_launched"]),
            ],
            "queue": [],
        },
        given={
            "state": accepted_state(),
            "queue": [
                queued("notifications", "<installation 1>", notification_event()),
                queued("devices", "<installation 1>", device_event("permission_granted")),
            ],
            "backend": {"answers": [answer("notifications", 429, headers={"Retry-After": "30"})]},
        },
    ),
    scenario(
        "another-installations-events-are-removed-unsent",
        "Events stamped with another installation are removed without being sent.",
        [call("initialize")],
        {"events": [events("devices", types=["permission_denied", "app_launched"])], "queue": []},
        given={
            "state": accepted_state(),
            "queue": [
                queued("devices", "<installation 7>", device_event("permission_granted")),
                queued("devices", "<installation 1>", device_event("permission_denied")),
            ],
        },
    ),
    scenario(
        "a-round-asked-for-during-a-round-runs-once-after-it",
        "One round runs at a time; asking for one while a round runs gives exactly one more round after it.",
        [
            call("initialize"),
            {"queue": {"endpoint": "devices", "event": device_event("token_refreshed")}},
            {"lifecycle": "background"},
            {"lifecycle": "foreground"},
            {"expect": {"events": [events("devices", types=["app_launched"])]}},
            {"release": True},
        ],
        {
            "events": [events("devices", types=["app_launched"]), events("devices", types=["token_refreshed", "app_resumed"])],
            "queue": [],
        },
        given={"state": accepted_state(), "backend": {"answers": [answer("devices", hold=True)]}},
    ),
]

files["device-events"] = [
    scenario(
        "the-first-foreground-is-a-launch-and-later-ones-are-resumes",
        "A process's first foreground queues app_launched, and each later one app_resumed.",
        [call("initialize"), {"lifecycle": "background"}, {"lifecycle": "foreground"}],
        {"events": [events("devices", types=["app_launched"]), events("devices", types=["app_resumed"])]},
        given={"state": accepted_state()},
    ),
    scenario(
        "a-relaunch-is-a-launch-again",
        "A new process reports app_launched again at its first foreground.",
        [call("initialize"), {"lifecycle": "background"}, {"lifecycle": "foreground"}, {"lifecycle": "relaunch"}, call("initialize")],
        {
            "events": [
                events("devices", types=["app_launched"]),
                events("devices", types=["app_resumed"]),
                events("devices", types=["app_launched"]),
            ],
        },
        given={"state": accepted_state()},
    ),
    scenario(
        "a-background-launch-reports-nothing-until-the-foreground",
        "A process started in the background reports nothing, and app_launched once it first comes to the foreground.",
        [call("initialize"), {"expect": {"events": [], "queue": []}}, {"lifecycle": "foreground"}],
        {"events": [events("devices", types=["app_launched"])], "queue": []},
        given={"state": accepted_state(), "platform": {"inForeground": False}},
    ),
    scenario(
        "the-first-permission-reading-is-reported",
        "The first permission reading counts as a change.",
        [call("initialize")],
        {"events": [events("devices", types=["app_launched", "permission_granted"])]},
        given={"state": accepted_state(), "platform": {"permission": "granted"}},
    ),
    scenario(
        "only-permission-changes-are-reported",
        "A permission is reported only when it differs from the last one stored.",
        [call("initialize"), {"lifecycle": "background"}, {"platform": {"permission": "denied"}}, {"lifecycle": "foreground"}],
        {
            "events": [events("devices", types=["app_launched"]), events("devices", types=["app_resumed", "permission_denied"])],
            "state": {"lastPermission": "denied"},
        },
        given={"state": accepted_state(lastPermission="granted", lastAcceptedToken="push-token-1"), "platform": {"permission": "granted"}},
    ),
    scenario(
        "not-determined-is-remembered-but-never-reported",
        "notDetermined is stored but never reported, so granting afterwards is reported again.",
        [call("initialize"), {"lifecycle": "background"}, {"platform": {"permission": "granted"}}, {"lifecycle": "foreground"}],
        {"events": [events("devices", types=["app_launched"]), events("devices", types=["app_resumed", "permission_granted"])]},
        given={"state": accepted_state(lastPermission="granted")},
    ),
    scenario(
        "a-new-token-reports-token-refreshed",
        "An accepted PUT whose token differs from the non-null token sent before it reports token_refreshed.",
        [call("initialize")],
        {"puts": [put(2, provider_token="push-token-1")], "events": [events("devices", types=["app_launched", "token_refreshed"])]},
        given={"state": accepted_state(lastAcceptedToken="push-token-0", lastPermission="granted"), "platform": {"permission": "granted"}},
    ),
    scenario(
        "a-first-token-is-not-a-refresh",
        "The first token a device sends isn't a refresh.",
        [call("initialize")],
        {"events": [events("devices", types=["app_launched"])]},
        given={"state": accepted_state(lastPermission="granted"), "platform": {"permission": "granted"}},
    ),
    scenario(
        "a-refresh-whose-put-failed-is-reported-once-it-is-accepted",
        "token_refreshed is reported once, when the PUT carrying the new token is accepted.",
        [call("initialize"), {"advance": 30000}],
        {"events": [events("devices", types=["app_launched"]), events("devices", types=["token_refreshed"])]},
        given={
            "state": accepted_state(lastAcceptedToken="push-token-0", lastPermission="granted"),
            "platform": {"permission": "granted"},
            "backend": {"answers": [answer("put", 500)]},
        },
    ),
    scenario(
        "ask-for-permission-reports-the-answer-and-sends-the-token",
        "askForPermission answers whether notifications are allowed, sends the token with the next PUT and reports the permission.",
        [call("initialize"), call("askForPermission")],
        {
            "results": {"1": True},
            "puts": [put(2, provider_token=None), put(3, provider_token="push-token-1", is_subscribed=True)],
            "events": [events("devices", types=["app_launched"]), events("devices", types=["permission_granted"])],
        },
        given={"state": accepted_state()},
    ),
    scenario(
        "a-denied-prompt-answers-false",
        "askForPermission answers false when the user denies, and the device stays unsubscribed.",
        [call("initialize"), call("askForPermission")],
        {"results": {"1": False}, "puts": [put(2, provider_token=None)], "events": [events("devices", types=["app_launched"]), events("devices", types=["permission_denied"])]},
        given={"state": accepted_state(), "platform": {"promptAnswer": "denied"}},
    ),
]

LONG_VERSION = EMOJI * 300

files["payload"] = [
    scenario(
        "a-local-http-backend-is-allowed",
        "Plain http is accepted for a local development backend.",
        [call("initialize", baseUrl="http://localhost:8000")],
        {"puts": [put(1, url="http://localhost:8000/sdk/v1/installations/<installation 1>/")], "errors": []},
    ),
    scenario(
        "an-android-put-describes-an-fcm-device",
        "Android sends the firebase provider and no APNs environment.",
        [call("initialize")],
        {
            "puts": [
                put(1, absent=["environment"], provider="firebase", operating_system="android", provider_token="push-token-1", is_subscribed=True, app_version="1.2.3", operating_system_version="15")
            ]
        },
        given={"platform": {"permission": "granted"}},
        platforms=["android"],
    ),
    scenario(
        "an-ios-put-describes-an-apns-device",
        "iOS sends the apple provider and the APNs environment.",
        [call("initialize")],
        {"puts": [put(1, provider="apple", operating_system="ios", environment="production", provider_token="push-token-1", is_subscribed=True)]},
        given={"platform": {"permission": "granted"}},
        platforms=["ios"],
    ),
    scenario(
        "a-development-entitlement-is-the-sandbox",
        "The development aps-environment entitlement is the APNs sandbox.",
        [call("initialize")],
        {"puts": [put(1, environment="sandbox")]},
        given={"platform": {"apnsEnvironment": "development"}},
        platforms=["ios"],
    ),
    scenario(
        "a-missing-entitlement-is-production",
        "No aps-environment entitlement, as in App Store and TestFlight builds, is production.",
        [call("initialize")],
        {"puts": [put(1, environment="production")]},
        given={"platform": {"apnsEnvironment": None}},
        platforms=["ios"],
    ),
    scenario(
        "version-fields-are-cut-to-255-code-points",
        "app_version and operating_system_version are cut to 255 code points, the backend's limit.",
        [call("initialize")],
        {"puts": [put(1, app_version=EMOJI * 255, operating_system_version=EMOJI * 255)]},
        given={"platform": {"appVersion": LONG_VERSION, "osVersion": LONG_VERSION}},
    ),
    scenario(
        "a-base-url-path-prefix-is-kept",
        "A base URL with a path prefix keeps it, with or without a trailing slash.",
        [call("initialize", baseUrl="https://example.com/push")],
        {"puts": [put(1, url="https://example.com/push/sdk/v1/installations/<installation 1>/")]},
    ),
    scenario(
        "production-is-the-default-service",
        "Without a base URL, the SDK talks to the production service.",
        [call("initialize")],
        {"puts": [put(1, url="https://app.plingbuddy.com/sdk/v1/installations/<installation 1>/")]},
    ),
]

files["concurrency"] = [
    scenario(
        "a-login-during-a-slow-put-still-resends-the-record",
        "Marks set while a PUT is in flight survive its answer: a login from anonymous during a slow PUT still sends the whole record.",
        [call("initialize", recipientData={"email": "a@example.com"}), call("login", externalId="user-1"), {"release": True}],
        {"puts": [put(1, external_id=None, recipient={"email": "a@example.com"}), put(2, external_id="user-1", recipient={"email": "a@example.com"})]},
        given={"backend": {"answers": [answer("put", hold=True)]}},
    ),
    scenario(
        "a-login-during-a-slow-put-waits-for-it",
        "One PUT at a time: a login while a PUT is in flight is sent after it, with the next revision.",
        [call("initialize"), call("login", externalId="user-1"), {"expect": {"putCount": 1}}, {"release": True}],
        {"puts": [put(1, external_id=None), put(2, external_id="user-1")], "state": {"externalId": "user-1", "revision": 2}},
        given={"backend": {"answers": [answer("put", hold=True)]}},
    ),
    scenario(
        "calls-made-together-become-one-put",
        "Calls made in one turn of the main thread become one PUT, so a launch that knows its user sends no anonymous PUT first.",
        [{"together": [call("initialize"), call("login", externalId="user-1"), call("setTags", tags={"plan": "pro"})]}],
        {"puts": [put(1, external_id="user-1", recipient={"tags": {"plan": "pro"}})]},
    ),
]

files["scope"] = [
    scenario(
        "another-application-starts-a-new-installation",
        "Another application id is a new scope: a new installation, a reset desired state and an emptied event queue.",
        [call("initialize", applicationId="app-2")],
        {
            "puts": [put(1, installation=2, application_id="app-2", external_id=None, absent=["recipient"])],
            "state": {"applicationId": "app-2", "installationId": "<installation 2>", "externalId": None},
            "events": [events("devices", installation=2, types=["app_launched"])],
            "queue": [],
        },
        given={
            "state": accepted_state(externalId="user-y", recipient={"email": "y@example.com"}),
            "queue": [
                queued("devices", "<installation 1>", device_event("permission_granted")),
                queued("devices", None, device_event("permission_denied")),
            ],
        },
    ),
    scenario(
        "another-base-url-starts-a-new-installation",
        "Another base URL is a new scope with a new installation.",
        [call("initialize", baseUrl="https://staging.plingbuddy.com/")],
        {"puts": [put(1, installation=2, url="https://staging.plingbuddy.com/sdk/v1/installations/<installation 2>/")]},
        given={"state": accepted_state()},
    ),
    scenario(
        "a-trailing-slash-is-the-same-scope",
        "A base URL with or without its trailing slash is the same scope.",
        [call("initialize", baseUrl="https://example.com/push")],
        {"puts": [put(2, installation=1)]},
        given={"state": accepted_state(baseUrl="https://example.com/push/")},
    ),
]

DELETED_USER = accepted_state(externalId="user-x", recipient={"email": "x@example.com"}, deviceProperties={"theme": "dark"})


def delete_refusal_scenario(name, rule, refusal, error):
    """A deletion the backend refuses with `refusal`: reported as `error`, the user and their data stay, and a call held while it was pending is applied afterwards."""
    return scenario(
        name,
        rule,
        [
            call("initialize", identityTokenProvider=["token-x"]),
            {"together": [call("deleteRecipient"), call("setTags", tags={"plan": "pro"})]},
        ],
        {
            "puts": [put(2, external_id="user-x"), put(3, external_id="user-x", recipient={"tags": {"plan": "pro"}})],
            "deletes": [delete(authorization="token-x")],
            "results": {"1.0": "refused"},
            "errors": [{"code": error, "transient": False}],
            "state": {"installationId": "<installation 1>", "externalId": "user-x", "accepted": True},
        },
        given={"state": DELETED_USER, "backend": {"answers": [refusal]}},
    )


def delete_transient_scenario(name, rule, failure, first_attempts, error):
    """A deletion whose first attempt fails with `failure` (sent `first_attempts` times, in-call retries included): `pending`, reported as `error`, and deleted by the catch-up 30 s later."""
    return scenario(
        name,
        rule,
        [call("initialize"), call("deleteRecipient"), {"expect": {"deleteCount": first_attempts, "results": {"1": "pending"}}}, {"advance": 30000}],
        {
            "deleteCount": first_attempts + 1,
            "putCount": 1,
            "errors": [{"code": error, "transient": True}],
            "state": {"installationId": "<installation 2>", "externalId": None, "accepted": False},
        },
        given={"state": accepted_state(), "backend": {"answers": [failure]}},
    )


files["deletion"] = [
    scenario(
        "a-delete-forgets-the-user-and-waits-for-the-next-foreground",
        "deleteRecipient sends the installation's credentials and nothing else, answers deleted on a 204, and then the device forgets everything about the user: a new installation, anonymous, no record, no device properties and no queued events, sent only at the next foreground.",
        [
            call("initialize", identityTokenProvider=["token-x"]),
            call("deleteRecipient"),
            {"expect": {"putCount": 1, "queue": [], "results": {"1": "deleted"}, "state": {"installationId": "<installation 2>", "externalId": None, "accepted": False}}},
            {"lifecycle": "foreground"},
        ],
        {
            "puts": [
                put(2, installation=1, external_id="user-x", device_properties={"theme": "dark"}),
                put(1, installation=2, installation_secret="<secret 2>", external_id=None, absent=["recipient"], device_properties={}),
            ],
            "deletes": [delete(authorization="token-x")],
            "events": [events("devices", installation=1, types=["app_launched"]), events("devices", installation=2, types=["app_resumed"])],
            "state": {"installationId": "<installation 2>", "externalId": None, "accepted": True},
            "errors": [],
        },
        given={"state": DELETED_USER},
    ),
    scenario(
        "the-new-installation-keeps-waiting-when-the-app-passes-nothing-new",
        "Only a change from the app ends the wait for the foreground: a background start whose initialize passes what the device already has sends nothing.",
        [
            call("initialize"),
            call("deleteRecipient"),
            {"lifecycle": "relaunch", "inForeground": False},
            call("initialize", deviceProperties={}),
            {"expect": {"putCount": 1}},
            {"lifecycle": "foreground"},
        ],
        {
            "puts": [put(2, installation=1), put(1, installation=2, installation_secret="<secret 2>", external_id=None, device_properties={})],
            "deletes": [delete(authorization=None)],
            "results": {"1": "deleted"},
        },
        given={"state": accepted_state()},
    ),
    scenario(
        "an-anonymous-recipient-is-deleted-without-a-token",
        "An anonymous user's deletion needs no identity token, and a 404, which a retry of a delete that went through also gets, counts as deleted.",
        [call("initialize"), call("deleteRecipient")],
        {
            "deletes": [delete(authorization=None)],
            "results": {"1": "deleted"},
            "state": {"installationId": "<installation 2>", "externalId": None},
            "errors": [],
        },
        given={"state": accepted_state(), "backend": {"answers": [answer("delete", 404)]}},
    ),
    scenario(
        "a-login-not-yet-sent-goes-before-the-delete",
        "The backend deletes the recipient the device is on there, so a login it hasn't been sent yet goes first, and the delete then erases that user with their token.",
        [call("initialize"), {"together": [call("login", externalId="user-x", identityToken="token-x"), call("deleteRecipient")]}],
        {
            "puts": [put(2, external_id=None), put(3, external_id="user-x", authorization="token-x")],
            "deletes": [delete(authorization="token-x")],
            "results": {"1.1": "deleted"},
            "state": {"installationId": "<installation 2>", "externalId": None, "accepted": False},
        },
        given={"state": accepted_state()},
    ),
    scenario(
        "calls-made-while-a-delete-is-pending-apply-after-it",
        "Nothing goes out under the installation once its deletion is pending, so a later login can't move it to a user who'd be deleted instead: calls made meanwhile are applied once it's deleted, to the new installation.",
        [
            call("initialize"),
            {"backend": {"answers": [answer("delete", hold=True)]}},
            call("deleteRecipient"),
            call("login", externalId="user-y"),
            call("setTags", tags={"plan": "pro"}),
            {"expect": {"putCount": 1, "deleteCount": 1}},
            {"release": True},
        ],
        {
            "puts": [put(2, installation=1), put(1, installation=2, installation_secret="<secret 2>", external_id="user-y", recipient={"tags": {"plan": "pro"}})],
            "deletes": [delete(authorization=None)],
            "results": {"2": "deleted"},
            "state": {"installationId": "<installation 2>", "externalId": "user-y", "accepted": True},
        },
        given={"state": accepted_state()},
    ),
    scenario(
        "a-delete-waits-for-the-events-already-on-their-way",
        "No events batch may arrive after the delete, so a batch sent before the deletion was asked for gets its answer first.",
        [
            call("initialize"),
            call("deleteRecipient"),
            {"expect": {"deleteCount": 0}},
            {"release": True},
        ],
        {
            "events": [events("devices", types=["token_refreshed", "app_launched"])],
            "deletes": [delete(authorization=None)],
            "results": {"1": "deleted"},
            "queue": [],
        },
        given={
            "state": accepted_state(),
            "queue": [queued("devices", "<installation 1>", device_event("token_refreshed"))],
            "backend": {"answers": [answer("devices", hold=True)]},
        },
    ),
    delete_refusal_scenario(
        "a-user-without-identity-verification-cant-be-deleted",
        "Without identity verification on, anyone knowing an external id could erase that user, so the backend refuses it: refused, reported as identity_verification_required, and the device keeps the user.",
        answer("delete", 403, body={"error": "Identity verification required.", "error_code": "identity_verification_required"}),
        "identity_verification_required",
    ),
    delete_refusal_scenario(
        "a-delete-with-another-users-token-is-refused",
        "A delete answered identity_mismatch is refused and reported, and the device keeps the user.",
        answer("delete", 403, body={"error": "Identity refused.", "error_code": "identity_mismatch"}),
        "identity_mismatch",
    ),
    delete_refusal_scenario(
        "a-delete-the-backend-cant-take-is-refused",
        "A 400 to the delete is an SDK bug: refused and reported as request_refused, and the device keeps the user.",
        answer("delete", 400, body={"installation_secret": ["Invalid."]}),
        "request_refused",
    ),
    scenario(
        "an-expired-token-for-the-delete-asks-the-provider-once",
        "A delete refused for an expired identity token asks the provider for a new one and sends the delete again.",
        [call("initialize", identityTokenProvider=["token-a", "token-b"]), call("deleteRecipient")],
        {
            "deletes": [delete(authorization="token-a"), delete(authorization="token-b")],
            "results": {"1": "deleted"},
            "identityTokenRequests": ["user-x", "user-x"],
            "errors": [],
        },
        given={"state": DELETED_USER, "backend": {"answers": [answer("delete", 401, body={"error": "Identity refused.", "error_code": "identity_token_expired"})]}},
    ),
    delete_transient_scenario(
        "a-delete-the-service-fails-is-sent-again-by-the-catch-up",
        "A 5xx to the delete answers pending, and the catch-up sends it again until it's deleted.",
        answer("delete", 500),
        1,
        "server_error",
    ),
    delete_transient_scenario(
        "a-rate-limited-delete-is-sent-again-after-its-wait",
        "A 429 to the delete answers pending, and it's sent again after Retry-After.",
        answer("delete", 429, headers={"Retry-After": "30"}),
        1,
        "rate_limited",
    ),
    scenario(
        "a-pending-delete-is-sent-after-a-relaunch",
        "A pending deletion is saved on the device, so the next process's initialize sends it, and the new installation then waits for the next foreground.",
        [
            call("initialize"),
            call("deleteRecipient"),
            {"lifecycle": "relaunch"},
            call("initialize"),
        ],
        {
            "deleteCount": 2,
            "putCount": 1,
            "results": {"1": "pending"},
            "state": {"installationId": "<installation 2>", "accepted": False},
        },
        given={"state": accepted_state(), "backend": {"answers": [answer("delete", 500)]}},
    ),
    scenario(
        "events-wait-while-a-delete-is-pending-and-go-after-a-refusal",
        "While a deletion is pending no event is sent, and the one-shot reporters only queue, stamped with the installation, so nothing reaches the backend under it after its delete; a refused deletion sends them as usual.",
        [
            call("initialize"),
            {"backend": {"answers": [answer("delete", 400, body={"installation_secret": ["Invalid."]}, hold=True)]}},
            call("deleteRecipient"),
            {"queue": {"endpoint": "notifications", "event": notification_event()}},
            {"expect": {"events": [events("devices", types=["app_launched"])], "queue": [{"endpoint": "notifications", "installation": "<installation 1>", "type": "received"}]}},
            {"release": True},
        ],
        {
            "events": [events("devices", types=["app_launched"]), events("notifications", types=["received"])],
            "queue": [],
            "results": {"2": "refused"},
            "errors": [{"code": "request_refused"}],
        },
        given={"state": accepted_state()},
    ),
    scenario(
        "a-delete-empties-the-event-queue",
        "The events waiting when the recipient is deleted are about the user it erased, so they're removed unsent.",
        [
            call("initialize"),
            {"backend": {"answers": [answer("delete", hold=True)]}},
            call("deleteRecipient"),
            {"queue": {"endpoint": "notifications", "event": notification_event()}},
            {"release": True},
        ],
        {"events": [events("devices", types=["app_launched"])], "queue": [], "results": {"2": "deleted"}},
        given={"state": accepted_state()},
    ),
    scenario(
        "a-delete-after-an-unanswered-logout-first-puts-the-user-back",
        "A logout the backend stored but whose answers were lost may have left the device on a new anonymous recipient, which the delete would erase instead of the user: so the user goes back with a PUT first, and the delete then erases them.",
        [
            call("initialize"),
            {"backend": {"answers": [answer("put", error="committed_then_network", times=3)]}},
            call("logout"),
            {"advance": 500},
            {"advance": 2000},
            {"together": [call("login", externalId="user-x", identityToken="token-x"), call("deleteRecipient")]},
        ],
        {
            "puts": [put(2, external_id="user-x"), put(3, external_id=None), put(3, external_id=None), put(3, external_id=None), put(4, external_id="user-x", authorization="token-x")],
            "deletes": [delete(authorization="token-x")],
            "results": {"5.1": "deleted"},
            "state": {"installationId": "<installation 2>", "externalId": None, "accepted": False},
        },
        given={"state": accepted_state(externalId="user-x")},
    ),
    scenario(
        "a-refused-login-before-the-delete-refuses-it",
        "When the backend refuses the login that had to go before the delete, the device never got on that user, so the deletion is refused rather than erasing the previous user.",
        [
            call("initialize"),
            {"backend": {"answers": [answer("put", 400, body={"external_id": ["Invalid."]})]}},
            {"together": [call("login", externalId="user-x"), call("deleteRecipient")]},
        ],
        {
            "puts": [put(2, external_id=None), put(3, external_id="user-x")],
            "deletes": [],
            "results": {"2.1": "refused"},
            "errors": [{"code": "external_id_refused"}],
            "state": {"installationId": "<installation 1>", "externalId": None},
        },
        given={"state": accepted_state()},
    ),
    scenario(
        "a-pending-delete-keeps-its-own-scopes-identity-provider",
        "An initialize for another scope while a deletion is pending is held, its identity token provider too: the deletion's token comes from the provider of the backend it goes to.",
        [
            call("initialize", identityTokenProvider=["token-x", "token-y"]),
            {"backend": {"answers": [answer("delete", 401, body={"error": "Identity refused.", "error_code": "identity_token_expired"}, hold=True)]}},
            call("deleteRecipient"),
            call("initialize", baseUrl="https://example.com/", identityTokenProvider=["token-other"]),
            {"release": True},
        ],
        {
            "deletes": [delete(authorization="token-x"), delete(authorization="token-y")],
            "results": {"2": "deleted"},
            "identityTokenRequests": ["user-x", "user-x"],
        },
        given={"state": DELETED_USER},
    ),
    scenario(
        "a-delete-before-initialize-is-refused",
        "deleteRecipient before initialize reports not_initialized, sends nothing and answers refused.",
        [call("deleteRecipient")],
        {"deletes": [], "results": {"0": "refused"}, "errors": [{"code": "not_initialized"}]},
    ),
]


def write(output):
    """Writes one JSON file per topic into output and answers the scenario count."""
    output.mkdir(parents=True, exist_ok=True)
    names = set()
    for file_name, scenarios in files.items():
        for entry in scenarios:
            assert entry["name"] not in names, f"two scenarios are named {entry['name']}"
            names.add(entry["name"])
        text = json.dumps({"scenarios": scenarios}, indent=2, ensure_ascii=False) + "\n"
        (output / f"{file_name}.json").write_text(text, encoding="utf-8")
    return len(names)


def check():
    """Answers the JSON files that differ from what this script writes, or are missing or extra."""
    with tempfile.TemporaryDirectory() as temporary:
        generated = pathlib.Path(temporary)
        write(generated)
        expected = {path.name: path.read_text(encoding="utf-8") for path in generated.glob("*.json")}
    committed = {path.name: path.read_text(encoding="utf-8") for path in DIRECTORY.glob("*.json")}
    return sorted(name for name in expected.keys() | committed.keys() if expected.get(name) != committed.get(name))


if __name__ == "__main__":
    if sys.argv[1:] == ["--check"]:
        stale = check()
        if stale:
            sys.exit(f"Out of date with generate_scenarios.py: {', '.join(stale)}. Run it and commit the result.")
        print("The scenario files match generate_scenarios.py.")
    elif sys.argv[1:]:
        sys.exit("Usage: generate_scenarios.py [--check]")
    else:
        print(f"{write(DIRECTORY)} scenarios in {len(files)} files")
