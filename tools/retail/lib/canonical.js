'use strict';
// Deterministic JSON (docs/retail/CONTRACTS.md section 4): UTF-8, LF, two-space
// indent, trailing newline, object keys sorted by UTF-16 code units (so "10" sorts
// before "9"), arrays sorted only where RULES says their order is not meaningful.
// Array sorting follows PACK_CONTRACT 6.2.2 R-5: strings plain ordinal, integers
// ascending numeric, never natural order.
// Identical input gives byte-identical output; nothing time- or host-dependent is
// added. `undefined` object members are omitted; `undefined`, NaN, Infinity,
// functions and non-plain objects are errors (toJSON is not honored).

const fs = require('node:fs');
const path = require('node:path');

// Array rules, keyed by the property name that holds the array:
//   { by: [fields] }  compare by the first fields both elements have, then by canonical text
//   'sorted'          primitives sorted per PACK_CONTRACT 6.2.2 R-5: strings plain ordinal
//                     (byte-wise; "zone:10" before "zone:9"), numbers ascending numeric
//                     ([9, 10]); different types by type rank
//   'natural'         digit runs compared numerically ("ach:9" before "ach:10"); NOT used by
//                     the default rules, kept only for callers that pass their own rules
//   'canonical'       elements compared by their canonical compact text
// An array whose key is not listed keeps its order (route steps, objectives, ...).
const RULES = Object.freeze({
	// records and provenance
	records: { by: ['id'] },
	criteria: { by: ['id', 'criteriaId'] },
	provenance: { by: ['source', 'ref', 'build', 'validation', 'note'] },
	unmapped: { by: ['level', 'id', 'field', 'reason'] },
	recordUnmapped: { by: ['id', 'field', 'reason'] },
	conflicts: { by: ['field'] },
	values: 'canonical',
	refs: 'sorted',
	factions: 'sorted',
	children: 'sorted',
	criterionIds: 'sorted',
	chapterIds: 'sorted',
	questIds: 'sorted',
	storyQuestIds: 'sorted',
	achievementIds: 'sorted',
	breadcrumbFor: 'sorted',
	exclusiveWith: 'sorted',
	races: 'sorted',
	classes: 'sorted',
	modes: 'sorted',
	sources: 'sorted',
	criteriaIds: 'sorted',
	crumbs: 'sorted',
	closedBy: 'sorted',
	starters: { by: ['type', 'id'] },
	finishers: { by: ['type', 'id'] },
	all: 'canonical',
	any: 'canonical',
	reviews: 'canonical',
	playtests: 'canonical',
	evidence: 'sorted',
	// coverage documents
	expansions: { by: ['expansion'] },
	zones: { by: ['id'] },
	chapters: { by: ['id', 'chapterId'] },
	unkeyedCriteria: { by: ['achievementId'] },
	// evidence documents
	achievements: { by: ['id', 'achievementId'] },
	hiddenExtra: { by: ['index'] },
	zoneStories: { by: ['uiMapId', 'achievementId'] },
	questLines: { by: ['questLineId'] },
	campaigns: { by: ['campaignId'] },
	questLog: { by: ['questId'] },
	mapPois: { by: ['uiMapId', 'questId', 'x', 'y'] },
	maps: { by: ['uiMapId'] },
	options: { by: ['id'] },
	observations: { by: ['ref'] },
});

function typeRank(v) {
	if (v === undefined) return 0;
	if (v === null) return 1;
	if (typeof v === 'boolean') return 2;
	if (typeof v === 'number') return 3;
	if (typeof v === 'string') return 4;
	return 5;
}

// Plain ordinal order of two strings (R-5): the order of their code points, which is
// also the order of their UTF-8 bytes. JS `<` compares UTF-16 code units, which
// differs only where a surrogate (U+D800..U+DFFF) meets U+E000..U+FFFF, so those two
// ranges swap places at the first differing unit. Lone surrogates stay distinct and
// ordered (a byte comparison would fold them all to U+FFFD).
function compareOrdinal(a, b) {
	if (a === b) return 0;
	const n = Math.min(a.length, b.length);
	for (let i = 0; i < n; i++) {
		let x = a.charCodeAt(i);
		let y = b.charCodeAt(i);
		if (x === y) continue;
		if (x >= 0xd800 && y >= 0xd800) {
			x = x >= 0xe000 ? x - 0x800 : x + 0x2000;
			y = y >= 0xe000 ? y - 0x800 : y + 0x2000;
		}
		return x < y ? -1 : 1;
	}
	return a.length < b.length ? -1 : 1;
}

// R-5 order for the primitives of a SORTED set: strings ordinal, numbers ascending
// numeric, different types by type rank (null, booleans, numbers, strings).
function compareSorted(a, b) {
	const ra = typeRank(a);
	const rb = typeRank(b);
	if (ra !== rb) return ra - rb;
	if (ra === 3) return a < b ? -1 : a > b ? 1 : 0;
	if (ra === 2) return Number(a) - Number(b);
	if (ra === 4) return compareOrdinal(a, b);
	return 0;
}

const CHUNK = /(\d+)|(\D+)/g;

function compareNatural(a, b) {
	const ra = typeRank(a);
	const rb = typeRank(b);
	if (ra !== rb) return ra - rb;
	if (ra === 3) return a < b ? -1 : a > b ? 1 : 0;
	if (ra === 2) return Number(a) - Number(b);
	if (ra !== 4) return 0;
	if (a === b) return 0;
	const ca = a.match(CHUNK) || [];
	const cb = b.match(CHUNK) || [];
	for (let i = 0; i < Math.min(ca.length, cb.length); i++) {
		const x = ca[i];
		const y = cb[i];
		if (x === y) continue;
		const nx = /^\d/.test(x);
		const ny = /^\d/.test(y);
		if (nx && ny) {
			const d = BigInt(x) - BigInt(y);
			if (d !== 0n) return d < 0n ? -1 : 1;
			if (x.length !== y.length) return x.length - y.length;
		} else {
			return x < y ? -1 : 1;
		}
	}
	if (ca.length !== cb.length) return ca.length - cb.length;
	return a < b ? -1 : a > b ? 1 : 0;
}

function isPlainObject(v) {
	if (v === null || typeof v !== 'object' || Array.isArray(v)) return false;
	const proto = Object.getPrototypeOf(v);
	return proto === Object.prototype || proto === null;
}

function fail(at, message) {
	throw new TypeError(`canonical JSON: ${at}: ${message}`);
}

function scalar(value, at) {
	if (value === null) return 'null';
	switch (typeof value) {
		case 'boolean': return value ? 'true' : 'false';
		case 'string': return JSON.stringify(value);
		case 'number':
			if (!Number.isFinite(value)) fail(at, `${value} is not representable`);
			return Object.is(value, -0) ? '0' : JSON.stringify(value);
		default: return fail(at, `${typeof value} is not representable`);
	}
}

// Text of a value with no whitespace; used as the sort key for 'canonical' rules.
function compact(value, rules, key, at) {
	if (Array.isArray(value)) return `[${arrayItems(value, rules, key, at).map((i) => i.compactText).join(',')}]`;
	if (isPlainObject(value)) {
		const parts = [];
		for (const k of Object.keys(value).sort()) {
			if (value[k] !== undefined) parts.push(`${JSON.stringify(k)}:${compact(value[k], rules, k, `${at}.${k}`)}`);
		}
		return `{${parts.join(',')}}`;
	}
	return scalar(value, at);
}

function arrayItems(arr, rules, key, at) {
	const items = arr.map((value, i) => {
		if (value === undefined) fail(`${at}[${i}]`, 'undefined is not representable');
		return { value, at: `${at}[${i}]`, _text: null };
	});
	const rule = key !== undefined && Object.prototype.hasOwnProperty.call(rules, key) ? rules[key] : null;
	for (const it of items) Object.defineProperty(it, 'compactText', { get() { return it._text ??= compact(it.value, rules, undefined, it.at); } });
	if (!rule) return items;
	const byText = (x, y) => compareOrdinal(x.compactText, y.compactText);
	let cmp;
	if (rule === 'sorted') cmp = (x, y) => compareSorted(x.value, y.value) || byText(x, y);
	else if (rule === 'natural') cmp = (x, y) => compareNatural(x.value, y.value) || byText(x, y);
	else if (rule === 'canonical') cmp = byText;
	else if (rule && Array.isArray(rule.by)) {
		cmp = (x, y) => {
			for (const f of rule.by) {
				const a = isPlainObject(x.value) ? x.value[f] : undefined;
				const b = isPlainObject(y.value) ? y.value[f] : undefined;
				if (a === undefined && b === undefined) continue;
				const c = compareSorted(a, b);
				if (c) return c;
			}
			return byText(x, y);
		};
	} else {
		throw new TypeError(`canonical JSON: bad array rule for "${key}"`);
	}
	return items.slice().sort(cmp);
}

function write(value, rules, key, at, depth) {
	if (Array.isArray(value)) {
		if (!value.length) return '[]';
		const pad = '  '.repeat(depth + 1);
		const body = arrayItems(value, rules, key, at).map((i) => pad + write(i.value, rules, undefined, i.at, depth + 1));
		return `[\n${body.join(',\n')}\n${'  '.repeat(depth)}]`;
	}
	if (isPlainObject(value)) {
		const keys = Object.keys(value).filter((k) => value[k] !== undefined).sort();
		if (!keys.length) return '{}';
		const pad = '  '.repeat(depth + 1);
		const body = keys.map((k) => `${pad}${JSON.stringify(k)}: ${write(value[k], rules, k, `${at}.${k}`, depth + 1)}`);
		return `{\n${body.join(',\n')}\n${'  '.repeat(depth)}}`;
	}
	return scalar(value, at);
}

function stringify(value, rules = RULES) {
	return `${write(value, rules, undefined, '$', 0)}\n`;
}

// The value with keys sorted and rule-covered arrays ordered (a plain structure,
// safe for keys such as "__proto__").
function canonicalize(value, rules = RULES) {
	return JSON.parse(stringify(value, rules));
}

function parse(text) {
	return JSON.parse(text.charCodeAt(0) === 0xfeff ? text.slice(1) : text);
}

function isCanonical(text, rules = RULES) {
	let value;
	try {
		value = parse(text);
	} catch {
		return false;
	}
	return stringify(value, rules) === text;
}

function writeFile(file, value, rules = RULES) {
	fs.mkdirSync(path.dirname(file), { recursive: true });
	fs.writeFileSync(file, stringify(value, rules), 'utf8');
}

function readJson(file) {
	return parse(fs.readFileSync(file, 'utf8'));
}

module.exports = { RULES, stringify, canonicalize, parse, isCanonical, writeFile, readJson, compareOrdinal, compareSorted, compareNatural, isPlainObject };
