import test from 'node:test';
import assert from 'node:assert/strict';
import { hasPermission } from '../src/lib/permissions.js';

test('owner has every permission without role grants', () => {
  assert.equal(hasPermission({ isOwner: true, permissions: new Set() }, 'settings.edit'), true);
});

test('administrator access follows explicit database permission set', () => {
  const user = { isOwner: false, permissions: new Set(['products.view', 'products.edit']) };
  assert.equal(hasPermission(user, 'products.view'), true);
  assert.equal(hasPermission(user, 'products.delete'), false);
});
