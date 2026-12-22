# Private guest Bonjour wire

This is the host half of a discovery bridge. It does not enable discovery in
the shipped Android guest or replace its DNS/multicast routing. The transport
must be the host-initiated stream to a privileged guest relay; never expose it
as a TCP listener. An app's NSD call first goes through Android's own
permission/Network checks. Relay only standard local service-type requests for
which those checks succeed. Stop each request on Android cancellation,
permission loss, or listener death. Neither the relay nor this host code
changes those checks.

The debug host connects to the guest on vsock port 5565 only when launched
with `--enable-lan-discovery-bridge`, its signed bundle declares service
types, and a normal Android boot is complete and in the foreground. The
ordinary shipped configuration does not opt in or declare test types. There
is no host TCP listener. A failed connect is harmless on an unmodified guest.

The Android relay's opt-in wire profile accepts this fixed port and frame
format only from the `system_server` UID and SELinux context. The relay can
hold the host socket before that private Android client becomes active. Its
KNSD codec is exercised with local stream sockets; it has no init service
registration or NSD client in this source yet. A matching guest image must add
a labelled private socket and route requests after Android permission checks
before any on-device discovery can be tested.

A connection has a single policy owner: the caller opens it only after
explicit iOS opt-in and closes it when that opt-in is withdrawn, the guest
shuts down, the app suspends browsing, or the connection is lost. After
closure outstanding Bonjour operations are stopped and stale callbacks are
ignored. App-declared Bonjour types remain the host-side allowlist. Rejection
of a type is a request failure, not a fallback to raw multicast.

A frame starts with ASCII `KNSD`, byte version 1, byte opcode, 16-bit payload
length, and a nonzero 32-bit listener ID. Integers are unsigned big endian.
Request IDs identify live requests on this stream, not app UIDs. Keep writes
ordered and match replies by ID.

| Direction | Opcode | Payload |
| --- | ---: | --- |
| guest → host | 1 | ASCII service type, e.g. `_demo._tcp.` |
| guest → host | 2 | empty (stop) |
| host → guest | 3 | UTF-8 service name, port, address count, numeric addresses, TXT length and bytes |
| host → guest | 4 | UTF-8 service name (lost) |
| host → guest | 5 | empty (rejected or browse failed) |

A name or address has a leading byte UTF-8 length; port and TXT length are
16-bit. The address count is one byte. An empty TXT payload means no TXT data.
Found updates replace the prior record of the same name within that request.
A service type is at most 24 bytes, a name at most 63 bytes, addresses at most
16 of 45 bytes each, and TXT at most 1,300 bytes. At most eight simultaneous
requests are accepted. Malformed requests or reuse of a still-live ID are
connection errors. No request accepts an arbitrary host/domain, advertises a
guest service, or connects to a discovered endpoint.
