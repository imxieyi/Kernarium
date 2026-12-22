// SPDX-License-Identifier: GPL-2.0-or-later

#include "frame.hpp"

#include <sys/socket.h>
#include <unistd.h>

#include <array>
#include <cstdio>
#include <cstdlib>

namespace {

void require(bool condition, const char* message) {
    if (!condition) {
        std::fprintf(stderr, "FAIL clipboard relay: %s\n", message);
        std::exit(1);
    }
}

void hangup(bool complete, bool fromMonitor) {
    using namespace kernarium::relay;
    const Profile profile{5562, "", 1, 44, kMaxFrame};
    Frame toHost(profile);
    Frame toMonitor(profile);
    int source[2]{}, destination[2]{};
    require(socketpair(AF_UNIX, SOCK_STREAM, 0, source) == 0, "open final frame source");
    require(socketpair(AF_UNIX, SOCK_STREAM, 0, destination) == 0, "open final frame destination");
    const std::array<unsigned char, 48> frame{44, 0, 0, 0, 1, 18};
    // Exercise a partly read header and body as well as POLLIN with POLLHUP.
    require(send(source[0], frame.data(), 5, 0) == 5, "send part of final header");
    const pollfd intake{source[1], POLLIN, POLLIN};
    const pollfd peer{destination[1], 0, 0};
    const auto pump = [&](const pollfd& in) {
        return fromMonitor ? forwardPair(in, peer, toMonitor, toHost, POLLHUP)
                : forwardPair(peer, in, toMonitor, toHost, POLLHUP);
    };
    require(pump(intake), "keep the partial header pending");
    const ssize_t rest = complete ? 43 : 42;
    require(send(source[0], frame.data() + 5, rest, 0) == rest, "send final data");
    require(shutdown(source[0], SHUT_WR) == 0, "close the source's write leg");
    const pollfd closed{source[1], POLLIN, POLLIN | POLLHUP};
    require(!pump(closed), "close the pair after drain");
    std::array<unsigned char, 48> received{};
    const ssize_t got = recv(destination[0], received.data(), received.size(), MSG_DONTWAIT);
    if (complete) {
        require(got == 48 && received == frame, "complete final frame lost at hang-up");
    } else {
        require(got == -1 && (errno == EAGAIN || errno == EWOULDBLOCK),
                "truncated final frame was forwarded");
    }
    close(source[0]);
    close(source[1]);
    close(destination[0]);
    close(destination[1]);
}

void nsd() {
    using namespace kernarium::relay;
    const Profile profile{kNsdPort, kNsdMagic, 1, kNsdHeader, kNsdMaximum};
    int endpoints[2]{};
    require(socketpair(AF_UNIX, SOCK_STREAM, 0, endpoints) == 0, "open NSD stream");
    Frame fromGuest(profile, FrameDirection::toHost);
    Frame fromHost(profile, FrameDirection::toGuest);
    const auto pass = [&](auto bytes, Frame& frame) {
        require(send(endpoints[0], bytes.data(), 3, 0) == 3 && frame.read(endpoints[1]) && !frame.ready(),
                "NSD partial header");
        const auto rest = static_cast<ssize_t>(bytes.size() - 3);
        require(send(endpoints[0], bytes.data() + 3, rest, 0) == rest && frame.read(endpoints[1]),
                "validate NSD header");
        if (!frame.ready()) {
            require(frame.read(endpoints[1]) && frame.ready(), "NSD body follows header");
        }
        require(frame.write(endpoints[1]) && !frame.ready(), "forward bounded NSD frame");
        auto forwarded = bytes;
        forwarded.fill(0);
        require(recv(endpoints[0], forwarded.data(), forwarded.size(), MSG_WAITALL)
                        == static_cast<ssize_t>(forwarded.size()) && forwarded == bytes,
                "preserve NSD wire bytes");
    };
    const std::array<unsigned char, 22> start{
        'K', 'N', 'S', 'D', 1, 1, 0, 10, 0, 0, 0, 7, '_', 'd', 'e', 'm', 'o', '.', '_', 't', 'c', 'p'};
    const std::array<unsigned char, 12> failure{'K', 'N', 'S', 'D', 1, 5, 0, 0, 0, 0, 0, 7};
    pass(start, fromGuest);
    pass(failure, fromHost);
    const auto reject = [&](auto header, Frame& frame) {
        require(send(endpoints[0], header.data(), header.size(), 0) == static_cast<ssize_t>(header.size())
                        && !frame.read(endpoints[1]), "reject invalid NSD header before its body");
        frame.clear();
    };
    reject(failure, fromGuest);
    std::array<unsigned char, 12> header{};
    std::copy_n(start.begin(), header.size(), header.begin());
    reject(header, fromHost);
    header[7] = 25;
    reject(header, fromGuest);
    header[7] = 10;
    header[11] = 0;
    reject(header, fromGuest);
    header[11] = 7;
    header[0] = 'M';
    reject(header, fromGuest);
    close(endpoints[0]);
    close(endpoints[1]);
}

}  // namespace

int main() {
    using namespace kernarium::relay;
    const Profile profile{5562, "", 1, 44, kMaxFrame};
    int ends[2]{};
    require(socketpair(AF_UNIX, SOCK_STREAM, 0, ends) == 0, "create test stream");

    Frame frame(profile);
    require(frame.deadline() == Clock::time_point::max(), "an idle stream has no deadline");
    std::array<unsigned char, 48> header{44, 0, 0, 0, 1, 2};
    require(send(ends[0], header.data(), 1, 0) == 1, "send first byte");
    require(frame.read(ends[1]) && !frame.ready()
            && frame.deadline() != Clock::time_point::max(), "first byte begins a frame deadline");
    require(send(ends[0], header.data() + 1, 47, 0) == 47, "send remaining bytes");
    require(frame.read(ends[1]) && !frame.ready(), "body follows the bounded header");
    require(frame.read(ends[1]) && frame.ready(), "read full frame");
    require(frame.write(ends[1]) && !frame.ready(), "forward frame and release buffer");
    std::array<unsigned char, 48> forwarded{};
    require(recv(ends[0], forwarded.data(), forwarded.size(), MSG_WAITALL) == 48
            && forwarded == header, "forward bytes unchanged");

    header[0] = 39;
    require(send(ends[0], header.data(), 44, 0) == 44 && !frame.read(ends[1]), "reject short length");
    frame.clear();
    header[0] = 0xff;
    header[3] = 0x80;
    require(send(ends[0], header.data(), 44, 0) == 44 && !frame.read(ends[1]), "reject oversized length");
    frame.clear();
    header[0] = 40;
    header[3] = 0;
    header[4] = 2;
    require(send(ends[0], header.data(), 44, 0) == 44 && !frame.read(ends[1]), "reject wrong version");

    close(ends[1]);
    close(ends[0]);
    hangup(true, true);
    hangup(true, false);
    hangup(false, true);
    nsd();
    std::puts("PASS clipboard relay framing, final-frame drain, and private NSD wire");
}
