'use strict';
// Small shared helpers of the guide generator. Everything here is pure and deterministic.

const canonical = require('../../lib/canonical');

class GenError extends Error {
	constructor(message) {
		super(message);
		this.name = 'GenError';
	}
}

const isObj = canonical.isPlainObject;

// Plain ordinal (UTF-16 code unit, byte-wise for ASCII) comparison: PACK_CONTRACT 6.2.2 R-5.
const ord = (a, b) => (a < b ? -1 : a > b ? 1 : 0);
const num = (a, b) => a - b;

function sortedUnique(list, compare = ord) {
	const out = [];
	for (const v of [...list].sort(compare)) if (!out.length || compare(out[out.length - 1], v) !== 0) out.push(v);
	return out;
}

const clone = (v) => (v === undefined ? undefined : JSON.parse(JSON.stringify(v)));

// Pack-facing chapter key (PACK_CONTRACT 6.2.2 R-12: a flat slug, hierarchy written with "-"). The
// normalized records name chapters with "/" (ach-4870/crit-39566); the pack writes ach-4870-crit-39566.
// Chapter records keep their id; this is the one place the pack key is derived.
const chapterKeyOf = (chapter) => String(typeof chapter.key === 'string' ? chapter.key : String(chapter.id).replace(/^chapter:/, '')).replace(/\//g, '-');

// Canonical text of a value (keys sorted, no array reordering). Used as a stable sort key.
const ctext = (v) => canonical.stringify(v, {});

const same = (a, b) => (a === undefined || b === undefined ? a === b : ctext(a) === ctext(b));

// Path of the first field (sorted key order) where two values differ, or null when they are equal.
function firstDiff(a, b, at) {
	if (same(a, b)) return null;
	if (isObj(a) && isObj(b)) {
		for (const k of [...new Set([...Object.keys(a), ...Object.keys(b)])].sort(ord)) {
			const d = firstDiff(a[k], b[k], at ? `${at}.${k}` : k);
			if (d !== null) return d;
		}
	}
	if (Array.isArray(a) && Array.isArray(b)) {
		for (let i = 0; i < Math.max(a.length, b.length); i++) {
			const d = firstDiff(a[i], b[i], `${at}[${i}]`);
			if (d !== null) return d;
		}
	}
	return at;
}

// Round to one decimal (the contract allows at most one) without float noise.
function round1(n) {
	return Math.round((n + Number.EPSILON) * 10) / 10;
}

const MAX_DISPLAY = 400;

// Length limits count characters the way the Lua validator does (charCount: UTF-8 non-continuation
// bytes, that is code points), never UTF-16 code units, so a cut can not split a surrogate pair.
const charLength = (s) => Array.from(s).length;

function truncateChars(s, max) {
	const cps = Array.from(s);
	return cps.length > max ? cps.slice(0, max).join('').trim() : s;
}

// Display strings (G04): non-empty, at most 400 characters (code points), no "|", no control
// characters. Returns { text, altered } or null when nothing usable remains.
function sanitizeDisplay(value) {
	if (typeof value !== 'string') return null;
	let text = value.replace(/\|/g, '/').replace(/[\u0000-\u001f\u007f]/g, ' ').trim();
	let altered = text !== value;
	if (!text) return null;
	if (charLength(text) > MAX_DISPLAY) {
		text = truncateChars(text, MAX_DISPLAY);
		altered = true;
	}
	return { text, altered };
}

// A de-duplicating list of { field, reason } entries.
class Unmapped {
	constructor() {
		this.map = new Map();
	}

	add(field, reason) {
		if (typeof field !== 'string' || !field || typeof reason !== 'string' || !reason) throw new GenError(`internal: bad unmapped entry ${JSON.stringify([field, reason])}`);
		this.map.set(`${field}\u0000${reason}`, { field, reason });
	}

	addAll(list) {
		for (const e of list || []) this.add(e.field, e.reason);
	}

	has(field) {
		for (const e of this.map.values()) if (e.field === field) return true;
		return false;
	}

	drop(field) {
		for (const [k, e] of this.map) if (e.field === field) this.map.delete(k);
	}

	list() {
		return [...this.map.values()].sort((a, b) => ord(a.field, b.field) || ord(a.reason, b.reason));
	}
}

function sortUnmapped(list) {
	const u = new Unmapped();
	u.addAll(list);
	return u.list();
}

module.exports = { GenError, isObj, ord, num, sortedUnique, clone, ctext, chapterKeyOf, same, firstDiff, round1, sanitizeDisplay, charLength, truncateChars, Unmapped, sortUnmapped, MAX_DISPLAY, canonical };
