import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Conservative rejection of obvious non-global and special-use addresses.
/// Does not establish routability, OpenAI eligibility, or the real Codex route.
enum IPPublicAddress {
    static func isPublic(_ value:String) -> Bool {
        if IPCheckParser.validAddress(value,family:"IPv4") {
            var addr = in_addr()
            guard value.withCString({ inet_pton(AF_INET,$0,&addr) }) == 1 else { return false }
            let b = withUnsafeBytes(of:&addr) { Array($0) }
            return !(b[0] == 0 || b[0] == 10 || b[0] == 127 || b[0] >= 224 ||
                b[0] == 100 && (64...127).contains(b[1]) ||
                b[0] == 169 && b[1] == 254 ||
                b[0] == 172 && (16...31).contains(b[1]) ||
                b[0] == 192 && (b[1] == 168 || b[1] == 0 && (b[2] == 0 || b[2] == 2) || b[1] == 88 && b[2] == 99) ||
                b[0] == 198 && (b[1] == 18 || b[1] == 19 || b[1] == 51 && b[2] == 100) ||
                b[0] == 203 && b[1] == 0 && b[2] == 113)
        }
        if IPCheckParser.validAddress(value,family:"IPv6") {
            var addr = in6_addr()
            guard value.withCString({ inet_pton(AF_INET6,$0,&addr) }) == 1 else { return false }
            let b = withUnsafeBytes(of:&addr) { Array($0) }
            return b[0] & 0xe0 == 0x20 &&
                !(b[0] == 0x20 && b[1] == 1 && (b[2] <= 1 || b[2] == 0x0d && b[3] == 0xb8)) &&
                !(b[0] == 0x20 && b[1] == 2) &&
                !(b[0] == 0x3f && b[1] == 0xff)
        }
        return false
    }
}
