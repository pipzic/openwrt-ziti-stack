// SPDX-License-Identifier: Apache-2.0
'use strict';
'require baseclass';
'require form';

// What the OpenZiti pages share, the Wi-Fi page of luci-app-ziti-wifi included: the same
// headings, folded lists and rows, so the pages look alike.

// Headings of a page stand out from the settings around them.
var HEADING_STYLE = 'color:var(--primary-color-high);border-bottom:1px solid var(--primary-color-high);padding-bottom:.25em';
var SUMMARY_STYLE = 'cursor:pointer;font-weight:bold;margin:1em 0;color:var(--primary-color-high)';

function fold(summary, content, open) {
	return E('details', open ? { 'open': 'open' } : {}, [].concat(
		E('summary', { 'style': SUMMARY_STYLE }, summary),
		content
	));
}

return baseclass.extend({
	// Goes into the page once; the headings of its sections follow it.
	headings: function () {
		return E('style', {}, '#view h3 { ' + HEADING_STYLE + ' }');
	},

	// A heading between the options of one section.
	Heading: form.DummyValue.extend({
		render: function () {
			return E('h4', { 'style': HEADING_STYLE + ';margin:1.5em 0 .75em' }, this.title);
		}
	}),

	// Ready content among the options of a section: option.node.
	Content: form.DummyValue.extend({
		render: function () {
			return this.node;
		}
	}),

	// A section folded into a list that opens by click. Folding stores nothing.
	CollapsedSection: form.NamedSection.extend({
		render: function () {
			var summary = this.summary, open = this.open;
			return this.super('render', arguments).then(function (node) {
				return fold(summary, node, open);
			});
		}
	}),

	fold: fold,

	// A row that looks like an option of a form. Text from outside goes in as a text node: a
	// lone string child of E() would be read as HTML.
	row: function (title, content, hint) {
		return E('div', { 'class': 'cbi-value' }, [
			E('label', { 'class': 'cbi-value-title' }, title),
			E('div', { 'class': 'cbi-value-field' }, [].concat(
				content,
				hint ? E('div', { 'class': 'cbi-value-description' }, [ hint ]) : []
			))
		]);
	},

	// Long operations run in the background on the router. This waits for their answer and
	// passes the step the router reports to onStep. It gives up after about four minutes.
	runJob: function (start, status, onStep) {
		var lost = { error: { code: 'lost', message: '' } };
		return start.then(function (res) {
			if (!res || res.error || !res.job)
				return res;
			return (function poll(n) {
				return new Promise(function (resolve) { window.setTimeout(resolve, 2000); }).then(function () {
					// The network and the web server may restart meanwhile: a lost answer is normal.
					return status().catch(function () { return { running: true }; });
				}).then(function (st) {
					if (!st || !st.running)
						return (st && st.job == res.job && st.result) || lost;
					if (onStep && st.step)
						onStep(st.step);
					return n < 120 ? poll(n + 1) : lost;
				});
			})(0);
		});
	}
});
