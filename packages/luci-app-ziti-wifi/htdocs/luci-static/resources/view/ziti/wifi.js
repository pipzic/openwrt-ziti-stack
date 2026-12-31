// SPDX-License-Identifier: Apache-2.0
'use strict';
'require view';
'require form';
'require rpc';
'require ui';
'require dom';
'require poll';
'require ziti.common as common';

var callStatus = rpc.declare({
	object: 'ziti_wifi', method: 'status', expect: { }
});
var callConfig = rpc.declare({
	object: 'ziti_wifi', method: 'config', expect: { }
});
var callRadios = rpc.declare({
	object: 'ziti_wifi', method: 'radios', expect: { }
});
var callCheck = rpc.declare({
	object: 'ziti_wifi', method: 'check', expect: { }
});
var callApply = rpc.declare({
	object: 'ziti_wifi', method: 'apply',
	params: [ 'ssid', 'key', 'encryption', 'bands', 'identity', 'hidden', 'isolate', 'dns_public', 'maxassoc', 'confirm_open' ],
	expect: { }
});
var callSetEnabled = rpc.declare({
	object: 'ziti_wifi', method: 'set_enabled', params: [ 'enabled' ], expect: { }
});
var callDelete = rpc.declare({
	object: 'ziti_wifi', method: 'delete', expect: { }
});
var callJob = rpc.declare({
	object: 'ziti_wifi', method: 'job_status', expect: { }
});
var callIdentities = rpc.declare({
	object: 'ziti', method: 'list_identities', expect: { }
});

// Text from outside (names, identities, answers of the router) always goes in as a text
// node: a lone string child of E() would be read as HTML.
function T(tag, attrs, text) {
	return E(tag, attrs, [ String(text) ]);
}

function bandName(b) {
	return b == '2g' ? _('2.4 GHz') : b == '5g' ? _('5 GHz') : String(b);
}

function backendError(err) {
	switch (err.code) {
	case 'invalid_args':        return _('Some of the settings are not valid.') + (err.message ? ' (' + err.message + ')' : '');
	case 'no_identity':         return _('Choose an identity for this Wi-Fi.');
	case 'not_found':           return _('The identity no longer exists.');
	case 'name_taken':          return _('Something on the router already uses a name this network needs: %s').format(err.message || '');
	case 'subnet_overlap':      return _('The address range of this Wi-Fi overlaps with another network on the router.');
	case 'table_taken':
	case 'priority_taken':      return _('Routing settings of another program are in the way of this Wi-Fi.');
	case 'no_radio':            return _('The router has no radio for the chosen bands.');
	case 'radio_off':           return _('A chosen radio is off. Turn it on under Network > Wireless first.');
	case 'no_wpad':             return _('The installed Wi-Fi software cannot do this kind of security.');
	case 'no_sae':              return _('The installed Wi-Fi software cannot do WPA3.');
	case 'ap_limit':            return _('The radio cannot carry one more Wi-Fi network.');
	case 'router_choice_needed': return _('The router is not set to one identity yet. Choose it on the Settings page.');
	case 'low_memory':          return _('The router has too little free memory for a second Ziti connection.');
	case 'open_not_confirmed':  return _('Tick the box to confirm that the network is open.');
	case 'busy':
		// The script names the unsaved settings it found; any other busy is a running job.
		if (/^(staged|wireless|network|dhcp|firewall|ziti_wifi)$/.test(err.message || ''))
			return _('There are unsaved changes in LuCI (%s). Save or discard them, then try again.').format(err.message == 'staged' ? _('network settings') : err.message);
		return _('Another operation is still running. Try again when it finishes.');
	case 'no_network':          return _('There is no Wi-Fi network.');
	case 'reload_failed':       return _('Cannot start the Ziti connection of this Wi-Fi.');
	case 'conflict':            return _('Something on the router is in the way of this Wi-Fi.');
	case 'apply_failed':        return _('The change did not work and was undone. The network is as it was before.');
	case 'rollback_incomplete': return _('The change did not work, and the old settings could not be put back completely. Press Check, then Repair or Delete.');
	case 'status_failed':       return _('Cannot read the state of the Wi-Fi network.');
	case 'check_failed':        return _('Cannot check the Wi-Fi network.');
	case 'lost':                return _('The router did not return the result. Reload the page to see the current state.');
	default:                    return _('Error: %s').format(err.code + (err.message ? ' (' + err.message + ')' : ''));
	}
}

function stepText(step) {
	switch (step) {
	case 'check':    return _('Checking the settings...');
	case 'firewall': return _('Closing every way out except Ziti...');
	case 'network':  return _('Creating the network...');
	case 'service':  return _('Starting the name server and the Ziti connection...');
	case 'wireless': return _('Waiting for the Wi-Fi to start. On some 5 GHz channels this takes a minute or more...');
	case 'rollback': return _('Something went wrong. Putting the old settings back...');
	default:         return null;
	}
}

function warningText(w) {
	switch (w.code) {
	case 'no_radio': return _('No radio for %s: that band was skipped.').format(bandName(w.arg));
	case 'radio_off': return _('The %s radio is off: that band was skipped.').format(bandName(w.arg));
	case 'radar_wait': return _('The %s network starts later: on this channel the router has to listen for radar first. That takes from one to ten minutes.').format(bandName(w.arg));
	default:         return _('Warning: %s').format((w.code || '') + (w.arg ? ' ' + w.arg : ''));
	}
}

function checkText(c) {
	var arg = c.arg || '';
	switch (c.code) {
	case 'missing':                return _('A part of the Wi-Fi network is missing: %s.').format(arg);
	case 'foreign_zone':           return _('The Wi-Fi bridge was also put into another firewall zone: %s. Clients may reach more than they should. Take it out under Network > Firewall.').format(arg);
	case 'foreign_forwarding':     return _('Another firewall rule lets this Wi-Fi reach %s. Remove it under Network > Firewall.').format(arg);
	case 'in_source_zones':        return _('This Wi-Fi was added to the router\'s tunnel zones. It must not be there.');
	case 'dnsmasq_excludes':       return _('The router\'s DHCP server was told to ignore this Wi-Fi.');
	case 'default_route_missing':  return _('The route into the router\'s Ziti connection is missing.');
	case 'ap_attached_elsewhere':  return _('The access point %s was moved to another network.').format(arg);
	case 'ap_mode':                return _('The access point %s has another mode now, so devices cannot connect to it.').format(arg);
	case 'ap_vlan':                return _('Dynamic VLAN is on for the access point %s. It can put devices into another network, past Ziti.').format(arg);
	case 'foreign_vlan':           return _('The Wi-Fi VLAN %s also belongs to this Wi-Fi and can put devices into another network, past Ziti. In /etc/config/wireless, set its option "iface" to your other access points.').format(arg);
	case 'no_radio':               return _('No radio for %s.').format(bandName(arg));
	case 'radio_off':              return _('The %s radio is off. Turn it on under Network > Wireless.').format(bandName(arg));
	case 'tunnel_not_running':     return _('The Ziti connection of this Wi-Fi is not running.');
	case 'dns_not_running':        return _('The name server of this Wi-Fi is not running.');
	case 'bridge_missing':         return _('The bridge of this Wi-Fi does not exist.');
	case 'no_identity':            return _('This Wi-Fi has no identity chosen.');
	case 'identity_missing':       return _('The identity file of this Wi-Fi no longer exists.');
	case 'router_choice_needed':   return _('The router is not set to one identity yet. Choose it on the Settings page.');
	default:                       return _('Problem: %s').format(c.code + (arg ? ' ' + arg : ''));
	}
}

// Changes made by hand that can open a way past Ziti or break the network.
function openings(st) {
	return (st.checks || []).filter(function (c) {
		return /^(foreign_zone|foreign_forwarding|foreign_vlan|ap_attached_elsewhere|ap_vlan|in_source_zones|dnsmasq_excludes|missing)$/.test(c.code);
	});
}

function routerUnset(st) {
	var mode = (st.router || {}).mode;
	return mode == 'legacy' || mode == 'unset' || (st.identity || {}).mode == 'router_choice_needed';
}

// What the network does right now, in plain words. A closed network is not a fault: that is
// how the kill switch works.
function stateText(st) {
	var net = st.network || {}, idn = st.identity || {}, rt = st.routes || {};

	if (!net.enabled)
		return _('Turned off. Nothing opens from this Wi-Fi.');
	if (routerUnset(st))
		return _('Nothing opens: the router is not set to one identity yet.');
	if (idn.mode == 'none' || !idn.id)
		return _('Nothing opens: no identity chosen.');
	if (net.ap_up === false)
		return _('Nothing opens: the Wi-Fi is not on the air. Check that the radio is on under Network > Wireless. On some 5 GHz channels the start takes up to ten minutes, because the router listens for radar first.');
	if (!(st.tunnel || {}).running)
		return _('Nothing opens: the Ziti connection of this network is not running.');
	if ((st.dns || {}).running === false)
		return _('Nothing opens: the name server of this network is not running.');
	if (idn.state != 'active')
		return _('Nothing opens: the identity is not connected.');
	if (rt.exit)
		return _('Working. The whole internet goes through Ziti (exit found in %s).').format(idn.name || idn.id);
	if (rt.count > 0)
		return _('Working. Only your Ziti services open from this Wi-Fi (%d addresses). Everything else is blocked.').format(rt.count);
	return _('Nothing opens: the identity offers no services.');
}

function yesNo(v) {
	return v ? _('Yes') : _('No');
}

// The plain facts for the curious: what this network is made of and how it is doing.
function detailRows(st) {
	var idn = st.identity || {}, tun = st.tunnel || {}, dns = st.dns || {}, rt = st.routes || {}, names;

	if (!rt.exit)
		names = _('Ziti names work. Other names do not resolve, because this network has no exit.');
	else if ([].concat(dns.public || []).length)
		names = _('All names work and go through Ziti.');
	else
		names = _('Ziti names work. Other names do not resolve, because no DNS server is set in Additional settings.');

	return [
		common.row(_('Wi-Fi identity'), T('span', {}, idn.name || idn.id || '-'),
			idn.mode == 'shared' ? _('The Wi-Fi uses the connection of the router.') :
			idn.mode == 'own' ? _('The Wi-Fi has its own connection, separate from the router.') : null),
		common.row(_('Ziti connection'), T('span', {}, tun.running ? _('Running') + (tun.dev ? ' (' + tun.dev + ')' : '') : _('Not running')),
			/^no-(services|connection|data|routes)$/.test((st.guard || {}).state || '') ?
				_('The router\'s guard bypass affects the LAN only; this network stays closed.') : null),
		common.row(_('Name server'), T('span', {}, dns.running ? _('Running') : _('Not running')), names),
		common.row(_('Addresses open'), T('span', {}, rt.count || 0)),
		common.row(_('Whole internet'), T('span', {}, yesNo(rt.exit))),
		common.row(_('Address range'), T('span', {}, (st.network || {}).subnet || '-'))
	];
}

function bandList(b) {
	return Array.isArray(b) ? b : String(b || '').split(',').filter(function (x) { return x; });
}

// A random password from letters and digits that cannot be mixed up when read aloud.
function generatePassword() {
	var chars = 'ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnpqrstuvwxyz23456789', out = '', buf = new Uint8Array(1);
	while (out.length < 16) {
		window.crypto.getRandomValues(buf);
		if (buf[0] < 256 - (256 % chars.length))
			out += chars.charAt(buf[0] % chars.length);
	}
	return out;
}

function byteLength(s) {
	return new TextEncoder().encode(s).length;
}

function notify(text) {
	ui.addNotification(null, T('p', {}, text), 'danger');
}

// Runs a change with a spinner dialog whose text follows the step the router reports. The
// page reloads after a success; after a failure it stays as it is, with what was typed in.
function change(start) {
	var line = T('p', { 'class': 'spinning' }, _('Working...'));
	ui.showModal(_('Wi-Fi network'), [ line ]);
	return common.runJob(start, callJob, function (step) {
		var t = stepText(step);
		if (t)
			line.textContent = t;
	}).then(function (res) {
		var warnings = (res && res.warnings) || [];
		if (res && res.error) {
			ui.hideModal();
			notify(backendError(res.error));
		}
		else if (warnings.length) {
			ui.showModal(_('Wi-Fi network'), warnings.map(function (w) {
				return T('p', {}, warningText(w));
			}).concat(E('div', { 'class': 'right' }, E('button', {
				'class': 'btn cbi-button',
				'click': function () { location.reload(); }
			}, _('Close')))));
		}
		else {
			location.reload();
		}
	}).catch(function (e) {
		ui.hideModal();
		notify(_('Error: %s').format((e && e.message) || e));
	});
}

return view.extend({
	load: function () {
		// A call that fails gives an empty answer or an exception: both count as no answer.
		return Promise.all([ callStatus, callConfig, callRadios, callIdentities ].map(function (call) {
			return call().catch(function () { return {}; });
		}));
	},

	render: function (loaded) {
		var st = loaded[0] || {}, cfg = loaded[1] || {}, rad = loaded[2] || {}, list = loaded[3] || {};
		var net = st.network || {}, exists = !!net.exists, router = st.router || {}, current = st.identity || {};
		var readonly = (L.hasViewPermission() === false) || null;
		var broken = !st.installed || (exists && !cfg.encryption);
		var s, o, m;

		var data = { net: {
			identity: exists ? current.id : '',
			ssid: exists ? net.ssid : 'Ziti',
			encryption: exists ? cfg.encryption : (rad.sae === false ? 'psk2' : 'sae-mixed'),
			bands: exists ? bandList(net.bands) : null,
			hidden: cfg.hidden ? '1' : '0',
			isolate: cfg.isolate === false ? '0' : '1',
			maxassoc: +cfg.maxassoc || '',
			_override_dns_public: exists && cfg.dns_default === false ? '1' : '0',
			dns_public: cfg.dns_public
		} };
		m = new form.JSONMap(data, _('Wi-Fi through Ziti'),
			_('Kill switch: this network has no way out except through Ziti. If Ziti is not working, nothing opens.'));
		m.readonly = readonly;

		function save() {
			// A wrong field is reported by LuCI itself, in the same way as on the Settings page.
			return m.save().then(function () {
				var d = data.net;
				return change(callApply(
					d.ssid, d.key || undefined, d.encryption, L.toArray(d.bands).join(','), d.identity,
					d.hidden == '1', d.isolate == '1',
					d._override_dns_public == '1' ? L.toArray(d.dns_public).join(' ') : undefined,
					+d.maxassoc || 0, d.confirm_open == '1'
				));
			}, function () { });
		}

		function remove() {
			return change(callDelete());
		}

		// ---- what the network is doing now ----
		var alerts = E('div', {}), online = E('span', {}), state = E('span', {}), details = E('div', {}), checked = E('div', {});
		var toggle = E('button', {
			'disabled': readonly,
			'click': ui.createHandlerFn(this, function () {
				if (net.enabled && !confirm(_('Turn off this Wi-Fi? Devices connected to it will be disconnected.')))
					return;
				return change(callSetEnabled(!net.enabled));
			})
		});

		function warning(kind, content) {
			return E('div', { 'class': 'alert-message ' + kind }, content);
		}

		function show(now) {
			var list = [];
			if (broken)
				list.push(warning('danger', _('Cannot read the state of the Wi-Fi network. Reload the page.')));
			// A removal that was cut short leaves parts behind, and there is no network to delete.
			else if (!exists && (now.checks || []).length)
				list.push(warning('warning', [
					E('p', {}, _('Parts of a deleted Wi-Fi network are still on the router. They do nothing. Create the network again, or remove them.')),
					E('button', {
						'class': 'btn cbi-button cbi-button-remove',
						'disabled': readonly,
						'click': ui.createHandlerFn(this, remove)
					}, _('Remove the leftovers'))
				]));
			if (!broken && routerUnset(now))
				list.push(warning('warning', _('Choose the router identity on the <a href="%s">Settings</a> page first: the Wi-Fi must know which identity the router uses.').format(L.url('admin/services/ziti/settings'))));
			if (exists && openings(now).length)
				list.push(warning('danger', [
					E('p', {}, _('This network was changed by hand and may not be closed. Undo these changes, or press Check and then Repair.')),
					E('ul', {}, openings(now).map(function (c) { return T('li', {}, checkText(c)); }))
				]));
			if ((now.identity || {}).mode == 'shared' && (now.routes || {}).exit && (now.network || {}).enabled)
				list.push(warning('warning', _('This identity has an exit. The router\'s ordinary LAN uses it too, as it does today. Choose another identity for the Wi-Fi, or add the LAN subnet to "Tunnel only for services".')));
			dom.content(alerts, list);

			if (!exists || broken)
				return;
			net = now.network || {};
			online.className = net.enabled ? 'label success' : 'label warning';
			dom.content(online, net.enabled ? _('turned on') : _('turned off'));
			dom.content(state, [ stateText(now) ]);
			dom.content(details, detailRows(now));
			// The button names the action, as on the other pages. It is left alone while it works.
			if (!toggle.classList.contains('spinning')) {
				toggle.className = 'btn cbi-button' + (net.enabled ? ' cbi-button-negative' : '');
				dom.content(toggle, net.enabled ? _('Turn off') : _('Turn on'));
			}
		}

		function check() {
			return callCheck().then(function (res) {
				var found = (res && res.checks) || [];
				if (res && res.error)
					throw new Error(backendError(res.error));
				dom.content(checked, common.row(_('Check result'), found.length ? [
					E('div', {}, found.map(function (c) { return T('div', {}, checkText(c)); })),
					E('button', {
						'class': 'btn cbi-button cbi-button-action',
						'disabled': readonly,
						'click': ui.createHandlerFn(this, save)
					}, _('Repair'))
				] : _('No problems found.'), found.length ? _('Repair creates every part of the network again with the settings below.') : null));
			}).catch(function (e) {
				notify(e.message || e);
			});
		}

		show(st);
		// A failed reading says nothing about the network: the last good one stays.
		poll.add(function () {
			return callStatus().then(function (now) {
				if (now && now.installed && !broken)
					show(now);
			}).catch(function () { });
		}, 5);

		s = m.section(form.NamedSection, 'net', 'net', exists && !broken ? _('Status') : null);
		s.anonymous = true;
		s.option(common.Content, '_alerts').node = alerts;
		if (exists && !broken) {
			s.option(common.Content, '_status').node = E('div', {}, [
				common.row(_('Network'), online),
				common.row(_('State'), state),
				common.row(_('Control'), [
					toggle, ' ',
					E('button', { 'class': 'btn cbi-button cbi-button-action', 'click': ui.createHandlerFn(this, check) }, _('Check')), ' ',
					E('button', {
						'class': 'btn cbi-button cbi-button-remove',
						'disabled': readonly,
						'click': ui.createHandlerFn(this, function () {
							if (confirm(_('Delete the Wi-Fi network? The identity stays in the identity list.')))
								return remove();
						})
					}, _('Delete'))
				]),
				checked,
				common.fold(_('Connection details'), details)
			]);
		}

		// Every value is written on every save: after a failed one LuCI would skip those that look
		// unchanged to it.
		function page() {
			m.children.forEach(function (section) {
				section.children.forEach(function (option) { option.forcewrite = true; });
			});
			return m.render().then(function (mapEl) {
				return E([], [ common.headings(), mapEl ]);
			});
		}
		if (broken)
			return page();

		// ---- the settings ----
		s = m.section(form.NamedSection, 'net', 'net', _('Main settings'), exists ?
			_('While changes are applied, other Wi-Fi networks on the same radio may reconnect.') :
			_('The network does not exist yet. While it is created, other Wi-Fi networks on the same radio may reconnect.'));
		s.anonymous = true;

		// Exactly one identity, and never chosen for the user.
		o = s.option(form.ListValue, 'identity', _('Wi-Fi identity'),
			_('The identity this Wi-Fi uses. With the router identity it shares the connection of the router, with any other it gets its own. New ones are enrolled on the <a href="%s">Identities</a> page.').format(L.url('admin/services/ziti/identities')));
		o.rmempty = false;
		o.value('', _('-- Please choose --'));
		if (!Array.isArray(list.identities))
			o.description = _('Cannot read the list of identities. Reload the page.');
		(list.identities || []).forEach(function (it) {
			o.value(it.id, (it.name || it.id) + (router.mode == 'id' && router.id == it.id ? ' (' + _('router identity') + ')' : ''));
		});
		if (data.net.identity && o.keylist.indexOf(data.net.identity) < 0)
			o.value(data.net.identity, (list.identities ? _('%s (not in the list)') : '%s').format(current.name || current.id));
		o.validate = function () {
			return routerUnset(st) ? _('Choose the router identity on the Settings page first.') : true;
		};

		o = s.option(form.Value, 'ssid', _('Network name (SSID)'));
		o.rmempty = false;
		o.validate = function (section_id, value) {
			return byteLength(value) <= 32 || _('The name is too long: at most 32 characters, about half as many in Cyrillic.');
		};

		// The router's Wi-Fi software tells what it can do; a failed answer hides nothing.
		var missing = false, known = false;
		o = s.option(form.ListValue, 'encryption', _('Encryption'));
		o.rmempty = false;
		[
			[ 'sae-mixed', _('WPA2/WPA3 (recommended)'), 'sae' ],
			[ 'sae',       _('WPA3'), 'sae' ],
			[ 'psk2',      _('WPA2') ],
			[ 'owe',       _('Encrypted, no password'), 'owe' ],
			[ 'none',      _('Open (no password)') ]
		].forEach(function (kind) {
			var off = (kind[2] && rad[kind[2]] === false), mine = (data.net.encryption == kind[0]);
			known = known || mine;
			missing = missing || off;
			if (!off || mine)
				o.value(kind[0], off ? kind[1] + ' - ' + _('not available') : kind[1]);
		});
		if (missing)
			o.description = _('Only what the installed Wi-Fi software can do is listed.');
		// Network > Wireless offers more kinds than this page: such a one has to be replaced.
		if (!known) {
			data.net.encryption = '';
			o.value('', _('-- Please choose --'));
		}

		var hadKey = exists && /^(sae|psk)/.test(cfg.encryption || '');
		o = s.option(form.Value, 'key', _('Password'), _('8 to 63 characters: Latin letters, digits and signs.'));
		o.password = true;
		o.rmempty = hadKey;
		o.placeholder = hadKey ? _('Unchanged') : null;
		[ 'sae-mixed', 'sae', 'psk2' ].forEach(function (kind) { o.depends('encryption', kind); });
		o.validate = function (section_id, value) {
			return value == '' || /^[\x20-\x7e]{8,63}$/.test(value) || _('The password must be 8 to 63 letters, digits or signs (no accents).');
		};
		o.renderWidget = function () {
			var node = form.Value.prototype.renderWidget.apply(this, arguments), input = node.querySelector('input');
			node.appendChild(E('button', {
				'class': 'btn cbi-button',
				'style': 'margin-left:.4em',
				'disabled': readonly,
				'click': function (ev) {
					ev.preventDefault();
					input.type = 'text';
					input.value = generatePassword();
					input.dispatchEvent(new CustomEvent('change', { bubbles: true }));
				}
			}, _('Generate')));
			return node;
		};

		o = s.option(form.Flag, 'confirm_open', _('Allow an open network'),
			_('Anyone within radio range can join without a password and gets everything this network\'s identity allows, including an exit if it has one.'));
		o.depends('encryption', 'none');
		o.rmempty = false;
		o.validate = function (section_id) {
			return this.formvalue(section_id) == '1' || _('Tick the box to confirm that the network is open.');
		};

		// Only bands with a working radio, and those the network already has.
		var notes = [], usable = [];
		o = s.option(form.MultiValue, 'bands', _('Bands'));
		o.rmempty = false;
		[ '2g', '5g' ].forEach(function (b) {
			var have = Array.isArray(rad.radios) ? rad.radios.filter(function (r) { return r.band == b; }) : null;
			var works = !have || have.some(function (r) { return !r.disabled; });
			if (works)
				usable.push(b);
			else
				notes.push(checkText({ code: have.length ? 'radio_off' : 'no_radio', arg: b }));
			if (works || (exists && data.net.bands.indexOf(b) >= 0))
				o.value(b, bandName(b));
		});
		o.description = notes.join(' ');
		if (!exists)
			data.net.bands = usable;

		// Open while something in it is not the default, so a change is never hidden.
		s = m.section(common.CollapsedSection, 'net', 'net');
		s.anonymous = true;
		s.summary = _('Additional settings');
		s.open = cfg.hidden || cfg.isolate === false || +cfg.maxassoc > 0 || data.net._override_dns_public == '1';

		o = s.option(form.Flag, 'hidden', _('Hide the name'), _('The name is not announced. Clients must type it.'));
		o.rmempty = false;

		o = s.option(form.Flag, 'isolate', _('Keep clients apart'), _('Clients of this Wi-Fi cannot reach each other. Default: enabled.'));
		o.default = '1';
		o.rmempty = false;

		o = s.option(form.Value, 'maxassoc', _('Client limit'), _('Largest number of connected devices, up to 250. Default: no limit.'));
		o.datatype = 'and(uinteger,max(250))';
		o.placeholder = _('no limit');

		o = s.option(form.Flag, '_override_dns_public', _('Override DNS servers'),
			_('Servers for the names Ziti does not know. They are asked only through Ziti. Default: 1.1.1.1 when the Wi-Fi has its own connection, none when it uses the router identity. An empty list means none.'));
		o.rmempty = false;

		o = s.option(form.DynamicList, 'dns_public', ' ');
		o.depends('_override_dns_public', '1');
		o.datatype = 'ip4addr("nomask")';
		o.placeholder = '1.1.1.1';

		if (exists)
			s.option(common.Content, '_wireless').node = common.row(_('All Wi-Fi settings'),
				E('a', { 'class': 'btn cbi-button', 'href': L.url('admin/network/wireless') }, _('Open the Wireless page')),
				_('Everything else, such as a MAC filter or roaming, is set there for each access point and stays when you save here. Do not change Network, Mode and RADIUS Dynamic VLAN Assignment there: devices could get past Ziti or lose the network.'));

		this.footer = E('div', { 'class': 'cbi-page-actions' }, [
			E('button', {
				'class': 'btn cbi-button cbi-button-apply important',
				'disabled': readonly,
				'click': ui.createHandlerFn(this, save)
			}, exists ? _('Save & Apply') : _('Create Wi-Fi')), ' ',
			E('button', {
				'class': 'cbi-button cbi-button-reset',
				'disabled': readonly,
				'click': function () { location.reload(); }
			}, _('Reset'))
		]);

		return page();
	},

	// The buttons of the other pages save to LuCI's list of changes. This network is applied by
	// its own service, so the same buttons call that service.
	addFooter: function () {
		return this.footer || E([]);
	}
});
