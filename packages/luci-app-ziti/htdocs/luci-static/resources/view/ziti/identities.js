// SPDX-License-Identifier: Apache-2.0
'use strict';
'require view';
'require rpc';
'require ui';

var callStatus = rpc.declare({
	object: 'ziti', method: 'status', expect: { }
});
var callList = rpc.declare({
	object: 'ziti', method: 'list_identities', expect: { }
});
var callEnroll = rpc.declare({
	object: 'ziti', method: 'enroll', params: [ 'jwt', 'name' ], expect: { }
});
var callSetIdentity = rpc.declare({
	object: 'ziti', method: 'set_identity', params: [ 'id', 'enabled' ], expect: { }
});
var callSetRouter = rpc.declare({
	object: 'ziti', method: 'set_router_identity', params: [ 'id' ], expect: { }
});
var callRemove = rpc.declare({
	object: 'ziti', method: 'remove_identity', params: [ 'id' ], expect: { }
});
var callJob = rpc.declare({
	object: 'ziti', method: 'job_status', expect: { }
});

// Long operations run in the background on the router. This waits for their answer.
// It gives up after about four minutes.
function runJob(start) {
	return start.then(function (res) {
		if (!res || res.error || !res.job)
			return res;
		return (function poll(n) {
			return new Promise(function (resolve) { window.setTimeout(resolve, 2000); }).then(function () {
				return callJob();
			}).then(function (st) {
				if (st && st.running && n < 120)
					return poll(n + 1);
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

function backendError(err) {
	switch (err.code) {
	case 'set_failed':     return _('Cannot change the identity. Check that the tunnel is running.');
	case 'not_found':      return _('The identity no longer exists.');
	case 'not_loaded':     return _('The router does not use this identity. Choose it for the router first.');
	case 'in_use_router':  return _('This identity is used by the router. Choose another identity or None first.');
	case 'in_use_wifi':    return _('This identity is used by the Wi-Fi network. Change the Wi-Fi identity first.');
	case 'choose_failed':  return _('Cannot change the router identity.');
	case 'choose_partial': return _('The router identity changed, but the Wi-Fi service did not follow. Open the Wi-Fi tab and press Check.');
	case 'remove_failed':  return _('Cannot remove the identity.');
	case 'invalid_args':   return _('The identity name is not valid.');
	case 'busy':           return _('Another operation is still running. Try again when it finishes.');
	case 'lost':           return _('The router did not return the result. Reload the page to see the current state.');
	default:               return err.message || err.code;
	}
}

function reloadOn(promise, message) {
	return promise.then(function (res) {
		if (res && res.error)
			throw new Error(backendError(res.error));
		location.reload();
	}).catch(function (e) {
		ui.hideModal();
		ui.addNotification(null, E('p', {}, [ message.format(e.message || e) ]), 'danger');
	});
}

function enrollError(err) {
	// The controller often reports an expired token as invalid, so all three read the same.
	switch (err.code) {
	case 'token-invalid':
	case 'token-expired':
	case 'token-used':    return _('The token is invalid: it has expired, was already used, or was revoked. Create a new one on the controller.');
	case 'token-format':  return _('The selected file is not an OpenZiti token.');
	case 'no-controller': return _('Cannot reach the controller named in the token. Check the internet connection.');
	case 'router_choice_needed': return _('Choose which identity the router uses first, then enroll.');
	default:              return backendError(err);
	}
}

// A result dialog for a finished change: the page reloads when it is closed.
function showDone(title, text) {
	ui.showModal(title, [
		E('p', {}, [ text ]),
		E('div', { 'class': 'right' }, E('button', {
			'class': 'btn cbi-button cbi-button-positive',
			'click': function () { location.reload(); }
		}, _('Close')))
	]);
}

// mode is the router's choice as the page knew it: what an enrollment left unchanged.
// missing is true when the chosen file is gone: the router has no identity loaded.
function enroll(file, mode, missing) {
	ui.showModal(_('Enrolling...'), [
		E('p', { 'class': 'spinning' }, _('Contacting the controller and enrolling the identity...'))
	]);
	return readFileAsText(file).then(function (jwt) {
		return runJob(callEnroll(jwt.trim(), file.name.replace(/\.(jwt|txt)$/i, '').slice(0, 64)));
	}).then(function (res) {
		if (res && res.error)
			throw new Error(enrollError(res.error));
		showDone(_('Identity added'),
			res.selected ? _('Added. The router uses this identity now.') :
			(mode == 'none' || missing) ? _('Added to the list. The router uses no identity yet. Choose one in the table.') :
			_('Added to the list. The router keeps using its current identity.'));
	}).catch(function (e) {
		ui.hideModal();
		ui.addNotification(null, E('p', {}, [ _('Enrollment failed. %s').format(e.message || e) ]), 'danger');
	});
}

// Ask, run the job, show progress and the result. The radio goes back to what the
// router really uses when the change is cancelled or fails: restore() does it.
function chooseRouter(id, name, restore) {
	ui.showModal(_('Change the router identity'), [
		E('p', {}, [ id == 'none' ?
			_('The router will stop using Ziti. Identities stay in the list. The tunnel stops.') :
			_('The router will use only %s. Other identities stay in the list and are not loaded. The tunnel restarts and connections drop for a few seconds.').format(name) ]),
		E('div', { 'class': 'right' }, [
			E('button', {
				'class': 'btn cbi-button',
				'click': function () { ui.hideModal(); restore(); }
			}, _('Cancel')), ' ',
			E('button', {
				'class': 'btn cbi-button cbi-button-positive',
				'click': function () {
					ui.showModal(_('Change the router identity'), [
						E('p', { 'class': 'spinning' }, _('Changing the router identity. This takes about 10 seconds...'))
					]);
					runJob(callSetRouter(id)).then(function (res) {
						if (res && res.error)
							throw new Error(backendError(res.error));
						showDone(_('Change the router identity'), id == 'none' ?
							_('The router now uses no identity.') :
							_('The router now uses %s.').format(name));
					}).catch(function (e) {
						// The tunnel may have been stopped and the choice written: the page shows the
						// real state after a reload, not the one it had.
						showDone(_('Change the router identity'), _('Cannot change the router identity: %s').format(e.message || e) + ' ' + _('The state may have changed. Close this window to see the current one.'));
					});
				}
			}, _('Use'))
		])
	]);
}

function remove(id, name) {
	if (!confirm(_('Delete identity %q? The file is removed from the router and cannot be restored. The identity can also be removed on the controller.').format(name)))
		return;
	return reloadOn(callRemove(id), _('Failed to remove identity: %s'));
}

function statusLabel(status) {
	switch (status) {
	case 'active':   return _('Active');
	case 'disabled': return _('Disabled');
	case 'stopped':  return _('Tunnel stopped');
	case 'unused':   return _('Not used');
	default:         return _('No connection');
	}
}

return view.extend({
	handleSaveApply: null,
	handleSave:      null,
	handleReset:     null,

	load: function () {
		return Promise.all([
			callList().catch(function (err) { return { identities: [], error: err }; }),
			callStatus().catch(function () { return {}; })
		]);
	},

	render: function (loaded) {
		var data = loaded[0], choice = (loaded[1] && loaded[1].identity) || {};
		var ids = (data && data.identities) || [];
		var readonly = (L.hasViewPermission() === false);
		var mode = choice.mode || 'legacy';

		// Which radio shows the router's identity. In legacy mode (no choice made) the
		// router loads every enabled file: a single one is shown as chosen, but only a
		// click makes it permanent.
		var current = null, banner = null, auto = false;
		if (mode == 'none') {
			current = 'none';
		} else if (mode == 'id') {
			current = choice.missing ? null : choice.id;
			if (choice.missing)
				banner = _('The chosen identity %s is not in the list. Nothing is loaded. Choose another one or enroll a new one.').format(choice.id);
		} else {
			var used = ids.filter(function (it) { return it.router && it.enabled; });
			if (used.length == 1) {
				current = used[0].id;
				auto = true;
			} else if (used.length > 1) {
				banner = _('More than one identity is loaded. Choose the one the router should use; the others will stay in the list.');
			}
		}

		var radios = [];
		function radio(id, name) {
			var r = E('input', { 'type': 'radio', 'name': 'router_identity', 'disabled': readonly || null });
			r.checked = (id == current);
			r.addEventListener('click', function () {
				if (id == current && !auto) {
					return;
				}
				chooseRouter(id, name, function () {
					radios.forEach(function (x) { x.checked = (x.value == current); });
				});
			});
			r.value = id;
			radios.push(r);
			return r;
		}

		var rows = [
			E('tr', { 'class': 'tr table-titles' }, [
				E('th', { 'class': 'th' }, _('Name')),
				E('th', { 'class': 'th' }, _('Controller')),
				E('th', { 'class': 'th' }, _('Status')),
				E('th', { 'class': 'th' }, _('Used by the router')),
				E('th', { 'class': 'th' }, _('Connection')),
				E('th', { 'class': 'th' }, _('Action'))
			])
		];

		if (data && data.error) {
			rows.push(E('tr', { 'class': 'tr placeholder' }, [
				E('td', { 'class': 'td', 'colspan': 6 }, [ _('Cannot read identities: %s').format(data.error.message || data.error) ])
			]));
		} else if (!ids.length) {
			rows.push(E('tr', { 'class': 'tr placeholder' }, [
				E('td', { 'class': 'td', 'colspan': 6 }, _('No identities enrolled.'))
			]));
		} else {
			rows.push(E('tr', { 'class': 'tr' }, [
				E('td', { 'class': 'td', 'colspan': 3 }, _('None: the router uses no Ziti identity')),
				E('td', { 'class': 'td' }, radio('none', 'none')),
				E('td', { 'class': 'td' }, '-'),
				E('td', { 'class': 'td' }, '-')
			]));
		}

		ids.forEach(function (it) {
			// The chosen identity cannot be deleted; with no choice made, delete stays allowed.
			var chosen = (mode == 'id' && it.id == choice.id);
			// The Wi-Fi package (when installed) reports the identity its network uses.
			var wifi = (it.wifi === true);
			rows.push(E('tr', { 'class': 'tr' }, [
				// In a list: LuCI puts a lone string into the page as HTML.
				E('td', { 'class': 'td' }, wifi ? [ it.name, E('div', { 'class': 'cbi-value-description' }, _('Used by the Wi-Fi network')) ] : [ it.name ]),
				E('td', { 'class': 'td' }, [ it.controller || '-' ]),
				E('td', { 'class': 'td' }, E('span', { 'class': it.status == 'active' ? 'label success' : it.status == 'unused' ? 'label' : 'label warning' }, statusLabel(it.status))),
				E('td', { 'class': 'td' }, radio(it.id, it.name)),
				// On/off applies to what the router loads; the button names the action:
				// red Disable while on, plain Enable while off.
				E('td', { 'class': 'td' }, it.router ? E('button', {
					'class': 'btn cbi-button' + (it.enabled ? ' cbi-button-negative' : ''),
					'disabled': readonly || null,
					'click': ui.createHandlerFn(this, function () {
						if (it.enabled && !confirm(_('Disable identity %q? The router stops using its connection until you enable it again.').format(it.name)))
							return;
						return reloadOn(callSetIdentity(it.id, !it.enabled), _('Failed: %s'));
					})
				}, it.enabled ? _('Disable') : _('Enable')) : '-'),
				E('td', { 'class': 'td' }, E('button', {
					'class': 'btn cbi-button cbi-button-remove',
					'disabled': (readonly || chosen || wifi) || null,
					'title': chosen ? _('This identity is used by the router. Choose another identity or None first.') :
						wifi ? _('This identity is used by the Wi-Fi network. Change the Wi-Fi identity first.') : null,
					'click': ui.createHandlerFn(this, remove, it.id, it.name)
				}, _('Remove')))
			]));
		}, this);

		var fileName = E('span', {}, _('No file selected'));
		var fileInput = E('input', { 'type': 'file', 'accept': '.jwt,.txt,application/jwt,text/plain', 'style': 'display:none' });
		fileInput.addEventListener('change', function () {
			var f = fileInput.files && fileInput.files[0];
			fileName.textContent = f ? f.name : _('No file selected');
		});

		return E('div', { 'class': 'cbi-map' }, [
			E('h2', {}, _('OpenZiti Identities')),
			banner ? E('div', { 'class': 'alert-message danger' }, [ banner ]) : [],
			E('div', { 'class': 'cbi-section' }, [
				E('table', { 'class': 'table cbi-section-table' }, rows),
				auto ? E('div', { 'class': 'cbi-value-description' },
					_('Only this identity is enabled, so the router uses it. Click it to make the choice permanent.')) : [],
				readonly ? E('div', { 'class': 'cbi-value-description' },
					_('Changing identities requires write access.')) : []
			]),
			E('div', { 'class': 'cbi-section' }, [
				E('h3', {}, _('Enroll a new identity')),
				E('div', { 'class': 'cbi-value' }, [
					E('label', { 'class': 'cbi-value-title' }, _('JWT file')),
					E('div', { 'class': 'cbi-value-field' }, [
						fileInput,
						E('button', {
							'class': 'btn cbi-button cbi-button-action',
							'disabled': readonly || null,
							'click': function (ev) { ev.preventDefault(); fileInput.click(); }
						}, _('Select file...')), ' ',
						E('button', {
							'class': 'btn cbi-button cbi-button-positive',
							'disabled': readonly || null,
							'click': ui.createHandlerFn(this, function () {
								var f = fileInput.files && fileInput.files[0];
								if (!f) {
									ui.addNotification(null, E('p', {}, _('Select a JWT file.')), 'warning');
									return;
								}
								return enroll(f, mode, choice.missing);
							})
						}, _('Enroll')), ' ',
						fileName,
						E('div', { 'class': 'cbi-value-description' }, _('One-time .jwt file from your controller. The identity is added to the list. If the router has no identity yet, it becomes the router\'s identity and the tunnel starts.'))
					])
				])
			])
		]);
	}
});
