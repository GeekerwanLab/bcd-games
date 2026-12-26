// Modified 2026-12-22 for GLaDiOS. Retain the original license and additional notices below.
// SPDX-License-Identifier: GPL-3.0-only
// Copyright 2026 thebcd69 (BCD)
// BCD Material: additional terms under GPL-3.0 section 7 apply; see LICENSE-BCD.md.

import SwiftUI

struct BCDStoreCatalogView: View {
    var searchRequest: Int = 0
    var body: some View { DeckStore(searchRequest:searchRequest) }
}
