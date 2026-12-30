import test from 'node:test';
import assert from 'node:assert/strict';
import { productSearchVariants } from '../src/lib/product-search.js';

test('product search trims and collapses whitespace', () => {
  assert.deepEqual(productSearchVariants('  chef   knife  '), ['chef knife']);
});

test('product search includes Arabic and Persian yeh and kaf variants', () => {
  const variants = productSearchVariants('چاقوي آشپزخانه كربني');
  assert.ok(variants.includes('چاقوی آشپزخانه کربنی'));
});

test('empty search creates no database conditions and long terms are bounded', () => {
  assert.deepEqual(productSearchVariants('   '), []);
  assert.ok(productSearchVariants('x'.repeat(500)).every(value => value.length <= 120));
});
