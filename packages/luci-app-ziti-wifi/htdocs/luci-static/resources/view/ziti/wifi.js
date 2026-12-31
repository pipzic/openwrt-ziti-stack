// SPDX-License-Identifier: Apache-2.0
'use strict';
'require view';
'require rpc';
'require ui';
'require poll';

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
// The router's own calls: the list of identities, enrolling, and the router's choice.
var callIdentities = rpc.declare({
	object: 'ziti', method: 'list_identities', expect: { }
});
var callEnroll = rpc.declare({
	object: 'ziti', method: 'enroll', params: [ 'jwt', 'name' ], expect: { }
});
var callSetRouter = rpc.declare({
	object: 'ziti', method: 'set_router_identity', params: [ 'id' ], expect: { }
});
var callZitiJob = rpc.declare({
	object: 'ziti', method: 'job_status', expect: { }
});

// Text from outside (names, identities, answers of the router) always goes in as a text
// node: a lone string child of E() would be read as HTML.
function T(tag, attrs, text) {
	return E(tag, attrs, [ String(text) ]);
}

// Long operations run in the background on the router. This waits for their answer and
// passes the step the router reports to onStep. It gives up after about four minutes.
function runJob(start, poller, onStep) {
	return start.then(function (res) {
		if (!res || res.error || !res.job)
			return res;
		return (function poll(n) {
			return new Promise(function (resolve) { window.setTimeout(resolve, 2000); }).then(function () {
				return poller();
			}).catch(function () {
				// The network and the web server restart meanwhile: one lost answer is normal.
				return { running: true };
			}).then(function (st) {
				if (st && st.running) {
					if (n >= 120)
						return { error: { code: 'lost', message: '' } };
					if (onStep && st.step)
						onStep(st.step);
					return poll(n + 1);
				}
				return (st && st.job == res.job && st.result) || { error: { code: 'lost', message: '' } };
			});
		})(0);
	});
}

function readFileAsText(file) {
	return new Promise(function (resolve, reject) {
		var fr = new FileReader();
		fr.onload  = function () { resolve(String(fr.result || '')); };
		fr.onerror = function () { reject(new Error(_('Cannot read the file'))); };
		fr.readAsText(file);
	});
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
	case 'router_choice_needed': return _('The router is not set to one identity yet. Choose it on the Identities page.');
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
	case 'rollback_incomplete': return _('The change did not work, and the old settings could not be put back completely. Press Check and then Delete or Save.');
	case 'choose_failed':       return _('Cannot change the router identity.');
	case 'choose_partial':      return _('The router identity changed, but the Wi-Fi service did not follow. Press Check.');
	case 'status_failed':       return _('Cannot read the state of the Wi-Fi network.');
	case 'check_failed':        return _('Cannot check the Wi-Fi network.');
	case 'lost':                return _('The router did not return the result. Reload the page to see the current state.');
	case 'in_use_wifi':         return _('This identity is used by the Wi-Fi network.');
	case 'token-invalid':
	case 'token-expired':
	case 'token-used':          return _('The token is invalid: it has expired, was already used, or was revoked. Create a new one on the controller.');
	case 'token-format':        return _('The selected file is not an OpenZiti token.');
	case 'no-controller':       return _('Cannot reach the controller named in the token. Check the internet connection.');
	default:                    return _('Error: %s').format(err.code + (err.message ? ' (' + err.message + ')' : ''));
	}
}

function stepText(step) {
	switch (step) {
	case 'check':    return _('Checking the settings...');
	case 'firewall': return _('Closing every way out except Ziti...');
	case 'network':  return _('Creating the network...');
	case 'service':  return _('Starting the name server and the Ziti connection...');
	case 'wireless': return _('Waiting for the Wi-Fi to start. On some 5 GHz channels this takes a minute...');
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
	case 'no_radio':               return _('No radio for %s.').format(bandName(arg));
	case 'radio_off':              return _('The %s radio is off. Turn it on under Network > Wireless.').format(bandName(arg));
	case 'tunnel_not_running':     return _('The Ziti connection of this Wi-Fi is not running.');
	case 'dns_not_running':        return _('The name server of this Wi-Fi is not running.');
	case 'bridge_missing':         return _('The bridge of this Wi-Fi does not exist.');
	case 'no_identity':            return _('This Wi-Fi has no identity chosen.');
	case 'identity_missing':       return _('The identity file of this Wi-Fi no longer exists.');
	case 'router_choice_needed':   return _('The router is not set to one identity yet. Choose it on the Identities page.');
	default:                       return _('Problem: %s').format(c.code + (arg ? ' ' + arg : ''));
	}
}

// A result dialog for a finished change: the page reloads when it is closed.
function showDone(title, nodes) {
	ui.showModal(title, [].concat(nodes, [
		E('div', { 'class': 'right' }, E('button', {
			'class': 'btn cbi-button cbi-button-positive',
			'click': function () { location.reload(); }
		}, _('Close')))
	]));
}

// Spinner dialog for a job. The text changes with the step the router reports.
function runWithProgress(title, start, firstText) {
	var line = T('p', { 'class': 'spinning' }, firstText);
	ui.showModal(title, [ line ]);
	return runJob(start, callJob, function (step) {
		var t = stepText(step);
		if (t)
			line.textContent = t;
	}).catch(function (e) {
		// The dialog has no button: it must never stay open without an answer.
		return { error: { code: 'lost', message: String((e && e.message) || e) } };
	});
}

function resultNodes(res) {
	var nodes = [];
	(res.warnings || []).forEach(function (w) {
		nodes.push(T('p', { 'class': 'alert-message warning' }, warningText(w)));
	});
	return nodes;
}

// Changes made by hand that can open a way past Ziti or break the network.
function openings(st) {
	return (st.checks || []).filter(function (c) {
		return /^(foreign_zone|foreign_forwarding|in_source_zones|dnsmasq_excludes|missing)$/.test(c.code);
	});
}

// What the network does right now, in plain words: [css class, text]. The kill switch is
// not a fault: a closed network is shown as a warning, not as an error.
function summary(st) {
	var net = st.network || {}, idn = st.identity || {}, tun = st.tunnel || {}, rt = st.routes || {};

	if (!net.exists)
		return [ 'alert-message', _('There is no Ziti Wi-Fi network yet. Create one below.') ];
	if (!net.enabled)
		return [ 'alert-message warning', _('Turned off. Nothing opens from this Wi-Fi.') ];
	if (openings(st).length)
		return [ 'alert-message danger', _('Parts of this network were changed by hand, so it may not be closed. Press Check to see them.') ];
	if (idn.mode == 'router_choice_needed')
		return [ 'alert-message warning', _('Nothing opens: the router is not set to one identity yet.') ];
	if (idn.mode == 'none' || !idn.id)
		return [ 'alert-message warning', _('Nothing opens: no identity chosen.') ];
	if (net.ap_up === false)
		return [ 'alert-message warning', _('Nothing opens: the Wi-Fi is not on the air. Check that the radio is on under Network > Wireless. On some 5 GHz channels the start takes up to ten minutes, because the router listens for radar first.') ];
	if (!tun.running)
		return [ 'alert-message warning', _('Nothing opens: the Ziti connection of this network is not running.') ];
	if ((st.dns || {}).running === false)
		return [ 'alert-message warning', _('Nothing opens: the name server of this network is not running.') ];
	if (idn.state != 'active')
		return [ 'alert-message warning', _('Nothing opens: the identity is not connected.') ];
	if (rt.exit)
		return [ 'alert-message success', _('Working. The whole internet goes through Ziti (exit found in %s).').format(idn.name || idn.id) ];
	if (rt.count > 0)
		return [ 'alert-message success', _('Working. Only your Ziti services open from this Wi-Fi (%d addresses). Everything else is blocked.').format(rt.count) ];
	return [ 'alert-message warning', _('Nothing opens: the identity offers no services.') ];
}

function bandList(b) {
	return Array.isArray(b) ? b : String(b || '').split(',').filter(function (x) { return x; });
}

function yesNo(v) {
	return v ? _('Yes') : _('No');
}

function row(title, content, hint) {
	return E('div', { 'class': 'cbi-value' }, [
		E('label', { 'class': 'cbi-value-title' }, title),
		E('div', { 'class': 'cbi-value-field' }, [].concat(
			content,
			hint ? T('div', { 'class': 'cbi-value-description' }, hint) : []
		))
	]);
}

// The plain facts for the curious: what this network is made of and how it is doing.
function detailRows(st) {
	var net = st.network || {}, idn = st.identity || {}, tun = st.tunnel || {}, dns = st.dns || {},
	    rt = st.routes || {}, guard = st.guard || {}, rows = [], notes = [];

	if (!net.exists)
		return [ T('p', {}, _('Nothing to show yet.')) ];

	rows.push(row(_('Name'), T('span', {}, net.ssid || '-')));
	rows.push(row(_('Bands'), T('span', {}, bandList(net.bands).map(bandName).join(', ') || '-')));
	rows.push(row(_('Address range'), T('span', {}, net.subnet || '-')));
	rows.push(row(_('Identity'), T('span', {}, idn.name || idn.id || '-')));
	rows.push(row(_('Ziti connection'), T('span', {}, tun.running ? _('Running') + (tun.dev ? ' (' + tun.dev + ')' : '') : _('Not running'))));
	rows.push(row(_('Names resolved by Ziti'), T('span', {}, yesNo(dns.running))));
	rows.push(row(_('Addresses open'), T('span', {}, String(rt.count || 0))));
	rows.push(row(_('Whole internet'), T('span', {}, yesNo(rt.exit))));

	// A shared identity with an exit is explained at the top of the page.
	if (idn.mode == 'shared' && !rt.exit)
		notes.push(_('The Wi-Fi uses the router\'s Ziti connection: only what the identity offers works. Ziti names resolve; other names get no answer because there is no exit. Public DNS is empty on purpose: a lookup would only wait.'));
	else if (idn.mode == 'own')
		notes.push(_('This Wi-Fi has its own Ziti connection and identity. Whatever the identity does not offer has no route and is refused at once.'));
	if (!rt.exit)
		notes.push(_('Ziti names work. Other names do not resolve, because this network has no exit.'));
	else if ([].concat(dns.public || []).length)
		notes.push(_('All names work and go through Ziti.'));
	else
		notes.push(_('Ziti names work. Other names do not resolve, because no public DNS server is set under Advanced.'));
	if (/^no-(services|connection|data|routes)$/.test(guard.state || ''))
		notes.push(_('The router\'s guard bypass affects the LAN only; this network stays closed.'));

	return rows.concat(notes.map(function (n) { return T('p', { 'class': 'cbi-value-description' }, n); }));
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

function isIPv4(s) {
	var m = /^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$/.exec(s);
	return !!m && m.slice(1).every(function (o) { return +o <= 255; });
}

return view.extend({
	handleSaveApply: null,
	handleSave:      null,
	handleReset:     null,

	load: function () {
		return Promise.all([
			callStatus().catch(function (err) { return { error: err }; }),
			callConfig().catch(function () { return {}; }),
			callRadios().catch(function () { return {}; }),
			callIdentities().catch(function () { return {}; })
		]);
	},

	render: function (loaded) {
		var st = loaded[0] || {}, cfg = loaded[1] || {}, rad = loaded[2] || {}, ids = (loaded[3] || {}).identities || [];
		var net = st.network || {}, exists = !!net.exists, router = st.router || {}, current = st.identity || {};
		var readonly = (L.hasViewPermission() === false);
		var routerUnset = (router.mode == 'legacy' || router.mode == 'unset' || current.mode == 'router_choice_needed');
		var radios = Array.isArray(rad.radios) ? rad.radios : null;

		// ---- the top: does it work right now ----
		var box = E('div', {});
		function showSummary(s) {
			var sum = summary(s), warn = [];
			if ((s.identity || {}).mode == 'shared' && (s.routes || {}).exit && (s.network || {}).enabled)
				warn.push(T('p', { 'class': 'alert-message warning' }, _('This identity has an exit. The router\'s ordinary LAN uses it too, as it does today. Choose another identity for the Wi-Fi, or add the LAN subnet to "Tunnel only for services".')));
			L.dom.content(box, [ T('div', { 'class': sum[0] }, sum[1]) ].concat(warn));
		}
		var details = E('div', {});
		function showDetails(s) {
			L.dom.content(details, detailRows(s));
		}
		showSummary(st);
		showDetails(st);
		if (!st.error) {
			poll.add(function () {
				return callStatus().then(function (s) {
					// A failed reading says nothing about the network: keep the last good one.
					if (!s || s.error || s.installed === false)
						return;
					showSummary(s);
					showDetails(s);
				}).catch(function () { });
			}, 5);
		}

		// ---- the router's identity has to be chosen first ----
		var routerBlock = [];
		if (routerUnset) {
			var enabled = ids.filter(function (it) { return it.enabled; });
			var buttons = [
				E('button', {
					'class': 'btn cbi-button',
					'disabled': readonly || null,
					'click': ui.createHandlerFn(this, function () { return chooseRouter('none', ''); })
				}, _('The router uses no Ziti'))
			];
			if (enabled.length == 1)
				buttons.push(' ', T('button', {
					'class': 'btn cbi-button cbi-button-action',
					'disabled': readonly || null,
					'click': ui.createHandlerFn(this, function () { return chooseRouter(enabled[0].id, enabled[0].name || enabled[0].id); })
				}, _('The router uses %s. Confirm').format(enabled[0].name || enabled[0].id)));
			routerBlock = E('div', { 'class': 'alert-message warning' }, [
				T('p', {}, _('The router is not set to one identity yet. Choose it on the Identities page first: this Wi-Fi must know which identity the router uses.')),
				E('p', {}, [
					E('a', { 'href': L.url('admin/services/ziti/identities') }, _('Manage identities'))
				]),
				E('p', {}, buttons)
			]);
		}

		// ---- the form ----
		var ssid = E('input', { 'type': 'text', 'class': 'cbi-input-text', 'value': net.ssid || 'Ziti', 'disabled': readonly || null });
		var key = E('input', {
			'type': 'password', 'class': 'cbi-input-password', 'autocomplete': 'new-password',
			'placeholder': exists ? _('Unchanged') : '', 'disabled': readonly || null
		});
		var hadKey = exists && !!cfg.encryption && cfg.encryption != 'none' && cfg.encryption != 'owe';

		var enc = E('select', { 'class': 'cbi-input-select', 'disabled': readonly || null });
		var encOptions = [
			[ 'sae-mixed', _('WPA2/WPA3 (recommended)'), 'sae' ],
			[ 'sae',       _('WPA3'), 'sae' ],
			[ 'psk2',      _('WPA2'), null ],
			[ 'owe',       _('Encrypted, no password'), 'owe' ],
			[ 'none',      _('Open (no password)'), null ]
		];
		var encOff = false;
		encOptions.forEach(function (o) {
			// The router's Wi-Fi software tells what it can do; a failed probe greys nothing.
			var off = (o[2] && rad[o[2]] === false);
			encOff = encOff || off;
			enc.appendChild(E('option', { 'value': o[0], 'disabled': off || null }, [ off ? o[1] + ' - ' + _('not available') : o[1] ]));
		});
		var wantEnc = exists && cfg.encryption ? cfg.encryption : 'sae-mixed';
		if (wantEnc == 'sae-mixed' && rad.sae === false)
			wantEnc = 'psk2';
		enc.value = wantEnc;

		var genBtn = E('button', {
			'class': 'btn cbi-button cbi-button-action', 'type': 'button', 'disabled': readonly || null,
			'click': function (ev) {
				ev.preventDefault();
				key.type = 'text';
				showBtn.textContent = _('Hide');
				key.value = generatePassword();
				update();
			}
		}, _('Generate'));
		var showBtn = E('button', {
			'class': 'btn cbi-button', 'type': 'button',
			'click': function (ev) {
				ev.preventDefault();
				key.type = key.type == 'password' ? 'text' : 'password';
				showBtn.textContent = key.type == 'password' ? _('Show') : _('Hide');
			}
		}, _('Show'));

		// Bands: a missing or switched-off radio greys the box and says why.
		var bandBoxes = {};
		var bandRows = [ '2g', '5g' ].map(function (b) {
			var have = radios ? radios.filter(function (r) { return r.band == b; }) : null;
			var reason = null;
			if (have && !have.length)
				reason = _('No radio for %s.').format(bandName(b));
			else if (have && have.every(function (r) { return r.disabled; }))
				reason = _('This radio is off. Turn it on under Network > Wireless.');
			var cb = E('input', { 'type': 'checkbox', 'disabled': (readonly || reason) ? true : null });
			cb.checked = !reason && (exists ? bandList(net.bands).indexOf(b) >= 0 : true);
			bandBoxes[b] = cb;
			return E('div', {}, [
				E('label', {}, [ cb, ' ', bandName(b) ]),
				reason ? T('span', { 'class': 'cbi-value-description' }, ' ' + reason) : []
			]);
		});

		// Identity: nothing is preselected on a new network.
		var identity = E('select', { 'class': 'cbi-input-select', 'disabled': readonly || null });
		var identityNote = E('div', { 'class': 'cbi-value-description' });
		function fillIdentities(list, pick) {
			L.dom.content(identity, [ E('option', { 'value': '' }, [ _('Choose an identity') ]) ].concat(list.map(function (it) {
				var mine = (router.mode == 'id' && router.id == it.id);
				return E('option', { 'value': it.id }, [ (it.name || it.id) + (mine ? ' (' + _('the router\'s identity') + ')' : '') ]);
			})));
			identity.value = pick || '';
			if (identity.selectedIndex < 0)
				identity.selectedIndex = 0;
		}
		fillIdentities(ids, exists ? current.id : '');
		function showIdentityNote() {
			var v = identity.value, text = '';
			if (v && router.mode == 'id' && v == router.id)
				text = _('Same as the router: this Wi-Fi uses the router\'s connection.');
			else if (v)
				text = _('This Wi-Fi gets its own Ziti connection, separate from the router\'s.');
			if (!v && !ids.length)
				text = _('No identities yet. Enroll one here or on the Identities page.');
			L.dom.content(identityNote, [ text ]);
		}
		showIdentityNote();

		var jwtInput = E('input', { 'type': 'file', 'accept': '.jwt,.txt,application/jwt,text/plain', 'style': 'display:none' });
		jwtInput.addEventListener('change', function () {
			var f = jwtInput.files && jwtInput.files[0];
			if (f)
				enrollFile(f);
			jwtInput.value = '';
		});

		// Advanced.
		var hidden = E('input', { 'type': 'checkbox', 'disabled': readonly || null });
		hidden.checked = !!cfg.hidden;
		var isolate = E('input', { 'type': 'checkbox', 'disabled': readonly || null });
		isolate.checked = (cfg.isolate !== false);
		var maxassoc = E('input', { 'type': 'number', 'class': 'cbi-input-text', 'min': 0, 'max': 250, 'value': cfg.maxassoc || 0, 'disabled': readonly || null });
		var dnsEdited = exists && cfg.dns_default === false;
		var dns = E('input', {
			'type': 'text', 'class': 'cbi-input-text', 'disabled': readonly || null,
			'placeholder': _('Default'), 'value': (cfg.dns_public || []).join(', ')
		});
		dns.addEventListener('input', function () { dnsEdited = true; });
		var confirmOpen = E('input', { 'type': 'checkbox', 'disabled': readonly || null });
		var openBox = E('div', { 'class': 'alert-message danger' }, [
			E('p', {}, _('Anyone within radio range can join without a password and gets everything this network\'s identity allows, including an exit if it has one.')),
			E('label', {}, [ confirmOpen, ' ', _('I understand, make it an open network') ])
		]);

		var hint = E('div', { 'class': 'cbi-value-description' });
		var submit = E('button', {
			'class': 'btn cbi-button cbi-button-positive', 'type': 'button',
			'click': ui.createHandlerFn(this, function () { return save(); })
		}, exists ? _('Save') : _('Create Wi-Fi'));

		// The first thing that is wrong, or nothing.
		function problem() {
			var k = key.value, e = enc.value, s = ssid.value;
			if (!s || byteLength(s) > 32)
				return _('The name must be 1 to 32 characters.');
			// Nothing is selected when Network > Wireless has a kind this page does not offer.
			if (!e)
				return _('Choose the security.');
			if (e != 'none' && e != 'owe') {
				if (!k && !(hadKey && exists))
					return _('Enter a password of 8 to 63 characters, or press Generate.');
				if (k && !/^[\x20-\x7e]{8,63}$/.test(k))
					return _('The password must be 8 to 63 letters, digits or signs (no accents).');
				if (k && (e == 'sae' || e == 'sae-mixed') && /^[0-9A-Fa-f]{64}$/.test(k))
					return _('The password must not be 64 hex digits.');
			}
			if (!selectedBands().length)
				return _('Choose at least one band.');
			if (!identity.value)
				return _('Choose an identity.');
			if (routerUnset)
				return _('The router is not set to one identity yet. Choose it first.');
			if (e == 'none' && !confirmOpen.checked)
				return _('Tick the box to confirm that the network is open.');
			if (!/^\d{1,3}$/.test(String(maxassoc.value)) || +maxassoc.value > 250)
				return _('The number of clients must be from 0 to 250.');
			var bad = dnsList().some(function (s) { return !isIPv4(s); });
			if (bad)
				return _('DNS servers must be IPv4 addresses.');
			return null;
		}
		function selectedBands() {
			return [ '2g', '5g' ].filter(function (b) { return bandBoxes[b].checked && !bandBoxes[b].disabled; });
		}
		function dnsList() {
			return dns.value.split(/[\s,]+/).filter(function (s) { return s; });
		}
		function update() {
			var open = (enc.value == 'none'), keyed = (enc.value != 'none' && enc.value != 'owe');
			openBox.style.display = open ? '' : 'none';
			keyRow.style.display = keyed ? '' : 'none';
			var p = problem();
			submit.disabled = readonly || !!p;
			L.dom.content(hint, [ p || '' ]);
			showIdentityNote();
		}

		function save() {
			// A change of the network can make other networks on the same radio reconnect.
			return new Promise(function (resolve) {
				ui.showModal(exists ? _('Save the Wi-Fi network') : _('Create the Wi-Fi network'), [
					E('p', {}, exists ?
						_('The network will be changed. Other Wi-Fi networks on the same radio may reconnect briefly.') :
						_('The network will be created. Other Wi-Fi networks on the same radio may reconnect briefly.')),
					E('div', { 'class': 'right' }, [
						E('button', { 'class': 'btn cbi-button', 'click': function () { ui.hideModal(); resolve(); } }, _('Cancel')), ' ',
						E('button', {
							'class': 'btn cbi-button cbi-button-positive',
							'click': function () { ui.hideModal(); resolve(true); }
						}, exists ? _('Save') : _('Create'))
					])
				]);
			}).then(function (go) {
				if (!go)
					return;
				return runWithProgress(_('Wi-Fi network'), callApply(
					ssid.value, key.value || undefined, enc.value, selectedBands().join(','), identity.value,
					hidden.checked, isolate.checked, dnsEdited ? dnsList().join(' ') : undefined,
					+maxassoc.value || 0, confirmOpen.checked
				), _('Working...')).then(function (res) {
					if (res && res.error)
						showDone(res.error.code == 'lost' ? _('Wi-Fi network') : _('The Wi-Fi network was not changed'), [ T('p', {}, backendError(res.error)) ]);
					else
						showDone(_('Done'), [ T('p', {}, _('The Wi-Fi network is ready.')) ].concat(resultNodes(res || {})));
				}).catch(function (e) {
					showDone(_('The Wi-Fi network was not changed'), [ T('p', {}, e.message || e) ]);
				});
			});
		}

		function chooseRouter(id, name) {
			ui.showModal(_('Change the router identity'), [
				T('p', {}, id == 'none' ?
					_('The router will stop using Ziti. Identities stay in the list. The tunnel stops.') :
					_('The router will use only %s. Other identities stay in the list and are not loaded. The tunnel restarts and connections drop for a few seconds.').format(name)),
				E('div', { 'class': 'right' }, [
					E('button', { 'class': 'btn cbi-button', 'click': ui.hideModal }, _('Cancel')), ' ',
					E('button', {
						'class': 'btn cbi-button cbi-button-positive',
						'click': function () {
							ui.showModal(_('Change the router identity'), [
								E('p', { 'class': 'spinning' }, _('Changing the router identity. This takes about 10 seconds...'))
							]);
							runJob(callSetRouter(id), callZitiJob).then(function (res) {
								if (res && res.error)
									throw new Error(backendError(res.error));
								showDone(_('Change the router identity'), [ E('p', {}, _('Done.')) ]);
							}).catch(function (e) {
								showDone(_('Change the router identity'), [
									T('p', {}, _('Cannot change the router identity: %s').format(e.message || e) + ' ' + _('The state may have changed. Close this window to see the current one.'))
								]);
							});
						}
					}, _('Use'))
				])
			]);
		}

		function enrollFile(file) {
			// Enrolling from here must never make the router choose by itself: only with a
			// loaded state and a choice that is made.
			if (routerUnset || (router.mode != 'id' && router.mode != 'none')) {
				ui.addNotification(null, E('p', {}, _('Choose which identity the router uses first, then enroll.')), 'warning');
				return;
			}
			ui.showModal(_('Enrolling...'), [
				E('p', { 'class': 'spinning' }, _('Contacting the controller and enrolling the identity...'))
			]);
			return readFileAsText(file).then(function (jwt) {
				return runJob(callEnroll(jwt.trim(), file.name.replace(/\.(jwt|txt)$/i, '').slice(0, 64)), callZitiJob);
			}).then(function (res) {
				if (res && res.error)
					throw new Error(backendError(res.error));
				return callIdentities();
			}).then(function (data) {
				// Offer the new identity: it is the one that was not in the list before. The
				// user still has to pick it, the router and every other setting stay as they are.
				var before = ids.map(function (it) { return it.id; });
				ids = (data && data.identities) || ids;
				var added = ids.filter(function (it) { return before.indexOf(it.id) < 0; });
				// Never picked for the user.
				fillIdentities(ids, identity.value);
				update();
				ui.hideModal();
				ui.addNotification(null, E('p', {}, added.length ?
					_('Identity added to the list. Choose it in the list when you want this Wi-Fi to use it.') :
					_('Identity added to the list.')), 'info');
			}).catch(function (e) {
				ui.hideModal();
				ui.addNotification(null, T('p', {}, _('Enrollment failed. %s').format(e.message || e)), 'danger');
			});
		}

		var keyRow = row(_('Password'), [
			key, ' ', genBtn, ' ', showBtn
		], _('8 to 63 characters.'));
		var openRow = openBox;

		var advanced = E('details', {}, [
			E('summary', {}, _('Advanced')),
			row(_('Hide the name'), hidden, _('The name is not announced. Clients must type it.')),
			row(_('Keep clients apart'), isolate, _('Clients of this Wi-Fi cannot reach each other.')),
			row(_('Number of clients'), maxassoc, _('0 means no limit.')),
			row(_('DNS servers'), dns, _('Servers that answer names Ziti does not know. They are asked only through Ziti. Leave this untouched for the default: 1.1.1.1 with its own Ziti connection, none when the Wi-Fi shares the router\'s connection. Clear it for none.'))
		]);

		[ ssid, key, enc, identity, hidden, isolate, maxassoc, dns, confirmOpen ].forEach(function (el) {
			el.addEventListener('input', update);
			el.addEventListener('change', update);
		});
		[ '2g', '5g' ].forEach(function (b) { bandBoxes[b].addEventListener('change', update); });

		// ---- buttons of an existing network ----
		var checkOut = E('div', {});
		var actions = [];
		if (exists) {
			actions.push(E('button', {
				'class': 'btn cbi-button' + (net.enabled ? ' cbi-button-negative' : ''), 'type': 'button',
				'disabled': readonly || null,
				'click': ui.createHandlerFn(this, function () {
					if (net.enabled && !confirm(_('Turn off this Wi-Fi? Devices connected to it will be disconnected.')))
						return;
					return runWithProgress(_('Wi-Fi network'), callSetEnabled(!net.enabled), _('Working...')).then(function (res) {
						showDone(_('Wi-Fi network'), res && res.error ? [ T('p', {}, backendError(res.error)) ] : [ T('p', {}, _('Done.')) ]);
					});
				})
			}, net.enabled ? _('Turn off') : _('Turn on')), ' ');
			actions.push(E('button', {
				'class': 'btn cbi-button', 'type': 'button',
				'click': ui.createHandlerFn(this, function () {
					return callCheck().then(function (res) {
						var list = (res && res.checks) || [];
						if (res && res.error)
							L.dom.content(checkOut, [ T('p', { 'class': 'alert-message danger' }, backendError(res.error)) ]);
						else if (!list.length)
							L.dom.content(checkOut, [ T('p', { 'class': 'alert-message success' }, _('No problems found.')) ]);
						else
							L.dom.content(checkOut, [
								E('ul', {}, list.map(function (c) { return T('li', {}, checkText(c)); })),
								E('p', {}, E('button', {
									'class': 'btn cbi-button cbi-button-action', 'type': 'button',
									'disabled': (readonly || problem()) ? true : null,
									'click': ui.createHandlerFn(this, function () { return save(); })
								}, _('Repair')))
							]);
					});
				})
			}, _('Check')), ' ');
			actions.push(E('button', {
				'class': 'btn cbi-button cbi-button-remove', 'type': 'button',
				'disabled': readonly || null,
				'click': ui.createHandlerFn(this, function () {
					if (!confirm(_('Delete the Wi-Fi network? The identity stays in the identity list.')))
						return;
					return runWithProgress(_('Wi-Fi network'), callDelete(), _('Working...')).then(function (res) {
						showDone(_('Wi-Fi network'), res && res.error ? [ T('p', {}, backendError(res.error)) ] : [ T('p', {}, _('The Wi-Fi network was deleted.')) ]);
					});
				})
			}, _('Delete')));
		}
		// A removal that was cut short leaves parts behind, and there is no network to delete.
		var leftBlock = [];
		if (!exists && !st.error && (st.checks || []).length) {
			leftBlock = E('div', { 'class': 'alert-message warning' }, [
				E('p', {}, _('Parts of a deleted Wi-Fi network are still on the router. They do nothing. Create the network again, or remove them.')),
				E('p', {}, E('button', {
					'class': 'btn cbi-button cbi-button-remove', 'type': 'button',
					'disabled': readonly || null,
					'click': ui.createHandlerFn(this, function () {
						return runWithProgress(_('Wi-Fi network'), callDelete(), _('Working...')).then(function (res) {
							showDone(_('Wi-Fi network'), res && res.error ? [ T('p', {}, backendError(res.error)) ] : [ T('p', {}, _('Done.')) ]);
						});
					})
				}, _('Remove the leftovers')))
			]);
		}

		var page = E('div', { 'class': 'cbi-map' }, [
			E('h2', {}, _('Wi-Fi through Ziti')),
			E('div', { 'class': 'cbi-map-descr' }, _('Kill switch: this network has no way out except through Ziti. If Ziti is not working, nothing opens.')),
			st.error ? T('div', { 'class': 'alert-message danger' }, _('Cannot read the state of the Wi-Fi network: %s').format(st.error.message || st.error)) : [],
			E('div', { 'class': 'cbi-section' }, box),
			leftBlock,
			routerBlock,
			E('div', { 'class': 'cbi-section' }, [
				E('h3', {}, exists ? _('Settings') : _('Create the network')),
				row(_('Name'), ssid),
				keyRow,
				row(_('Security'), enc, encOff ? _('Some kinds are greyed out: the installed Wi-Fi software cannot do them.') : null),
				openRow,
				row(_('Bands'), bandRows),
				row(_('Identity'), [
					identity, ' ',
					E('button', {
						'class': 'btn cbi-button', 'type': 'button', 'disabled': readonly || null,
						'click': function (ev) { ev.preventDefault(); jwtInput.click(); }
					}, _('Enroll new (JWT)')), jwtInput,
					identityNote,
					E('div', { 'class': 'cbi-value-description' }, [
						E('a', { 'href': L.url('admin/services/ziti/identities') }, _('Manage identities'))
					])
				], _('The Wi-Fi uses exactly one identity. Nothing is chosen for you.')),
				advanced,
				E('div', { 'class': 'cbi-value-description' },
					_('Saving may make other Wi-Fi networks on the same radio reconnect briefly.')),
				E('div', { 'class': 'cbi-page-actions' }, [ submit, ' ' ].concat(actions)),
				hint,
				checkOut
			]),
			E('div', { 'class': 'cbi-section' }, [
				E('details', {}, [
					E('summary', {}, _('Details')),
					details
				])
			])
		]);
		update();
		return page;
	}
});
