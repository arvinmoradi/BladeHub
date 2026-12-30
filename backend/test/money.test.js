import test from 'node:test';
import assert from 'node:assert/strict';
import { convertUsdToToman, decimalValue } from '../src/lib/money.js';

test('converts USD with decimal precision and rounds to whole Toman', () => {
  assert.equal(convertUsdToToman('100', '100000'), '10000000');
  assert.equal(convertUsdToToman('0.01', '100000.5'), '1000');
});

test('does not use binary floating point for large monetary values', () => {
  assert.equal(convertUsdToToman('123456789.12', '987654.3210'), '121932631231154');
});

test('rejects negative prices and non-positive rates', () => {
  assert.throws(() => convertUsdToToman('-1', '100'), RangeError);
  assert.throws(() => convertUsdToToman('1', '0'), RangeError);
  assert.throws(() => decimalValue('not-money'), TypeError);
});
