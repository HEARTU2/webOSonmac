// SPDX-FileCopyrightText: 2026 HEARTU2
// SPDX-License-Identifier: GPL-3.0-only
function MainAssistant() {
    this.taps = 0;
}

MainAssistant.prototype.setup = function() {
    this.controller.setupWidget('tapButton',
        {label: 'Tap me'},
        {buttonLabel: 'Tap me', disabled: false});
    this.controller.listen('tapButton', Mojo.Event.tap, this.tapped.bind(this));
    this.controller.get('status').update('Installed from an IPK. No taps yet.');
};

MainAssistant.prototype.tapped = function() {
    this.taps += 1;
    this.controller.get('status').update('Taps: ' + this.taps);
};

MainAssistant.prototype.activate = function() {};
MainAssistant.prototype.deactivate = function() {};
MainAssistant.prototype.cleanup = function() {};
