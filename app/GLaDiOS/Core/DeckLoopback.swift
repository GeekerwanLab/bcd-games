// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright 2026 GeekerwanLab
// Madeira Converter Exception: see LICENSE-EXCEPTION.md
import Foundation

/// Clean-room local loopback addressing constants shared by the host app's
/// JIT/VPN status UI and tunnel manager.
enum DeckLoopback {
    static let host = "10.7.1.1"
    static let peer = "10.7.0.1"
    static let mask = "255.255.255.255"
    static let lifetime: TimeInterval = 120
}
