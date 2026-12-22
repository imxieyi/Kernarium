# Private guest Bonjour wire

This is a debug-only discover/resolve/watch bridge with an opt-in Android
guest implementation. It does not enable discovery in the shipped app
configuration or replace the guest's DNS/multicast routing. The transport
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

For a local proof, build Andarium in Debug with a local Info.plist
configuration. Keep a user-facing `NSLocalNetworkUsageDescription` and add
only the exact types used by the test to the `NSBonjourServices` array
(for example, `_demo._tcp`). Launch that signed build with the opt-in above
and request discovery for the declared type from an eligible Android app.
The first foreground system browse prompts for Local Network access if
undetermined. If the browse fails or access is denied, the bridge stops
that request. After granting access in iOS Settings, retry discovery from
the Android app. The launch argument cannot add types to the signed
bundle. The host uses Foundation's `NetServiceBrowser` and
`NetService` for declared types in `local.`; it does not transmit raw
multicast or broadcast or browse arbitrary types. This does not require the
multicast entitlement, but still requires Local Network permission. See
[Apple TN3179](https://developer.apple.com/documentation/technotes/tn3179-understanding-local-network-privacy).

The same debug opt-in and service declaration select
`androidboot.kernarium.nsd=1` for normal boots. Without it Android init
does not start the separately labelled NSD relay. The relay accepts only
host-CID vsock and the local UID/SELinux identity of `system_server`.
It can hold a connected host before the first eligible Android request.
It does not grant Android apps access to the private socket, vsock,
multicast, or new framework APIs.

The pinned Connectivity patch hooks ordinary Java NSD discovery, resolve,
and service-info callbacks after Android's permission and request checks.
It preserves Android's native discovery path, service/TXT filters, and
requested network. Only a request using the calling UID's active
non-VPN, unrestricted Wi-Fi or Ethernet network can add host results.
Subtypes, permission-picker flows, prior-approval-only requests, legacy
clients and nonmatching network/interface requests keep Android's normal
path. Named callbacks only receive their requested instance. The bridge
rechecks permission and network identity before delivery, and while active.
It stops on stop/unregister, binder death, permission or network loss, and
invalidates pending results on socket closure. No host-scoped IPv6 address
is returned to the guest. Results from Android's original backend may
still coexist with host results; validate that on a matching guest fixture.

## Guest validation and installation

The producer requires Linux x86_64, 64 GiB actual RAM and 400 GiB available
on its work filesystem. Reuse an already prepared, matching source/output
workspace if one is available. Verify the pinned source with
`build/preflight.sh --source-only` and use the repository's patch-application
and offline build scripts. Start by compiling Connectivity, the private relay
and relevant SELinux modules; run `KernariumNsdWireTest` on that toolchain.
Build and verify a local proof image with `build-aosp.sh` and
`assemble-image.sh` before staging it in a new disposable instance.
Verify an allowed fixture, undeclared type, denied permission, cancellation,
host disconnect and VPN/mismatching Network. Compare unmodified boot behavior
and check that normal app builds do not declare test Bonjour types.

A lone Connectivity JAR/APEX swap is not a verified image: init registration
and policy span the independently checked system_ext partition, and the
release validates partition hashes and image identity. An unsigned proof
always uses a disposable instance and cannot replace a populated Android
guest. An in-place replacement requires the matching signed Android release
identity and build/data layout checks, as well as compatible iOS app signing.
Never uninstall the original app to work around an update rejection.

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
