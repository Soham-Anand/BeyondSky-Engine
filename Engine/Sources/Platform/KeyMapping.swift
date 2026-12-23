/// Turning macOS key numbers into engine key codes.
///
/// The engine's `KeyCode` is not numbered like the Mac keyboard, so keys go through
/// this table. It uses the physical key positions (the "virtual key codes"), so WASD is
/// the same four keys on every keyboard layout.

import Foundation

public enum KeyMapping {
    /// Mac virtual key code to engine key.
    public static let macTable: [UInt16: KeyCode] = [
        0x00: .a, 0x01: .s, 0x02: .d, 0x03: .f, 0x04: .h, 0x05: .g, 0x06: .z, 0x07: .x,
        0x08: .c, 0x09: .v, 0x0B: .b, 0x0C: .q, 0x0D: .w, 0x0E: .e, 0x0F: .r, 0x10: .y,
        0x11: .t, 0x12: .`1`, 0x13: .`2`, 0x14: .`3`, 0x15: .`4`, 0x16: .`6`, 0x17: .`5`,
        0x18: .equal, 0x19: .`9`, 0x1A: .`7`, 0x1B: .minus, 0x1C: .`8`, 0x1D: .`0`,
        0x1E: .rightBracket, 0x1F: .o, 0x20: .u, 0x21: .leftBracket, 0x22: .i, 0x23: .p,
        0x24: .returnKey, 0x25: .l, 0x26: .j, 0x27: .quote, 0x28: .k, 0x29: .semicolon,
        0x2A: .backslash, 0x2B: .comma, 0x2C: .slash, 0x2D: .n, 0x2E: .m, 0x2F: .period,
        0x30: .tab, 0x31: .space, 0x32: .grave, 0x35: .escape,
        0x38: .leftShift, 0x3C: .rightShift, 0x3B: .leftControl, 0x3E: .rightControl,
        0x3A: .leftOption, 0x3D: .rightOption,
        0x7B: .leftArrow, 0x7C: .rightArrow, 0x7D: .downArrow, 0x7E: .upArrow,
        0x7A: .f1, 0x78: .f2, 0x63: .f3, 0x76: .f4, 0x60: .f5, 0x61: .f6, 0x62: .f7,
        0x64: .f8, 0x65: .f9, 0x6D: .f10, 0x67: .f11, 0x6F: .f12,
    ]

    /// The engine key for a Mac virtual key code, if the engine has one.
    public static func key(forMacKeyCode code: UInt16) -> KeyCode? {
        macTable[code]
    }
}
