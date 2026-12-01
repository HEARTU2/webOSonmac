// SPDX-FileCopyrightText: 2026 HEARTU2
// SPDX-License-Identifier: GPL-3.0-only
enyo.kind({
    name: "App",
    kind: enyo.VFlexBox,
    components: [
        {content: "Hello Enyo", style: "padding:14px; font-size:20px;"},
        {content: "This is the original Enyo 0.10 framework running inside webOS 2.2.4.", style: "padding:0 14px 14px;"},
        {kind: "Button", caption: "Tap me", style: "margin:14px;",
         onclick: "tapped"},
        {name: "count", content: "Taps: 0", style: "padding:14px;"}
    ],
    taps: 0,
    tapped: function() {
        this.taps++;
        this.$.count.setContent("Taps: " + this.taps);
    }
});
