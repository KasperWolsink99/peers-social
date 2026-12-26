"""Real-scheduler scenarios; launch overrides isolate triggers without changing protocol code."""
import time

import pytest

from support.client import wait_until
from test_peer_sync import prepare, discover, connect, wait_post, wait_synced


def connected(peer_apps):
    alice, bob, relay = prepare(peer_apps)
    discover(alice, bob, relay)
    connect(alice, bob)
    return alice, bob, relay


def cursor(app):
    return max((event["sequence"] for event in app.sync_events()), default=0)


def starts(app, after):
    return [event for event in app.sync_events()
            if event["sequence"] > after and event["kind"] == "started"]


def wait_start(app, after, reason):
    return wait_until(lambda: starts(app, after),
                      lambda events: any(event["reason"] == reason for event in events))


def assert_quiet(apps, cursors, duration):
    deadline = time.monotonic() + duration
    while time.monotonic() < deadline:
        for app, after in zip(apps, cursors):
            assert starts(app, after) == []
        time.sleep(0.05)


@pytest.mark.parametrize("sync_timing", [dict(debounce=0.5, maximum_wait=3, fallback=120)], indirect=True)
@pytest.mark.parametrize("fail_refresh", [False, True])
def test_local_change_syncs_without_manual_request(peer_apps, photo_bytes, fail_refresh):
    alice, bob, _ = connected(peer_apps)
    after = cursor(alice)
    if fail_refresh:
        alice.feed_window("failNextRead")
    post = alice.create_post("Automatic update", photo_bytes)
    wait_post(bob, post)
    assert [event["reason"] for event in starts(alice, after)] == ["localDataChanged"]


@pytest.mark.parametrize("sync_timing", [dict(debounce=3, maximum_wait=30, fallback=120)], indirect=True)
def test_each_change_resets_debounce(peer_apps, photo_bytes):
    alice, bob, _ = connected(peer_apps)
    marks = [cursor(alice), cursor(bob)]
    first = alice.create_post("First", photo_bytes)
    assert_quiet([alice, bob], marks, 2)
    second = alice.create_post("Second", photo_bytes)
    # Beyond the first deadline, but comfortably before the reset deadline.
    assert_quiet([alice, bob], marks, 2)
    assert bob.get_feed() == []
    wait_post(bob, second)
    wait_post(bob, first)
    assert len(starts(alice, marks[0])) == 1


@pytest.mark.parametrize("sync_timing", [dict(debounce=3, maximum_wait=5, fallback=120)], indirect=True)
def test_continuous_changes_reach_maximum_wait(peer_apps, photo_bytes):
    alice, bob, _ = connected(peer_apps)
    after = cursor(alice)
    first = alice.create_post("First", photo_bytes)
    deadline = time.monotonic() + 9
    while not starts(alice, after):
        assert time.monotonic() < deadline, "Continuous edits postponed sync past maximum wait"
        alice.create_post("Still editing", photo_bytes)
        time.sleep(0.5)
    assert starts(alice, after)[0]["reason"] == "localDataChanged"
    wait_post(bob, first)


@pytest.mark.parametrize("sync_timing", [dict(debounce=120, maximum_wait=120, fallback=3)], indirect=True)
def test_periodic_fallback_delivers_changes(peer_apps, photo_bytes):
    alice, bob, _ = connected(peer_apps)
    marks = [cursor(alice), cursor(bob)]
    post = alice.create_post("Fallback update", photo_bytes)
    wait_post(bob, post)
    events = starts(alice, marks[0]) + starts(bob, marks[1])
    assert events and all(event["reason"] == "periodic" for event in events)


@pytest.mark.parametrize("sync_timing", [dict(debounce=120, maximum_wait=120, fallback=120)], indirect=True)
def test_manual_sync_bypasses_debounce(peer_apps, photo_bytes):
    alice, bob, _ = connected(peer_apps)
    after = cursor(alice)
    post = alice.create_post("Manual update", photo_bytes)
    alice.sync()
    wait_post(bob, post)
    assert [event["reason"] for event in starts(alice, after)] == ["manual"]


@pytest.mark.parametrize("sync_timing", [dict(debounce=120, maximum_wait=120, fallback=120)], indirect=True)
def test_reconnect_syncs_without_waiting_for_timers(peer_apps, photo_bytes):
    alice, bob, relay = connected(peer_apps)
    relay.set_nearby("alice", "bob", False)
    for app in (alice, bob):
        wait_until(app.peers, lambda state: not state["peers"])
    post = alice.create_post("While apart", photo_bytes)
    marks = [cursor(alice), cursor(bob)]
    discover(alice, bob, relay)
    wait_post(bob, post)
    events = starts(alice, marks[0]) + starts(bob, marks[1])
    assert events and all(event["reason"] == "peerConnected" for event in events)
    assert not bob.peers().get("incomingRequest")


@pytest.mark.parametrize("sync_timing", [dict(debounce=0.5, maximum_wait=2, fallback=120)], indirect=True)
@pytest.mark.parametrize("trigger", ["localDataChanged", "manual"])
def test_busy_sync_queues_one_follow_up(peer_apps, photo_bytes, trigger):
    alice, bob, relay = connected(peer_apps)
    after = cursor(alice)
    relay.hold_payloads("alice", "bob")
    try:
        alice.sync()
        wait_start(alice, after, "manual")
        post = alice.create_post("During an exchange", photo_bytes)
        if trigger == "manual":
            alice.sync()
            alice.sync()
        # Let the data debounce expire while the initial exchange is still held.
        time.sleep(1.5)
        assert len(starts(alice, after)) == 1
        assert bob.get_feed() == []
    finally:
        relay.hold_payloads("alice", "bob", False)
    wait_until(lambda: starts(alice, after), lambda events: len(events) == 2)
    wait_post(bob, post)
    wait_synced(alice)
    wait_synced(bob)
    events = starts(alice, after)
    assert events[1]["reason"] == trigger
    assert len([e for e in alice.sync_events()
                if e["sequence"] > after and e["kind"] == "completed" and e["succeeded"]]) == 2


@pytest.mark.parametrize("sync_timing", [dict(debounce=120, maximum_wait=120, fallback=3)], indirect=True)
def test_periodic_trigger_during_sync_does_not_queue_follow_up(peer_apps):
    alice, bob, relay = connected(peer_apps)
    # Only the lower profile ID owns the fallback timer. Hold its outgoing
    # exchange so that timer expires on a device that is demonstrably busy.
    initiator = min((alice, bob), key=lambda app: app.get_profile()["id"])
    marks = [cursor(alice), cursor(bob)]
    relay.hold_payloads("alice", "bob")
    try:
        initiator.sync()
        wait_until(lambda: starts(alice, marks[0]) + starts(bob, marks[1]), bool)
        time.sleep(4)
        events = starts(alice, marks[0]) + starts(bob, marks[1])
        assert [event["reason"] for event in events] == ["manual"]
    finally:
        relay.hold_payloads("alice", "bob", False)
    wait_synced(alice)
    wait_synced(bob)
    marks = [cursor(alice), cursor(bob)]
    assert_quiet([alice, bob], marks, 1)


@pytest.mark.parametrize("sync_timing", [dict(debounce=120, maximum_wait=120, fallback=6)], indirect=True)
def test_successful_manual_sync_restarts_fallback(peer_apps):
    alice, bob, _ = connected(peer_apps)
    time.sleep(3.5)
    after = cursor(alice)
    alice.sync()
    wait_start(alice, after, "manual")
    wait_synced(alice)
    wait_synced(bob)
    marks = [cursor(alice), cursor(bob)]
    # Cross the original fallback deadline, but stay before the new one.
    assert_quiet([alice, bob], marks, 3.5)
    wait_until(lambda: starts(alice, marks[0]) + starts(bob, marks[1]),
               lambda events: any(e["reason"] == "periodic" for e in events))


@pytest.mark.parametrize("sync_timing", [dict(debounce=0.5, maximum_wait=3, fallback=120)], indirect=True)
def test_received_changes_forward_once_to_other_connected_peers(three_peer_apps, photo_bytes):
    alice, bob, charlie, relay = three_peer_apps
    for name, app in (("alice", alice), ("bob", bob), ("charlie", charlie)):
        app.create_profile(username=name, name=name.title(), postVisibility=2)
    wait_until(relay.registered, lambda endpoints: endpoints == {"alice", "bob", "charlie"})
    discover(alice, bob, relay)
    connect(alice, bob)
    relay.set_nearby("bob", "charlie")
    wait_until(bob.peers, lambda state: any(p["endpointId"] == "charlie" for p in state["peers"]))
    bob.connect("charlie")
    wait_until(charlie.peers, lambda state: bool(state.get("incomingRequest")))
    charlie.respond("bob", True)
    # Let connection graph propagation settle before recording the content change.
    def settled():
        for app in (alice, bob, charlie):
            wait_synced(app)
        return [cursor(app) for app in (alice, bob, charlie)]
    previous = settled()
    deadline = time.monotonic() + 15
    while True:
        time.sleep(2)
        current = settled()
        if previous == current:
            break
        assert time.monotonic() < deadline, "Connection graph sync did not settle"
        previous = current
    post = alice.create_post("For friends of friends", photo_bytes)
    wait_post(charlie, post)
    for app in (alice, bob, charlie):
        wait_synced(app)
    assert any(e["endpointId"] == "charlie" and e["reason"] == "localDataChanged"
               for e in starts(bob, current[1]))
    marks = [cursor(app) for app in (alice, bob, charlie)]
    assert_quiet([alice, bob, charlie], marks, 2)


@pytest.mark.parametrize("sync_timing", [dict(debounce=120, maximum_wait=120, fallback=120)], indirect=True)
def test_simultaneous_sync_requests_converge(peer_apps, photo_bytes):
    alice, bob, relay = connected(peer_apps)
    peers = [(app, cursor(app)) for app in (alice, bob)]
    # Neither initiator can see the other's request until both have started.
    relay.hold_payloads("alice", "bob")
    try:
        first = alice.create_post("Alice's post", photo_bytes)
        second = bob.create_post("Bob's post", photo_bytes)
        for app, mark in peers:
            app.sync()
            wait_start(app, mark, "manual")
        assert alice.get_feed() == [first]
        assert bob.get_feed() == [second]
    finally:
        relay.hold_payloads("alice", "bob", False)

    for app, mark in peers:
        events = wait_until(app.sync_events, lambda events: any(
            e["sequence"] > mark and e["kind"] == "completed" for e in events))
        assert [e["succeeded"] for e in events
                if e["sequence"] > mark and e["kind"] == "completed"] == [True]
        wait_synced(app)
        wait_post(app, first)
        wait_post(app, second)
        assert len(app.get_feed()) == 2

    # A fresh mutation proves the collision left the session usable.
    third = bob.create_post("After the collision", photo_bytes)
    bob.sync()
    wait_post(alice, third)
    for app, _ in peers:
        wait_synced(app)
        assert len(app.get_feed()) == 3


@pytest.mark.parametrize("sync_timing", [dict(inactivity=3, debounce=120, fallback=120)], indirect=True)
def test_stalled_exchange_expires_and_reconnects(peer_apps, photo_bytes):
    alice, bob, relay = connected(peer_apps)
    mark = cursor(alice)
    relay.hold_payloads("alice", "bob")
    alice.sync()
    wait_start(alice, mark, "manual")
    post = alice.create_post("Queued while stalled", photo_bytes)
    alice.sync()
    wait_until(alice.sync_events, lambda events: any(
        event["sequence"] > mark and event["kind"] == "completed" and not event["succeeded"]
        for event in events))
    # Disconnect discards held packets. The existing friendship automatically reconnects.
    wait_post(bob, post)
    wait_synced(alice)
    wait_synced(bob)
    assert not bob.peers().get("incomingRequest")


def separated_friends(peer_apps):
    alice, bob, relay = connected(peer_apps)
    relay.set_nearby("alice", "bob", False)
    for app in (alice, bob):
        wait_until(app.peers, lambda state: not state["peers"])
    ordered = sorted([(alice, "alice"), (bob, "bob")], key=lambda pair: pair[0].get_profile()["id"])
    return ordered[0], ordered[1], relay


@pytest.mark.parametrize("fault", [None, "fail", "stall"], ids=["one-way", "transient", "timeout"])
def test_one_way_rediscovery_recovers(peer_apps, photo_bytes, fault):
    lower, higher, relay = separated_friends(peer_apps)
    # Only the fallback initiator sees the peer in the one-way case.
    (observer, source), (other, target) = (higher, lower) if fault is None else (lower, higher)
    post = observer.create_post("After one-way discovery", photo_bytes)
    before = len(relay.requests())
    relay.rediscover(source, target, fault=fault)
    if fault:
        wait_until(observer.peers, lambda state: bool(state.get("error")), timeout=26)
    wait_post(other, post)
    wait_synced(observer)
    wait_synced(other)
    assert relay.requests()[before:] == [(source, target)] * (2 if fault else 1)
    assert not observer.peers().get("error")
    assert not other.peers().get("incomingRequest")


def test_rejected_reconnect_requires_manual_retry(peer_apps):
    (observer, source), (other, target), relay = separated_friends(peer_apps)
    before = len(relay.requests())
    relay.rediscover(source, target, fault="reject")
    wait_until(observer.peers, lambda state: bool(state.get("error")))
    # Observe past the first transient retry deadline.
    deadline = time.monotonic() + 3
    while time.monotonic() < deadline:
        assert relay.requests()[before:] == [(source, target)]
        time.sleep(0.1)
    observer.connect(target)
    wait_synced(observer)
    wait_synced(other)
    assert not observer.peers().get("error")
