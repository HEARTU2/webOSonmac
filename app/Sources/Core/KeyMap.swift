// SPDX-FileCopyrightText: 2026 HEARTU2
// SPDX-License-Identifier: GPL-3.0-only
import AppKit

package enum KeyMap {
    private static let special: [UInt16: String] = [
        36: "ret", 48: "tab", 51: "backspace", 53: "esc",
        117: "delete", 115: "home", 119: "end", 116: "pgup", 121: "pgdn",
        123: "left", 124: "right", 125: "down", 126: "up",
        122: "f1", 120: "f2", 99: "f3", 118: "f4", 96: "f5", 97: "f6",
        98: "f7", 100: "f8", 101: "f9", 109: "f10", 103: "f11", 111: "f12",
        49: "spc", 75: "kp_divide", 67: "kp_multiply",
        78: "kp_subtract", 69: "kp_add", 76: "kp_enter", 65: "kp_decimal",
        82: "kp_0", 83: "kp_1", 84: "kp_2", 85: "kp_3", 86: "kp_4",
        87: "kp_5", 88: "kp_6", 89: "kp_7", 91: "kp_8", 92: "kp_9",
    ]

    private static let plain: [Character: String] = [
        "a": "a", "b": "b", "c": "c", "d": "d", "e": "e", "f": "f",
        "g": "g", "h": "h", "i": "i", "j": "j", "k": "k", "l": "l",
        "m": "m", "n": "n", "o": "o", "p": "p", "q": "q", "r": "r",
        "s": "s", "t": "t", "u": "u", "v": "v", "w": "w", "x": "x",
        "y": "y", "z": "z",
        "0": "0", "1": "1", "2": "2", "3": "3", "4": "4",
        "5": "5", "6": "6", "7": "7", "8": "8", "9": "9",
        " ": "spc", "-": "minus", "=": "equal", "[": "bracket_left",
        "]": "bracket_right", "\\": "backslash", ";": "semicolon",
        "'": "apostrophe", "`": "grave_accent", ",": "comma",
        ".": "dot", "/": "slash",
    ]

    private static let unshift: [Character: (Character, Bool)] = [
        "!": ("1", true), "@": ("2", true), "#": ("3", true), "$": ("4", true),
        "%": ("5", true), "^": ("6", true), "&": ("7", true), "*": ("8", true),
        "(": ("9", true), ")": ("0", true),
        "_": ("-", true), "+": ("=", true), "{": ("[", true), "}": ("]", true),
        "|": ("\\", true), ":": (";", true), "\"": ("'", true),
        "~": ("`", true), "<": (",", true), ">": (".", true), "?": ("/", true),
    ]

    /// Returns the QEMU qcode sequence for a key event, or nil if unmapped.
    package static func codes(for event: NSEvent) -> [String]? {
        // macOS command shortcuts remain with AppKit. Guest Control/Option and
        // Shift combinations, including arrows/function keys, must retain mods.
        guard !event.modifierFlags.contains(.command) else { return nil }
        var modifiers: [String] = []
        if event.modifierFlags.contains(.control) { modifiers.append("ctrl") }
        if event.modifierFlags.contains(.option) { modifiers.append("alt") }
        let shift = event.modifierFlags.contains(.shift)
        if let s = special[event.keyCode] {
            return modifiers + (shift ? ["shift", s] : [s])
        }
        guard let chars = event.charactersIgnoringModifiers, let ch = chars.first else { return nil }
        if ch.isUppercase, let lower = ch.lowercased().first, plain[lower] != nil {
            return modifiers + ["shift", plain[lower]!]
        }
        if let (base, needsShift) = unshift[ch], let q = plain[base] {
            return modifiers + (needsShift ? ["shift", q] : [q])
        }
        if let q = plain[ch] {
            return modifiers + ((shift && ch.isLetter) ? ["shift", q] : [q])
        }
        return nil
    }
}
